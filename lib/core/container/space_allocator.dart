/// Claiming blocks, under the one rule that is absolute.
library;

import 'dart:math';

import 'index_block.dart' show BlockRun;
import 'reserve_ledger.dart';

/// A refusal to allocate.
class AllocationRefused implements Exception {
  const AllocationRefused();

  @override
  String toString() => 'AllocationRefused';
}

/// Blocks a space owns, and the arithmetic over them.
class SpaceOwnership {
  SpaceOwnership(List<BlockRun> owned) : _owned = List<BlockRun>.from(owned);

  final List<BlockRun> _owned;

  List<BlockRun> get runs => List<BlockRun>.unmodifiable(_owned);

  int get blockCount => _owned.fold<int>(0, (s, r) => s + r.count);

  bool owns(int index) {
    for (final run in _owned) {
      if (index >= run.start && index < run.start + run.count) return true;
    }
    return false;
  }

  void add(List<int> blocks) {
    for (final b in blocks) {
      _owned.add(BlockRun(start: b, count: 1));
    }
    _coalesce();
  }

  void _coalesce() {
    _owned.sort((a, b) => a.start.compareTo(b.start));
    final merged = <BlockRun>[];
    for (final run in _owned) {
      if (merged.isNotEmpty) {
        final last = merged.last;
        if (last.start + last.count == run.start) {
          merged[merged.length - 1] = BlockRun(
            start: last.start,
            count: last.count + run.count,
          );
          continue;
        }
      }
      merged.add(run);
    }
    _owned
      ..clear()
      ..addAll(merged);
  }
}

/// Takes grants from the ledger on a space's behalf.
class SpaceAllocator {
  const SpaceAllocator({required GrantPolicy policy, Random? random})
    : _policy = policy,
      _random = random;

  final GrantPolicy _policy;

  /// Where a grant's blocks are drawn from the reserve — `Random.secure()` when
  /// null. Injected for the same reason the policy's band is: a test comparing
  /// two runs needs them to draw alike.
  final Random? _random;

  /// One portion, from the policy — what a space's stock is compared against at
  /// open, and never a second definition of its own.
  int get portionBlocks => _policy.portionBlocks;

  /// Claims a grant sized by the policy, at least [needed] blocks.
  List<int> claim({
    required ReserveLedger ledger,
    required SpaceOwnership ownership,
    required int needed,
    required int totalBlocks,
  }) {
    final want = _want(
      ledger: ledger,
      needed: needed,
      totalBlocks: totalBlocks,
    );
    if (want < needed) throw const AllocationRefused();
    final blocks = ledger.take(want, random: _random);
    if (blocks == null) throw const AllocationRefused();
    ownership.add(blocks);
    return blocks;
  }

  /// Whether [claim] would refuse — asked, and nothing taken.
  bool couldClaim({
    required ReserveLedger ledger,
    required int needed,
    required int totalBlocks,
  }) {
    if (needed <= 0) return true;
    return _want(ledger: ledger, needed: needed, totalBlocks: totalBlocks) >=
        needed;
  }

  /// What [claim] would hand out for [needed] — the near-full clamp, once.
  int _want({
    required ReserveLedger ledger,
    required int needed,
    required int totalBlocks,
  }) {
    final grant = _policy.grantFor(needed: needed, totalBlocks: totalBlocks);
    final available = ledger.availableBlocks;
    return grant < available ? grant : available;
  }

  /// Whether writing to [index] is permitted for this space.
  static bool mayWrite({
    required int index,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
  }) => ownership.owns(index) || ledger.contains(index);
}
