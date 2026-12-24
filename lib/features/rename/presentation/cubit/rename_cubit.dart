/// The rename screen's Cubit.
library;

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/record_ref.dart';
import '../../domain/repositories/rename_repository.dart';
import 'rename_state.dart';

class RenameCubit extends Cubit<RenameState> {
  RenameCubit({required RenameRepository names})
    : _names = names,
      super(const RenameLoading());

  final RenameRepository _names;

  RecordRef? _ref;

  /// The longest name the field may accept, in UTF-8 bytes.
  int get maximumNameBytes => _names.maximumNameBytes;

  /// Opens the naming screen for [ref], seeded with the name it has now.
  Future<void> load(RecordRef ref) async {
    _ref = ref;
    final result = await _names.read(ref);
    // A Cubit closed by `onPause` belongs to a space whose keys are already
    // gone.
    if (isClosed) return;
    result.match(
      (_) => emit(const RenameFailure()),
      (target) =>
          emit(RenameEditing(initialName: target.name, kind: target.kind)),
    );
  }

  /// The confirm control: writes [name] into the session and leaves.
  Future<void> save(String name) async {
    final ref = _ref;
    if (ref == null) {
      emit(const RenameFailure());
      return;
    }
    final result = await _names.rename(ref: ref, name: name);
    if (isClosed) return;
    emit(
      result.match((_) => const RenameFailure(), (_) => const RenameClosed()),
    );
  }

  /// Leaves by the back gesture, writing nothing. A name nobody confirmed is
  /// not a name.
  void leave() {
    if (isClosed) return;
    emit(const RenameClosed());
  }

  /// The name goes with the close, synchronously — the same drop as
  /// `PhotoViewCubit.close`, for the same reason, with the same limit: the old
  /// tree's copy lives until it is rebuilt.
  @override
  Future<void> close() {
    if (!isClosed) emit(const RenameLoading());
    return super.close();
  }
}
