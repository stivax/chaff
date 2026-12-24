/// The note screen's states.
library;

sealed class NoteState {
  const NoteState();
}

/// Reading an existing note. No indicator: the read is from memory.
class NoteLoading extends NoteState {
  const NoteLoading();
}

/// View mode — where an existing note opens.
class NoteViewing extends NoteState {
  const NoteViewing(this.text);

  final String text;
}

/// Edit mode — where a new note opens, and where the view control goes.
class NoteEditing extends NoteState {
  const NoteEditing(this.initialText);

  /// The text the field was given, never the text it now holds.
  final String initialText;
}

/// Something did not work. Rendered as the same nothing every failure is.
class NoteFailure extends NoteState {
  const NoteFailure();
}

/// The editor is done and the note is in the session. the record list is where
/// this goes — not "saved to disk", which happens when the space closes.
class NoteClosed extends NoteState {
  const NoteClosed();
}
