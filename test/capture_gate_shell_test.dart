/// The gate lives in `_openCapture`, and a refusal there is not a screen state
/// — it is `_leaveSpace()`: the session commits, the keys zero, and the
/// application lands on the unlock screen.
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/app.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_cubit.dart';
import 'package:chaff/features/audio/presentation/pages/audio_page.dart';
import 'package:chaff/features/camera/domain/repositories/camera_repository.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_cubit.dart';
import 'package:chaff/features/camera/presentation/pages/camera_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';

class _GateRecords implements RecordRepository {
  _GateRecords({required this.audioAllowed, required this.photoAllowed});

  final bool audioAllowed;
  final bool photoAllowed;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      const Right(<SpaceRecord>[]);

  @override
  bool captureAllowed(RecordKind kind) => switch (kind) {
    RecordKind.note => true,
    RecordKind.audio => audioAllowed,
    RecordKind.photo => photoAllowed,
  };
}

/// A camera that binds, and whose room the test decides.
class _GateCamera implements CameraRepository {
  bool room = true;
  int captures = 0;

  @override
  bool roomForAnother() => room;

  @override
  Future<bool> requestCamera() async => true;

  @override
  Future<Either<Failure, CameraBinding>> open() async =>
      const Right(CameraBinding(textureId: 7));

  @override
  Future<Either<Failure, CameraBinding>> flip() async =>
      const Right(CameraBinding(textureId: 7));

  @override
  Future<int?> displayRotation() async => null;

  @override
  Future<Either<Failure, Unit>> capture() async {
    captures++;
    return const Right(unit);
  }

  @override
  Future<void> close() async {}
}

class _Repository implements SpaceRepository {
  int commits = 0;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async {
    if (commit) commits++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Repository repository;
  late GetIt locator;

  setUp(() {
    repository = _Repository();
    locator = GetIt.asNewInstance();
    locator.registerFactory<UnlockCubit>(
      () => UnlockCubit(
        openSpace: OpenSpaceUseCase(repository),
        createSpace: CreateSpaceUseCase(repository),
        closeSpace: CloseSpaceUseCase(repository),
      ),
    );
    locator.registerFactory<SpaceCubit>(
      () => SpaceCubit(
        records: _GateRecords(audioAllowed: false, photoAllowed: false),
        closeSpace: CloseSpaceUseCase(repository),
      ),
    );
    // A factory that throws is the negative control. If the gate ever lets a
    // refused tap through, this constructor runs and the test goes red on the
    // exception rather than staying green on a screen that happened to be gone.
    locator.registerFactory<AudioCubit>(
      () => throw StateError('the gate let a refused capture through'),
    );
  });

  Future<void> pumpIntoSpace(WidgetTester tester) async {
    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pump();
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpacePage), findsOneWidget);
  }

  testWidgets('a recording the room cannot keep commits the sitting and '
      'lands on Screen 1', (tester) async {
    await pumpIntoSpace(tester);

    await tester.tap(find.byKey(const Key('capture_audio')));
    await tester.pumpAndSettle();

    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason:
          'Screen 1 is where every exit leads, and the wall is one of '
          'them — nothing is shown, because a failure names no cause',
    );
    expect(find.byType(SpacePage), findsNothing);
    expect(
      repository.commits,
      greaterThanOrEqualTo(1),
      reason:
          'the sitting survived: the refusal path is _leaveSpace, whose '
          'commit is what everything written before the wall comes back '
          'with. Not an exact count on purpose — `_leaveSpace` closes the '
          'space Cubit and the unlock Cubit, both of which converge on the '
          'idempotent `closeSpace`, so what is asserted is that a committing '
          'close happened and never how many times',
    );
  });

  testWidgets('the same wall stands before the camera', (tester) async {
    await pumpIntoSpace(tester);

    await tester.tap(find.byKey(const Key('capture_photo')));
    await tester.pumpAndSettle();

    expect(find.byType(UnlockPage), findsOneWidget);
    expect(find.byType(SpacePage), findsNothing);
    expect(repository.commits, greaterThanOrEqualTo(1));
  });

  testWidgets('the room running out on Screen 5 lands on Screen 1 with the '
      'sitting committed', (tester) async {
    locator.allowReassignment = true;
    locator.registerFactory<SpaceCubit>(
      () => SpaceCubit(
        // The door lets this visit through; the wall arrives inside it.
        records: _GateRecords(audioAllowed: false, photoAllowed: true),
        closeSpace: CloseSpaceUseCase(repository),
      ),
    );
    final camera = _GateCamera();
    locator.registerFactory<CameraCubit>(() => CameraCubit(camera: camera));

    await pumpIntoSpace(tester);
    await tester.tap(find.byKey(const Key('capture_photo')));
    await tester.pumpAndSettle();
    expect(find.byType(CameraPage), findsOneWidget);
    expect(repository.commits, 0, reason: 'the door let this visit through');

    camera.room = false;
    await tester.tap(find.byKey(const Key('camera_shutter')));
    await tester.pumpAndSettle();

    expect(camera.captures, 0, reason: 'the frame is not taken at all');
    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason: 'the wall goes where every exit goes, and says nothing',
    );
    expect(find.byType(CameraPage), findsNothing);
    expect(find.byType(SpacePage), findsNothing);
    expect(
      repository.commits,
      greaterThanOrEqualTo(1),
      reason:
          'the sitting is committed on the way out — a wall that dropped '
          'the user back on Screen 2 would leave it uncommitted, which is '
          'the loss the wall exists to convert into a rescue',
    );
  });

  testWidgets('a refused tap never asks for the microphone', (tester) async {
    await pumpIntoSpace(tester);

    await tester.tap(find.byKey(const Key('capture_audio')));
    await tester.pumpAndSettle();

    expect(
      find.byType(AudioPage),
      findsNothing,
      reason:
          'begin() is the tap that requests the permission; a gate that '
          'opened the recorder and then left would ask for a microphone in '
          'the same breath it abandons the sitting',
    );
  });
}
