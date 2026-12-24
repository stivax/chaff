/// A session: everything a space does between opening and closing.
library;

import 'dart:typed_data';

import '../container/block.dart';
import '../container/block_key.dart';
import '../container/container_file.dart';
import '../container/copy_on_write.dart';
import '../container/reserve_ledger.dart';
import '../container/root_block.dart';
import '../container/space_allocator.dart';
import '../keys/secure_key.dart';
import 'session_plan.dart';
import 'write_budget.dart';

/// Reported when padding variant (a) moves one of the space's own blocks.
typedef BlockRelocated = void Function({required int from, required int to});

/// One buffered change.
class QueuedWrite {
  const QueuedWrite({required this.position, required this.payload});

  final int position;
  final BlockPayload payload;
}

/// Writes whose content depends on where the padding put things.
typedef SealLast = List<PendingWrite> Function();

/// The chain blocks sealed last were not as many as declared.
class SealCountMismatch extends Error {
  SealCountMismatch({required this.produced, required this.declared});

  final int produced;
  final int declared;

  @override
  String toString() => 'sealLast produced $produced blocks, declared $declared';
}

/// Refused because the space already took its one grant this session.
class GrantAlreadyTaken implements Exception {
  const GrantAlreadyTaken();

  @override
  String toString() => 'GrantAlreadyTaken';
}

/// What a commit actually wrote, for tests and for nothing else.
class CommitShape {
  const CommitShape({
    required this.realBlocks,
    required this.paddingBlocks,
    required this.totalBlocks,
  });

  final int realBlocks;
  final int paddingBlocks;
  final int totalBlocks;
}

/// Buffers a space's changes and commits them as one shaped write.
class SpaceSession {
  SpaceSession({
    required ContainerFile container,
    required CopyOnWriteWriter writer,
    required SessionPlanner planner,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
    required SecureKey dek,
    required BlockKeyDeriver blockKeys,
    WriteBudget budget = const WriteBudget(),
  }) : _container = container,
       _writer = writer,
       _planner = planner,
       _ownership = ownership,
       _ledger = ledger,
       _dek = dek,
       _blockKeys = blockKeys,
       _budget = budget;

  final ContainerFile _container;
  final CopyOnWriteWriter _writer;
  final SessionPlanner _planner;
  final SpaceOwnership _ownership;
  final ReserveLedger _ledger;
  final SecureKey _dek;
  final BlockKeyDeriver _blockKeys;
  final WriteBudget _budget;

  /// Already sealed. Sealing happens at [enqueue], not at [commit].
  final List<PendingWrite> _queued = <PendingWrite>[];
  bool _grantTaken = false;
  bool _closed = false;

  /// Blocks the space has occupied and may re-encrypt as padding.
  final List<int> _ownOccupied = <int>[];

  /// Positions [positionsFor] has already promised this session.
  final Set<int> _handedOut = <int>{};

  /// Blocks a root generation still on disk depends on.
  final Set<int> _protected = <int>{};

  /// Seals a change and queues the ciphertext. Nothing reaches the container
  /// until [commit].
  void enqueue(QueuedWrite write) {
    _assertOpen();
    _queued.add(sealFor(position: write.position, payload: write.payload));
  }

  /// Positions this session may write although they are in neither list — see
  /// [admitUnowned].
  final Set<int> _unownedAdmitted = <int>{};

  /// Licenses one write to a block in neither list.
  void admitUnowned(int position) {
    _assertOpen();
    _unownedAdmitted.add(position);
  }

  /// Queues a block already sealed by its caller, at an admitted position.
  void enqueueUnowned(PendingWrite write) {
    _assertOpen();
    if (!_unownedAdmitted.contains(write.position)) {
      throw const AllocationRefused();
    }
    // One write per position.
    _queued
      ..removeWhere((q) => q.position == write.position)
      ..add(write);
  }

  /// Takes back an admitted write that has not reached the disk — a duress root
  /// added and then removed in the same sitting.
  void withdrawUnowned(int position) {
    _assertOpen();
    if (!_unownedAdmitted.remove(position)) return;
    _queued.removeWhere((q) => q.position == position);
  }

  /// The sealed block queued for [position], or `null` if none is.
  Uint8List? sealedAt(int position) {
    for (var i = _queued.length - 1; i >= 0; i--) {
      // Backwards: a position written twice in one session is the later write.
      if (_queued[i].position == position) return _queued[i].bytes;
    }
    return null;
  }

  /// Seals one payload under this space's DEK, without queueing it.
  PendingWrite sealFor({required int position, required BlockPayload payload}) {
    final key = _blockKeys.keyFor(dek: _dek, index: position);
    try {
      return _writer.prepare(
        key: key,
        payload: payload,
        position: position,
        ownership: _ownership,
        ledger: _ledger,
      );
    } finally {
      key.dispose();
    }
  }

  /// Records a block as occupied by this space, so padding may re-encrypt it.
  void noteOccupied(int position) {
    if (!_ownOccupied.contains(position)) _ownOccupied.add(position);
  }

