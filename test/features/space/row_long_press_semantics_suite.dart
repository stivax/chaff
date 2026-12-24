/// The record list's row long press, and the only test that can catch its worst
/// failure.
library;

import 'dart:typed_data';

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
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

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

SpaceRecord _record(RecordKind kind, {String id = 'id'}) => SpaceRecord(
  ref: _ref(id),
  kind: kind,
  createdAt: DateTime.fromMillisecondsSinceEpoch(0),
  preview: 'рядок',
  duration: const Duration(seconds: 7),
);

/// A row built the forbidden way, kept only inside this test.
class _HandRolledLongPressRow extends StatelessWidget {
  const _HandRolledLongPressRow({required this.onRename});

  final VoidCallback onRename;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) {},
      onPointerUp: (_) => onRename(),
      child: const SizedBox(width: 200, height: 56),
    );
  }
}

void runRowLongPressSemanticsSuite() {
  Future<void> pumpList(
    WidgetTester tester, {
    required List<SpaceRecord> records,
    void Function(RecordRef)? onRename,
    void Function(RecordRef)? onOpen,
    Duration deadline = kLongPressTimeout,
  }) async {
    final cubit = SpaceCubit(
      records: _Records(records),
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
            onNote: (ref) => onOpen?.call(ref ?? _ref('new')),
            onAudio: () {},
            onPhoto: () {},
            onPlay: (ref) => onOpen?.call(ref),
            onView: (ref) => onOpen?.call(ref),
            onRename: (ref) => onRename?.call(ref),
            longPressDeadline: deadline,
          ),
        ),
      ),
    );
    await cubit.load();
    await tester.pump();
  }

  testWidgets('a row advertises a long press, and a tap', (tester) async {
    // The semantics tree is built when an accessibility service is active.
    // Enabling it here reproduces that working condition rather than working
    // around it.
    final handle = tester.ensureSemantics();
    await pumpList(tester, records: <SpaceRecord>[_record(RecordKind.photo)]);

    final node = tester.getSemantics(find.byKey(const Key('record_0')));
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.longPress),
      isTrue,
      reason:
          'the row does not advertise a long press, so ACTION_LONG_CLICK is '
          'absent from its Android node and TalkBack, Voice Access and Switch '
          'Access all lose the only way to name a record — while a finger '
          'still works and nothing reports it',
    );
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
      reason:
          'the row does not advertise a tap, so opening the record is '
          'unreachable to every accessibility service',
    );
    handle.dispose();
  });

  testWidgets('the negative control: a hand-rolled timer advertises neither', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: _HandRolledLongPressRow(onRename: () {})),
      ),
    );
    expect(
      _countLongPressNodes(tester),
      0,
      reason:
          'the forbidden implementation is advertising a long press, so this '
          'negative control no longer distinguishes the two and the assertion '
          'above has stopped meaning anything',
    );
    handle.dispose();
  });

  testWidgets('and one row publishes exactly one such node, not two', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpList(tester, records: <SpaceRecord>[_record(RecordKind.photo)]);
    expect(_countLongPressNodes(tester), 1);
    handle.dispose();
  });

  testWidgets('every kind long-presses to the naming screen, and only there', (
    tester,
  ) async {
    // A kind that did nothing would be a row that reports which kind it is by
    // responding differently.
    for (final kind in RecordKind.values) {
      final renamed = <RecordRef>[];
      var opened = 0;
      await pumpList(
        tester,
        records: <SpaceRecord>[_record(kind, id: 'row')],
        onRename: renamed.add,
        onOpen: (_) => opened++,
      );
      await tester.longPress(find.byKey(const Key('record_0')));
      await tester.pump();
      expect(renamed, hasLength(1), reason: '$kind did not reach Screen 9');
      expect(
        renamed.single,
        _ref('row'),
        reason: '$kind named some other record than the one pressed',
      );
      expect(
        opened,
        0,
        reason:
            '$kind opened its own screen as well as the naming screen — a '
            'long press that also taps means the record is opened behind the '
            'name being typed',
      );
    }
  });

  testWidgets('the deadline is the install choice, not the framework\'s '
      '', (tester) async {
    final renamed = <RecordRef>[];
    await pumpList(
      tester,
      records: <SpaceRecord>[_record(RecordKind.note, id: 'row')],
      onRename: renamed.add,
      deadline: const Duration(milliseconds: 1000),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const Key('record_0'))),
    );
    await tester.pump(const Duration(milliseconds: 700));
    expect(
      renamed,
      isEmpty,
      reason:
          'the row fired at the framework deadline, so the longer press the '
          'user chose is not the one the row uses',
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(renamed, hasLength(1));
    await gesture.up();
    await tester.pump();
  });
}

/// Every semantics node in the tree that advertises `longPress`.
int _countLongPressNodes(WidgetTester tester) {
  // The semantics owner does not live on the root pipeline owner — it lives on
  // the child owner created for the view. Reading the root owner directly
  // returns `null` on every tree, which would make this helper silently answer
  // zero for the positive case too.
  SemanticsNode? root;
  void visitOwner(PipelineOwner owner) {
    root ??= owner.semanticsOwner?.rootSemanticsNode;
    owner.visitChildren(visitOwner);
  }

  visitOwner(tester.binding.rootPipelineOwner);
  if (root == null) return 0;
  var found = 0;
  void visit(SemanticsNode node) {
    if (node.getSemanticsData().hasAction(SemanticsAction.longPress)) found++;
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root!);
  return found;
}
