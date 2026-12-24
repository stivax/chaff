@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/app.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/core/platform/root_back.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/audio/domain/repositories/recording_repository.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_cubit.dart';
import 'package:chaff/features/audio/presentation/pages/audio_page.dart';
import 'package:chaff/features/note/domain/repositories/note_repository.dart';
import 'package:chaff/features/note/presentation/cubit/note_cubit.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:fpdart/fpdart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the decision table [leavesSpaceOn]', () {
    test('`inactive` tears down when no permission request is in flight', () {
      expect(
        leavesSpaceOn(
          AppLifecycleState.inactive,
          captureRequestInFlight: false,
        ),
        isTrue,
      );
    });

    test('`inactive` does not tear down inside our own permission dialog '
        '', () {
      expect(
        leavesSpaceOn(AppLifecycleState.inactive, captureRequestInFlight: true),
        isFalse,
        reason:
            'the dialog takes focus ≈37 ms after the user\'s tap; this '
            'cell is what stops the teardown from ending every capture flow',
      );
    });

    test('`hidden` and `paused` tear down even inside the dialog', () {
      // The abandoned-dialog route passes through both; the window must narrow
      // nothing but the dialog's own focus event.
      expect(
        leavesSpaceOn(AppLifecycleState.hidden, captureRequestInFlight: true),
        isTrue,
      );
      expect(
        leavesSpaceOn(AppLifecycleState.paused, captureRequestInFlight: true),
        isTrue,
      );
    });

    test('`detached` tears down, and nothing else does', () {
      expect(
        leavesSpaceOn(
          AppLifecycleState.detached,
          captureRequestInFlight: false,
        ),
        isTrue,
      );
      expect(
        leavesSpaceOn(AppLifecycleState.resumed, captureRequestInFlight: false),
        isFalse,
      );
    });

    group('the note-draft split', () {
      // The exception to three paths, one behaviour lives above `close()`,
      // decided on the cause.
      test('an ordinary pause buffers the draft; the quick exit does not', () {
        expect(buffersNoteDraft(fromQuickExit: false), isTrue);
        expect(
          buffersNoteDraft(fromQuickExit: true),
          isFalse,
          reason:
              'a quick exit means *stop now*: the session still commits on '
              'this path, and the text being typed is the one thing it does '
              'not keep. The gesture that reaches this cell is withdrawn '
              '[the exit gesture was removed], so today it is dormant rather than deleted',
        );
      });
    });
  });

  group('the shell consults it', () {
    const channel = MethodChannel('ua.chaff.notebook/permissions');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    late _CountingRepository repository;
    late _PauseNotes notes;
    late _PauseRecordings recordings;

    /// One log both fake repositories append to, so a test can assert what
    /// happened in which order.
    late List<String> events;
    late GetIt locator;

    setUp(() {
      events = <String>[];
      repository = _CountingRepository(events);
      notes = _PauseNotes(events);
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
          records: _EmptyRecords(),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      );
      locator.registerFactory<NoteCubit>(() => NoteCubit(notes: notes));
      recordings = _PauseRecordings(events);
      locator.registerFactory<AudioCubit>(
        () => AudioCubit(recordings: recordings),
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
      await tester.pump();
    }

    void dispatch(WidgetTester tester, AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);

    testWidgets('an `inactive` with no request open ends the session', (
      tester,
    ) async {
      await pumpIntoSpace(tester);
      addTearDown(() async {
        dispatch(tester, AppLifecycleState.resumed);
      });
      expect(find.byType(SpacePage), findsOneWidget);
      expect(repository.closed, 0);

      dispatch(tester, AppLifecycleState.inactive);
      await tester.pump();
      expect(
        find.byType(SpacePage),
        findsNothing,
        reason:
            'the task-switcher route must keep '
            'tearing down on `inactive`',
      );
      expect(repository.closed, greaterThanOrEqualTo(1));
      // The flag recorded here is the argument `closeSpace` actually received.
      expect(repository.commits, everyElement(isTrue));
    });

    testWidgets('a root Back Android refused to send behind ends the session '
        'with no pause', (tester) async {
      // `moveTaskToBack(true)` may return `false`. The task then stays in
      // front, no lifecycle event arrives, and `MainActivity` keeps the
      // activity rather than finish it.
      locator.registerSingleton<RootBack>(RootBack());
      Future<void> refuse() => messenger.handlePlatformMessage(
        'ua.chaff.notebook/rootback',
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall(RootBack.stayedInFront),
        ),
        (_) {},
      );

      await pumpIntoSpace(tester);
      expect(find.byType(SpacePage), findsOneWidget);
      expect(repository.closed, 0, reason: 'the premise: nothing closed yet');

      await refuse();
      await tester.pump();
      expect(
        find.byType(SpacePage),
        findsNothing,
        reason:
            'Android kept the task in front; without this path the open '
            'space stays on screen with no pause coming',
      );
      expect(find.byType(UnlockPage), findsOneWidget);
      expect(repository.closed, greaterThanOrEqualTo(1));
      expect(
        repository.commits,
        everyElement(isTrue),
        reason: 'the same leave a pause runs: commit first',
      );

      // A second Back on the unlock screen, refused again: idempotent, no
      // throw, and still nothing but the unlock screen.
      await refuse();
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byType(UnlockPage), findsOneWidget);
      expect(find.byType(SpacePage), findsNothing);
    });

    testWidgets('an `inactive` inside our own permission dialog does not '
        'end the session; the `paused` after it does', (tester) async {
      await pumpIntoSpace(tester);

      // The production mechanism, driven with its answer held back: the window
      // opens on the call, exactly as it does behind the system dialog.
      final gate = Completer<Object?>();
      messenger.setMockMethodCallHandler(channel, (_) => gate.future);
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        // The happy path completes the gate itself; this is for a failure that
        // aborts the body with the request still held.
        if (!gate.isCompleted) gate.complete(false);
        dispatch(tester, AppLifecycleState.resumed);
      });
      final request = const CapturePermissions().request(
        CapturePermission.camera,
      );

      dispatch(tester, AppLifecycleState.inactive);
      await tester.pump();
      expect(
        find.byType(SpacePage),
        findsOneWidget,
        reason:
            'this `inactive` is the dialog taking focus ≈37 ms after the '
            "user's tap; tearing down here kills the flow that "
            'raised it',
      );
      expect(repository.closed, 0);

      // The abandon route: the same window, then the user goes home. The states
      // past `inactive` tear down without exception.
      dispatch(tester, AppLifecycleState.hidden);
      dispatch(tester, AppLifecycleState.paused);
      expect(
        find.byType(SpacePage),
        findsOneWidget,
        reason:
            'frames stop at `hidden`; the teardown has run but the '
            'screen cannot change until the app returns',
      );
      dispatch(tester, AppLifecycleState.hidden);
      dispatch(tester, AppLifecycleState.inactive);
      dispatch(tester, AppLifecycleState.resumed);
      await tester.pump();
      expect(
        find.byType(SpacePage),
        findsNothing,
        reason:
            'the dialog held only the `inactive`; going home passes '
            'through `hidden` and `paused`, which tear down without '
            'exception',
      );
      expect(repository.closed, greaterThanOrEqualTo(1));

      gate.complete(false);
      expect(await request, isFalse);
    });

    testWidgets('a pause that lands inside the derivation ends the attempt '
        'and zeroes what it opened', (tester) async {
      addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
      await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
      await tester.pump();
      repository.openGate = Completer<void>();
      final unlock = tester.element(find.byType(UnlockPage));
      final submitting = unlock.read<UnlockCubit>().submit(
        secret: Uint8List(8),
        intent: UnlockIntent.open,
      );
      await tester.pump();

      // Along the state machine's edges, as a real backgrounding arrives them.
      dispatch(tester, AppLifecycleState.inactive);
      dispatch(tester, AppLifecycleState.hidden);
      dispatch(tester, AppLifecycleState.paused);
      await tester.pump();
      expect(
        find.byType(UnlockPage),
        findsOneWidget,
        reason:
            "the derivation outlives the pause; navigation must not "
            'follow it into the background',
      );
      expect(
        repository.closed,
        greaterThanOrEqualTo(1),
        reason:
            'closing the Cubit zeroes through the repository, though '
            'nothing is open yet',
      );

      // The derivation completes anyway — the repository does not know the
      // attempt was abandoned. The `isClosed` guard must zero what opened and
      // never emit, so no navigation follows a dead Cubit.
      repository.openGate!.complete();
      await submitting;
      dispatch(tester, AppLifecycleState.hidden);
      dispatch(tester, AppLifecycleState.inactive);
      dispatch(tester, AppLifecycleState.resumed);
      await tester.pump();
      expect(find.byType(SpacePage), findsNothing);
      expect(find.byType(UnlockPage), findsOneWidget);
      expect(
        repository.closed,
        greaterThanOrEqualTo(2),
        reason:
            'the second close is submit() zeroing the session that '
            'opened behind the shell\'s back — without it the keys stay '
            'live and owned by nobody',
      );
    });

    // Why this is a shell test and not a Cubit one.

    testWidgets('an ordinary pause buffers the editor\'s draft into the '
        'session before the space closes', (tester) async {
      addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
      await pumpIntoSpace(tester);

      // Through the real control: the record list's note button opens the note
      // screen, which is the only way in. A new note, so the editor is where a
      // note being typed lives.
      await tester.tap(find.byKey(const Key('capture_note')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note_field')), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('note_field')),
        'написане до дзвінка',
      );
      await tester.pump();
      expect(notes.saves, isEmpty, reason: 'the premise: nothing saved yet');

      dispatch(tester, AppLifecycleState.inactive);
      await tester.pump();

      expect(find.byType(UnlockPage), findsOneWidget);
      expect(
        events,
        containsAllInOrder(<String>['save', 'close:true']),
        reason:
            'the draft reaches the session BEFORE the commit reads it — the '
            'order is the whole point of this test, and a close recorded first '
            'is the phone call costing the note all over again',
      );
      expect(notes.saves.single.text, 'написане до дзвінка');
    });

    // No `pump` between the lifecycle events or after them, and that is the
    // assertion's whole shape.

    void pauseWithNoFrame(WidgetTester tester) {
      for (final state in <AppLifecycleState>[
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        dispatch(tester, state);
      }
      addTearDown(() {
        for (final state in <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          dispatch(tester, state);
        }
      });
    }

    testWidgets('a secret typed and never submitted does not survive the exit '
        '', (tester) async {
      await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
      await tester.pump();
      await tester.enterText(find.byKey(const Key('secret_field')), 'таємне');
      final field = tester.widget<TextField>(
        find.byKey(const Key('secret_field')),
      );
      expect(field.controller!.text, 'таємне', reason: 'the premise');

      pauseWithNoFrame(tester);
      expect(
        field.controller!.text,
        isEmpty,
        reason: 'the field is cleared by the exit, not by a frame',
      );

      dispatch(tester, AppLifecycleState.hidden);
      dispatch(tester, AppLifecycleState.inactive);
      dispatch(tester, AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('secret_field')))
            .controller!
            .text,
        isEmpty,
      );
    });

    testWidgets('the note is buffered first and its field cleared after, with '
        'no frame', (tester) async {
      await pumpIntoSpace(tester);
      await tester.tap(find.byKey(const Key('capture_note')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('note_field')),
        'написане до дзвінка',
      );
      await tester.pump();
      final field = tester.widget<TextField>(
        find.byKey(const Key('note_field')),
      );

      pauseWithNoFrame(tester);

      expect(
        notes.saves.single.text,
        'написане до дзвінка',
        reason: 'the scrub runs after the draft is buffered, never before',
      );
      expect(field.controller!.text, isEmpty);
    });

    Future<void> intoRecorder(WidgetTester tester) async {
      await pumpIntoSpace(tester);
      await tester.tap(find.byKey(const Key('capture_audio')));
      await tester.pumpAndSettle();
      expect(find.byType(AudioPage), findsOneWidget);
      expect(
        recordings.started,
        1,
        reason: 'the premise: a recording is actually running',
      );
    }

    testWidgets('an ordinary pause keeps the recording, and it reaches the '
        'session before the commit reads it', (tester) async {
      addTearDown(() => dispatch(tester, AppLifecycleState.resumed));
      await intoRecorder(tester);

      dispatch(tester, AppLifecycleState.inactive);
      await tester.pump();

      expect(find.byType(UnlockPage), findsOneWidget);
      expect(
        events,
        containsAllInOrder(<String>['keep', 'close:true']),
        reason:
            'the record reaches the session BEFORE the commit reads it — the '
            'same ordering this test is about, and a close recorded first is the '
            'phone call costing the recording all over again',
      );
      expect(
        events,
        isNot(contains('discard')),
        reason:
            'discard() finishes the sink with a zero duration and adds no '
            'record: on this path it is the defect, not the teardown',
      );
    });

    testWidgets('the back gesture still abandons the recording', (
      tester,
    ) async {
      await intoRecorder(tester);

      // The real gesture, through the page's own `PopScope`.
      final page = tester.state<NavigatorState>(find.byType(Navigator));
      await page.maybePop();
      await tester.pumpAndSettle();

      expect(
        events,
        contains('discard'),
        reason:
            'backing out means *not this*: a half-recording nobody asked to '
            'keep is a row on Screen 2 they cannot account for',
      );
      expect(events, isNot(contains('keep')));
    });

    test('the quick exit discards where an ordinary pause keeps', () {
      expect(keepsRecording(fromQuickExit: false), isTrue);
      expect(
        keepsRecording(fromQuickExit: true),
        isFalse,
        reason:
            'a quick exit means *stop now*: the gesture that reaches this cell is '
            'withdrawn [the exit gesture was removed], so it is dormant rather than deleted — the '
            'same shape as buffersNoteDraft',
      );
    });
  });
}

