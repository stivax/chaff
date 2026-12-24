/// The rename screen — the naming screen.
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/theme/chaff_icons.dart';
import 'package:chaff/features/rename/domain/entities/rename_target.dart';
import 'package:chaff/features/rename/domain/repositories/rename_repository.dart';
import 'package:chaff/features/rename/presentation/cubit/rename_cubit.dart';
import 'package:chaff/features/rename/presentation/pages/rename_page.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _Names implements RenameRepository {
  _Names({
    Map<String, String>? stored,
    this.readFails = false,
    this.renameFails = false,
    this.limit = 64,
    this.kind = RenameKind.photo,
  }) : stored = stored ?? <String, String>{};

  final RenameKind kind;

  final Map<String, String> stored;
  final bool readFails;
  final bool renameFails;
  final int limit;

  final List<({RecordRef ref, String name})> renames =
      <({RecordRef ref, String name})>[];

  @override
  int get maximumNameBytes => limit;

  @override
  Future<Either<Failure, RenameTarget>> read(RecordRef ref) async {
    if (readFails) return const Left(failure);
    return Right(
      RenameTarget(
        kind: kind,
        name: stored[String.fromCharCodes(ref.value)] ?? '',
      ),
    );
  }

  @override
  Future<Either<Failure, void>> rename({
    required RecordRef ref,
    required String name,
  }) async {
    if (renameFails) return const Left(failure);
    renames.add((ref: ref, name: name));
    stored[String.fromCharCodes(ref.value)] = name;
    return const Right(null);
  }
}

RecordRef _ref(String s) => RecordRef(Uint8List.fromList(s.codeUnits));

