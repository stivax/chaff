/// The interruption cases below kill the sequence at each of its three durable
/// boundaries and assert on the disk, never on a return value.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_destroyer.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/destruction_state.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:flutter_test/flutter_test.dart';

/// A Keystore whose device key can actually change, so "the old bitmap is
/// underivable afterwards" is a measurable claim rather than a comment.
class _MutableKeystore implements Keystore {
  _MutableKeystore(this._allocator);

  final SecureKeyAllocator _allocator;

  /// Bumped by [replaceAllKeys]; every derived key changes with it.
  int generation = 0;
  int destroyCalls = 0;

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final key = _allocator.allocate(32);
    for (var i = 0; i < 32; i++) {
      key.bytes[i] =
          (data[i % data.length] + alias.index * 31 + i + generation * 97) &
          0xFF;
    }
    return key;
  }

  @override
  Future<Map<KeystoreAlias, KeyBacking>> ensureKeys() async =>
      <KeystoreAlias, KeyBacking>{
        for (final a in KeystoreAlias.values) a: KeyBacking.hardware,
      };

  @override
  Future<List<String>> aliases() async =>
      KeystoreAlias.values.map((a) => a.alias).toList();

  @override
  Future<void> burn() async {}

  // A stand-in's burn is its own; the retry lives in the real Keystore and is
  // tested in keystore_suite.dart.
  @override
  Future<void> burnVerified() => burn();

  @override
  Future<void> replaceAllKeys() async {
    destroyCalls++;
    generation++;
  }

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) =>
      hmac(alias: KeystoreAlias.device, data: Uint8List(4));
}

/// Stops the destruction at a chosen point, the way a power cut would:
/// mid-flight, with everything written so far already on disk.
class _Interrupt implements Exception {
  const _Interrupt();
}

