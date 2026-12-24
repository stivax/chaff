/// The unlock screen's Cubit, and the class choice's after a long press. One
/// field, one control, two gestures.
library;

import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:fpdart/fpdart.dart';

import '../../../../core/session/close_space_usecase.dart';
import '../../../../core/session/create_space_usecase.dart';
import '../../../../core/session/open_space_usecase.dart';
import '../../../../core/session/secret_bytes.dart' show derivesLikeEmpty;
import '../../../../core/session/space_repository.dart' show SpaceClass;
import '../../../../core/session/space_session_handle.dart';
import '../../../../core/failure.dart';
import 'unlock_state.dart';

/// Not which outcome happened.
enum UnlockIntent { open, create }

class UnlockCubit extends Cubit<UnlockState> {
  UnlockCubit({
    required OpenSpaceUseCase openSpace,
    required CreateSpaceUseCase createSpace,
    required CloseSpaceUseCase closeSpace,
  }) : _openSpace = openSpace,
       _createSpace = createSpace,
       _closeSpace = closeSpace,
       super(const UnlockIdle());

  final OpenSpaceUseCase _openSpace;
  final CreateSpaceUseCase _createSpace;
  final CloseSpaceUseCase _closeSpace;

  /// The secret a long press typed, waiting for the class choice.
  Uint8List? _pending;

  void _dropPending() {
    final pending = _pending;
    _pending = null;
    pending?.fillRange(0, pending.length, 0);
  }

  /// One gesture from the unlock screen.
  Future<void> submit({
    required Uint8List secret,
    required UnlockIntent intent,
  }) async {
    switch (intent) {
      case UnlockIntent.open:
        await _attempt(secret, _openSpace.call);
      case UnlockIntent.create:
        if (isClosed || state is UnlockWorking || state is UnlockChoosing) {
          secret.fillRange(0, secret.length, 0);
          return;
        }
        // Nothing typed creates nothing, and says so with the one failure
        // string.
        if (derivesLikeEmpty(secret)) {
          secret.fillRange(0, secret.length, 0);
          emit(const UnlockFailure());
          return;
        }
        _pending = secret;
        emit(const UnlockChoosing());
    }
  }

  /// The class question answered: runs the create the long press asked for,
  /// with the parked secret.
  Future<void> choose(SpaceClass spaceClass) async {
    final secret = _pending;
    if (secret == null || state is! UnlockChoosing) return;
    _pending = null;
    await _attempt(
      secret,
      (bytes) => _createSpace(bytes, spaceClass: spaceClass),
    );
  }

  /// The class screen left without an answer — the back gesture.
  void cancelChoice() {
    _dropPending();
    if (isClosed || state is! UnlockChoosing) return;
    emit(const UnlockIdle());
  }

  /// Runs one attempt.
  Future<void> _attempt(
    Uint8List secret,
    Future<Either<Failure, SpaceSessionHandle>> Function(Uint8List) run,
  ) async {
    // `UnlockChoosing` too: an open while the class is being asked would
    // succeed and leave the parked secret alive for the whole session that
    // followed.
    if (state is UnlockWorking ||
        (state is UnlockChoosing && _pending != null)) {
      secret.fillRange(0, secret.length, 0);
      return;
    }
    emit(const UnlockWorking());
    try {
      final result = await run(secret);
      // A Cubit closed by `onPause` has already zeroed its keys, and an emit
      // afterwards is code running against a dead handle.
      if (isClosed) {
        await _closeSpace();
        return;
      }
      emit(
        result.match(
          (_) => const UnlockFailure(),
          (_) => const UnlockSuccess(),
        ),
      );
    } catch (_) {
      // Today `SpaceRepositoryImpl` converts every cause to `Left(failure)`, so
      // nothing reaches here.
      if (isClosed) return;
      emit(const UnlockFailure());
    } finally {
      secret.fillRange(0, secret.length, 0);
    }
  }

  /// Back to Idle after a failure has been shown, or on returning to the unlock
  /// screen.
  void reset() {
    _dropPending();
    if (isClosed) return;
    emit(const UnlockIdle());
  }

  /// Reached by `onPause`, by the quick-exit combination and by ordinary
  /// navigation — three paths, one behaviour, one place to verify.
  @override
  Future<void> close() async {
    // First, and synchronously: a secret parked for the class choice must not
    // wait behind a future the repository owns.
    _dropPending();
    await _closeSpace();
    return super.close();
  }
}
