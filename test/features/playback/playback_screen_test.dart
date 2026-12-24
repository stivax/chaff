/// The playback screen — the guarantees that are not about sound.
library;

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/playback/domain/repositories/playback_repository.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_cubit.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_state.dart';
import 'package:chaff/features/playback/presentation/pages/playback_page.dart';
import 'package:chaff/core/theme/chaff_icons.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'dart:async';
import 'dart:typed_data';

class _Playback implements PlaybackRepository {
  _Playback({this.openFails = false, this.playFails = false, this.name = ''});

  final bool openFails;
  final bool playFails;

  /// 8.470 s, so the `m:ss` the screen renders is `0:08` and the truncation is
  /// exercised rather than a round number that would pass either way.
  static const Duration total = Duration(seconds: 8, milliseconds: 470);
  final String name;

  int stops = 0;
  final List<Duration> plays = <Duration>[];
  final StreamController<Duration> _positions =
      StreamController<Duration>.broadcast();

  /// Held open so `play` does not complete on its own — the screen must show
  /// the playing state, which a future that resolved immediately would skip.
  Completer<void>? held;

  @override
  Stream<Duration> get positions => _positions.stream;

  void emitPosition(Duration at) => _positions.add(at);

  @override
  Future<Either<Failure, PlaybackSubject>> open(RecordRef ref) async =>
      openFails
      ? const Left(failure)
      : Right(PlaybackSubject(total: total, name: name));

  @override
  Future<Either<Failure, Unit>> play(
    RecordRef ref, {
    Duration from = Duration.zero,
  }) async {
    plays.add(from);
    if (playFails) return const Left(failure);
    final gate = held;
    if (gate != null) await gate.future;
    return const Right(unit);
  }

  @override
  Future<void> stop() async => stops++;
}

RecordRef _ref(String s) => RecordRef(Uint8List.fromList(s.codeUnits));

Widget _appWith(PlaybackCubit cubit, {VoidCallback? onLeft}) => MaterialApp(
  locale: const Locale('uk'),
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    L10n.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: L10n.supportedLocales,
  home: BlocProvider<PlaybackCubit>.value(
    value: cubit,
    child: PlaybackPage(onLeft: onLeft ?? () {}),
  ),
);

