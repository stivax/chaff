@Timeout(Duration(minutes: 5))
library;

import 'dart:async';

import 'package:chaff/core/platform/adts.dart';
import 'package:chaff/core/platform/audio_playback.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// An `AudioSpecificConfig`: AAC-LC, 44 100 Hz, mono — the bit layout the
/// bridge reads and `AdtsParameters.codecConfig` writes, locked on the host.
final Uint8List _lcMono44100 = Uint8List.fromList(<int>[0x12, 0x08]);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a decoder that dies makes feed answer -1, rather than spinning',
    (_) async {
      final player = AudioPlayback();
      final ended = Completer<void>();
      final sub = player.events.listen((event) {
        if (event is PlaybackEnded && !ended.isCompleted) ended.complete();
      });
      addTearDown(sub.cancel);

      expect(
        await player.start(codecConfig: _lcMono44100),
        greaterThan(0),
        reason:
            'the control config must start, or nothing below means '
            'anything',
      );

      // The premise, asserted rather than assumed. An ordinary unit is
      // accepted, so the `-1` below is the decoder's death and not the answer
      // `feed` gives to everything.
      final ordinary = Uint8List(200);
      expect(
        await player.feed(<Uint8List>[ordinary]),
        greaterThanOrEqualTo(0),
        reason: 'a unit the queue can hold must be accepted',
      );

      // Far past any `MediaCodec` input buffer. `queueInputBuffer` throws, the
      // pump exits, and the `finally` under test clears `running`.
      final oversized = Uint8List(4 << 20);

      var answer = 0;
      var calls = 0;
      while (answer >= 0 && calls < 40) {
        answer = await player.feed(<Uint8List>[oversized]);
        calls++;
        if (answer == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }

      debugPrint('TEARDOWN/rv-05-3 calls=$calls answer=$answer');

      // Bounded by a small number of calls, not by a clock. Before the fix this
      // loop had no exit at all: `running` stayed true, `feed` kept answering a
      // non-negative count, and the repository re-offered the same remainder
      // every 10 ms for ever.
      expect(
        answer,
        -1,
        reason:
            'a dead decoder must be reported to the caller, not hidden '
            'behind a queue that never drains',
      );
      expect(
        calls,
        lessThan(10),
        reason:
            'the death must be reported promptly, not after the loop '
            'has exhausted its own patience',
      );

      await ended.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('a dead decoder never announced the end'),
      );

      await player.stop();
    },
  );

  testWidgets('a teardown stops the sound before it waits on anything', (
    _,
  ) async {
    // What this asserts, and how.
    final capture = AudioCapture();
    final frames = <Uint8List>[];
    Uint8List? csd;
    final chunks = capture.chunks.listen((chunk) {
      if (chunk.isCodecConfig) {
        csd = chunk.bytes;
      } else {
        frames.add(Uint8List.fromList(chunk.bytes));
      }
    });
    addTearDown(chunks.cancel);

    expect(
      await capture.start(),
      isTrue,
      reason: 'RECORD_AUDIO is not granted — see the operator recipe',
    );
    await Future<void>.delayed(const Duration(seconds: 4));
    await capture.stop();

    expect(csd, isNotNull, reason: 'the encoder never sent csd-0');
    expect(
      frames.length,
      greaterThan(100),
      reason: 'too little audio to fill a track buffer',
    );

    final player = AudioPlayback();
    final positions = <Duration>[];
    Duration? endedAt;
    final sub = player.events.listen((event) {
      switch (event) {
        case PlaybackPosition(:final elapsed):
          positions.add(elapsed);
        case PlaybackEnded(:final elapsed):
          endedAt ??= elapsed;
      }
    });
    addTearDown(sub.cancel);

    expect(await player.start(codecConfig: csd!), greaterThan(0));

    // Hand over everything without waiting for it to be heard, so the track
    // is full and the worker is inside `write()`.
    for (final frame in frames) {
      final unit = Uint8List.sublistView(frame, adtsHeaderBytes);
      var fed = 0;
      while (fed < 1) {
        final accepted = await player.feed(<Uint8List>[unit]);
        if (accepted < 0) break;
        fed += accepted;
        if (accepted == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
      }
    }

    // Wait for real progress, not for the first event.
    final playing = Stopwatch()..start();
    while ((positions.isEmpty ||
            positions.last < const Duration(milliseconds: 800)) &&
        playing.elapsed.inSeconds < 15) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(
      positions.last,
      greaterThanOrEqualTo(const Duration(milliseconds: 800)),
      reason:
          'the track never reached steady playback, so the teardown '
          'below would measure a track that had not begun — the premise, '
          'not the assertion',
    );

    final lastSeen = positions.last;
    await player.stop();

    // The ending is posted from the worker as it unwinds, so it may land just
    // after `stop()` returns.
    final waiting = Stopwatch()..start();
    while (endedAt == null && waiting.elapsed.inSeconds < 5) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    debugPrint(
      'TEARDOWN/rv-05-1 lastSeen=${lastSeen.inMilliseconds}ms '
      'endedAt=${endedAt?.inMilliseconds}ms '
      'positions=${positions.length}',
    );

    // The bridge fills this in between `pause()` and `flush()`; if the
    // silence is moved back after the `join`, the worker unwinds and posts
    // the ending while `stop()` is still waiting, so there is nothing to
    // report yet.
    expect(
      endedAt,
      isNotNull,
      reason:
          'the teardown reported nothing, which means the worker '
          'finished while the track was still playing — the silence did '
          'not come first, it came after the wait',
    );
    final overrun = endedAt! - lastSeen;
    expect(
      overrun.inMilliseconds,
      lessThan(150),
      reason:
          'the track played ${overrun.inMilliseconds} ms beyond the '
          'last position the screen showed — it was left to drain while '
          'the teardown waited, which is the sound continuing after the '
          'user has already left the screen',
    );

    expect(
      await player.start(codecConfig: csd!),
      greaterThan(0),
      reason: 'a stopped session must not block the next one',
    );
    await player.stop();
  });
}
