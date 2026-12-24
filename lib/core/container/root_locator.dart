/// Where a root block lives — computed, never looked up.
library;

import 'dart:typed_data';

import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import 'geometry.dart';

/// One candidate position and the key that would open it.
class RootCandidate {
  const RootCandidate({
    required this.generation,
    required this.probe,
    required this.position,
    required this.key,
  });

  final int generation;
  final int probe;
  final int position;

  /// Caller owns this and must dispose it.
  final SecureKey key;
}

/// Derives root candidate positions and their block keys from a KEK.
class RootLocator {
  const RootLocator({
    required CryptoPrimitives crypto,
    required SecureKeyAllocator allocator,
  }) : _crypto = crypto,
       _allocator = allocator;

  final CryptoPrimitives _crypto;
  final SecureKeyAllocator _allocator;

  /// Placing the base region at the front keeps this free of offset arithmetic.
  int positionFor({
    required SecureKey kek,
    required ContainerGeometry geometry,
    required int generation,
    required int probe,
  }) {
    final out = _allocator.allocate(8);
    try {
      _crypto.hkdf(
        ikm: kek,
        salt: Uint8List(0),
        info: _info('chaff/v1/root/g$generation/p$probe'),
        out: out,
      );
      final data = ByteData.sublistView(out.bytes);
      return geometry.baseRegionStart +
          _unsignedMod(
            hi: data.getUint32(4, Endian.little),
            lo: data.getUint32(0, Endian.little),
            modulus: geometry.baseBlocks,
          );
    } finally {
      out.dispose();
    }
  }

  /// The returned key is the caller's to dispose.
  SecureKey keyFor({
    required SecureKey kek,
    required int generation,
    required int probe,
  }) {
    final out = _allocator.allocate(32);
    try {
      _crypto.hkdf(
        ikm: kek,
        salt: Uint8List(0),
        info: _info('chaff/v1/rootkey/g$generation/p$probe'),
        out: out,
      );
      return out;
    } catch (_) {
      out.dispose();
      rethrow;
    }
  }

  /// Every candidate the open loop must try, in order.
  Iterable<({int generation, int probe})> candidates() sync* {
    for (var g = 0; g < rootGenerations; g++) {
      for (var j = 0; j < probeDepth; j++) {
        yield (generation: g, probe: j);
      }
    }
  }

  /// `(hi·2³² + lo) mod modulus`, computed on the true unsigned value.
  static int _unsignedMod({
    required int hi,
    required int lo,
    required int modulus,
  }) {
    const twoPow32 = 0x100000000;
    return ((hi % modulus) * (twoPow32 % modulus) + lo) % modulus;
  }

  static Uint8List _info(String s) => Uint8List.fromList(s.codeUnits);
}
