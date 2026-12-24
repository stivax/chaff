/// `destruction_test.dart` drives the destroyer directly, which is where the
/// counter's arithmetic lives.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_destroyer.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/destruction_state.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/core/container/space_allocator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/session/container_source.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/initialised_container.dart';

/// A Keystore whose device key really changes on destruction, and which records
/// how many container handles were open at that moment.
class _Keystore implements Keystore {
  _Keystore(this._allocator, this._handles);

  final SecureKeyAllocator _allocator;
  final _CountingSource _handles;

  int generation = 0;
  int destroyCalls = 0;

  /// The alias that refuses, and how many more times it does.
  KeystoreAlias? refusing;
  int refusals = 0;

  /// Handles the repository's source had open when the device key went.
  final List<int> liveAtDestroy = <int>[];

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    if (alias == refusing && refusals > 0) {
      refusals--;
      throw const KeystoreUnavailable();
    }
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

  @override
  Future<void> burnVerified() => burn();

  @override
  Future<void> replaceAllKeys() async {
    destroyCalls++;
    liveAtDestroy.add(_handles.live);
    generation++;
  }

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) =>
      hmac(alias: KeystoreAlias.device, data: Uint8List(4));
}

/// Argon2id as a device short of memory runs it: refused, `refusals` times.
class _ShortOfMemory extends CryptoPrimitives {
  _ShortOfMemory(super.sodium);

  int refusals = 0;

  @override
  void argon2id({
    required SecureKey secret,
    required Uint8List salt,
    required Argon2Profile profile,
    required SecureKey out,
  }) {
    if (refusals > 0) {
      refusals--;
      throw StateError('memory refused');
    }
    super.argon2id(secret: secret, salt: salt, profile: profile, out: out);
  }
}

/// The product's source — a fresh write handle per `open()` — with a count of
/// how many it has handed out and not yet seen closed.
class _CountingSource implements ContainerSource {
  _CountingSource(this.file);

  final File file;
  int live = 0;
  Future<void> Function()? duringOpen;

  /// The block read, counted per handle, that fails — or none.
  int? failingRead;

  @override
  Future<ContainerFile?> open() async {
    if (!file.existsSync()) return null;
    await duringOpen?.call();
    live++;
    return _Counted(await ContainerFile.openWrite(file), this);
  }
}

class _Counted implements ContainerFile {
  _Counted(this._inner, this._source);

  final ContainerFile _inner;
  final _CountingSource _source;
  bool _closed = false;

  @override
  ContainerGeometry get geometry => _inner.geometry;

  @override
  String get path => _inner.path;

  @override
  int get blocksRead => _inner.blocksRead;

  @override
  Future<Uint8List> readBlock(int index) {
    if (++_reads == _source.failingRead) {
      throw const FileSystemException('read failed');
    }
    return _inner.readBlock(index);
  }

  int _reads = 0;

  @override
  Future<Uint8List> readSalt() => _inner.readSalt();

  @override
  Future<void> writeBlock(int index, Uint8List bytes) =>
      _inner.writeBlock(index, bytes);

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      _source.live--;
    }
    await _inner.close();
  }
}