/// A recording repository that records into the shared event log.
class _PauseRecordings implements RecordingRepository {
  _PauseRecordings(this.events);

  final List<String> events;

  int started = 0;

  /// Whether a sink is open — the real repository's `_sink != null`.
  bool _live = false;

  @override
  Future<bool> requestMicrophone() async => true;

  @override
  Future<Either<Failure, Unit>> start() async {
    started++;
    _live = true;
    events.add('start');
    return const Right(unit);
  }

  @override
  Future<Either<Failure, Unit>> stop() async {
    if (!_live) return const Left(failure);
    _live = false;
    events.add('stop');
    return const Right(unit);
  }

  @override
  Future<bool> keep() async {
    if (!_live) return false;
    _live = false;
    events.add('keep');
    return true;
  }

  @override
  Future<void> discard() async {
    if (!_live) return;
    _live = false;
    events.add('discard');
  }
}

class _CountingRepository implements SpaceRepository {
  _CountingRepository(this.events);

  final List<String> events;

  int closed = 0;

  /// The `commit` flag of every close, in order — what `closeSpace` actually
  /// received.
  List<bool> get commits => events
      .where((e) => e.startsWith('close:'))
      .map((e) => e == 'close:true')
      .toList();

  /// When set, [open] waits on it — a stand-in for the seconds-long Argon2id
  /// derivation, so a test can land a lifecycle event inside it.
  Completer<void>? openGate;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async {
    await openGate?.future;
    return const Right(SpaceSessionHandle());
  }

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async {
    events.add('close:$commit');
    closed++;
  }
}

/// A note repository that records into the shared event log, so the shell test
/// can see the draft arrive before the close.
class _PauseNotes implements NoteRepository {
  _PauseNotes(this.events);

  final List<String> events;

  final List<({RecordRef? ref, String text})> saves =
      <({RecordRef? ref, String text})>[];

  @override
  int get maximumTextBytes => 1000;

  @override
  Future<Either<Failure, String>> read(RecordRef ref) async =>
      const Left(failure);

  @override
  Future<Either<Failure, RecordRef>> save({
    required RecordRef? ref,
    required String text,
  }) async {
    events.add('save');
    saves.add((ref: ref, text: text));
    return Right(ref ?? RecordRef(Uint8List.fromList('pause'.codeUnits)));
  }
}

class _EmptyRecords implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      const Right(<SpaceRecord>[]);
}
