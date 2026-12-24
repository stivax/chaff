/// The recording screen's states.
library;

sealed class AudioState {
  const AudioState();
}

/// Asking for the microphone, or getting the recorder started.
class AudioPreparing extends AudioState {
  const AudioPreparing();
}

/// Recording. [elapsed] is what the screen shows.
class AudioRecording extends AudioState {
  const AudioRecording(this.elapsed);

  final Duration elapsed;
}

/// Something did not work. Rendered as the same nothing every failure is.
class AudioFailure extends AudioState {
  const AudioFailure();
}

/// Done — stored, refused, or never started. the record list is where this
/// goes.
class AudioClosed extends AudioState {
  const AudioClosed({this.kept = false});

  /// Whether the recording is in the session's buffer.
  final bool kept;
}
