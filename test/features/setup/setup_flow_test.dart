/// Every `install` cause must render the same failure tree: the causes are
/// named only inside this test (nothing under test can see them), each case
/// tears the tree down between pumps so no case silently reuses the first one's
/// Cubit.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/features/setup/presentation/cubit/setup_cubit.dart';
import 'package:chaff/features/setup/presentation/pages/setup_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

const gib = 1024 * 1024 * 1024;

const _estimates = <int, Duration?>{
  1 * gib: Duration(seconds: 40),
  2 * gib: Duration(minutes: 1, seconds: 30),
  4 * gib: Duration(minutes: 3),
  8 * gib: null,
};

/// Harness for the setup screen with its injected edges. [install] returning
/// false or throwing is every failure cause; nothing under test can tell which.
class _Harness {
  const _Harness({
    this.install,
    this.holdInstalls = const <Completer<void>>[],
    this.locale = const Locale('uk'),
  });

  final Locale locale;

  /// One per held install call, consumed in order; later calls run free.
  final List<Completer<void>> holdInstalls;

  final Future<bool> Function()? install;

  Widget build({TextScaler textScaler = TextScaler.noScaling}) {
    var holdIndex = 0;
    return MaterialApp(
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        L10n.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: L10n.supportedLocales,
      locale: locale,
      home: BlocProvider<SetupCubit>(
        create: (_) => SetupCubit(
          estimates: () async => _estimates,
          install:
              ({
                required int sizeBytes,
                required bool armDestruction,
                required LongPressMode longPress,
                required QuickExitMode quickExit,
              }) async {
                if (holdIndex < holdInstalls.length) {
                  await holdInstalls[holdIndex++].future;
                }
                return install == null ? true : install!();
              },
        )..begin(),
        child: MediaQuery(
          data: MediaQueryData(textScaler: textScaler),
          child: SetupPage(onDone: () {}),
        ),
      ),
    );
  }
}

String _renderedTree(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final element in tester.allElements) {
    final widget = element.widget;
    buffer.write(widget.runtimeType);
    if (widget is Text) buffer.write('("${widget.data}")');
    buffer.write('|');
  }
  return buffer.toString();
}

Future<void> _pumpFresh(
  WidgetTester tester,
  _Harness harness, {
  TextScaler textScaler = TextScaler.noScaling,
}) async {
  // Tear down between cases, or `create:` reuses the first Cubit forever — the
  // documented trap in identical_failure_test.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(harness.build(textScaler: textScaler));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

SetupCubit _cubitOf(WidgetTester tester) =>
    tester.element(find.byType(SetupPage)).read<SetupCubit>();

/// Walks steps 1–3 through their own controls, landing on step 4. Driven
/// through the UI on purpose: a Cubit-driven step advance lags the builder by
/// exactly one pump, which is itself worth knowing about the screen's timing
/// under test conditions.
Future<void> _driveToBegin(WidgetTester tester) async {
  for (var step = 0; step < 2; step++) {
    await tester.tap(find.byKey(const Key('setup_next')));
    await tester.pumpAndSettle();
  }
  expect(
    find.byKey(const Key('setup_begin')),
    findsOneWidget,
    reason: 'the premise: step 4, where the point of no return lives',
  );
}

/// Presses step 4's forward control through the same control a user presses and
/// rides ONE frame — the frame that lands in SetupFilling and STAYS there while
/// every completer handed to the harness still holds.
Future<void> _crossBegin(WidgetTester tester) async {
  // Awaited like every guarded call; the HOLD is what keeps the filling frame
  // pinned past this return, not an un-awaited tap.
  await tester.tap(find.byKey(const Key('setup_begin')));
  await tester.pump();
  expect(
    find.byKey(const Key('setup_filling')),
    findsOneWidget,
    reason: 'the premise: the fill is mid-flight, not already resolved',
  );
}

/// Lets a held install through, then pumps past everything its outcome renders.
/// Safe even on the failure screen, whose retry control never animates: the
/// loop just spends its frames.
Future<void> _settleAfterFill(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byKey(const Key('setup_filling')).evaluate().isEmpty &&
        find.byKey(const Key('setup_retry')).evaluate().isEmpty &&
        find.byKey(const Key('setup_choices')).evaluate().isNotEmpty) {
      break;
    }
  }
}

bool _copyPresent(String heading) => find
    .byWidgetPredicate(
      (Widget w) =>
          w is Text &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('copy_$heading/'),
    )
    .evaluate()
    .isNotEmpty;

