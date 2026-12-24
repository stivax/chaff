/// The microphone and the camera, as far as Dart is concerned.
library;

import 'package:flutter/services.dart';

/// Not an enum over "permissions in general". These two are the whole set, they
/// are asserted as the whole set by `test/build_config_test.dart`, and a third
/// value here would be the first half of a third permission.
enum CapturePermission {
  camera('camera'),
  microphone('microphone');

  const CapturePermission(this.wireName);

  final String wireName;
}

class CapturePermissions {
  const CapturePermissions({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_name);

  static const String _name = 'ua.chaff.notebook/permissions';

  final MethodChannel _channel;

  /// True from the moment [request] is called until its answer arrives.
  static bool get requestInFlight => _inFlight;
  static bool _inFlight = false;

  /// Whether it is already held. Never on startup or on entering a screen.
  Future<bool> isGranted(CapturePermission permission) =>
      _call('check', permission);

  /// Asks the user. Returns what they said, or `false` for anything else.
  Future<bool> request(CapturePermission permission) async {
    _inFlight = true;
    try {
      return await _call('request', permission);
    } finally {
      _inFlight = false;
    }
  }

  Future<bool> _call(String method, CapturePermission permission) async {
    try {
      final granted = await _channel.invokeMethod<bool>(
        method,
        <String, Object?>{'name': permission.wireName},
      );
      return granted ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      // The host has no such channel — a test binding, or a platform Chaff does
      // not ship on. Not granted, and not distinguishable from refusal.
      return false;
    }
  }
}

/// One piece of an encoder's output.
class AudioChunk {
  const AudioChunk({required this.bytes, required this.isCodecConfig});

  final Uint8List bytes;

  final bool isCodecConfig;
}

class AudioCapture {
  AudioCapture({MethodChannel? methods, EventChannel? frames})
    : _methods = methods ?? const MethodChannel(_methodsName),
      _frames = frames ?? const EventChannel(_framesName);

  static const String _methodsName = 'ua.chaff.notebook/audio';
  static const String _framesName = 'ua.chaff.notebook/audio/frames';

  final MethodChannel _methods;
  final EventChannel _frames;

  /// Chunks, as the encoder produces them.
  Stream<AudioChunk> get chunks =>
      _frames.receiveBroadcastStream().map((event) {
        final map = (event as Map<Object?, Object?>).cast<Object?, Object?>();
        return AudioChunk(
          bytes: map['bytes']! as Uint8List,
          isCodecConfig: map['kind'] == 'csd',
        );
      });

  /// Begins recording. `false` if it could not start, without saying why.
  Future<bool> start() async {
    try {
      return await _methods.invokeMethod<bool>('start') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Ends it, and reports the length derived from the sample count.
  Future<Duration> stop() async {
    try {
      final ms = await _methods.invokeMethod<int>('stop') ?? 0;
      return Duration(milliseconds: ms);
    } on PlatformException {
      return Duration.zero;
    } on MissingPluginException {
      return Duration.zero;
    }
  }
}

/// One captured frame, already encoded.
class CapturedFrame {
  const CapturedFrame({
    required this.jpeg,
    required this.width,
    required this.height,
  });

  final Uint8List jpeg;
  final int width;
  final int height;
}

/// A bound camera: the texture to draw, and the shape to draw it in.
class CameraBinding {
  const CameraBinding({
    required this.textureId,
    this.width,
    this.height,
    this.rotationDegrees,
    this.displayRotationDegrees,
  });

  /// Not a block index and not a path — a handle the engine issued to this
  /// process for this session.
  final int textureId;

  /// The preview buffer's own size, in the sensor's orientation. `null` when
  /// the platform did not report one.
  final int? width;
  final int? height;

  /// How far the buffer must be turned to be upright, as CameraX reports it.
  final int? rotationDegrees;

  /// The display's own rotation at bind time, in degrees — 0, 90, 180 or 270.
  final int? displayRotationDegrees;

  /// What to draw the viewfinder in, or `null` to fill whatever is given.
  double? get aspectRatio {
    final w = width;
    final h = height;
    if (w == null || h == null || w <= 0 || h <= 0) return null;
    final quarterTurned = switch (rotationDegrees) {
      90 || 270 => true,
      _ => false,
    };
    return quarterTurned ? h / w : w / h;
  }

  /// How many quarter turns the content must be turned when drawn.
  int get quarterTurns => (4 - (displayRotationDegrees ?? 0) ~/ 90) % 4;
}

class CameraCapture {
  const CameraCapture({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_name);

  static const String _name = 'ua.chaff.notebook/camera';

  final MethodChannel _channel;

  /// Binds the camera and returns what the viewfinder needs, or `null`.
  Future<CameraBinding?> open() => _binding('open');

  /// Front ↔ back. Returns the new binding, or `null`.
  Future<CameraBinding?> flip() => _binding('flip');

  /// Takes one picture. 23.9 MiB of raw sensor data never crosses this call.
  Future<CapturedFrame?> capture() async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>('capture');
      if (map == null) return null;
      return CapturedFrame(
        jpeg: map['jpeg']! as Uint8List,
        width: map['width']! as int,
        height: map['height']! as int,
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Unbinds and releases the texture. Safe to call when nothing is open.
  Future<void> close() async {
    try {
      await _channel.invokeMethod<void>('close');
    } on PlatformException {
      // A teardown that throws is a teardown that leaves the camera bound.
    } on MissingPluginException {
      // Ignored, so that whatever follows still runs.
    }
  }

  /// The display's rotation right now, in degrees, or `null` when the platform
  /// does not answer.
  Future<int?> displayRotation() async {
    try {
      return await _channel.invokeMethod<int>('displayRotation');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<CameraBinding?> _binding(String method) async {
    try {
      final map = await _channel.invokeMapMethod<String, Object?>(method);
      final texture = map?['texture'];
      if (texture is! int) return null;
      return CameraBinding(
        textureId: texture,
        width: map!['width'] as int?,
        height: map['height'] as int?,
        rotationDegrees: map['rotation'] as int?,
        displayRotationDegrees: map['displayRotation'] as int?,
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
