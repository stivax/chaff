/// The note screen's Cubit.
library;

import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/record_ref.dart';
import '../../domain/repositories/note_repository.dart';
import 'note_state.dart';

class NoteCubit extends Cubit<NoteState> {
  NoteCubit({required NoteRepository notes})
    : _notes = notes,
      super(const NoteLoading());

  final NoteRepository _notes;

  RecordRef? _ref;

  String _text = '';

  /// The field's current value, as the page last reported it — `null` when
  /// nothing is being typed (view mode, or before the field exists).
  String? _draft;

  /// The largest note the field may accept, in UTF-8 bytes.
  int get maximumTextBytes => _notes.maximumTextBytes;

  /// Opens [ref] in view mode, or an empty editor when it is `null`.
  Future<void> load(RecordRef? ref) async {
    _ref = ref;
    _draft = null;
    if (ref == null) {
      _text = '';
      emit(const NoteEditing(''));
      return;
    }
    final result = await _notes.read(ref);
    // A Cubit closed by `onPause` belongs to a space whose keys are already
    // gone.
    if (isClosed) return;
    result.match((_) => emit(const NoteFailure()), (text) {
      _text = text;
      emit(NoteViewing(text));
    });
  }

  /// The view control: view mode → edit mode, seeded with the shown text.
  void beginEdit() {
    if (state is! NoteViewing) return;
    emit(NoteEditing(_text));
  }

  /// The save control: buffers [text] into the session and returns to view
  /// mode. It does not leave the screen.
  Future<void> save(String text) async {
    _draft = null;
    _text = text;
    if (text.trim().isNotEmpty) {
      final result = await _notes.save(ref: _ref, text: text);
      if (isClosed) return;
      final saved = result.match<RecordRef?>((_) => null, (ref) => ref);
      if (saved == null) {
        emit(const NoteFailure());
        return;
      }
      _ref = saved;
    }
    if (isClosed) return;
    emit(NoteViewing(text));
  }

  /// Every keystroke, reported by the page so the shell can reach the text on a
  /// path the page never sees. Deliberately no emit: the field owns its own
  /// value, and a state per keystroke would move the cursor on every frame.
  void draftChanged(String text) => _draft = text;

  /// Synchronous where it matters. The shell calls this before `close()`
  /// commits, without awaiting either; that ordering is safe only because
  /// `NoteRepositoryImpl.save` writes into the workspace before its first
  /// suspension — it has none.
  void bufferDraft() {
    final draft = _draft;
    // Nothing new to keep: not typing, or the text the session already holds.
    if (draft == null || draft == _text || draft.trim().isEmpty) return;
    unawaited(
      _notes.save(ref: _ref, text: draft).then((result) {
        if (isClosed) return;
        result.match((_) {}, (ref) => _ref = ref);
      }),
    );
  }

  /// Leaves the editor from view mode, buffering nothing: there is nothing
  /// unsaved to buffer — view mode cannot change the text, and what it shows is
  /// already in the session (read from it, or put there by [save]).
  void leaveView() {
    emit(const NoteClosed());
  }

  /// Leaves the editor from edit mode, buffering [text] into the session.
  Future<void> leave(String text) async {
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) {
      final result = await _notes.save(ref: _ref, text: text);
      if (isClosed) return;
      // A failed save is not reported and not retried.
      result.match((_) {}, (ref) => _ref = ref);
    }
    if (isClosed) return;
    emit(const NoteClosed());
  }
}
