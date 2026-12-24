/// Attaching and removing a duress secret on the open space — the duress
/// screen's seam.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';

abstract interface class DuressRepository {
  /// Attaches [secret] as a duress secret of the open space. Not durable until
  /// the sitting commits: the root is queued in the session and reaches the
  /// disk when the user leaves the space, like everything else they did.
  Future<Either<Failure, Unit>> add(List<int> secret);

  /// Removes [secret] from the open space's duress secrets, if it is one.
  /// Reports nothing, on every path, including a thrown one.
  Future<void> remove(List<int> secret);
}
