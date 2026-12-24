/// An open space's working state: its record stream in memory, and the one
/// session that will write it.
library;

import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../container/block.dart';
import '../container/block_codec.dart';
import '../container/block_key.dart';
import '../container/container_file.dart';
import '../container/content_record.dart';
import '../container/copy_on_write.dart';
import '../container/geometry.dart';
import '../container/index_block.dart';
import '../container/occupancy_store.dart';
import '../container/root_block.dart';
import '../container/root_locator.dart';
import '../container/space_allocator.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/adts.dart';
import '../platform/file_times.dart';
import '../session/session_plan.dart';
import '../session/space_session.dart';
import '../session/write_budget.dart';
import 'index_chain.dart';
import 'open_space.dart';

/// Fetches `occupancy_key` for exactly as long as one operation needs it.
typedef OccupancyKeySource = Future<SecureKey> Function();

/// Builds a [SpaceWorkspace] around a space that is already open.
class SpaceWorkspaceOpener {
  const SpaceWorkspaceOpener({
    required IndexChainReader reader,
    required IndexChainWriter chain,
    required OccupancyStore occupancy,
    required CopyOnWriteWriter writer,
    required RootLocator locator,
    required BlockCodec codec,
    required BlockKeyDeriver blockKeys,
    required SecureKeyAllocator allocator,
    required SpaceAllocator spaceAllocator,
    required FileTimes fileTimes,
    WriteBudget budget = const WriteBudget(),
    SessionPlanner Function()? planner,
  }) : _reader = reader,
       _planner = planner ?? SessionPlanner.new,
       _chain = chain,
       _occupancy = occupancy,
       _writer = writer,
       _locator = locator,
       _codec = codec,
       _blockKeys = blockKeys,
       _allocator = allocator,
       _spaceAllocator = spaceAllocator,
       _fileTimes = fileTimes,
       _budget = budget;

  final IndexChainReader _reader;
  final IndexChainWriter _chain;
  final OccupancyStore _occupancy;
  final CopyOnWriteWriter _writer;
  final RootLocator _locator;
  final BlockCodec _codec;
  final BlockKeyDeriver _blockKeys;
  final SecureKeyAllocator _allocator;
  final SpaceAllocator _spaceAllocator;
  final FileTimes _fileTimes;
  final WriteBudget _budget;

  /// How padding is drawn. Injected only so a test can seed it.
  final SessionPlanner Function() _planner;

  /// Reads the chain, the ledger and the other root generation.
  Future<SpaceWorkspace?> open({
    required ContainerFile container,
    required OpenedSpace space,
    required OccupancyKeySource occupancyKey,
  }) async {
    var live = space;
    var walk = await _reader.walk(
      container: container,
      dek: space.dek,
      head: space.root.indexHead,
    );
    if (walk == null) {
      // A live root over a dead chain falls back one generation.
      final previous = await _previousRoot(container: container, space: space);
      if (previous == null) return null;
      walk = await _reader.walk(
        container: container,
        dek: space.dek,
        head: previous.root.indexHead,
      );
      if (walk == null) return null;
      live = space.atRoot(root: previous.root, rootPosition: previous.position);
    }

    final key = await occupancyKey();
    final Occupancy occ;
    try {
      occ = await _occupancy.loadOrExhausted(
        container: container,
        occupancyKey: key,
      );
    } finally {
      key.dispose();
    }

    final ownership = SpaceOwnership(_ownedBlocks(walk.records));

    final session = SpaceSession(
      container: container,
      writer: _writer,
      planner: _planner(),
      ownership: ownership,
      ledger: occ.ledger,
      dek: live.dek,
      blockKeys: _blockKeys,
      budget: _budget,
    );

    // The chain this session is about to replace is named by the root on disk
    // right now.
    final liveDependents = <int>{
      ...walk.positions,
      ..._extentPositionsOf(walk.records),
    };
    session.protect(liveDependents);
    // Observably redundant today, and kept.
    session.protect(
      await _previousChain(
        container: container,
        space: live,
        current: liveDependents,
      ),
    );

    // The space would overwrite its own root and vanish.
    final roots = rootPositions(
      locator: _locator,
      kek: live.kek,
      geometry: container.geometry,
      probe: live.rootProbe,
    );
    session.protect(roots);

    // With the top-up a sitting starts from at least one full portion, so the
    // guaranteed figure doubles.
    session.topUpAtOpen(
      allocator: _spaceAllocator,
      totalBlocks: container.geometry.totalBlocks,
    );

    return SpaceWorkspace._(
      container: container,
      space: live,
      session: session,
      ownership: ownership,
      occupancy: occ,
      occupancyKey: occupancyKey,
      chain: _chain,
      writer: _writer,
      spaceAllocator: _spaceAllocator,
      occupancyStore: _occupancy,
      fileTimes: _fileTimes,
      codec: _codec,
      blockKeys: _blockKeys,
      allocator: _allocator,
      records: walk.records,
      liveChain: <int>[...walk.positions, ...roots],
    );
  }

