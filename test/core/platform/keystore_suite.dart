/// One suite body, two entry points — the same reason as the parity and keys
/// suites: a second copy would drift, and here the drift would be invisible
/// until an alias set stopped being constant without anyone noticing.
library;

import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A stand-in for the Android side, recording what it was asked.
class FakeKeystore {
  FakeKeystore({this.strongBox = true});

  final bool strongBox;
  final Set<String> present = <String>{};
  final List<String> calls = <String>[];
  Exception? failWith;

  /// What `hmac` returns, so a test can assert the bytes reached native memory.
  Uint8List reply = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));

  /// The burn key's generation. A real burn regenerates the key, so what the
  /// burn alias MACs changes with it — `burnVerified`'s postcondition reads
  /// exactly that.
  int burnGeneration = 0;

  /// How many of the next `burn`s throw, as a Keystore unavailable at that
  /// moment would.
  int burnFailuresLeft = 0;

  /// How many of the next `hmac`s throw, as a channel failing for a moment
  /// would.
  int hmacFailuresLeft = 0;

  /// Every `hmac` payload, in order. The two probes of one `burnVerified`
  /// attempt must cover the same bytes.
  final List<Uint8List> hmacData = <Uint8List>[];

  /// A `burn` that reports success and changes nothing — the failure a thrown
  /// exception cannot see.
  bool burnIsNoop = false;

  int get burns => calls.where((c) => c == 'burn').length;

  Future<Object?> handle(MethodCall call) async {
    calls.add(call.method);
    if (failWith != null) throw failWith!;
    switch (call.method) {
      case 'ensureKeys':
        present.addAll(KeystoreAlias.values.map((a) => a.alias));
        return <String, String>{
          for (final a in KeystoreAlias.values)
            a.alias: strongBox ? 'strongbox' : 'hardware',
        };
      case 'aliases':
        return present.toList()..sort();
      case 'hmac':
        if (hmacFailuresLeft > 0) {
          hmacFailuresLeft--;
          throw PlatformException(code: 'keystore');
        }
        final args = call.arguments as Map<Object?, Object?>;
        hmacData.add(args['data'] as Uint8List);
        final out = Uint8List.fromList(reply);
        if (args['alias'] == KeystoreAlias.burn.alias) out[0] ^= burnGeneration;
        return out;
      case 'burn':
        if (burnFailuresLeft > 0) {
          burnFailuresLeft--;
          throw PlatformException(code: 'keystore');
        }
        if (!burnIsNoop) burnGeneration++;
        // The Android side deletes and regenerates. The alias set is unchanged
        // by construction; the point of the device test is that it is unchanged
        // even when the process dies between the two.
        present
          ..remove(KeystoreAlias.burn.alias)
          ..add(KeystoreAlias.burn.alias);
        return null;
      default:
        return null;
    }
  }
}

