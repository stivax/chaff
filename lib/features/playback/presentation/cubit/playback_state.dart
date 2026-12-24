/// The playback screen's states.
library;

sealed class PlaybackState {
  const PlaybackState();
}

/// Reading the record and walking the stream. The screen draws nothing yet.
class PlaybackLoading extends PlaybackState {
  const PlaybackLoading();
}

/// Ready or playing. One state for both, because the screen differs only by
/// which glyph the single control shows.
class PlaybackReady extends PlaybackState {
  const PlaybackReady({
    required this.title,
    required this.total,
    required this.elapsed,
    required this.playing,
  });

  /// The name, or the duration where there is none — the same rule the record
  /// list's row follows, so there is nothing extra to learn.
  final String title;

  final Duration total;
  final Duration elapsed;
  final bool playing;

  PlaybackReady copyWith({Duration? elapsed, bool? playing}) => PlaybackReady(
    title: title,
    total: total,
    elapsed: elapsed ?? this.elapsed,
    playing: playing ?? this.playing,
  );
}

/// Something did not work. Rendered as the same nothing every failure is.
class PlaybackFailure extends PlaybackState {
  const PlaybackFailure();
}

/// Leaving, for any reason. the record list is where this goes.
class PlaybackClosed extends PlaybackState {
  const PlaybackClosed();
}
