/// The KEK ladder — every candidate an open must try, and why there are four.
library;

import 'dart:typed_data';

import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/keystore.dart';

/// Whether a space's KEK mixes in the device's hardware-binding key.
enum HardwareVariant { bound, passphraseOnly }

/// Whether a space's KEK mixes in the burn class key.
enum ClassVariant { burn, ordinary }

/// One KEK candidate: which variant produced it, and the key itself.
class KekCandidate {
  const KekCandidate({
    required this.hardware,
    required this.classVariant,
    required this.kek,
  });

  final HardwareVariant hardware;
  final ClassVariant classVariant;

  /// Caller owns this and must dispose it.
  final SecureKey kek;
}

/// Derives the KEK candidates for one Argon2id output.
class KekDeriver {
  const KekDeriver({
    required CryptoPrimitives crypto,
    required SecureKeyAllocator allocator,
    required Keystore keystore,
  }) : _crypto = crypto,
       _allocator = allocator,
       _keystore = keystore;

  final CryptoPrimitives _crypto;
  final SecureKeyAllocator _allocator;
  final Keystore _keystore;

  static Uint8List get kekInfo => Uint8List.fromList('chaff/v1/kek'.codeUnits);

  /// Every candidate, in a fixed order, each handed to [visit].
  Future<void> forEachCandidate({
    required SecureKey argonOut,
    required Future<void> Function(KekCandidate candidate) visit,
  }) async {
    for (final hardware in HardwareVariant.values) {
      for (final classVariant in ClassVariant.values) {
        final kek = await derive(
          argonOut: argonOut,
          hardware: hardware,
          classVariant: classVariant,
        );
        await visit(
          KekCandidate(
            hardware: hardware,
            classVariant: classVariant,
            kek: kek,
          ),
        );
      }
    }
  }

  /// One candidate.
  Future<SecureKey> derive({
    required SecureKey argonOut,
    required HardwareVariant hardware,
    required ClassVariant classVariant,
  }) async {
    final parts = <SecureKey>[];
    try {
      if (hardware == HardwareVariant.bound) {
        parts.add(await _hmacOver(KeystoreAlias.hardware, argonOut));
      }
      if (classVariant == ClassVariant.burn) {
        parts.add(await _hmacOver(KeystoreAlias.burn, argonOut));
      }

      final ikmLength =
          argonOut.length + parts.fold<int>(0, (n, p) => n + p.length);
      final ikm = _allocator.allocate(ikmLength);
      try {
        ikm.bytes.setAll(0, argonOut.bytes);
        var offset = argonOut.length;
        for (final part in parts) {
          ikm.bytes.setAll(offset, part.bytes);
          offset += part.length;
        }

        final kek = _allocator.allocate(32);
        try {
          _crypto.hkdf(ikm: ikm, salt: Uint8List(0), info: kekInfo, out: kek);
          return kek;
        } catch (_) {
          kek.dispose();
          rethrow;
        }
      } finally {
        ikm.dispose();
      }
    } finally {
      for (final part in parts) {
        part.dispose();
      }
    }
  }

  /// `argonOut.bytes` is a view into `sodium_malloc` memory; passing it to a
  /// method channel copies it onto the managed heap, where the collector may
  /// relocate it and where it cannot be overwritten.
  Future<SecureKey> _hmacOver(KeystoreAlias alias, SecureKey argonOut) =>
      _keystore.hmac(alias: alias, data: Uint8List.fromList(argonOut.bytes));
}
