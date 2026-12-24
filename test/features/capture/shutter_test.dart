/// The camera screen's shutter — the confirmation, the two defects, and the
/// shape of the viewfinder.
@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/capture.dart';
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

class _Camera implements CameraRepository {
  _Camera({this.captureFails = false, this.binding, this.rebind});

  final bool captureFails;
  final CameraBinding? binding;

  /// What `open()` reports from its second call onwards — the binding a rebind
  /// after a turn is promised, in the orientation the device turned to. `null`
  /// keeps every open identical, which is what the older tests below assume.
  final CameraBinding? rebind;

  int captures = 0;
  int closes = 0;
  int opens = 0;

  /// What [displayRotation] reports — the display's rotation right now.
  int? displayRotationValue;

  /// Held open so a test can press the shutter while a capture is in flight.
  Completer<void>? gate;

  /// `true` keeps every older test on the path it was written for.
  bool room = true;

  @override
  bool roomForAnother() => room;

  @override
  Future<bool> requestCamera() async => true;

  @override
  Future<Either<Failure, CameraBinding>> open() async {
    opens++;
    if (opens > 1 && rebind != null) return Right(rebind!);
    return Right(binding ?? const CameraBinding(textureId: 7));
  }

  @override
  Future<int?> displayRotation() async => displayRotationValue;

  @override
  Future<Either<Failure, CameraBinding>> flip() async =>
      Right(binding ?? const CameraBinding(textureId: 8));

  @override
  Future<Either<Failure, Unit>> capture() async {
    captures++;
    await gate?.future;
    return captureFails ? const Left(failure) : const Right(unit);
  }

  @override
  Future<void> close() async => closes++;
}

Widget _wrap(
  CameraCubit cubit, {
  VoidCallback? onLeft,
  VoidCallback? onExhausted,
}) => MaterialApp(
  locale: const Locale('uk'),
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    L10n.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: L10n.supportedLocales,
  home: BlocProvider<CameraCubit>.value(
    value: cubit,
    child: CameraPage(
      onLeft: onLeft ?? () {},
      onExhausted: onExhausted ?? () {},
    ),
  ),
);

/// Records the haptic the platform is asked for, which is how the confirmation
/// is asserted without a hand on the phone.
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

