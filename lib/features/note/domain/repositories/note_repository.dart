/// Reading and writing one note.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/session/record_ref.dart';

abstract interface class NoteRepository {
  /// The text of an existing note. A failure is the one [Failure].
  Future<Either<Failure, String>> read(RecordRef ref);

  /// Buffers a note into the open session.
  Future<Either<Failure, RecordRef>> save({
    required RecordRef? ref,
    required String text,
  });

  /// The largest note that can be stored, in UTF-8 bytes.
  int get maximumTextBytes;
}
