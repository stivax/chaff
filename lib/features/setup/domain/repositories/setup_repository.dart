/// What the setup flow needs from below `data`, and nothing about how.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/setup_settings.dart';
import '../../../../core/failure.dart';

abstract interface class SetupRepository {
  /// One figure per entry of `containerSizes`, positionally aligned. A failed
  /// probe is `null`, never an error.
  Future<Map<int, Duration?>> estimates();

  /// Writes the choices, then builds the container.
  Future<Either<Failure, Unit>> install({
    required int sizeBytes,
    required bool armDestruction,
    required LongPressMode longPress,
    required QuickExitMode quickExit,
  });
}
