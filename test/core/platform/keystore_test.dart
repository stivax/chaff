/// Desktop entry point for the `core/platform` Keystore suite.
library;

import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';

import 'keystore_suite.dart';

void main() {
  final bindings = LibsodiumBindings.open();
  runKeystoreSuite(
    allocatorFor: () => SecureKeyAllocator(
      memory: SodiumMemory(bindings),
      limits: PlatformLimits.read(),
    ),
    cryptoFor: () => CryptoPrimitives(bindings),
  );
}
