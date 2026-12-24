/// Where a stored photograph becomes bytes, and where every cause of failure
/// stops.
library;

import 'dart:typed_data';

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/content_record.dart';
import '../../../../core/failure.dart';
import '../../../../core/session/record_ref.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../domain/repositories/photo_view_repository.dart';

class PhotoViewRepositoryImpl implements PhotoViewRepository {
  const PhotoViewRepositoryImpl({required SpaceRepositoryImpl session})
    : _session = session;

  final SpaceRepositoryImpl _session;

  @override
  Future<Either<Failure, Uint8List>> open(RecordRef ref) async {
    try {
      final workspace = _session.workspace;
      if (workspace == null) return const Left(failure);

      final record = _recordFor(ref);
      if (record == null) return const Left(failure);

      final bytes = await workspace.readObject(record);
      if (bytes == null) return const Left(failure);
      return Right(bytes);
    } catch (_) {
      return const Left(failure);
    }
  }

  PhotoRecord? _recordFor(RecordRef ref) {
    final workspace = _session.workspace;
    if (workspace == null) return null;
    final wanted = RecordRef(ref.value);
    for (final record in workspace.contentRecords) {
      if (record is! PhotoRecord) continue;
      // A reference to a photograph that is not there is the same failure as
      // every other, and it is reachable without a bug: the space can be closed
      // by `onPause` between the list being drawn and the row tapped.
      if (RecordRef(record.id) == wanted) return record;
    }
    return null;
  }
}
