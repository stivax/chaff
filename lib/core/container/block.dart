/// The plaintext payload of a block, once decrypted and authenticated.
library;

import 'dart:typed_data';

import 'geometry.dart';

/// `block_type`. Free, ballast and noise blocks have no type — they are not
/// blocks in this sense at all, just bytes no key opens.
enum BlockType {
  // Named with the `Block` suffix because `index` is already an instance member
  // on every Dart enum.
  rootBlock(0x01),
  indexBlock(0x02),
  extentBlock(0x03),
  bitmapBlock(0x04);

  const BlockType(this.value);
  final int value;

  static BlockType? fromValue(int value) {
    for (final t in BlockType.values) {
      if (t.value == value) return t;
    }
    return null;
  }
}

/// Header size in bytes: type, flags, reserved, body_len.
const int blockHeaderBytes = 8;

/// The largest body a block can carry.
const int maxBodyBytes = payloadBytes - blockHeaderBytes;

/// A decrypted, authenticated block payload.
class BlockPayload {
  const BlockPayload({
    required this.type,
    required this.flags,
    required this.body,
  });

  final BlockType type;
  final int flags;
  final Uint8List body;

  /// Parses a decrypted payload.
  static BlockPayload? parse(Uint8List payload) {
    if (payload.length != payloadBytes) return null;

    final data = ByteData.sublistView(payload);
    final type = BlockType.fromValue(data.getUint8(0));
    if (type == null) return null;

    final flags = data.getUint8(1);
    final bodyLen = data.getUint32(4, Endian.little);
    if (bodyLen > maxBodyBytes) return null;

    return BlockPayload(
      type: type,
      flags: flags,
      body: Uint8List.sublistView(
        payload,
        blockHeaderBytes,
        blockHeaderBytes + bodyLen,
      ),
    );
  }

  /// Serialises into a full payload buffer.
  Uint8List serialise(Uint8List Function(int length) padding) {
    if (body.length > maxBodyBytes) {
      throw ArgumentError('body of ${body.length} exceeds $maxBodyBytes');
    }
    final out = Uint8List(payloadBytes);
    final data = ByteData.sublistView(out);
    data.setUint8(0, type.value);
    data.setUint8(1, flags);
    // bytes 2..3 are reserved: zero on write, ignored on read.
    data.setUint32(4, body.length, Endian.little);
    out.setRange(blockHeaderBytes, blockHeaderBytes + body.length, body);

    final tailStart = blockHeaderBytes + body.length;
    out.setRange(tailStart, payloadBytes, padding(payloadBytes - tailStart));
    return out;
  }
}
