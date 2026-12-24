/// Naming one record.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/session/record_ref.dart';
import '../entities/rename_target.dart';

abstract interface class RenameRepository {
  /// The record being named: its kind, and the name it carries now.
  Future<Either<Failure, RenameTarget>> read(RecordRef ref);

  /// Renames [ref] inside the open session. An empty [name] clears the name and
  /// the row returns to its default label.
  Future<Either<Failure, void>> rename({
    required RecordRef ref,
    required String name,
  });

  /// The longest name a record can carry, in UTF-8 bytes.
  int get maximumNameBytes;
}
