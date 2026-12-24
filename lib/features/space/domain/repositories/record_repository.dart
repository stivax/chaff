/// Reading a space's records.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../entities/space_record.dart';

abstract interface class RecordRepository {
  /// Newest first. A failure is the one [Failure], as everywhere above `data`.
  Future<Either<Failure, List<SpaceRecord>>> records();

  /// Whether the space's own free stock can keep a new capture of [kind].
  bool captureAllowed(RecordKind kind);
}
