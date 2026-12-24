/// The three content record bodies.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'block.dart' show maxBodyBytes;
import 'index_block.dart';

/// A run of blocks holding part of one media object.
class Extent {
  const Extent({required this.start, required this.blocks});

  final int start;
  final int blocks;

  static const int encodedBytes = 8;

  /// Every block index this run covers, in order.
  Iterable<int> get positions =>
      Iterable<int>.generate(blocks, (i) => start + i);

  @override
  bool operator ==(Object other) =>
      other is Extent && other.start == start && other.blocks == blocks;

  @override
  int get hashCode => Object.hash(start, blocks);

  /// Never the indices.
  @override
  String toString() => 'Extent(…)';
}

/// `count u32` then `count × (start u32, blocks u32)`.
Uint8List encodeExtents(List<Extent> extents) {
  final runs = coalesceExtents(extents);
  final out = Uint8List(4 + runs.length * Extent.encodedBytes);
  final d = ByteData.sublistView(out);
  d.setUint32(0, runs.length, Endian.little);
  var o = 4;
  for (final e in runs) {
    d.setUint32(o, e.start, Endian.little);
    d.setUint32(o + 4, e.blocks, Endian.little);
    o += Extent.encodedBytes;
  }
  return out;
}

/// Merges adjacent runs, preserving order.
List<Extent> coalesceExtents(List<Extent> extents) {
  final out = <Extent>[];
  for (final e in extents) {
    if (e.blocks <= 0) continue;
    if (out.isNotEmpty && out.last.start + out.last.blocks == e.start) {
      out[out.length - 1] = Extent(
        start: out.last.start,
        blocks: out.last.blocks + e.blocks,
      );
      continue;
    }
    out.add(e);
  }
  return out;
}

/// Rewrites [extents] so that [from] is named as [to], keeping byte order.
List<Extent> remapExtent(
  List<Extent> extents, {
  required int from,
  required int to,
}) {
  final out = <Extent>[];
  for (final e in extents) {
    if (from < e.start || from >= e.start + e.blocks) {
      out.add(e);
      continue;
    }
    final before = from - e.start;
    if (before > 0) out.add(Extent(start: e.start, blocks: before));
    out.add(Extent(start: to, blocks: 1));
    final after = e.start + e.blocks - from - 1;
    if (after > 0) out.add(Extent(start: from + 1, blocks: after));
  }
  return coalesceExtents(out);
}

/// A parsed content record.
sealed class ContentRecord {
  const ContentRecord({
    required this.id,
    required this.created,
    this.name = '',
  });

  /// 16 opaque bytes. Never rendered and never compared across spaces — it
  /// identifies a record inside one space and nothing else.
  final Uint8List id;

  /// Milliseconds since the epoch, as stored.
  final int created;

  /// The user's own label for this record, or `''` for unnamed.
  final String name;

  static const int _idBytes = 16;

  /// 64 bytes of UTF-8, and the editor refuses the keystroke past it.
  static const int maximumNameBytes = 64;

  /// `name_len u16` then the bytes.
  static Uint8List encodeName(String name) {
    final encoded = utf8.encode(name);
    if (encoded.length > maximumNameBytes) {
      throw ArgumentError(
        'a name of ${encoded.length} bytes exceeds $maximumNameBytes',
      );
    }
    final out = Uint8List(2 + encoded.length);
    ByteData.sublistView(out).setUint16(0, encoded.length, Endian.little);
    out.setRange(2, 2 + encoded.length, encoded);
    return out;
  }

  /// The name at [offset], or `null` if the field is malformed.
  static String? parseName(Uint8List body, ByteData d, int offset) {
    if (offset + 2 > body.length) return null;
    final length = d.getUint16(offset, Endian.little);
    if (length > maximumNameBytes) return null;
    if (offset + 2 + length > body.length) return null;
    return utf8.decode(
      Uint8List.sublistView(body, offset + 2, offset + 2 + length),
      allowMalformed: true,
    );
  }

  /// Parses one record of a known type, or `null`.
  static ContentRecord? parse(IndexRecord record) => switch (record.type) {
    RecordType.note => NoteRecord.parse(record.body),
    RecordType.audio => AudioRecord.parse(record.body),
    RecordType.photo => PhotoRecord.parse(record.body),
    RecordType.ownedRun || RecordType.ballastRun => null,
  };
}

class NoteRecord extends ContentRecord {
  const NoteRecord({
    required super.id,
    required super.created,
    required this.modified,
    required this.text,
    super.name,
  });

  final int modified;
  final String text;

