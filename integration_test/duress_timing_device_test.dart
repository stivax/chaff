library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/space/envelope.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/fixture_container.dart';

const bool _allowRealBurn = bool.fromEnvironment('CHAFF_ALLOW_REAL_BURN');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a duress open, an everyday open and a wrong secret take the same time '
    'with the real Keystore',
    (_) async {
      final sodium = LibsodiumBindings.open();
      final crypto = CryptoPrimitives(sodium);
      final allocator = SecureKeyAllocator(
        memory: SodiumMemory(sodium),
        limits: PlatformLimits.read(),
      );
      final keystore = Keystore(allocator: allocator);
      await keystore.ensureKeys();
      final codec = BlockCodec(crypto: crypto);
      final locator = RootLocator(crypto: crypto, allocator: allocator);
      final kekDeriver = KekDeriver(
        crypto: crypto,
        allocator: allocator,
        keystore: keystore,
      );
      final tmp = Directory.systemTemp.createTempSync('chaff_rv10');
      addTearDown(() {
        tmp.deleteSync(recursive: true);
        allocator.disposeAll();
      });

      SecureKey secretOf(String text) {
        final bytes = Uint8List.fromList(text.codeUnits);
        final key = allocator.allocate(bytes.length);
        key.bytes.setAll(0, bytes);
        return key;
      }

      final salt = Uint8List.fromList(List<int>.generate(16, (i) => 90 + i));
      const everyday = 'everyday secret';
      const duress = 'duress secret';

      final argonOut = allocator.allocate(32);
      final everydaySecret = secretOf(everyday);
      var watch = Stopwatch()..start();
      crypto.argon2id(
        secret: everydaySecret,
        salt: salt,
        profile: Argon2Profile.p0,
        out: argonOut,
      );
      final argonMs = watch.elapsedMilliseconds;
      watch = Stopwatch()..start();
      (await keystore.hmac(
        alias: KeystoreAlias.burn,
        data: Keystore.burnProbe,
      )).dispose();
      final hmacMs = watch.elapsedMilliseconds;

      final kek = await kekDeriver.derive(
        argonOut: argonOut,
        hardware: HardwareVariant.passphraseOnly,
        classVariant: ClassVariant.ordinary,
      );
      argonOut.dispose();
      everydaySecret.dispose();

      final duressArgon = allocator.allocate(32);
      final duressSecret = secretOf(duress);
      crypto.argon2id(
        secret: duressSecret,
        salt: salt,
        profile: Argon2Profile.p0,
        out: duressArgon,
      );
      final kek2 = await kekDeriver.derive(
        argonOut: duressArgon,
        hardware: HardwareVariant.passphraseOnly,
        classVariant: ClassVariant.ordinary,
      );
      duressArgon.dispose();
      duressSecret.dispose();

      final dek = secretOf('fedcba9876543210fedcba9876543210');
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
            duressKek: kek2,
          );
      kek.dispose();
      kek2.dispose();
      expect(fixture.duressPosition, isNotNull);
      final container = await ContainerFile.openRead(fixture.file);
      addTearDown(container.close);

      var burns = 0;
      final burnMs = <int>[];
      final opener = SpaceOpener(
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver,
        locator: locator,
        codec: codec,
        burnClassKeys: () async {
          final w = Stopwatch()..start();
          await keystore.burnVerified();
          burnMs.add(w.elapsedMilliseconds);
          burns++;
        },
      );

      Future<int> timeOf(
        String text, {
        required bool opens,
        required int burnsAfter,
      }) async {
        final key = secretOf(text);
        try {
          final w = Stopwatch()..start();
          final s = await opener.open(container: container, secret: key);
          w.stop();
          try {
            if (opens) {
              expect(s, isNotNull, reason: '"$text" must open');
              expect(s!.dek.bytes, dek.bytes);
            } else {
              expect(s, isNull, reason: '"$text" must not open');
            }
            expect(burns, burnsAfter);
          } finally {
            s?.dispose();
          }
          return w.elapsedMilliseconds;
        } finally {
          key.dispose();
        }
      }

      final measured = <String, List<int>>{
        'duress': <int>[],
        'everyday': <int>[],
        'wrong': <int>[],
      };
      for (var round = 0; round < 3; round++) {
        measured['duress']!.add(
          await timeOf(duress, opens: true, burnsAfter: round + 1),
        );
        measured['everyday']!.add(
          await timeOf(everyday, opens: true, burnsAfter: round + 1),
        );
        measured['wrong']!.add(
          await timeOf('not the secret', opens: false, burnsAfter: round + 1),
        );
      }
      dek.dispose();

      // ignore: avoid_print
      print(
        ' budget=${ConstantDelay.openTimeBudget.inMilliseconds} '
        'argon2id=${argonMs}ms hmac=${hmacMs}ms burnVerified=$burnMs '
        'opens(ms)=$measured',
      );

      final all = measured.values.expand((v) => v).toList();
      final spread =
          all.reduce((a, b) => a > b ? a : b) -
          all.reduce((a, b) => a < b ? a : b);
      expect(
        spread,
        lessThan(400),
        reason: 'a duress open is distinguishable by time here: $measured',
      );
    },
    skip: !_allowRealBurn,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
