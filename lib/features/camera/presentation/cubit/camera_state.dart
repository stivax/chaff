/// The camera screen's states.
library;

sealed class CameraState {
  const CameraState();
}

/// Asking for the camera, or binding it.
class CameraPreparing extends CameraState {
  const CameraPreparing();
}

/// Bound and drawable.
class CameraReady extends CameraState {
  const CameraReady(
    this.textureId, {
    this.aspectRatio,
    this.quarterTurns = 0,
    this.capturing = false,
    this.kept = 0,
  });

  /// What the viewfinder draws.
  final int textureId;

  /// What shape to draw it in, or `null` to fill whatever is given. See
  /// `CameraBinding.aspectRatio` for why `null` is the fallback rather than a
  /// guessed 4:3.
  final double? aspectRatio;

  /// How many quarter turns the content is turned when drawn.
  final int quarterTurns;

  /// A capture is in flight.
  final bool capturing;

  /// How many photographs this screen has kept — a tick, not a count.
  final int kept;

  CameraReady copyWith({bool? capturing, int? kept}) => CameraReady(
    textureId,
    aspectRatio: aspectRatio,
    quarterTurns: quarterTurns,
    capturing: capturing ?? this.capturing,
    kept: kept ?? this.kept,
  );
}

/// Something did not work. Rendered as the same nothing every failure is.
class CameraFailure extends CameraState {
  const CameraFailure();
}

/// The room ran out before the frame was taken.
class CameraExhausted extends CameraState {
  const CameraExhausted();
}

/// Done — the user left, or declined. the record list is where this goes.
class CameraClosed extends CameraState {
  const CameraClosed();
}
