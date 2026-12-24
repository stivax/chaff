/// How long a commit actually takes on a phone, and how much of it the event
/// loop is denied.
@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:io' show ProcessInfo;
import 'dart:typed_data';
import 'dart:math' as math;

import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/live_repository.dart';

/// Big enough for a sitting to reach `4N`, which needs room for the portion and
/// the grant both.
const int _blocks = 4096;

/// The share of a commit the event loop may be denied in one stretch.
const double _worstShare = 0.25;

class _Measured {
  _Measured({
    required this.totalMicros,
    required this.longestGapMicros,
    required this.turns,
  });

  final int totalMicros;
  final int longestGapMicros;
  final int turns;

  /// Peak resident set seen while the commit ran, and the baseline it grew
  /// from.
  int peakRssBytes = 0;
  int baseRssBytes = 0;

  double get share => longestGapMicros / totalMicros;
  double get grewMiB => (peakRssBytes - baseRssBytes) / (1024 * 1024);

  @override
  String toString() =>
      '${(totalMicros / 1000).toStringAsFixed(1)} ms total, '
      'longest stretch without a turn '
      '${(longestGapMicros / 1000).toStringAsFixed(1)} ms '
      '(${(share * 100).toStringAsFixed(1)} % of the commit), '
      '$turns turns, '
      'RSS ${(baseRssBytes / 1048576).toStringAsFixed(0)} MiB → '
      '${(peakRssBytes / 1048576).toStringAsFixed(0)} MiB '
      '(+${grewMiB.toStringAsFixed(0)} MiB)';
}

/// Closes the repository while a zero-duration timer counts the turns of the
/// event loop — which is the thing a tap needs in order to be delivered.
Future<_Measured> _measureClose(SpaceRepositoryImpl repository) async {
  final gaps = <int>[];
  final base = ProcessInfo.currentRss;
  var peak = base;
  final clock = Stopwatch()..start();
  var last = 0;
  final ticker = Timer.periodic(Duration.zero, (_) {
    final now = clock.elapsedMicroseconds;
    gaps.add(now - last);
    last = now;
    // Sampled from the same turn that measures the gap, so the peak and the
    // stretch are two readings of one moment rather than two runs.
    final rss = ProcessInfo.currentRss;
    if (rss > peak) peak = rss;
  });

  await repository.closeSpace();

  ticker.cancel();
  final total = clock.elapsedMicroseconds;
  // The tail after the last tick is a stretch too, and on a commit that ends in
  // synchronous work it is the one that matters.
  gaps.add(total - last);
  return _Measured(
      totalMicros: total,
      longestGapMicros: gaps.reduce(math.max),
      turns: gaps.length,
    )
    ..baseRssBytes = base
    ..peakRssBytes = peak;
}

