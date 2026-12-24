/// One row of the record list's list.
library;

import '../../../../core/session/record_ref.dart';

/// What a record is. The three capture actions of the record list, and nothing
/// else.
enum RecordKind { note, audio, photo }

class SpaceRecord {
  const SpaceRecord({
    required this.ref,
    required this.kind,
    required this.createdAt,
    required this.preview,
    this.name = '',
    this.duration,
  });

  /// Not an identity and not a block index — see [RecordRef].
  final RecordRef ref;

  final RecordKind kind;
  final DateTime createdAt;

  final String preview;

  /// The user's own name for this record, or `''`.
  final String name;

  /// Audio length, shown in place of a preview. `null` for other kinds.
  final Duration? duration;
}
