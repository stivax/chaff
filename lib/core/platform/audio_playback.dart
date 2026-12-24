/// One OS surface, closed in exactly one place, exactly as [AudioCapture] is
/// for the microphone.
library;

import 'package:flutter/services.dart';

/// Where playback has reached, or that it has finished.
sealed class PlaybackEvent {
  const PlaybackEvent({this.session = 0});

  /// The ending is posted from the worker's `finally` at a time nothing orders
  /// against the new playback's progress, and a position the old track already
  /// queued can land after the seek that stopped it.
  final int session;
}

/// Milliseconds of audio actually written to the output.
class PlaybackPosition extends PlaybackEvent {
  const PlaybackPosition(this.elapsed, {super.session});

  final Duration elapsed;
}

/// Playback stopped — reached the end, was stopped, or failed.
class PlaybackEnded extends PlaybackEvent {
  const PlaybackEnded({this.elapsed, super.session});

  /// Audio the output had actually played when a teardown stopped it, or `null`
  /// when playback ended by itself.
  final Duration? elapsed;
}

class AudioPlayback {
  AudioPlayback({MethodChannel? methods, EventChannel? events})
    : _methods = methods ?? const MethodChannel(_methodsName),
      _events = events ?? const EventChannel(_eventsName);

  static const String _methodsName = 'ua.chaff.notebook/playback';
  static const String _eventsName = 'ua.chaff.notebook/playback/position';

  final MethodChannel _methods;
  final EventChannel _events;

  /// Position updates and the end of playback.
  late final Stream<PlaybackEvent> events = _mapped();

  Stream<PlaybackEvent> _mapped() =>
      _events.receiveBroadcastStream().map((event) {
        final map = (event as Map<Object?, Object?>).cast<Object?, Object?>();
        // Matched by name, with no `else` meaning "ended".
        return switch (map['kind']) {
          'position' => PlaybackPosition(
            Duration(milliseconds: (map['ms'] as num? ?? 0).toInt()),
            session: (map['session'] as num?)?.toInt() ?? 0,
          ),
          // `-1` is the bridge saying "this ended by itself"; anything else is
          // how much had been played when a teardown stopped it.
          _ => PlaybackEnded(
            elapsed: switch ((map['ms'] as num?)?.toInt()) {
              null || < 0 => null,
              final ms => Duration(milliseconds: ms),
            },
            session: (map['session'] as num?)?.toInt() ?? 0,
          ),
        };
      });

  /// Configures the decoder from the recording's own `csd-0`.
  Future<int> start({required Uint8List codecConfig}) async {
    try {
      return await _methods.invokeMethod<int>('start', <String, Object?>{
            'csd': codecConfig,
          }) ??
          -1;
    } on PlatformException {
      return -1;
    } on MissingPluginException {
      return -1;
    }
  }

  /// Queues access units; returns how many were accepted.
  Future<int> feed(List<Uint8List> units) async {
    try {
      return await _methods.invokeMethod<int>('feed', <String, Object?>{
            'units': units,
          }) ??
          -1;
    } on PlatformException {
      return -1;
    } on MissingPluginException {
      return -1;
    }
  }

  /// No more units are coming; play out what is queued, then end.
  Future<void> endOfStream() async {
    try {
      await _methods.invokeMethod<void>('endOfStream');
    } on PlatformException {
      // Nothing to report: the end is the end either way.
    } on MissingPluginException {
      // Ignored, so that whatever follows still runs.
    }
  }

  /// Stops immediately, releasing the decoder, the track and the routing.
  Future<void> stop() async {
    try {
      await _methods.invokeMethod<void>('stop');
    } on PlatformException {
      // Already stopped.
    } on MissingPluginException {
      // No bridge; nothing is playing.
    }
  }
}
