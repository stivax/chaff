/// What the record list's row says — all three kinds, named and unnamed.
@TestOn('vm')
library;

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'dart:typed_data';

class _Records implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  _Records(this._records);

  final List<SpaceRecord> _records;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async => Right(_records);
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

RecordRef _ref(String s) => RecordRef(Uint8List.fromList(s.codeUnits));

SpaceRecord _record(
  RecordKind kind, {
  String preview = '',
  String name = '',
  Duration? duration,
  DateTime? createdAt,
}) => SpaceRecord(
  ref: _ref('id'),
  kind: kind,
  createdAt: createdAt ?? DateTime.fromMillisecondsSinceEpoch(0),
  preview: preview,
  name: name,
  duration: duration,
);

/// Pumps the record list holding exactly [record].
Future<void> _pumpRow(
  WidgetTester tester,
  SpaceRecord record, {
  TextScaler scaler = TextScaler.noScaling,
  Size? surface,
}) async {
  if (surface != null) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = surface;
    addTearDown(tester.view.reset);
  }
  final cubit = SpaceCubit(
    records: _Records(<SpaceRecord>[record]),
    closeSpace: CloseSpaceUseCase(_NoTeardown()),
  );
  addTearDown(cubit.close);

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
      builder: (context, widget) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: scaler),
        child: widget!,
      ),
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
  await tester.pumpAndSettle();
}

/// The rendered text of the first row's label.
Future<String> _labelOf(WidgetTester tester, SpaceRecord record) async {
  await _pumpRow(tester, record);
  final label = tester.widget<Text>(find.byKey(const Key('record_label_0')));
  return label.data ?? '';
}

