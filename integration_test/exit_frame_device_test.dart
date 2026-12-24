/// `_leaveSpace()` ends with `SchedulerBinding.scheduleForcedFrame()`, so the
/// old tree — the photo viewer with its decoded JPEG — is torn down now rather
/// than when the user comes back.
@Timeout(Duration(minutes: 30))
library;

import 'dart:typed_data';

import 'package:chaff/app.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/photo_view/domain/repositories/photo_view_repository.dart';
import 'package:chaff/features/photo_view/presentation/cubit/photo_view_cubit.dart';
import 'package:chaff/features/photo_view/presentation/pages/photo_view_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/jpeg_segments.dart';

const int _reps = int.fromEnvironment('DT04_REPS', defaultValue: 10);

class _Repository implements SpaceRepository {
  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async {}
}

class _OnePhoto implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async =>
      Right(<SpaceRecord>[
        SpaceRecord(
          ref: RecordRef(Uint8List.fromList('photo'.codeUnits)),
          kind: RecordKind.photo,
          createdAt: DateTime.fromMillisecondsSinceEpoch(0),
          preview: '',
        ),
      ]);
}

class _Photos implements PhotoViewRepository {
  @override
  Future<Either<Failure, Uint8List>> open(RecordRef ref) async =>
      Right(cleanJpeg);
}

/// Lifecycle states with their times, and the page's mount state at each.
class _Watch with WidgetsBindingObserver {
  _Watch(this.clock);

  final Stopwatch clock;
  final Map<AppLifecycleState, int> at = <AppLifecycleState, int>{};
  bool? mountedAtPaused;
  AppLifecycleState? last;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    at.putIfAbsent(state, () => clock.elapsedMicroseconds);
    last = state;
    if (state == AppLifecycleState.paused) {
      mountedAtPaused = find.byType(PhotoViewPage).evaluate().isNotEmpty;
    }
  }
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('the old tree after a real exit', (tester) async {
    final repository = _Repository();
    final locator = GetIt.asNewInstance()
      ..registerFactory<UnlockCubit>(
        () => UnlockCubit(
          openSpace: OpenSpaceUseCase(repository),
          createSpace: CreateSpaceUseCase(repository),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      )
      ..registerFactory<SpaceCubit>(
        () => SpaceCubit(
          records: _OnePhoto(),
          closeSpace: CloseSpaceUseCase(repository),
        ),
      )
      ..registerFactory<PhotoViewCubit>(
        () => PhotoViewCubit(photos: _Photos()),
      );

    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pumpAndSettle();

    final clock = Stopwatch()..start();
    final frames = <int>[];
    SchedulerBinding.instance.addPersistentFrameCallback(
      (_) => frames.add(clock.elapsedMicroseconds),
    );

    final results = <String>[];
    for (var i = 0; i < _reps; i++) {
      // ── into the photo viewer, with a decoded photograph
      final unlock = find.byType(UnlockPage);
      expect(
        unlock,
        findsOneWidget,
        reason: 'rep $i did not start on Screen 1',
      );
      await tester
          .element(unlock)
          .read<UnlockCubit>()
          .submit(secret: Uint8List(8), intent: UnlockIntent.open);
      await tester.pumpAndSettle();
      expect(find.byType(SpacePage), findsOneWidget);
      await tester.tap(find.byKey(const Key('record_0')));
      await tester.pumpAndSettle();
      for (var w = 0; w < 500 && imageCache.pendingImageCount > 0; w++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await tester.pumpAndSettle();
      expect(find.byType(PhotoViewPage), findsOneWidget);
      expect(imageCache.currentSize, greaterThan(0), reason: 'the premise');

      // ── the exit is the host's; from here nothing is pumped
      final watch = _Watch(clock);
      WidgetsBinding.instance.addObserver(watch);
      // ignore: avoid_print
      print('DT04/READY $i');
      final deadline = clock.elapsed + const Duration(seconds: 90);
      while (watch.at[AppLifecycleState.paused] == null &&
          clock.elapsed < deadline) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(
        watch.at[AppLifecycleState.paused],
        isNotNull,
        reason: 'rep $i: no exit arrived — the host script did not send it',
      );
      final paused = watch.at[AppLifecycleState.paused]!;

      // Poll the mount for two seconds after `paused`, on timers only.
      int? goneAt;
      while (clock.elapsedMicroseconds < paused + 2000000) {
        if (goneAt == null && find.byType(PhotoViewPage).evaluate().isEmpty) {
          goneAt = clock.elapsedMicroseconds;
        }
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final inactive = watch.at[AppLifecycleState.inactive];
      final hidden = watch.at[AppLifecycleState.hidden];
      int rel(int? us) => us == null ? -1 : (us - paused) ~/ 1000;
      final after = frames
          .where((f) => inactive != null && f >= inactive)
          .map(rel)
          .toList();
      final line =
          'DT04/rep i=$i inactive=${rel(inactive)}ms hidden=${rel(hidden)}ms '
          'paused=0ms mountedAtPaused=${watch.mountedAtPaused} '
          'goneAt=${goneAt == null ? 'never' : '${rel(goneAt)}ms'} '
          'framesAfterInactive=$after';
      results.add(line);
      // ignore: avoid_print
      print(line);

      // ── back, for the next repetition
      // ignore: avoid_print
      print('DT04/WAITRESUME $i');
      final back = clock.elapsed + const Duration(minutes: 5);
      while (watch.last != AppLifecycleState.resumed && clock.elapsed < back) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      WidgetsBinding.instance.removeObserver(watch);
      expect(
        watch.last,
        AppLifecycleState.resumed,
        reason: 'rep $i: no return',
      );
      await tester.pumpAndSettle();
    }

    // ignore: avoid_print
    print('DT04/done ${results.length}');
  });
}
