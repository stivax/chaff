/// Why an attribute rather than driving the services.
library;

import 'package:chaff/features/unlock/presentation/widgets/confirm_control.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// A control built the forbidden way, kept only inside this test.
class _HandRolledLongPress extends StatefulWidget {
  const _HandRolledLongPress({required this.onCreate});

  final VoidCallback onCreate;

  @override
  State<_HandRolledLongPress> createState() => _HandRolledLongPressState();
}

class _HandRolledLongPressState extends State<_HandRolledLongPress> {
  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) {},
      onPointerUp: (_) => widget.onCreate(),
      child: const SizedBox(width: 72, height: 56),
    );
  }
}

void runLongPressSemanticsSuite() {
  testWidgets('the confirm control advertises a long-press action', (
    tester,
  ) async {
    // The semantics tree is built when an accessibility service is active.
    // Enabling it here reproduces that working condition rather than working
    // around it.
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConfirmControl(
            key: const Key('confirm'),
            semanticLabel: 'Підтвердити',
            onOpen: () {},
            onCreate: () {},
          ),
        ),
      ),
    );

    final node = tester.getSemantics(find.byKey(const Key('confirm')));
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.longPress),
      isTrue,
      reason:
          'the confirm control does not advertise a long press, so '
          'ACTION_LONG_CLICK is absent from its Android node and TalkBack, '
          'Voice Access and Switch Access all lose the only way to create a '
          'space — while a finger still works and nothing reports it',
    );
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
      reason:
          'the control does not advertise a tap, so opening is '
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
        home: Scaffold(body: _HandRolledLongPress(onCreate: () {})),
      ),
    );
    expect(
      _countLongPressNodes(tester),
      0,
      reason:
          'the forbidden implementation is advertising a long press, so '
          'this negative control no longer distinguishes the two and the '
          'assertion above has stopped meaning anything',
    );
    handle.dispose();
  });

  testWidgets('and the real control does, in the same traversal', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConfirmControl(
            semanticLabel: 'Підтвердити',
            onOpen: () {},
            onCreate: () {},
          ),
        ),
      ),
    );
    expect(_countLongPressNodes(tester), 1);
    handle.dispose();
  });

  testWidgets('the semantic label does not mention creating a space', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConfirmControl(
            key: const Key('confirm'),
            semanticLabel: 'Підтвердити',
            onOpen: () {},
            onCreate: () {},
          ),
        ),
      ),
    );
    final label = tester
        .getSemantics(find.byKey(const Key('confirm')))
        .getSemanticsData()
        .label
        .toLowerCase();
    // A label naming the gesture would put the hint back for anyone within
    // earshot.
    for (final banned in <String>['створ', 'новий', 'нове', 'create', 'new']) {
      expect(
        label.contains(banned),
        isFalse,
        reason:
            'the accessibility label says "$banned", which tells anyone '
            'listening that creating a space is possible',
      );
    }
    handle.dispose();
  });
}

/// Every semantics node in the tree that advertises `longPress`.
int _countLongPressNodes(WidgetTester tester) {
  // The semantics owner does not live on the root pipeline owner — it lives on
  // the child owner created for the view.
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
