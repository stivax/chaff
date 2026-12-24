/// Every part of that was locked on the host against a fake bridge. Whether a
/// real `MediaCodec` posts `endOfStream` after its last frame, and whether the
/// stored length is what a real decoder produces, only a device can say.
@Timeout(Duration(minutes: 30))
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/adts.dart';
import 'package:chaff/core/platform/audio_playback.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/features/audio/data/repositories/recording_repository_impl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/live_repository.dart';

const List<int> _secret = <int>[
  0x6b,
  0x65,
  0x65,
  0x70,
  0x2d,
  0x74,
  0x61,
  0x69,
  0x6c,
];

/// Two AAC frames at 44.1 kHz.
const int _twoFramesMs = 47;

/// The real capture, with a clock on it. Events pass through unchanged.
class _TimedCapture extends AudioCapture {
  _TimedCapture(this.clock);

  final Stopwatch clock;
  int? stopCalledUs;
  int? stopReturnedUs;
  int? endedUs;
  int? lastFrameUs;
  Duration? native;

  @override
  Stream<AudioChunk> get chunks => super.chunks.transform(
    StreamTransformer<AudioChunk, AudioChunk>.fromHandlers(
      handleData: (chunk, sink) {
        if (!chunk.isCodecConfig) lastFrameUs = clock.elapsedMicroseconds;
        sink.add(chunk);
      },
      handleDone: (sink) {
        endedUs = clock.elapsedMicroseconds;
        sink.close();
      },
    ),
  );

  @override
  Future<Duration> stop() async {
    stopCalledUs ??= clock.elapsedMicroseconds;
    final d = await super.stop();
    stopReturnedUs ??= clock.elapsedMicroseconds;
    if (d > Duration.zero) native ??= d;
    return d;
  }
}

