/// The chord/single interpreter, and its negative controls.
@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/core/platform/quick_exit.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // Constructing [QuickExit] sets its channel handler, which needs the binary
  // messenger — one line, and every test below is a plain unit test.
  TestWidgetsFlutterBinding.ensureInitialized();

  /// The volume-key action code.
  const down = 0;
  const up = 1;

  late QuickExit exit;
  late List<void> fired;
  late StreamSubscription<void> sub;

  Future<void> settle() async {
    // The broadcast stream delivers asynchronously; one event-loop turn is what
    // separates "the interpreter added an event" from "the listener saw it".
    await Future<void>.delayed(Duration.zero);
  }

  /// Movable clock, so a gesture can be separated in time without waiting.
  late DateTime clock;

  void build(QuickExitMode mode) {
    clock = DateTime.utc(2026);
    exit = QuickExit(
      channel: const MethodChannel('ua.chaff.notebook/test-quickexit'),
      now: () => clock,
    )..mode = mode;
    fired = <void>[];
    sub = exit.exits.listen(fired.add);
  }

  tearDown(() async {
    await sub.cancel();
    exit.reset();
  });

  group('chord mode — the default that cannot fire on one key', () {
    setUp(() => build(QuickExitMode.chord));

    test('exactly one fire, only while BOTH keys are held', () async {
      exit.key(QuickExit.volumeUp, down);
      await settle();
      expect(fired, isEmpty);

      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(1));
    });

    test(
      'releases never fire; they only unlatch, so a re-pair fires again',
      () async {
        exit.key(QuickExit.volumeUp, down);
        exit.key(QuickExit.volumeDown, down);
        await settle();
        expect(fired, hasLength(1));

        exit.key(QuickExit.volumeUp, up);
        exit.key(QuickExit.volumeDown, up);
        await settle();
        expect(fired, hasLength(1), reason: 'a release is not an exit');

        exit.key(QuickExit.volumeUp, down);
        exit.key(QuickExit.volumeDown, down);
        await settle();
        expect(
          fired,
          hasLength(2),
          reason:
              'the latch re-arms after both keys come back up, or the '
              'second deliberate exit of a session would silently do nothing',
        );
      },
    );

    test('reset() clears a stray half-chord without firing it later', () async {
      exit.key(QuickExit.volumeUp, down);
      exit.reset();
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(
        fired,
        isEmpty,
        reason:
            'an unpaired half-event from a paused screen or a missed '
            'release must never complete a chord moments later',
      );
    });

    test('non-volume keys are nobody`s business', () async {
      exit.key(99, down);
      exit.key(-1, down);
      await settle();
      expect(fired, isEmpty);
    });
  });

  group('one physical gesture is one exit, and a stale half is not '
      'half a gesture', () {
    test('a stranded half-chord does not complete a chord minutes later '
        '', () async {
      // `reset()` on `resumed` covered the backgrounded case; this is the case
      // where the app never left.
      build(QuickExitMode.chord);
      exit.key(QuickExit.volumeUp, down);
      await settle();
      expect(fired, isEmpty, reason: 'one key is never a chord');
      expect(exit.upHeld, isTrue, reason: 'the half really is stranded');

      clock = clock.add(const Duration(minutes: 5));
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(
        fired,
        isEmpty,
        reason: 'a press five minutes later is a different gesture',
      );
    });

    test('the control: two keys inside the window still fire — the window '
        'did not disable the chord', () async {
      // The negative control for the test above. A guard that never fires would
      // pass it and delete the feature.
      build(QuickExitMode.chord);
      exit.key(QuickExit.volumeUp, down);
      clock = clock.add(const Duration(milliseconds: 80));
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(1));
    });

    test('a chord exactly at the window boundary still fires', () async {
      build(QuickExitMode.chord);
      exit.key(QuickExit.volumeUp, down);
      clock = clock.add(QuickExit.chordWindow);
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(1), reason: 'the bound is inclusive');
    });

    test('auto-repeat DOWN while held is the same press, in single mode '
        '', () async {
      // Android repeats ACTION_DOWN while a volume key is held and
      // `dispatchKeyEvent` forwards every repeat; before the fix each one was
      // its own exit.
      build(QuickExitMode.single);
      exit.key(QuickExit.volumeDown, down);
      exit.key(QuickExit.volumeDown, down);
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(1));
    });

    test('auto-repeat while both are held does not re-fire the chord '
        '', () async {
      build(QuickExitMode.chord);
      exit.key(QuickExit.volumeUp, down);
      exit.key(QuickExit.volumeDown, down);
      exit.key(QuickExit.volumeDown, down);
      exit.key(QuickExit.volumeUp, down);
      await settle();
      expect(fired, hasLength(1));
    });

    test('re-pressing ONE key while the other stays held does not re-fire; '
        'both must come up', () async {
      // The class comment promised exactly this and the code did not do it.
      build(QuickExitMode.chord);
      exit.key(QuickExit.volumeUp, down);
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(1));

      exit.key(QuickExit.volumeUp, up);
      exit.key(QuickExit.volumeUp, down);
      await settle();
      expect(
        fired,
        hasLength(1),
        reason: 'volume-down never came up, so the gesture never re-armed',
      );

      exit.key(QuickExit.volumeUp, up);
      exit.key(QuickExit.volumeDown, up);
      exit.key(QuickExit.volumeUp, down);
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(2), reason: 'released fully, so it re-arms');
    });

    test('a repeated press in single mode re-fires only after its release '
        '', () async {
      build(QuickExitMode.single);
      exit.key(QuickExit.volumeDown, down);
      exit.key(QuickExit.volumeDown, up);
      exit.key(QuickExit.volumeDown, down);
      await settle();
      expect(fired, hasLength(2), reason: 'two distinct presses');
    });
  });

  group('single mode', () {
    setUp(() => build(QuickExitMode.single));

    test(
      'any volume key fires immediately; the other is not required',
      () async {
        exit.key(QuickExit.volumeDown, down);
        await settle();
        expect(fired, hasLength(1));

        exit.reset();
        exit.key(QuickExit.volumeUp, down);
        await settle();
        expect(fired, hasLength(2));
      },
    );

    test('releases still never fire', () async {
      exit.key(QuickExit.volumeUp, up);
      exit.key(QuickExit.volumeDown, up);
      await settle();
      expect(fired, isEmpty);
    });
  });
}
