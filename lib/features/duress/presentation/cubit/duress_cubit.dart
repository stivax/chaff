/// The duress screen's Cubit: attach or remove a duress secret.
library;

import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/secret_bytes.dart' show derivesLikeEmpty;
import '../../domain/repositories/duress_repository.dart';
import 'duress_state.dart';

enum DuressAction { add, remove }

class DuressCubit extends Cubit<DuressState> {
  DuressCubit({required DuressRepository duress})
    : _duress = duress,
      super(const DuressIdle());

  final DuressRepository _duress;

  /// The two entries of the attempt in flight, so [close] can reach them.
  Uint8List? _secret;
  Uint8List? _repeat;

  void _zero() {
    final s = _secret;
    final r = _repeat;
    _secret = null;
    _repeat = null;
    s?.fillRange(0, s.length, 0);
    r?.fillRange(0, r.length, 0);
  }

  /// One attempt, with the secret typed twice.
  Future<void> submit({
    required Uint8List secret,
    required Uint8List repeat,
    required DuressAction action,
  }) async {
    try {
      if (isClosed || state is DuressWorking) {
        secret.fillRange(0, secret.length, 0);
        repeat.fillRange(0, repeat.length, 0);
        return;
      }
      _secret = secret;
      _repeat = repeat;
      if (derivesLikeEmpty(secret) || !_same(secret, repeat)) {
        emit(const DuressFailure());
        return;
      }
      emit(const DuressWorking());
      final DuressState outcome;
      switch (action) {
        case DuressAction.add:
          final added = await _duress.add(secret);
          outcome = added.match(
            (_) => const DuressFailure(),
            (_) => const DuressDone(),
          );
        case DuressAction.remove:
          await _duress.remove(secret);
          outcome = const DuressDone();
      }
      if (isClosed) return;
      emit(outcome);
    } catch (_) {
      // The repository catches everything; this is the Cubit not relying on it,
      // for `UnlockCubit`'s reason — a permanent spinner is an outcome no
      // ordinary refusal produces.
      if (isClosed) return;
      emit(
        action == DuressAction.remove
            ? const DuressDone()
            : const DuressFailure(),
      );
    } finally {
      // Only this attempt's entries: a refused second press returned above
      // without taking the fields, so it cannot zero the first one's copy.
      if (identical(_secret, secret)) _zero();
      secret.fillRange(0, secret.length, 0);
      repeat.fillRange(0, repeat.length, 0);
    }
  }

  /// Zeroes first, synchronously, then closes.
  @override
  Future<void> close() {
    _zero();
    return super.close();
  }

  /// Back to Idle once a failure has been shown and the user types again.
  void reset() {
    if (isClosed || state is! DuressFailure) return;
    emit(const DuressIdle());
  }

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
