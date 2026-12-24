/// The camera screen's Cubit.
library;

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/repositories/camera_repository.dart';
import 'camera_state.dart';

class CameraCubit extends Cubit<CameraState> {
  CameraCubit({required CameraRepository camera})
    : _camera = camera,
      super(const CameraPreparing());

  final CameraRepository _camera;

  /// Asks for the camera and binds it.
  Future<void> begin() async {
    final granted = await _camera.requestCamera();
    if (isClosed) return;
    if (!granted) {
      emit(const CameraClosed());
      return;
    }
    final bound = await _camera.open();
    if (isClosed) return;
    bound.match(
      (_) => emit(const CameraClosed()),
      (binding) => emit(
        CameraReady(
          binding.textureId,
          aspectRatio: binding.aspectRatio,
          quarterTurns: binding.quarterTurns,
        ),
      ),
    );
  }

  /// The shutter.
  Future<void> capture() async {
    final ready = state;
    // The control is inert while `capturing` holds, and a guard in one place is
    // a guard that a rebuild, a stray gesture or a future caller can walk
    // around.
    if (ready is! CameraReady || ready.capturing) return;
    if (!_camera.roomForAnother()) {
      emit(const CameraExhausted());
      return;
    }
    emit(ready.copyWith(capturing: true));

    final stored = await _camera.capture();
    if (isClosed) return;
    stored.match((_) => emit(const CameraFailure()), (_) {
      final current = state;
      if (current is CameraReady) {
        emit(current.copyWith(capturing: false, kept: current.kept + 1));
      }
    });
  }

  /// Front ↔ back.
  Future<void> flip() async {
    final bound = await _camera.flip();
    if (isClosed) return;
    bound.match((_) => emit(const CameraClosed()), (binding) {
      final current = state;
      emit(
        CameraReady(
          binding.textureId,
          aspectRatio: binding.aspectRatio,
          quarterTurns: binding.quarterTurns,
          kept: current is CameraReady ? current.kept : 0,
        ),
      );
    });
  }

  /// Rebinds the camera in the device's current orientation.
  Future<void> reorient() async {
    final ready = state;
    if (ready is! CameraReady || ready.capturing) return;
    final rotation = await _camera.displayRotation();
    if (isClosed) return;
    if (rotation != null && (4 - rotation ~/ 90) % 4 == ready.quarterTurns) {
      return;
    }
    final bound = await _camera.open();
    if (isClosed) return;
    bound.match((_) => emit(const CameraClosed()), (binding) {
      final current = state;
      emit(
        CameraReady(
          binding.textureId,
          aspectRatio: binding.aspectRatio,
          quarterTurns: binding.quarterTurns,
          kept: current is CameraReady ? current.kept : 0,
        ),
      );
    });
  }

  Future<void> leave() async {
    await _camera.close();
    if (isClosed) return;
    emit(const CameraClosed());
  }

  /// Releases the camera.
  @override
  Future<void> close() async {
    await _camera.close();
    return super.close();
  }
}