  /// Every block the space owns, from its own `OWNED_RUN` records.
  static List<BlockRun> _ownedBlocks(List<IndexRecord> records) => records
      .where((r) => r.type == RecordType.ownedRun)
      .map((r) => BlockRun.parse(r.body))
      .whereType<BlockRun>()
      .toList();

  /// Every media position a chain's records name — the second half of a root's
  /// dependency closure, after the chain positions themselves.
  static Iterable<int> _extentPositionsOf(List<IndexRecord> records) sync* {
    for (final record in records) {
      final parsed = ContentRecord.parse(record);
      final extents = switch (parsed) {
        AudioRecord(:final extents) => extents,
        PhotoRecord(:final extents) => extents,
        _ => const <Extent>[],
      };
      for (final extent in extents) {
        yield* extent.positions;
      }
    }
  }

  /// The chain — and the media — the other root generation names, or nothing.
  Future<Set<int>> _previousChain({
    required ContainerFile container,
    required OpenedSpace space,
    required Set<int> current,
  }) async {
    try {
      final previous = await _previousRoot(container: container, space: space);
      if (previous == null) return const <int>{};
      final walk = await _reader.walk(
        container: container,
        dek: space.dek,
        head: previous.root.indexHead,
      );
      if (walk == null) return const <int>{};
      return <int>{
        ...walk.positions,
        ..._extentPositionsOf(walk.records),
      }.difference(current);
    } catch (_) {
      // The recovery path being unreadable is not a reason to refuse the open.
      return const <int>{};
    }
  }

  /// Read with [space]'s own KEK and probe, so it can only be this space's
  /// root.
  Future<({RootBlock root, int position})?> _previousRoot({
    required ContainerFile container,
    required OpenedSpace space,
  }) async {
    final other = (space.root.generation + 1) % 2;
    try {
      final position = _locator.positionFor(
        kek: space.kek,
        geometry: container.geometry,
        generation: other,
        probe: space.rootProbe,
      );
      final key = _locator.keyFor(
        kek: space.kek,
        generation: other,
        probe: space.rootProbe,
      );
      RootBlock? root;
      var sameDek = false;
      try {
        final payload = _codec.open(
          key: key,
          block: await container.readBlock(position),
        );
        if (payload == null) return null;
        try {
          if (payload.type != BlockType.rootBlock) return null;
          root = RootBlock.parse(payload.body);
          if (root != null) sameDek = _equal(root.dek, space.dek.bytes);
        } finally {
          // The previous root carries the same DEK, and nothing wiped it.
          payload.body.fillRange(0, payload.body.length, 0);
        }
      } finally {
        key.dispose();
      }
      if (root == null || !sameDek || root.flags.duressRoot) return null;
      // A generation at or above the live one is not a predecessor.
      if (root.generation >= space.root.generation) return null;
      return (root: root, position: position);
    } catch (_) {
      return null;
    }
  }