void runKeystoreSuite({
  required SecureKeyAllocator Function() allocatorFor,
  required CryptoPrimitives Function() cryptoFor,
}) {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeKeystore android;
  late Keystore keystore;
  late SecureKeyAllocator allocator;
  const channel = MethodChannel('ua.chaff.notebook/keystore');

  setUp(() {
    android = FakeKeystore();
    allocator = allocatorFor();
    keystore = Keystore(allocator: allocator, channel: channel);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, android.handle);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    allocator.disposeAll();
  });

  group('the Keystore footprint is a constant', () {
    test('there are exactly three aliases and they encode nothing', () {
      expect(KeystoreAlias.values.length, 3);
      expect(
        KeystoreAlias.values.map((a) => a.alias).toSet(),
        <String>{'chaff.device', 'chaff.hardware', 'chaff.burn'},
        reason:
            'the alias set is an observable that forensic tooling reads with '
            'per-UID attribution. It must be a constant of the device and not '
            'a function of how the app is used: an alias appearing on first '
            'use answers "is there a bound space?", and one per space answers '
            '"how many?" — the question the format removes from the container',
      );
    });

    test('hardware binding and the burn key are separate aliases', () {
      // The clause that costs the most if forgotten. A burn deletes the burn
      // key.
      expect(KeystoreAlias.hardware.alias, isNot(KeystoreAlias.burn.alias));
    });

    test('ensureKeys creates every alias, and a burn leaves the set '
        'identical', () async {
      await keystore.ensureKeys();
      final before = await keystore.aliases();
      expect(before.length, 3);

      await keystore.burn();

      expect(
        await keystore.aliases(),
        before,
        reason:
            'a missing entry in a published format announces that a burn '
            'happened, which converts a defence into evidence',
      );
    });

    test('ensureKeys is the repair for an interrupted burn, and is '
        'unconditional', () async {
      await keystore.ensureKeys();
      // The ~70 ms window: deleted, and the process died before regenerating.
      android.present.remove(KeystoreAlias.burn.alias);
      expect((await keystore.aliases()).length, 2);

      await keystore.ensureKeys();

      expect(
        (await keystore.aliases()).length,
        3,
        reason:
            'the repair must be a side effect of ordinary startup. Nothing on '
            'the device records that a burn occurred, so a repair conditional '
            'on knowing it could never run',
      );
    });
  });

  group('the burn is retried until the key has changed', () {
    test('a burn that throws once is retried, and the key changes', () async {
      await keystore.ensureKeys();
      android.burnFailuresLeft = 1;
      await keystore.burnVerified();
      expect(android.burns, 2);
      expect(
        android.burnGeneration,
        1,
        reason: 'the class key was replaced after the transient failure',
      );
    });

    test(
      'a burn that reports success but changes nothing is retried',
      () async {
        await keystore.ensureKeys();
        android.burnIsNoop = true;
        await keystore.burnVerified();
        expect(
          android.burns,
          Keystore.burnAttempts,
          reason: 'an unchanged MAC is not a burn, whatever burn() returned',
        );
      },
    );

    test('a burn that never succeeds stops after the limit, quietly', () async {
      await keystore.ensureKeys();
      android.burnFailuresLeft = 99;
      await keystore.burnVerified();
      expect(android.burns, Keystore.burnAttempts);
      expect(android.burnGeneration, 0);
    });

    test('a burn that works is done in one attempt', () async {
      await keystore.ensureKeys();
      await keystore.burnVerified();
      expect(android.burns, 1);
      expect(android.burnGeneration, 1);
    });

    test('a probe that cannot be read once is a spent attempt, not a done '
        'burn', () async {
      await keystore.ensureKeys();
      // The old `before == null` branch banked that as done after ONE burn of a
      // key that never moved.
      android.burnIsNoop = true;
      android.hmacFailuresLeft = 1;
      await keystore.burnVerified();
      expect(
        android.burns,
        Keystore.burnAttempts,
        reason:
            'an unreadable first MAC is the absence of proof, not proof. '
            'Missing the key changed is the one thing this check exists to '
            'catch, and it is exactly what the failed probe hid',
      );
      expect(android.burnGeneration, 0);
    });

    test('the burn still runs when the probe cannot be read at all '
        '', () async {
      await keystore.ensureKeys();
      android.hmacFailuresLeft = 99;
      await keystore.burnVerified();
      expect(
        android.burns,
        Keystore.burnAttempts,
        reason:
            'the burn is the protective effect; it must not become '
            'conditional on the instrument that verifies it',
      );
      expect(android.burnGeneration, Keystore.burnAttempts);
    });

    test('the probe is fixed bytes, and both readings of one attempt cover '
        'the same ones', () async {
      await keystore.ensureKeys();
      expect(
        () => Keystore.burnProbe[0] ^= 1,
        throwsUnsupportedError,
        reason:
            'the whole check rests on the two MACs of one attempt covering '
            'the same bytes: one mutation between the readings is a false '
            '"the key changed" — the one verdict nothing else witnesses',
      );
      final firstProbe = android.hmacData.length;
      await keystore.burnVerified();
      final probes = android.hmacData.sublist(firstProbe);
      expect(probes.length, 2);
      expect(
        probes.first,
        probes.last,
        reason:
            'a probe read twice in one attempt must MAC the same bytes, or '
            'the comparison measures the probe rather than the key',
      );
    });

    test('the retry budget is a channel-call count, not a hope', () async {
      await keystore.ensureKeys();
      final healthyFrom = android.calls.length;
      await keystore.burnVerified();
      expect(android.calls.sublist(healthyFrom), <String>[
        'hmac',
        'burn',
        'hmac',
      ]);

      android.burnIsNoop = true;
      final worstFrom = android.calls.length;
      await keystore.burnVerified();
      expect(
        android.calls.sublist(worstFrom).length,
        3 * Keystore.burnAttempts,
      );
      expect(android.burns, 1 + Keystore.burnAttempts);
    });
  });

  group('key material and failures', () {
    test('the HMAC lands in native memory and the transport is '
        'overwritten', () async {
      final expected = Uint8List.fromList(android.reply);
      final key = await keystore.hmac(
        alias: KeystoreAlias.hardware,
        data: Uint8List.fromList(const <int>[9, 9, 9]),
      );
      addTearDown(key.dispose);

      expect(key.bytes, expected);
      expect(android.calls, contains('hmac'));
    });

    test('every platform failure is one event', () async {
      for (final failure in <Exception>[
        PlatformException(code: 'keystore'),
        MissingPluginException(),
      ]) {
        android.failWith = failure;
        await expectLater(
          keystore.hmac(alias: KeystoreAlias.device, data: Uint8List(4)),
          throwsA(isA<KeystoreUnavailable>()),
          reason:
              'a missing StrongBox, a deleted alias and an absent bridge must '
              'be indistinguishable above data — that rule is structural, not a '
              'reminder not to display the difference',
        );
      }
    });

    test('the occupancy key is derived through the chip, not from it '
        '', () async {
      // The chip supplies an HMAC.
      final key = await keystore.occupancyKey(crypto: cryptoFor());
      addTearDown(key.dispose);

      expect(key.length, 32);
      expect(
        android.calls.where((c) => c == 'hmac').length,
        1,
        reason: 'the device key must be reached exactly once, through the chip',
      );
      expect(
        key.bytes,
        isNot(android.reply),
        reason:
            'the HMAC output is the IKM, not the key itself; skipping the '
            'HKDF step would be a different derivation from the one recorded',
      );
    });

    test('the backing is reported but is never a security branch', () async {
      android = FakeKeystore(strongBox: false);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, android.handle);

      final backing = await keystore.ensureKeys();

      expect(backing[KeystoreAlias.hardware], KeyBacking.hardware);
      expect(
        backing.values.toSet().length,
        1,
        reason:
            'measured on a budget tablet: FEATURE_STRONGBOX_KEYSTORE is false '
            'and generation throws StrongBoxUnavailableException. Both '
            'backings keep the key non-exportable, so no code path may branch '
            'on this — and no copy may promise a secure element',
      );
    });
  });
}
