/// A render overflow is a thrown exception in a test binding and silent yellow
/// stripes in a release build.
@TestOn('vm')
library;

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/core/theme/tokens.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _RefusingRepository implements SpaceRepository {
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

Widget _app(TextScaler textScaler, {Locale locale = const Locale('uk')}) {
  final repository = _RefusingRepository();
  return MaterialApp(
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      L10n.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: L10n.supportedLocales,
    locale: locale,
    home: BlocProvider<UnlockCubit>(
      create: (_) => UnlockCubit(
        openSpace: OpenSpaceUseCase(repository),
        createSpace: CreateSpaceUseCase(repository),
        closeSpace: CloseSpaceUseCase(repository),
      ),
      child: MediaQuery(
        data: MediaQueryData(textScaler: textScaler),
        child: UnlockPage(onOpened: () {}),
      ),
    ),
  );
}

void main() {
  /// Sizes chosen for what they represent, not for coverage: the smallest phone
  /// still in the `minSdk = 29` matrix, an ordinary one, and a short landscape
  /// window — the case where vertical space runs out first.
  const surfaces = <String, Size>{
    'small phone': Size(320, 568),
    'ordinary phone': Size(411, 891),
    'short landscape': Size(731, 411),
  };

  /// `1.0` is the control: a failure at every scale including this one would be
  /// a broken harness rather than a scaling defect.
  const scales = <double>[1.0, 1.3, 2.0];

  for (final (locale, surface) in <(Locale, MapEntry<String, Size>)>[
    for (final l in L10n.supportedLocales)
      for (final s in surfaces.entries) (l, s),
  ]) {
    for (final scale in scales) {
      testWidgets('Screen 1 lays out with no overflow at ×$scale on a '
          '${surface.key} in $locale', (tester) async {
        tester.view.physicalSize = surface.value;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_app(TextScaler.linear(scale), locale: locale));
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason:
              'a RenderFlex overflow at ×$scale on a ${surface.key} — '
              'silent yellow stripes in release, and with no telemetry no user '
              'would ever report it',
        );

        // The field and the one control must both still be there: a layout that
        // "fits" by dropping the control off the tree is worse than one that
        // overflows visibly.
        expect(find.byKey(const Key('secret_field')), findsOneWidget);
        expect(find.byKey(const Key('confirm')), findsOneWidget);
      });
    }
  }

  testWidgets('the confirm control keeps a 48 dp target at ×2.0', (
    tester,
  ) async {
    await tester.pumpWidget(_app(const TextScaler.linear(2)));
    await tester.pumpAndSettle();

    final size = tester.getSize(find.byKey(const Key('confirm')));
    expect(
      size.height,
      greaterThanOrEqualTo(ChaffMetrics.minTarget),
      reason:
          'the one control on the one screen a user operates under '
          'pressure must stay reachable with a shaking hand',
    );
    expect(size.width, greaterThanOrEqualTo(ChaffMetrics.minTarget));
  });

  testWidgets('the failure state also survives ×2.0', (tester) async {
    // The failure tree is a different tree, and it is the one a user sees
    // repeatedly under pressure.
    await tester.pumpWidget(_app(const TextScaler.linear(2)));
    await tester.enterText(find.byKey(const Key('secret_field')), 'whatever');
    await tester.tap(find.byKey(const Key('confirm')));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
