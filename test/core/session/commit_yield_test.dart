/// A commit must not hold the event loop for the length of its own padding.
@Timeout(Duration(minutes: 5))
@TestOn('vm')
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

const int _blocks = 4096;

/// The share of a commit the event loop may be denied in one stretch.
const double _worstShare = 0.25;

void main() {
  test(
    'the padding loop yields, so the commit never owns the isolate outright',
    () async {
      final fixture = await LiveRepositoryFixture.create(blocks: _blocks);
      addTearDown(fixture.dispose);
      final SpaceRepositoryImpl repository = fixture.repository();

      expect((await repository.create('віддача'.codeUnits)).isRight(), isTrue);
      var written = 0;
      final workspace = repository.workspace!;
      while (workspace.canKeep(CaptureKind.photo)) {
        final placed = workspace.addPhoto(
          id: workspace.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1600000000000 + written),
          jpeg: Uint8List(1024)..fillRange(0, 1024, written & 0xFF),
          width: 32,
          height: 32,
        );
        if (!placed) break;
        written++;
        if (written > 5000) fail('the fill must terminate');
      }
      expect(
        written,
        greaterThan(512),
        reason:
            'the sitting must cross budget level N, or there is barely any '
            'padding and the loop under test hardly runs',
      );

      // The instrument is a timer, because a timer is the thing input is. A
      // zero-duration periodic timer fires once per turn of the event loop, so
      // the gaps between its ticks are exactly the stretches during which a tap
      // would not have been delivered.
      final gaps = <int>[];
      final clock = Stopwatch()..start();
      var last = 0;
      final ticker = Timer.periodic(Duration.zero, (_) {
        final now = clock.elapsedMicroseconds;
        gaps.add(now - last);
        last = now;
      });

      await repository.closeSpace();

      ticker.cancel();
      final total = clock.elapsedMicroseconds;
      expect(
        gaps,
        isNotEmpty,
        reason: 'the premise: the timer ran at all during the commit',
      );

      final longest = gaps.reduce(math.max);
      expect(
        longest / total,
        lessThan(_worstShare),
        reason:
            'the event loop was denied ${(longest / 1000).round()} ms of a '
            '${(total / 1000).round()} ms commit in one stretch — on a phone '
            'that is the ANR that killed the commit and the sitting with it',
      );

      // A loop that yielded its way out of writing anything would pass everything
      // above.
      expect(repository.lastCommit, CommitOutcome.written);
      expect((await repository.open('віддача'.codeUnits)).isRight(), isTrue);
      addTearDown(repository.closeSpace);
      expect(
        repository.workspace!.contentRecords.length,
        greaterThanOrEqualTo(written),
        reason: 'every photograph of the sitting is on the disk',
      );
    },
  );
}
