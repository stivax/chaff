/// The interface follows the phone's language.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:chaff/app.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/quick_exit.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart' show Key;
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';

class _Refusing implements SpaceRepository {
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

void main() {
  Future<void> start(WidgetTester tester, List<Locale> phone) async {
    tester.platformDispatcher.localesTestValue = phone;
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    final repository = _Refusing();
    final locator = GetIt.asNewInstance()
      ..registerFactory<UnlockCubit>(
        () => UnlockCubit(
          openSpace: OpenSpaceUseCase(repository),
          createSpace: CreateSpaceUseCase(repository),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      )
      ..registerSingleton<QuickExit>(QuickExit());
    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pump();
  }

  String shown(WidgetTester tester) =>
      L10n.of(tester.element(find.byType(UnlockPage)))!.localeName;

  const cases = <(String, List<Locale>, String)>[
    ('Ukrainian', [Locale('uk', 'UA')], 'uk'),
    ('English', [Locale('en', 'US')], 'en'),
    ('a language Chaff does not have', [Locale('pl', 'PL')], 'en'),
    ('Russian alone', [Locale('ru', 'UA')], 'en'),
    (
      'Russian first, Ukrainian second',
      [Locale('ru', 'UA'), Locale('uk', 'UA')],
      'uk',
    ),
    (
      'English first, Ukrainian second',
      [Locale('en', 'US'), Locale('uk', 'UA')],
      'en',
    ),
  ];
  for (final (phone, locales, expected) in cases) {
    testWidgets('$phone → $expected', (tester) async {
      await start(tester, locales);
      expect(shown(tester), expected);
    });
  }

  testWidgets('a language changed while the app runs is followed, and the '
      'screen is not rebuilt from nothing', (tester) async {
    await start(tester, const <Locale>[Locale('uk', 'UA')]);
    await tester.enterText(find.byKey(const Key('secret_field')), 'typed');
    expect(shown(tester), 'uk', reason: 'the premise');

    tester.platformDispatcher.localesTestValue = const <Locale>[
      Locale('en', 'US'),
    ];
    await tester.pumpAndSettle();

    expect(shown(tester), 'en');
    expect(find.text('typed', skipOffstage: false), findsOneWidget);
  });

  test('both translations have the same keys and placeholders', () {
    // `flutter gen-l10n` fills a missing key with the template's text and only
    // warns, so a Ukrainian sentence would ship inside the English interface.
    Map<String, List<String>> read(String language) {
      final arb =
          jsonDecode(File('lib/l10n/app_$language.arb').readAsStringSync())
              as Map<String, dynamic>;
      return <String, List<String>>{
        for (final MapEntry(:key, :value) in arb.entries)
          if (!key.startsWith('@'))
            key: <String>[
              for (final m in RegExp(r'\{(\w+)').allMatches(value as String))
                m.group(1)!,
            ]..sort(),
      };
    }

    final uk = read('uk');
    expect(uk, isNotEmpty);
    expect(read('en'), uk);
  });

  test('the English text holds no Ukrainian', () {
    final arb =
        jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
            as Map<String, dynamic>;
    for (final MapEntry(:key, :value) in arb.entries) {
      if (key.startsWith('@')) continue;
      expect(value, isNot(matches(RegExp('[\u0400-\u04FF]'))), reason: key);
    }
  });

  test('Android offers exactly the languages the app has', () {
    final config = File(
      'android/app/src/main/res/xml/locales_config.xml',
    ).readAsStringSync();
    final offered = RegExp(
      'android:name="([^"]+)"',
    ).allMatches(config).map((m) => m.group(1)).toSet();
    expect(offered, L10n.supportedLocales.map((l) => l.languageCode).toSet());
    expect(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      contains('android:localeConfig="@xml/locales_config"'),
    );
  });
}
