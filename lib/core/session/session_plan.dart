/// Composing the shaped write a session commits.
library;

import 'dart:math';

import '../container/copy_on_write.dart';
import '../container/index_block.dart' show BlockRun;

enum PaddingSource {
  /// (a) re-encrypt one of MY OWN occupied blocks: same plaintext, fresh key
  /// and nonce, new copy-on-write position.
  ownOccupied,

  /// (b) overwrite one block listed in the reserve ledger with noise.
  reserveNoise,

  /// (c) overwrite one of MY OWN empty blocks — ballast — with noise.
  ownFree,
}

/// Builds the block list a commit will write.
class SessionPlanner {
  SessionPlanner({Random? random}) : _random = random ?? Random.secure();

  final Random _random;

  /// Chooses one padding source uniformly among the three.
  PaddingSource chooseOne() =>
      PaddingSource.values[_random.nextInt(PaddingSource.values.length)];

  /// Randomises write order.
  List<PendingWrite> shuffle(List<PendingWrite> plan) {
    final out = List<PendingWrite>.of(plan);
    for (var i = out.length - 1; i > 0; i--) {
      final j = _random.nextInt(i + 1);
      final tmp = out[i];
      out[i] = out[j];
      out[j] = tmp;
    }
    return out;
  }

  /// Picks one block uniformly across [runs], by block and not by run.
  int? sampleFromRuns(List<BlockRun> runs, {Set<int> exclude = const {}}) {
    final eligible = <BlockRun>[];
    var total = 0;
    for (final run in runs) {
      if (run.count <= 0) continue;
      eligible.add(run);
      total += run.count;
    }
    if (total == 0) return null;
    for (var attempt = 0; attempt < 8; attempt++) {
      var offset = _random.nextInt(total);
      for (final run in eligible) {
        if (offset < run.count) {
          final block = run.start + offset;
          if (!exclude.contains(block)) return block;
          break;
        }
        offset -= run.count;
      }
    }
    final all = <int>[];
    for (final run in eligible) {
      for (var i = 0; i < run.count; i++) {
        final block = run.start + i;
        if (!exclude.contains(block)) all.add(block);
      }
    }
    if (all.isEmpty) return null;
    return all[_random.nextInt(all.length)];
  }

  /// Picks [count] distinct elements of [from], or as many as exist.
  List<int> sample(List<int> from, int count) {
    if (from.isEmpty || count <= 0) return const <int>[];
    final pool = List<int>.of(from);
    final taken = <int>[];
    while (taken.length < count && pool.isNotEmpty) {
      taken.add(pool.removeAt(_random.nextInt(pool.length)));
    }
    return taken;
  }
}