void main() {
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late OccupancyStore store;
  late Directory tmp;
  late ContainerLocation location;
  late DestructionStateStore state;
  late _MutableKeystore keystore;
  late ContainerInitialiser initialiser;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    store = OccupancyStore(codec: codec);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_destroy');
    location = ContainerLocation(internalDir: tmp.path);
    state = DestructionStateStore(location: location);
    keystore = _MutableKeystore(allocator);
    initialiser = ContainerInitialiser(
      codec: codec,
      allocator: allocator,
      store: store,
      fileTimes: FileTimes(),
    );
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  const blocks = 32;
  final sizeBytes = blocks * blockBytes;

  ContainerDestroyer destroyer() => ContainerDestroyer(
    location: location,
    initialiser: initialiser,
    state: state,
    keystore: keystore,
    codec: codec,
    allocator: allocator,
    crypto: crypto,
  );

  /// Builds a real container through the product initialiser.
  Future<void> makeContainer() async {
    final opened = await initialiser.initialise(
      target: location.containerFile,
      sizeBytes: sizeBytes,
      occupancyKey: () => keystore.occupancyKey(crypto: crypto),
    );
    expect(opened, isNotNull, reason: 'the fixture itself must be real');
    await opened!.close();
  }

  /// Reads block [i] straight off the disk.
  Future<Uint8List> blockOnDisk(int i) async {
    final raf = await location.containerFile.open();
    try {
      await raf.setPosition(i * blockBytes);
      return await raf.read(blockBytes);
    } finally {
      await raf.close();
    }
  }

  /// Whether the bitmap still decrypts under the CURRENT device key.
  Future<bool> bitmapReadable() async {
    if (!location.hasContainer()) return false;
    try {
      final container = await ContainerFile.openRead(location.containerFile);
      try {
        final key = await keystore.occupancyKey(crypto: crypto);
        try {
          return await store.load(container: container, occupancyKey: key) !=
              null;
        } finally {
          key.dispose();
        }
      } finally {
        await container.close();
      }
    } catch (_) {
      return false;
    }
  }

  group('the counter — armed is a choice, and off destroys nothing', () {
    test('an UNARMED installation never counts and never destroys', () async {
      await makeContainer();
      final before = await blockOnDisk(1);
      final d = destroyer();

      for (var i = 0; i < destructionThreshold * 10; i++) {
        expect(await d.onFailedOpen(armed: false), isFalse);
      }
      d
        ..onSuccess()
        ..onLeave();

      expect(
        File(location.attemptsFile).existsSync(),
        isFalse,
        reason:
            'an unarmed installation writes no counter file at all — '
            'a file whose mtime moved per attempt would be a record of when '
            'attempts happened',
      );
      expect(await blockOnDisk(1), before, reason: 'nothing was overwritten');
      expect(keystore.destroyCalls, 0);
    });

    test('an ARMED installation destroys on exactly the tenth failure, not '
        'the ninth', () async {
      await makeContainer();
      final d = destroyer();

      for (var i = 1; i < destructionThreshold; i++) {
        expect(
          await d.onFailedOpen(armed: true),
          isFalse,
          reason: 'failure $i of $destructionThreshold must not fire',
        );
        expect(keystore.destroyCalls, 0);
      }
      expect(await d.onFailedOpen(armed: true), isTrue);
      expect(keystore.destroyCalls, 1);
    });

    test(
      'a success resets the run, so nine-then-success-then-nine survives',
      () async {
        await makeContainer();
        final d = destroyer();

        for (var i = 1; i < destructionThreshold; i++) {
          await d.onFailedOpen(armed: true);
        }
        d.onSuccess();
        expect(state.load().failures, 0);

        for (var i = 1; i < destructionThreshold; i++) {
          expect(await d.onFailedOpen(armed: true), isFalse);
        }
        expect(
          keystore.destroyCalls,
          0,
          reason:
              'eighteen failures with a success between them is not ten in '
              'a row',
        );
      },
    );
  });

  group('DESTROY_CONTAINER — what it actually leaves behind', () {
    test('the old bitmap is underivable and the container is a fresh one of '
        'the same size', () async {
      await makeContainer();
      expect(await bitmapReadable(), isTrue, reason: 'premise');
      final rootRegionBefore = await blockOnDisk(1);

      await destroyer().onFailedOpen(armed: true);
      for (var i = 1; i < destructionThreshold; i++) {
        await destroyer().onFailedOpen(armed: true);
      }

      expect(keystore.destroyCalls, greaterThanOrEqualTo(1));
      expect(
        location.hasContainer(),
        isTrue,
        reason:
            'destruction ends by re-initialising at the same size class, so the '
            'end state is a container, not an absence',
      );
      expect(location.containerFile.lengthSync(), sizeBytes);
      expect(
        await blockOnDisk(1),
        isNot(rootRegionBefore),
        reason: 'the old bytes must not survive at their old offsets',
      );
      expect(
        await bitmapReadable(),
        isTrue,
        reason:
            'the NEW bitmap reads under the NEW device key — the end '
            'state is indistinguishable from a fresh install, not a wreck',
      );
      expect(
        state.load(),
        const DestructionState.clean(),
        reason: 'the marker must not outlive the destruction it guarded',
      );
    });
  });

  group('kind 5 — an interruption never leaves a half-destroyed container', () {
    /// Runs a destroy that dies partway, then completes it the way the next
    /// launch would.
    Future<void> interruptDuringPasses() async {
      // A codec whose noise throws after a few blocks: the container is then
      // part re-noised and part original, with the marker already on disk.
      var written = 0;
      final flaky = _ThrowingCodec(codec, () {
        written++;
        if (written > 5) throw const _Interrupt();
      });
      final dying = ContainerDestroyer(
        location: location,
        initialiser: initialiser,
        state: state,
        keystore: keystore,
        codec: flaky,
        allocator: allocator,
        crypto: crypto,
      );
      await expectLater(
        dying.onFailedOpen(armed: true),
        throwsA(isA<_Interrupt>()),
      );
    }

    test('a destroy killed mid-pass is marked, and the next launch finishes '
        'it', () async {
      await makeContainer();
      for (var i = 1; i < destructionThreshold; i++) {
        await destroyer().onFailedOpen(armed: true);
      }
      await interruptDuringPasses();

      // The half-state: the marker is the only thing that knows.
      expect(
        state.load().destroying,
        isTrue,
        reason:
            'the marker is written before the first byte changes, so an '
            'interruption anywhere after it is recoverable',
      );

      // The next launch, verbatim.
      expect(await destroyer().resumeIfInterrupted(), isTrue);

      expect(location.hasContainer(), isTrue);
      expect(location.containerFile.lengthSync(), sizeBytes);
      expect(await bitmapReadable(), isTrue);
      expect(
        state.load(),
        const DestructionState.clean(),
        reason: 'a finished destruction leaves no marker to re-run for ever',
      );
    });

    test(
      'a launch with no marker does nothing at all [negative control]',
      () async {
        await makeContainer();
        final before = await blockOnDisk(1);
        expect(await destroyer().resumeIfInterrupted(), isFalse);
        expect(await blockOnDisk(1), before);
        expect(keystore.destroyCalls, 0);
        expect(File(location.attemptsFile).existsSync(), isFalse);
      },
    );

    test(
      'an interruption after the unlink is already the finished state',
      () async {
        // The window between `deleteSync()` and the re-initialise: no container
        // at all, which is what a destroyed installation is supposed to look
        // like. The resume must clear the marker rather than loop for ever.
        state.markDestroying();
        expect(location.hasContainer(), isFalse, reason: 'the premise');

        expect(await destroyer().resumeIfInterrupted(), isTrue);
        expect(
          state.load(),
          const DestructionState.clean(),
          reason: 'no container is a finished destruction, not a stuck one',
        );
        expect(await destroyer().resumeIfInterrupted(), isFalse);
      },
    );
  });

  // What persists is what counts, and a debt is a debt.

  /// Closes [path] to this process for as long as [body] runs.
  T closed<T>(String path, T Function() body) {
    final mode = FileSystemEntity.isDirectorySync(path) ? '755' : '644';
    void chmod(String to) =>
        expect(Process.runSync('chmod', [to, path]).exitCode, 0);
    chmod('000');
    try {
      return body();
    } finally {
      chmod(mode);
    }
  }

  group('writes that fail are never believed', () {
    late _FlakyState flaky;

    ContainerDestroyer destroyerOver(_FlakyState s) => ContainerDestroyer(
      location: location,
      initialiser: initialiser,
      state: s,
      keystore: keystore,
      codec: codec,
      allocator: allocator,
      crypto: crypto,
    );

    setUp(() => flaky = _FlakyState(location: location));

    test('a success whose reset write fails still resets — nine, success, '
        'one more is not ten', () async {
      await makeContainer();
      final d = destroyerOver(flaky);
      for (var i = 1; i < destructionThreshold; i++) {
        await d.onFailedOpen(armed: true);
      }
      expect(flaky.load().failures, 9, reason: 'the premise');

      flaky.failSave = (s) => s.failures == 0;
      d.onSuccess();
      flaky.failSave = null;

      expect(
        flaky.load().failures,
        0,
        reason:
            'the reset write failed and the nine stayed on disk — so '
            '"any successful entry resets the count" was false',
      );
      expect(await d.onFailedOpen(armed: true), isFalse);
      expect(keystore.destroyCalls, 0);
    });

    test('a failure that could not be saved is not counted — no ten from '
        'memory', () async {
      await makeContainer();
      final before = await blockOnDisk(1);
      flaky.save(const DestructionState(failures: 9, destroying: false));

      // Only the count's own write fails; the marker would land. So a ten taken
      // from memory would reach the passes, and nothing but this lock stands
      // between it and the container.
      flaky.failSave = (s) => !s.destroying;
      final d = destroyerOver(flaky);
      expect(await d.onFailedOpen(armed: true), isFalse);

      expect(keystore.destroyCalls, 0);
      expect(
        await blockOnDisk(1),
        before,
        reason: 'the tenth existed only in memory, and it destroyed anyway',
      );
    });

    test('a ten on disk with no marker is owed, and the next launch pays it '
        '', () async {
      await makeContainer();
      final before = await blockOnDisk(1);
      // The death between saving the tenth failure and writing the marker.
      flaky.save(const DestructionState(failures: 10, destroying: false));

      expect(await destroyerOver(flaky).resumeIfInterrupted(), isTrue);
      expect(keystore.destroyCalls, 1);
      expect(await blockOnDisk(1), isNot(before));
      expect(flaky.load(), const DestructionState.clean());
    });

    test('a marker that did not persist stops the passes before one byte, and '
        'the debt survives', () async {
      await makeContainer();
      final first = await blockOnDisk(0);
      final before = await blockOnDisk(1);
      final d = destroyerOver(flaky);
      for (var i = 1; i < destructionThreshold; i++) {
        await d.onFailedOpen(armed: true);
      }

      flaky.failSave = (s) => s.destroying;
      await expectLater(d.onFailedOpen(armed: true), throwsStateError);

      expect(
        await blockOnDisk(0),
        first,
        reason:
            'overwriting began with no marker on disk — an interruption '
            'from here leaves a part-written container nothing will finish',
      );
      expect(await blockOnDisk(1), before);
      expect(keystore.destroyCalls, 0);

      flaky.failSave = null;
      expect(
        await d.resumeIfInterrupted(),
        isTrue,
        reason: 'the saved ten is the debt, and it is paid when writes heal',
      );
      expect(keystore.destroyCalls, 1);
    });

    test('a marker that will not clear never sits beside a new container '
        '', () async {
      await makeContainer();
      final d = destroyerOver(flaky);
      for (var i = 1; i < destructionThreshold; i++) {
        await d.onFailedOpen(armed: true);
      }

      flaky
        ..failSave = ((s) => !s.destroying && s.failures == 0)
        ..failDelete = true;
      await expectLater(d.onFailedOpen(armed: true), throwsStateError);

      expect(keystore.destroyCalls, 1, reason: 'the premise: it destroyed');
      expect(flaky.load().destroying, isTrue, reason: 'the premise');
      expect(
        location.hasContainer(),
        isFalse,
        reason:
            'a live marker beside a NEW container destroys that container '
            'at the next launch — and whatever was created in it meanwhile',
      );

      flaky
        ..failSave = null
        ..failDelete = false;
      expect(await d.resumeIfInterrupted(), isTrue);
      expect(location.hasContainer(), isFalse);
      expect(File(location.attemptsFile).existsSync(), isFalse);
      expect(
        keystore.destroyCalls,
        1,
        reason:
            'a marker with no container is the finished state, not a '
            'second destruction',
      );
    });
  });

  group('the state file is replaced, never written over', () {
    const owed = DestructionState(failures: 10, destroying: false);
    const marked = DestructionState(failures: 0, destroying: true);

    test(
      'the version on disk stays whole while the next one is written',
      () async {
        state.save(owed);
        // A handle on the version that is there now. Written in place, the file
        // it names is truncated and refilled, and a stop in between leaves it
        // empty; replaced, it is never touched.
        final before = File(location.attemptsFile).openSync();
        addTearDown(before.closeSync);

        expect(state.markDestroying(), isTrue);

        expect(before.readSync(16), <int>[1, 0, 10]);
        expect(state.load(), marked);
        expect(File(location.attemptsTempPath).existsSync(), isFalse);
      },
    );

    test('a write that cannot finish leaves the debt as it was', () async {
      await makeContainer();
      for (final debt in [owed, marked]) {
        state.save(debt);
        // Something in the way of the new version: it cannot be written.
        final wall = Directory(location.attemptsTempPath)..createSync();

        expect(state.save(const DestructionState.clean()), isFalse);
        expect(state.load(), debt);

        wall.deleteSync();
      }
    });

    test(
      'a next version cut short is not read, and the debt is paid',
      () async {
        await makeContainer();
        state.save(owed);
        File(location.attemptsTempPath).writeAsBytesSync(<int>[1]);

        expect(state.load(), owed);
        expect(await destroyer().resumeIfInterrupted(), isTrue);
        expect(keystore.destroyCalls, 1);
        expect(File(location.attemptsTempPath).existsSync(), isFalse);
      },
    );
  });

  group('what cannot be read is not taken for clean', () {
    const owed = DestructionState(failures: 10, destroying: false);
    const marked = DestructionState(failures: 0, destroying: true);

    test('a miss over an unreadable file neither counts nor replaces it', () {
      for (final debt in [
        owed,
        marked,
        const DestructionState(failures: 9, destroying: false),
      ]) {
        state.save(debt);
        // A process that has never read this file.
        final fresh = DestructionStateStore(location: location);
        closed(location.attemptsFile, () {
          expect(
            () => File(location.attemptsFile).readAsBytesSync(),
            throwsA(isA<PathAccessException>()),
            reason: 'the premise; root reads everything',
          );
          expect(fresh.recordFailure(), 0);
          expect(fresh.clearFailures(), isFalse);
        });
        expect(state.load(), debt, reason: 'what was owed is still owed');
      }
      expect(state.recordFailure(), 10, reason: 'and it counts on from nine');
    });

    test('a directory that cannot be searched is not an absence', () {
      state.save(marked);
      File(location.containerPath).writeAsBytesSync(<int>[1]);
      closed(tmp.path, () {
        expect(
          File(location.attemptsFile).existsSync(),
          isFalse,
          reason: 'the premise: this is what the old check asked',
        );
        expect(state.clearForNewContainer(), isFalse);
        expect(state.clearDestroying(), isFalse);
        expect(location.containerIsAbsent(), isFalse);
      });
      expect(state.load(), marked);

      File(location.containerPath).deleteSync();
      expect(location.containerIsAbsent(), isTrue);
      expect(state.clearForNewContainer(), isTrue);
    });

    test(
      'a container that cannot be examined does not settle the debt',
      () async {
        state.save(marked);
        // A link to itself: there, and impossible to open.
        Link(location.containerPath).createSync(location.containerPath);
        expect(location.hasContainer(), isFalse, reason: 'the premise');

        await expectLater(destroyer().resumeIfInterrupted(), throwsException);
        expect(state.load(), marked);
        expect(keystore.destroyCalls, 0);
      },
    );
  });

  group('an entry ends the run, whatever the file does', () {
    const nine = DestructionState(failures: 9, destroying: false);

    test('a count this process has read is reset although it cannot be read '
        'now', () {
      state.save(nine);
      expect(state.load(), nine);
      Process.runSync('chmod', ['000', location.attemptsFile]);

      expect(state.clearFailures(), isTrue);
      expect(state.load(), const DestructionState.clean());
    });

    test('after a reset that could not land, one slip is the first', () async {
      await makeContainer();
      state.save(nine);
      final fresh = DestructionStateStore(location: location);
      final d = ContainerDestroyer(
        location: location,
        initialiser: initialiser,
        state: fresh,
        keystore: keystore,
        codec: codec,
        allocator: allocator,
        crypto: crypto,
      );
      closed(location.attemptsFile, () => d.onSuccess());
      expect(fresh.load(), nine, reason: 'the premise: it did not land');

      expect(await d.onFailedOpen(armed: true), isFalse);
      expect(fresh.load().failures, 1);
      expect(keystore.destroyCalls, 0);

      for (var i = 2; i < destructionThreshold; i++) {
        expect(await d.onFailedOpen(armed: true), isFalse);
      }
      expect(await d.onFailedOpen(armed: true), isTrue, reason: 'the control');
      expect(keystore.destroyCalls, 1);
    });

    test('a reset that did not land is tried again on leaving, once '
        '', () {
      state.save(nine);
      final fresh = DestructionStateStore(location: location);
      closed(location.attemptsFile, () {
        expect(fresh.clearFailures(), isFalse);
        fresh.retryReset();
      });
      expect(state.load(), nine, reason: 'the premise: it did not land');

      fresh.retryReset();
      expect(state.load(), const DestructionState.clean());

      // A run that began after the entry is not the one that was pending.
      expect(fresh.recordFailure(), 1);
      fresh.retryReset();
      expect(state.load().failures, 1);
    });

    test('leaving without an entry resets nothing', () {
      state
        ..save(nine)
        ..retryReset();
      expect(state.load(), nine);
    });

    test('what is owed is not reset, marker or ten', () {
      for (final debt in const [
        DestructionState(failures: 10, destroying: false),
        DestructionState(failures: 0, destroying: true),
      ]) {
        state.save(debt);
        expect(state.clearFailures(), isFalse);
        expect(state.load(), debt);

        final fresh = DestructionStateStore(location: location);
        closed(location.attemptsFile, () {
          expect(fresh.clearFailures(), isFalse);
        });
        fresh.retryReset();
        expect(fresh.load(), debt, reason: 'nor on leaving');
      }
    });
  });

  group('the state file — fail-safe direction is stated, not assumed', () {
    test(
      'missing, short, corrupt and wrong-version all read as clean',
      () async {
        final f = File(location.attemptsFile);
        expect(state.load(), const DestructionState.clean());

        f.writeAsBytesSync(Uint8List.fromList(<int>[1, 0]));
        expect(state.load(), const DestructionState.clean(), reason: 'short');

        f.writeAsBytesSync(Uint8List.fromList(<int>[9, 0, 5]));
        expect(state.load(), const DestructionState.clean(), reason: 'version');

        f.writeAsBytesSync(Uint8List.fromList(<int>[1, 7, 5]));
        expect(
          state.load(),
          const DestructionState.clean(),
          reason: 'a destroying byte that is neither 0 nor 1',
        );
      },
    );

    test(
      'a real count round-trips, and saturates rather than wrapping',
      () async {
        state.save(const DestructionState(failures: 9, destroying: false));
        expect(state.load().failures, 9);
        state.save(const DestructionState(failures: 300, destroying: true));
        expect(
          state.load().failures,
          255,
          reason:
              'a byte that wrapped would walk back down through the '
              'threshold and disarm itself',
        );
        expect(state.load().destroying, isTrue);
      },
    );
  });
}

/// A state store whose writes can be made to fail, the way a full or read-only
/// filesystem fails them: `save` returns false and nothing lands.
class _FlakyState extends DestructionStateStore {
  _FlakyState({required super.location});

  /// When set, a `save` of a state this accepts fails without writing.
  bool Function(DestructionState)? failSave;
  bool failDelete = false;

  @override
  bool save(DestructionState state) {
    if (failSave?.call(state) ?? false) return false;
    return super.save(state);
  }

  @override
  void delete() {
    if (failDelete) return;
    super.delete();
  }
}

/// [BlockCodec] that runs a hook before each noise block, so a destroy can be
/// killed at a chosen depth.
class _ThrowingCodec implements BlockCodec {
  _ThrowingCodec(this._inner, this._beforeNoise);

  final BlockCodec _inner;
  final void Function() _beforeNoise;

  @override
  Uint8List noiseBlock({required SecureKey ephemeralKey}) {
    _beforeNoise();
    return _inner.noiseBlock(ephemeralKey: ephemeralKey);
  }

  /// Nothing else on the codec is reachable from a destroy; if that ever
  /// changes this throws loudly rather than silently returning null.
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} on _ThrowingCodec');

  @override
  Uint8List randomBytes(int length) => _inner.randomBytes(length);
}
