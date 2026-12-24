/// What is verified here is convergence, not zeroing. That the bytes are
/// actually scrubbed is `core`'s property and is asserted in the keys suite
/// against `sodium_memzero`.
@TestOn('vm')
library;

import 'dart:io';

import 'package:chaff/core/failure.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/cubit/space_state.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

/// Counts teardowns. Stands in for the keys, which live in `core`.
class _CountingRepository implements SpaceRepository {
  int closed = 0;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Right(SpaceSessionHandle());

  int commits = 0;

  @override
  Future<void> closeSpace({bool commit = true}) async {
    closed++;
    commits += commit ? 1 : 0;
  }
}

class _EmptyRecords implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      const Right(<SpaceRecord>[]);
}

void main() {
  late _CountingRepository repository;
  late SpaceCubit cubit;

  setUp(() {
    repository = _CountingRepository();
    cubit = SpaceCubit(
      records: _EmptyRecords(),
      closeSpace: CloseSpaceUseCase(repository),
    );
  });

  test('ordinary navigation: close() tears the space down', () async {
    await cubit.close();
    expect(repository.closed, greaterThanOrEqualTo(1));
  });

  test('onPause: leave() commits, then tears the space down', () async {
    await cubit.leave();
    expect(repository.closed, 1);
    expect(cubit.state, isA<SpaceClosed>());
    expect(repository.commits, 1);
  });

  test('a close asked not to commit does not commit — a branch dormant '
      'since the exit gesture was removed', () async {
    // The parameter is kept for the gesture's return, so its contract is
    // asserted on the use case rather than left to whoever brings the gesture
    // back.
    await CloseSpaceUseCase(repository)(commit: false);
    expect(repository.closed, 1);
    expect(repository.commits, 0);
  });

  test('no caller in lib/ asks a close not to commit', () {
    // The test above keeps the dormant branch honest; this one keeps it
    // dormant.
    final callers = <String>[
      for (final f in Directory('lib').listSync(recursive: true))
        if (f is File &&
            f.path.endsWith('.dart') &&
            f.readAsStringSync().contains(RegExp(r'commit:\s*false')))
          f.path,
    ];
    expect(callers, isEmpty);
  });

  test('the three paths can race, and a double teardown is safe', () async {
    // `onPause` fires while the user is already navigating away — two callers,
    // and a teardown that threw on the second would leave the first half done.
    await Future.wait(<Future<void>>[
      cubit.leave(),
      cubit.leave(),
      cubit.close(),
    ]);
    expect(repository.closed, greaterThanOrEqualTo(2));
  });

  test('a load that returns after close() emits nothing', () async {
    final slow = SpaceCubit(
      records: _SlowRecords(),
      closeSpace: CloseSpaceUseCase(repository),
    );
    final states = <SpaceState>[];
    final sub = slow.stream.listen(states.add);
    final loading = slow.load();
    await slow.close();
    await loading;
    await sub.cancel();
    expect(
      states.whereType<SpaceLoaded>(),
      isEmpty,
      reason:
          'a Cubit closed by onPause has already zeroed its keys, so an '
          'emit afterwards is code running against a dead handle',
    );
  });

  testWidgets('leaving Screen 2 calls back exactly once', (tester) async {
    var left = 0;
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
            onLeft: () => left++,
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
    await cubit.leave();
    await tester.pump();
    expect(left, 1);
    expect(repository.closed, 1);
  });
}

class _SlowRecords implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return const Right(<SpaceRecord>[]);
  }
}
