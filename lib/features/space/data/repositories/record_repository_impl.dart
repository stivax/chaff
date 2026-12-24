/// Reads the open space's records and drops everything `presentation` may not
/// see.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/content_record.dart';
import '../../../../core/failure.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../../../core/session/record_ref.dart';
import '../../../../core/space/space_workspace.dart' show CaptureKind;
import '../../domain/entities/space_record.dart';
import '../../domain/repositories/record_repository.dart';

class RecordRepositoryImpl implements RecordRepository {
  const RecordRepositoryImpl({required SpaceRepositoryImpl session})
    : _session = session;

  final SpaceRepositoryImpl _session;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async {
    try {
      // The session's own record stream, not a fresh walk of the chain.
      final workspace = _session.workspace;
      if (workspace == null) return const Left(failure);

      final out = <SpaceRecord>[];
      for (final parsed in workspace.contentRecords) {
        out.add(switch (parsed) {
          NoteRecord(:final id, :final created, :final text, :final name) =>
            SpaceRecord(
              ref: RecordRef(id),
              kind: RecordKind.note,
              createdAt: DateTime.fromMillisecondsSinceEpoch(created),
              preview: text.split('\n').first,
              name: name,
            ),
          AudioRecord(
            :final id,
            :final created,
            :final durationMs,
            :final name,
          ) =>
            SpaceRecord(
              ref: RecordRef(id),
              kind: RecordKind.audio,
              createdAt: DateTime.fromMillisecondsSinceEpoch(created),
              preview: '',
              name: name,
              duration: Duration(milliseconds: durationMs),
            ),
          PhotoRecord(:final id, :final created, :final name) => SpaceRecord(
            ref: RecordRef(id),
            kind: RecordKind.photo,
            createdAt: DateTime.fromMillisecondsSinceEpoch(created),
            preview: '',
            name: name,
          ),
        });
      }

      // Sorted here rather than relied on from the chain: the chain's order is
      // the order records were appended, and an edit deliberately does not move
      // a note's `created`, so the stream's order and the screen's order are
      // two different things.
      out.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return Right(out);
    } catch (_) {
      return const Left(failure);
    }
  }

  @override
  bool captureAllowed(RecordKind kind) {
    final workspace = _session.workspace;
    // Fail-open, and that is a decision about direction.
    if (workspace == null) return true;
    return switch (kind) {
      RecordKind.note => true,
      RecordKind.audio => workspace.canKeep(CaptureKind.audio),
      RecordKind.photo => workspace.canKeep(CaptureKind.photo),
    };
  }
}