void main() {
  group('the default label, per kind', () {
    testWidgets('a note shows its first line', (tester) async {
      expect(
        await _labelOf(
          tester,
          _record(RecordKind.note, preview: 'перший рядок'),
        ),
        'перший рядок',
      );
    });

    testWidgets('a recording shows its duration', (tester) async {
      expect(
        await _labelOf(
          tester,
          _record(
            RecordKind.audio,
            duration: const Duration(minutes: 2, seconds: 7),
          ),
        ),
        '2:07',
      );
    });

    testWidgets('a photograph shows ФОТО, and once said nothing', (
      tester,
    ) async {
      final label = await _labelOf(tester, _record(RecordKind.photo));
      expect(label, 'ФОТО');
      expect(label, isNot(''));
    });
  });

  group('a name replaces the default label, never sits beside it', () {
    testWidgets('on a note, the first line is gone', (tester) async {
      final label = await _labelOf(
        tester,
        _record(RecordKind.note, preview: 'перший рядок', name: 'схема'),
      );
      expect(label, 'схема');
      expect(label.contains('перший рядок'), isFalse);
    });

    testWidgets('on a recording, the name takes the label and the duration '
        'moves beside it', (tester) async {
      // The one exception, asked for from the device.
      final label = await _labelOf(
        tester,
        _record(
          RecordKind.audio,
          duration: const Duration(minutes: 2, seconds: 7),
          name: 'радіоперехоплення',
        ),
      );
      expect(label, 'радіоперехоплення');
      expect(
        find.byKey(const Key('record_duration_0')),
        findsOneWidget,
        reason:
            'a named recording lost its duration — the row now says only '
            'what the user typed, and nothing says how long it is',
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('record_duration_0'))).data,
        contains('2:07'),
      );
    });

    testWidgets('on a photograph, ФОТО is gone', (tester) async {
      final label = await _labelOf(
        tester,
        _record(RecordKind.photo, name: 'схема блокпоста'),
      );
      expect(label, 'схема блокпоста');
      expect(label.contains('ФОТО'), isFalse);
    });
  });

  group('an audio row always shows its duration, exactly once', () {
    testWidgets('unnamed: the duration is the label, and is not repeated', (
      tester,
    ) async {
      await _pumpRow(
        tester,
        _record(
          RecordKind.audio,
          duration: const Duration(minutes: 2, seconds: 7),
        ),
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('record_label_0'))).data,
        '2:07',
      );
      expect(
        find.byKey(const Key('record_duration_0')),
        findsNothing,
        reason: 'the duration is printed twice on an unnamed recording',
      );
    });

    testWidgets('the exception is audio only — a named note and a named '
        'photograph carry no duration', (tester) async {
      for (final kind in <RecordKind>[RecordKind.note, RecordKind.photo]) {
        await _pumpRow(
          tester,
          _record(kind, preview: 'перший рядок', name: 'схема'),
        );
        expect(
          find.byKey(const Key('record_duration_0')),
          findsNothing,
          reason: '$kind grew a duration it has no business having',
        );
        expect(
          tester.widget<Text>(find.byKey(const Key('record_label_0'))).data,
          'схема',
        );
      }
    });

    testWidgets('a name long enough to ellipsize does not eat the duration', (
      tester,
    ) async {
      // The label is `maxLines: 1, overflow: ellipsis`; a 32-character name is
      // within the 64-byte cap and wider than the row, so a single `Text` would
      // end in `…` with the duration inside it.
      await _pumpRow(
        tester,
        _record(
          RecordKind.audio,
          duration: const Duration(minutes: 2, seconds: 7),
          name: 'я' * 32,
        ),
      );
      final duration = find.byKey(const Key('record_duration_0'));
      expect(duration, findsOneWidget);
      expect(tester.getSize(duration).width, greaterThan(0));
      expect(
        tester.getTopRight(duration).dx,
        lessThanOrEqualTo(tester.getSize(find.byType(Scaffold)).width),
        reason:
            'the duration was pushed off the edge of the row, which is the '
            'same as losing it',
      );
    });
  });

  testWidgets('an empty name is the unnamed state, not an empty row', (
    tester,
  ) async {
    expect(await _labelOf(tester, _record(RecordKind.photo, name: '')), 'ФОТО');
  });

  group('the trailing time learns the calendar', () {
    // The arithmetic first, against fixed clocks — the calendar boundary is a
    // property of dates, and only a test that owns `now` can hold the 00:01
    // edge still long enough to ask it anything.
    test(
      'the record\'s own day is the time alone, however late in the day',
      () {
        expect(
          recordTrailing(
            DateTime(2026, 9, 13, 0, 30),
            DateTime(2026, 9, 13, 23, 30),
            'вчора',
          ),
          '00:30',
          reason:
              '23 hours old and still today — the boundary is the '
              'calendar day, not a 24-hour bucket',
        );
      },
    );

    test('the previous calendar day is the word and the time, at 00:01, for '
        'a record from 23:59', () {
      expect(
        recordTrailing(
          DateTime(2026, 9, 12, 23, 59),
          DateTime(2026, 9, 13, 0, 1),
          'вчора',
        ),
        'вчора 23:59',
        reason: 'two minutes old and already «вчора» — the day turned',
      );
    });

    test('older is the full date and the time', () {
      expect(
        recordTrailing(
          DateTime(2026, 9, 5, 11, 47),
          DateTime(2026, 9, 13, 12, 0),
          'вчора',
        ),
        '05.09.2026 11:47',
      );
    });

    test('month and year boundaries are yesterday, not older', () {
      expect(
        recordTrailing(
          DateTime(2026, 8, 31, 22, 0),
          DateTime(2026, 9, 1, 6, 0),
          'вчора',
        ),
        'вчора 22:00',
      );
      expect(
        recordTrailing(
          DateTime(2025, 12, 31, 22, 0),
          DateTime(2026, 1, 1, 6, 0),
          'вчора',
        ),
        'вчора 22:00',
      );
    });

    // The dates are built from the real clock so the calendar state is
    // whichever one the test names, on any run day.
    testWidgets('a yesterday record renders the ARB word beside the time', (
      tester,
    ) async {
      final l10n = await L10n.delegate.load(const Locale('uk'));
      final now = DateTime.now();
      await _pumpRow(
        tester,
        _record(
          RecordKind.audio,
          duration: const Duration(minutes: 11, seconds: 47),
          createdAt: DateTime(now.year, now.month, now.day - 1, 11, 47),
        ),
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('record_time_0'))).data,
        '${l10n.recordYesterday} 11:47',
        reason:
            'the word is the ARB source\'s — a literal here would keep '
            'passing while the ARB and the row said different things',
      );
    });

    testWidgets('an older record renders the full date beside the time', (
      tester,
    ) async {
      final now = DateTime.now();
      await _pumpRow(
        tester,
        _record(
          RecordKind.photo,
          createdAt: DateTime(now.year, now.month, now.day - 40, 5, 9),
        ),
      );
      final rendered = tester
          .widget<Text>(find.byKey(const Key('record_time_0')))
          .data!;
      // The exact date is the fixture\'s own arithmetic rather than a literal,
      // so the case cannot rot as the calendar moves — what is pinned is the
      // shape: sixteen characters, dots, then the time.
      final created = DateTime(now.year, now.month, now.day - 40, 5, 9);
      final d = created.day.toString().padLeft(2, '0');
      final m = created.month.toString().padLeft(2, '0');
      expect(rendered, '$d.$m.${created.year} 05:09');
      expect(
        RegExp(r'^\d{2}\.\d{2}\.\d{4} \d{2}:\d{2}$').hasMatch(rendered),
        isTrue,
      );
    });

    testWidgets('a today record renders the time alone', (tester) async {
      final now = DateTime.now();
      await _pumpRow(
        tester,
        _record(
          RecordKind.note,
          createdAt: DateTime(now.year, now.month, now.day, 10, 5),
        ),
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('record_time_0'))).data,
        '10:05',
      );
    });

    testWidgets('the platform label carries the same string the eye sees', (
      tester,
    ) async {
      // The lock walks the row's semantics subtree and collects every label,
      // because whether the merge happens at the row node or at the bridge is
      // the platform's business; the string arriving intact is this screen's.
      final handle = tester.ensureSemantics();
      final l10n = await L10n.delegate.load(const Locale('uk'));
      final now = DateTime.now();
      await _pumpRow(
        tester,
        _record(
          RecordKind.audio,
          name: 'розмова біля блокпоста',
          duration: const Duration(minutes: 11, seconds: 47),
          createdAt: DateTime(now.year, now.month, now.day - 1, 11, 52),
        ),
      );

      final read = <String>[];
      void visit(SemanticsNode node) {
        final label = node.getSemanticsData().label;
        if (label.trim().isNotEmpty) read.add(label);
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(tester.getSemantics(find.byKey(const Key('record_0'))));
      final flat = read.join('\n');
      expect(flat, contains('розмова біля блокпоста'));
      expect(flat, contains('· 11:47'));
      expect(flat, contains('${l10n.recordYesterday} 11:52'));
      handle.dispose();
    });
  });

  group('the row wraps to two lines only when it must', () {
    final namedAudio = () {
      final now = DateTime.now();
      return _record(
        RecordKind.audio,
        name: 'розмова біля блокпоста',
        duration: const Duration(minutes: 11, seconds: 47),
        createdAt: DateTime(now.year, now.month, now.day - 40, 11, 47),
      );
    }();

    testWidgets('at ordinary scale everything stays on one line', (
      tester,
    ) async {
      await _pumpRow(tester, namedAudio);
      final label = tester.getCenter(find.byKey(const Key('record_label_0')));
      final time = tester.getCenter(find.byKey(const Key('record_time_0')));
      expect((label.dy - time.dy).abs(), lessThan(0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('at 2.0 on 360 dp the time wraps and the name keeps a '
        'readable line', (tester) async {
      await _pumpRow(
        tester,
        namedAudio,
        scaler: const TextScaler.linear(2.0),
        surface: const Size(360, 640),
      );
      expect(tester.takeException(), isNull, reason: 'overflowed at 2.0');
      // The fix's floor is the same 64 px the skipped-then-unskipped cases in
      // text_scaling_screens_2_to_5_test.dart assert — the proof and the fix
      // measure the same thing.
      expect(
        tester.getSize(find.byKey(const Key('record_label_0'))).width,
        greaterThan(64),
        reason: 'a name squeezed to nothing is the layout delivering nothing',
      );
      final labelBottom = tester
          .getBottomLeft(find.byKey(const Key('record_label_0')))
          .dy;
      final timeTop = tester
          .getTopLeft(find.byKey(const Key('record_time_0')))
          .dy;
      expect(
        timeTop,
        greaterThan(labelBottom),
        reason: 'the time is expected on its own second line',
      );
      expect(
        tester.getSize(find.byKey(const Key('record_duration_0'))).width,
        greaterThan(0),
      );
    });

    testWidgets('wrapping is measured from the row, not from the scale — '
        'a today photograph stays on one line at 2.0 on 412 dp', (
      tester,
    ) async {
      // The trigger counts the laid-out metadata against the row's width, so a
      // five-character time on a wider surface leaves a readable name and the
      // row keeps its one-line shape — no scale threshold fires early.
      final now = DateTime.now();
      await _pumpRow(
        tester,
        _record(
          RecordKind.photo,
          name: 'схема блокпоста',
          createdAt: DateTime(now.year, now.month, now.day, 11, 47),
        ),
        scaler: const TextScaler.linear(2.0),
        surface: const Size(412, 892),
      );
      final label = tester.getCenter(find.byKey(const Key('record_label_0')));
      final time = tester.getCenter(find.byKey(const Key('record_time_0')));
      expect((label.dy - time.dy).abs(), lessThan(0.5));
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('every kind is tappable now that the photograph opens', (
    tester,
  ) async {
    // A photograph's row was deliberately inert — `onTap: null` rather than a
    // no-op — so that an accessibility service was not told about a control
    // doing nothing.
    for (final kind in RecordKind.values) {
      var opened = 0;
      final cubit = SpaceCubit(
        records: _Records(<SpaceRecord>[_record(kind)]),
        closeSpace: CloseSpaceUseCase(_NoTeardown()),
      );
      addTearDown(cubit.close);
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
              onNote: (_) => opened++,
              onAudio: () {},
              onPhoto: () {},
              onPlay: (_) => opened++,
              onView: (_) => opened++,
              onRename: (_) {},
            ),
          ),
        ),
      );
      await cubit.load();
      await tester.pump();
      await tester.tap(find.byKey(const Key('record_0')));
      await tester.pump();
      expect(opened, 1, reason: '$kind should open exactly one screen');
    }
  });
}
