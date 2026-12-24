/// Where a stored recording becomes sound, and where every cause of failure
/// stops.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/content_record.dart';
import '../../../../core/failure.dart';
import '../../../../core/platform/adts.dart';
import '../../../../core/platform/audio_playback.dart';
import '../../../../core/session/record_ref.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../../../core/space/space_workspace.dart';
import '../../domain/repositories/playback_repository.dart';

class PlaybackRepositoryImpl implements PlaybackRepository {
  PlaybackRepositoryImpl({
    required SpaceRepositoryImpl session,
    required AudioPlayback player,
  }) : _session = session,
       _player = player;

  final SpaceRepositoryImpl _session;
  final AudioPlayback _player;

  /// Rises on every [stop] and on every new [play], so a feed loop that is
  /// mid-extent when the user leaves stops reading rather than finishing.
  int _generation = 0;

  /// Where the current playback starts inside the recording.
  Duration _origin = Duration.zero;

  /// The session the positions stream reports, once [play] has one.
  int _liveSession = -1;

  @override
  Stream<Duration> get positions => _player.events
      .where(
        (event) => event is PlaybackPosition && event.session == _liveSession,
      )
      .cast<PlaybackPosition>()
      .map((event) => _origin + event.elapsed);

  @override
  Future<Either<Failure, PlaybackSubject>> open(RecordRef ref) async {
    try {
      final record = _recordFor(ref);
      if (record == null) return const Left(failure);
      return Right(
        PlaybackSubject(
          total: Duration(milliseconds: record.durationMs),
          name: record.name,
        ),
      );
    } catch (_) {
      return const Left(failure);
    }
  }

  @override
  Future<Either<Failure, Unit>> play(
    RecordRef ref, {
    Duration from = Duration.zero,
  }) async {
    final generation = ++_generation;
    try {
      final workspace = _session.workspace;
      final record = _recordFor(ref);
      if (workspace == null || record == null) return const Left(failure);

      // The whole stream is walked before a byte is played, and it is walked
      // one block at a time.
      final frames = await _walk(workspace, record, generation);
      if (frames == null || generation != _generation) {
        return const Left(failure);
      }

      // The stream and the record must describe one recording. `AudioBridge`
      // derives each ADTS header from the stored `csd`, so a disagreement here
      // means bytes that belong to something else — the shape a decrypt landing
      // on a wrong block would take.
      if (!_sameBytes(frames.parameters.codecConfig, record.codecConfig)) {
        return const Left(failure);
      }

      final skip = _frameAt(
        frames,
        from,
        Duration(milliseconds: record.durationMs),
      );
      if (skip == null) return const Left(failure);

      // Subscribed before the decoder starts, and cancellable. A short
      // recording can finish before a listener attached afterwards would see
      // the event.
      _origin = Duration(
        microseconds:
            skip * aacSamplesPerFrame * 1000000 ~/ frames.parameters.sampleRate,
      );

      final ended = Completer<void>();
      // The ending this playback waits for is its own.
      var mySession = -1;
      final endedWatch = _player.events.listen((event) {
        if (event is PlaybackEnded &&
            event.session == mySession &&
            !ended.isCompleted) {
          ended.complete();
        }
      });

      try {
        final started = await _player.start(codecConfig: record.codecConfig);
        if (started < 0) {
          return const Left(failure);
        }
        mySession = started;
        _liveSession = started;
        if (generation != _generation) {
          await _player.stop();
          return const Left(failure);
        }

        await _feed(workspace, record, frames, skip, generation);
        if (generation != _generation) return const Right(unit);

        // Feeding is not playing, and conflating them is what put the screen
        // out of step with the sound. The queue holds seconds of audio and
        // `AudioTrack` holds more, so the last unit is handed over well before
        // it is heard.
        await ended.future.timeout(
          Duration(milliseconds: record.durationMs) +
              const Duration(seconds: 10),
          onTimeout: () {},
        );
        return const Right(unit);
      } finally {
        unawaited(endedWatch.cancel());
      }
    } catch (_) {
      // Includes the `FormatException` a short or undecryptable object throws
      // out of `readObjectStream` — which is the point of it throwing rather
      // than ending: a clean end would have played a truncated recording as
      // though it were whole.
      await _player.stop();
      return const Left(failure);
    }
  }

