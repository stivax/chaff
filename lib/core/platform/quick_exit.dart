/// Volume keys as the quick exit's input, and the chord rule.
library;

import 'dart:async';

import 'package:flutter/services.dart';

import '../container/setup_settings.dart';

class QuickExit {
  QuickExit({
    MethodChannel channel = const MethodChannel('ua.chaff.notebook/quickexit'),
    DateTime Function()? now,
  }) : _channel = channel,
       _now = now ?? DateTime.now {
    _channel.setMethodCallHandler(_onCall);
  }

  /// How far apart the two halves of a chord may be and still be one gesture.
  static const Duration chordWindow = Duration(seconds: 2);

  /// `KEYCODE_VOLUME_UP`.
  static const int volumeUp = 24;

  /// `KEYCODE_VOLUME_DOWN`.
  static const int volumeDown = 25;

  static const int _actionDown = 0;

  final MethodChannel _channel;

  /// Every detected quick-exit gesture. Broadcast, so nothing lingers for a
  /// listener that has not attached yet.
  Stream<void> get exits => _exits.stream;
  final _exits = StreamController<void>.broadcast();

  /// The mode evaluated against, set once by the shell after it reads
  /// `SetupSettings`. Defaults to the chord — the choice that cannot fire
  /// accidentally — which is also what an un-set-up installation should behave
  /// as if it had chosen.
  QuickExitMode mode = QuickExitMode.chord;

  bool upHeld = false;
  bool downHeld = false;

  final DateTime Function() _now;

  /// When each key went down, for [chordWindow]. Null while it is up.
  DateTime? _upAt;
  DateTime? _downAt;

  /// Whether this gesture has already fired.
  bool _fired = false;

  Future<dynamic> _onCall(MethodCall call) async {
    if (call.method != 'onKey') return null;
    final args = call.arguments as Map<Object?, Object?>?;
    if (args == null) return null;
    final keycode = args['keycode'] as int?;
    final action = args['action'] as int?;
    if (keycode == null || action == null) return null;
    key(keycode, action);
    return null;
  }

  /// One forwarded hardware event.
  void key(int keycode, int action) {
    final down = action == _actionDown;
    final at = _now();
    final bool wasHeld;
    switch (keycode) {
      case volumeUp:
        wasHeld = upHeld;
        upHeld = down;
        _upAt = down ? (_upAt ?? at) : null;
      case volumeDown:
        wasHeld = downHeld;
        downHeld = down;
        _downAt = down ? (_downAt ?? at) : null;
      default:
        return;
    }

    // Releases never fire; they only unlatch — and both being up is the one
    // thing that re-arms the gesture.
    if (!down) {
      if (!upHeld && !downHeld) _fired = false;
      return;
    }

    final shouldFire = switch (mode) {
      // A repeat of a key already held is not a new press.
      QuickExitMode.single => !wasHeld,
      QuickExitMode.chord => upHeld && downHeld && _withinChordWindow(),
    };
    if (!shouldFire || _fired) return;
    _fired = true;
    if (_exits.hasListener) _exits.add(null);
  }

  /// Whether the two halves went down close enough together to be one gesture.
  bool _withinChordWindow() {
    final up = _upAt;
    final down = _downAt;
    if (up == null || down == null) return false;
    return up.difference(down).abs() <= chordWindow;
  }

  /// Clears the latch — called wherever an unpairable half-event could linger:
  /// leaving a screen, resuming from background, re-entering setup.
  void reset() {
    upHeld = false;
    downHeld = false;
    _upAt = null;
    _downAt = null;
    _fired = false;
  }
}
