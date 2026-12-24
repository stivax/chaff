/// What a screen drops the moment the space is left, not on the next frame.
library;

import 'package:flutter/foundation.dart';

class ExitScrub {
  final List<VoidCallback> _scrubs = <VoidCallback>[];

  /// Registers [scrub] until [remove] — in a page's `initState` and `dispose`.
  void add(VoidCallback scrub) => _scrubs.add(scrub);

  void remove(VoidCallback scrub) => _scrubs.remove(scrub);

  /// Runs every registered scrub, now.
  void run() {
    for (final scrub in List<VoidCallback>.of(_scrubs)) {
      try {
        scrub();
      } catch (_) {
        // Ignored, so that whatever follows still runs.
      }
    }
  }

  /// How many are registered — for a test to prove the page it drives is
  /// actually wired, rather than trusting that it is.
  @visibleForTesting
  int get length => _scrubs.length;
}
