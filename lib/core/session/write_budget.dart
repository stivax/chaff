/// The number of blocks written per session is rounded up to a level, so small
/// sessions look alike.
library;

const int writeBudgetBlocks = 512;

/// How many padding decisions may run without an event-loop turn.
const int paddingYieldEvery = 32;

/// Quantisation levels, in blocks.
class WriteBudget {
  const WriteBudget({this.base = writeBudgetBlocks});

  final int base;

  /// `level ← smallest of (N, 4N, 16N, 64N …) that is ≥ |real|`.
  int levelFor(int realBlocks) {
    if (realBlocks < 0) {
      throw ArgumentError.value(
        realBlocks,
        'realBlocks',
        'must not be negative',
      );
    }
    var level = base;
    while (level < realBlocks) {
      level *= 4;
    }
    return level;
  }

  /// How many padding writes a plan of [realBlocks] needs.
  int paddingFor(int realBlocks) => levelFor(realBlocks) - realBlocks;
}
