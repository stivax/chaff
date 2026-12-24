/// `imageCache` after the photo viewer.
@TestOn('vm')
library;

import 'dart:async';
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
import 'package:chaff/features/photo_view/presentation/cubit/photo_view_state.dart';
import 'package:chaff/features/photo_view/presentation/pages/photo_view_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';

import '../../support/jpeg_segments.dart';

class _Repository implements SpaceRepository {
  int closed = 0;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      const Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => const Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async {
    closed++;
  }
}

/// One photograph, so the record list has a row to tap.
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

/// Real JPEG bytes, so a real decode puts a real bitmap in the real cache.
class _Photos implements PhotoViewRepository {
  /// When set, the read waits on it — a decryption still in flight.
  Completer<void>? gate;

  @override
  Future<Either<Failure, Uint8List>> open(RecordRef ref) async {
    await gate?.future;
    return Right(cleanJpeg);
  }
}

void main() {
  late _Repository repository;
  late GetIt locator;
  late _Photos photos;

  setUp(() {
    repository = _Repository();
    photos = _Photos();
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
        records: _OnePhoto(),
        closeSpace: CloseSpaceUseCase(repository),
      ),
    );
    locator.registerFactory<PhotoViewCubit>(
      () => PhotoViewCubit(photos: photos),
    );
    imageCache
      ..clear()
      ..clearLiveImages();
  });

  Future<void> intoSpace(WidgetTester tester) async {
    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pump();
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpacePage), findsOneWidget);
  }

  /// Taps the photograph's row and waits for the decode to land in the cache.
  Future<void> intoViewer(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('record_0')));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoViewPage), findsOneWidget);
    // The decoder is real and runs off the fake clock, so this waits in real
    // time — and waits on the decoder's own counter rather than on a constant.
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 10));
      do {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      } while (imageCache.pendingImageCount > 0 &&
          DateTime.now().isBefore(deadline));
    });
    await tester.pumpAndSettle();
  }

  /// The premise, stated once: the bitmap is really there.
  void expectCached() {
    expect(
      imageCache.currentSize,
      greaterThan(0),
      reason:
          'without this the emptiness assertions below are green on a screen '
          'that decoded nothing, which is the same green as a working clear',
    );
    expect(imageCache.liveImageCount, greaterThan(0));
  }

  /// Zero on all three counters, not "fewer than before".
  void expectEmpty() {
    expect(imageCache.currentSize, 0);
    expect(imageCache.liveImageCount, 0);
    expect(imageCache.currentSizeBytes, 0);
  }

  testWidgets('a photograph on screen is a bitmap in the cache', (
    tester,
  ) async {
    await intoSpace(tester);
    expectEmpty();
    await intoViewer(tester);
    expectCached();
  });

  testWidgets('leaving the viewer empties it', (tester) async {
    await intoSpace(tester);
    await intoViewer(tester);
    expectCached();

    tester.element(find.byType(PhotoViewPage)).read<PhotoViewCubit>().leave();
    await tester.pumpAndSettle();

    expect(find.byType(SpacePage), findsOneWidget);
    expectEmpty();
  });

  testWidgets('`onPause` with the photograph still open empties it', (
    tester,
  ) async {
    // The measurement that is not shared with any other exit. A pause arriving
    // while the picture is on screen is the case the whole clear exists for:
    // the user is holding a phone showing a photographed document and something
    // interrupts.
    await intoSpace(tester);
    await intoViewer(tester);
    expectCached();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pumpAndSettle();
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });

    // The cache is asserted here, before the screen changes, and that ordering
    // is the finding rather than a test detail.
    expect(repository.closed, greaterThanOrEqualTo(1));
    expectEmpty();
    // `_leaveSpace()` now asks for one frame with `scheduleForcedFrame`, which
    // Flutter documents as delivered even when frames would not be, and the
    // test binding honours it: the screen is gone while still `paused`.
    expect(
      find.byType(PhotoViewPage),
      findsNothing,
      reason:
          'the forced frame was not requested, so the old tree waits for a '
          'return that may be hours away',
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.byType(PhotoViewPage), findsNothing);
    expect(find.byType(UnlockPage), findsOneWidget);
    expectEmpty();
  });

  testWidgets('a second viewing decodes again, and leaves nothing again', (
    tester,
  ) async {
    // If the first exit had left the provider or the latch in a state the
    // second could not use, the second `expectCached` is what says so.
    await intoSpace(tester);

    for (var pass = 1; pass <= 2; pass++) {
      await intoViewer(tester);
      expectCached();
      tester.element(find.byType(PhotoViewPage)).read<PhotoViewCubit>().leave();
      await tester.pumpAndSettle();
      expect(find.byType(SpacePage), findsOneWidget, reason: 'pass $pass');
      expectEmpty();
    }
  });

  /// `inactive`, `hidden`, `paused` with no frame between them.
  void pauseWithNoFrame(WidgetTester tester) {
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

  testWidgets('a pause with no frame after it takes the bytes out of the '
      'Cubit at once', (tester) async {
    await intoSpace(tester);
    await intoViewer(tester);
    final cubit = tester
        .element(find.byType(PhotoViewPage))
        .read<PhotoViewCubit>();
    expect(cubit.state, isA<PhotoViewReady>(), reason: 'the premise');

    pauseWithNoFrame(tester);

    // No pump: the old tree is still built, and that is the point.
    expect(find.byType(PhotoViewPage), findsOneWidget);
    expect(
      cubit.isClosed,
      isTrue,
      reason:
          'a `create:` provider closed it on the next frame, and a pause '
          'that reaches `paused` has none',
    );
    expect(cubit.state, isNot(isA<PhotoViewReady>()));
  });

  testWidgets('a read still decrypting when the space closes never lands '
      '', (tester) async {
    await intoSpace(tester);
    photos.gate = Completer<void>();
    await tester.tap(find.byKey(const Key('record_0')));
    await tester.pump();
    final cubit = tester
        .element(find.byType(PhotoViewPage))
        .read<PhotoViewCubit>();
    expect(cubit.state, isA<PhotoViewLoading>(), reason: 'the premise');

    pauseWithNoFrame(tester);
    photos.gate!.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(
      cubit.state,
      isNot(isA<PhotoViewReady>()),
      reason:
          'the decryption finished after the exit and put the photograph '
          'into a Cubit nobody had closed yet',
    );
  });
}
