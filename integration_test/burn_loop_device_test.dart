/// Driven by `tool/burn_interrupt.sh`, which pairs it with
/// `burn_repair_device_test.dart`. Run alone it simply burns and exits.
library;

import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('burn repeatedly until killed', (_) async {
    final keystore = Keystore(
      allocator: SecureKeyAllocator(
        memory: SodiumMemory(LibsodiumBindings.open()),
        limits: PlatformLimits.read(),
      ),
    );
    await keystore.ensureKeys();

    final deadline = DateTime.now().add(const Duration(seconds: 25));
    var burns = 0;
    while (DateTime.now().isBefore(deadline)) {
      await keystore.burn();
      burns++;
    }
    // ignore: avoid_print
    print('[device] survived $burns burns without being killed');
  });
}
