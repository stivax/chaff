/// The screen tests hold the Cubit over a fake repository that can only return
/// an honest `Left` or `Right`; the repository tests drive the repository with
/// no Cubit above it and never assert what a superseded `play()` returns.
@Timeout(Duration(minutes: 5))
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/platform/audio_playback.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/playback/data/repositories/playback_repository_impl.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_cubit.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../core/platform/adts_suite.dart' show adtsFrame;
import '../../support/live_repository.dart';

/// A player that accepts everything and reports the end when told to stop.
class _Player implements AudioPlayback {
  final _events = StreamController<PlaybackEvent>.broadcast();

  int starts = 0;
  int stops = 0;

  /// Session identity, as the real bridge hands it out.
  int _live = 0;
  int _superseded = 0;

  /// Refuse every unit, as a full queue does.
  bool holdFeeding = false;

  /// Hold back the end a completed feed would play out to, as a track still
  /// draining its queue does. The end must not arrive on its own while a test
  /// is looking at a playback it expects to be running.
  bool holdEnd = false;

  /// Holds the next `start` until completed.
  Completer<void>? holdStart;

  /// How many times the repository reached the end of its feed.
  int endsOfStream = 0;

  /// The session the bridge would stamp on events now, and the one it last
  /// stopped or replaced — read by tests to prove a stale event names a session
  /// that existed.
  int get live => _live;
  int get superseded => _superseded;

  @override
  Stream<PlaybackEvent> get events => _events.stream;

  @override
  Future<int> start({required Uint8List codecConfig}) async {
    starts++;
    _superseded = _live;
    final hold = holdStart;
    if (hold != null) await hold.future;
    _live++;
    return _live;
  }

  @override
  Future<int> feed(List<Uint8List> units) async =>
      holdFeeding ? 0 : units.length;

  @override
  Future<void> endOfStream() async {
    endsOfStream++;
    if (!holdEnd) _events.add(PlaybackEnded(session: _live));
  }

  /// A seek stops the old track and only then begins the new walk; the old
  /// track's in-flight events carry the id of the session that was just
  /// stopped.
  @override
  Future<void> stop() async {
    stops++;
    _superseded = _live;
    _events.add(PlaybackEnded(session: _live));
  }

  /// Playback progressing, as the bridge reports it from frames actually played
  /// — the only way the marker moves in the product.
  void position(Duration elapsed) =>
      _events.add(PlaybackPosition(elapsed, session: _live));

  /// An `ended` the superseded session's worker posts from its `finally`, at a
  /// moment nothing orders against the new playback's progress.
  void staleEnd() => _events.add(PlaybackEnded(session: _superseded));

  /// A position the superseded track had already posted when the seek stopped
  /// it — in flight on the same delivery path as [staleEnd].
  void stalePosition(Duration elapsed) =>
      _events.add(PlaybackPosition(elapsed, session: _superseded));

  void dispose() => _events.close();
}

Uint8List _framedStream(int frames) {
  final out = BytesBuilder();
  for (var i = 0; i < frames; i++) {
    final payload = Uint8List(90 + (i * 53) % 140);
    for (var j = 0; j < payload.length; j++) {
      payload[j] = (i * 17 + j) & 0xFF;
    }
    out.add(
      adtsFrame(
        profile: 1,
        frequencyIndex: 4,
        channelConfiguration: 1,
        payload: payload,
      ),
    );
  }
  return out.toBytes();
}

/// Pumps real time until [condition] holds — the repository's walk is genuine
/// file I/O, and no amount of microtask pumping (`pumpEventQueue`) finishes it.
Future<void> _until(bool Function() condition) async {
  var guard = 0;
  while (!condition() && guard++ < 2000) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue, reason: 'the gated-on condition never arrived');
}