void main() {
  testWidgets('every install cause renders one identical tree', (tester) async {
    Future<String> capture(Future<bool> Function() install) async {
      await _pumpFresh(tester, _Harness(install: install));
      await _driveToBegin(tester);
      // No holds: the cause lands in microtasks, so this can settle.
      await tester.tap(find.byKey(const Key('setup_begin')));
      await tester.pumpAndSettle();
      return _renderedTree(tester);
    }

    final trees = <String, String>{};
    trees['a refused target'] = await capture(() async => false);
    trees['a dead Keystore'] = await capture(() async => throw StateError('x'));
    trees['disk full'] = await capture(() async => throw StateError('y'));
    trees['interrupted fill'] = await capture(() async => false);

    expect(
      trees.values.toSet(),
      hasLength(1),
      reason: 'two install causes render differently: ${trees.keys}',
    );

    expect(find.byKey(const Key('setup_failed')), findsOneWidget);
    expect(find.text('Не вдалося'), findsOneWidget);
    expect(find.byKey(const Key('setup_retry')), findsOneWidget);
  });

  testWidgets('retry re-enters the filling state', (tester) async {
    var attempts = 0;
    // Two holds: attempt one and attempt two each wait on their own gate, so
    // both filling frames can be observed before either outcome lands.
    final firstAttempt = Completer<void>();
    final secondAttempt = Completer<void>();
    await _pumpFresh(
      tester,
      _Harness(
        holdInstalls: <Completer<void>>[firstAttempt, secondAttempt],
        install: () async {
          attempts++;
          return attempts >= 2;
        },
      ),
    );
    await _driveToBegin(tester);

    // Attempt one: filling, released, refused.
    await _crossBegin(tester);
    firstAttempt.complete();
    await _settleAfterFill(tester);
    expect(find.byKey(const Key('setup_failed')), findsOneWidget);
    expect(attempts, 1);

    // Retry goes back through filling — the unskippable state — not to the
    // choices, and only its completion changes anything.
    await tester.tap(find.byKey(const Key('setup_retry')));
    await tester.pump();
    expect(
      find.byKey(const Key('setup_filling')),
      findsOneWidget,
      reason: 'retry re-enters the fill; it does not hop back to the choices',
    );
    secondAttempt.complete();
    await _settleAfterFill(tester);
    expect(attempts, 2);
    expect(find.byKey(const Key('setup_failed')), findsNothing);
  });

  testWidgets('two taps in one frame start ONE fill', (tester) async {
    // `emit(SetupFilling())` only takes the button off screen at the NEXT
    // frame, so both taps of a two-finger press land on the live control.
    var starts = 0;
    final gate = Completer<void>();
    await _pumpFresh(
      tester,
      _Harness(
        holdInstalls: <Completer<void>>[gate],
        install: () async {
          starts++;
          return true;
        },
      ),
    );
    await _driveToBegin(tester);

    final begin = find.byKey(const Key('setup_begin'));
    await tester.tap(begin);
    await tester.tap(begin, warnIfMissed: false);
    await tester.pump();

    expect(
      find.byKey(const Key('setup_filling')),
      findsOneWidget,
      reason: 'the premise: still mid-fill when the second tap landed',
    );
    gate.complete();
    await _settleAfterFill(tester);
    expect(
      starts,
      1,
      reason: 'the second tap must not have begun a second fill',
    );
  });

  testWidgets('SetupFilling offers no control at all', (tester) async {
    final gate = Completer<void>();
    await _pumpFresh(tester, _Harness(holdInstalls: <Completer<void>>[gate]));
    await _driveToBegin(tester);
    await _crossBegin(tester);

    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);
    expect(find.byKey(const Key('setup_back')), findsNothing);
    expect(find.byKey(const Key('setup_next')), findsNothing);
    expect(
      find.byKey(const Key('setup_begin')),
      findsNothing,
      reason:
          'the point of no return was passed; nothing on this state may '
          'undo or skip the fill',
    );
    expect(tester.takeException(), isNull);

    // Unwind the fill before the test ends.
    gate.complete();
    await _settleAfterFill(tester);
  });

  for (final (language, title, tap, warning, creation, reset, limit) in [
    (
      'uk',
      'десятої помилки під час входу',
      'звичайним дотиком',
      'Довгі натискання не додають помилок',
      'Створення нового простору залишає лік без змін',
      'Вхід у наявний простір обнуляє лічильник',
      'старі помилки можуть лишитися в ліку',
    ),
    (
      'en',
      'tenth failed sign-in',
      'made with a tap',
      'Long presses do not add to the count',
      'Creating a new space keeps the current count',
      'Opening an existing space resets the count',
      'earlier mistakes can stay on the count',
    ),
  ]) {
    testWidgets('wipe limits are visible in $language', (tester) async {
      await _pumpFresh(tester, _Harness(locale: Locale(language)));
      await tester.tap(find.byKey(const Key('setup_next')));
      await tester.pumpAndSettle();
      for (final phrase in [title, tap, warning, creation, reset, limit]) {
        expect(find.textContaining(phrase), findsOneWidget);
      }
    });
  }

  testWidgets('destruction defaults OFF, both halves of the trade present '
      '', (tester) async {
    await _pumpFresh(tester, const _Harness());
    await tester.tap(find.byKey(const Key('setup_next')));
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(SetupPage));
    final l10n = L10n.of(context)!;

    bool selectedFor(String label) =>
        tester
            .getSemantics(find.text(label))
            .getSemanticsData()
            .flagsCollection
            .isSelected ==
        Tristate.isTrue;

    expect(
      selectedFor(l10n.setupDestroyOff),
      isTrue,
      reason: 'the safe answer starts selected',
    );
    expect(selectedFor(l10n.setupDestroyOn), isFalse);

    expect(
      _copyPresent(l10n.setupDestroyTitle),
      isTrue,
      reason: 'the trade sentence disappeared from step 2',
    );
    // The deferral marker is gone, and its absence is now the assertion.
    expect(
      find.textContaining('наступній версії'),
      findsNothing,
      reason:
          'the mechanism ships; a line saying it does not is now '
          'the untrue one',
    );
    expect(
      find.text(l10n.setupSizeIrreversible),
      findsNothing,
      reason: "step 2 shows its own trade only; steps are sequential",
    );
  });

  group('the whole screen survives textScaler 2.0 — the first such suite', () {
    Future<void> runScaled(
      WidgetTester tester, {
      required TextScaler scaler,
      Size? surface,
      Locale locale = const Locale('uk'),
    }) async {
      if (surface != null) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = surface;
        addTearDown(tester.view.reset);
      }
      await tester.pumpWidget(
        _Harness(locale: locale).build(textScaler: scaler),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const Key('setup_choices')), findsOneWidget);
      expect(
        tester.takeException(),
        isNull,
        reason: 'step 1 overflowed at $scaler',
      );

      final cubit = _cubitOf(tester)
        ..setArmDestruction(true)
        ..next();
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: 'step 2 (destruction trade) overflowed',
      );

      cubit
        ..setLongPress(LongPressMode.longer)
        ..next();
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: 'step 3 (long-press duration) overflowed',
      );

      cubit
        ..setQuickExit(QuickExitMode.single)
        ..next();
      await tester.pumpAndSettle();
      expect(
        tester.takeException(),
        isNull,
        reason: 'step 4 (quick exit + begin) overflowed',
      );
    }

    testWidgets('every choice step at 2.0', (tester) async {
      await runScaled(tester, scaler: TextScaler.linear(2.0));
    });

    testWidgets('and on a narrow 320×600 surface at 2.0', (tester) async {
      await runScaled(
        tester,
        scaler: TextScaler.linear(2.0),
        surface: const Size(320, 600),
      );
    });

    testWidgets('and in English, on both surfaces', (tester) async {
      const en = Locale('en');
      await runScaled(tester, scaler: TextScaler.linear(2.0), locale: en);
      await tester.pumpWidget(const SizedBox());
      await runScaled(
        tester,
        scaler: TextScaler.linear(2.0),
        surface: const Size(320, 600),
        locale: en,
      );
    });

    testWidgets('the failure tree too, narrow at 2.0', (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 640);
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        _Harness(
          install: () async => false,
        ).build(textScaler: TextScaler.linear(2.0)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Driven at Cubit level on purpose: awaiting install directly removes the
      // microtask race a tap would introduce under a doubled font.
      final cubit = _cubitOf(tester);
      for (var i = 0; i < 3; i++) {
        cubit.next();
        await tester.pumpAndSettle();
      }
      await cubit.install();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('setup_failed')), findsOneWidget);
      expect(
        tester.takeException(),
        isNull,
        reason: 'the failure tree overflowed at textScaler 2.0',
      );
    });
  });
}