void main() {
  group('a capture that is not kept leaves the screen', () {
    test('the cubit reports it instead of discarding it', () async {
      final camera = _Camera(captureFails: true);
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await cubit.begin();
      expect(cubit.state, isA<CameraReady>());

      await cubit.capture();

      expect(
        cubit.state,
        isA<CameraFailure>(),
        reason:
            'a photograph that could not be kept must not leave the user on a '
            'viewfinder believing it worked — with no telemetry they would never '
            'find out any other way',
      );
    });

    test('a second capture after a refusal reaches the camera not at all '
        '', () async {
      // Driven through the Cubit, and that is the point. A widget test cannot
      // ask this question: after the refusal the page has left, the shutter is
      // not in the tree, and a second tap lands on nothing — so it would pass
      // with the guard deleted.
      final camera = _Camera(captureFails: true);
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await cubit.begin();

      await cubit.capture();
      await cubit.capture();

      expect(camera.captures, 1);
      expect(cubit.state, isA<CameraFailure>());
    });

    testWidgets('and the screen goes back to the list', (tester) async {
      var left = 0;
      final camera = _Camera(captureFails: true);
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit, onLeft: () => left++));
      await cubit.begin();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pumpAndSettle();

      expect(left, 1);
    });

    test('a kept capture ticks instead, and never leaves', () async {
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await cubit.begin();

      await cubit.capture();

      final state = cubit.state;
      expect(state, isA<CameraReady>());
      expect((state as CameraReady).kept, 1);
      expect(state.capturing, isFalse);
    });
  });

  group('the shutter refuses a second press mid-capture', () {
    testWidgets('two taps during one capture produce one photograph', (
      tester,
    ) async {
      // The press that was never tested.
      final camera = _Camera()..gate = Completer<void>();
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pump();
      await tester.tap(
        find.byKey(const Key('camera_shutter')),
        warnIfMissed: false,
      );
      await tester.pump();

      expect(camera.captures, 1, reason: 'the second press must be refused');

      camera.gate!.complete();
      await tester.pumpAndSettle();
      expect((cubit.state as CameraReady).kept, 1);
    });

    testWidgets('and the control is visibly unavailable while it runs', (
      tester,
    ) async {
      final camera = _Camera()..gate = Completer<void>();
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      final before = tester
          .widget<IconButton>(find.byKey(const Key('camera_shutter')))
          .onPressed;
      expect(before, isNotNull);

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pump();

      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('camera_shutter')))
            .onPressed,
        isNull,
        reason:
            'inert as well as ignored — an enabled control that does nothing '
            'is the same class of defect in its other direction',
      );

      camera.gate!.complete();
      await tester.pumpAndSettle();
    });
  });

  group('the confirmation fires on the photograph, not on the press', () {
    testWidgets('a kept photograph flashes and taps', (tester) async {
      final calls = hapticCalls(tester);
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      final flash = find.byKey(const Key('capture_flash'));
      expect(
        tester.widget<AnimatedOpacity>(flash).opacity,
        0,
        reason: 'the premise: nothing is showing before the shutter',
      );

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pump();

      expect(tester.widget<AnimatedOpacity>(flash).opacity, 1);
      expect(calls, hasLength(1));
    });

    testWidgets('a capture that is not kept does neither', (tester) async {
      // The half that makes the test above mean something: if the flash fired
      // on the press it would fire here too, and would be confirming a
      // photograph that does not exist.
      final calls = hapticCalls(tester);
      final cubit = CameraCubit(camera: _Camera(captureFails: true));
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pump();

      expect(calls, isEmpty);
      final flash = find.byKey(const Key('capture_flash'));
      if (flash.evaluate().isNotEmpty) {
        expect(tester.widget<AnimatedOpacity>(flash).opacity, 0);
      }
    });

    testWidgets('and it fires again on the second photograph', (tester) async {
      final calls = hapticCalls(tester);
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      for (var shot = 1; shot <= 2; shot++) {
        await tester.tap(find.byKey(const Key('camera_shutter')));
        await tester.pumpAndSettle();
        expect(calls, hasLength(shot), reason: 'shot $shot');
      }
    });

    testWidgets('the room running out between two presses lands on the wall '
        'and not on Screen 2', (tester) async {
      // Every test on this screen pressed once.
      final camera = _Camera();
      var exhausted = 0;
      var left = 0;
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(cubit, onLeft: () => left++, onExhausted: () => exhausted++),
      );
      await cubit.begin();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pumpAndSettle();
      expect(camera.captures, 1);
      expect(exhausted, 0, reason: 'the first frame fitted');

      camera.room = false;
      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pumpAndSettle();

      expect(
        camera.captures,
        1,
        reason:
            'a frame that cannot be housed is not taken: the shutter is '
            'asked before it fires, so nothing is lost half-written',
      );
      expect(
        exhausted,
        1,
        reason: 'the wall commits the sitting and lands on the unlock screen',
      );
      expect(
        left,
        0,
        reason:
            'Screen 2 is where a failure goes; the wall is not a failure '
            'and must not leave the session open behind it',
      );
    });

    testWidgets('the tick is never rendered as a number', (tester) async {
      // `kept` exists only to change.
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pumpAndSettle();

      expect(find.text('1'), findsNothing);
      expect(find.byType(Text), findsNothing);
    });
  });

  group('a flip carries the tick, and confirms nothing', () {
    test('the tick survives a flip', () async {
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await cubit.begin();
      await cubit.capture();
      expect((cubit.state as CameraReady).kept, 1);

      await cubit.flip();

      expect(
        (cubit.state as CameraReady).kept,
        1,
        reason:
            'a flip kept no photograph and must not read as one the page '
            'has never seen',
      );
    });

    testWidgets('a flip after a kept photograph fires no confirmation', (
      tester,
    ) async {
      final calls = hapticCalls(tester);
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('camera_shutter')));
      await tester.pumpAndSettle();
      expect(
        calls,
        hasLength(1),
        reason:
            'the premise: the photograph '
            'confirmed once',
      );

      await tester.tap(find.byKey(const Key('camera_flip')));
      await tester.pumpAndSettle();

      expect(
        calls,
        hasLength(1),
        reason:
            'a confirmation here would be keyed to a binding change, '
            'which is worse than keying it to the press — the press at '
            'least happened',
      );
      expect(
        tester
            .widget<AnimatedOpacity>(find.byKey(const Key('capture_flash')))
            .opacity,
        0,
      );
    });
  });

  group('the viewfinder follows the device, not the moment of opening', () {
    test('a rebind applies the turned shape and carries the tick', () async {
      final camera = _Camera(
        binding: const CameraBinding(
          textureId: 7,
          width: 1440,
          height: 1080,
          rotationDegrees: 90,
        ),
        rebind: const CameraBinding(
          textureId: 9,
          width: 1440,
          height: 1080,
          rotationDegrees: 0,
        ),
      );
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await cubit.begin();
      expect(
        (cubit.state as CameraReady).aspectRatio,
        closeTo(1080 / 1440, 0.0001),
        reason: 'the premise: bound portrait, the quarter turn swapped',
      );
      await cubit.capture();

      await cubit.reorient();

      expect(
        camera.opens,
        2,
        reason: 'a rebind is the same camera bound again, not a flip',
      );
      final state = cubit.state as CameraReady;
      expect(state.textureId, 9);
      expect(
        state.aspectRatio,
        closeTo(1440 / 1080, 0.0001),
        reason:
            'landscape reports an upright buffer; swapping here would '
            'stretch the preview the other way',
      );
      expect(
        state.kept,
        1,
        reason:
            'the rebind kept no photograph; resetting the tick would '
            'make the page confirm one',
      );
    });

    test('refused while a capture is in flight', () async {
      final camera = _Camera(rebind: const CameraBinding(textureId: 9))
        ..gate = Completer<void>();
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await cubit.begin();

      final inFlight = cubit.capture();
      final during = cubit.state;
      expect(
        during is CameraReady && during.capturing,
        isTrue,
        reason: 'the premise: the capture is in flight',
      );

      await cubit.reorient();

      expect(
        camera.opens,
        1,
        reason:
            'the camera must not be swapped out from under a frame the '
            'user is aiming; the next turn rebinds',
      );
      expect(cubit.state, same(during));

      camera.gate!.complete();
      await inFlight;
      expect((cubit.state as CameraReady).kept, 1);
    });

    testWidgets('turning the device rebinds the camera', (tester) async {
      final camera = _Camera(
        binding: const CameraBinding(
          textureId: 7,
          width: 1440,
          height: 1080,
          rotationDegrees: 90,
        ),
        rebind: const CameraBinding(
          textureId: 9,
          width: 1440,
          height: 1080,
          rotationDegrees: 0,
          displayRotationDegrees: 90,
        ),
      );
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();
      expect(camera.opens, 1, reason: 'the premise: bound once, at open');

      double boundRatio() => tester
          .widget<AspectRatio>(
            find.ancestor(
              of: find.byKey(const Key('viewfinder')),
              matching: find.byType(AspectRatio),
            ),
          )
          .aspectRatio;
      expect(boundRatio(), closeTo(1080 / 1440, 0.0001));

      // The turn. Metrics change is what the screen is told, and it is the
      // only event a real rotation produces that a widget can see.
      final size = tester.view.physicalSize;
      tester.view.physicalSize = Size(size.height, size.width);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpAndSettle();

      expect(
        camera.opens,
        2,
        reason: 'the turn is a rebind, not a redraw of the old binding',
      );
      expect(boundRatio(), closeTo(1440 / 1080, 0.0001));
    });

    testWidgets('the content is turned by the display, and only by it '
        '', (tester) async {
      // The device numbers behind this lock: both binds report the same
      // sensor-shaped buffer and only the reported rotation moves (90 → 0),
      // yet the landscape picture drew on its side.
      final camera = _Camera(
        binding: const CameraBinding(
          textureId: 7,
          width: 1440,
          height: 1080,
          rotationDegrees: 90,
        ),
        rebind: const CameraBinding(
          textureId: 9,
          width: 1440,
          height: 1080,
          rotationDegrees: 0,
          displayRotationDegrees: 90,
        ),
      );
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      RotatedBox? turn() {
        final found = tester.widgetList<RotatedBox>(
          find.ancestor(
            of: find.byKey(const Key('viewfinder')),
            matching: find.byType(RotatedBox),
          ),
        );
        return found.isEmpty ? null : found.first;
      }

      expect(
        turn()?.quarterTurns,
        0,
        reason: 'the premise: portrait opened with no display turn owed',
      );

      await cubit.reorient();
      await tester.pumpAndSettle();

      expect(
        turn()?.quarterTurns,
        3,
        reason:
            'the landscape picture owed its display a quarter turn '
            '*against* its direction — turned with it, the pass read the '
            'picture upside down',
      );
    });
  });

  group('a turn between the two landscape directions rebinds', () {
    test('a different quarter rebinds, and the new turn applies', () async {
      final camera = _Camera(
        binding: const CameraBinding(
          textureId: 7,
          width: 1440,
          height: 1080,
          rotationDegrees: 0,
          displayRotationDegrees: 90,
        ),
        rebind: const CameraBinding(
          textureId: 9,
          width: 1440,
          height: 1080,
          rotationDegrees: 0,
          displayRotationDegrees: 270,
        ),
      )..displayRotationValue = 270;
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await cubit.begin();
      expect(
        (cubit.state as CameraReady).quarterTurns,
        3,
        reason: 'the premise: bound in one landscape direction',
      );

      await cubit.reorient();

      expect(
        camera.opens,
        2,
        reason:
            'portrait and landscape never changed here — the viewfinder '
            'and the photographs both drew upside down because nothing '
            'else could see this turn',
      );
      expect((cubit.state as CameraReady).quarterTurns, 1);
    });

    test('the same quarter asked back is refused without a rebind', () async {
      // The common case, now that every metrics change reaches `reorient`: a
      // resize, a fold, a late metrics echo — none of them is a turn, and a
      // rebind each would be a visible flicker buying nothing.
      final camera = _Camera(
        binding: const CameraBinding(
          textureId: 7,
          width: 1440,
          height: 1080,
          rotationDegrees: 0,
          displayRotationDegrees: 90,
        ),
      )..displayRotationValue = 90;
      final cubit = CameraCubit(camera: camera);
      addTearDown(cubit.close);
      await cubit.begin();
      final bound = cubit.state;

      await cubit.reorient();

      expect(
        camera.opens,
        1,
        reason: 'the display owes what the binding already paid',
      );
      expect(cubit.state, same(bound));
    });
  });

  group('the viewfinder is the shape of the photograph, not of the screen', () {
    testWidgets('a reported size becomes an AspectRatio', (tester) async {
      final cubit = CameraCubit(
        camera: _Camera(
          binding: const CameraBinding(
            textureId: 7,
            width: 1440,
            height: 1080,
            rotationDegrees: 0,
          ),
        ),
      );
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      final fitted = tester.widget<AspectRatio>(
        find.ancestor(
          of: find.byKey(const Key('viewfinder')),
          matching: find.byType(AspectRatio),
        ),
      );
      expect(fitted.aspectRatio, closeTo(1440 / 1080, 0.0001));
    });

    testWidgets('no reported size keeps the old behaviour, not a guess', (
      tester,
    ) async {
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(_wrap(cubit));
      await cubit.begin();
      await tester.pumpAndSettle();

      expect(
        find.ancestor(
          of: find.byKey(const Key('viewfinder')),
          matching: find.byType(AspectRatio),
        ),
        findsNothing,
        reason:
            'an invented 4:3 would be a different wrong shape asserted with '
            'more confidence than the platform gave us',
      );
    });
  });

  group('CameraBinding.aspectRatio — the quarter-turn swap', () {
    test('upright buffers are used as they are', () {
      const upright = CameraBinding(
        textureId: 1,
        width: 1080,
        height: 1440,
        rotationDegrees: 0,
      );
      expect(upright.aspectRatio, closeTo(0.75, 0.0001));
      expect(
        const CameraBinding(
          textureId: 1,
          width: 1080,
          height: 1440,
          rotationDegrees: 180,
        ).aspectRatio,
        closeTo(0.75, 0.0001),
      );
    });

    test('a quarter turn swaps them', () {
      for (final degrees in <int>[90, 270]) {
        expect(
          CameraBinding(
            textureId: 1,
            width: 1440,
            height: 1080,
            rotationDegrees: degrees,
          ).aspectRatio,
          closeTo(1080 / 1440, 0.0001),
          reason: '$degrees° must swap, or the preview stretches the other way',
        );
      }
    });

    test('nothing reported, and nothing invented', () {
      expect(const CameraBinding(textureId: 1).aspectRatio, isNull);
      expect(
        const CameraBinding(textureId: 1, width: 0, height: 100).aspectRatio,
        isNull,
      );
      expect(const CameraBinding(textureId: 1, width: 100).aspectRatio, isNull);
    });
  });

  group('CameraBinding.quarterTurns — the display turn the draw owes', () {
    test('the display rotation is the content turn, against it', () {
      // The device's own report, both orientations: the buffer never changes
      // shape; `rotationDegrees` moved 90 → 0 across the rebind while the
      // picture stayed portrait-oriented until the display's turn was paid.
      const portrait = CameraBinding(
        textureId: 1,
        width: 1600,
        height: 1200,
        rotationDegrees: 90,
        displayRotationDegrees: 0,
      );
      const landscape = CameraBinding(
        textureId: 1,
        width: 1600,
        height: 1200,
        rotationDegrees: 0,
        displayRotationDegrees: 90,
      );
      expect(portrait.quarterTurns, 0);
      expect(
        landscape.quarterTurns,
        3,
        reason:
            'turned with the display the picture read upside down — the '
            'device measured the sign, not a convention',
      );
      expect(
        const CameraBinding(
          textureId: 1,
          displayRotationDegrees: 270,
        ).quarterTurns,
        1,
        reason: 'the other landscape direction is the opposite turn',
      );
      expect(
        const CameraBinding(
          textureId: 1,
          displayRotationDegrees: 180,
        ).quarterTurns,
        2,
        reason: 'a half turn is its own opposite',
      );
    });

    test('nothing reported, and no turn applied', () {
      expect(const CameraBinding(textureId: 1).quarterTurns, 0);
      expect(
        const CameraBinding(
          textureId: 1,
          displayRotationDegrees: 0,
        ).quarterTurns,
        0,
      );
    });
  });
}