void main() {
  late LiveRepositoryFixture fixture;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create();
  });

  tearDown(() => fixture.dispose());

  /// A loaded Cubit over the real repository, holding one committed recording.
  Future<({PlaybackCubit cubit, _Player player})> screen({
    int frames = 900,
    int durationMs = 20000,
  }) async {
    const secret = 'секрет шва';
    final repository = fixture.repository();
    expect((await repository.create(secret.codeUnits)).isRight(), isTrue);
    final workspace = repository.workspace!;
    final id = workspace.newRecordId();
    final sink = workspace.beginAudio(id: id, now: DateTime(2026, 9, 2));
    expect(sink.append(_framedStream(frames)), isTrue);
    expect(
      sink.finish(
        durationMs: durationMs,
        codecConfig: Uint8List.fromList(<int>[0x12, 0x08]),
      ),
      isTrue,
    );
    await repository.closeSpace();

    final reopened = fixture.repository();
    expect((await reopened.open(secret.codeUnits)).isRight(), isTrue);
    final record = reopened.workspace!.contentRecords
        .whereType<AudioRecord>()
        .single;

    final player = _Player();
    final cubit = PlaybackCubit(
      playback: PlaybackRepositoryImpl(session: reopened, player: player),
    );
    await cubit.load(RecordRef(record.id));
    expect(cubit.state, isA<PlaybackReady>());
    addTearDown(() async {
      await cubit.close();
      player.dispose();
      await reopened.closeSpace();
    });
    return (cubit: cubit, player: player);
  }

  group('a superseded play() must not steer the screen', () {
    test(
      'stopping during the walk does not throw the user off the screen',
      () async {
        // The user's own stop must not read as a failure. `_walk` sees the
        // generation change and returns `null`, and the repository turns that
        // into `Left(failure)` — correctly, since that playback did not happen.
        final s = await screen();
        final playing = s.cubit.play();
        await s.cubit.stop();
        await playing;

        expect(
          s.cubit.state,
          isA<PlaybackReady>(),
          reason:
              'pressing stop must not leave Screen 7 — a superseded play '
              'is not a failure',
        );
        expect((s.cubit.state as PlaybackReady).playing, isFalse);
      },
    );

    test(
      'stopping mid-playback keeps the position, so the next press resumes',
      () async {
        // The superseded `play()` returns `Right(unit)` once `stop()` makes the
        // bridge report the end, and the success branch treats that as "the
        // recording finished" — marker to 0:00, `_finished` set, next press from
        // the start.
        final s = await screen();
        s.player.holdFeeding = true;
        final playing = s.cubit.play();
        await pumpEventQueue();
        expect(
          (s.cubit.state as PlaybackReady).playing,
          isTrue,
          reason: 'premise: it must still be playing when the stop lands',
        );

        // The playback must be live before it can report a position — since
        // events carry the session id, one posted before the platform `start`
        // answered belongs to no live session and is dropped.
        await _until(() => s.player.starts >= 1);

        // The marker moves the only way it moves in the product: a position
        // reported from frames actually played.
        s.player.position(const Duration(seconds: 4));
        await pumpEventQueue();
        expect(
          (s.cubit.state as PlaybackReady).elapsed,
          const Duration(seconds: 4),
          reason: 'premise: the marker must have moved before the stop',
        );

        await s.cubit.stop();
        await playing;

        final after = s.cubit.state as PlaybackReady;
        expect(after.playing, isFalse);
        expect(
          after.elapsed,
          const Duration(seconds: 4),
          reason:
              'a manual stop must leave the marker where the user '
              'stopped, or the next press restarts the recording',
        );
      },
    );

    test('after a seek the marker reads from the recording, not from the '
        'track', () async {
      // One cause under all three. `AudioTrack.getPlaybackHeadPosition` counts
      // frames this track has played, so a playback that began at 5 s reports
      // 0, 100, 200 ms — and nothing between the bridge and the Cubit adds the
      // offset back.
      final s = await screen();
      s.player.holdFeeding = true;
      final playing = s.cubit.play();
      // The walk is real file I/O.
      await _until(() => s.player.starts >= 1);
      await pumpEventQueue();

      final seeking = s.cubit.seek(const Duration(seconds: 5));
      await pumpEventQueue();
      await playing;
      // Gated on the second start, not on microtasks. The walk is real file
      // I/O.
      await _until(() => s.player.starts >= 2);
      await pumpEventQueue();

      // The bridge reports what the new track has played: a fifth of a second,
      // counted from where that track started.
      s.player.position(const Duration(milliseconds: 200));
      await pumpEventQueue();

      final elapsed = (s.cubit.state as PlaybackReady).elapsed;

      // Within one access unit of 5.2 s, not exactly it. Playback starts on a
      // whole frame — 1 024 samples, ≈ 23 ms at 44 100 Hz — so a seek to 5 s
      // begins at 4.992 s, and the marker honestly reads where the sound is
      // rather than where the finger was.
      expect(
        elapsed.inMilliseconds,
        closeTo(5200, 25),
        reason:
            'the marker must read where the recording is, not how long '
            'this track has been running',
      );
      expect(
        elapsed,
        greaterThan(const Duration(seconds: 5)),
        reason: 'a track-relative position would be a fifth of a second',
      );

      s.player.holdFeeding = false;
      await s.cubit.stop();
      await seeking;
    });

    test('seeking while playing leaves the screen playing, not frozen', () async {
      // The worst of the three: the superseded call lands after the new one has
      // emitted `playing: true`, flips the state to `playing: false`, and
      // `_onPosition` then ignores every position.
      final s = await screen();
      s.player.holdFeeding = true;
      final playing = s.cubit.play();
      await pumpEventQueue();
      expect(
        (s.cubit.state as PlaybackReady).playing,
        isTrue,
        reason: 'premise: it must still be playing when the seek lands',
      );

      // Not awaited, on purpose. `seek` starts a second playback, and with the
      // queue held that playback does not end — awaiting it would measure a
      // timeout instead of the state.
      final seeking = s.cubit.seek(const Duration(seconds: 5));
      await pumpEventQueue();
      await playing;
      await pumpEventQueue();

      final after = s.cubit.state as PlaybackReady;
      expect(
        after.playing,
        isTrue,
        reason:
            'the sound is playing after a seek, so the screen must say '
            'so — a frozen marker over audible playback is the failure this '
            'test exists for',
      );
      expect(after.elapsed, const Duration(seconds: 5));

      // Let the second playback finish so the file does not sit on its timeout:
      // the queue opens, the stop supersedes it, and the fixture tears down.
      s.player.holdFeeding = false;
      await s.cubit.stop();
      await seeking;
    });

    test('a seek landing while the first walk is still reading does not fail '
        'the screen', () async {
      // The CI flake, made deterministic. The test above pumps the event queue
      // before seeking, which on a fast machine lets the first walk finish.
      final s = await screen();
      s.player.holdFeeding = true;
      final playing = s.cubit.play();
      final seeking = s.cubit.seek(const Duration(seconds: 5));
      await playing;
      await _until(
        () => s.player.starts >= 1 || s.cubit.state is! PlaybackReady,
      );
      await pumpEventQueue();

      final after = s.cubit.state;
      expect(
        after,
        isA<PlaybackReady>(),
        reason: 'a seek is not a failure, whatever the first walk was doing',
      );
      expect((after as PlaybackReady).playing, isTrue);
      expect(after.elapsed, const Duration(seconds: 5));

      s.player.holdFeeding = false;
      await s.cubit.stop();
      await seeking;
    });
  });

  group('a superseded session still posts its events [2026-09-03]', () {
    // Three observations, one cause. The seek works — the new session is
    // audible from the target — but the marker reads 0:00, never moves, and the
    // control offers play.
    test('an ended posted by the superseded session must not finish the '
        'current one', () async {
      final s = await screen();
      s.player.holdFeeding = true;
      s.player.holdEnd = true;
      final playing = s.cubit.play();
      await _until(() => s.player.starts >= 1);
      await pumpEventQueue();
      expect(
        (s.cubit.state as PlaybackReady).playing,
        isTrue,
        reason: 'premise: the first playback must be running',
      );

      final seeking = s.cubit.seek(const Duration(seconds: 5));
      await pumpEventQueue();
      await playing;
      await _until(() => s.player.starts >= 2);
      await pumpEventQueue();

      final afterSeek = s.cubit.state as PlaybackReady;
      expect(
        afterSeek.playing,
        isTrue,
        reason:
            'premise: the seek started '
            'the second playback and the screen says so',
      );
      expect(afterSeek.elapsed, const Duration(seconds: 5));

      // The superseded session's worker reaches its `finally` — late, after the
      // new playback has subscribed its own end-watcher.
      expect(
        s.player.superseded,
        isNot(s.player.live),
        reason: 'premise: the ending is stamped with the stopped session',
      );
      s.player.staleEnd();
      await pumpEventQueue();

      // The queue opens; the second playback finishes feeding and reaches the
      // end-wait, which the stale ending has already completed.
      s.player.holdFeeding = false;
      await _until(() => s.player.endsOfStream >= 1);
      await pumpEventQueue();

      // The sound is still playing — the feed finished, the end is held (the
      // track is draining its queue), and nothing stopped the session. The
      // screen must say so.
      expect(
        (s.cubit.state as PlaybackReady).playing,
        isTrue,
        reason:
            'the marker resetting to 0:00 with a play glyph over '
            'audible sound is the reported defect — a playback that is '
            'still running was told it had finished',
      );
      expect(
        (s.cubit.state as PlaybackReady).elapsed,
        const Duration(seconds: 5),
        reason:
            'the marker must read where the finger put it and stay '
            'there until the track reports — not zero',
      );

      // The fake reports track-relative time — one second into a track that
      // began ≈ 4.99 s into the recording reads as ≈ 6 s absolute.
      s.player.position(const Duration(milliseconds: 1000));
      await pumpEventQueue();
      expect(
        (s.cubit.state as PlaybackReady).elapsed.inMilliseconds,
        closeTo(6000, 60),
        reason:
            'a frozen marker over audible playback — the position '
            'events were arriving and being discarded',
      );

      await s.cubit.stop();
      await seeking;
    });

    test('a position still in flight from the superseded track must not '
        'drag the marker back', () async {
      // A position the old track posted before the seek stopped it is mapped
      // with whatever `_origin` holds when it lands.
      final s = await screen();
      s.player.holdFeeding = true;
      final playing = s.cubit.play();
      // A position is only reported by a live session, so the first one must
      // have started.
      await _until(() => s.player.starts >= 1);
      await pumpEventQueue();

      s.player.position(const Duration(seconds: 1));
      await pumpEventQueue();
      expect(
        (s.cubit.state as PlaybackReady).elapsed,
        const Duration(seconds: 1),
        reason: 'premise: the first playback reported where it was',
      );
      final stopped = s.player.live;

      // The new playback walks the container, then asks for its session.
      s.player.holdStart = Completer<void>();
      final seeking = s.cubit.seek(const Duration(seconds: 5));
      await playing;
      await _until(() => s.player.starts >= 2);
      await pumpEventQueue();

      // Stamped with the session the seek stopped, which existed.
      expect(
        s.player.superseded,
        stopped,
        reason: 'premise: the stale position names the stopped session',
      );
      s.player.stalePosition(const Duration(seconds: 1));
      await pumpEventQueue();

      expect(
        (s.cubit.state as PlaybackReady).elapsed,
        const Duration(seconds: 5),
        reason:
            'the marker was moved to the seek target and no event of '
            'the superseded track may move it — its positions describe a '
            'playback that no longer exists',
      );

      s.player.holdStart!.complete();
      s.player.holdStart = null;
      await _until(() => s.player.live != stopped);
      s.player.holdFeeding = false;
      await s.cubit.stop();
      await seeking;
    });
  });
}