  @override
  Future<void> stop() async {
    _generation++;
    _liveSession = -1;
    await _player.stop();
  }

  AudioRecord? _recordFor(RecordRef ref) {
    final workspace = _session.workspace;
    if (workspace == null) return null;
    final wanted = RecordRef(ref.value);
    for (final record in workspace.contentRecords) {
      if (record is! AudioRecord) continue;
      // A reference to a recording that is not there is the same failure as
      // every other, and it is reachable without a bug: the space can be closed
      // by `onPause` between the list being drawn and the row tapped.
      if (RecordRef(record.id) == wanted) return record;
    }
    return null;
  }

  /// Reads the object through once, collecting frame boundaries and nothing
  /// else. One block is in memory at a time.
  Future<AdtsStream?> _walk(
    SpaceWorkspace workspace,
    AudioRecord record,
    int generation,
  ) async {
    // The scan lives in `adts.dart`.
    final scanner = AdtsScanner();
    final frames = <AdtsFrame>[];
    var refused = false;

    await for (final chunk in workspace.readObjectStream(record)) {
      if (generation != _generation) return null;
      if (refused) continue;
      final found = scanner.add(chunk);
      if (found == null) {
        refused = true;
        continue;
      }
      frames.addAll(found);
    }
    if (refused) return null;

    // Anything still pending is a truncated final frame — the same refusal
    // `parseAdts` makes, for the same reason: a damaged recording must not play
    // as though it were whole.
    if (!scanner.isComplete) return null;
    final parameters = scanner.parameters;
    if (parameters == null || frames.isEmpty) return null;
    return AdtsStream(parameters: parameters, frames: frames);
  }

  /// The index of the frame containing [at], or `null` if it is past the end of
  /// the recording — which is not the same as past the end of the frame table.
  int? _frameAt(AdtsStream stream, Duration at, Duration total) {
    if (at <= Duration.zero) return 0;
    if (at > total) return null;
    final rate = stream.parameters.sampleRate;
    final index = at.inMicroseconds * rate ~/ (aacSamplesPerFrame * 1000000);
    if (index < 0) return null;
    return index >= stream.frames.length ? stream.frames.length - 1 : index;
  }

  /// Re-reads from the chosen frame and feeds the decoder, respecting the room
  /// the bridge reports.
  Future<void> _feed(
    SpaceWorkspace workspace,
    AudioRecord record,
    AdtsStream stream,
    int firstFrame,
    int generation,
  ) async {
    final start = stream.frames[firstFrame].offset;
    final carry = BytesBuilder();
    var consumed = start;
    var next = firstFrame;

    await for (final chunk in workspace.readObjectStream(
      record,
      fromByte: start,
    )) {
      if (generation != _generation) return;
      carry.add(chunk);
      final window = carry.takeBytes();
      var offset = 0;
      final units = <Uint8List>[];
      while (next < stream.frames.length) {
        final frame = stream.frames[next];
        final at = frame.offset - consumed - offset;
        if (at < 0) return;
        if (offset + at + frame.length > window.length) break;
        units.add(
          Uint8List.sublistView(
            window,
            offset + at + adtsHeaderBytes,
            offset + at + frame.length,
          ),
        );
        offset += at + frame.length;
        next++;
      }
      consumed += offset;
      if (offset < window.length) {
        carry.add(Uint8List.sublistView(window, offset));
      }

      // Every unit is re-offered until it is taken.
      var fed = 0;
      while (fed < units.length) {
        // `-1` is the bridge saying there is no session any more, which is how
        // a stop landing mid-stream reaches this loop rather than being
        // discovered by writing into nothing.
        final accepted = await _player.feed(units.sublist(fed));
        if (accepted < 0) return;
        if (generation != _generation) return;
        fed += accepted;
        if (accepted == 0) {
          // The queue is full and the decoder has not drained yet. Yield rather
          // than spin: this loop is the only thing between the container and
          // the codec, and a busy wait here would compete with the thread it is
          // waiting for.
          await Future<void>.delayed(const Duration(milliseconds: 10));
          if (generation != _generation) return;
        }
      }
    }

    if (generation != _generation) return;
    await _player.endOfStream();
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
