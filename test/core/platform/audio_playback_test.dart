/// The playback channel's one structural guarantee.
@TestOn('vm')
library;

import 'package:chaff/core/platform/audio_playback.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('events is one stream, not a new one per access', () {
    final player = AudioPlayback();

    expect(
      identical(player.events, player.events),
      isTrue,
      reason:
          'a fresh broadcast stream per access gives every listener its '
          'own channel teardown — so the first listener to cancel silences '
          'the rest, which is what happened to Screen 7 on 2026-09-01',
    );
  });

  test('two players do not share one stream', () {
    // The control: sharing must come from the instance, not from a static. Two
    // `AudioPlayback` objects are two channels' worth of state, and a static
    // cache would make the second player's teardown silence the first — the
    // same defect one level up.
    expect(identical(AudioPlayback().events, AudioPlayback().events), isFalse);
  });
}
