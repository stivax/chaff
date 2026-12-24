@TestOn('vm')
library;

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

/// A repository that fails for one named reason.
class _FailingRepository implements SpaceRepository {
  _FailingRepository(this.cause);

  final String cause;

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

/// A repository whose every method throws — the "an exception escaped `core`"
/// shape, which must also be indistinguishable.
class _ThrowingRepository implements SpaceRepository {
  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      throw StateError('a cause that must not reach the screen');

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async =>
      throw StateError('a different cause that must not reach the screen');

  @override
  Future<void> closeSpace({bool commit = true}) async {}
}

Widget _app(SpaceRepository repository) {
  return MaterialApp(
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      L10n.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: L10n.supportedLocales,
    locale: const Locale('uk'),
    home: BlocProvider<UnlockCubit>(
      create: (_) => UnlockCubit(
        openSpace: OpenSpaceUseCase(repository),
        createSpace: CreateSpaceUseCase(repository),
        closeSpace: CloseSpaceUseCase(repository),
      ),
      child: UnlockPage(onOpened: () {}),
    ),
  );
}

/// A description of the rendered tree, deep enough to catch a difference and
/// shallow enough not to churn on layout.
String _renderedTree(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final element in tester.allElements) {
    final widget = element.widget;
    buffer.write(widget.runtimeType);
    if (widget is Text) buffer.write('("${widget.data}")');
    if (widget is Icon) buffer.write('(${widget.icon?.codePoint})');
    buffer.write('|');
  }
  return buffer.toString();
}

Future<String> _treeAfterFailure(
  WidgetTester tester,
  SpaceRepository repository, {
  required bool longPress,
  SpaceClass spaceClass = SpaceClass.ordinary,
}) async {
  // Tear the tree down between cases, or this test asserts nothing.
  // `pumpWidget` with a structurally identical tree updates the existing
  // elements rather than rebuilding them, so `BlocProvider.create` does not run
  // a second time.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(_app(repository));
  await tester.enterText(find.byKey(const Key('secret_field')), 'whatever');
  if (longPress) {
    await tester.longPress(find.byKey(const Key('confirm')));
    // A long press now parks the secret and asks the class question; the shell
    // shows that screen, and this harness has no shell, so the answer is given
    // to the Cubit directly.
    await tester
        .element(find.byType(UnlockPage))
        .read<UnlockCubit>()
        .choose(spaceClass);
  } else {
    await tester.tap(find.byKey(const Key('confirm')));
  }
  await tester.pumpAndSettle();
  return _renderedTree(tester);
}

void main() {
  const causes = <String>[
    'wrong secret',
    'no such space',
    'corrupt root',
    'exhausted probe chain',
    'container full',
    'unsupported format version',
    'StrongBox unavailable',
    'no container at all',
  ];

  testWidgets('every failure cause renders one identical tree', (tester) async {
    final trees = <String, String>{};
    for (final cause in causes) {
      trees[cause] = await _treeAfterFailure(
        tester,
        _FailingRepository(cause),
        longPress: false,
      );
    }
    trees['an exception escaping core'] = await _treeAfterFailure(
      tester,
      _ThrowingRepository(),
      longPress: false,
    );
    trees['a long press that failed'] = await _treeAfterFailure(
      tester,
      _FailingRepository('wrong secret'),
      longPress: true,
    );
    trees['a burn-class create that failed'] = await _treeAfterFailure(
      tester,
      _FailingRepository('wrong secret'),
      longPress: true,
      spaceClass: SpaceClass.burn,
    );

    expect(
      trees.values.toSet(),
      hasLength(1),
      reason:
          'two failure causes render different widget trees, so the screen '
          'answers a question the container refuses to answer. Differing: '
          '${trees.keys.toList()}',
    );
  });

  testWidgets('the failure tree shows exactly one string, and it is the one '
      'failure key', (tester) async {
    await tester.pumpWidget(_app(_FailingRepository('wrong secret')));
    await tester.enterText(find.byKey(const Key('secret_field')), 'whatever');
    await tester.tap(find.byKey(const Key('confirm')));
    await tester.pumpAndSettle();

    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .where((s) => s != null && s.isNotEmpty)
        .toList();
    expect(
      texts,
      hasLength(1),
      reason:
          'more than one string is on screen after a failure; there is '
          'exactly one failure string in this application and never a second',
    );
    expect(find.byKey(const Key('failure')), findsOneWidget);
  });

  testWidgets('the field is cleared by a failure', (tester) async {
    await tester.pumpWidget(_app(_FailingRepository('wrong secret')));
    await tester.enterText(find.byKey(const Key('secret_field')), 'a secret');
    await tester.tap(find.byKey(const Key('confirm')));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.byKey(const Key('secret_field')),
    );
    expect(
      field.controller?.text,
      isEmpty,
      reason:
          'the passphrase is still in the controller after a failure, so '
          'it survives on the Dart heap for the lifetime of the screen',
    );
  });
}
