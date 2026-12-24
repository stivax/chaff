@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/audio/domain/repositories/recording_repository.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_cubit.dart';
import 'package:chaff/features/audio/presentation/pages/audio_page.dart';
import 'package:chaff/features/camera/domain/repositories/camera_repository.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_cubit.dart';
import 'package:chaff/features/camera/presentation/pages/camera_page.dart';
import 'package:chaff/features/note/domain/repositories/note_repository.dart';
import 'package:chaff/features/note/presentation/cubit/note_cubit.dart';
import 'package:chaff/features/note/presentation/pages/note_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

/// The narrow surface. `setup_flow_test.dart`'s own figure, kept identical so a
/// failure here and a failure there mean the same thing.
const Size _narrow = Size(320, 600);

/// Rows of every kind, in their widest shape.
List<SpaceRecord> _records() {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  return <SpaceRecord>[
    // The named variant — name and duration on one line — is the one row that
    // does not survive 2.0, and it has a parked group of its own at the bottom
    // of this file rather than being quietly left out of the fixture.
    SpaceRecord(
      ref: RecordRef(Uint8List.fromList('a'.codeUnits)),
      kind: RecordKind.audio,
      createdAt: DateTime(now.year, now.month, now.day - 40, 11, 52),
      preview: '',
      duration: const Duration(minutes: 11, seconds: 47),
    ),
    SpaceRecord(
      ref: RecordRef(Uint8List.fromList('b'.codeUnits)),
      kind: RecordKind.photo,
      createdAt: DateTime(today.year, today.month, today.day - 1, 11, 40),
      preview: '',
      name: 'схема позиції з навмисно довгою назвою',
    ),
    SpaceRecord(
      ref: RecordRef(Uint8List.fromList('c'.codeUnits)),
      kind: RecordKind.note,
      createdAt: DateTime(now.year, now.month, now.day, 10, 5),
      preview:
          'перший рядок нотатки, який навмисно довгий і має обрізатися '
          'а не переповнити рядок списку',
    ),
  ];
}

class _Records implements RecordRepository {
  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      Right(_records());

  @override
  bool captureAllowed(RecordKind kind) => true;
}

/// One named recording — the row that does not survive 2.0.
class _NamedRecording implements RecordRepository {
  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async {
    final now = DateTime.now();
    return Right(<SpaceRecord>[
      SpaceRecord(
        ref: RecordRef(Uint8List.fromList('a'.codeUnits)),
        kind: RecordKind.audio,
        createdAt: DateTime(now.year, now.month, now.day - 40, 11, 52),
        preview: '',
        name: 'розмова біля блокпоста',
        duration: const Duration(minutes: 11, seconds: 47),
      ),
    ]);
  }

  @override
  bool captureAllowed(RecordKind kind) => true;
}

class _NoTeardown implements SpaceRepository {
  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Left(failure);

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Left(failure);

  @override
  Future<void> closeSpace({bool commit = true}) async {}
}

class _Notes implements NoteRepository {
  @override
  int get maximumTextBytes => 1000;

  @override
  Future<Either<Failure, String>> read(RecordRef ref) async => const Right(
    'нотатка з кількох рядків\nдругий рядок\nі третій, достатньо довгий '
    'щоб обгорнутися на вузькому екрані при подвоєному шрифті',
  );

  @override
  Future<Either<Failure, RecordRef>> save({
    required RecordRef? ref,
    required String text,
  }) async => Right(ref ?? RecordRef(Uint8List.fromList('n'.codeUnits)));
}

class _Recordings implements RecordingRepository {
  @override
  Future<bool> requestMicrophone() async => true;

  @override
  Future<Either<Failure, Unit>> start() async => const Right(unit);

  @override
  Future<Either<Failure, Unit>> stop() async => const Right(unit);

  @override
  Future<bool> keep() async => true;

  @override
  Future<void> discard() async {}
}

class _Camera implements CameraRepository {
  @override
  Future<bool> requestCamera() async => true;

  @override
  Future<Either<Failure, CameraBinding>> open() async =>
      const Right(CameraBinding(textureId: 8, width: 1600, height: 1200));

  @override
  Future<Either<Failure, CameraBinding>> flip() async =>
      const Right(CameraBinding(textureId: 8, width: 1600, height: 1200));

  @override
  Future<int?> displayRotation() async => 0;

  @override
  Future<Either<Failure, Unit>> capture() async => const Right(unit);

  @override
  bool roomForAnother() => true;

  @override
  Future<void> close() async {}
}

/// The language the next [_wrap] shows. Every case runs in each.
Locale _locale = const Locale('uk');

Widget _wrap(Widget child, TextScaler scaler) => MaterialApp(
  locale: _locale,
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    L10n.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: L10n.supportedLocales,
  builder: (context, widget) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: scaler),
    child: widget!,
  ),
  home: child,
);