  /// Every byte compared, whatever the first difference.
  static bool _equal(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

/// The record stream of one open space, and the session that will write it.
class SpaceWorkspace {
  SpaceWorkspace._({
    required ContainerFile container,
    required OpenedSpace space,
    required SpaceSession session,
    required SpaceOwnership ownership,
    required Occupancy occupancy,
    required OccupancyKeySource occupancyKey,
    required IndexChainWriter chain,
    required CopyOnWriteWriter writer,
    required SpaceAllocator spaceAllocator,
    required OccupancyStore occupancyStore,
    required FileTimes fileTimes,
    required BlockCodec codec,
    required BlockKeyDeriver blockKeys,
    required SecureKeyAllocator allocator,
    required List<IndexRecord> records,
    required List<int> liveChain,
  }) : _container = container,
       _space = space,
       _session = session,
       _ownership = ownership,
       _occupancy = occupancy,
       _occupancyKey = occupancyKey,
       _chain = chain,
       _writer = writer,
       _spaceAllocator = spaceAllocator,
       _occupancyStore = occupancyStore,
       _fileTimes = fileTimes,
       _codec = codec,
       _blockKeys = blockKeys,
       _allocator = allocator,
       _records = List<IndexRecord>.of(records),
       _liveChain = List<int>.of(liveChain);

  final ContainerFile _container;
  final OpenedSpace _space;
  final SpaceSession _session;
  final SpaceOwnership _ownership;
  final Occupancy _occupancy;
  final OccupancyKeySource _occupancyKey;
  final IndexChainWriter _chain;
  final CopyOnWriteWriter _writer;
  final SpaceAllocator _spaceAllocator;
  final OccupancyStore _occupancyStore;
  final FileTimes _fileTimes;
  final BlockCodec _codec;
  final BlockKeyDeriver _blockKeys;
  final SecureKeyAllocator _allocator;

  /// The whole record stream, ownership records included, in chain order.
  List<IndexRecord> _records;

  /// Where the chain sits right now. Replaced wholesale by a commit.
  final List<int> _liveChain;

  bool _dirty = false;
  bool _committed = false;

  /// Whether anything is waiting to be written.
  bool get hasUnsavedWork => _dirty;

  // Duress roots

  /// The space this session is working in.
  OpenedSpace get space => _space;

  /// The container this session writes.
  ContainerFile get container => _container;

  /// Positions claimed for new duress roots in this session.
  Set<int> get claimedDuressSlots => Set<int>.unmodifiable(_duressSlots);
  final Set<int> _duressSlots = <int>{};

  /// Claims [position] out of this session's ledger for a duress root, and
  /// licenses the one write to it. `false` if the ledger does not hold it.
  bool claimDuressSlot(int position) {
    _assertWritable();
    if (!_occupancy.ledger.claimAt(position)) return false;
    _duressSlots.add(position);
    _session.admitUnowned(position);
    _dirty = true;
    return true;
  }

  /// Queues noise over this space's own duress root at [position].
  void overwriteOwnDuressRoot(int position) {
    _assertWritable();
    // Twice in one sitting is once.
    if (_overwritten.contains(position)) return;
    _overwritten.add(position);
    _session.admitUnowned(position);
    final key = _ephemeralKey();
    try {
      _session.enqueueUnowned(
        PendingWrite(
          position: position,
          bytes: _writer.noise(ephemeralKey: key),
        ),
      );
    } finally {
      key.dispose();
    }
    _dirty = true;
  }

  final Set<int> _overwritten = <int>{};

  /// Undoes [claimDuressSlot] for a root this sitting has not written yet: the
  /// queued root is dropped and the position goes back into the session's
  /// ledger.
  void withdrawDuressSlot(int position) {
    _assertWritable();
    if (!_duressSlots.remove(position)) return;
    _session.withdrawUnowned(position);
    _occupancy.ledger.restore(<int>[position]);
  }

  /// Queues a sealed duress root at a position [claimDuressSlot] admitted. It
  /// is written with this session's commit and counted in it.
  void queueUnowned(PendingWrite write) {
    _assertWritable();
    _session.enqueueUnowned(write);
    _dirty = true;
  }

  void _assertWritable() {
    if (_committed) throw StateError('workspace already committed');
  }

  /// Every content record, in the order the chain holds them.
  List<ContentRecord> get contentRecords =>
      _records.map(ContentRecord.parse).whereType<ContentRecord>().toList();

  /// The space's free stock — its own blocks, and not its room.
  int get freeStock => _session.freeStock;

  bool canKeep(CaptureKind kind) {
    final blocks = gateBlocksFor(kind);
    if (blocks == null) return false;
    return _session.canObtain(
      blocks,
      allocator: _spaceAllocator,
      totalBlocks: _container.geometry.totalBlocks,
    );
  }

  /// Whether [index] is in this sitting's reserve — the live ledger, after the
  /// opening portion and any grant, which the bitmap on the disk does not show
  /// until the commit.
  @visibleForTesting
  bool reserveContains(int index) => _occupancy.ledger.contains(index);

  /// What [canKeep] asks the space for, or `null` when the chain cannot be laid
  /// out at all.
  @visibleForTesting
  int? gateBlocksFor(CaptureKind kind) {
    final int need;
    try {
      need = IndexChainWriter.blocksFor(_withOwnershipRecords(_records)) + 2;
    } on ArgumentError {
      return null;
    }
    // Zero once this session has already held them: the reservation is per
    // session, not per record, so a second capture in one sitting is not
    // charged for a chain that is already reserved.
    final held = _chainReserve.length;
    final chain = need > held ? need - held : 0;
    return chain + captureGateBlocksFor(kind);
  }

  /// The bytes of a media object, or `null`.
  Future<Uint8List?> readObject(ContentRecord record) async {
    final extents = switch (record) {
      AudioRecord(:final extents) => extents,
      PhotoRecord(:final extents) => extents,
      NoteRecord() => const <Extent>[],
    };
    final expected = switch (record) {
      AudioRecord(:final byteLength) => byteLength,
      PhotoRecord(:final byteLength) => byteLength,
      NoteRecord() => 0,
    };
    if (extents.isEmpty) return null;

    // Memory is untouched: after the failure nothing more is accumulated, so
    // the drain holds one block at a time and discards it.
    var failed = false;
    final out = BytesBuilder(copy: false);
    for (final extent in extents) {
      for (final position in extent.positions) {
        if (position < 0 || position >= _container.geometry.totalBlocks) {
          failed = true;
          continue;
        }
        final key = _blockKeys.keyFor(dek: _space.dek, index: position);
        try {
          final payload = _codec.open(
            key: key,
            block: await _blockAt(position),
          );
          if (payload == null || payload.type != BlockType.extentBlock) {
            failed = true;
            continue;
          }
          if (!failed) out.add(payload.body);
        } finally {
          key.dispose();
        }
      }
    }
    if (failed) return null;
    final bytes = out.takeBytes();
    if (bytes.length < expected) return null;
    return Uint8List.sublistView(bytes, 0, expected);
  }

  Stream<Uint8List> readObjectStream(
    ContentRecord record, {
    int fromByte = 0,
  }) async* {
    final extents = switch (record) {
      AudioRecord(:final extents) => extents,
      PhotoRecord(:final extents) => extents,
      NoteRecord() => const <Extent>[],
    };
    final expected = switch (record) {
      AudioRecord(:final byteLength) => byteLength,
      PhotoRecord(:final byteLength) => byteLength,
      NoteRecord() => 0,
    };
    if (extents.isEmpty || fromByte < 0 || fromByte > expected) {
      throw const FormatException('not a readable object');
    }

    // Where each block starts inside the object, so a block entirely before
    // `fromByte` is never read and never decrypted.
    var failed = false;
    var consumed = 0;
    var delivered = 0;
    for (final extent in extents) {
      for (final position in extent.positions) {
        if (!failed && delivered >= expected - fromByte) return;
        if (position < 0 || position >= _container.geometry.totalBlocks) {
          failed = true;
          continue;
        }
        final key = _blockKeys.keyFor(dek: _space.dek, index: position);
        Uint8List body;
        try {
          final payload = _codec.open(
            key: key,
            block: await _blockAt(position),
          );
          if (payload == null || payload.type != BlockType.extentBlock) {
            failed = true;
            continue;
          }
          body = payload.body;
        } finally {
          key.dispose();
        }
        if (failed) continue;

        final blockStart = consumed;
        consumed += body.length;
        if (consumed <= fromByte) continue;

        final from = fromByte > blockStart ? fromByte - blockStart : 0;
        final remaining = expected - fromByte - delivered;
        final to = body.length - from > remaining
            ? from + remaining
            : body.length;
        yield Uint8List.sublistView(body, from, to);
        delivered += to - from;
      }
    }

    // The refusal comes here, after the whole object has been read.
    if (failed || delivered < expected - fromByte) {
      throw const FormatException('the object did not read');
    }
  }

  /// Adds a note, or replaces the one already carrying [id].
  bool upsertNote({
    required Uint8List id,
    required String text,
    required DateTime now,
  }) {
    if (_committed) throw StateError('workspace already committed');

    final stamp = now.millisecondsSinceEpoch;
    final existing = _indexOfNote(id);
    final previous = existing == null
        ? null
        : NoteRecord.parse(_records[existing].body);
    final created = previous?.created ?? stamp;
    final name = previous?.name ?? '';

    final record = NoteRecord(
      id: Uint8List.fromList(id),
      created: created,
      modified: stamp,
      text: text,
      name: name,
    );
    if (record.encode().length + 5 + IndexBlock.headerBytes > maxBodyBytes) {
      return false;
    }
    // A note is small, and the spare block usually covers it — usually is what
    // this method must not rest on, because the cost of being wrong is the
    // whole sitting rather than this note.
    if (!_holdChainForOneMore()) return false;

    final encoded = record.toIndexRecord();
    if (existing == null) {
      _records.add(encoded);
    } else {
      _records[existing] = encoded;
    }
    _dirty = true;
    return true;
  }

  /// The sealed block at [position] — from this session's queue if it is still
  /// there, otherwise from the file.
  Future<Uint8List> _blockAt(int position) async {
    final queued = _session.sealedAt(position);
    if (queued != null) return queued;
    return _container.readBlock(position);
  }

  /// A fresh 16-byte record id.
  Uint8List newRecordId() => _codec.randomBytes(16);

  /// Gives a record the user's own name, or clears it.
  bool renameRecord({required Uint8List id, required String name}) {
    if (_committed) throw StateError('workspace already committed');
    for (var i = 0; i < _records.length; i++) {
      final parsed = ContentRecord.parse(_records[i]);
      if (parsed == null || !_sameId(parsed.id, id)) continue;
      final IndexRecord renamed;
      try {
        renamed = switch (parsed) {
          NoteRecord(:final created, :final modified, :final text) =>
            NoteRecord(
              id: parsed.id,
              created: created,
              modified: modified,
              text: text,
              name: name,
            ).toIndexRecord(),
          AudioRecord(
            :final created,
            :final durationMs,
            :final byteLength,
            :final codecConfig,
            :final extents,
          ) =>
            AudioRecord(
              id: parsed.id,
              created: created,
              durationMs: durationMs,
              byteLength: byteLength,
              codecConfig: codecConfig,
              extents: extents,
              name: name,
            ).toIndexRecord(),
          PhotoRecord(
            :final created,
            :final width,
            :final height,
            :final byteLength,
            :final extents,
          ) =>
            PhotoRecord(
              id: parsed.id,
              created: created,
              width: width,
              height: height,
              byteLength: byteLength,
              extents: extents,
              name: name,
            ).toIndexRecord(),
        };
      } on ArgumentError {
        // A name past the cap. Refused as every other malformed input is.
        return false;
      }
      if (renamed.body.length + 5 + IndexBlock.headerBytes > maxBodyBytes) {
        return false;
      }
      if (!_holdChainForOneMore()) return false;
      _records[i] = renamed;
      _dirty = true;
      return true;
    }
    return false;
  }

  /// Buffers a photograph: splits it into extents, seals each, adds the record.
  bool addPhoto({
    required Uint8List id,
    required int width,
    required int height,
    required Uint8List jpeg,
    required DateTime now,
  }) {
    if (_committed) throw StateError('workspace already committed');
    final extents = _writeExtents(jpeg);
    if (extents == null) return false;
    _records.add(
      PhotoRecord(
        id: Uint8List.fromList(id),
        created: now.millisecondsSinceEpoch,
        width: width,
        height: height,
        byteLength: jpeg.length,
        extents: extents,
      ).toIndexRecord(),
    );
    _dirty = true;
    return true;
  }

  /// Starts a recording.
  AudioSink beginAudio({required Uint8List id, required DateTime now}) {
    if (_committed) throw StateError('workspace already committed');
    return AudioSink._(
      this,
      Uint8List.fromList(id),
      now.millisecondsSinceEpoch,
    );
  }

  /// Splits [bytes] across freshly allocated blocks and seals each one.
  List<Extent>? _writeExtents(Uint8List bytes) {
    // Nothing is written into a session whose commit has begun. The public
    // entry points have always refused a committed workspace.
    if (_committed) return null;
    // The workspace's own copy: modifiable whatever the caller handed over, and
    // the only buffer this method is ever allowed to zero.
    final owned = Uint8List.fromList(bytes);
    final extents = <Extent>[];
    var offset = 0;
    while (offset < owned.length) {
      final take = owned.length - offset < maxBodyBytes
          ? owned.length - offset
          : maxBodyBytes;
      final position = _nextExtentPosition();
      if (position == null) return null;
      _session.enqueue(
        QueuedWrite(
          position: position,
          payload: BlockPayload(
            type: BlockType.extentBlock,
            flags: 0,
            // Copied out of the copy. [owned] is zeroed below, after every
            // payload has already been sealed at its enqueue, so a view would
            // survive too.
            body: Uint8List.fromList(
              Uint8List.sublistView(owned, offset, offset + take),
            ),
          ),
        ),
      );
      extents.add(Extent(start: position, blocks: 1));
      offset += take;
    }
    owned.fillRange(0, owned.length, 0);
    return coalesceExtents(extents);
  }

  /// One more block for media, or `null`.
  int? _nextExtentPosition() {
    // A media block handed out while the chain has no room is the last free
    // block going to the thing that can be refused honestly, taken by the thing
    // that cannot.
    if (!_holdChainForOneMore()) return null;
    if (_segmentReserve.isNotEmpty) {
      final position = _segmentReserve.removeAt(0);
      _extentsWritten.add(position);
      return position;
    }
    try {
      final out = _session.positionsFor(
        count: 1,
        allocator: _spaceAllocator,
        totalBlocks: _container.geometry.totalBlocks,
      );
      _extentsWritten.addAll(out);
      return out.isEmpty ? null : out.first;
    } catch (_) {
      return null;
    }
  }

  /// Extent blocks this session has filled.
  final List<int> _extentsWritten = <int>[];

  /// Blocks held for the index chain, taken before media may have them.
  final List<int> _chainReserve = <int>[];

  /// Blocks held for the audio segment being recorded.
  final List<int> _segmentReserve = <int>[];

  /// Holds up to [blocks] for the next audio segment, and never refuses.
  int reserveSegment(int blocks) {
    if (_committed) throw StateError('workspace already committed');
    if (_segmentReserve.length >= blocks) return _segmentReserve.length;
    if (!_holdChainForOneMore()) return _segmentReserve.length;
    _segmentReserve.addAll(
      _session.positionsUpTo(
        count: blocks - _segmentReserve.length,
        allocator: _spaceAllocator,
        totalBlocks: _container.geometry.totalBlocks,
      ),
    );
    return _segmentReserve.length;
  }

  /// Hands the segment's unused tail back to the space's free pool.
  void releaseSegmentReserve() {
    // A release is a change to the session's allocation, and a commit that has
    // begun owns the session.
    if (_committed) return;
    if (_segmentReserve.isEmpty) return;
    _session.release(_segmentReserve);
    _segmentReserve.clear();
  }

  /// Grows [_chainReserve] to [count] blocks. `false` if it cannot.
  bool _holdChain(int count) {
    if (_chainReserve.length >= count) return true;
    try {
      _chainReserve.addAll(
        _session.positionsFor(
          count: count - _chainReserve.length,
          allocator: _spaceAllocator,
          totalBlocks: _container.geometry.totalBlocks,
        ),
      );
    } catch (_) {
      return false;
    }
    return _chainReserve.length >= count;
  }

  /// Holds enough chain for the stream as it stands plus one more record.
  bool _holdChainForOneMore() {
    try {
      return _holdChain(
        IndexChainWriter.blocksFor(_withOwnershipRecords(_records)) + 2,
      );
    } on ArgumentError {
      // A record that does not fit a block at all — the same refusal, taken
      // here rather than at the commit that could not lay the chain out.
      return false;
    }
  }

  int? _indexOfNote(Uint8List id) {
    for (var i = 0; i < _records.length; i++) {
      if (_records[i].type != RecordType.note) continue;
      final note = NoteRecord.parse(_records[i].body);
      if (note == null) continue;
      if (_sameId(note.id, id)) return i;
    }
    return null;
  }

  static bool _sameId(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Writes the session — once, whether or not anything changed.
  Future<RootBlock?> commit() async {
    if (_committed) throw StateError('workspace already committed');
    _committed = true;

    try {
      final positions = _positionsForChain();
      if (positions == null) return null;
      _session.reserveForSealLast(positions);

      var head = positions.first;
      final indexBlocks = positions.length;

      // The ledger lands before the bytes it licenses.
      final key = await _occupancyKey();
      try {
        await _occupancyStore.save(
          container: _container,
          occupancyKey: key,
          occupancy: _occupancy,
        );
      } finally {
        key.dispose();
      }

      final shape = await _session.commit(
        kek: _space.kek,
        rootProbe: _space.rootProbe,
        root: () => RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: _space.root.generation + 1,
          dek: Uint8List.fromList(_space.dek.bytes),
          indexHead: head,
          indexBlocks: indexBlocks,
          ownedBlocks: _ownership.blockCount,
          flags: _space.root.flags,
          createdProfile: _space.root.createdProfile,
        ),
        ephemeralKey: _ephemeralKey,
        sealLastBlocks: positions.length,
        sealLast: () => _sealChain(positions),
        onRelocated: ({required int from, required int to}) {
          // A moved extent's record must be corrected here, while the chain is
          // still unsealed.
          _records = _records
              .map((r) => _moved(r, from: from, to: to))
              .toList();
          if (from == head) head = to;
        },
      );
      assert(
        shape.totalBlocks >= shape.realBlocks,
        'padding cannot be negative',
      );

      _fileTimes.reset(_container.path);

      return RootBlock(
        formatVersion: RootBlock.currentVersion,
        generation: _space.root.generation + 1,
        dek: _space.root.dek,
        indexHead: head,
        indexBlocks: indexBlocks,
        ownedBlocks: _ownership.blockCount,
        flags: _space.root.flags,
        createdProfile: _space.root.createdProfile,
      );
    } on SealCountMismatch {
      // The one cause that is this code's own defect is not folded in here.
      rethrow;
    } catch (_) {
      // Every cause, without inspection.
      return null;
    }
  }

  /// Fresh positions for the whole chain, ownership records refreshed.
  List<int>? _positionsForChain() {
    _records = _withOwnershipRecords(_records);
    // One spare block, and it costs nothing. A relocation splits an extent run
    // into up to three, so correcting the records can make them larger — and
    // the block count has to be declared before the padding runs, because it
    // decides the budget level.
    var needed = IndexChainWriter.blocksFor(_records) + 1;
    if (!_holdChain(needed)) return null;

    _records = _withOwnershipRecords(_records);
    needed = IndexChainWriter.blocksFor(_records) + 1;
    if (!_holdChain(needed)) return null;

    // [_holdChainForOneMore] holds room for one more record than the stream
    // carries, and at this point no more records are coming.
    final positions = _chainReserve.sublist(0, needed);
    final surplus = _chainReserve.sublist(needed);
    if (surplus.isNotEmpty) _session.release(surplus);
    _chainReserve
      ..clear()
      ..addAll(positions);
    return positions;
  }

  /// Seals the chain across [positions], after every relocation is known.
  List<PendingWrite> _sealChain(List<int> positions) {
    final blocks = _chain.layout(positions: positions, records: _records);
    final out = <PendingWrite>[
      for (final block in blocks)
        _session.sealFor(position: block.position, payload: block.payload),
    ];
    for (var i = blocks.length; i < positions.length; i++) {
      final key = _ephemeralKey();
      try {
        out.add(
          PendingWrite(
            position: positions[i],
            bytes: _writer.noise(ephemeralKey: key),
          ),
        );
      } finally {
        key.dispose();
      }
    }
    return out;
  }

  /// One record with [from] renamed to [to], or unchanged.
  IndexRecord _moved(IndexRecord record, {required int from, required int to}) {
    switch (record.type) {
      case RecordType.photo:
        final photo = PhotoRecord.parse(record.body);
        if (photo == null) return record;
        return photo.withExtentMoved(from: from, to: to).toIndexRecord();
      case RecordType.audio:
        final audio = AudioRecord.parse(record.body);
        if (audio == null) return record;
        return audio.withExtentMoved(from: from, to: to).toIndexRecord();
      case RecordType.note:
      case RecordType.ownedRun:
      case RecordType.ballastRun:
        return record;
    }
  }

  /// The content records, followed by ownership recomputed from scratch.
  List<IndexRecord> _withOwnershipRecords(List<IndexRecord> records) {
    final content = records
        .where(
          (r) =>
              r.type != RecordType.ownedRun && r.type != RecordType.ballastRun,
        )
        .toList();
    return <IndexRecord>[
      ...content,
      for (final run in _ownership.runs)
        IndexRecord(type: RecordType.ownedRun, body: run.encode()),
      for (final run in _ballastRuns())
        IndexRecord(type: RecordType.ballastRun, body: run.encode()),
    ];
  }

  /// Owned blocks that hold nothing: everything except the live chain and the
  /// space's own root blocks.
  List<BlockRun> _ballastRuns() {
    final held = _liveChain.toSet();
    final out = <BlockRun>[];
    for (final run in _ownership.runs) {
      var start = run.start;
      for (var i = run.start; i < run.start + run.count; i++) {
        if (!held.contains(i)) continue;
        if (i > start) out.add(BlockRun(start: start, count: i - start));
        start = i + 1;
      }
      final end = run.start + run.count;
      if (end > start) out.add(BlockRun(start: start, count: end - start));
    }
    return out;
  }

  /// A key no block is ever opened with.
  SecureKey _ephemeralKey() {
    final key = _allocator.allocate(32);
    final seed = _codec.randomBytes(32);
    key.bytes.setAll(0, seed);
    seed.fillRange(0, seed.length, 0);
    return key;
  }
}

/// Free-standing rather than a method, because `CREATE_SPACE` needs the same
/// two numbers and a second derivation would be a second place to get the
/// generation arithmetic wrong.
Set<int> rootPositions({
  required RootLocator locator,
  required SecureKey kek,
  required ContainerGeometry geometry,
  required int probe,
}) => <int>{
  for (var generation = 0; generation < 2; generation++)
    locator.positionFor(
      kek: kek,
      geometry: geometry,
      generation: generation,
      probe: probe,
    ),
};

/// A recording in progress.
const int audioSegmentBlocks = 76;

/// The cut point, in bytes of framed stream.
const int audioSegmentBytes = audioSegmentBlocks * maxBodyBytes;

/// The worst case one photograph could need, in blocks.
const int photoWorstCaseBlocks = 32;

/// One block, and the asymmetry with [photoWorstCaseBlocks] is the point.
const int audioGateBlocks = 1;

enum CaptureKind { audio, photo }

/// What [kind] cannot begin without, in blocks.
int captureGateBlocksFor(CaptureKind kind) => switch (kind) {
  CaptureKind.audio => audioGateBlocks,
  CaptureKind.photo => photoWorstCaseBlocks,
};

class AudioSink {
  AudioSink._(this._workspace, this._id, this._created);

  final SpaceWorkspace _workspace;

  /// The id of the segment being recorded.
  Uint8List _id;

  /// When the segment being recorded began, in epoch milliseconds.
  int _created;

  /// Not-yet-sealed plaintext, bounded by the block body.
  final Uint8List _buffer = Uint8List(maxBodyBytes);
  int _fill = 0;

  List<Extent> _extents = <Extent>[];

  int _bytes = 0;
  bool _closed = false;
  bool _failed = false;

  /// Where the frame boundaries are.
  final AdtsScanner _scanner = AdtsScanner();

  /// Frames of the current segment — the only source for its duration.
  int _segmentFrames = 0;

  /// Milliseconds already recorded into finished segments.
  int _elapsedMs = 0;

  /// Whether the reservation for the current segment is held.
  bool _reserved = false;

  /// Segments already added as records.
  int _segments = 0;

  /// Whether every chunk so far reached a block.
  bool get isHealthy => !_failed;

  /// The workspace this recording writes into, and no other — what a hold on
  /// its behalf must be counted against.
  SpaceWorkspace get workspace => _workspace;

  /// Milliseconds of audio this sink has actually been handed, from its own
  /// frames.
  int get recordedMs => _elapsedMs + _segmentDurationMs;

  /// Seals one chunk. Returns `false` once anything has failed.
  bool append(Uint8List chunk) {
    if (_closed) throw StateError('recording already finished');
    if (_failed) return false;
    try {
      // A reservation that comes back short does not end anything: the blocks
      // after it are taken one at a time as they always were.
      _reserveSegment();

      // The cut, and it may only land on a frame boundary. The scanner has seen
      // every byte appended so far, and `isComplete` means those bytes ended on
      // one.
      if (_bytes > 0 &&
          _bytes + chunk.length > audioSegmentBytes &&
          _scanner.isComplete) {
        if (!_cut()) return false;
        _reserveSegment();
      }

      final frames = _scanner.add(chunk);
      if (frames != null) _segmentFrames += frames.length;

      var offset = 0;
      while (offset < chunk.length) {
        final room = maxBodyBytes - _fill;
        final take = chunk.length - offset < room
            ? chunk.length - offset
            : room;
        _buffer.setRange(_fill, _fill + take, chunk, offset);
        _fill += take;
        offset += take;
        if (_fill == maxBodyBytes) {
          final written = _workspace._writeExtents(
            Uint8List.sublistView(_buffer, 0, _fill),
          );
          if (written == null) {
            _failed = true;
            return false;
          }
          _extents.addAll(written);
          // Sealed already; the sink's own copy of the consumed region is not
          // needed any more.
          _buffer.fillRange(0, _fill, 0);
          _fill = 0;
        }
      }
      _bytes += chunk.length;
      return true;
    } catch (_) {
      _failed = true;
      return false;
    }
  }

  /// Ends the recording and adds its record.
  bool finish({required int durationMs, required Uint8List codecConfig}) {
    if (_closed) throw StateError('recording already finished');
    _closed = true;

    // The encoder's sample count stays the source for the recording as a whole,
    // which is what keeps `AdtsStream.duration` an independent second
    // measurement.
    final tail = durationMs - _elapsedMs;
    final stored = _closeSegment(
      durationMs: tail < 0 ? 0 : tail,
      codecConfig: codecConfig,
    );

    // Whatever the outcome, no plaintext lingers past the recording's end — a
    // recording that failed keeps bytes here otherwise, and the sink is dropped
    // without any later zeroing point.
    _buffer.fillRange(0, _buffer.length, 0);
    _fill = 0;
    _workspace.releaseSegmentReserve();
    _reserved = false;

    // `true` when anything of this recording is in the space.
    return stored || _segments > 0;
  }

  /// Reserves the current segment's blocks unless they are already held.
  void _reserveSegment() {
    if (_reserved) return;
    _workspace.reserveSegment(audioSegmentBlocks);
    _reserved = true;
  }

  /// Ends the current segment and starts the next one.
  bool _cut() {
    final stored = _closeSegment(
      durationMs: _segmentDurationMs,
      codecConfig: _scannerConfig,
    );
    if (!stored) {
      _failed = true;
      return false;
    }
    _elapsedMs += _segmentDurationMs;
    _workspace.releaseSegmentReserve();
    _reserved = false;
    _id = _workspace.newRecordId();
    _created += _segmentDurationMs;
    _extents = <Extent>[];
    _bytes = 0;
    _segmentFrames = 0;
    _segments++;
    return true;
  }

  /// Seals what is buffered and adds this segment's record.
  bool _closeSegment({
    required int durationMs,
    required Uint8List codecConfig,
  }) {
    if (!_failed && _fill > 0) {
      try {
        final written = _workspace._writeExtents(
          Uint8List.sublistView(_buffer, 0, _fill),
        );
        if (written == null) {
          _failed = true;
        } else {
          _extents.addAll(written);
        }
      } catch (_) {
        _failed = true;
      }
      _buffer.fillRange(0, _fill, 0);
      _fill = 0;
    }
    if (_failed || _extents.isEmpty || codecConfig.isEmpty) return false;
    // A record added after the commit began is a record the commit may already
    // have laid its chain without.
    if (_workspace._committed) return false;
    _workspace._records.add(
      AudioRecord(
        id: _id,
        created: _created,
        durationMs: durationMs,
        byteLength: _bytes,
        codecConfig: Uint8List.fromList(codecConfig),
        extents: coalesceExtents(_extents),
      ).toIndexRecord(),
    );
    _workspace._dirty = true;
    return true;
  }

  /// One AAC-LC access unit is 1024 samples whatever the bitrate, so frames and
  /// the sample rate are a duration.
  int get _segmentDurationMs {
    final parameters = _scanner.parameters;
    if (parameters == null || parameters.sampleRate == 0) return 0;
    return _segmentFrames * aacSamplesPerFrame * 1000 ~/ parameters.sampleRate;
  }

  /// `csd-0` as the stream's own frames describe it.
  Uint8List get _scannerConfig =>
      _scanner.parameters?.codecConfig ?? Uint8List(0);
}
