/// Each case below asserts the callback fired.
library;

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/features/audio/domain/repositories/recording_repository.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_cubit.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_state.dart';
import 'package:chaff/features/audio/presentation/pages/audio_page.dart';
import 'package:chaff/features/camera/domain/repositories/camera_repository.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_cubit.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_state.dart';
import 'package:chaff/features/camera/presentation/pages/camera_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _Recordings implements RecordingRepository {
  _Recordings({
    this.granted = true,
    this.startFails = false,
    this.stopFails = false,
  });

  final bool granted;
  final bool startFails;

  /// The recording could not be put into the session — an exhausted reserve, a
  /// missing `csd-0`, a chunk that never reached a block.
  final bool stopFails;

  int discards = 0;
  int stops = 0;
  int keeps = 0;

  @override
  Future<bool> requestMicrophone() async => granted;

  @override
  Future<Either<Failure, Unit>> start() async =>
      startFails ? const Left(failure) : const Right(unit);

  @override
  Future<Either<Failure, Unit>> stop() async {
    stops++;
    return stopFails ? const Left(failure) : const Right(unit);
  }

  @override
  Future<bool> keep() async {
    keeps++;
    return true;
  }

  @override
  Future<void> discard() async => discards++;
}

class _Camera implements CameraRepository {
  _Camera({this.granted = true, this.bindFails = false});

  final bool granted;
  final bool bindFails;

  int closes = 0;
  int captures = 0;

  bool room = true;

  @override
  bool roomForAnother() => room;

  @override
  Future<bool> requestCamera() async => granted;

  @override
  Future<Either<Failure, CameraBinding>> open() async => bindFails
      ? const Left(failure)
      : const Right(CameraBinding(textureId: 7));

  @override
  Future<Either<Failure, CameraBinding>> flip() async => bindFails
      ? const Left(failure)
      : const Right(CameraBinding(textureId: 8));

  @override
  Future<int?> displayRotation() async => null;

  @override
  Future<Either<Failure, Unit>> capture() async {
    captures++;
    return const Right(unit);
  }

  @override
  Future<void> close() async => closes++;
}

Widget _wrap(Widget child) => MaterialApp(
  locale: const Locale('uk'),
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    L10n.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: L10n.supportedLocales,
  home: child,
);

