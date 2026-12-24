/// The reading before the repair is the whole point. If the kill landed inside
/// the ~70 ms window between deleting `chaff.burn` and regenerating it, the
/// alias set is short by one.
library;

import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('an interrupted burn is finished silently at next start '
      '', (_) async {
    final keystore = Keystore(
      allocator: SecureKeyAllocator(
        memory: SodiumMemory(LibsodiumBindings.open()),
        limits: PlatformLimits.read(),
      ),
    );

    final before = await keystore.aliases();
    // ignore: avoid_print
    print('[device] aliases found at startup: ${before.length} — $before');

    await keystore.ensureKeys();

    expect(
      (await keystore.aliases()).toSet(),
      KeystoreAlias.values.map((a) => a.alias).toSet(),
      reason:
          'the alias set is not whole after an ordinary start, so a burn '
          'interrupted by a crash, an LMK kill or a power-off leaves a '
          'permanently missing entry — which announces that a burn happened',
    );
  });
}
