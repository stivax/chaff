/// The rename screen's states.
library;

import '../../domain/entities/rename_target.dart';

sealed class RenameState {
  const RenameState();
}

/// Reading the record's current name. The screen draws nothing yet.
class RenameLoading extends RenameState {
  const RenameLoading();
}

/// The field, seeded with the name the record has now — `''` when it has none —
/// and the kind whose glyph sits beside it.
class RenameEditing extends RenameState {
  const RenameEditing({required this.initialName, required this.kind});

  final RenameKind kind;

  /// The name the field was given, never the name it now holds. Rebuilding from
  /// live keystrokes would move the cursor under the user's fingers on every
  /// frame; the field owns its own value and hands it back when the control is
  /// pressed.
  final String initialName;
}

/// Something did not work. Rendered as the same nothing every failure is.
class RenameFailure extends RenameState {
  const RenameFailure();
}

/// Done, by confirming or by the back gesture. the record list is where this
/// goes.
class RenameClosed extends RenameState {
  const RenameClosed();
}