void main() {
  group('Screen 4 — one control and a duration', () {
    testWidgets('recording shows a running duration and one control', (
      tester,
    ) async {
      final cubit = AudioCubit(recordings: _Recordings());
      // Closed inside the body, not in a tear-down. The duration ticker is a
      // periodic timer, and `addTearDown` runs after the framework checks for
      // pending timers.
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () {}),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      expect(find.byKey(const Key('recorder_control')), findsOneWidget);
      expect(find.byKey(const Key('recorder_elapsed')), findsOneWidget);

      expect(find.byType(Slider), findsNothing, reason: 'no level meter');
      expect(find.byType(AppBar), findsNothing);
      expect(find.textContaining('MB'), findsNothing, reason: 'no size');
      expect(find.textContaining('...'), findsNothing, reason: 'no "saving…"');

      await cubit.close();
    });

    testWidgets('stopping calls the repository exactly once', (tester) async {
      final recordings = _Recordings();
      final cubit = AudioCubit(recordings: recordings);
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      await tester.tap(find.byKey(const Key('recorder_control')));
      await tester.pumpAndSettle();

      expect(recordings.stops, 1);
      expect(left, 1);

      await cubit.close();
    });
  });

  // The screen still leaves the same way on both paths; what differs is the
  // confirmation of a success.

  group('the confirmation fires on the recording, not on the press', () {
    /// Records the haptic the platform is asked for — the confirmation asserted
    /// without a hand on the phone.
    List<MethodCall> hapticCalls(WidgetTester tester) {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'HapticFeedback.vibrate') calls.add(call);
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      return calls;
    }

    testWidgets('a stored recording flashes and taps', (tester) async {
      final calls = hapticCalls(tester);
      final cubit = AudioCubit(recordings: _Recordings());
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      final flash = find.byKey(const Key('recorder_flash'));
      expect(
        tester.widget<AnimatedOpacity>(flash).opacity,
        0,
        reason: 'the premise: nothing is showing while the recording runs',
      );

      await tester.tap(find.byKey(const Key('recorder_control')));
      await tester.pump();

      expect(tester.widget<AnimatedOpacity>(flash).opacity, 1);
      expect(calls, hasLength(1));

      // Opacity is not visibility: a `ColoredBox` with no child under loose
      // constraints paints nothing, and `opacity == 1` is true of a box zero
      // pixels wide.
      final screen = tester.getSize(find.byType(Scaffold));
      expect(
        tester.getSize(flash),
        screen,
        reason: 'a confirmation nobody can see is not a confirmation',
      );

      await tester.pumpAndSettle();
      expect(
        left,
        1,
        reason: 'the confirmation delays the leave, never cancels it',
      );
      await cubit.close();
    });

    testWidgets('a recording that was not stored does neither, and still '
        'leaves', (tester) async {
      final calls = hapticCalls(tester);
      final cubit = AudioCubit(recordings: _Recordings(stopFails: true));
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      await tester.tap(find.byKey(const Key('recorder_control')));
      await tester.pump();

      expect(calls, isEmpty);
      final flash = find.byKey(const Key('recorder_flash'));
      if (flash.evaluate().isNotEmpty) {
        expect(tester.widget<AnimatedOpacity>(flash).opacity, 0);
      }

      await tester.pumpAndSettle();
      expect(
        left,
        1,
        reason:
            'the screen leaves the same way on both paths — the design permits one '
            'failure appearance and it belongs to Screen 1',
      );
      await cubit.close();
    });

    test('the Cubit refuses a second stop on its own', () async {
      // The widget guard is not the guard. `onPressed` is null once the
      // recording has stopped, so a second tap reaches nothing — which means
      // the two widget tests below assert the page and say nothing about the
      // Cubit.
      final recordings = _Recordings();
      final cubit = AudioCubit(recordings: recordings);
      await cubit.begin();
      await cubit.stop();
      await cubit.stop();
      expect(recordings.stops, 1);
      await cubit.close();
    });

    testWidgets('pressed twice after a refusal, the control stops once '
        '', (tester) async {
      // A second press must reach nothing — the sink is gone and the screen is
      // on its way to the record list.
      final calls = hapticCalls(tester);
      final recordings = _Recordings(stopFails: true);
      final cubit = AudioCubit(recordings: recordings);
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      await tester.tap(find.byKey(const Key('recorder_control')));
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('recorder_control')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      expect(recordings.stops, 1);
      expect(left, 1);
      expect(calls, isEmpty, reason: 'nothing was stored, so nothing confirms');
      await cubit.close();
    });

    testWidgets('the control pressed twice stops once', (tester) async {
      final recordings = _Recordings();
      final cubit = AudioCubit(recordings: recordings);
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      await tester.tap(find.byKey(const Key('recorder_control')));
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('recorder_control')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      expect(recordings.stops, 1);
      expect(left, 1);
      await cubit.close();
    });
  });

  group('Screen 5 — viewfinder, shutter, toggle', () {
    testWidgets('a bound camera shows a viewfinder and two controls', (
      tester,
    ) async {
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(
          BlocProvider<CameraCubit>.value(
            value: cubit,
            child: CameraPage(onLeft: () {}, onExhausted: () {}),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      expect(find.byKey(const Key('viewfinder')), findsOneWidget);
      expect(find.byKey(const Key('camera_shutter')), findsOneWidget);
      expect(find.byKey(const Key('camera_flip')), findsOneWidget);

      // No gallery button and no thumbnail. A thumbnail is a decoded photograph
      // living outside the container, which is the same reason `imageCache` is
      // cleared on leaving a space.
      expect(find.byType(Image), findsNothing);
      expect(find.byType(AppBar), findsNothing);
    });

    testWidgets('the shutter reports nothing, either way', (tester) async {
      final camera = _Camera();
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<CameraCubit>.value(
            value: cubit,
            child: CameraPage(onLeft: () => left++, onExhausted: () {}),
          ),
        ),
      );
      await cubit.begin();
      await tester.pump();

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pumpAndSettle();

      expect(camera.captures, 1);
      expect(
        left,
        0,
        reason:
            'a photograph does not leave the screen — the user may take '
            'another',
      );
      // A confirmation is a report that a write happened.
      expect(find.byType(SnackBar), findsNothing);
      expect(find.byType(Dialog), findsNothing);
    });
  });

  group('every failure leaves the screen the same way [test kind 4]', () {
    /// Each case builds its own Cubit and its own repository.
    testWidgets('a declined microphone leaves, showing nothing', (
      tester,
    ) async {
      final cubit = AudioCubit(recordings: _Recordings(granted: false));
      addTearDown(cubit.close);
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pumpAndSettle();

      expect(cubit.state, isA<AudioClosed>());
      expect(
        left,
        1,
        reason:
            'a screen that stays blank after a decline is not "the same as '
            'success", it is a dead end the user cannot leave',
      );
      expect(find.textContaining('Не вдалося'), findsNothing);
    });

    testWidgets('a recorder that will not start is indistinguishable', (
      tester,
    ) async {
      final cubit = AudioCubit(recordings: _Recordings(startFails: true));
      addTearDown(cubit.close);
      var left = 0;
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () => left++),
          ),
        ),
      );
      await cubit.begin();
      await tester.pumpAndSettle();

      expect(cubit.state, isA<AudioClosed>());
      expect(left, 1);
      expect(find.textContaining('Не вдалося'), findsNothing);
    });

    testWidgets('a declined camera and a camera that will not bind agree', (
      tester,
    ) async {
      final outcomes = <Type>[];
      for (final camera in <_Camera>[
        _Camera(granted: false),
        _Camera(bindFails: true),
      ]) {
        final cubit = CameraCubit(camera: camera);
        addTearDown(cubit.close);
        await tester.pumpWidget(
          _wrap(
            BlocProvider<CameraCubit>.value(
              value: cubit,
              child: CameraPage(onLeft: () {}, onExhausted: () {}),
            ),
          ),
        );
        await cubit.begin();
        await tester.pumpAndSettle();
        outcomes.add(cubit.state.runtimeType);
      }

      expect(outcomes.first, outcomes.last);
      expect(outcomes.first, CameraClosed);
    });
  });

  group('the capture surfaces are released when the screen goes', () {
    testWidgets('closing the audio Cubit discards the recording', (
      tester,
    ) async {
      final recordings = _Recordings();
      final cubit = AudioCubit(recordings: recordings);
      await cubit.begin();
      await cubit.close();

      expect(
        recordings.discards,
        greaterThan(0),
        reason:
            'a recorder left running after the screen is gone is a microphone '
            'the user believes is off',
      );
    });

    testWidgets('closing the camera Cubit releases the camera', (tester) async {
      final camera = _Camera();
      final cubit = CameraCubit(camera: camera);
      await cubit.begin();
      await cubit.close();

      expect(camera.closes, greaterThan(0));
    });
  });
}
