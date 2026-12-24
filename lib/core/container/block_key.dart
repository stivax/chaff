/// Per-block keys, and the one property the empty-AAD decision rests on.
library;

import 'dart:typed_data';

import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';

const String blockKeyLabel = 'chaff/v1/block';

/// Derives the key for a block at a given index, from the space's DEK.
class BlockKeyDeriver {
  const BlockKeyDeriver({
    required CryptoPrimitives crypto,
    required SecureKeyAllocator allocator,
  }) : _crypto = crypto,
       _allocator = allocator;

  final CryptoPrimitives _crypto;
  final SecureKeyAllocator _allocator;

  SecureKey keyFor({required SecureKey dek, required int index}) {
    final out = _allocator.allocate(32);
    try {
      _crypto.hkdf(
        ikm: dek,
        salt: Uint8List(0),
        info: infoFor(index),
        out: out,
      );
      return out;
    } catch (_) {
      out.dispose();
      rethrow;
    }
  }

  /// Exposed so a test can pin the byte string itself. The format is defined by
  /// these bytes, so a test that only checks "two indices give different keys"
  /// would pass against a wrong encoding.
  static Uint8List infoFor(int index) {
    if (index < 0 || index > 0xFFFFFFFF) {
      throw ArgumentError.value(index, 'index', 'not representable as LE32');
    }
    final label = blockKeyLabel.codeUnits;
    final info = Uint8List(label.length + 4);
    info.setRange(0, label.length, label);
    ByteData.sublistView(info, label.length).setUint32(0, index, Endian.little);
    return info;
  }
}
