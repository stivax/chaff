/// The recording screen's one job: a recording, from tap to tap.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';

abstract interface class RecordingRepository {
  /// Returns the user's own answer, which is not a failure cause.
  Future<bool> requestMicrophone();

  /// Begins. A failure is the one [Failure], as everywhere above `data`.
  Future<Either<Failure, Unit>> start();

  /// Ends, and puts the recording into the session.
  Future<Either<Failure, Unit>> stop();

  /// Keeps what has been recorded, on an interruption.
  Future<bool> keep();

  /// Abandons a recording in progress without storing it.
  Future<void> discard();
}
