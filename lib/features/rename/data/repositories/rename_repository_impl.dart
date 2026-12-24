/// Where a name is written into the open session, and where every cause of
/// failure stops.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/content_record.dart';
import '../../../../core/failure.dart';
import '../../../../core/session/record_ref.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../domain/entities/rename_target.dart';
import '../../domain/repositories/rename_repository.dart';

class RenameRepositoryImpl implements RenameRepository {
  const RenameRepositoryImpl({required SpaceRepositoryImpl session})
    : _session = session;

  final SpaceRepositoryImpl _session;

  @override
  int get maximumNameBytes => ContentRecord.maximumNameBytes;

  @override
  Future<Either<Failure, RenameTarget>> read(RecordRef ref) async {
    try {
      final record = _recordFor(ref);
      if (record == null) return const Left(failure);
      return Right(RenameTarget(kind: _kindOf(record), name: record.name));
    } catch (_) {
      return const Left(failure);
    }
  }

  /// `core`'s record becomes this feature's own kind — the mapping is the
  /// boundary, exactly as `RecordRepositoryImpl` does it for the record list's
  /// list. Nothing below `data` crosses: no id, no extents, no byte length.
  RenameKind _kindOf(ContentRecord record) => switch (record) {
    NoteRecord() => RenameKind.note,
    AudioRecord() => RenameKind.audio,
    PhotoRecord() => RenameKind.photo,
  };

  @override
  Future<Either<Failure, void>> rename({
    required RecordRef ref,
    required String name,
  }) async {
    try {
      final workspace = _session.workspace;
      if (workspace == null) return const Left(failure);

      final renamed = workspace.renameRecord(id: ref.value, name: name);
      // All three are the same failure here, and none of them says which.
      if (!renamed) return const Left(failure);
      return const Right(null);
    } catch (_) {
      return const Left(failure);
    }
  }

  /// The record [ref] names, of any kind.
  ContentRecord? _recordFor(RecordRef ref) {
    final workspace = _session.workspace;
    if (workspace == null) return null;
    for (final record in workspace.contentRecords) {
      if (RecordRef(record.id) == ref) return record;
    }
    return null;
  }
}
