/// What the rename screen is naming: a kind and the name it carries now.
library;

/// The three kinds a record can be, as this screen needs them.
enum RenameKind { note, audio, photo }

class RenameTarget {
  const RenameTarget({required this.kind, required this.name});

  final RenameKind kind;

  /// The name the record carries now, or `''` when it has none.
  final String name;
}
