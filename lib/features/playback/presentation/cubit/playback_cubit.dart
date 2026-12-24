/// The playback screen's Cubit.
library;

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/record_ref.dart';
import '../../domain/repositories/playback_repository.dart';
import 'playback_state.dart';

class PlaybackCubit extends Cubit<PlaybackState> {
  PlaybackCubit({required PlaybackRepository playback})
    : _playback = playback,
      super(const PlaybackLoading());

  final PlaybackRepository _playback;
  StreamSubscription<Duration>? _positions;
  RecordRef? _ref;

  /// The repository reports a stop landing mid-walk as `Left(failure)` —
  /// correct, since that playback never made a sound — and a stop landing
  /// mid-feed as `Right(unit)`.
  int _generation = 0;

  /// Whether the last playback ran to the end of the recording.
  bool _finished = false;

  /// Whether the finger owns the marker.
  bool _scrubbing = false;

  Future<void> load(RecordRef ref) async {
    _ref = ref;
    final opened = await _playback.open(ref);
    if (isClosed) return;
    opened.match((_) => emit(const PlaybackFailure()), (subject) {
      emit(
        PlaybackReady(
          // The name, or the duration where there is none.
          title: subject.name.isEmpty ? _mmss(subject.total) : subject.name,
          total: subject.total,
          elapsed: Duration.zero,
          playing: false,
        ),
      );
      _positions = _playback.positions.listen(_onPosition);
    });
  }

  Future<void> play({Duration? from}) async {
    final ready = state;
    if (ready is! PlaybackReady) return;
    final ref = _ref;
    if (ref == null) return;

    // A press after the recording finished replays it from the start.
    final start = from ?? (_finished ? Duration.zero : ready.elapsed);
    _finished = false;
    _scrubbing = false;

    final generation = ++_generation;
    emit(ready.copyWith(playing: true, elapsed: start));
    final played = await _playback.play(ref, from: start);
    // The answer is applied only if it is still this playback's. Anything else
    // — a stop, a seek, a second press — has already put the screen where it
    // belongs.
    if (isClosed || generation != _generation) return;
    played.match((_) => emit(const PlaybackFailure()), (_) {
      // The position returns to the start.
      _finished = true;
      final current = state;
      if (current is PlaybackReady) {
        emit(current.copyWith(playing: false, elapsed: Duration.zero));
      }
    });
  }

  Future<void> stop() async {
    _generation++;
    _scrubbing = false;
    await _playback.stop();
    if (isClosed) return;
    final current = state;
    if (current is PlaybackReady) emit(current.copyWith(playing: false));
  }

  /// Moves the marker while the finger is down, and nothing else.
  void scrub(Duration to) {
    final current = state;
    if (current is! PlaybackReady) return;
    _finished = false;
    _scrubbing = true;
    emit(current.copyWith(elapsed: _clamp(to, current.total)));
  }

  /// Moves playback to [to], on the release of a drag.
  Future<void> seek(Duration to) async {
    final current = state;
    if (current is! PlaybackReady) return;
    final clamped = _clamp(to, current.total);
    _finished = false;
    _scrubbing = false;
    _generation++;
    if (!current.playing) {
      emit(current.copyWith(elapsed: clamped));
      return;
    }
    await _playback.stop();
    if (isClosed) return;
    await play(from: clamped);
  }

  /// Jumps by [delta] — the ±5 s controls beside the play control.
  Future<void> skip(Duration delta) async {
    final current = state;
    if (current is! PlaybackReady) return;
    await seek(current.elapsed + delta);
  }

  static Duration _clamp(Duration to, Duration total) =>
      to < Duration.zero ? Duration.zero : (to > total ? total : to);

  /// Leaves the screen. The sound stops first.
  Future<void> leave() async {
    _generation++;
    _scrubbing = false;
    await _playback.stop();
    if (isClosed) return;
    emit(const PlaybackClosed());
  }

  void _onPosition(Duration elapsed) {
    if (isClosed) return;
    final current = state;
    // Only while playing, and only while the finger is off the marker.
    if (current is PlaybackReady && current.playing && !_scrubbing) {
      emit(current.copyWith(elapsed: elapsed));
    }
  }

  @override
  Future<void> close() async {
    // The one teardown line, and here it is the sound.
    final stopping = _playback.stop();
    if (!isClosed) emit(const PlaybackLoading());
    final closing = super.close();
    await stopping;
    unawaited(_positions?.cancel());
    return closing;
  }

  static String _mmss(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}
