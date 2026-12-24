/// The seam between `presentation` and everything that touches bytes.
library;

import 'package:fpdart/fpdart.dart';

import '../failure.dart';
import 'space_session_handle.dart';

/// The mapping is one `switch` in [SpaceRepositoryImpl.create].
enum SpaceClass { ordinary, burn }

abstract interface class SpaceRepository {
  /// `OPEN_SPACE`. A tap on the confirm control.
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret);

  /// `CREATE_SPACE`. A long press on the same control.
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  });

  /// Zeroes every key of the currently open space, if any.
  Future<void> closeSpace({bool commit = true});
}
