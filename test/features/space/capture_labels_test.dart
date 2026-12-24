/// Every tappable thing on the record list says what it is — the lock that did
/// not exist, and whose absence let three unlabelled controls ship for six
/// stages.
@TestOn('vm')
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

SpaceRecord _record() => SpaceRecord(
  ref: RecordRef(Uint8List.fromList('r'.codeUnits)),
  kind: RecordKind.photo,
  createdAt: DateTime.fromMillisecondsSinceEpoch(0),
  preview: '',
);

class _UnlabelledButton extends StatelessWidget {
  const _UnlabelledButton();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FloatingActionButton(
        onPressed: () {},
        child: const SizedBox(width: 22, height: 22),
      ),
    ),
  );
}

/// Every node in the tree that advertises a tap but carries no label.
List<String> _mutePressables(WidgetTester tester) {
  SemanticsNode? root;
  void visitOwner(PipelineOwner owner) {
    root ??= owner.semanticsOwner?.rootSemanticsNode;
    owner.visitChildren(visitOwner);
  }

  visitOwner(tester.binding.rootPipelineOwner);
  if (root == null) return <String>['<no semantics tree at all>'];

  final mute = <String>[];
  void visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.hasAction(SemanticsAction.tap) && data.label.trim().isEmpty) {
      mute.add('${node.rect} ${data.flagsCollection}');
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root!);
  return mute;
}

/// Every node in the tree that advertises a tap, labelled or not — the
/// denominator, so an empty [_mutePressables] cannot mean "found nothing".
int _pressables(WidgetTester tester) {
  SemanticsNode? root;
  void visitOwner(PipelineOwner owner) {
    root ??= owner.semanticsOwner?.rootSemanticsNode;
    owner.visitChildren(visitOwner);
  }

  visitOwner(tester.binding.rootPipelineOwner);
  if (root == null) return 0;
  var found = 0;
  void visit(SemanticsNode node) {
    if (node.getSemanticsData().hasAction(SemanticsAction.tap)) found++;
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root!);
  return found;
}

Future<void> _pumpSpace(WidgetTester tester) async {
  final cubit = SpaceCubit(
    records: _Records(<SpaceRecord>[_record()]),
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

void main() {
  testWidgets('nothing tappable on Screen 2 is unlabelled', (tester) async {
    final handle = tester.ensureSemantics();
    await _pumpSpace(tester);

    expect(
      _pressables(tester),
      greaterThanOrEqualTo(4),
      reason:
          'the walk found almost nothing tappable — three capture controls '
          'and one row is the minimum this screen has, so the scan is looking '
          'at the wrong tree and would report "nothing is wrong" for any input',
    );
    expect(
      _mutePressables(tester),
      isEmpty,
      reason:
          'a control on Screen 2 advertises a tap and says nothing. That is '
          'what the platform flags NAF="true" and what a screen reader '
          'announces as "Button"'
          'labels on the capture controls among the non-negotiables',
    );
    handle.dispose();
  });

  testWidgets('the negative control: an unlabelled button is found', (
    tester,
  ) async {
    // Without this the assertion above would pass against a walker that
    // silently finds nothing — the failure mode the long-press helper had on
    // its first attempt, caught then by the same kind of pairing.
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(const MaterialApp(home: _UnlabelledButton()));
    // A bare `FloatingActionButton` publishes two nested tapping nodes, both
    // unlabelled.
    expect(_mutePressables(tester), isNotEmpty);
    handle.dispose();
  });

  testWidgets('each capture control names its own kind, and they differ', (
    tester,
  ) async {
    // The general scan above cannot see a wrong label.
    final handle = tester.ensureSemantics();
    await _pumpSpace(tester);

    final labels = <String, String>{};
    for (final tag in <String>['note', 'audio', 'photo']) {
      final label = tester
          .getSemantics(find.byKey(Key('capture_$tag')))
          .getSemanticsData()
          .label;
      expect(label.trim(), isNotEmpty, reason: '$tag has no label');
      labels[tag] = label;
    }
    expect(
      labels.values.toSet(),
      hasLength(3),
      reason:
          'two capture controls read the same to a screen reader, so one of '
          'them cannot be identified by the only channel that describes it',
    );

    for (final label in labels.values) {
      final lower = label.toLowerCase();
      for (final banned in <String>['простір', 'chaff', 'шифр', 'секрет']) {
        expect(
          lower.contains(banned),
          isFalse,
          reason: 'the label says "$banned" out loud to the room',
        );
      }
    }
    handle.dispose();
  });
}
