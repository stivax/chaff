/// The photo viewer's Cubit.
library;

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/record_ref.dart';
import '../../domain/repositories/photo_view_repository.dart';
import 'photo_view_state.dart';

class PhotoViewCubit extends Cubit<PhotoViewState> {
  PhotoViewCubit({required PhotoViewRepository photos})
    : _photos = photos,
      super(const PhotoViewLoading());

  final PhotoViewRepository _photos;

  Future<void> load(RecordRef ref) async {
    final opened = await _photos.open(ref);
    // The screen can be gone before the read finishes — `onPause` disposes this
    // Cubit, and a photograph is several 64 KiB blocks of decryption.
    if (isClosed) return;
    opened.match(
      (_) => emit(const PhotoViewFailure()),
      (bytes) => emit(PhotoViewReady(bytes)),
    );
  }

  /// The decoder refused the bytes.
  void decodeFailed() {
    if (isClosed) return;
    emit(const PhotoViewFailure());
  }

  /// Leaves the screen, dropping the bytes.
  void leave() {
    if (isClosed) return;
    emit(const PhotoViewClosed());
  }

  /// The bytes go with the close, synchronously.
  @override
  Future<void> close() {
    if (!isClosed) emit(const PhotoViewLoading());
    return super.close();
  }
}
