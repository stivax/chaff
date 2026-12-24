/// The `BITMAP` block: the shared occupancy map and the reserve ledger.
library;

import 'dart:typed_data';

/// The fraction of blocks the bitmap always reports occupied.
const double occupancyTarget = 0.85;

/// A parsed `BITMAP` body.
class BitmapBlock {
  BitmapBlock({
    required this.generation,
    required this.bitCount,
    required this.bits,
    required this.reserve,
  }) {
    if (reserve.length != bits.length) {
      throw ArgumentError(
        'reserve must be the same width as bits: '
        '${reserve.length} against ${bits.length}',
      );
    }
    for (var i = 0; i < bits.length; i++) {
      if ((reserve[i] & ~bits[i] & 0xFF) != 0) {
        throw ArgumentError('reserve marks block-free bits occupied: byte $i');
      }
    }
  }

  final int generation;
  final int bitCount;

  /// LSB-first: 1 = occupied, 0 = free.
  final Uint8List bits;

  /// LSB-first: 1 = occupied and unclaimed, 0 = anything else.
  final Uint8List reserve;

  static int bitsBytesFor(int bitCount) => (bitCount + 7) ~/ 8;

  bool isOccupied(int index) {
    if (index < 0 || index >= bitCount) return false;
    return bits[index >> 3] & (1 << (index & 7)) != 0;
  }

  bool isReserved(int index) {
    if (index < 0 || index >= bitCount) return false;
    return reserve[index >> 3] & (1 << (index & 7)) != 0;
  }

  void setOccupied(int index, {bool occupied = true}) {
    if (index < 0 || index >= bitCount) {
      throw RangeError.index(index, this, 'index', null, bitCount);
    }
    final mask = 1 << (index & 7);
    if (occupied) {
      bits[index >> 3] |= mask;
    } else {
      bits[index >> 3] &= ~mask & 0xFF;
    }
  }

  void setReserved(int index, {bool reserved = true}) {
    if (index < 0 || index >= bitCount) {
      throw RangeError.index(index, this, 'index', null, bitCount);
    }
    final mask = 1 << (index & 7);
    if (reserved) {
      reserve[index >> 3] |= mask;
    } else {
      reserve[index >> 3] &= ~mask & 0xFF;
    }
  }

  /// How many blocks the bitmap reports occupied.
  int get occupiedCount {
    var n = 0;
    for (var i = 0; i < bitCount; i++) {
      if (isOccupied(i)) n++;
    }
    return n;
  }

  static BitmapBlock? parse(Uint8List body) {
    if (body.length < 12) return null;
    final d = ByteData.sublistView(body);
    final generation = d.getUint64(0, Endian.little);
    final bitCount = d.getUint32(8, Endian.little);
    final bitsLen = bitsBytesFor(bitCount);
    // Fixed width: exactly two bitmaps after the header. A shorter body is a
    // run-list relic or corruption; either way this generation does not parse
    // and the other one gets its chance.
    if (body.length < 12 + 2 * bitsLen) return null;
    final bits = Uint8List.fromList(
      Uint8List.sublistView(body, 12, 12 + bitsLen),
    );
    final reserve = Uint8List.fromList(
      Uint8List.sublistView(body, 12 + bitsLen, 12 + 2 * bitsLen),
    );
    try {
      return BitmapBlock(
        generation: generation,
        bitCount: bitCount,
        bits: bits,
        reserve: reserve,
      );
    } on ArgumentError {
      // A reserve bit over a free block is a container that violates its own
      // invariant — treated exactly like any other unparseable generation.
      return null;
    }
  }

  Uint8List encode() {
    final bitsLen = bitsBytesFor(bitCount);
    final out = Uint8List(12 + 2 * bitsLen);
    final d = ByteData.sublistView(out);
    d.setUint64(0, generation, Endian.little);
    d.setUint32(8, bitCount, Endian.little);
    out.setRange(12, 12 + bitsLen, bits);
    out.setRange(12 + bitsLen, 12 + 2 * bitsLen, reserve);
    return out;
  }
}
