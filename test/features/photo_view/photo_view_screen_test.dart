/// The photo viewer has no failure copy at all, so its identical render is
/// leaving — the screen resolves to the record list and shows nothing on the
/// way.
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/features/photo_view/domain/repositories/photo_view_repository.dart';
import 'package:chaff/features/photo_view/presentation/cubit/photo_view_cubit.dart';
import 'package:chaff/features/photo_view/presentation/pages/photo_view_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

import '../../support/jpeg_segments.dart';

class _Photos implements PhotoViewRepository {
  _Photos({this.bytes, this.fails = false});

  final Uint8List? bytes;
  final bool fails;

  @override
  Future<Either<Failure, Uint8List>> open(RecordRef ref) async =>
      fails || bytes == null ? const Left(failure) : Right(bytes!);
}

RecordRef _ref(String s) => RecordRef(Uint8List.fromList(s.codeUnits));

Widget _appWith(PhotoViewCubit cubit, {VoidCallback? onLeft}) => MaterialApp(
  locale: const Locale('uk'),
  localizationsDelegates: const <LocalizationsDelegate<Object>>[
    L10n.delegate,
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  supportedLocales: L10n.supportedLocales,
  home: BlocProvider<PhotoViewCubit>.value(
    value: cubit,
    child: PhotoViewPage(onLeft: onLeft ?? () {}),
  ),
);

void main() {
  group('Screen 8 renders the identical nothing on every failure', () {
    /// What "the identical nothing" is, as one list, so a control that grows on
    /// a failure path turns every case in this group red at once.
    void expectNothing(WidgetTester tester) {
      expect(find.byKey(const Key('photo_view')), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(find.byType(InteractiveViewer), findsNothing);
      // No readable character anywhere: there is one failure string in the
      // application and it belongs to the unlock screen.
      expect(find.byWidgetPredicate((w) => w is Text), findsNothing);
    }

    testWidgets('a photograph that will not open leaves the screen', (
      tester,
    ) async {
      var left = 0;
      final cubit = PhotoViewCubit(photos: _Photos(fails: true));
      addTearDown(cubit.close);
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await cubit.load(_ref('gone'));
      await tester.pumpAndSettle();

      expectNothing(tester);
      expect(left, 1);
    });

    testWidgets('bytes that are not a picture leave it the same way', (
      tester,
    ) async {
      // The fifth cause. `readObject` establishes that every block decrypted,
      // that each was an `EXTENT` and that the object is as long as its record
      // says — none of which is a claim that the bytes are a picture.
      var left = 0;
      final cubit = PhotoViewCubit(
        photos: _Photos(bytes: Uint8List.fromList(<int>[1, 2, 3, 4, 5])),
      );
      addTearDown(cubit.close);
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await cubit.load(_ref('junk'));

      // The decoder runs off the fake clock, so the error arrives through real
      // asynchrony rather than through `pump`'s.
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      expectNothing(tester);
      expect(left, 1);
    });

    testWidgets('leaving by the back gesture goes the same way', (
      tester,
    ) async {
      var left = 0;
      final cubit = PhotoViewCubit(photos: _Photos(bytes: cleanJpeg));
      addTearDown(cubit.close);
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await cubit.load(_ref('photo'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('photo_view')), findsOneWidget);

      cubit.leave();
      // Two frames, not one: `emit` is synchronous but flutter_bloc delivers it
      // to the widget through a stream, so the rebuild lands on the frame after
      // the microtask.
      await tester.pumpAndSettle();

      expectNothing(tester);
      expect(left, 1);
    });

    testWidgets('a failure resolving before the widget subscribes still '
        'leaves', (tester) async {
      // The Cubit can reach its terminal state before `BlocListener` attaches —
      // a record that is not there resolves immediately — and a listener is
      // only told about states emitted after it attaches.
      var left = 0;
      final cubit = PhotoViewCubit(photos: _Photos(fails: true));
      addTearDown(cubit.close);
      await cubit.load(_ref('gone'));

      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await tester.pumpAndSettle();

      expectNothing(tester);
      expect(left, 1);
    });

    testWidgets('the callback fires once however many states arrive', (
      tester,
    ) async {
      var left = 0;
      final cubit = PhotoViewCubit(photos: _Photos(fails: true));
      addTearDown(cubit.close);
      await tester.pumpWidget(_appWith(cubit, onLeft: () => left++));
      await cubit.load(_ref('gone'));
      await tester.pumpAndSettle();
      cubit.leave();
      await tester.pumpAndSettle();
      cubit.decodeFailed();
      await tester.pumpAndSettle();

      expect(left, 1);
    });
  });

  group('what the screen is when it works', () {
    Future<void> pumpPhoto(WidgetTester tester, PhotoViewCubit cubit) async {
      await tester.pumpWidget(_appWith(cubit));
      await cubit.load(_ref('photo'));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
    }

    testWidgets('a photograph is zoomable and pannable', (tester) async {
      final cubit = PhotoViewCubit(photos: _Photos(bytes: cleanJpeg));
      addTearDown(cubit.close);
      await pumpPhoto(tester, cubit);

      // Zoom is the feature, not decoration: a photographed document shown
      // fit-to-screen is unreadable, which is what the capture exists for.
      final viewer = tester.widget<InteractiveViewer>(
        find.byKey(const Key('photo_view')),
      );
      expect(viewer.maxScale, greaterThan(1));
      expect(
        viewer.minScale,
        1,
        reason:
            'zooming out past the frame loses the picture off-screen, and '
            'there is no control here to bring it back',
      );
    });

    testWidgets('and there is nothing else on it', (tester) async {
      final cubit = PhotoViewCubit(photos: _Photos(bytes: cleanJpeg));
      addTearDown(cubit.close);
      await pumpPhoto(tester, cubit);

      expect(find.byType(AppBar), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byType(IconButton), findsNothing);
      expect(find.byWidgetPredicate((w) => w is Text), findsNothing);
    });

    testWidgets('the image is announced, and says only what the row says', (
      tester,
    ) async {
      // An unlabelled image is announced as nothing at all.
      final handle = tester.ensureSemantics();
      final cubit = PhotoViewCubit(photos: _Photos(bytes: cleanJpeg));
      addTearDown(cubit.close);
      await pumpPhoto(tester, cubit);

      expect(find.bySemanticsLabel('ФОТО'), findsOneWidget);
      handle.dispose();
    });
  });
}