void main() {
  late SecureKeyAllocator allocator;
  late _ShortOfMemory crypto;
  late BlockCodec codec;
  late RootLocator locator;
  late OccupancyStore store;
  late CopyOnWriteWriter writer;
  late BlockKeyDeriver blockKeys;
  late Directory tmp;
  late ContainerLocation location;
  late _CountingSource source;
  late _Keystore keystore;
  late DestructionStateStore state;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    crypto = _ShortOfMemory(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    locator = RootLocator(crypto: crypto, allocator: allocator);
    store = OccupancyStore(codec: codec);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
    blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);
  });

  setUp(() async {
    crypto.refusals = 0;
    tmp = Directory.systemTemp.createTempSync('chaff_destroy_repo');
    location = ContainerLocation(internalDir: tmp.path);
    source = _CountingSource(location.containerFile);
    keystore = _Keystore(allocator, source);
    state = DestructionStateStore(location: location);
    SetupSettingsStore(location: location).save(
      const SetupSettings(
        destructionArmed: true,
        longPress: LongPressMode.standard,
        quickExit: QuickExitMode.chord,
      ),
    );

    final occKey = await keystore.occupancyKey(crypto: crypto);
    try {
      final built = await initialisedContainer(
        file: location.containerFile,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: occKey,
      );
      await built.close();
    } finally {
      occKey.dispose();
    }
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  KekDeriver kekDeriver() =>
      KekDeriver(crypto: crypto, allocator: allocator, keystore: keystore);

  SpaceOpener openerOf() => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: locator,
    codec: codec,
    burnClassKeys: () async {},
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceRepositoryImpl repository() {
    final opener = openerOf();
    return SpaceRepositoryImpl(
      opener: opener,
      creator: SpaceCreator(
        opener: opener,
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver(),
        locator: locator,
        writer: writer,
        codec: codec,
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        spaceAllocator: SpaceAllocator(
          policy: RandomisedGrantPolicy(minimumBlocks: 4, maximumBlocks: 8),
        ),
        fileTimes: FileTimes(),
        budget: Duration.zero,
        sleep: (_) async {},
      ),
      containers: source,
      allocator: allocator,
      keystore: keystore,
      crypto: crypto,
      workspaces: SpaceWorkspaceOpener(
        reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
        chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
        occupancy: store,
        writer: writer,
        locator: locator,
        codec: codec,
        blockKeys: blockKeys,
        allocator: allocator,
        spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
        fileTimes: FileTimes(),
        budget: const WriteBudget(),
      ),
      destroyer: ContainerDestroyer(
        location: location,
        initialiser: ContainerInitialiser(
          codec: codec,
          allocator: allocator,
          store: store,
          fileTimes: FileTimes(),
        ),
        state: state,
        keystore: keystore,
        codec: codec,
        allocator: allocator,
        crypto: crypto,
      ),
      settings: SetupSettingsStore(location: location),
    );
  }

  List<int> bytesOf(String text) => utf8.encode(text);

  /// Whether [secret] still authenticates a root in the container on disk —
  /// through the product opener, with nothing of the repository in between.
  Future<OpenedSpace?> openDirectly(String secret) async {
    final container = await ContainerFile.openRead(location.containerFile);
    final key = allocator.allocate(bytesOf(secret).length);
    key.bytes.setAll(0, bytesOf(secret));
    try {
      return await openerOf().open(container: container, secret: key);
    } finally {
      key.dispose();
      await container.close();
    }
  }

  Future<void> createSpace(String secret) async {
    final repo = repository();
    final created = await repo.create(bytesOf(secret));
    expect(created.isRight(), isTrue, reason: 'the fixture itself');
    await repo.closeSpace();
  }

  group('create accounting', () {
    test(
      'a new space preserves nine failures and the next miss destroys',
      () async {
        final repo = repository();
        for (var i = 0; i < destructionThreshold - 1; i++) {
          expect((await repo.open(bytesOf('miss $i'))).isLeft(), isTrue);
        }
        expect(state.load().failures, 9);
        expect((await repo.create(bytesOf('new'))).isRight(), isTrue);
        expect(state.load().failures, 9);
        expect(keystore.destroyCalls, 0);
        await repo.closeSpace();

        expect((await repo.open(bytesOf('miss'))).isLeft(), isTrue);
        expect(keystore.destroyCalls, 1);
        expect(keystore.liveAtDestroy, [0]);
      },
    );

    test('a refused create neither increments nor clears the run', () async {
      final repo = repository();
      expect((await repo.open(bytesOf('miss'))).isLeft(), isTrue);
      expect(state.load().failures, 1);
      // The unreadable bitmap takes the exhausted-reserve path.
      keystore.generation++;
      expect((await repo.create(bytesOf('new'))).isLeft(), isTrue);
      expect(state.load().failures, 1);
      expect(keystore.destroyCalls, 0);
      expect(source.live, 0);
    });

    test(
      'opening an existing space through create still resets the run',
      () async {
        await createSpace('existing');
        final repo = repository();
        expect((await repo.open(bytesOf('miss'))).isLeft(), isTrue);
        expect(state.load().failures, 1);
        expect((await repo.create(bytesOf('existing'))).isRight(), isTrue);
        expect(state.load().failures, 0);
        await repo.closeSpace();
      },
    );
  });

  group('tap accounting', () {
    test('a successful tap separates two runs of nine misses', () async {
      await createSpace('owner');
      final repo = repository();
      Future<void> nineMisses() async {
        for (var i = 0; i < destructionThreshold - 1; i++) {
          expect((await repo.open(bytesOf('miss $i'))).isLeft(), isTrue);
        }
        expect(state.load().failures, 9);
        expect(keystore.destroyCalls, 0);
      }

      await nineMisses();
      expect((await repo.open(bytesOf('owner'))).isRight(), isTrue);
      expect(state.load().failures, 0);
      await repo.closeSpace();
      await nineMisses();
    });

    test('a cancelled tap preserves the count until a session opens', () async {
      await createSpace('owner');
      final repo = repository();
      expect((await repo.open(bytesOf('miss'))).isLeft(), isTrue);
      expect(state.load().failures, 1);

      // Close after the epoch snapshot, before the real search returns.
      source.duringOpen = repo.closeSpace;
      expect((await repo.open(bytesOf('owner'))).isLeft(), isTrue);
      expect(repo.openedSpace, isNull);
      expect(source.live, 0);
      expect(state.load().failures, 1);

      source.duringOpen = null;
      expect((await repo.open(bytesOf('owner'))).isRight(), isTrue);
      expect(state.load().failures, 0);
      await repo.closeSpace();
    });
  });

  group('what reaches ten', () {
    test('the RIGHT secret on a space whose chain will not walk is never a '
        'guess — ten of them destroy nothing', () async {
      const secret = 'правильний секрет';

      // Since the fallback, one dead chain under a live root opens the
      // generation before it (`chain_fallback_test.dart`), which ends the run
      // rather than counting it.
      final repo0 = repository();
      expect((await repo0.create(bytesOf(secret))).isRight(), isTrue);
      final createdHead = repo0.openedSpace!.root.indexHead;
      await repo0.closeSpace();

      // Tear the chains: each head block becomes bytes no key opens. The root
      // still authenticates — this is a damaged space, not a wrong secret.
      final space = await openDirectly(secret);
      expect(space, isNotNull, reason: 'the premise: the root authenticates');
      final liveHead = space!.root.indexHead;
      space.dispose();
      final raf = location.containerFile.openSync(mode: FileMode.append);
      for (final head in <int>{createdHead, liveHead}) {
        raf
          ..setPositionSync(head * blockBytes)
          ..writeFromSync(
            List<int>.generate(blockBytes, (_) => Random.secure().nextInt(256)),
          );
      }
      raf.closeSync();

      final repo = repository();
      for (final miss in ['miss one', 'miss two']) {
        expect((await repo.open(bytesOf(miss))).isLeft(), isTrue);
      }
      expect(state.load().failures, 2);
      for (var i = 0; i < destructionThreshold; i++) {
        expect((await repo.open(bytesOf(secret))).isLeft(), isTrue);
        expect(state.load().failures, 2);
      }

      expect(
        keystore.destroyCalls,
        0,
        reason:
            'the user typed their own secret ten times at a damaged '
            'space and the installation destroyed itself — data loss from a '
            'defect, not from somebody else\'s fingers',
      );
      expect(
        await openDirectly(secret),
        isNotNull,
        reason: 'the root is still there to be recovered from',
      );
    });
  });

  group('a fault during the search is not a guess', () {
    const nine = DestructionState(failures: 9, destroying: false);

    /// Reads one open of [secret] makes inside the search, on this container.
    Future<int> searchReads(String secret) async {
      final handle = _Counted(
        await ContainerFile.openRead(location.containerFile),
        source,
      );
      final key = allocator.allocate(bytesOf(secret).length);
      key.bytes.setAll(0, bytesOf(secret));
      source.live++;
      final space = await openerOf().open(container: handle, secret: key);
      expect(space, isNotNull, reason: 'the premise: this secret opens');
      space!.dispose();
      key.dispose();
      await handle.close();
      return handle._reads;
    }

    final faults = <String, Future<void> Function(int times)>{
      'the hardware key refuses': (times) async => keystore
        ..refusing = KeystoreAlias.hardware
        ..refusals = times,
      'the burn key refuses': (times) async => keystore
        ..refusing = KeystoreAlias.burn
        ..refusals = times,
      'memory for Argon2id is refused': (times) async =>
          crypto.refusals = times,
      'the first block read fails': (times) async => source.failingRead = 1,
      'the last read fails, after the space was found': (times) async =>
          source.failingRead = await searchReads('власник'),
    };

    for (final MapEntry(key: name, value: break_) in faults.entries) {
      test('the right secret at nine — $name', () async {
        await createSpace('власник');
        state.save(nine);
        final repo = repository();

        await break_(1);
        expect((await repo.open(bytesOf('власник'))).isLeft(), isTrue);
        expect(
          keystore.destroyCalls,
          0,
          reason:
              'the user typed their own secret, the device faltered, and '
              'everything was destroyed',
        );
        expect(state.load(), nine, reason: 'neither counted nor cleared');

        source.failingRead = null;
        expect((await repo.open(bytesOf('власник'))).isRight(), isTrue);
        expect(state.load().failures, 0);
        await repo.closeSpace();
      });
    }

    test(
      'ten faults in a row count nothing, and ten misses still destroy',
      () async {
        await createSpace('власник');
        final repo = repository();
        keystore
          ..refusing = KeystoreAlias.hardware
          ..refusals = destructionThreshold;
        for (var i = 0; i < destructionThreshold; i++) {
          expect((await repo.open(bytesOf('власник'))).isLeft(), isTrue);
        }
        expect(keystore.refusals, 0, reason: 'the premise: each one faulted');
        expect(state.load().failures, 0);
        expect(keystore.destroyCalls, 0);

        for (var i = 0; i < destructionThreshold; i++) {
          expect((await repo.open(bytesOf('чужий $i'))).isLeft(), isTrue);
        }
        expect(keystore.destroyCalls, 1, reason: 'the control');
      },
    );
  });

  group('a successful entry ends the run although the file fails then '
      '', () {
    test(
      'nine, the right secret, one slip — and everything is still there',
      () async {
        await createSpace('власник');
        state.save(const DestructionState(failures: 9, destroying: false));
        final repo = repository();
        // After the attempt has read the file, before it resets the count.
        source.duringOpen = () async =>
            Process.runSync('chmod', ['000', location.attemptsFile]);

        expect((await repo.open(bytesOf('власник'))).isRight(), isTrue);
        await repo.closeSpace();
        source.duringOpen = null;
        Process.runSync('chmod', ['644', location.attemptsFile]);

        expect((await repo.open(bytesOf('описка'))).isLeft(), isTrue);
        expect(
          keystore.destroyCalls,
          0,
          reason: 'the nine from before the entry made this slip the tenth',
        );
        expect((await repo.open(bytesOf('власник'))).isRight(), isTrue);
        await repo.closeSpace();
      },
    );
  });

  group('a successful entry ends the run by every other road too '
      '', () {
    void deny(String path) {
      Process.runSync('chmod', ['000', path]);
      expect(
        () => File(path).readAsBytesSync(),
        throwsA(isA<PathAccessException>()),
        reason: 'the premise; root reads everything',
      );
    }

    void allow(String path) => Process.runSync('chmod', ['644', path]);

    /// One slip after the entry: nothing is destroyed, the slip counts as the
    /// first, and the space still opens.
    Future<void> oneSlipCostsNothing(SpaceRepositoryImpl repo) async {
      expect((await repo.open(bytesOf('описка'))).isLeft(), isTrue);
      expect(keystore.destroyCalls, 0, reason: 'the slip was the tenth');
      expect(state.load().failures, 1, reason: 'armed, and it is the first');
      expect((await repo.open(bytesOf('власник'))).isRight(), isTrue);
      await repo.closeSpace();
    }

    for (final longPress in [false, true]) {
      test('the choices file cannot be read during the entry, by '
          '${longPress ? 'a long press' : 'a tap'}', () async {
        await createSpace('власник');
        state.save(const DestructionState(failures: 9, destroying: false));
        final repo = repository();
        source.duringOpen = () async => deny(location.settingsFile);

        final entered = longPress
            ? await repo.create(bytesOf('власник'))
            : await repo.open(bytesOf('власник'));
        expect(entered.isRight(), isTrue);
        await repo.closeSpace();
        source.duringOpen = null;
        allow(location.settingsFile);

        await oneSlipCostsNothing(repo);
      });
    }

    test('the counter file comes back during the session, and the process '
        'ends after it', () async {
      await createSpace('власник');
      state.save(const DestructionState(failures: 9, destroying: false));
      // A launch that never managed to read it.
      state = DestructionStateStore(location: location);
      final repo = repository();
      deny(location.attemptsFile);
      expect((await repo.open(bytesOf('власник'))).isRight(), isTrue);
      allow(location.attemptsFile);
      await repo.closeSpace();

      // The next launch knows nothing but the file.
      state = DestructionStateStore(location: location);
      await oneSlipCostsNothing(repository());
    });
  });

  group('while a destruction is owed, nothing opens', () {
    test('a ten saved before the marker is paid by the next attempt — the '
        'right secret does not open the old container', () async {
      const secret = 'секрет, що мав зникнути';
      await createSpace(secret);
      // The death between saving the tenth failure and writing the marker.
      state.save(const DestructionState(failures: 10, destroying: false));

      final result = await repository().open(bytesOf(secret));

      expect(
        result.isLeft(),
        isTrue,
        reason: 'the threshold was reached, and the space still opened',
      );
      expect(keystore.destroyCalls, 1);
      expect(location.hasContainer(), isTrue, reason: 'a fresh container');
      expect(await openDirectly(secret), isNull);
      expect(
        state.load(),
        const DestructionState(failures: 1, destroying: false),
        reason:
            'the debt is paid and cleared; the attempt then ran against '
            'the new container, where this secret opens nothing — one '
            'ordinary failure of a new run',
      );
    });
  });

  group('the destruction runs under no handle of the attempt', () {
    test(
      'the tenth wrong secret closes its own handle before the key goes',
      () async {
        await createSpace('власник');
        final repo = repository();
        for (var i = 0; i < destructionThreshold; i++) {
          expect((await repo.open(bytesOf('чужий $i'))).isLeft(), isTrue);
        }

        expect(keystore.destroyCalls, 1, reason: 'the premise: ten destroyed');
        expect(
          keystore.liveAtDestroy,
          [0],
          reason:
              'the attempt\'s own write handle was still open while the '
              'file under it was overwritten, unlinked and re-created',
        );
        expect(source.live, 0);
      },
    );
  });
}