/// Every string the tree renders, so "the identical nothing" is asserted
/// against what is on the screen rather than against a widget count.
List<String> _visibleText(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((t) => t.data ?? '')
    .where((s) => s.isNotEmpty)
    .toList();

void main() {
  Widget appWith(RenameCubit cubit, {VoidCallback? onLeft}) => MaterialApp(
    locale: const Locale('uk'),
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      L10n.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: L10n.supportedLocales,
    home: BlocProvider<RenameCubit>.value(
      value: cubit,
      child: RenamePage(onLeft: onLeft ?? () {}),
    ),
  );

  Future<RenameCubit> pumped(
    WidgetTester tester, {
    required _Names names,
    required RecordRef open,
    VoidCallback? onLeft,
  }) async {
    final cubit = RenameCubit(names: names);
    await cubit.load(open);
    addTearDown(cubit.close);
    await tester.pumpWidget(appWith(cubit, onLeft: onLeft));
    await tester.pumpAndSettle();
    return cubit;
  }

  group('the field opens on the name the record has now', () {
    testWidgets('an unnamed record opens on an empty field', (tester) async {
      await pumped(tester, names: _Names(), open: _ref('r'));
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rename_field')))
            .controller!
            .text,
        '',
      );
    });

    testWidgets('a named record opens on its name, cursor at the end', (
      tester,
    ) async {
      // The name is what the row that was long-pressed was already showing, so
      // the field shows nobody anything new.
      await pumped(
        tester,
        names: _Names(stored: <String, String>{'r': 'схема'}),
        open: _ref('r'),
      );
      final field = tester.widget<TextField>(
        find.byKey(const Key('rename_field')),
      );
      expect(field.controller!.text, 'схема');
      expect(field.controller!.selection.baseOffset, 'схема'.length);
    });
  });

  group('the 64-byte cap refuses the keystroke, in bytes', () {
    testWidgets('32 Cyrillic letters are accepted and the 33rd is not', (
      tester,
    ) async {
      await pumped(tester, names: _Names(), open: _ref('r'));
      final full = 'я' * 32; // 64 bytes of UTF-8.
      await tester.enterText(find.byKey(const Key('rename_field')), full);
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rename_field')))
            .controller!
            .text,
        full,
      );

      await tester.enterText(find.byKey(const Key('rename_field')), '$fullя');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rename_field')))
            .controller!
            .text,
        full,
        reason:
            'the 33rd Cyrillic letter appeared, so the cap is counting '
            'characters — the name would be refused by the record at save '
            'time, and a failure leaves nothing to explain a lost name with',
      );

      expect(_visibleText(tester), isEmpty);
    });

    testWidgets('the cap is the repository\'s number, not a literal', (
      tester,
    ) async {
      // The screen must read `maximumNameBytes` from below rather than carrying
      // its own 64.
      await pumped(tester, names: _Names(limit: 4), open: _ref('r'));
      await tester.enterText(find.byKey(const Key('rename_field')), 'abcd');
      await tester.pump();
      await tester.enterText(find.byKey(const Key('rename_field')), 'abcde');
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rename_field')))
            .controller!
            .text,
        'abcd',
      );
    });

    testWidgets('the negative control: 64 ASCII characters fit', (
      tester,
    ) async {
      // Without this, the assertion above would also pass for a 32-character
      // limit, which is the wrong cap for every locale but ours.
      await pumped(tester, names: _Names(), open: _ref('r'));
      final ascii = 'a' * 64;
      await tester.enterText(find.byKey(const Key('rename_field')), ascii);
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('rename_field')))
            .controller!
            .text,
        ascii,
      );
    });
  });

  group('the screen is not Screen 1, and that is the point', () {
    // Nothing was added to fix it: the composition moved to the one the screens
    // inside a space use.

    testWidgets('the control sits above the field, not below it', (
      tester,
    ) async {
      await pumped(tester, names: _Names(), open: _ref('r'));
      final control = tester.getTopLeft(
        find.byKey(const Key('rename_confirm')),
      );
      final field = tester.getTopLeft(find.byKey(const Key('rename_field')));
      expect(
        control.dy,
        lessThan(field.dy),
        reason:
            'the control is under the field, which is exactly Screen 1\'s '
            'arrangement — the two screens are a picture of each other again',
      );
    });

    testWidgets('the field runs the width of the screen, not Screen 1\'s 240', (
      tester,
    ) async {
      await pumped(tester, names: _Names(), open: _ref('r'));
      final width = tester.getSize(find.byKey(const Key('rename_field'))).width;
      final screen = tester.getSize(find.byType(Scaffold)).width;
      expect(
        width,
        greaterThan(screen / 2),
        reason:
            'the field is back to a narrow centred box, which is the shape '
            'Screen 1 uses for the secret',
      );
    });

    testWidgets('the glyph beside the field is the record\'s own kind', (
      tester,
    ) async {
      // All three, because a glyph that was right for one kind and wrong for
      // the others would say the wrong thing on two screens out of three.
      const expected = <RenameKind, ChaffGlyph>{
        RenameKind.note: ChaffGlyph.note,
        RenameKind.audio: ChaffGlyph.audio,
        RenameKind.photo: ChaffGlyph.photo,
      };
      for (final entry in expected.entries) {
        await pumped(
          tester,
          names: _Names(kind: entry.key),
          open: _ref('r'),
        );
        expect(
          tester.widget<ChaffIcon>(find.byKey(const Key('rename_kind'))).glyph,
          entry.value,
          reason: '${entry.key} is drawn with the wrong glyph',
        );
      }
    });

    testWidgets('and the glyph is the only thing added — still no copy', (
      tester,
    ) async {
      // No label, no hint, no title, no counter — `_visibleText` reads every
      // string the tree renders.
      await pumped(
        tester,
        names: _Names(stored: <String, String>{'r': 'схема'}),
        open: _ref('r'),
      );
      expect(_visibleText(tester), isEmpty);
    });
  });

  testWidgets('the field refuses autocorrect and suggestions', (tester) async {
    await pumped(tester, names: _Names(), open: _ref('r'));
    final field = tester.widget<TextField>(
      find.byKey(const Key('rename_field')),
    );
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
  });

  group('confirming', () {
    testWidgets('writes the name and leaves', (tester) async {
      final names = _Names();
      var left = 0;
      await pumped(tester, names: names, open: _ref('r'), onLeft: () => left++);
      await tester.enterText(find.byKey(const Key('rename_field')), 'схема');
      await tester.tap(find.byKey(const Key('rename_confirm')));
      await tester.pumpAndSettle();

      expect(names.renames, hasLength(1));
      expect(names.renames.single.name, 'схема');
      expect(left, 1);
    });

    testWidgets('an empty field clears the name, by the same path', (
      tester,
    ) async {
      final names = _Names(stored: <String, String>{'r': 'схема'});
      await pumped(tester, names: names, open: _ref('r'));
      await tester.enterText(find.byKey(const Key('rename_field')), '');
      await tester.tap(find.byKey(const Key('rename_confirm')));
      await tester.pumpAndSettle();

      expect(names.renames, hasLength(1));
      expect(names.renames.single.name, '');
      expect(names.stored['r'], '');
    });

    testWidgets('the control is identical whether the field is empty or not', (
      tester,
    ) async {
      // A control that greys out on an empty field would report that the record
      // has no name to clear.
      await pumped(
        tester,
        names: _Names(stored: <String, String>{'r': 'схема'}),
        open: _ref('r'),
      );
      final named = tester.widget<InkWell>(
        find.byKey(const Key('rename_confirm')),
      );
      expect(named.onTap, isNotNull);

      await tester.enterText(find.byKey(const Key('rename_field')), '');
      await tester.pump();
      final empty = tester.widget<InkWell>(
        find.byKey(const Key('rename_confirm')),
      );
      expect(empty.onTap, isNotNull);
      expect(empty.key, named.key);
    });
  });

  testWidgets('two presses in one turn both name the same record', (
    tester,
  ) async {
    // The control can be tapped twice before the first save resolves — a real
    // thumb does it — and the second tap runs against whatever state the first
    // left in the Cubit.
    final names = _Names();
    await pumped(tester, names: names, open: _ref('r'));
    await tester.enterText(find.byKey(const Key('rename_field')), 'схема');
    // Deliberately no pump between them: the first save is still in flight.
    await tester.tap(
      find.byKey(const Key('rename_confirm')),
      warnIfMissed: false,
    );
    await tester.tap(
      find.byKey(const Key('rename_confirm')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();

    expect(names.renames, hasLength(2));
    expect(
      names.renames.map((r) => r.ref).toSet(),
      <RecordRef>{_ref('r')},
      reason:
          'the second press named a different record, or none — the screen '
          'lost the record it was opened for while it was still on screen',
    );
    expect(names.stored['r'], 'схема');
    expect(find.byKey(const Key('rename_field')), findsNothing);
  });

  testWidgets('the second press names the same record again', (tester) async {
    // A control that changes state has to be pressed twice, and the second
    // press is a different code path: it starts from state the first press left
    // behind.
    final names = _Names();
    await pumped(tester, names: names, open: _ref('r'));
    await tester.enterText(find.byKey(const Key('rename_field')), 'перша');
    await tester.tap(find.byKey(const Key('rename_confirm')));
    await tester.pumpAndSettle();

    await pumped(tester, names: names, open: _ref('r'));
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('rename_field')))
          .controller!
          .text,
      'перша',
    );
    await tester.enterText(find.byKey(const Key('rename_field')), 'друга');
    await tester.tap(find.byKey(const Key('rename_confirm')));
    await tester.pumpAndSettle();

    expect(names.renames, hasLength(2));
    expect(
      names.renames.map((r) => r.ref).toSet(),
      hasLength(1),
      reason:
          'the second press named a different record, so a rename would '
          'duplicate rather than edit',
    );
    expect(names.stored['r'], 'друга');
  });

  group('every failure renders the identical nothing — test kind 4', () {
    testWidgets('a record that cannot be read', (tester) async {
      var left = 0;
      await pumped(
        tester,
        names: _Names(readFails: true),
        open: _ref('r'),
        onLeft: () => left++,
      );
      expect(find.byKey(const Key('rename_field')), findsNothing);
      expect(find.byKey(const Key('rename_confirm')), findsNothing);
      expect(_visibleText(tester), isEmpty);
      expect(left, 1);
    });

    testWidgets('a rename the session refuses', (tester) async {
      var left = 0;
      await pumped(
        tester,
        names: _Names(renameFails: true),
        open: _ref('r'),
        onLeft: () => left++,
      );
      await tester.enterText(find.byKey(const Key('rename_field')), 'схема');
      await tester.tap(find.byKey(const Key('rename_confirm')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('rename_field')),
        findsNothing,
        reason:
            'the screen stayed on the field after a refusal, which is a '
            'failure appearance — the one thing this screen may not have',
      );
      expect(_visibleText(tester), isEmpty);
      expect(left, 1);
    });

    testWidgets('and the two are the same tree', (tester) async {
      // The golden this kind of test asks for: not "each renders something
      // empty" but "both render the same thing".
      await pumped(tester, names: _Names(readFails: true), open: _ref('r'));
      final onRead = tester.allWidgets.map((w) => w.runtimeType).toList();

      final refusing = _Names(renameFails: true);
      await pumped(tester, names: refusing, open: _ref('r'));
      await tester.enterText(find.byKey(const Key('rename_field')), 'схема');
      await tester.tap(find.byKey(const Key('rename_confirm')));
      await tester.pumpAndSettle();
      final onRename = tester.allWidgets.map((w) => w.runtimeType).toList();

      expect(onRename, onRead);
    });
  });

  testWidgets('the back gesture leaves without writing', (tester) async {
    // A name nobody confirmed is not a name. The pause path is the same: the
    // shell tears this screen down and nothing is buffered.
    final names = _Names();
    var left = 0;
    final cubit = await pumped(
      tester,
      names: names,
      open: _ref('r'),
      onLeft: () => left++,
    );
    await tester.enterText(find.byKey(const Key('rename_field')), 'недописана');
    cubit.leave();
    await tester.pumpAndSettle();

    expect(names.renames, isEmpty);
    expect(left, 1);
  });
}
