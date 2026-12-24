/// The record list's corner control and the duress screen, through the real
/// shell.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';

import 'package:chaff/app.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/quick_exit.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/duress/domain/repositories/duress_repository.dart';
import 'package:chaff/features/duress/presentation/cubit/duress_cubit.dart';
import 'package:chaff/features/duress/presentation/pages/duress_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';

class _Space implements SpaceRepository {
  int closes = 0;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async => closes++;
}

class _Duress implements DuressRepository {
  bool accept = true;
  Completer<void>? hold;
  final List<String> adds = <String>[];
  final List<String> removes = <String>[];

  /// The very buffer the Cubit handed over — not a copy — so a test can see
  /// whether the Cubit zeroed it.
  List<int>? lastSecret;

  @override
  Future<Either<Failure, Unit>> add(List<int> secret) async {
    lastSecret = secret;
    adds.add(utf8.decode(secret));
    await hold?.future;
    return accept ? const Right(unit) : const Left(failure);
  }

  @override
  Future<void> remove(List<int> secret) async {
    removes.add(utf8.decode(secret));
    await hold?.future;
  }
}

class _Records implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      const Right(<SpaceRecord>[]);
}

void main() {
  late _Space space;
  late _Duress duress;
  late GetIt locator;

  setUp(() {
    space = _Space();
    duress = _Duress();
    locator = GetIt.asNewInstance()
      ..registerFactory<UnlockCubit>(
        () => UnlockCubit(
          openSpace: OpenSpaceUseCase(space),
          createSpace: CreateSpaceUseCase(space),
          closeSpace: CloseSpaceUseCase(space),
        ),
      )
      ..registerFactory<SpaceCubit>(
        () => SpaceCubit(
          records: _Records(),
          closeSpace: CloseSpaceUseCase(space),
        ),
      )
      ..registerFactory<DuressCubit>(() => DuressCubit(duress: duress))
      ..registerSingleton<QuickExit>(QuickExit());
  });

  Future<void> intoSpace(WidgetTester tester) async {
    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('secret_field')), 'x');
    await tester.tap(find.byKey(const Key('confirm')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(SpacePage), findsOneWidget, reason: 'the premise');
  }

  Future<void> openDuress(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('duress_open')));
    await tester.pump();
    expect(find.byType(DuressPage), findsOneWidget);
  }

  Future<void> type(WidgetTester tester, String a, String b) async {
    await tester.enterText(find.byKey(const Key('duress_secret')), a);
    await tester.enterText(find.byKey(const Key('duress_repeat')), b);
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  testWidgets('Screen 2 carries the corner control, and it opens Screen 10', (
    tester,
  ) async {
    await intoSpace(tester);
    expect(find.byKey(const Key('duress_open')), findsOneWidget);
    await openDuress(tester);
    expect(duress.adds, isEmpty);
    expect(duress.removes, isEmpty);
  });

  testWidgets('an accepted add returns to Screen 2 without a word', (
    tester,
  ) async {
    await intoSpace(tester);
    await openDuress(tester);
    await type(tester, 'примус', 'примус');
    await tester.tap(find.byKey(const Key('duress_add')));
    await settle(tester);
    expect(duress.adds, <String>['примус']);
    expect(find.byType(SpacePage), findsOneWidget);
    expect(find.byType(DuressPage), findsNothing);
  });

  testWidgets('a refused add stays, with the one failure string', (
    tester,
  ) async {
    duress.accept = false;
    await intoSpace(tester);
    await openDuress(tester);
    await type(tester, 'примус', 'примус');
    await tester.tap(find.byKey(const Key('duress_add')));
    await settle(tester);
    expect(find.byType(DuressPage), findsOneWidget);
    expect(find.byKey(const Key('duress_failure')), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const Key('duress_secret')),
              matching: find.byType(TextField),
            ),
          )
          .controller!
          .text,
      isEmpty,
      reason: 'the fields clear on every attempt',
    );
  });

  testWidgets('a removal returns to Screen 2 exactly as an accepted add does', (
    tester,
  ) async {
    await intoSpace(tester);
    await openDuress(tester);
    await type(tester, 'примус', 'примус');
    await tester.tap(find.byKey(const Key('duress_remove')));
    await settle(tester);
    expect(duress.removes, <String>['примус']);
    expect(find.byType(SpacePage), findsOneWidget);
    expect(find.byKey(const Key('duress_failure')), findsNothing);
  });

  testWidgets('the back gesture returns to Screen 2 and asks nothing', (
    tester,
  ) async {
    await intoSpace(tester);
    await openDuress(tester);
    await type(tester, 'примус', 'примус');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(SpacePage), findsOneWidget);
    expect(duress.adds, isEmpty);
    expect(duress.removes, isEmpty);
    expect(space.closes, 0, reason: 'back is not leaving the space');
  });

  testWidgets('a pause on Screen 10 lands on Screen 1 and resuming does not '
      'bring it back', (tester) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await intoSpace(tester);
    await openDuress(tester);
    await type(tester, 'примус', 'примус');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(UnlockPage), findsOneWidget);
    expect(find.byType(DuressPage), findsNothing);
    expect(duress.adds, isEmpty);
  });

  group('a pause with no frame after it', () {
    // The edges a power button walks, with no pump between them or after — a
    // device whose frames stopped at `hidden` draws none, so anything left to
    // `dispose()` or to a `BlocProvider`'s unmount waits for the user to come
    // back.
    void pauseWithoutFrames(WidgetTester tester) {
      for (final state in <AppLifecycleState>[
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      addTearDown(() {
        for (final state in <AppLifecycleState>[
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
        }
      });
    }

    TextEditingController controllerOf(WidgetTester tester, String key) =>
        tester
            .widget<TextField>(
              find.descendant(
                of: find.byKey(Key(key)),
                matching: find.byType(TextField),
              ),
            )
            .controller!;

    testWidgets('clears both half-typed fields at once', (tester) async {
      await intoSpace(tester);
      await openDuress(tester);
      await type(tester, 'недописаний', 'недописаний');
      final secret = controllerOf(tester, 'duress_secret');
      final repeat = controllerOf(tester, 'duress_repeat');
      expect(secret.text, 'недописаний', reason: 'the premise');

      pauseWithoutFrames(tester);

      expect(
        <String>[secret.text, repeat.text],
        <String>['', ''],
        reason:
            'the clear lived in dispose(), which runs on a frame the '
            'pause does not draw — a duress secret typed and never added '
            'stayed reachable, as Screens 1, 3 and 9 no longer allow',
      );
      expect(duress.adds, isEmpty, reason: 'a pause adds nothing');
    });

    testWidgets('zeroes the secret of an add still deriving, at once', (
      tester,
    ) async {
      final hold = duress.hold = Completer<void>();
      await intoSpace(tester);
      await openDuress(tester);
      await type(tester, 'примус', 'примус');
      final cubit = tester.element(find.byType(DuressPage)).read<DuressCubit>();
      await tester.tap(find.byKey(const Key('duress_add')));
      await tester.pump();
      final inFlight = duress.lastSecret!;
      expect(inFlight, isNot(everyElement(0)), reason: 'the premise');

      pauseWithoutFrames(tester);

      expect(
        cubit.isClosed,
        isTrue,
        reason:
            'the Cubit belonged to a BlocProvider whose unmount waits '
            'for a frame; the shell must close it inside _leaveSpace()',
      );
      expect(
        inFlight,
        everyElement(0),
        reason:
            'close() zeroes the attempt\'s bytes first; deferred to a '
            'frame, they stay live for as long as the app is in the '
            'background',
      );
      hold.complete();
      await tester.pump();
    });
  });

  group('every control pressed twice', () {
    for (final action in <String>['add', 'remove']) {
      testWidgets('twice in one screen turn: «$action» reaches the repository '
          'once', (tester) async {
        duress.hold = Completer<void>();
        await intoSpace(tester);
        await openDuress(tester);
        await type(tester, 'двічі', 'двічі');
        await tester.tap(find.byKey(Key('duress_$action')));
        await tester.tap(
          find.byKey(Key('duress_$action')),
          warnIfMissed: false,
        );
        await tester.pump();
        duress.hold!.complete();
        await settle(tester);
        expect(action == 'add' ? duress.adds : duress.removes, hasLength(1));
      });
    }

    testWidgets('after re-entry: the fields are empty and a second add uses '
        'the second secret', (tester) async {
      await intoSpace(tester);
      await openDuress(tester);
      await type(tester, 'перший', 'перший');
      await tester.tap(find.byKey(const Key('duress_add')));
      await settle(tester);

      await openDuress(tester);
      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byKey(const Key('duress_secret')),
          matching: find.byType(TextField),
        ),
      );
      expect(field.controller!.text, isEmpty);
      await type(tester, 'другий', 'другий');
      await tester.tap(find.byKey(const Key('duress_add')));
      await settle(tester);
      expect(duress.adds, <String>['перший', 'другий']);
    });

    testWidgets('the corner control twice in one turn opens one Screen 10', (
      tester,
    ) async {
      await intoSpace(tester);
      await tester.tap(find.byKey(const Key('duress_open')));
      await tester.tap(
        find.byKey(const Key('duress_open')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(find.byType(DuressPage), findsOneWidget);
    });
  });

  group('accessibility', () {
    (int, List<String>) pressables(WidgetTester tester) {
      SemanticsNode? root;
      void visit(PipelineOwner owner) {
        root ??= owner.semanticsOwner?.rootSemanticsNode;
        owner.visitChildren(visit);
      }

      visit(tester.binding.rootPipelineOwner);
      var all = 0;
      final mute = <String>[];
      void walk(SemanticsNode n) {
        final data = n.getSemanticsData();
        if (data.hasAction(SemanticsAction.tap)) {
          all++;
          if (data.label.trim().isEmpty) mute.add('${n.rect}');
        }
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      if (root != null) walk(root!);
      return (all, mute);
    }

    testWidgets('Screen 2 and Screen 10: every tappable node carries its own '
        'label', (tester) async {
      final handle = tester.ensureSemantics();
      await intoSpace(tester);
      var (all, mute) = pressables(tester);
      expect(
        all,
        greaterThanOrEqualTo(4),
        reason: 'three capture actions and the corner control',
      );
      expect(mute, isEmpty);

      await openDuress(tester);
      (all, mute) = pressables(tester);
      expect(
        all,
        greaterThanOrEqualTo(4),
        reason: 'two fields and two buttons',
      );
      expect(mute, isEmpty);
      handle.dispose();
    });

    for (final locale in L10n.supportedLocales) {
      testWidgets('Screen 10 does not overflow at textScaler 2.0 on a narrow '
          'surface, $locale', (tester) async {
        tester.platformDispatcher.localesTestValue = <Locale>[locale];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        tester.view.physicalSize = const Size(320, 600);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await intoSpace(tester);
        expect(tester.takeException(), isNull);
        await openDuress(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
