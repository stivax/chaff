/// The class choice after a long press, driven through the real shell.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Tristate;

import 'package:chaff/app.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/quick_exit.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/class_choice_page.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';

/// Records every call the class choice could make, and never makes one of its
/// own. `creates` holds a copy of the secret, because the Cubit zeroes the
/// original the moment the call returns.
class _Repository implements SpaceRepository {
  int opens = 0;
  int closes = 0;
  bool opensSucceed = false;
  final List<(String, SpaceClass)> creates = <(String, SpaceClass)>[];

  /// When set, a create waits on it — the Argon2id a real one pays.
  Completer<void>? hold;
  bool succeed = true;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async {
    opens++;
    return opensSucceed
        ? const Right(SpaceSessionHandle())
        : const Left(failure);
  }

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async {
    creates.add((utf8.decode(secret), spaceClass));
    await hold?.future;
    return succeed ? const Right(SpaceSessionHandle()) : const Left(failure);
  }

  @override
  Future<void> closeSpace({bool commit = true}) async => closes++;
}

class _EmptyRecords implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      const Right(<SpaceRecord>[]);
}

void main() {
  late _Repository repository;
  late GetIt locator;

  /// The record list's Cubits built. A second one per success would be a Cubit
  /// nobody holds and so nobody closes.
  late int spaceCubits;

  setUp(() {
    spaceCubits = 0;
    repository = _Repository();
    locator = GetIt.asNewInstance()
      ..registerFactory<UnlockCubit>(
        () => UnlockCubit(
          openSpace: OpenSpaceUseCase(repository),
          createSpace: CreateSpaceUseCase(repository),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      )
      ..registerFactory<SpaceCubit>(() {
        spaceCubits++;
        return SpaceCubit(
          records: _EmptyRecords(),
          closeSpace: CloseSpaceUseCase(repository),
        );
      })
      ..registerSingleton<QuickExit>(QuickExit());
  });

  Future<void> pumpShell(WidgetTester tester) async {
    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pump();
  }

  Future<void> longPressWith(WidgetTester tester, String secret) async {
    await tester.enterText(find.byKey(const Key('secret_field')), secret);
    await tester.longPress(find.byKey(const Key('confirm')));
    await tester.pump();
  }

  Finder forward(String step) => find.byKey(Key('class_forward_$step'));

  /// Lets a step that has just appeared take taps.
  Future<void> settle(WidgetTester tester) =>
      tester.pump(ClassChoicePage.stepSettle + const Duration(milliseconds: 1));

  bool selected(WidgetTester tester, String key) =>
      tester
          .getSemantics(find.byKey(Key(key)))
          .getSemanticsData()
          .flagsCollection
          .isSelected ==
      Tristate.isTrue;

  /// The system back. Two frames: `maybePop` is asynchronous, so the Cubit's
  /// `Idle` can land inside the first pump, after its build — and a single pump
  /// then reads the screen the back gesture already left.
  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump();
  }

  group('the choice and the warning fit at textScaler 2.0', () {
    for (final locale in L10n.supportedLocales) {
      testWidgets('on a narrow surface, $locale', (tester) async {
        tester.view.physicalSize = const Size(320, 600);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher
          ..textScaleFactorTestValue = 2
          ..localesTestValue = <Locale>[locale];
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        await pumpShell(tester);
        await longPressWith(tester, 'burns');
        expect(tester.takeException(), isNull, reason: 'the choice');

        await settle(tester);
        final l10n = L10n.of(tester.element(find.byType(ClassChoicePage)))!;
        expect(l10n.localeName, locale.languageCode);
        final burn = find.text(l10n.classBurn);
        await tester.ensureVisible(burn);
        await tester.pump();
        await tester.tap(burn);
        await tester.pump();
        final next = find.text(l10n.classProceed);
        await tester.ensureVisible(next);
        await tester.pump();
        await tester.tap(next);
        await tester.pump();
        expect(find.text(l10n.burnWarningAll), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'the warning');
      });
    }
  });

  group('the screen comes before the search', () {
    testWidgets('a long press shows the choice and asks the repository '
        'nothing', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'будь-що');

      expect(find.byType(ClassChoicePage), findsOneWidget);
      expect(find.byType(UnlockPage), findsNothing);
      expect(
        repository.creates,
        isEmpty,
        reason:
            'if anything were created or searched before the answer, the '
            'screen would appear only for secrets that open nothing — the '
            'oracle creation exists to remove',
      );
      expect(repository.opens, 0);
      expect(
        selected(tester, 'class_ordinary'),
        isTrue,
        reason: '«Звичайний» is preselected',
      );
      expect(selected(tester, 'class_burn'), isFalse);
      expect(
        find.byKey(const Key('class_ignored')),
        findsOneWidget,
        reason: 'the one fixed line, the same words for everyone',
      );
    });

    testWidgets('a tap that opens builds Screen 2 once, though two listeners '
        'hear the success', (tester) async {
      repository.opensSucceed = true;
      await pumpShell(tester);
      await tester.enterText(find.byKey(const Key('secret_field')), 'x');
      await tester.tap(find.byKey(const Key('confirm')));
      await tester.pump();
      await tester.pump();
      expect(find.byType(SpacePage), findsOneWidget);
      expect(spaceCubits, 1);
    });

    testWidgets('a tap still opens, and never shows the choice', (
      tester,
    ) async {
      await pumpShell(tester);
      await tester.enterText(find.byKey(const Key('secret_field')), 'x');
      await tester.tap(find.byKey(const Key('confirm')));
      await tester.pump();
      expect(repository.opens, 1);
      expect(find.byType(ClassChoicePage), findsNothing);
    });
  });

  testWidgets('a long press on an empty field shows the failure and creates '
      'nothing', (tester) async {
    await pumpShell(tester);
    await tester.longPress(find.byKey(const Key('confirm')));
    await tester.pump();
    await tester.pump();
    expect(find.byType(ClassChoicePage), findsNothing);
    expect(find.byKey(const Key('failure')), findsOneWidget);
    expect(repository.creates, isEmpty);
  });

  group('«Звичайний» — one touch, no warning', () {
    testWidgets('creates an ordinary space with the typed secret and lands on '
        'Screen 2', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'щоденний');
      await tester.tap(forward('choose'));
      await tester.pump();
      await tester.pump();

      expect(repository.creates, <(String, SpaceClass)>[
        ('щоденний', SpaceClass.ordinary),
      ]);
      expect(
        find.byKey(const Key('burn_warning_0')),
        findsNothing,
        reason: 'the everyday path never shows the warning',
      );
      expect(
        find.byType(SpacePage),
        findsOneWidget,
        reason:
            'the create completes before Screen 1 is rebuilt, so only the '
            "shell's listener can hear its success",
      );
      expect(spaceCubits, 1);
    });

    testWidgets('a create that takes time shows Screen 1 working, then '
        'Screen 2', (tester) async {
      repository.hold = Completer<void>();
      await pumpShell(tester);
      await longPressWith(tester, 'повільний');
      await tester.tap(forward('choose'));
      await tester.pump();
      expect(find.byType(UnlockPage), findsOneWidget);
      expect(find.byKey(const Key('working')), findsOneWidget);

      repository.hold!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(SpacePage), findsOneWidget);
    });

    testWidgets('a create that fails lands on Screen 1 with the one failure '
        'string', (tester) async {
      repository.succeed = false;
      await pumpShell(tester);
      await longPressWith(tester, 'невдалий');
      await tester.tap(forward('choose'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(UnlockPage), findsOneWidget);
      expect(find.byKey(const Key('failure')), findsOneWidget);
      expect(find.byType(ClassChoicePage), findsNothing);
    });
  });

  group('«Згорає» — the warning, then its own confirmation', () {
    testWidgets('creates a burn-class space only after both', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'той, що згорає');

      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      expect(selected(tester, 'class_burn'), isTrue);
      expect(selected(tester, 'class_ordinary'), isFalse);

      await tester.tap(forward('choose'));
      await tester.pump();
      expect(
        repository.creates,
        isEmpty,
        reason: 'choosing «Згорає» is not yet a create',
      );
      for (var i = 0; i < 5; i++) {
        expect(
          find.byKey(ValueKey<String>('burn_warning_$i')),
          findsOneWidget,
          reason: 'warning line $i is missing',
        );
      }

      await settle(tester);
      await tester.tap(forward('warn'));
      await tester.pump();
      expect(
        repository.creates,
        isEmpty,
        reason: 'the warning is not the confirmation',
      );
      expect(find.byKey(const Key('burn_confirm_question')), findsOneWidget);

      await settle(tester);
      await tester.tap(forward('confirm'));
      await tester.pump();
      await tester.pump();
      expect(repository.creates, <(String, SpaceClass)>[
        ('той, що згорає', SpaceClass.burn),
      ]);
      expect(find.byType(SpacePage), findsOneWidget);
    });

    testWidgets('choosing «Згорає» and back to «Звичайний» creates an ordinary '
        'space', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'передумав');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('class_ordinary')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.pump();
      await tester.pump();
      expect(repository.creates, <(String, SpaceClass)>[
        ('передумав', SpaceClass.ordinary),
      ]);
    });
  });

  group('leaving creates nothing', () {
    for (final step in <String>['choose', 'warn', 'confirm']) {
      testWidgets('the back gesture on the $step step lands on an idle '
          'Screen 1', (tester) async {
        await pumpShell(tester);
        await longPressWith(tester, 'назад');
        if (step != 'choose') {
          await tester.tap(find.byKey(const Key('class_burn')));
          await tester.pump();
          await tester.tap(forward('choose'));
          await tester.pump();
        }
        if (step == 'confirm') {
          await settle(tester);
          await tester.tap(forward('warn'));
          await tester.pump();
        }
        expect(
          forward(step),
          findsOneWidget,
          reason: 'the test must be on the step it names',
        );
        await back(tester);

        expect(find.byType(UnlockPage), findsOneWidget);
        expect(find.byType(ClassChoicePage), findsNothing);
        expect(
          find.byKey(const Key('failure')),
          findsNothing,
          reason: 'leaving is not a failure, and must not look like one',
        );
        expect(repository.creates, isEmpty);
      });
    }

    testWidgets('a pause on the warning lands on Screen 1 with nothing '
        'created, and resuming does not bring the screen back', (tester) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await pumpShell(tester);
      await longPressWith(tester, 'дзвінок');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(find.byType(UnlockPage), findsOneWidget);
      expect(find.byType(ClassChoicePage), findsNothing);
      expect(repository.creates, isEmpty);
    });
  });

  group('every control pressed twice', () {
    testWidgets('twice in one screen turn: «Далі» on «Звичайний» creates '
        'once', (tester) async {
      repository.hold = Completer<void>();
      await pumpShell(tester);
      await longPressWith(tester, 'двічі');
      await tester.tap(forward('choose'));
      await tester.tap(forward('choose'), warnIfMissed: false);
      await tester.pump();
      repository.hold!.complete();
      await tester.pump();
      await tester.pump();
      expect(repository.creates, hasLength(1));
    });

    testWidgets('twice in one screen turn: «Створити» creates once', (
      tester,
    ) async {
      repository.hold = Completer<void>();
      await pumpShell(tester);
      await longPressWith(tester, 'двічі згорає');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await settle(tester);
      await tester.tap(forward('warn'));
      await settle(tester);
      await tester.tap(forward('confirm'));
      await tester.tap(forward('confirm'), warnIfMissed: false);
      await tester.pump();
      repository.hold!.complete();
      await tester.pump();
      await tester.pump();
      expect(repository.creates, <(String, SpaceClass)>[
        ('двічі згорає', SpaceClass.burn),
      ]);
    });

    // Each transition is pressed twice before any frame.
    testWidgets('twice in one screen turn: «Далі» on the warning lands on the '
        'confirmation and creates nothing', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'подвійний');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await settle(tester);
      await tester.tap(forward('warn'));
      await tester.tap(forward('warn'), warnIfMissed: false);
      await tester.pump();
      expect(
        repository.creates,
        isEmpty,
        reason: 'the confirmation was skipped without being shown',
      );
      expect(find.byKey(const Key('burn_confirm_question')), findsOneWidget);
    });

    testWidgets('twice in one screen turn: «Далі» on «Згорає» lands on the '
        'warning, not past it', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'подвійний');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.tap(forward('choose'), warnIfMissed: false);
      await tester.pump();
      expect(
        find.byKey(const Key('burn_warning_0')),
        findsOneWidget,
        reason: 'the warning was skipped without being shown',
      );
      expect(repository.creates, isEmpty);
    });

    testWidgets('a double tap across a rebuilt frame: «Далі» on «Згорає» '
        'lands on the warning, not past it', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'подвійний кадр');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        forward('warn'),
        findsOneWidget,
        reason: 'the frame between the taps must already show the warning',
      );
      await tester.tap(forward('warn'));
      await tester.pump();
      expect(
        find.byKey(const Key('burn_warning_0')),
        findsOneWidget,
        reason: 'the warning was passed before anyone could read it',
      );
      expect(find.byKey(const Key('burn_confirm_question')), findsNothing);
      expect(repository.creates, isEmpty);
    });

    testWidgets('a double tap across a rebuilt frame: «Далі» on the warning '
        'lands on the confirmation and creates nothing', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'подвійний кадр');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await settle(tester);
      await tester.tap(forward('warn'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        forward('confirm'),
        findsOneWidget,
        reason: 'the frame between the taps must already show «Створити»',
      );
      await tester.tap(forward('confirm'));
      await tester.pump();
      await tester.pump();
      expect(
        repository.creates,
        isEmpty,
        reason: 'the confirmation was passed before anyone could read it',
      );
      expect(find.byKey(const Key('burn_confirm_question')), findsOneWidget);
    });

    testWidgets('a deliberate tap after the settle still moves on', (
      tester,
    ) async {
      await pumpShell(tester);
      await longPressWith(tester, 'повільно');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await settle(tester);
      await tester.tap(forward('warn'));
      await settle(tester);
      expect(find.byKey(const Key('burn_confirm_question')), findsOneWidget);
      await tester.tap(forward('confirm'));
      await tester.pump();
      await tester.pump();
      expect(repository.creates, <(String, SpaceClass)>[
        ('повільно', SpaceClass.burn),
      ]);
    });

    testWidgets('twice in one screen turn: an option tapped twice stays '
        'selected', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'опція');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      expect(selected(tester, 'class_burn'), isTrue);
      expect(repository.creates, isEmpty);
    });

    testWidgets('after re-entry: the screen starts over on «Звичайний», and '
        'the second answer uses the second secret', (tester) async {
      await pumpShell(tester);
      await longPressWith(tester, 'перший');
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.pump();
      await back(tester);

      await longPressWith(tester, 'другий');
      expect(find.byType(ClassChoicePage), findsOneWidget);
      expect(
        selected(tester, 'class_ordinary'),
        isTrue,
        reason:
            'a screen that remembered «Згорає» from an abandoned attempt '
            'would put the destructive class one touch from the everyday path',
      );
      expect(find.byKey(const Key('burn_warning_0')), findsNothing);

      await tester.tap(forward('choose'));
      await tester.pump();
      await tester.pump();
      expect(repository.creates, <(String, SpaceClass)>[
        ('другий', SpaceClass.ordinary),
      ]);
    });
  });

  group('accessibility', () {
    /// Every node that advertises a tap, and the ones with no label. The
    /// denominator is returned so that "none mute" cannot mean "looked at
    /// nothing".
    (int, List<String>) pressables(WidgetTester tester) {
      final root = tester.binding.rootPipelineOwner;
      SemanticsNode? node;
      void visit(PipelineOwner owner) {
        node ??= owner.semanticsOwner?.rootSemanticsNode;
        owner.visitChildren(visit);
      }

      visit(root);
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

      if (node != null) walk(node!);
      return (all, mute);
    }

    testWidgets('on every step each tappable node carries its own label '
        '', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpShell(tester);
      await longPressWith(tester, 'мітки');

      var (all, mute) = pressables(tester);
      expect(all, 3, reason: 'two options and «Далі»');
      expect(mute, isEmpty);

      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.pump();
      (all, mute) = pressables(tester);
      expect(all, 1, reason: '«Далі» only');
      expect(mute, isEmpty);

      await settle(tester);
      await tester.tap(forward('warn'));
      await tester.pump();
      expect(forward('confirm'), findsOneWidget);
      (all, mute) = pressables(tester);
      expect(all, 1, reason: '«Створити» only');
      expect(mute, isEmpty);
      handle.dispose();
    });

    testWidgets('the warning does not overflow at textScaler 2.0 on a narrow '
        'surface', (tester) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await pumpShell(tester);
      await longPressWith(tester, 'крупно');
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const Key('class_burn')));
      await tester.pump();
      await tester.tap(forward('choose'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await settle(tester);
      await tester.tap(forward('warn'));
      await tester.pump();
      expect(forward('confirm'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
