/// The camera screen's one job: a photograph, from tap to record.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/platform/capture.dart';

abstract interface class CameraRepository {
  /// The user's own answer, which is not a failure cause — see the same note on
  /// `RecordingRepository.requestMicrophone`.
  Future<bool> requestCamera();

  /// Binds the camera and returns what the viewfinder draws and the shape to
  /// draw it in.
  Future<Either<Failure, CameraBinding>> open();

  /// Front ↔ back.
  Future<Either<Failure, CameraBinding>> flip();

  /// The display's rotation right now, in degrees, or `null` when the platform
  /// does not answer.
  Future<int?> displayRotation();

  /// Takes one picture and puts it into the session.
  Future<Either<Failure, Unit>> capture();

  /// Whether the space can house one more photograph.
  bool roomForAnother();

  /// Unbinds. Safe when nothing is open.
  Future<void> close();
}
