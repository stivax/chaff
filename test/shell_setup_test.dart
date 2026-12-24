/// The shell around the setup screen — the wiring `app_lifecycle_test` pins for
/// the five-screen world, extended to the six-screen one.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/app.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/quick_exit.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/setup/presentation/cubit/setup_cubit.dart';
import 'package:chaff/features/setup/presentation/pages/setup_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/playback/domain/repositories/playback_repository.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_cubit.dart';
import 'package:chaff/features/playback/presentation/pages/playback_page.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:fpdart/fpdart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late ContainerLocation location;
  late _ScriptedRepository repository;
  late _ScriptedPlayback playback;
  late GetIt locator;

  /// Held-open install — the minutes-long fill under test conditions.
  Completer<void>? installHold;
  bool installResult = true;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_shell');
    location = ContainerLocation(internalDir: tmp.path);
    repository = _ScriptedRepository();
    playback = _ScriptedPlayback();
    installHold = null;
    installResult = true;
    locator = GetIt.asNewInstance();
    locator
      ..registerFactory<UnlockCubit>(
        () => UnlockCubit(
          openSpace: OpenSpaceUseCase(repository),
          createSpace: CreateSpaceUseCase(repository),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      )
      ..registerFactory<SpaceCubit>(
        () => SpaceCubit(
          records: _EmptyRecords(),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      )
      ..registerFactory<PlaybackCubit>(() => PlaybackCubit(playback: playback))
      ..registerSingleton<SetupSettingsStore>(
        SetupSettingsStore(location: location),
      )
      ..registerSingleton<QuickExit>(QuickExit())
      ..registerFactory<SetupCubit>(
        () => SetupCubit(
          estimates: () async => <int, Duration?>{},
          // The product repository's order, mirrored: the choices land in the
          // store BEFORE the fill runs — that file is what the shell must adopt
          // when the fill lands.
          install:
              ({
                required int sizeBytes,
                required bool armDestruction,
                required LongPressMode longPress,
                required QuickExitMode quickExit,
              }) async {
                locator<SetupSettingsStore>().save(
                  SetupSettings(
                    destructionArmed: armDestruction,
                    longPress: longPress,
                    quickExit: quickExit,
                  ),
                );
                await installHold?.future;
                return installResult;
              },
        ),
      )
      ..registerSingleton<ContainerLocation>(location);
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
  });

  void dispatch(WidgetTester tester, AppLifecycleState state) =>
      tester.binding.handleAppLifecycleStateChanged(state);

  Future<void> pumpShell(
    WidgetTester tester, {
    required bool hasContainer,
  }) async {
    await tester.pumpWidget(
      ChaffApp(locator: locator, hasContainer: hasContainer),
    );
    await tester.pump();
  }

  Future<void> driveToBegin(WidgetTester tester) async {
    for (var step = 0; step < 2; step++) {
      await tester.tap(find.byKey(const Key('setup_next')));
      await tester.pumpAndSettle();
    }
    expect(
      find.byKey(const Key('setup_begin')),
      findsOneWidget,
      reason: 'the premise: step 4 reached',
    );
  }

  // Presses the point of no return through the control a user presses. One pump
  // only — a held fill stays in the filling state, and the indicator animates
  // forever, so callers settle explicitly afterwards.
  Future<void> crossBegin(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('setup_begin')));
    await tester.pump();
  }

  Future<void> rideOutFill(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byType(UnlockPage).evaluate().isNotEmpty &&
          find.byType(SetupPage).evaluate().isEmpty) {
        return;
      }
    }
    fail('the fill neither landed nor left Screen 6');
  }

  testWidgets('a fresh installation opens on Screen 6, never on Screen 1 '
      '', (tester) async {
    await pumpShell(tester, hasContainer: false);

    expect(
      find.byType(SetupPage),
      findsOneWidget,
      reason:
          'the one "initialised" signal is file existence, and there is '
          'no file yet',
    );
    expect(
      find.byType(UnlockPage),
      findsNothing,
      reason:
          'a Screen 1 whose every unlock fails uniformly is not a first '
          'screen',
    );
  });

  testWidgets('setup done hands over to Screen 1, and a real create reaches '
      'Screen 2 — the shell-side join', (tester) async {
    await pumpShell(tester, hasContainer: false);
    await driveToBegin(tester);
    await crossBegin(tester);
    await rideOutFill(tester);

    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason: 'landing brings the user forward; nothing re-runs setup',
    );
    expect(find.byType(SetupPage), findsNothing);

    // The rest of the way through the product widgets: create, commit-free,
    // into the record list — the same walk a device run makes.
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.create,
    );
    await tester.pump();
    // The long press asks the class question first; the everyday answer is
    // preselected and costs one touch.
    await tester.tap(find.byKey(const Key('class_forward_choose')));
    await tester.pump();
    await tester.pump();
    expect(
      find.byType(SpacePage),
      findsOneWidget,
      reason: 'a container setup built must be usable through the normal shell',
    );
  });

  testWidgets('a pause during the fill keeps the shell on Screen 6 with the '
      'fill alive', (tester) async {
    addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
    installHold = Completer<void>();
    await pumpShell(tester, hasContainer: false);
    await driveToBegin(tester);
    await crossBegin(tester);
    expect(
      find.byKey(const Key('setup_filling')),
      findsOneWidget,
      reason: 'the premise: the fill is mid-flight',
    );

    // Along the state machine's edges, as a real backgrounding arrives them.
    // `_leaveSpace` runs — and must land on setup, not strand the user on a the
    // unlock screen whose every unlock fails uniformly.
    dispatch(tester, AppLifecycleState.inactive);
    dispatch(tester, AppLifecycleState.hidden);
    dispatch(tester, AppLifecycleState.paused);
    await tester.pump();

    expect(
      find.byType(SetupPage),
      findsOneWidget,
      reason:
          'the Cubit holds no keys, so tearing it down would buy nothing '
          'and lose the fill; the provider must have survived untouched',
    );
    expect(
      find.byKey(const Key('setup_filling')),
      findsOneWidget,
      reason:
          'the same fill is still running — a rebuilt provider would '
          'have started a fresh Cubit back in SetupEstimating',
    );
    expect(find.byType(UnlockPage), findsNothing);

    // Back from the background: still setup — nothing gained a container.
    dispatch(tester, AppLifecycleState.hidden);
    dispatch(tester, AppLifecycleState.inactive);
    dispatch(tester, AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(SetupPage), findsOneWidget);
    expect(find.byKey(const Key('setup_filling')), findsOneWidget);

    installHold!.complete();
    await rideOutFill(tester);
    expect(find.byType(UnlockPage), findsOneWidget);
  });

  testWidgets('the fill landing behind our backs routes to Screen 1 on '
      'resume', (tester) async {
    await pumpShell(tester, hasContainer: false);
    expect(find.byType(SetupPage), findsOneWidget);

    // The device kept working while we were away: `INITIALISE_CONTAINER`
    // finished, and its rename put the one existence signal on disk.
    File(location.containerPath).writeAsBytesSync(<int>[0]);

    dispatch(tester, AppLifecycleState.inactive);
    dispatch(tester, AppLifecycleState.hidden);
    dispatch(tester, AppLifecycleState.paused);
    dispatch(tester, AppLifecycleState.hidden);
    dispatch(tester, AppLifecycleState.inactive);
    dispatch(tester, AppLifecycleState.resumed);
    await tester.pump();

    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason:
          'the resumed check re-reads the one signal — file existence — '
          'and moves out of setup; re-running setup there would refuse, '
          'being setup itself',
    );
    expect(find.byType(SetupPage), findsNothing);
  });

  testWidgets('leaving a space returns to Screen 1 only while a container '
      'exists', (tester) async {
    addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
    await pumpShell(tester, hasContainer: true);
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pump();
    expect(find.byType(SpacePage), findsOneWidget);

    dispatch(tester, AppLifecycleState.inactive);
    await tester.pump();
    expect(
      find.byType(SpacePage),
      findsNothing,
      reason: 'the teardown rule is unchanged by setup',
    );
    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason:
          'with `_hasContainer`, leaving a space lands on Screen 1 — '
          'without one it would land on Screen 6, and the pause-during-fill '
          'case above pins that half',
    );
  });

  testWidgets('the Screen 6 choices govern from the FIRST session', (
    tester,
  ) async {
    addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
    installHold = Completer<void>();
    await pumpShell(tester, hasContainer: false);

    // Steps 1–2 under defaults; step 3 chooses `longer` and is the last — step
    // 4 asked which quick-exit gesture to use and is gone with the gesture.
    await tester.tap(find.byKey(const Key('setup_next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('setup_next')));
    await tester.pumpAndSettle();
    final l10n = L10n.of(tester.element(find.byType(SetupPage)))!;
    await tester.tap(find.text(l10n.setupDurationLonger));
    await tester.pumpAndSettle();

    expect(
      locator<QuickExit>().mode,
      QuickExitMode.chord,
      reason:
          'the control: until setup lands, the shell still runs what a '
          'cold start without a choices file degrades to',
    );

    await crossBegin(tester);
    installHold!.complete();
    await rideOutFill(tester);

    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason: 'the premise: adoption happens on landing into Screen 1',
    );
    expect(
      tester.widget<UnlockPage>(find.byType(UnlockPage)).longPressDeadline,
      longPressLongerDeadline,
      reason:
          "a gloves user's 1000 ms must hold in this session, not only "
          'after the next process start',
    );
    // The long-press half above is the whole of what step 3 still governs.
  });

  testWidgets('and with no overrides, the first session runs the framework '
      'default', (tester) async {
    // The control for the test above: the adoption mechanism itself must not
    // invent settings a user did not make.
    installResult = true;
    await pumpShell(tester, hasContainer: false);
    await driveToBegin(tester);
    await crossBegin(tester);
    await rideOutFill(tester);

    expect(
      tester.widget<UnlockPage>(find.byType(UnlockPage)).longPressDeadline,
      kLongPressTimeout,
    );
  });

  testWidgets('the volume-key chord is withdrawn, and onPause still exits '
      '[the exit gesture was removed]', (tester) async {
    // A withdrawal needs a lock as much as a feature does. The gesture is
    // parked, not deleted: `QuickExit` still interprets the keys and one
    // commented line in `app.dart` brings it back.
    addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
    final quickExit = locator<QuickExit>();
    await pumpShell(tester, hasContainer: true);
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pump();
    expect(find.byType(SpacePage), findsOneWidget);
    final closedBefore = repository.closed;

    // A complete chord, delivered exactly as the bridge would deliver it.
    quickExit.key(QuickExit.volumeUp, 0);
    quickExit.key(QuickExit.volumeDown, 0);
    await tester.pump();
    await tester.pump();

    expect(
      find.byType(SpacePage),
      findsOneWidget,
      reason:
          'the gesture is withdrawn [the exit gesture was removed] — if this fails, the shell '
          'is listening to the volume keys again and the withdrawal was '
          'undone without anyone deciding to',
    );
    expect(repository.closed, closedBefore);

    dispatch(tester, AppLifecycleState.inactive);
    await tester.pumpAndSettle();

    expect(find.byType(SpacePage), findsNothing);
    expect(find.byType(UnlockPage), findsOneWidget);
    expect(
      repository.closed,
      greaterThan(closedBefore),
      reason:
          'onPause does the whole teardown — commit, then zero. '
          'Withdrawing the chord removes a second path to this, never the '
          'path itself',
    );
  });

  // `UnlockCubit` was disposed on exactly the navigation that succeeded,
  // zeroing a session the screens depended on — and a green Cubit suite said
  // nothing, because no test ever drove the unlock screen into the record list
  // through the real tree.

  Future<void> reachPlayback(WidgetTester tester) async {
    _EmptyRecords.rows = <SpaceRecord>[
      SpaceRecord(
        ref: RecordRef(Uint8List(16)),
        kind: RecordKind.audio,
        createdAt: DateTime(2026, 8, 31, 11, 58),
        preview: '',
        duration: const Duration(seconds: 47),
      ),
    ];
    addTearDown(() => _EmptyRecords.rows = <SpaceRecord>[]);

    await pumpShell(tester, hasContainer: true);
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpacePage), findsOneWidget);

    await tester.tap(find.byKey(const Key('record_0')));
    await tester.pumpAndSettle();
    expect(
      find.byType(PlaybackPage),
      findsOneWidget,
      reason: 'the premise: a recording row must reach Screen 7',
    );
  }

  testWidgets('onPause silences playback and returns to Screen 1', (
    tester,
  ) async {
    addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
    await reachPlayback(tester);
    final before = playback.stops;

    dispatch(tester, AppLifecycleState.inactive);
    await tester.pumpAndSettle();

    expect(find.byType(PlaybackPage), findsNothing);
    expect(find.byType(UnlockPage), findsOneWidget);
    expect(
      playback.stops,
      greaterThan(before),
      reason:
          'a recording still sounding after the screen is gone defeats '
          'the exit entirely',
    );
  });

  testWidgets('the withdrawn chord does not disturb playback either '
      '[the exit gesture was removed]', (tester) async {
    // The companion to the withdrawal lock above, on the screen where a
    // re-enabled gesture would matter most.
    addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
    final quickExit = locator<QuickExit>();
    await reachPlayback(tester);
    final before = playback.stops;

    quickExit.key(QuickExit.volumeUp, 0);
    quickExit.key(QuickExit.volumeDown, 0);
    await tester.pumpAndSettle();

    expect(find.byType(PlaybackPage), findsOneWidget);
    expect(playback.stops, before);
  });

  testWidgets('leaving Screen 7 by its own control returns to Screen 2', (
    tester,
  ) async {
    // The control for the two above: the ordinary way out must NOT leave the
    // space, or the two tests would pass against a screen that exits to the
    // unlock screen whatever happened.
    await reachPlayback(tester);
    final closedBefore = repository.closed;

    await tester
        .element(find.byType(PlaybackPage))
        .read<PlaybackCubit>()
        .leave();
    await tester.pumpAndSettle();

    expect(find.byType(SpacePage), findsOneWidget);
    expect(
      repository.closed,
      closedBefore,
      reason: 'stopping a recording is not leaving the space',
    );
  });
}

class _ScriptedRepository implements SpaceRepository {
  int closed = 0;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async {
    closed++;
  }
}

class _EmptyRecords implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  /// The record list renders whatever is here. Empty by default — most of this
  /// file is about the setup flow — and one recording where the test needs a
  /// row to tap.
  static List<SpaceRecord> rows = <SpaceRecord>[];

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async => Right(rows);
}

/// A playback repository that records whether it was silenced.
class _ScriptedPlayback implements PlaybackRepository {
  int stops = 0;

  @override
  Future<Either<Failure, PlaybackSubject>> open(RecordRef ref) async =>
      const Right(PlaybackSubject(total: Duration(seconds: 12), name: ''));

  /// Never completes: a recording that ended on its own would take the screen
  /// away before the exit gesture could be the thing that did.
  @override
  Future<Either<Failure, Unit>> play(
    RecordRef ref, {
    Duration from = Duration.zero,
  }) => Completer<Either<Failure, Unit>>().future;

  @override
  Future<void> stop() async => stops++;

  @override
  Stream<Duration> get positions => const Stream<Duration>.empty();
}