  static NoteRecord? parse(Uint8List body) {
    if (body.length < ContentRecord._idBytes + 8 + 8 + 4) return null;
    final d = ByteData.sublistView(body);
    var o = 0;
    final id = Uint8List.fromList(
      Uint8List.sublistView(body, o, o + ContentRecord._idBytes),
    );
    o += ContentRecord._idBytes;
    final created = d.getUint64(o, Endian.little);
    o += 8;
    final modified = d.getUint64(o, Endian.little);
    o += 8;
    final textLen = d.getUint32(o, Endian.little);
    o += 4;
    if (o + textLen > body.length) return null;
    // A note whose declared length runs past the body is malformed, and
    // `utf8.decode` on a truncated sequence would throw.
    final text = utf8.decode(
      Uint8List.sublistView(body, o, o + textLen),
      allowMalformed: true,
    );
    o += textLen;
    final name = ContentRecord.parseName(body, d, o);
    if (name == null) return null;
    return NoteRecord(
      id: id,
      created: created,
      modified: modified,
      text: text,
      name: name,
    );
  }

  /// The inverse of [parse], byte for byte.
  Uint8List encode() {
    final encoded = utf8.encode(text);
    final nameBytes = ContentRecord.encodeName(name);
    final out = Uint8List(
      ContentRecord._idBytes + 8 + 8 + 4 + encoded.length + nameBytes.length,
    );
    final d = ByteData.sublistView(out);
    var o = 0;
    out.setRange(o, o + ContentRecord._idBytes, id);
    o += ContentRecord._idBytes;
    d.setUint64(o, created, Endian.little);
    o += 8;
    d.setUint64(o, modified, Endian.little);
    o += 8;
    d.setUint32(o, encoded.length, Endian.little);
    o += 4;
    out.setRange(o, o + encoded.length, encoded);
    o += encoded.length;
    out.setRange(o, o + nameBytes.length, nameBytes);
    return out;
  }

  IndexRecord toIndexRecord() =>
      IndexRecord(type: RecordType.note, body: encode());

  /// The largest note one index block can hold.
  static int get maximumTextBytes =>
      maxBodyBytes -
      IndexBlock.headerBytes -
      5 -
      (ContentRecord._idBytes + 8 + 8 + 4) -
      (2 + ContentRecord.maximumNameBytes);
}

class AudioRecord extends ContentRecord {
  const AudioRecord({
    required super.id,
    required super.created,
    required this.durationMs,
    required this.byteLength,
    required this.codecConfig,
    required this.extents,
    super.name,
  });

  final int durationMs;
  final int byteLength;

  /// The codec's `AudioSpecificConfig` — two bytes in practice, stored because
  /// a decoder cannot start without it.
  final Uint8List codecConfig;

  final List<Extent> extents;

  static AudioRecord? parse(Uint8List body) {
    if (body.length < ContentRecord._idBytes + 8 + 4 + 8 + 1) return null;
    final d = ByteData.sublistView(body);
    var o = 0;
    final id = Uint8List.fromList(
      Uint8List.sublistView(body, o, o + ContentRecord._idBytes),
    );
    o += ContentRecord._idBytes;
    final created = d.getUint64(o, Endian.little);
    o += 8;
    final durationMs = d.getUint32(o, Endian.little);
    o += 4;
    final byteLength = d.getUint64(o, Endian.little);
    o += 8;
    final csdLen = d.getUint8(o);
    o += 1;
    if (o + csdLen > body.length) return null;
    final csd = Uint8List.fromList(Uint8List.sublistView(body, o, o + csdLen));
    o += csdLen;
    final parsed = _parseExtents(body, d, o);
    if (parsed == null) return null;
    final name = ContentRecord.parseName(body, d, parsed.end);
    if (name == null) return null;
    return AudioRecord(
      id: id,
      created: created,
      durationMs: durationMs,
      byteLength: byteLength,
      codecConfig: csd,
      extents: parsed.extents,
      name: name,
    );
  }

  /// The inverse of [parse], byte for byte.
  Uint8List encode() {
    if (codecConfig.length > 0xFF) {
      throw ArgumentError('csd of ${codecConfig.length} does not fit in a u8');
    }
    final extentBytes = encodeExtents(extents);
    final nameBytes = ContentRecord.encodeName(name);
    final out = Uint8List(
      ContentRecord._idBytes +
          8 +
          4 +
          8 +
          1 +
          codecConfig.length +
          extentBytes.length +
          nameBytes.length,
    );
    final d = ByteData.sublistView(out);
    var o = 0;
    out.setRange(o, o + ContentRecord._idBytes, id);
    o += ContentRecord._idBytes;
    d.setUint64(o, created, Endian.little);
    o += 8;
    d.setUint32(o, durationMs, Endian.little);
    o += 4;
    d.setUint64(o, byteLength, Endian.little);
    o += 8;
    d.setUint8(o, codecConfig.length);
    o += 1;
    out.setRange(o, o + codecConfig.length, codecConfig);
    o += codecConfig.length;
    out.setRange(o, o + extentBytes.length, extentBytes);
    o += extentBytes.length;
    out.setRange(o, o + nameBytes.length, nameBytes);
    return out;
  }

