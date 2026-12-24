/// The record list's failure render, pinned.
@TestOn('vm')
library;

import 'package:chaff/core/failure.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/cubit/space_state.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _FailingRecords implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      const Left(Failure());
}

/// Satisfies [SpaceCubit]'s constructor; never called in this file.
class _NoTeardown implements SpaceRepository {
  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Left(Failure());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Left(Failure());

  @override
  Future<void> closeSpace({bool commit = true}) async {}
}

Future<SpaceCubit> _pumpFailed(WidgetTester tester) async {
  final cubit = SpaceCubit(
    records: _FailingRecords(),
    closeSpace: CloseSpaceUseCase(_NoTeardown()),
  );
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('uk'),
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        L10n.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: L10n.supportedLocales,
      home: BlocProvider<SpaceCubit>.value(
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
    ),
  );
  await cubit.load();
  await tester.pump();
  return cubit;
}

void main() {
  testWidgets('a failure renders as an empty list — no message, no rows '
      '', (tester) async {
    final cubit = await _pumpFailed(tester);
    addTearDown(cubit.close);
    expect(cubit.state, isA<SpaceFailure>());

    // The list area is exactly one zero-size box: the switch's failure arm.
    final body = find.descendant(
      of: find.descendant(
        of: find.byType(SafeArea),
        matching: find.byType(Expanded),
      ),
      matching: find.byType(SizedBox),
    );
    expect(body, findsOneWidget);
    expect(
      tester.widget<SizedBox>(body),
      isA<SizedBox>()
          .having((w) => w.width, 'width', 0.0)
          .having((w) => w.height, 'height', 0.0),
    );

    // The load-bearing half. "Renders as an empty list" fails loudly the day
    // anyone adds failure copy, a snackbar, or a retry label — anything that
    // reads.
    expect(
      find.byType(Text),
      findsNothing,
      reason:
          'Screen 1 owns the one failure string; a message here would be the '
          'second failure appearance the design forbids',
    );
    expect(find.byKey(const Key('records')), findsNothing);

    // The corner control is there in the failure state too: a the record list
    // without it would distinguish itself.
    expect(find.byKey(const Key('duress_open')), findsOneWidget);

    for (final tag in ['note', 'audio', 'photo']) {
      expect(find.byKey(Key('capture_$tag')), findsOneWidget);
    }
  });
}
