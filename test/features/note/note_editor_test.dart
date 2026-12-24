/// The note screen — the editor's own guarantees, in both of its modes.
library;

import 'dart:convert';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/theme/chaff_icons.dart';
import 'package:chaff/core/theme/tokens.dart';
import 'package:chaff/features/note/domain/repositories/note_repository.dart';
import 'package:chaff/features/note/presentation/cubit/note_cubit.dart';
import 'package:chaff/features/note/presentation/cubit/note_state.dart';
import 'package:chaff/features/note/presentation/pages/note_page.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

/// A repository that records what it was asked to do, and can refuse.
class _Notes implements NoteRepository {
  _Notes({
    this.stored = const <String, String>{},
    this.readFails = false,
    this.saveFails = false,
    this.limit = 1000,
  });

  final Map<String, String> stored;
  final bool readFails;
  final bool saveFails;
  final int limit;

  final List<({RecordRef? ref, String text})> saves =
      <({RecordRef? ref, String text})>[];

  int _issued = 0;

  @override
  int get maximumTextBytes => limit;

  @override
  Future<Either<Failure, String>> read(RecordRef ref) async {
    if (readFails) return const Left(failure);
    final key = String.fromCharCodes(ref.value);
    final text = stored[key];
    return text == null ? const Left(failure) : Right(text);
  }

  @override
  Future<Either<Failure, RecordRef>> save({
    required RecordRef? ref,
    required String text,
  }) async {
    saves.add((ref: ref, text: text));
    if (saveFails) return const Left(failure);
    if (ref != null) return Right(ref);
    // A distinct reference per new note, so a test can tell "edited the note it
    // saved" from "created a second one".
    final issued = _issued++;
    return Right(RecordRef(Uint8List.fromList('new$issued'.codeUnits)));
  }

  /// The reference the [n]th save of a new note was given.
  RecordRef issuedRef(int n) =>
      RecordRef(Uint8List.fromList('new$n'.codeUnits));
}

RecordRef refOf(String s) => RecordRef(Uint8List.fromList(s.codeUnits));