  IndexRecord toIndexRecord() =>
      IndexRecord(type: RecordType.audio, body: encode());

  AudioRecord withExtentMoved({required int from, required int to}) =>
      AudioRecord(
        id: id,
        created: created,
        durationMs: durationMs,
        byteLength: byteLength,
        codecConfig: codecConfig,
        extents: remapExtent(extents, from: from, to: to),
        name: name,
      );
}

class PhotoRecord extends ContentRecord {
  const PhotoRecord({
    required super.id,
    required super.created,
    required this.width,
    required this.height,
    required this.byteLength,
    required this.extents,
    super.name,
  });

  final int width;
  final int height;
  final int byteLength;
  final List<Extent> extents;

  static PhotoRecord? parse(Uint8List body) {
    if (body.length < ContentRecord._idBytes + 8 + 2 + 2 + 8) return null;
    final d = ByteData.sublistView(body);
    var o = 0;
    final id = Uint8List.fromList(
      Uint8List.sublistView(body, o, o + ContentRecord._idBytes),
    );
    o += ContentRecord._idBytes;
    final created = d.getUint64(o, Endian.little);
    o += 8;
    final width = d.getUint16(o, Endian.little);
    o += 2;
    final height = d.getUint16(o, Endian.little);
    o += 2;
    final byteLength = d.getUint64(o, Endian.little);
    o += 8;
    final parsed = _parseExtents(body, d, o);
    if (parsed == null) return null;
    final name = ContentRecord.parseName(body, d, parsed.end);
    if (name == null) return null;
    return PhotoRecord(
      id: id,
      created: created,
      width: width,
      height: height,
      byteLength: byteLength,
      extents: parsed.extents,
      name: name,
    );
  }

  /// The inverse of [parse], byte for byte.
  Uint8List encode() {
    if (width > 0xFFFF || height > 0xFFFF) {
      throw ArgumentError('$width×$height does not fit in two u16 fields');
    }
    final extentBytes = encodeExtents(extents);
    final nameBytes = ContentRecord.encodeName(name);
    final out = Uint8List(
      ContentRecord._idBytes +
          8 +
          2 +
          2 +
          8 +
          extentBytes.length +
          nameBytes.length,
    );
    final d = ByteData.sublistView(out);
    var o = 0;
    out.setRange(o, o + ContentRecord._idBytes, id);
    o += ContentRecord._idBytes;
    d.setUint64(o, created, Endian.little);
    o += 8;
    d.setUint16(o, width, Endian.little);
    o += 2;
    d.setUint16(o, height, Endian.little);
    o += 2;
    d.setUint64(o, byteLength, Endian.little);
    o += 8;
    out.setRange(o, o + extentBytes.length, extentBytes);
    o += extentBytes.length;
    out.setRange(o, o + nameBytes.length, nameBytes);
    return out;
  }

  IndexRecord toIndexRecord() =>
      IndexRecord(type: RecordType.photo, body: encode());

  PhotoRecord withExtentMoved({required int from, required int to}) =>
      PhotoRecord(
        id: id,
        created: created,
        width: width,
        height: height,
        byteLength: byteLength,
        extents: remapExtent(extents, from: from, to: to),
        name: name,
      );
}

/// `count u32` then `count × (start u32, blocks u32)`.
({List<Extent> extents, int end})? _parseExtents(
  Uint8List body,
  ByteData d,
  int offset,
) {
  var o = offset;
  if (o + 4 > body.length) return null;
  final count = d.getUint32(o, Endian.little);
  o += 4;
  // A declared count that cannot fit is malformed. Checked before allocating,
  // so a corrupt u32 cannot ask for a list of four billion entries.
  if (o + count * Extent.encodedBytes > body.length) return null;
  final out = <Extent>[];
  for (var i = 0; i < count; i++) {
    out.add(
      Extent(
        start: d.getUint32(o, Endian.little),
        blocks: d.getUint32(o + 4, Endian.little),
      ),
    );
    o += 8;
  }
  return (extents: out, end: o);
}
