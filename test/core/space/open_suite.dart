/// The timing invariants are the reason this suite has a device twin.
library;

import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/root_block.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fixture_container.dart';
import '../../support/recording_codec.dart';

/// Keeps every plaintext a tag let through, to see what became of it.
class _KeepsPlaintext extends CryptoPrimitives {
  _KeepsPlaintext(super.sodium);

  final List<Uint8List> opened = <Uint8List>[];

  @override
  Uint8List? open({
    required SecureKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
  }) {
    final plaintext = super.open(
      key: key,
      nonce: nonce,
      ciphertext: ciphertext,
    );
    if (plaintext != null) opened.add(plaintext);
    return plaintext;
  }
}

/// A container that throws on one chosen block read — the fault that arrives
/// after a search has already found something.
class _ThrowsOnRead implements ContainerFile {
  _ThrowsOnRead(this._inner, {this.failAt});

  final ContainerFile _inner;

  /// 1-based index of the read that throws; `null` counts and never throws.
  final int? failAt;
  int reads = 0;

  @override
  ContainerGeometry get geometry => _inner.geometry;

  @override
  String get path => _inner.path;

  @override
  int get blocksRead => _inner.blocksRead;

  @override
  Future<Uint8List> readBlock(int index) {
    reads++;
    if (reads == failAt) {
      throw const FileSystemException('the read failed');
    }
    return _inner.readBlock(index);
  }

  @override
  Future<Uint8List> readSalt() => _inner.readSalt();

  @override
  Future<void> writeBlock(int index, Uint8List bytes) =>
      _inner.writeBlock(index, bytes);

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() => _inner.close();
}

/// A Keystore stand-in whose HMAC is deterministic and needs no device.
class _StubKeystore implements Keystore {
  _StubKeystore(this._allocator);

  final SecureKeyAllocator _allocator;
  final List<KeystoreAlias> asked = <KeystoreAlias>[];
  bool unavailable = false;

  /// Throws on the [n]th call for [alias] (1-based), counted from when this is
  /// set — the fault a later KEK candidate meets after an earlier one found a
  /// root.
  bool Function(KeystoreAlias alias, int n)? failWhen;
  final Map<KeystoreAlias, int> _calls = <KeystoreAlias, int>{};

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    if (unavailable) throw const KeystoreUnavailable();
    final n = _calls[alias] = (_calls[alias] ?? 0) + 1;
    if (failWhen?.call(alias, n) ?? false) throw const KeystoreUnavailable();
    asked.add(alias);
    final key = _allocator.allocate(32);
    for (var i = 0; i < 32; i++) {
      key.bytes[i] = (data[i % data.length] + alias.index * 31 + i) & 0xFF;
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
  Future<void> replaceAllKeys() async {}

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) =>
      hmac(alias: KeystoreAlias.device, data: Uint8List(4));
}