void main() {
  Widget appWith(NoteCubit cubit, {VoidCallback? onLeft}) => MaterialApp(
    locale: const Locale('uk'),
    localizationsDelegates: const <LocalizationsDelegate<Object>>[
      L10n.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: L10n.supportedLocales,
    home: BlocProvider<NoteCubit>.value(
      value: cubit,
      child: NotePage(onLeft: onLeft ?? () {}),
    ),
  );

  Future<NoteCubit> pumped(
    WidgetTester tester, {
    required _Notes notes,
    RecordRef? open,
    VoidCallback? onLeft,
  }) async {
    final cubit = NoteCubit(notes: notes);
    await cubit.load(open);
    addTearDown(cubit.close);
    await tester.pumpWidget(appWith(cubit, onLeft: onLeft));
    await tester.pumpAndSettle();
    return cubit;
  }

  group('an existing note opens in view mode, and view attaches no input '
      'connection', () {
    testWidgets('rendered text, no field, no selection, no connection', (
      tester,
    ) async {
      // The instrument: everything the framework would send to the platform's
      // text input is recorded, so "no connection" is a measurement and not an
      // absence of widgets.
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final toPlatform = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.textInput, (call) {
        toPlatform.add(call.method);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.textInput, null);
      });

      await pumped(
        tester,
        notes: _Notes(stored: <String, String>{'a': 'Позиція 4, дві машини'}),
        open: refOf('a'),
      );

      expect(find.text('Позиція 4, дві машини'), findsOneWidget);
      expect(
        find.byKey(const Key('note_view_text')),
        findsOneWidget,
        reason: 'the premise: this is view mode',
      );
      // No field at all, therefore nothing that could attach a connection — and
      // not selectable either: a selection handle leads to the system
      // clipboard, which is cross-application.
      expect(find.byType(EditableText), findsNothing);
      expect(find.byType(SelectableText), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(
        toPlatform.where((m) => m.startsWith('TextInput.')),
        isEmpty,
        reason:
            'opening a note to read it pushed text across the input '
            'connection — this is the leak the mode split exists to '
            'remove',
      );

      // The control view mode shows.
      expect(find.byKey(const Key('note_edit')), findsOneWidget);
      expect(find.byKey(const Key('note_save')), findsNothing);
    });

    testWidgets('negative control: edit mode DOES attach the connection', (
      tester,
    ) async {
      // Without this, the test above could pass against an instrument that
      // records nothing.
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final toPlatform = <String>[];
      messenger.setMockMethodCallHandler(SystemChannels.textInput, (call) {
        toPlatform.add(call.method);
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.textInput, null);
      });

      await pumped(tester, notes: _Notes(), open: null);

      expect(find.byKey(const Key('note_field')), findsOneWidget);
      expect(
        toPlatform,
        contains('TextInput.setClient'),
        reason:
            'the instrument is not blind: an autofocused field attaches a '
            'client, so the empty recording above measured a real absence',
      );
    });

    testWidgets('the field refuses autocorrect and suggestions', (
      tester,
    ) async {
      await pumped(tester, notes: _Notes(), open: null);

      final field = tester.widget<TextField>(
        find.byKey(const Key('note_field')),
      );
      expect(
        field.autocorrect,
        isFalse,
        reason:
            'every field in the '
            'application, without exception. The secret field has carried '
            'these; this one once ran without them, which '
            'is how a cloud-personalising IME learned note vocabulary',
      );
      expect(field.enableSuggestions, isFalse);
    });
  });

  group('the mode split', () {
    testWidgets('the edit control opens the editor seeded with the text', (
      tester,
    ) async {
      await pumped(
        tester,
        notes: _Notes(stored: <String, String>{'a': 'чернетка'}),
        open: refOf('a'),
      );

      await tester.tap(find.byKey(const Key('note_edit')));
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(
        find.byKey(const Key('note_field')),
      );
      expect(field.controller!.text, 'чернетка');
      expect(
        field.controller!.selection.baseOffset,
        'чернетка'.length,
        reason: 'the cursor starts at the end, as every open always has',
      );
      expect(find.byKey(const Key('note_save')), findsOneWidget);
      expect(find.byKey(const Key('note_edit')), findsNothing);
    });

    testWidgets('the save control buffers the note and returns to view — '
        'pressed twice', (tester) async {
      // A control that changes state has to be pressed twice in a test.
      final notes = _Notes();
      final cubit = await pumped(tester, notes: notes, open: null);

      await tester.enterText(
        find.byKey(const Key('note_field')),
        'перша половина',
      );
      await tester.tap(find.byKey(const Key('note_save')));
      await tester.pumpAndSettle();

      expect(cubit.state, isA<NoteViewing>());
      expect(find.text('перша половина'), findsOneWidget);
      expect(notes.saves, hasLength(1));
      final firstRef = notes.issuedRef(0);

      await tester.tap(find.byKey(const Key('note_edit')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('note_field')),
        'перша половина і друга',
      );
      await tester.tap(find.byKey(const Key('note_save')));
      await tester.pumpAndSettle();

      expect(notes.saves, hasLength(2));
      expect(
        notes.saves[1].ref,
        firstRef,
        reason:
            'the second save edits the note the first created — a null here '
            'is a duplicate note on Screen 2 wearing the first one\'s text',
      );
      expect(notes.saves[1].text, 'перша половина і друга');
      expect(find.text('перша половина і друга'), findsOneWidget);
    });

    ChaffGlyph glyphOf(IconButton b) =>
        ((b.icon as Semantics).child! as ChaffIcon).glyph;

    testWidgets('the control never reports whether unsaved changes exist', (
      tester,
    ) async {
      // Asserted from both sides: the empty editor and the dirty one carry the
      // identical control.
      await pumped(tester, notes: _Notes(), open: null);

      final before = tester.widget<IconButton>(
        find.byKey(const Key('note_save')),
      );
      expect(before.onPressed, isNotNull, reason: 'never disables');
      expect(glyphOf(before), ChaffGlyph.save);

      await tester.enterText(find.byKey(const Key('note_field')), 'щось');
      await tester.pump();

      final after = tester.widget<IconButton>(
        find.byKey(const Key('note_save')),
      );
      expect(after.onPressed, isNotNull);
      expect(glyphOf(after), ChaffGlyph.save);
      expect(
        after.key,
        before.key,
        reason:
            'typing changed nothing about the control — same mode, same '
            'action, no dirty state anywhere on this screen',
      );
    });

    testWidgets('leaving from view mode writes nothing at all', (tester) async {
      // Reading a note is not a write. The text view mode shows is already in
      // the session — read from it, or put there by the save control — and
      // writing it again would move `modified` on a note nobody edited.
      final notes = _Notes(stored: <String, String>{'a': 'прочитати і вийти'});
      final cubit = await pumped(
        tester,
        notes: notes,
        open: refOf('a'),
        onLeft: () {},
      );

      cubit.leaveView();
      await tester.pumpAndSettle();
      expect(notes.saves, isEmpty);
      expect(cubit.state, isA<NoteClosed>());
    });
  });

  group('the editor is a field and nothing else', () {
    testWidgets('a new note opens empty, in edit mode, with one control', (
      tester,
    ) async {
      final cubit = await pumped(tester, notes: _Notes(), open: null);

      expect(find.byKey(const Key('note_field')), findsOneWidget);
      expect(cubit.state, isA<NoteEditing>());
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('note_field')))
            .controller!
            .text,
        '',
      );
      // Exactly one control, and it is the mode control — not a save button
      // that could be missed, which is why leaving still saves.
      expect(find.byKey(const Key('note_save')), findsOneWidget);

      // Each of these is a control somebody will eventually propose in good
      // faith.
      expect(find.byType(AppBar), findsNothing, reason: 'no title bar');
      expect(find.byType(ElevatedButton), findsNothing);
      expect(find.byType(TextButton), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byIcon(Icons.delete), findsNothing);
      final field = tester.widget<TextField>(
        find.byKey(const Key('note_field')),
      );
      expect(field.decoration?.hintText, isNull, reason: 'no placeholder copy');
      expect(field.decoration?.labelText, isNull);
      expect(field.decoration?.counterText, '', reason: 'a count is a size');
      expect(
        field.style,
        ChaffType.body,
        reason:
            'the design assigns `body` to Screen 3 and `record` '
            'to Screen 2 — one is sized to be read, the other to be scanned',
      );
    });
  });

  group('leaving is the save in edit mode', () {
    testWidgets('the typed text reaches the repository on leaving', (
      tester,
    ) async {
      var left = 0;
      final notes = _Notes();
      final cubit = await pumped(
        tester,
        notes: notes,
        open: null,
        onLeft: () => left++,
      );

      await tester.enterText(
        find.byKey(const Key('note_field')),
        'Три БТР на схід',
      );
      await cubit.leave('Три БТР на схід');
      await tester.pumpAndSettle();

      expect(notes.saves, hasLength(1));
      expect(notes.saves.single.text, 'Три БТР на схід');
      expect(notes.saves.single.ref, isNull, reason: 'a new note has no ref');
      expect(left, 1);
    });

    testWidgets('an empty note is not written at all', (tester) async {
      var left = 0;
      final notes = _Notes();
      final cubit = await pumped(
        tester,
        notes: notes,
        open: null,
        onLeft: () => left++,
      );

      await cubit.leave('   \n  ');
      await tester.pumpAndSettle();

      expect(
        notes.saves,
        isEmpty,
        reason:
            'a blank record still occupies a row on Screen 2, and a row the '
            'user cannot tell from a note they wrote and forgot is worse '
            'than no row',
      );
      expect(left, 1, reason: 'leaving still leaves');
    });

    testWidgets('editing an existing note keeps its reference', (tester) async {
      final notes = _Notes(stored: <String, String>{'a': 'чернетка'});
      final cubit = await pumped(
        tester,
        notes: notes,
        open: refOf('a'),
        onLeft: () {},
      );

      // Into edit mode first — that is where leaving-from saves.
      await tester.tap(find.byKey(const Key('note_edit')));
      await tester.pumpAndSettle();
      await cubit.leave('чернетка, доповнена');
      await tester.pumpAndSettle();

      expect(notes.saves.single.ref, refOf('a'));
    });
  });

  group('every failure renders the same thing, from both modes [test kind 4] '
      '', () {
    // The failure shape, asserted identically in both tests below: this is what
    // "the identical nothing" means here — no field, no view text, no control,
    // the screen already left, and no second failure string.
    void expectTheNothing(WidgetTester tester, int left) {
      expect(find.byKey(const Key('note_field')), findsNothing);
      expect(find.byKey(const Key('note_view_text')), findsNothing);
      expect(find.byKey(const Key('note_edit')), findsNothing);
      expect(find.byKey(const Key('note_save')), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is SizedBox && w.width == 0 && w.height == 0,
        ),
        findsOneWidget,
        reason: 'the one thing a failure renders',
      );
      expect(find.textContaining('Не вдалося'), findsNothing);
      expect(left, 1);
    }

    testWidgets('arriving in view mode: a note that will not load', (
      tester,
    ) async {
      var left = 0;
      await pumped(
        tester,
        notes: _Notes(readFails: true),
        open: refOf('a'),
        onLeft: () => left++,
      );

      expectTheNothing(tester, left);
    });

    testWidgets('from edit mode: a save the control cannot make', (
      tester,
    ) async {
      final notes = _Notes(saveFails: true);
      var left = 0;
      await pumped(tester, notes: notes, open: null, onLeft: () => left++);

      await tester.enterText(find.byKey(const Key('note_field')), 'важливе');
      await tester.tap(find.byKey(const Key('note_save')));
      await tester.pumpAndSettle();

      expect(notes.saves, hasLength(1), reason: 'it was attempted');
      expectTheNothing(tester, left);
    });

    testWidgets('a missing note and a failing read are indistinguishable', (
      tester,
    ) async {
      // Two different causes inside `data`: a repository that refuses, and a
      // reference to a record that is not in the space. Above `data` they must
      // be the same event.
      final states = <List<Type>>[];
      for (final notes in <_Notes>[_Notes(readFails: true), _Notes()]) {
        final cubit = NoteCubit(notes: notes);
        await cubit.load(refOf('missing'));
        addTearDown(cubit.close);
        await tester.pumpWidget(appWith(cubit));
        await tester.pumpAndSettle();
        states.add(<Type>[cubit.state.runtimeType]);
      }

      expect(states.first, states.last);
      expect(states.first, <Type>[NoteFailure]);
    });
  });

  group('the pause path buffers the draft into the session', () {
    // Cubit-level: the shell calls [NoteCubit.bufferDraft] on an ordinary
    // lifecycle pause, before `close()` commits. The shell wiring — that the
    // pause really reaches the draft — is `app_lifecycle_test.dart`'s, driven
    // through the real widget tree.

    test('a draft that differs from the stored text is buffered', () async {
      final notes = _Notes();
      final cubit = NoteCubit(notes: notes);
      addTearDown(cubit.close);
      await cubit.load(null);
      cubit.draftChanged('написане перед дзвінком');
      cubit.bufferDraft();
      await Future<void>.delayed(Duration.zero);

      expect(notes.saves.single.text, 'написане перед дзвінком');
    });

    test('entering edit mode alone is not a change: the seeded text is not '
        're-written', () async {
      // The page seeds the field on entering edit mode, which reports a draft
      // identical to the stored text. Buffering it would move `modified` on a
      // note nobody edited.
      final notes = _Notes(stored: <String, String>{'a': 'готова нотатка'});
      final cubit = NoteCubit(notes: notes);
      addTearDown(cubit.close);
      await cubit.load(refOf('a'));
      cubit.beginEdit();
      cubit.draftChanged((cubit.state as NoteEditing).initialText);
      cubit.bufferDraft();
      await Future<void>.delayed(Duration.zero);

      expect(notes.saves, isEmpty);
    });

    test('an empty draft is not written', () async {
      final notes = _Notes();
      final cubit = NoteCubit(notes: notes);
      addTearDown(cubit.close);
      await cubit.load(null);
      cubit.draftChanged('   ');
      cubit.bufferDraft();
      await Future<void>.delayed(Duration.zero);

      expect(notes.saves, isEmpty);
    });

    test('closing without buffering writes nothing — the quick exit\'s half '
        '', () async {
      final notes = _Notes();
      final cubit = NoteCubit(notes: notes);
      await cubit.load(null);
      cubit.draftChanged('це не дійде до сесії');
      await cubit.close();

      expect(notes.saves, isEmpty);
    });
  });

  group('the control\'s label is on the node that takes the tap '
      '', () {
    // Host semantics, not a device dump or a TalkBack run.
    List<SemanticsData> taps(WidgetTester tester) {
      final out = <SemanticsData>[];
      void walk(SemanticsNode n) {
        final data = n.getSemanticsData();
        if (data.hasAction(SemanticsAction.tap) &&
            !data.flagsCollection.isTextField) {
          out.add(data);
        }
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      SemanticsNode? root;
      void visit(PipelineOwner owner) {
        root ??= owner.semanticsOwner?.rootSemanticsNode;
        owner.visitChildren(visit);
      }

      visit(tester.binding.rootPipelineOwner);
      if (root != null) walk(root!);
      return out;
    }

    for (final (mode, open, label) in <(String, String?, String)>[
      ('view', 'a', 'Редагувати'),
      ('edit', null, 'Зберегти'),
    ]) {
      testWidgets('$mode mode', (tester) async {
        final handle = tester.ensureSemantics();
        await pumped(
          tester,
          notes: _Notes(stored: <String, String>{'a': 'текст'}),
          open: open == null ? null : refOf(open),
        );
        final found = taps(tester);
        expect(found, isNotEmpty, reason: 'the denominator: the walk saw it');
        expect(
          found.where((d) => d.label.trim().isEmpty),
          isEmpty,
          reason: 'a node that takes a tap and says nothing',
        );
        expect(
          found.map((d) => d.label),
          contains(label),
          reason: 'the label is not on the node that acts',
        );
        handle.dispose();
      });
    }
  });

  group('the length limit is in bytes, not characters', () {
    testWidgets('Ukrainian text stops at the byte limit', (tester) async {
      // Ten bytes is five Cyrillic letters and ten Latin ones. A limit in
      // characters would let twice as much Ukrainian through as the block can
      // hold, and the save would fail afterwards with nothing to explain it.
      await pumped(tester, notes: _Notes(limit: 10), open: null);

      await tester.enterText(find.byKey(const Key('note_field')), 'Позиція');
      await tester.pump();
      final text = tester
          .widget<TextField>(find.byKey(const Key('note_field')))
          .controller!
          .text;

      expect(utf8.encode(text).length, lessThanOrEqualTo(10));
      expect(
        text,
        isNot('Позиція'),
        reason:
            'the control: 7 Cyrillic letters are 14 bytes, so this input must '
            'actually have been refused',
      );
    });
  });
}