Uint8List _adtsChunk({int frames = 400}) {
  final out = BytesBuilder();
  for (var i = 0; i < frames; i++) {
    final payload = Uint8List(120 + (i * 37) % 90);
    final length = 7 + payload.length;
    final frame = Uint8List(length);
    frame[0] = 0xFF;
    frame[1] = 0xF1;
    frame[2] = (1 << 6) | (4 << 2) | (1 >> 2);
    frame[3] = ((1 & 0x03) << 6) | ((length >> 11) & 0x03);
    frame[4] = (length >> 3) & 0xFF;
    frame[5] = ((length & 0x07) << 5) | 0x1F;
    frame[6] = 0xFC;
    frame.setRange(7, length, payload);
    out.add(frame);
  }
  return out.toBytes();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late LiveRepositoryFixture fixture;
  late SpaceRepositoryImpl repository;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create(blocks: _blocks);
    repository = fixture.repository();
  });

  tearDown(() async {
    await repository.closeSpace();
    fixture.dispose();
  });

  testWidgets(
    "THE RECONSTRUCTION: 11 minutes of audio and 60 real-sized photographs",
    (_) async {
      // The closest this can get to the run that ANR'd, and the one case
      // written to test a hypothesis rather than to record a duration.
      final big = await LiveRepositoryFixture.create(blocks: 16384);
      addTearDown(big.dispose);
      final repo = big.repository();
      addTearDown(repo.closeSpace);

      expect((await repo.create('реконструкція'.codeUnits)).isRight(), isTrue);
      final workspace = repo.workspace!;

      // Eleven minutes at ≈ 8 310 B/s.
      final chunk = _adtsChunk();
      final sink = workspace.beginAudio(
        id: workspace.newRecordId(),
        now: DateTime.fromMillisecondsSinceEpoch(1600000000000),
      );
      var fed = 0;
      const audioTarget = 660 * 8310;
      while (fed < audioTarget && sink.append(chunk)) {
        fed += chunk.length;
      }
      sink.finish(
        durationMs: 660000,
        codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
      );
      debugPrint(
        'RECONSTRUCTION: audio $fed bytes, '
        '${workspace.contentRecords.length} records',
      );

      final frame = Uint8List(927163);
      for (var i = 0; i < frame.length; i++) {
        frame[i] = (i * 31 + 7) & 0xFF;
      }
      var shots = 0;
      while (shots < 60 && workspace.canKeep(CaptureKind.photo)) {
        if (!workspace.addPhoto(
          id: workspace.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1600000001000 + shots),
          jpeg: frame,
          width: 3072,
          height: 4080,
        )) {
          break;
        }
        shots++;
      }
      debugPrint(
        'RECONSTRUCTION: $shots photographs of ${frame.length} bytes, '
        'RSS before the commit '
        '${(ProcessInfo.currentRss / 1048576).toStringAsFixed(0)} MiB',
      );
      expect(shots, greaterThan(40), reason: 'the sitting must be his shape');

      final measured = await _measureClose(repo);
      debugPrint('RECONSTRUCTION COMMIT  $measured');
      expect(repo.lastCommit, CommitOutcome.written);
      expect(
        measured.share,
        lessThan(_worstShare),
        reason: 'the closest reachable reconstruction of the ANR',
      );
    },
  );

  testWidgets(
    "a realistic shape: a 1 GiB container, a space already partly filled",
    (_) async {
      final big = await LiveRepositoryFixture.create(blocks: 16384);
      addTearDown(big.dispose);
      final repo = big.repository();
      addTearDown(repo.closeSpace);

      expect((await repo.create('гігабайт'.codeUnits)).isRight(), isTrue);
      var first = 0;
      while (repo.workspace!.canKeep(CaptureKind.photo)) {
        if (!repo.workspace!.addPhoto(
          id: repo.workspace!.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1600000000000 + first),
          jpeg: Uint8List(1024),
          width: 32,
          height: 32,
        )) {
          break;
        }
        first++;
        if (first > 5000) fail('the fill must terminate');
      }
      final firstCommit = await _measureClose(repo);
      debugPrint(
        '1 GiB, SITTING 1 (fresh space)  $first photographs  '
        '$firstCommit',
      );
      expect(repo.lastCommit, CommitOutcome.written);

      expect((await repo.open('гігабайт'.codeUnits)).isRight(), isTrue);
      var second = 0;
      while (repo.workspace!.canKeep(CaptureKind.photo)) {
        if (!repo.workspace!.addPhoto(
          id: repo.workspace!.newRecordId(),
          now: DateTime.fromMillisecondsSinceEpoch(1700000000000 + second),
          jpeg: Uint8List(1024),
          width: 32,
          height: 32,
        )) {
          break;
        }
        second++;
        if (second > 5000) fail('the fill must terminate');
      }
      final secondCommit = await _measureClose(repo);
      debugPrint(
        '1 GiB, SITTING 2 (partly filled)  $second photographs  '
        '$secondCommit',
      );
      expect(repo.lastCommit, CommitOutcome.written);
      expect(
        secondCommit.share,
        lessThan(_worstShare),
        reason:
            'this is the closest reachable reconstruction of the commit that '
            'raised the ANR on 2026-09-12',
      );
    },
  );

  testWidgets('level N — one note, which is what every pause costs', (_) async {
    expect((await repository.create('рівень N'.codeUnits)).isRight(), isTrue);
    repository.workspace!.upsertNote(
      id: repository.workspace!.newRecordId(),
      now: DateTime.now(),
      text: 'одна нотатка',
    );

    final measured = await _measureClose(repository);
    debugPrint('COMMIT LEVEL N  ($writeBudgetBlocks blocks)  $measured');
    expect(repository.lastCommit, CommitOutcome.written);
    expect(
      measured.share,
      lessThan(_worstShare),
      reason: 'the event loop must not be denied a quarter of the commit',
    );
  });

  testWidgets(
    'level 4N — photographed to the wall, which is what the capture wall '
    'manufactures',
    (_) async {
      expect(
        (await repository.create('рівень 4N'.codeUnits)).isRight(),
        isTrue,
      );
      final workspace = repository.workspace!;
      var written = 0;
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
      debugPrint(
        'SITTING AT THE WALL  $written one-block photographs, '
        'real blocks ≈ $written',
      );
      expect(
        written,
        greaterThan(writeBudgetBlocks),
        reason: 'below N there is no 4N to measure',
      );

      final measured = await _measureClose(repository);
      debugPrint(
        'COMMIT LEVEL 4N  (${writeBudgetBlocks * 4} blocks)  $measured',
      );
      expect(repository.lastCommit, CommitOutcome.written);
      expect(
        measured.share,
        lessThan(_worstShare),
        reason:
            'this is the commit that raised an ANR on 2026-09-12 — a stretch '
            'past 5 s here is the application being killed mid-write',
      );

      expect((await repository.open('рівень 4N'.codeUnits)).isRight(), isTrue);
      expect(
        repository.workspace!.contentRecords.length,
        greaterThanOrEqualTo(written),
      );
    },
  );
}
