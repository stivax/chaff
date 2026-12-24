/// The index chain: written by `CREATE_SPACE`, walked by every open.
library;

import 'dart:typed_data';

import '../container/block.dart';
import '../container/block_codec.dart';
import '../container/block_key.dart';
import '../container/container_file.dart';
import '../container/content_record.dart';
import '../container/copy_on_write.dart';
import '../container/index_block.dart';
import '../container/reserve_ledger.dart';
import '../container/space_allocator.dart';
import '../keys/secure_key.dart';

/// Walks a space's index chain and collects its records.
class IndexChainReader {
  const IndexChainReader({
    required BlockOpener codec,
    required BlockKeyDeriver blockKeys,
  }) : _codec = codec,
       _blockKeys = blockKeys;

  final BlockOpener _codec;
  final BlockKeyDeriver _blockKeys;

  /// Every record in the chain, in order, or `null` if the chain is broken.
  Future<List<IndexRecord>?> read({
    required ContainerFile container,
    required SecureKey dek,
    required int head,
    int maxBlocks = 4096,
  }) async {
    final walked = await walk(
      container: container,
      dek: dek,
      head: head,
      maxBlocks: maxBlocks,
    );
    return walked?.records;
  }

  /// [read], and the positions the walk visited.
  Future<ChainWalk?> walk({
    required ContainerFile container,
    required SecureKey dek,
    required int head,
    int maxBlocks = 4096,
  }) async {
    final records = <IndexRecord>[];
    final positions = <int>[];
    final seen = <int>{};
    var next = head;

    while (next != 0) {
      if (!seen.add(next)) return null; // a cycle
      if (seen.length > maxBlocks) return null;
      if (next < 0 || next >= container.geometry.totalBlocks) return null;

      final key = _blockKeys.keyFor(dek: dek, index: next);
      try {
        final payload = _codec.open(
          key: key,
          block: await container.readBlock(next),
        );
        if (payload == null || payload.type != BlockType.indexBlock) {
          return null;
        }
        final block = IndexBlock.parse(payload.body);
        if (block == null) return null;
        positions.add(next);
        // Copied out: `payload.body` is a view over a buffer the next iteration
        // reuses, and a record that aliases it would change under the caller's
        // feet.
        for (final r in block.records) {
          records.add(
            IndexRecord(type: r.type, body: Uint8List.fromList(r.body)),
          );
        }
        next = block.nextIndex;
      } finally {
        key.dispose();
      }
    }
    if (!_withinGrid(records, container.geometry.totalBlocks)) return null;
    return ChainWalk(positions: positions, records: records);
  }

  /// Whether every block the records name exists, and no more are named than
  /// exist.
  static bool _withinGrid(List<IndexRecord> records, int totalBlocks) {
    bool inside(int start, int count) =>
        start >= 1 && count >= 0 && start + count <= totalBlocks;

    var media = 0;
    var owned = 0;
    var ballast = 0;
    for (final record in records) {
      switch (record.type) {
        case RecordType.ownedRun || RecordType.ballastRun:
          final run = BlockRun.parse(record.body);
          if (run == null) continue;
          if (!inside(run.start, run.count)) return false;
          if (record.type == RecordType.ownedRun) {
            owned += run.count;
            if (owned > totalBlocks) return false;
          } else {
            ballast += run.count;
            if (ballast > totalBlocks) return false;
          }
        case RecordType.photo || RecordType.audio:
          final extents = switch (ContentRecord.parse(record)) {
            AudioRecord(:final extents) => extents,
            PhotoRecord(:final extents) => extents,
            _ => const <Extent>[],
          };
          for (final extent in extents) {
            if (!inside(extent.start, extent.blocks)) return false;
            media += extent.blocks;
            if (media > totalBlocks) return false;
          }
          final named = <int>{};
          for (final extent in extents) {
            for (final position in extent.positions) {
              if (!named.add(position)) return false;
            }
          }
        case RecordType.note:
          break;
      }
    }
    return true;
  }
}

/// A chain, and the blocks it occupies.
class ChainWalk {
  const ChainWalk({required this.positions, required this.records});

  /// Head first, in chain order. Every one of these is live: the root now on
  /// disk names the first and each block names the next.
  final List<int> positions;

  final List<IndexRecord> records;
}

/// Lays a record stream out across as many blocks as it needs.
class IndexChainWriter {
  const IndexChainWriter({
    required CopyOnWriteWriter writer,
    required BlockKeyDeriver blockKeys,
  }) : _writer = writer,
       _blockKeys = blockKeys;

  final CopyOnWriteWriter _writer;
  final BlockKeyDeriver _blockKeys;

  /// Seals [records] into the chain occupying [positions], head first.
  List<PendingWrite> seal({
    required SecureKey dek,
    required List<int> positions,
    required List<IndexRecord> records,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
  }) {
    if (positions.isEmpty) throw ArgumentError('the chain needs a head');

    final blocks = layout(positions: positions, records: records);

    final writes = <PendingWrite>[];
    for (final block in blocks) {
      final key = _blockKeys.keyFor(dek: dek, index: block.position);
      try {
        writes.add(
          _writer.prepare(
            key: key,
            payload: block.payload,
            position: block.position,
            ownership: ownership,
            ledger: ledger,
          ),
        );
      } finally {
        key.dispose();
      }
    }
    return writes;
  }

  /// `CREATE_SPACE` seals directly, because it has no session to enqueue into —
  /// it is what brings the space into existence.
  List<ChainBlockLayout> layout({
    required List<int> positions,
    required List<IndexRecord> records,
  }) {
    if (positions.isEmpty) throw ArgumentError('the chain needs a head');

    final groups = _split(records, positions.length);
    if (groups.length > positions.length) {
      throw ArgumentError(
        'the record stream needs ${groups.length} blocks and was given '
        '${positions.length}',
      );
    }

    final out = <ChainBlockLayout>[];
    for (var i = 0; i < groups.length; i++) {
      final isLast = i == groups.length - 1;
      final block = IndexBlock(
        nextIndex: isLast ? 0 : positions[i + 1],
        records: groups[i],
      );
      out.add(
        ChainBlockLayout(
          position: positions[i],
          payload: BlockPayload(
            type: BlockType.indexBlock,
            flags: 0,
            body: block.encode(),
          ),
        ),
      );
    }
    return out;
  }

  /// How many blocks a record stream needs.
  static int blocksFor(List<IndexRecord> records) =>
      _split(records, records.length + 1).length;

  /// Greedy fill, because a record cannot straddle a block boundary.
  static List<List<IndexRecord>> _split(List<IndexRecord> records, int cap) {
    final groups = <List<IndexRecord>>[<IndexRecord>[]];
    var used = IndexBlock.headerBytes;
    for (final r in records) {
      final cost = 5 + r.body.length;
      if (cost + IndexBlock.headerBytes > maxBodyBytes) {
        throw ArgumentError('a single record does not fit in a block');
      }
      if (used + cost > maxBodyBytes) {
        groups.add(<IndexRecord>[]);
        used = IndexBlock.headerBytes;
      }
      groups.last.add(r);
      used += cost;
    }
    return groups;
  }
}

/// One `INDEX` block of a laid-out chain, before it is sealed.
class ChainBlockLayout {
  const ChainBlockLayout({required this.position, required this.payload});

  final int position;
  final BlockPayload payload;
}