void runOpenSuite({bool timingOnDevice = false}) {
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late RootLocator locator;
  late Directory tmp;
  late _StubKeystore keystore;
  late KekDeriver kekDeriver;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    locator = RootLocator(crypto: crypto, allocator: allocator);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_open');
    keystore = _StubKeystore(allocator);
    kekDeriver = KekDeriver(
      crypto: crypto,
      allocator: allocator,
      keystore: keystore,
    );
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  SecureKey secretOf(String text) {
    // UTF-8, the production encoding of a typed secret — not `codeUnits`, which
    // agrees only while every test secret stays ASCII.
    final bytes = Uint8List.fromList(utf8.encode(text));
    final key = allocator.allocate(bytes.length);
    key.bytes.setAll(0, bytes);
    return key;
  }

  /// Derives the KEK the opener will derive, so a fixture can be built at the
  /// position that KEK computes. Passphrase-only + ordinary.
  Future<SecureKey> kekFor(
    String secret,
    Uint8List salt, {
    ClassVariant classVariant = ClassVariant.ordinary,
    HardwareVariant hardware = HardwareVariant.passphraseOnly,
  }) async {
    final s = secretOf(secret);
    final argonOut = allocator.allocate(32);
    try {
      crypto.argon2id(
        secret: s,
        salt: salt,
        profile: Argon2Profile.p0,
        out: argonOut,
      );
      return await kekDeriver.derive(
        argonOut: argonOut,
        hardware: hardware,
        classVariant: classVariant,
      );
    } finally {
      argonOut.dispose();
      s.dispose();
    }
  }

  /// [realSleep] is not a convenience — without it the envelope does not run.
  /// The default `sleep` here records the requested remainder and returns
  /// immediately, which is right for asserting the arithmetic and wrong for
  /// asserting wall-clock time.
  SpaceOpener openerWith({
    Duration budget = Duration.zero,
    Future<void> Function()? onBurn,
    void Function(Duration)? recordSleep,
    bool realSleep = false,
    BlockOpener? codecOverride,
  }) => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver,
    locator: locator,
    codec: codecOverride ?? codec,
    burnClassKeys: onBurn ?? () async {},
    budget: budget,
    sleep: realSleep ? null : (d) async => recordSleep?.call(d),
  );

  // The duress branch.

  group('opening through a duress root', () {
    final salt = Uint8List.fromList(
      List<int>.generate(saltBytes, (i) => 40 + i),
    );
    const everyday = 'щоденний секрет';
    const duress = 'аварійний секрет';

    Future<({ContainerFile container, SecureKey dek})> duressFixture({
      ClassVariant spaceClass = ClassVariant.ordinary,
      HardwareVariant hardware = HardwareVariant.passphraseOnly,
      Uint8List? target,
    }) async {
      final kek = await kekFor(
        everyday,
        salt,
        classVariant: spaceClass,
        hardware: hardware,
      );
      final kek2 = await kekFor(duress, salt, hardware: hardware);
      final dek = secretOf('fedcba9876543210fedcba9876543210');
      addTearDown(kek.dispose);
      addTearDown(kek2.dispose);
      addTearDown(dek.dispose);

      final fixture =
          await FixtureBuilder(
            crypto: crypto,
            allocator: allocator,
            codec: codec,
            locator: locator,
          ).build(
            file: File('${tmp.path}/duress.bin'),
            kek: kek,
            dek: dek,
            salt: salt,
            spaceFlags:
                (spaceClass == ClassVariant.burn ? 0x02 : 0) |
                (hardware == HardwareVariant.bound ? 0x01 : 0),
            duressKek: kek2,
            duressTarget: target,
            duressHardwareBound: hardware == HardwareVariant.bound,
          );
      expect(fixture.duressPosition, isNotNull);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);
      return (container: container, dek: dek);
    }

    /// A duress open does more work than an ordinary one: the burn, then a
    /// second `LOCATE_ROOT` under the everyday KEK. Both sit inside the
    /// envelope, and this measures that the envelope absorbs them.
    test(
      'a duress open, an everyday open and a wrong secret take the same '
      'wall-clock time',
      () async {
        final f = await duressFixture();
        var burns = 0;
        final opener = openerWith(
          budget: SpaceOpener.openTimeBudget,
          realSleep: true,
          onBurn: () async {
            burns++;
            await Future<void>.delayed(const Duration(milliseconds: 70));
          },
        );

        /// One timed open, and what it did.
        Future<Duration> timeOf(
          String secret, {
          required bool opens,
          required int burnsAfter,
        }) async {
          final key = secretOf(secret);
          try {
            final watch = Stopwatch()..start();
            final s = await opener.open(container: f.container, secret: key);
            watch.stop();
            try {
              if (opens) {
                expect(s, isNotNull, reason: '"$secret" must open');
                expect(
                  s!.dek.bytes,
                  f.dek.bytes,
                  reason: 'the everyday space, whichever secret opened it',
                );
                expect(s.root.flags.duressRoot, isFalse);
              } else {
                expect(s, isNull, reason: '"$secret" must not open');
              }
              expect(
                burns,
                burnsAfter,
                reason:
                    'burns after "$secret": the duress open burns, '
                    'nothing else does',
              );
            } finally {
              s?.dispose();
            }
            return watch.elapsed;
          } finally {
            key.dispose();
          }
        }

        final measured = <String, List<Duration>>{
          'duress': <Duration>[],
          'everyday': <Duration>[],
          'wrong': <Duration>[],
        };
        for (var round = 0; round < 3; round++) {
          measured['duress']!.add(
            await timeOf(duress, opens: true, burnsAfter: round + 1),
          );
          measured['everyday']!.add(
            await timeOf(everyday, opens: true, burnsAfter: round + 1),
          );
          measured['wrong']!.add(
            await timeOf('не той секрет', opens: false, burnsAfter: round + 1),
          );
        }
        // ignore: avoid_print
        print(
          ' open timings (ms): ${measured.map((k, v) => MapEntry(k, v.map((d) => d.inMilliseconds).toList()))}',
        );

        final all = measured.values.expand((v) => v).toList();
        for (final d in all) {
          expect(
            d,
            greaterThanOrEqualTo(SpaceOpener.openTimeBudget),
            reason: 'an open returned before the envelope closed',
          );
        }
        final spread =
            all.reduce((a, b) => a > b ? a : b) -
            all.reduce((a, b) => a < b ? a : b);
        expect(
          spread,
          lessThan(const Duration(milliseconds: 400)),
          reason: 'a duress open is distinguishable by time: spread $spread',
        );
      },
      timeout: const Timeout(Duration(minutes: 5)),
      skip: timingOnDevice ? false : 'wall-clock time is asserted on device',
    );

    test('the everyday space opens, with its own DEK, and the class burns '
        'exactly once', () async {
      final f = await duressFixture();
      var burns = 0;

      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      final space = await openerWith(
        onBurn: () async => burns++,
      ).open(container: f.container, secret: secret);

      expect(space, isNotNull);
      addTearDown(space!.dispose);
      expect(burns, 1);
      expect(
        space.dek.bytes,
        f.dek.bytes,
        reason: 'the space behind the pointer, not the pointer\'s bytes',
      );
      expect(
        space.root.flags.duressRoot,
        isFalse,
        reason:
            'what comes back describes the everyday root, so a session '
            'begun here commits the everyday chain',
      );
      expect(space.root.generation, greaterThan(0));
    });

    // Without it the duress open returns while the burn is still running — the
    // space on screen before the class key is gone — and every counter here
    // would still read one burn.
    test('the open waits for the burn to finish before it returns '
        '', () async {
      final f = await duressFixture();
      final started = Completer<void>();
      final release = Completer<void>();
      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      var returned = false;
      final opening =
          openerWith(
            onBurn: () {
              started.complete();
              return release.future;
            },
          ).open(container: f.container, secret: secret).then((s) {
            returned = true;
            return s;
          });

      await started.future;
      // Long enough for the whole follow — no Argon2id in it, one locate — to
      // finish if nothing waits on the burn.
      await Future<void>.delayed(const Duration(seconds: 1));
      expect(
        returned,
        isFalse,
        reason: 'the open returned while the burn was still running',
      );

      release.complete();
      final space = await opening;
      expect(space, isNotNull);
      space!.dispose();
    });

    test('the negative control: the everyday secret opens the same space and '
        'burns nothing', () async {
      final f = await duressFixture();
      var burns = 0;

      final secret = secretOf(everyday);
      addTearDown(secret.dispose);
      final space = await openerWith(
        onBurn: () async => burns++,
      ).open(container: f.container, secret: secret);

      expect(space, isNotNull);
      addTearDown(space!.dispose);
      expect(space.dek.bytes, f.dek.bytes);
      expect(burns, 0);
    });

    test('a pointer to nothing fails like a wrong secret — and the burn has '
        'already happened', () async {
      final f = await duressFixture(
        target: Uint8List.fromList(List<int>.filled(32, 0x5A)),
      );
      var burns = 0;

      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      expect(
        await openerWith(
          onBurn: () async => burns++,
        ).open(container: f.container, secret: secret),
        isNull,
      );
      expect(
        burns,
        1,
        reason:
            'typing the duress secret is the intent; the '
            'burn does not wait for the space to be found',
      );
    });

    test('only a finished search that authenticated nothing is a miss '
        '', () async {
      Future<OpenAttempt> attempt(ContainerFile container, String text) async {
        final secret = secretOf(text);
        try {
          return await openerWith().attempt(
            container: container,
            secret: secret,
          );
        } finally {
          secret.dispose();
        }
      }

      // The duress root is real, its target is not.
      final f = await duressFixture(
        target: Uint8List.fromList(List<int>.filled(32, 0x5A)),
      );
      final right = await attempt(f.container, everyday);
      addTearDown(() => right.space?.dispose());
      expect(right.space, isNotNull);
      expect(right.missed, isFalse);

      final wrong = await attempt(f.container, 'не той секрет');
      expect(wrong.space, isNull);
      expect(wrong.missed, isTrue, reason: 'the control: this is a guess');

      final stranded = await attempt(f.container, duress);
      expect(stranded.space, isNull);
      expect(
        stranded.missed,
        isFalse,
        reason: 'a root authenticated under this secret, so it was not wrong',
      );

      keystore.unavailable = true;
      addTearDown(() => keystore.unavailable = false);
      for (final text in [everyday, 'не той секрет']) {
        final faulted = await attempt(f.container, text);
        expect(faulted.space, isNull);
        expect(
          faulted.missed,
          isFalse,
          reason: 'the search did not finish, so it says nothing of "$text"',
        );
      }
    });

    test('a pointer to a burn-class space is not followed — its KEK needs no '
        'burn_key, so following it would outlive the burn', () async {
      final f = await duressFixture(spaceClass: ClassVariant.burn);

      // The premise: the burn-class space is really there and really opens.
      final own = secretOf(everyday);
      addTearDown(own.dispose);
      final direct = await openerWith().open(
        container: f.container,
        secret: own,
      );
      expect(
        direct,
        isNotNull,
        reason: 'the premise of this test did not hold',
      );
      addTearDown(direct!.dispose);
      expect(direct.root.flags.burnClass, isTrue);

      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      var burns = 0;
      expect(
        await openerWith(
          onBurn: () async => burns++,
        ).open(container: f.container, secret: secret),
        isNull,
      );
      expect(burns, 1);
    });

    test('a later KEK candidate that throws after the duress root was found '
        'still burns — once', () async {
      // Candidates run bound/burn, bound/ordinary, passphrase/burn,
      // passphrase/ordinary. A bound duress root is found at the second; the
      // burn-class HMAC of the third throws.
      final f = await duressFixture(hardware: HardwareVariant.bound);
      keystore.failWhen = (alias, n) => alias == KeystoreAlias.burn && n == 2;
      addTearDown(() => keystore.failWhen = null);

      var burns = 0;
      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      final before = allocator.liveCount;
      expect(
        await openerWith(
          onBurn: () async => burns++,
        ).open(container: f.container, secret: secret),
        isNull,
        reason: 'the throw still fails the open like any wrong secret',
      );
      expect(burns, 1);
      // The find survived its own candidate and died with a later one: the
      // search's `catch` is the only thing that frees it.
      expect(allocator.liveCount, before);
    });

    Future<int> readsOf(ContainerFile container, String secret) async {
      final counting = _ThrowsOnRead(container);
      final key = secretOf(secret);
      final space = await openerWith().open(container: counting, secret: key);
      key.dispose();
      space?.dispose();
      return counting.reads;
    }

    test('a read that throws after the space was found frees every key it '
        'had made', () async {
      final f = await duressFixture();
      final last = await readsOf(f.container, everyday);

      final secret = secretOf(everyday);
      addTearDown(secret.dispose);
      final before = allocator.liveCount;
      expect(
        await openerWith().open(
          container: _ThrowsOnRead(f.container, failAt: last),
          secret: secret,
        ),
        isNull,
      );
      expect(
        allocator.liveCount,
        before,
        reason:
            'measured before teardown\'s disposeAll, which would free '
            'exactly what this is looking for',
      );
    });

    test('a read that throws inside the pointer\'s follow frees every key, '
        'and the burn has run', () async {
      final f = await duressFixture();
      final last = await readsOf(f.container, duress);

      var burns = 0;
      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      final before = allocator.liveCount;
      expect(
        await openerWith(onBurn: () async => burns++).open(
          container: _ThrowsOnRead(f.container, failAt: last),
          secret: secret,
        ),
        isNull,
      );
      expect(burns, 1);
      expect(allocator.liveCount, before);
    });

    test('a burn that throws changes nothing the user sees', () async {
      final f = await duressFixture();
      final secret = secretOf(duress);
      addTearDown(secret.dispose);
      final space = await openerWith(
        onBurn: () async => throw const KeystoreUnavailable(),
      ).open(container: f.container, secret: secret);

      expect(space, isNotNull);
      addTearDown(space!.dispose);
      expect(space.dek.bytes, f.dek.bytes);
    });
  });

  // What a root carries is wiped on every path out.

  group('a tag that holds under this secret is never a miss', () {
    /// Reseals every root of a real space with [damage] done to its header.
    Future<ContainerFile> withHeader(
      String name,
      void Function(Uint8List payload) damage,
    ) async {
      final salt = Uint8List.fromList(List<int>.filled(saltBytes, 12));
      final kek = await kekFor('власник', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);
      final fixture =
          await FixtureBuilder(
            crypto: crypto,
            allocator: allocator,
            codec: codec,
            locator: locator,
          ).build(
            file: File('${tmp.path}/$name.bin'),
            kek: kek,
            dek: dek,
            salt: salt,
          );
      final bytes = fixture.file.readAsBytesSync();
      var resealed = 0;
      for (final probe in locator.candidates()) {
        final position = locator.positionFor(
          kek: kek,
          geometry: fixture.geometry,
          generation: probe.generation,
          probe: probe.probe,
        );
        final key = locator.keyFor(
          kek: kek,
          generation: probe.generation,
          probe: probe.probe,
        );
        final at = fixture.geometry.offsetOf(position);
        final nonce = Uint8List.fromList(bytes.sublist(at, at + nonceBytes));
        final payload = crypto.open(
          key: key,
          nonce: nonce,
          ciphertext: Uint8List.fromList(
            bytes.sublist(at + nonceBytes, at + blockBytes),
          ),
        );
        if (payload != null) {
          damage(payload);
          bytes.setAll(
            at + nonceBytes,
            crypto.seal(key: key, nonce: nonce, plaintext: payload),
          );
          resealed++;
        }
        key.dispose();
      }
      expect(resealed, 2, reason: 'the premise: both generations');
      fixture.file.writeAsBytesSync(bytes);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);
      return container;
    }

    final headers = <String, void Function(Uint8List)>{
      'a block type this build does not know': (p) => p[0] = 254,
      'a length past the end of the block': (p) => p.fillRange(4, 8, 0xFF),
    };
    for (final MapEntry(key: name, value: damage) in headers.entries) {
      test(name, () async {
        final container = await withHeader('header', damage);
        final seen = _KeepsPlaintext(LibsodiumBindings.open());
        final opener = openerWith(codecOverride: BlockCodec(crypto: seen));

        final right = secretOf('власник');
        addTearDown(right.dispose);
        final attempt = await opener.attempt(
          container: container,
          secret: right,
        );
        expect(attempt.space, isNull);
        expect(attempt.missed, isFalse, reason: 'the secret was right');
        expect(seen.opened, hasLength(2));
        for (final payload in seen.opened) {
          expect(isWiped(payload), isTrue, reason: 'it carried a real DEK');
        }

        final wrong = secretOf('не власник');
        addTearDown(wrong.dispose);
        final miss = await opener.attempt(container: container, secret: wrong);
        expect(miss.missed, isTrue, reason: 'the control');
      });
    }
  });

  group('a root that authenticated is wiped, whatever became of it '
      '', () {
    Future<RecordingCodec> openRefused({
      required String name,
      int formatVersion = RootBlock.currentVersion,
      int spaceFlags = 0,
    }) async {
      final salt = Uint8List.fromList(List<int>.filled(saltBytes, 11));
      final kek = await kekFor('refused', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);
      final fixture =
          await FixtureBuilder(
            crypto: crypto,
            allocator: allocator,
            codec: codec,
            locator: locator,
          ).build(
            file: File('${tmp.path}/$name.bin'),
            kek: kek,
            dek: dek,
            salt: salt,
            formatVersion: formatVersion,
            spaceFlags: spaceFlags,
          );
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      final recording = RecordingCodec(crypto: crypto);
      final secret = secretOf('refused');
      addTearDown(secret.dispose);
      expect(
        await openerWith(
          codecOverride: recording,
        ).open(container: container, secret: secret),
        isNull,
        reason: 'the premise: this root is refused like a wrong secret',
      );
      expect(
        recording.roots,
        hasLength(2),
        reason:
            'the premise: both generations authenticated before they '
            'were refused — otherwise nothing here carried a DEK',
      );
      return recording;
    }

    test('a root of a version this build does not read', () async {
      final recording = await openRefused(name: 'v1', formatVersion: 1);
      for (final root in recording.roots) {
        expect(
          isWiped(root.body),
          isTrue,
          reason:
              'a v1 root carries a real DEK, and the refusal path '
              'continued past the only wipe',
        );
      }
    });

    test('a root whose flags are incoherent (burn class and duress)', () async {
      final recording = await openRefused(name: 'flags', spaceFlags: 0x06);
      for (final root in recording.roots) {
        expect(isWiped(root.body), isTrue);
      }
    });

    test('a duress open wipes the root that carried the target KEK, and the '
        'target\'s own roots', () async {
      final salt = Uint8List.fromList(
        List<int>.generate(saltBytes, (i) => 90 + i),
      );
      final kek = await kekFor('щоденний', salt);
      final kek2 = await kekFor('аварійний', salt);
      final dek = secretOf('fedcba9876543210fedcba9876543210');
      addTearDown(kek.dispose);
      addTearDown(kek2.dispose);
      addTearDown(dek.dispose);
      final fixture =
          await FixtureBuilder(
            crypto: crypto,
            allocator: allocator,
            codec: codec,
            locator: locator,
          ).build(
            file: File('${tmp.path}/duress-wipe.bin'),
            kek: kek,
            dek: dek,
            salt: salt,
            duressKek: kek2,
          );
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      final recording = RecordingCodec(crypto: crypto);
      final secret = secretOf('аварійний');
      addTearDown(secret.dispose);
      final space = await openerWith(
        codecOverride: recording,
      ).open(container: container, secret: secret);
      expect(space, isNotNull, reason: 'the premise: the pointer was followed');
      addTearDown(space!.dispose);
      expect(space.dek.bytes, dek.bytes);
      expect(
        recording.roots,
        hasLength(3),
        reason: 'the premise: one duress root and the target\'s two',
      );
      for (final root in recording.roots) {
        expect(isWiped(root.body), isTrue);
      }
    });
  });

  group('a derived KEK always has an owner', () {
    test(
      'a visit that throws ends the ladder, and no key is left live',
      () async {
        final argonOut = allocator.allocate(32);
        argonOut.bytes.fillRange(0, 32, 0x3C);
        addTearDown(argonOut.dispose);
        final before = allocator.liveCount;

        var visits = 0;
        await expectLater(
          kekDeriver.forEachCandidate(
            argonOut: argonOut,
            visit: (candidate) async {
              visits++;
              try {
                if (visits == 2) throw StateError('the probe failed');
              } finally {
                candidate.kek.dispose();
              }
            },
          ),
          throwsStateError,
        );

        expect(visits, 2, reason: 'nothing is derived after the throw');
        expect(
          allocator.liveCount,
          before,
          reason:
              'every KEK derived was handed to a visit, and each visit '
              'disposed its own — none was derived and left without an owner',
        );
      },
    );
  });

  group('OPEN_SPACE', () {
    test('a space written under a derived KEK opens, and the DEK reaches '
        'native memory', () async {
      final salt = Uint8List.fromList(List<int>.generate(saltBytes, (i) => i));
      final kek = await kekFor('correct horse', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);

      final fixture = await FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      ).build(file: File('${tmp.path}/c.bin'), kek: kek, dek: dek, salt: salt);

      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      final secret = secretOf('correct horse');
      addTearDown(secret.dispose);
      final space = await openerWith().open(
        container: container,
        secret: secret,
      );

      expect(space, isNotNull);
      addTearDown(space!.dispose);
      expect(space.dek.bytes, dek.bytes);
      expect(space.hardware, HardwareVariant.passphraseOnly);
      expect(space.classVariant, ClassVariant.ordinary);
      expect(
        space.root.dek.every((b) => b == 0),
        isTrue,
        reason:
            'the DEK was left in the decrypted payload on the Dart heap. '
            'root_block.dart says the caller copies it into a SecureKey and '
            'wipes the payload — this is that caller',
      );
    });

    test('the loser\'s KEK is the winner\'s, and freeing the loser leaves '
        'it alive', () async {
      // `FixtureBuilder` puts generation 1 at slot g0 and generation 2 at g1,
      // and `_probeAll` walks g0 first, so the first find becomes a loser under
      // the same KEK candidate as the winner — the ordinary case after any
      // commit.
      final salt = Uint8List.fromList(List<int>.generate(saltBytes, (i) => i));
      final kek = await kekFor('два покоління', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);
      final fixture = await FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      ).build(file: File('${tmp.path}/g.bin'), kek: kek, dek: dek, salt: salt);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      final secret = secretOf('два покоління');
      addTearDown(secret.dispose);
      final space = await openerWith().open(
        container: container,
        secret: secret,
      );
      expect(space, isNotNull);
      addTearDown(space!.dispose);
      expect(space.root.generation, 2, reason: 'the premise: g1 won over g0');

      expect(
        space.kek.bytes,
        kek.bytes,
        reason: 'the winner\'s KEK was freed with the loser',
      );
      expect(
        () => locator.positionFor(
          kek: space.kek,
          geometry: container.geometry,
          generation: 0,
          probe: 0,
        ),
        returnsNormally,
        reason: 'the next derivation from the winner\'s KEK is the commit\'s',
      );
    });

    test('a wrong secret returns null, and null carries nothing', () async {
      final salt = Uint8List.fromList(List<int>.filled(saltBytes, 7));
      final kek = await kekFor('right', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);

      final fixture = await FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      ).build(file: File('${tmp.path}/c.bin'), kek: kek, dek: dek, salt: salt);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      final wrong = secretOf('wrong');
      addTearDown(wrong.dispose);
      expect(
        await openerWith().open(container: container, secret: wrong),
        isNull,
      );
    });

    test('an unavailable Keystore is the same event as a wrong secret '
        '', () async {
      final salt = Uint8List.fromList(List<int>.filled(saltBytes, 3));
      final kek = await kekFor('s', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);
      final fixture = await FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      ).build(file: File('${tmp.path}/c.bin'), kek: kek, dek: dek, salt: salt);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      keystore.unavailable = true;
      final secret = secretOf('s');
      addTearDown(secret.dispose);
      expect(
        await openerWith().open(container: container, secret: secret),
        isNull,
        reason:
            'a device whose Keystore is gone must fail exactly as a wrong '
            'secret does — not throw, not return a different value',
      );
    });

    test('all four KEK variants are probed even when the first one hits '
        '', () async {
      final salt = Uint8List.fromList(List<int>.filled(saltBytes, 11));
      final kek = await kekFor('s', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);
      final fixture = await FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      ).build(file: File('${tmp.path}/c.bin'), kek: kek, dek: dek, salt: salt);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      keystore.asked.clear();
      final secret = secretOf('s');
      addTearDown(secret.dispose);
      final space = await openerWith().open(
        container: container,
        secret: secret,
      );
      addTearDown(() => space?.dispose());

      // bound×burn, bound×ordinary, passphrase×burn — three of the four need a
      // Keystore HMAC, and the bound ones need two.
      expect(
        keystore.asked.where((a) => a == KeystoreAlias.hardware).length,
        2,
        reason:
            'the hardware variants were skipped. A loop that stops early, or '
            'that skips a variant when no bound space exists, makes "this '
            'device has never bound a space" measurable from outside',
      );
      expect(keystore.asked.where((a) => a == KeystoreAlias.burn).length, 2);
    });

    /// `runOpenSuite` has carried a `timingOnDevice` parameter since the suite
    /// was written and nothing read it — a flag that reads as coverage and is
    /// not. `dart analyze` does not report an unused parameter, so nothing
    /// would ever have said so.
    group(
      'timing invariants, on device',
      () {
        Future<Duration> timeOf(Future<void> Function() body) async {
          final watch = Stopwatch()..start();
          await body();
          watch.stop();
          return watch.elapsed;
        }

        test('a right secret, a wrong secret, an absent space and a corrupt '
            'root take the same wall-clock time', () async {
          final salt = Uint8List(saltBytes)..fillRange(0, saltBytes, 0x5A);
          final kek = await kekFor('the real secret', salt);
          final dek = allocator.allocate(32);
          addTearDown(dek.dispose);
          dek.bytes.fillRange(0, 32, 0x11);

          final fixture = await FixtureBuilder(
            crypto: crypto,
            allocator: allocator,
            codec: codec,
            locator: locator,
          ).build(file: File('${tmp.path}/t.bin'), kek: kek, dek: dek);
          kek.dispose();

          final opener = openerWith(
            budget: SpaceOpener.openTimeBudget,
            realSleep: true,
          );
          final container = await ContainerFile.openWrite(fixture.file);
          addTearDown(container.close);

          final right = await timeOf(() async {
            final s = await opener.open(
              container: container,
              secret: secretOf('the real secret'),
            );
            s?.dispose();
          });
          final wrong = await timeOf(() async {
            final s = await opener.open(
              container: container,
              secret: secretOf('not the real secret'),
            );
            expect(s, isNull);
          });

          // An absent space: a container that never held one.
          final emptyFile = File('${tmp.path}/empty.bin')
            ..writeAsBytesSync(List<int>.filled(fixture.geometry.sizeBytes, 0));
          final empty = await ContainerFile.openWrite(emptyFile);
          addTearDown(empty.close);
          final absent = await timeOf(() async {
            final s = await opener.open(
              container: empty,
              secret: secretOf('the real secret'),
            );
            expect(s, isNull);
          });

          // A corrupt root: the live root's ciphertext flipped in place.
          final corruptFile = File('${tmp.path}/corrupt.bin')
            ..writeAsBytesSync(fixture.file.readAsBytesSync());
          final position = fixture.rootPositions[0]!;
          final bytes = corruptFile.readAsBytesSync();
          final offset = fixture.geometry.offsetOf(position) + nonceBytes + 4;
          bytes[offset] ^= 0xFF;
          corruptFile.writeAsBytesSync(bytes);
          final corrupt = await ContainerFile.openWrite(corruptFile);
          addTearDown(corrupt.close);
          final broken = await timeOf(() async {
            final s = await opener.open(
              container: corrupt,
              secret: secretOf('the real secret'),
            );
            expect(s, isNull);
          });

          final measured = <String, Duration>{
            'right': right,
            'wrong': wrong,
            'absent': absent,
            'corrupt': broken,
          };
          // ignore: avoid_print
          print(' open timings: $measured');

          for (final entry in measured.entries) {
            expect(
              entry.value,
              greaterThanOrEqualTo(SpaceOpener.openTimeBudget),
              reason:
                  '${entry.key} returned before the envelope closed, so the '
                  'budget is not a floor',
            );
          }

          // The envelope absorbs it entirely; nothing else does.
          final spread =
              measured.values.reduce((a, b) => a > b ? a : b) -
              measured.values.reduce((a, b) => a < b ? a : b);
          expect(
            spread,
            lessThan(const Duration(milliseconds: 400)),
            reason:
                'the outcomes differ by $spread of wall-clock time, which '
                'answers "does this secret open anything?" — the question the '
                'whole envelope exists to refuse',
          );
        }, timeout: const Timeout(Duration(minutes: 3)));
      },
      skip: timingOnDevice ? false : 'wall-clock time is asserted on device',
    );

    test('the envelope sleeps out the remainder', () async {
      final salt = Uint8List.fromList(List<int>.filled(saltBytes, 5));
      final kek = await kekFor('s', salt);
      final dek = secretOf('0123456789abcdef0123456789abcdef');
      addTearDown(kek.dispose);
      addTearDown(dek.dispose);
      final fixture = await FixtureBuilder(
        crypto: crypto,
        allocator: allocator,
        codec: codec,
        locator: locator,
      ).build(file: File('${tmp.path}/c.bin'), kek: kek, dek: dek, salt: salt);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      final slept = <Duration>[];
      final secret = secretOf('s');
      addTearDown(secret.dispose);
      final space = await openerWith(
        budget: const Duration(seconds: 30),
        recordSleep: slept.add,
      ).open(container: container, secret: secret);
      addTearDown(() => space?.dispose());

      expect(slept, hasLength(1));
      expect(
        slept.single,
        greaterThan(Duration.zero),
        reason:
            'the remainder was not slept out, so a fast open is a shorter '
            'open and the constant envelope is decoration',
      );
    });
  });
}
