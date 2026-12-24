/// Where a note becomes bytes, and where every cause of failure stops.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/content_record.dart';
import '../../../../core/failure.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../../../core/session/record_ref.dart';
import '../../domain/repositories/note_repository.dart';

class NoteRepositoryImpl implements NoteRepository {
  const NoteRepositoryImpl({required SpaceRepositoryImpl session})
    : _session = session;

  final SpaceRepositoryImpl _session;

  @override
  int get maximumTextBytes => NoteRecord.maximumTextBytes;

  @override
  Future<Either<Failure, String>> read(RecordRef ref) async {
    try {
      final workspace = _session.workspace;
      if (workspace == null) return const Left(failure);

      final wanted = RecordRef(ref.value);
      for (final record in workspace.contentRecords) {
        if (record is! NoteRecord) continue;
        if (RecordRef(record.id) == wanted) return Right(record.text);
      }
      // A reference to a note that is not there is the same failure as every
      // other. It is reachable without a bug: the space can be closed by
      // `onPause` between the list being drawn and the row being tapped.
      return const Left(failure);
    } catch (_) {
      return const Left(failure);
    }
  }

  @override
  Future<Either<Failure, RecordRef>> save({
    required RecordRef? ref,
    required String text,
  }) async {
    try {
      final workspace = _session.workspace;
      if (workspace == null) return const Left(failure);

      final id = ref?.value ?? workspace.newRecordId();
      final stored = workspace.upsertNote(
        id: id,
        text: text,
        now: DateTime.now(),
      );
      if (!stored) return const Left(failure);
      return Right(RecordRef(id));
    } catch (_) {
      return const Left(failure);
    }
  }
}