  /// Positions [commit]'s `sealLast` will fill.
  final Set<int> _reservedLast = <int>{};

  /// Reserves the positions the chain will occupy, before it is sealed.
  void reserveForSealLast(Iterable<int> positions) =>
      _reservedLast.addAll(positions);

  /// Hands promised positions back, for blocks nothing was written to.
  void release(Iterable<int> positions) => _handedOut.removeAll(positions);
  // Locked by `session_suite.dart` — a released position goes back to the free
  // set, and costs no second grant.

  /// Marks a block as named by a root generation on disk.
  void protect(Iterable<int> positions) => _protected.addAll(positions);

  /// Positions for [count] new blocks of content.
  List<int> positionsFor({
    required int count,
    required SpaceAllocator allocator,
    required int totalBlocks,
  }) {
    _assertOpen();
    if (count <= 0) return const <int>[];

    final free = _freeOwned();
    if (free.length >= count) {
      final out = free.sublist(0, count);
      _handedOut.addAll(out);
      return out;
    }

    // The shortfall at this moment, from the free set — not accumulated.
    final shortfall = count - free.length;
    final granted = takeGrant(
      allocator: allocator,
      needed: shortfall,
      totalBlocks: totalBlocks,
    );

    final out = <int>[...free, ...granted.take(shortfall)];
    if (out.length < count) throw const AllocationRefused();
    _handedOut.addAll(out);
    return out;
  }

  /// Up to [count] positions, and never a refusal.
  List<int> positionsUpTo({
    required int count,
    required SpaceAllocator allocator,
    required int totalBlocks,
  }) {
    _assertOpen();
    if (count <= 0) return const <int>[];

    final free = _freeOwned();
    if (free.length < count) {
      try {
        takeGrant(
          allocator: allocator,
          needed: count - free.length,
          totalBlocks: totalBlocks,
        );
      } catch (_) {
        // No more room. Hand out what the space already owns.
      }
    }

    final available = _freeOwned();
    final take = available.length < count ? available.length : count;
    final out = available.sublist(0, take);
    _handedOut.addAll(out);
    return out;
  }

  /// Blocks the space owns that nothing claims.
  // The list it builds is thrown away.
  int get freeStock => _freeOwned().length;

  /// Whether this space can obtain [blocks], not whether it already holds them.
  bool canObtain(
    int blocks, {
    required SpaceAllocator allocator,
    required int totalBlocks,
  }) {
    if (blocks <= 0) return true;
    if (_closed) return false;
    final free = freeStock;
    if (free >= blocks) return true;
    if (_grantTaken) return false;
    return allocator.couldClaim(
      ledger: _ledger,
      needed: blocks - free,
      totalBlocks: totalBlocks,
    );
  }

  /// Owned blocks holding nothing and not already handed out this session.
  List<int> _freeOwned() {
    final taken = <int>{..._ownOccupied, ..._handedOut, ..._protected};
    final free = <int>[];
    for (final run in _ownership.runs) {
      for (var i = run.start; i < run.start + run.count; i++) {
        if (!taken.contains(i)) free.add(i);
      }
    }
    return free;
  }

  /// The portion claimed at open, before the user has done anything.
  List<int> topUpAtOpen({
    required SpaceAllocator allocator,
    required int totalBlocks,
  }) {
    _assertOpen();
    if (_freeOwned().length >= allocator.portionBlocks) return const <int>[];
    try {
      return allocator.claim(
        ledger: _ledger,
        ownership: _ownership,
        needed: 1,
        totalBlocks: totalBlocks,
      );
    } on AllocationRefused {
      return const <int>[];
    }
  }

  /// [needed] carries a rule that no test can see yet. Pass it either
  /// incrementally (one grant when a write finds no block of its own) or once
  /// for the whole session — both are sound.
  List<int> takeGrant({
    required SpaceAllocator allocator,
    required int needed,
    required int totalBlocks,
  }) {
    _assertOpen();
    if (_grantTaken) throw const GrantAlreadyTaken();
    _grantTaken = true;
    return allocator.claim(
      ledger: _ledger,
      ownership: _ownership,
      needed: needed,
      totalBlocks: totalBlocks,
    );
  }

