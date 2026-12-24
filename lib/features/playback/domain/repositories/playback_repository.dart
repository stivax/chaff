/// Playing one recording back.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/session/record_ref.dart';

/// What the playback screen needs to draw before a single byte is decoded.
class PlaybackSubject {
  const PlaybackSubject({required this.total, required this.name});

  /// The recording's length, as the `AUDIO` record stores it.
  final Duration total;

  /// The user's own name for it, or `''`.
  final String name;
}

abstract interface class PlaybackRepository {
  /// What the screen draws, or the one [Failure].
  Future<Either<Failure, PlaybackSubject>> open(RecordRef ref);

  /// Starts playing [ref] from [from]. Completes when playback ends.
  Future<Either<Failure, Unit>> play(RecordRef ref, {Duration from});

  /// Stops immediately. Safe to call when nothing is playing.
  Future<void> stop();

  /// Position updates, in the order they arrive.
  Stream<Duration> get positions;
}