void main() {
  group('Screen 7 renders the identical nothing on every failure', () {
    // The reference tree, captured from the cause that is easiest to reason
    // about, and every other cause asserted against it.
    testWidgets('a record that will not open leaves the screen', (
      tester,
    ) async {
      var left = 0;
      final cubit = PlaybackCubit(playback: _Playback(openFails: true));
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('playback_control')), findsNothing);
      expect(find.byKey(const Key('playback_position')), findsNothing);
      expect(find.byType(Text), findsNothing);
      expect(
        left,
        1,
        reason:
            'a blank screen the user cannot leave is not '
            '"the same as success" — it is a dead end',
      );
    });

    testWidgets('a recording that will not play leaves the screen the same '
        'way', (tester) async {
      var left = 0;
      final cubit = PlaybackCubit(playback: _Playback(playFails: true));
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('playback_control')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('playback_control')), findsNothing);
      expect(find.byType(Text), findsNothing);
      expect(left, 1);
    });

    testWidgets('leaving by the back gesture goes the same way', (
      tester,
    ) async {
      var left = 0;
      final cubit = PlaybackCubit(playback: _Playback());
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await tester.pumpAndSettle();

      await cubit.leave();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('playback_control')), findsNothing);
      expect(left, 1);
    });
  });

  group('the screen shows playback and nothing else', () {
    testWidgets('the duration is the title when there is no name', (
      tester,
    ) async {
      final cubit = PlaybackCubit(playback: _Playback());
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      // 8.470 s → "0:08", the same `m:ss` the record list's row uses, so the
      // two surfaces cannot describe one recording differently.
      expect(
        (tester.widget(find.byKey(const Key('playback_title'))) as Text).data,
        '0:08',
      );
    });

    testWidgets('a name replaces the duration, never sits beside it', (
      tester,
    ) async {
      final cubit = PlaybackCubit(
        playback: _Playback(name: 'розмова по рації'),
      );
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      expect(
        (tester.widget(find.byKey(const Key('playback_title'))) as Text).data,
        'розмова по рації',
      );
      expect(find.text('0:08'), findsOneWidget);
    });

    testWidgets('the control shows a play triangle, and a stop square only '
        'while playing', (tester) async {
      // No test looked at which glyph a control carries. Every assertion here
      // was about presence, position and semantics — all of which a wrong glyph
      // passes.
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      ChaffGlyph shownGlyph() => tester
          .widget<ChaffIcon>(
            find.descendant(
              of: find.byKey(const Key('playback_control')),
              matching: find.byType(ChaffIcon),
            ),
          )
          .glyph;

      expect(
        shownGlyph(),
        ChaffGlyph.play,
        reason: 'a stopped recording must offer play, not stop',
      );

      // Held open so the screen stays in the playing state to be looked at.
      repo.held = Completer<void>();
      unawaited(cubit.play());
      await tester.pumpAndSettle();
      expect(shownGlyph(), ChaffGlyph.stop);

      repo.held!.complete();
      await tester.pumpAndSettle();
      expect(
        shownGlyph(),
        ChaffGlyph.play,
        reason: 'reaching the end returns the control to play',
      );
    });

    testWidgets('there is no waveform, no speed control and no share', (
      tester,
    ) async {
      final cubit = PlaybackCubit(playback: _Playback());
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      expect(find.byType(Slider), findsOneWidget);
      expect(find.byType(IconButton), findsNWidgets(3));
      expect(find.byKey(const Key('playback_back')), findsOneWidget);
      expect(find.byKey(const Key('playback_forward')), findsOneWidget);
      // No output control at all: sound goes to the loudspeaker and nowhere
      // else, so there is nothing to choose between.
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(
        find.byType(CustomPaint).evaluate().isEmpty,
        isFalse,
        reason:
            'the glyph is a CustomPaint; this pins the icon set, not a '
            'waveform',
      );
    });

    testWidgets('the position follows the samples the player reports', (
      tester,
    ) async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      // Held open, because a position only moves the marker while playback is
      // running.
      repo.held = Completer<void>();
      unawaited(cubit.play());
      await tester.pumpAndSettle();

      repo.emitPosition(const Duration(seconds: 3, milliseconds: 120));
      await tester.pumpAndSettle();

      expect(
        (tester.widget(find.byKey(const Key('playback_elapsed'))) as Text).data,
        '0:03',
      );

      repo.held!.complete();
      await tester.pumpAndSettle();
    });
  });

  group('the sound stops on every path out', () {
    test(
      'closing the Cubit stops playback — the onPause and quick-exit path',
      () async {
        // `_leaveSpace()` fires on `inactive` and on the volume chord, and both
        // dispose the Cubit through `setState` — so `close()` is where the Dart
        // half of the guarantee lives.
        final repo = _Playback();
        final cubit = PlaybackCubit(playback: repo);
        await cubit.load(_ref('a'));
        await cubit.close();
        expect(repo.stops, greaterThan(0));
      },
    );

    test('leaving by the control stops playback too', () async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await cubit.leave();
      expect(repo.stops, greaterThan(0));
    });

    test('stop is idempotent — both paths firing costs nothing', () async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      await cubit.load(_ref('a'));
      await cubit.stop();
      await cubit.close();
      expect(
        repo.stops,
        2,
        reason:
            'each call reaches the repository; the '
            'idempotence is the platform bridge\'s, not a swallowed call here',
      );
    });
  });

  group('a press after the end replays from the start [device, 2026-09-01]', () {
    // `play()` read `from ?? elapsed`, and `elapsed` after a completed playback
    // is the end — so the second press resumed from silence and decoded one
    // access unit.

    test('the first press starts at zero and the second does too', () async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));

      await cubit.play();
      expect(repo.plays, <Duration>[Duration.zero]);

      // The marker returns to the start when the recording finishes.
      expect((cubit.state as PlaybackReady).elapsed, Duration.zero);
      repo.emitPosition(_Playback.total);
      await Future<void>.delayed(Duration.zero);
      expect(
        (cubit.state as PlaybackReady).elapsed,
        Duration.zero,
        reason:
            'a position arriving after the end must not drag the marker '
            'back to where the recording finished',
      );

      await cubit.play();
      expect(
        repo.plays,
        <Duration>[Duration.zero, Duration.zero],
        reason:
            'a press after the recording finished must replay it, not '
            'resume from the end and decode 23 ms of silence',
      );
    });

    test('a seek after the end is still honoured', () async {
      // The control: the reset must apply to a press with no position, never to
      // one the user chose. A seek to 0:03 after the end plays from 0:03.
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));

      await cubit.play();
      await cubit.seek(const Duration(seconds: 3));
      await cubit.play();
      expect(repo.plays.last, const Duration(seconds: 3));
    });

    test('a press mid-recording resumes, it does not restart', () async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));

      cubit.scrub(const Duration(seconds: 4));
      await cubit.play();
      expect(repo.plays.last, const Duration(seconds: 4));
    });
  });

  group('seeking', () {
    test(
      'scrubbing moves the marker and does not restart the decoder',
      () async {
        // The split the page relies on: `onChanged` scrubs, `onChangeEnd` seeks.
        // Without it a drag would restart the decoder dozens of times a second,
        // each restart a fresh walk of the container.
        final repo = _Playback();
        final cubit = PlaybackCubit(playback: repo);
        addTearDown(cubit.close);
        await cubit.load(_ref('a'));

        cubit.scrub(const Duration(seconds: 4));
        expect(
          (cubit.state as PlaybackReady).elapsed,
          const Duration(seconds: 4),
        );
        expect(repo.plays, isEmpty);
        expect(repo.stops, 0);
      },
    );

    test(
      'seeking while stopped moves the marker without starting playback',
      () async {
        final repo = _Playback();
        final cubit = PlaybackCubit(playback: repo);
        addTearDown(cubit.close);
        await cubit.load(_ref('a'));

        await cubit.seek(const Duration(seconds: 4));
        expect(
          (cubit.state as PlaybackReady).elapsed,
          const Duration(seconds: 4),
        );
        expect(
          repo.plays,
          isEmpty,
          reason: 'a drag is not a request to be heard',
        );
      },
    );

    test('a seek past the end clamps to the recording', () async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));

      await cubit.seek(const Duration(hours: 1));
      expect(
        (cubit.state as PlaybackReady).elapsed,
        const Duration(seconds: 8, milliseconds: 470),
      );
      await cubit.seek(const Duration(seconds: -5));
      expect((cubit.state as PlaybackReady).elapsed, Duration.zero);
    });
  });

  group('a drag owns the marker until the finger lifts [2026-09-03]', () {
    // The track keeps playing during a drag, so positions keep arriving every
    // ~100 ms, and each one rebuilds the slider with the track's value.
    testWidgets('a position arriving mid-drag does not move the thumb', (
      tester,
    ) async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      // Playing, so that positions are being applied at all.
      repo.held = Completer<void>();
      unawaited(cubit.play());
      await tester.pumpAndSettle();

      double sliderValue() => tester
          .widget<Slider>(find.byKey(const Key('playback_position')))
          .value;

      // Drag from the left edge to roughly 60 % of the track and hold.
      final rect = tester.getRect(find.byKey(const Key('playback_position')));
      final gesture = await tester.startGesture(rect.centerLeft);
      await tester.pump();
      await gesture.moveBy(Offset(rect.width * 0.6, 0));
      await tester.pump();

      final dragged = sliderValue();
      expect(
        dragged,
        greaterThan(_Playback.total.inMilliseconds * 0.4),
        reason:
            'premise: the drag must have carried the thumb past the '
            'middle before the position lands',
      );

      // The still-playing track reports where it is — a second into the
      // recording.
      repo.emitPosition(const Duration(seconds: 1));
      await tester.pump();

      expect(
        sliderValue(),
        closeTo(dragged, 1),
        reason:
            'a position from the track must not move the thumb while '
            'the finger is holding it — that is the slider fighting the '
            'user, reported 2026-09-03 as the marker "resetting"',
      );

      await gesture.up();
      await tester.pumpAndSettle();
      repo.held!.complete();
      await tester.pumpAndSettle();
    });
  });

  group('the ±5 s jumps [2026-09-03]', () {
    // The slider stays — reaching an arbitrary minute of a 70-minute recording
    // by 5-second presses is not a seek — but the jump is now also a press, and
    // both routes end in the same `seek`.
    testWidgets('a jump from the start moves the marker by exactly five '
        'seconds, without starting playback', (tester) async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('playback_forward')));
      await tester.pumpAndSettle();

      expect(
        (tester.widget(find.byKey(const Key('playback_elapsed'))) as Text).data,
        '0:05',
      );
      expect(
        repo.plays,
        isEmpty,
        reason:
            'a jump while stopped is the same "marker only" a drag '
            'release is — a press is not a request to be heard',
      );

      await tester.tap(find.byKey(const Key('playback_back')));
      await tester.pumpAndSettle();
      expect(
        (tester.widget(find.byKey(const Key('playback_elapsed'))) as Text).data,
        '0:00',
        reason: 'the jump clamps at the start like every seek does',
      );
    });

    testWidgets('a jump while playing restarts from the new position', (
      tester,
    ) async {
      final repo = _Playback();
      final cubit = PlaybackCubit(playback: repo);
      addTearDown(cubit.close);
      await cubit.load(_ref('a'));
      await tester.pumpWidget(_appWith(cubit));
      await tester.pumpAndSettle();

      repo.held = Completer<void>();
      unawaited(cubit.play());
      await tester.pumpAndSettle();
      repo.emitPosition(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('playback_forward')));
      await tester.pumpAndSettle();

      // The stop of the old playback and the restart from 7 s.
      expect(
        repo.plays.last,
        const Duration(seconds: 7),
        reason:
            'a jump while playing lands five seconds past where the '
            'recording was, not where the finger put it',
      );
      expect((cubit.state as PlaybackReady).playing, isTrue);

      repo.held!.complete();
      await tester.pumpAndSettle();
    });
  });
}