  /// Writes the session, shaped to a budget level, then swaps the root.
  Future<CommitShape> commit({
    required SecureKey kek,
    required RootBlock Function() root,
    required int rootProbe,
    required SecureKey Function() ephemeralKey,
    required BlockRelocated onRelocated,
    SealLast? sealLast,
    int sealLastBlocks = 0,
  }) async {
    _assertOpen();

    // Positions already spoken for by this plan.
    final used = <int>{for (final q in _queued) q.position, ..._reservedLast};

    // The level is drawn over distinct positions, the later write winning.
    final latest = <int, PendingWrite>{for (final q in _queued) q.position: q};
    final real = List<PendingWrite>.of(latest.values);

    // The level counts the blocks [sealLast] will produce, not the ones it has
    // produced. It has not run yet, and it cannot run yet — but its size is
    // known, and the level has to be known before the padding loop starts.
    final level = _budget.levelFor(real.length + sealLastBlocks);
    final plan = List<PendingWrite>.of(real);
    // The slots [sealLast] will fill are already spoken for.
    var pending = sealLastBlocks;
    var sinceYield = 0;

    while (plan.length + pending < level) {
      // Variant (a) costs two blocks — the content at its new position and the
      // vacated one overwritten with noise — so it is only offered when two
      // slots remain.
      final relocationFits = level - plan.length - pending >= 2;

      // Every source is tried before the loop gives up, and the order starts at
      // the one the planner drew.
      final chosen = _planner.chooseOne();
      final order = <PaddingSource>[
        chosen,
        for (final s in PaddingSource.values)
          if (s != chosen) s,
      ];

      var writes = const <PendingWrite>[];
      for (final source in order) {
        writes = switch (source) {
          // (a) costs two blocks, so it is only offered when two slots remain.
          // Taking it with one left would put the session one block above its
          // level, which is a larger signal than being short.
          PaddingSource.ownOccupied =>
            relocationFits
                ? await _relocationWrites(used, onRelocated)
                : const <PendingWrite>[],
          PaddingSource.reserveNoise => _one(_noiseWrite(used)),
          PaddingSource.ownFree => _one(_ownFreeNoise(used)),
        };
        if (writes.isNotEmpty) break;
      }
      if (writes.isEmpty) break;
      plan.addAll(writes);

      // Bound the synchronous planning stretch.
      if (++sinceYield >= paddingYieldEvery) {
        sinceYield = 0;
        await Future<void>.delayed(Duration.zero);
      }
    }

    // Now, with every relocation reported and every referring record corrected
    // by the caller.
    if (sealLast != null) {
      final last = sealLast();
      if (last.length != sealLastBlocks) {
        throw SealCountMismatch(
          produced: last.length,
          declared: sealLastBlocks,
        );
      }
      plan.addAll(last);
      pending = 0;
    }

    final shuffled = _planner.shuffle(plan);
    final rootCommit = _writer.sealRoot(
      kek: kek,
      root: root(),
      probe: rootProbe,
      geometry: _container.geometry,
    );
    await _writer.commit(
      container: _container,
      plan: shuffled,
      root: rootCommit,
      ephemeralKey: ephemeralKey,
    );

    _closed = true;
    return CommitShape(
      realBlocks: real.length,
      paddingBlocks: shuffled.length - real.length,
      totalBlocks: shuffled.length,
    );
  }

  /// (a) Re-encrypt one of my own occupied blocks: same plaintext, fresh key
  /// and nonce, new copy-on-write position.
  Future<List<PendingWrite>> _relocationWrites(
    Set<int> used,
    BlockRelocated onRelocated,
  ) async {
    final movable = _ownOccupied
        .where(
          (p) =>
              !used.contains(p) &&
              !_handedOut.contains(p) &&
              !_protected.contains(p),
        )
        .toList();
    final picked = _planner.sample(movable, 1);
    if (picked.isEmpty) return const <PendingWrite>[];
    final from = picked.first;

    // Mine-and-unused only.
    final to = _planner.sampleFromRuns(
      _ownership.runs,
      exclude: <int>{...used, ..._ownOccupied, ..._handedOut, ..._protected},
    );
    if (to == null) return const <PendingWrite>[];

    final fromKey = _blockKeys.keyFor(dek: _dek, index: from);
    final toKey = _blockKeys.keyFor(dek: _dek, index: to);
    try {
      final moved = await _writer.relocate(
        container: _container,
        fromKey: fromKey,
        toKey: toKey,
        from: from,
        to: to,
        ownership: _ownership,
        ledger: _ledger,
      );
      if (moved == null) return const <PendingWrite>[];
      used
        ..add(from)
        ..add(to);
      _ownOccupied
        ..remove(from)
        ..add(to);
      onRelocated(from: from, to: to);
      return <PendingWrite>[moved.moved, moved.vacated];
    } finally {
      fromKey.dispose();
      toKey.dispose();
    }
  }

  static List<PendingWrite> _one(PendingWrite? write) =>
      write == null ? const <PendingWrite>[] : <PendingWrite>[write];

  /// (c) Overwrite one of the space's own empty blocks with noise.
  PendingWrite? _ownFreeNoise(Set<int> used) {
    final position = _planner.sampleFromRuns(
      _ownership.runs,
      exclude: <int>{...used, ..._ownOccupied, ..._handedOut, ..._protected},
    );
    if (position == null) return null;
    used.add(position);
    return PendingWrite.noise(position: position);
  }

  /// (b) Overwrite a block listed in the reserve ledger with noise.
  PendingWrite? _noiseWrite(Set<int> used) {
    final position = _planner.sampleFromRuns(_ledger.runs, exclude: used);
    if (position == null) return null;
    used.add(position);
    return PendingWrite.noise(position: position);
  }

  void _assertOpen() {
    if (_closed) throw StateError('session already committed');
  }

  SecureKey get dek => _dek;
}
