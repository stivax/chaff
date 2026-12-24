/// The reserve ledger, and the allocation rule that rests on it.
library;

import 'dart:math';
import 'dart:typed_data';

import '../session/write_budget.dart' show writeBudgetBlocks;
import 'index_block.dart' show BlockRun;

/// How large a grant is.
abstract interface class GrantPolicy {
  /// Blocks to claim for a space that needs [needed].
  int grantFor({required int needed, required int totalBlocks});

  /// `GRANT_MIN` — one portion, and the figure the open-time top-up compares a
  /// space's stock against.
  int get portionBlocks;
}

/// `GRANT_MIN` — one `WRITE_BUDGET`. See [RandomisedGrantPolicy].
const int grantMinimumBlocks = writeBudgetBlocks;

/// `GRANT_MAX` — twice that, so the random band is one budget wide.
const int grantMaximumBlocks = writeBudgetBlocks * 2;

/// The bounds are absolute block counts, not fractions of the container, and
/// they are anchored to `WRITE_BUDGET` — see [minimumBlocks].
class RandomisedGrantPolicy implements GrantPolicy {
  RandomisedGrantPolicy({
    this.minimumBlocks = grantMinimumBlocks,
    this.maximumBlocks = grantMaximumBlocks,
    Random? random,
  }) : _random = random ?? Random.secure();

  /// `GRANT_MIN` — one ordinary session's worth of writing.
  final int minimumBlocks;

  /// `GRANT_MAX`.
  final int maximumBlocks;

  final Random _random;

  @override
  int get portionBlocks => minimumBlocks;

  @override
  int grantFor({required int needed, required int totalBlocks}) {
    // Clamped to the container: on a container smaller than one write budget
    // the grant is whatever there is, which is a fact about the container
    // rather than about this session.
    final lo = max(min(minimumBlocks, totalBlocks), 1);
    final hi = max(min(maximumBlocks, totalBlocks), lo + 1);
    final span = (hi - lo).clamp(1, totalBlocks);

    // The level ladder: GRANT_MIN, ×4, ×16, ….
    var level = lo;
    while (level < needed) {
      if (level > totalBlocks) break; // unsatisfiable; the allocator refuses
      level *= 4;
    }

    return level + _random.nextInt(span);
  }
}

/// Blocks that are occupied in the bitmap but not yet claimed by any space.
class ReserveLedger {
  ReserveLedger(List<BlockRun> runs) : _runs = List<BlockRun>.from(runs);

  /// Builds the ledger from the block's reserve bitmap: every set bit is an
  /// occupied-and-unclaimed block, coalesced into runs for the in-memory form.
  factory ReserveLedger.fromReserve(Uint8List reserve) {
    final runs = <BlockRun>[];
    int? start;
    var count = 0;
    for (var i = 0; i < reserve.length * 8; i++) {
      if (reserve[i >> 3] & (1 << (i & 7)) != 0) {
        start ??= i;
        count++;
      } else if (start != null) {
        runs.add(BlockRun(start: start, count: count));
        start = null;
        count = 0;
      }
    }
    if (start != null) runs.add(BlockRun(start: start, count: count));
    return ReserveLedger(runs);
  }

  final List<BlockRun> _runs;

  List<BlockRun> get runs => List<BlockRun>.unmodifiable(_runs);

  int get availableBlocks => _runs.fold<int>(0, (sum, run) => sum + run.count);

  /// Whether [index] is still claimable.
  bool contains(int index) {
    for (final run in _runs) {
      if (index >= run.start && index < run.start + run.count) return true;
    }
    return false;
  }

  /// Removes [count] blocks drawn uniformly from the whole reserve and returns
  /// them ascending, or `null` if the reserve is short.
  List<int>? take(int count, {Random? random}) {
    if (count <= 0) return const <int>[];
    final available = availableBlocks;
    if (available < count) return null;

    final pool = <int>[
      for (final run in _runs)
        for (var i = run.start; i < run.start + run.count; i++) i,
    ];
    // A partial Fisher–Yates: the first [count] slots are a uniform sample.
    final rng = random ?? Random.secure();
    for (var i = 0; i < count; i++) {
      final j = i + rng.nextInt(pool.length - i);
      final t = pool[i];
      pool[i] = pool[j];
      pool[j] = t;
    }
    final taken = pool.sublist(0, count)..sort();
    final rest = pool.sublist(count)..sort();

    _runs.clear();
    int? start;
    var length = 0;
    for (final b in rest) {
      if (start != null && b == start + length) {
        length++;
        continue;
      }
      if (start != null) _runs.add(BlockRun(start: start, count: length));
      start = b;
      length = 1;
    }
    if (start != null) _runs.add(BlockRun(start: start, count: length));
    return taken;
  }

  /// Removes one named block, and reports whether it was there.
  bool claimAt(int index) {
    for (var i = 0; i < _runs.length; i++) {
      final run = _runs[i];
      if (index < run.start || index >= run.start + run.count) continue;
      final before = index - run.start;
      final after = run.start + run.count - index - 1;
      _runs.removeAt(i);
      if (after > 0) _runs.insert(i, BlockRun(start: index + 1, count: after));
      if (before > 0) {
        _runs.insert(i, BlockRun(start: run.start, count: before));
      }
      return true;
    }
    return false;
  }

  /// Puts blocks back — used when a grant is abandoned before commit.
  void restore(List<int> blocks) {
    for (final b in blocks..sort()) {
      _runs.add(BlockRun(start: b, count: 1));
    }
    _coalesce();
  }

  /// The ledger as it rides in the block: LSB-first bytes of width [bitCount].
  /// Runs are the in-memory form; this is the on-disk one.
  Uint8List reserveBits(int bitCount) {
    final out = Uint8List((bitCount + 7) ~/ 8);
    for (final run in _runs) {
      for (var i = run.start; i < run.start + run.count; i++) {
        out[i >> 3] |= 1 << (i & 7);
      }
    }
    return out;
  }

  void _coalesce() {
    _runs.sort((a, b) => a.start.compareTo(b.start));
    final merged = <BlockRun>[];
    for (final run in _runs) {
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
    _runs
      ..clear()
      ..addAll(merged);
  }
}
