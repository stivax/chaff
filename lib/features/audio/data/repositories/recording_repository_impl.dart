/// Where the microphone meets the session, and where every cause stops.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/platform/capture.dart';
import '../../../../core/space/space_workspace.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../domain/repositories/recording_repository.dart';

class RecordingRepositoryImpl implements RecordingRepository {
  RecordingRepositoryImpl({
    required SpaceRepositoryImpl session,
    required AudioCapture capture,
    required CapturePermissions permissions,
  }) : _session = session,
       _capture = capture,
       _permissions = permissions;

  final SpaceRepositoryImpl _session;
  final AudioCapture _capture;
  final CapturePermissions _permissions;

  AudioSink? _sink;
  StreamSubscription<AudioChunk>? _chunks;

  /// Completes when the platform ends the frame stream.
  Completer<void>? _ended;

  /// Whether a chunk that arrives now may still be sealed.
  bool _accepting = false;

  /// The one finish in flight, from [stop] or [keep], whichever came first.
  Future<bool>? _finishing;

  /// How long a finish waits for the microphone and the tail together.
  static const Duration finishLimit = Duration(milliseconds: 2500);

  Uint8List? _codecConfig;

  @override
  Future<bool> requestMicrophone() =>
      _permissions.request(CapturePermission.microphone);

  @override
  Future<Either<Failure, Unit>> start() async {
    try {
      final workspace = _session.workspace;
      if (workspace == null || _sink != null || _finishing != null) {
        return const Left(failure);
      }

      final sink = workspace.beginAudio(
        id: workspace.newRecordId(),
        now: DateTime.now(),
      );
      _sink = sink;
      _codecConfig = null;
      _accepting = true;
      final ended = _ended = Completer<void>();

      // Subscribed before `start`, and that ordering is load-bearing. The
      // encoder emits `csd-0` first and almost at once; a listener attached
      // afterwards can miss it, and a recording without it cannot be decoded at
      // all.
      _chunks = _capture.chunks.listen(
        (chunk) {
          if (!_accepting) return;
          if (chunk.isCodecConfig) {
            _codecConfig = chunk.bytes;
            return;
          }
          // A chunk that cannot be placed ends the recording quietly —
          // `AudioSink` refuses to produce a record after that, which is the safe
          // direction: a record naming an interrupted recording fails at
          // playback.
          sink.append(chunk.bytes);
        },
        onDone: () {
          if (!ended.isCompleted) ended.complete();
        },
      );

      if (!await _capture.start()) {
        await discard();
        return const Left(failure);
      }
      return const Right(unit);
    } catch (_) {
      await discard();
      return const Left(failure);
    }
  }

  @override
  Future<Either<Failure, Unit>> stop() async {
    if (_sink == null && _finishing == null) return const Left(failure);
    return await _finish() ? const Right(unit) : const Left(failure);
  }

  /// — the same finish as [stop], and the commit waits for it.
  @override
  Future<bool> keep() => _finish();

  /// The one finish, joined by whoever arrives second.
  Future<bool> _finish() {
    final running = _finishing;
    if (running != null) return running;
    final sink = _sink;
    if (sink == null) return Future<bool>.value(false);
    final done = _finishing = _finishOnce(sink);
    // Against the sink's own session, never whichever is open now.
    _session.holdCommitFor(sink.workspace, done);
    return done;
  }

  Future<bool> _finishOnce(AudioSink sink) async {
    final clock = Stopwatch()..start();
    final ended = _ended;
    var duration = Duration.zero;
    var sawEnd = false;
    try {
      // The microphone first.
      duration = await _capture.stop().timeout(
        finishLimit,
        onTimeout: () => Duration.zero,
      );
      // The stream's end, not a guess at it. The bridge posts `endOfStream`
      // after the encoder's flush, behind the last frame.
      final left = finishLimit - clock.elapsed;
      if (ended != null && left > Duration.zero) {
        sawEnd = await ended.future
            .then((_) => true)
            .timeout(left, onTimeout: () => false);
      }
    } catch (_) {
      // Every cause is one event below here as well; what follows still
      // releases the stream and decides about the record.
    }

    // Nothing more is sealed from here, and the cancel is not waited for before
    // the record.
    _accepting = false;
    final cancelling = _chunks?.cancel();
    _chunks = null;
    _ended = null;

    final csd = _codecConfig;
    _codecConfig = null;
    var stored = false;
    try {
      if (csd == null || csd.isEmpty) {
        // No `csd-0` means an undecodable recording.
        sink.finish(durationMs: 0, codecConfig: Uint8List(0));
      } else {
        final ms = sawEnd && duration > Duration.zero
            ? duration.inMilliseconds
            : sink.recordedMs;
        stored = sink.finish(durationMs: ms, codecConfig: csd);
      }
    } catch (_) {
      // A sink already finished, or a seal that threw: one event, no cause.
      stored = false;
    }
    _sink = null;
    _finishing = null;
    // The cleanup, bounded and detached from the result: the hold completes
    // with the record, not with the platform's answer to a cancel.
    unawaited(_settle(cancelling));
    return stored;
  }

  static Future<void> _settle(Future<void>? cancelling) async {
    if (cancelling == null) return;
    try {
      await cancelling.timeout(finishLimit);
    } catch (_) {
      // A teardown that throws or hangs leaves nothing this class still holds.
    }
  }

  @override
  Future<void> discard() async {
    // A finish in flight is not this method's to undo. `close()` calls here on
    // every path, right behind [keep] and behind a pressed stop.
    final running = _finishing;
    if (running != null) {
      await running;
      return;
    }
    final sink = _sink;
    _sink = null;
    _codecConfig = null;
    _accepting = false;
    _ended = null;
    // The microphone before the subscription.
    final stopped = _capture.stop();
    try {
      await _chunks?.cancel();
    } catch (_) {
      // A teardown that throws is a teardown that leaves the stream open.
    }
    _chunks = null;
    try {
      await stopped;
    } catch (_) {
      // The recorder must be released whatever happened.
    }
    // A sink that is never finished leaves blocks written and no record naming
    // them. They belong to the space, nothing points at them, and the next
    // session sees them as ballast.
    try {
      sink?.finish(durationMs: 0, codecConfig: Uint8List(0));
    } catch (_) {
      // Already finished.
    }
  }
}
