/// The recording screen's Cubit.
library;

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/repositories/recording_repository.dart';
import 'audio_state.dart';

class AudioCubit extends Cubit<AudioState> {
  AudioCubit({required RecordingRepository recordings})
    : _recordings = recordings,
      super(const AudioPreparing());

  final RecordingRepository _recordings;

  Timer? _ticker;
  DateTime? _startedAt;

  /// Asks for the microphone and begins.
  Future<void> begin() async {
    if (!await _recordings.requestMicrophone()) {
      if (isClosed) return;
      emit(const AudioClosed());
      return;
    }
    final started = await _recordings.start();
    if (isClosed) return;
    started.match((_) => emit(const AudioClosed()), (_) => _run());
  }

  void _run() {
    _startedAt = DateTime.now();
    emit(const AudioRecording(Duration.zero));
    // One second, not sixteen frames a second.
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (isClosed) return;
      final since = _startedAt;
      if (since == null) return;
      emit(AudioRecording(DateTime.now().difference(since)));
    });
  }

  /// Instantaneous by construction.
  Future<void> stop() async {
    // The control is inert once the screen is leaving, and a guard in the
    // widget alone is a guard a rebuild or a stray gesture can walk around —
    // the same reasoning `CameraCubit.capture` records for the shutter.
    if (state is! AudioRecording) return;
    _stopTicker();
    final stored = await _recordings.stop();
    if (isClosed) return;
    // Stored or not, the screen leaves the same way.
    emit(AudioClosed(kept: stored.isRight()));
  }

  /// The interruption that keeps what was recorded.
  void keep() {
    _stopTicker();
    unawaited(_recordings.keep());
  }

  /// Leaving without keeping it — backgrounding, or the back gesture.
  Future<void> abandon() async {
    _stopTicker();
    await _recordings.discard();
    if (isClosed) return;
    emit(const AudioClosed());
  }

  void _stopTicker() {
    _ticker?.cancel();
    _ticker = null;
    _startedAt = null;
  }

  /// Releases the microphone.
  @override
  Future<void> close() async {
    _stopTicker();
    await _recordings.discard();
    return super.close();
  }
}
