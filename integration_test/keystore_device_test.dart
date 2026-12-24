/// On-device entry point for `core/platform`.
library;

import 'dart:typed_data';

import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late SecureKeyAllocator allocator;
  late Keystore keystore;
  late CryptoPrimitives crypto;

  setUp(() {
    final bindings = LibsodiumBindings.open();
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(bindings),
      limits: PlatformLimits.read(),
    );
    crypto = CryptoPrimitives(bindings);
    keystore = Keystore(allocator: allocator);
  });

  tearDown(() => allocator.disposeAll());

  Future<Uint8List> hmacBytes(KeystoreAlias alias, List<int> data) async {
    final key = await keystore.hmac(
      alias: alias,
      data: Uint8List.fromList(data),
    );
    try {
      return Uint8List.fromList(key.bytes);
    } finally {
      key.dispose();
    }
  }

  testWidgets('three aliases exist, and the backing is reported not assumed '
      '', (_) async {
    final backing = await keystore.ensureKeys();

    expect(backing.keys.toSet(), KeystoreAlias.values.toSet());
    final present = await keystore.aliases();
    for (final alias in KeystoreAlias.values) {
      expect(
        present,
        contains(alias.alias),
        reason:
            '${alias.alias} was not created, so the Keystore footprint is '
            'a function of how the app is used rather than a constant',
      );
    }

    // Printed, not asserted.
    // ignore: avoid_print
    print('[device] key backing on this device: $backing');
  });

  testWidgets('the aliases are the only ones this app owns', (_) async {
    await keystore.ensureKeys();
    expect(
      (await keystore.aliases()).toSet(),
      KeystoreAlias.values.map((a) => a.alias).toSet(),
      reason:
          'an extra alias makes the entry count a measurement. Forensic '
          'tooling reads Keystore entries with per-UID attribution, so a '
          'fourth entry is a fourth fact about this user',
    );
  });

  testWidgets('a burn leaves the alias set identical, and really replaces '
      'the key', (_) async {
    await keystore.ensureKeys();
    const probe = <int>[1, 2, 3, 4, 5, 6, 7, 8];

    final before = await keystore.aliases();
    final burnBefore = await hmacBytes(KeystoreAlias.burn, probe);
    final hardwareBefore = await hmacBytes(KeystoreAlias.hardware, probe);
    final deviceBefore = await hmacBytes(KeystoreAlias.device, probe);

    await keystore.burn();

    expect(
      await keystore.aliases(),
      before,
      reason:
          'a missing entry in a published format announces that a burn '
          'happened, which converts a defence into evidence — the exact '
          'opposite of what the burn key is for',
    );
    expect(
      await hmacBytes(KeystoreAlias.burn, probe),
      isNot(burnBefore),
      reason:
          'the burn key was not actually replaced, so every burn-class space '
          'is still derivable and the feature does nothing',
    );
    expect(
      await hmacBytes(KeystoreAlias.hardware, probe),
      hardwareBefore,
      reason:
          'THE clause that costs the most: a burn touched the hardware '
          'binding key, so every hardware-bound space on this device just '
          'died — a total loss where the burn promises a targeted one',
    );
    expect(
      await hmacBytes(KeystoreAlias.device, probe),
      deviceBefore,
      reason: 'a burn made the occupancy structures unreadable',
    );
  });

  testWidgets('ensureKeys after a burn changes nothing', (_) async {
    await keystore.ensureKeys();
    await keystore.burn();
    final after = await keystore.aliases();
    const probe = <int>[9, 9];
    final burnAfter = await hmacBytes(KeystoreAlias.burn, probe);

    await keystore.ensureKeys();

    expect(await keystore.aliases(), after);
    expect(
      await hmacBytes(KeystoreAlias.burn, probe),
      burnAfter,
      reason:
          'the repair regenerated a key that was already there, so an '
          'ordinary start after a completed burn would silently destroy the '
          'burn class a second time',
    );
  });

  testWidgets('the HMAC is deterministic and alias-separated', (_) async {
    await keystore.ensureKeys();
    const probe = <int>[7, 7, 7];

    expect(
      await hmacBytes(KeystoreAlias.hardware, probe),
      await hmacBytes(KeystoreAlias.hardware, probe),
      reason:
          'the same input under the same alias gave two answers, so a bound '
          "space would not reopen on the device it was bound to",
    );
    expect(
      await hmacBytes(KeystoreAlias.hardware, probe),
      isNot(await hmacBytes(KeystoreAlias.device, probe)),
      reason:
          'two aliases produce the same HMAC, so they are one key wearing two '
          'names — and a burn would take the hardware binding with it',
    );
    expect(
      await hmacBytes(KeystoreAlias.hardware, probe),
      isNot(await hmacBytes(KeystoreAlias.hardware, const <int>[7, 7, 8])),
      reason: 'the input is not reaching the chip',
    );
  });

  testWidgets('occupancy_key derives through the chip', (_) async {
    await keystore.ensureKeys();
    final a = await keystore.occupancyKey(crypto: crypto);
    final b = await keystore.occupancyKey(crypto: crypto);
    try {
      expect(a.length, 32);
      expect(
        a.bytes,
        b.bytes,
        reason:
            'the derivation is not stable, so the occupancy structures would '
            'become unreadable between two runs on the same device',
      );
    } finally {
      a.dispose();
      b.dispose();
    }
  });

  testWidgets('the burn completes here, and its cost is recorded', (_) async {
    await keystore.ensureKeys();
    final clock = Stopwatch()..start();
    await keystore.burn();
    clock.stop();
    // What is asserted, without an `expect`: `burn()` completes on real
    // hardware at all, which is what the repair path leans on; a throw fails
    // this test regardless.
    // ignore: avoid_print
    print(
      '[device] burn (delete + regenerate) took ${clock.elapsedMilliseconds} ms',
    );
  });
}