/// Shrinks the surface for one test, and puts it back.
void _useNarrowSurface(WidgetTester tester) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = _narrow;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() => _locale = const Locale('uk'));

  /// Every case is run twice from one body: an ordinary surface and [_narrow].
  void bothSurfaces(
    String description,
    Future<void> Function(WidgetTester tester, TextScaler scaler) body,
  ) {
    for (final locale in L10n.supportedLocales) {
      testWidgets('$description — 2.0, $locale', (tester) async {
        _locale = locale;
        await body(tester, const TextScaler.linear(2.0));
        expect(tester.takeException(), isNull, reason: 'overflowed at 2.0');
      });

      testWidgets('$description — 2.0 on a narrow 320×600, $locale', (
        tester,
      ) async {
        _locale = locale;
        _useNarrowSurface(tester);
        await body(tester, const TextScaler.linear(2.0));
        expect(
          tester.takeException(),
          isNull,
          reason: 'overflowed at 2.0 on $_narrow',
        );
      });
    }
  }

  group('Screen 2 — the record list and its three capture controls', () {
    bothSurfaces('rows of all three kinds, one named with a duration', (
      tester,
      scaler,
    ) async {
      final cubit = SpaceCubit(
        records: _Records(),
        closeSpace: CloseSpaceUseCase(_NoTeardown()),
      );
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(
          BlocProvider<SpaceCubit>.value(
            value: cubit,
            child: SpacePage(
              onLeft: () {},
              onNote: (_) {},
              onAudio: () {},
              onPhoto: () {},
              onPlay: (_) {},
              onView: (_) {},
              onRename: (_) {},
            ),
          ),
          scaler,
        ),
      );
      await cubit.load();
      await tester.pumpAndSettle();
      expect(find.byType(SpacePage), findsOneWidget);
    });
  });

  group('Screen 3 — both modes', () {
    bothSurfaces('viewing an existing note, then editing it', (
      tester,
      scaler,
    ) async {
      final cubit = NoteCubit(notes: _Notes());
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(
          BlocProvider<NoteCubit>.value(
            value: cubit,
            child: NotePage(onLeft: () {}),
          ),
          scaler,
        ),
      );
      // View mode first, because that is the mode a user arrives in.
      await cubit.load(RecordRef(Uint8List.fromList('c'.codeUnits)));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'view mode overflowed');

      cubit.beginEdit();
      await tester.pumpAndSettle();
    });

    bothSurfaces('a new, empty note', (tester, scaler) async {
      final cubit = NoteCubit(notes: _Notes());
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(
          BlocProvider<NoteCubit>.value(
            value: cubit,
            child: NotePage(onLeft: () {}),
          ),
          scaler,
        ),
      );
      await cubit.load(null);
      await tester.pumpAndSettle();
    });
  });

  group('Screen 4 — idle and recording', () {
    bothSurfaces('idle, then recording with a running duration', (
      tester,
      scaler,
    ) async {
      final cubit = AudioCubit(recordings: _Recordings());
      await tester.pumpWidget(
        _wrap(
          BlocProvider<AudioCubit>.value(
            value: cubit,
            child: AudioPage(onLeft: () {}),
          ),
          scaler,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'idle overflowed');

      // Recording is the fuller tree: it adds the duration line.
      await cubit.begin();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      // Closed inside the body rather than in a tear-down: the duration is a
      // periodic timer, and the framework checks for pending timers before
      // tear-downs run — the trap `capture_screens_test.dart` documents.
      await cubit.close();
      await tester.pumpAndSettle();
    });
  });

  group('Screen 5 — the viewfinder and its control row', () {
    bothSurfaces('bound, with the control row under the preview', (
      tester,
      scaler,
    ) async {
      final cubit = CameraCubit(camera: _Camera());
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(
          BlocProvider<CameraCubit>.value(
            value: cubit,
            child: CameraPage(onLeft: () {}, onExhausted: () {}),
          ),
          scaler,
        ),
      );
      await cubit.begin();
      await tester.pumpAndSettle();
      expect(find.byType(CameraPage), findsOneWidget);
    });
  });

  /// At `textScaler` 2.0 they did not fit on one line on any common phone
  /// width, and the `Expanded` holding the name is what gave way.
  group('Screen 2 — a NAMED recording with its duration', () {
    Future<void> pumpNamed(WidgetTester tester) async {
      final cubit = SpaceCubit(
        records: _NamedRecording(),
        closeSpace: CloseSpaceUseCase(_NoTeardown()),
      );
      addTearDown(cubit.close);
      await tester.pumpWidget(
        _wrap(
          BlocProvider<SpaceCubit>.value(
            value: cubit,
            child: SpacePage(
              onLeft: () {},
              onNote: (_) {},
              onAudio: () {},
              onPhoto: () {},
              onPlay: (_) {},
              onView: (_) {},
              onRename: (_) {},
            ),
          ),
          const TextScaler.linear(2.0),
        ),
      );
      await cubit.load();
      await tester.pumpAndSettle();
    }

    /// Enough to read more than an ellipsis. Not a design figure — a floor.
    const double legible = 64;

    testWidgets('the name survives 2.0 at 360 dp', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);
      await pumpNamed(tester);
      expect(tester.takeException(), isNull, reason: 'overflowed at 360 dp');
      expect(
        tester.getSize(find.byKey(const Key('record_label_0'))).width,
        greaterThan(legible),
        reason: 'a name squeezed to nothing is the layout delivering nothing',
      );
    });

    testWidgets('the name survives 2.0 at 412 dp', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(412, 892);
      addTearDown(tester.view.reset);
      await pumpNamed(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const Key('record_label_0'))).width,
        greaterThan(legible),
        reason:
            'measured at 0 px on this width — the full date took what '
            'the ellipsis had',
      );
    });
  });
}
