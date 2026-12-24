/// `INDEX` blocks and the record stream.
library;

import 'dart:typed_data';

/// `rec_type`.
enum RecordType {
  note(0x10),
  audio(0x11),
  photo(0x12),
  ownedRun(0x20),
  ballastRun(0x21);

  const RecordType(this.value);
  final int value;

  static RecordType? fromValue(int v) {
    for (final t in RecordType.values) {
      if (t.value == v) return t;
    }
    return null;
  }
}

/// One record in the stream, body still unparsed.
class IndexRecord {
  const IndexRecord({required this.type, required this.body});

  final RecordType type;
  final Uint8List body;
}

/// A run of block indices.
class BlockRun {
  const BlockRun({required this.start, required this.count});

  final int start;
  final int count;

  static const int encodedBytes = 8;

  static BlockRun? parse(Uint8List body) {
    if (body.length < encodedBytes) return null;
    final d = ByteData.sublistView(body);
    return BlockRun(
      start: d.getUint32(0, Endian.little),
      count: d.getUint32(4, Endian.little),
    );
  }

  Uint8List encode() {
    final out = Uint8List(encodedBytes);
    final d = ByteData.sublistView(out);
    d.setUint32(0, start, Endian.little);
    d.setUint32(4, count, Endian.little);
    return out;
  }

  @override
  String toString() => 'BlockRun($start × $count)';
}

/// A parsed `INDEX` body.
class IndexBlock {
  const IndexBlock({required this.nextIndex, required this.records});

  /// Block index of the next `INDEX` block; `0` ends the chain.
  final int nextIndex;

  final List<IndexRecord> records;

  static const int headerBytes = 8; // next_index u32, record_count u32

  /// Parses a body, or returns `null` if the stream does not add up.
  static IndexBlock? parse(Uint8List body) {
    if (body.length < headerBytes) return null;
    final d = ByteData.sublistView(body);
    final nextIndex = d.getUint32(0, Endian.little);
    final count = d.getUint32(4, Endian.little);

    final records = <IndexRecord>[];
    var o = headerBytes;
    for (var i = 0; i < count; i++) {
      if (o + 5 > body.length) return null;
      final type = RecordType.fromValue(d.getUint8(o));
      final len = d.getUint32(o + 1, Endian.little);
      o += 5;
      if (type == null) return null;
      if (o + len > body.length) return null;
      records.add(
        IndexRecord(type: type, body: Uint8List.sublistView(body, o, o + len)),
      );
      o += len;
    }
    return IndexBlock(nextIndex: nextIndex, records: records);
  }

  Uint8List encode() {
    var total = headerBytes;
    for (final r in records) {
      total += 5 + r.body.length;
    }
    final out = Uint8List(total);
    final d = ByteData.sublistView(out);
    d.setUint32(0, nextIndex, Endian.little);
    d.setUint32(4, records.length, Endian.little);
    var o = headerBytes;
    for (final r in records) {
      d.setUint8(o, r.type.value);
      d.setUint32(o + 1, r.body.length, Endian.little);
      o += 5;
      out.setRange(o, o + r.body.length, r.body);
      o += r.body.length;
    }
    return out;
  }

  /// Every block this space owns, ballast included.
  List<BlockRun> get ownedRuns => _runs(RecordType.ownedRun);

  /// Owned blocks deliberately holding nothing.
  List<BlockRun> get ballastRuns => _runs(RecordType.ballastRun);

  List<BlockRun> _runs(RecordType type) => records
      .where((r) => r.type == type)
      .map((r) => BlockRun.parse(r.body))
      .whereType<BlockRun>()
      .toList();
}