typedef _Figures = ({
  int seconds,
  int stored,
  int decoded,
  int native,
  int? endAfterStopMs,
  int frames,
});

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  /// The product path's `decoded − native`, for the control to fall below.
  final productTail = <int>[];

  /// Decodes [record] on the real codec and returns the last position in ms.
  Future<({int decoded, int frames})> decode(
    SpaceRepositoryImpl session,
    AudioRecord record,
  ) async {
    final ws = session.workspace!;
    final bytes = BytesBuilder();
    await for (final chunk in ws.readObjectStream(record)) {
      bytes.add(chunk);
    }
    final all = bytes.toBytes();
    final stream = parseAdts(all);
    expect(stream, isNotNull, reason: 'the stored stream is not ADTS');

    final player = AudioPlayback();
    final ended = Completer<void>();
    var last = Duration.zero;
    final sub = player.events.listen((event) {
      switch (event) {
        case PlaybackPosition(:final elapsed):
          last = elapsed;
        case PlaybackEnded():
          if (!ended.isCompleted) ended.complete();
      }
    });
    try {
      expect(
        await player.start(codecConfig: record.codecConfig),
        greaterThan(0),
      );
      for (final frame in stream!.frames) {
        final unit = <Uint8List>[
          Uint8List.sublistView(
            all,
            frame.payloadOffset,
            frame.offset + frame.length,
          ),
        ];
        var offered = 0;
        while (offered < unit.length) {
          final accepted = await player.feed(unit.sublist(offered));
          expect(accepted, isNot(-1), reason: 'the session ended mid-stream');
          offered += accepted;
          if (accepted == 0) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        }
      }
      await player.endOfStream();
      await ended.future.timeout(const Duration(minutes: 2));
      return (decoded: last.inMilliseconds, frames: stream.frames.length);
    } finally {
      await sub.cancel();
      await player.stop();
    }
  }

  AudioRecord newest(SpaceRepositoryImpl session) {
    final records =
        session.workspace!.contentRecords.whereType<AudioRecord>().toList()
          ..sort((a, b) => a.created.compareTo(b.created));
    return records.last;
  }

  testWidgets('keep() on a real encoder: the tail is in, and the stored '
      'length is the decoded one', (tester) async {
    final fixture = await LiveRepositoryFixture.create(blocks: 256);
    final session = fixture.repository();
    final figures = <_Figures>[];
    try {
      expect((await session.create(_secret)).isRight(), isTrue);
      await session.closeSpace();

      // Eighteen of 5 s and two of 30 s.
      final lengths = <int>[...List<int>.filled(18, 5), 30, 30];
      for (var i = 0; i < lengths.length; i++) {
        expect((await session.open(_secret)).isRight(), isTrue);
        final clock = Stopwatch()..start();
        final capture = _TimedCapture(clock);
        final recordings = RecordingRepositoryImpl(
          session: session,
          capture: capture,
          permissions: const CapturePermissions(),
        );
        expect(
          (await recordings.start()).isRight(),
          isTrue,
          reason: 'the microphone must be granted',
        );
        await Future<void>.delayed(Duration(seconds: lengths[i]));

        // `_leaveSpace()`'s order: keep, then close, in one turn.
        final kept = recordings.keep();
        final closed = session.closeSpace();
        final stored = await kept;
        await closed;
        expect(stored, isTrue, reason: 'recording $i was not kept');
        expect(session.lastCommit, CommitOutcome.written);

        expect((await session.open(_secret)).isRight(), isTrue);
        final record = newest(session);
        final out = await decode(session, record);
        await session.closeSpace(commit: false);

        final f = (
          seconds: lengths[i],
          stored: record.durationMs,
          decoded: out.decoded,
          native: capture.native?.inMilliseconds ?? -1,
          endAfterStopMs: capture.endedUs == null
              ? null
              : (capture.endedUs! - capture.stopCalledUs!) ~/ 1000,
          frames: out.frames,
        );
        figures.add(f);
        productTail.add(f.decoded - f.native);
        // ignore: avoid_print
        print(
          'DT06/keep i=$i s=${f.seconds} stored=${f.stored} '
          'decoded=${f.decoded} native=${f.native} '
          'framesMs=${f.frames * aacSamplesPerFrame * 1000 ~/ 44100} '
          'stopReplyMs=${(capture.stopReturnedUs! - capture.stopCalledUs!) ~/ 1000} '
          'endAfterStopMs=${f.endAfterStopMs} '
          'lastFrameBeforeEndMs=${capture.endedUs == null || capture.lastFrameUs == null ? null : (capture.endedUs! - capture.lastFrameUs!) ~/ 1000}',
        );
      }
    } finally {
      await session.closeSpace(commit: false);
      fixture.dispose();
    }

    for (var i = 0; i < figures.length; i++) {
      final f = figures[i];
      expect(
        f.endAfterStopMs,
        isNotNull,
        reason: 'recording $i: endOfStream never arrived',
      );
      expect(f.endAfterStopMs!, lessThanOrEqualTo(2500));
    }
    for (var i = 0; i < figures.length; i++) {
      final f = figures[i];
      expect(
        (f.decoded - f.stored).abs(),
        lessThanOrEqualTo(_twoFramesMs),
        reason:
            'recording $i: decoded ${f.decoded} ms against stored '
            '${f.stored} ms',
      );
    }
  });

  testWidgets('THE NEGATIVE CONTROL: the pre-DE-198 order loses the tail', (
    tester,
  ) async {
    expect(productTail, isNotEmpty, reason: 'the product run must come first');
    final fixture = await LiveRepositoryFixture.create(blocks: 256);
    final session = fixture.repository();
    final tails = <int>[];
    try {
      expect((await session.create(_secret)).isRight(), isTrue);
      for (var i = 0; i < 5; i++) {
        final ws = session.workspace!;
        final capture = _TimedCapture(Stopwatch()..start());
        final sink = ws.beginAudio(id: ws.newRecordId(), now: DateTime.now());
        Uint8List? csd;
        final sub = capture.chunks.listen((chunk) {
          if (chunk.isCodecConfig) {
            csd = chunk.bytes;
          } else {
            sink.append(chunk.bytes);
          }
        });
        expect(await capture.start(), isTrue);
        await Future<void>.delayed(const Duration(seconds: 5));

        // The old `keep`: finish with what has arrived, then cancel, then stop
        // the microphone.
        expect(
          sink.finish(durationMs: sink.recordedMs, codecConfig: csd!),
          isTrue,
        );
        await sub.cancel();
        await capture.stop();

        await session.closeSpace();
        expect((await session.open(_secret)).isRight(), isTrue);
        final record = newest(session);
        final out = await decode(session, record);
        final native = capture.native?.inMilliseconds ?? -1;
        tails.add(out.decoded - native);
        // ignore: avoid_print
        print(
          'DT06/control i=$i stored=${record.durationMs} '
          'decoded=${out.decoded} native=$native',
        );
      }
    } finally {
      await session.closeSpace(commit: false);
      fixture.dispose();
    }

    final floor = productTail.reduce((a, b) => a < b ? a : b);
    // ignore: avoid_print
    print('DT06/tails product=$productTail control=$tails');
    for (final t in tails) {
      expect(
        t,
        lessThan(floor),
        reason:
            'the old order kept as much of the tail as the product path — '
            'decoded − native cannot tell them apart, and the main figure '
            'says nothing about the tail',
      );
    }
  });
}
