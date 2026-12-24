/// The DEK and the derived block keys live in `core`'s `OpenedSpace`, held by
/// the repository below the `data` boundary; this class owns the lifecycle, not
/// the bytes.
library;

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/close_space_usecase.dart';
import '../../domain/entities/space_record.dart';
import '../../domain/repositories/record_repository.dart';
import 'space_state.dart';

class SpaceCubit extends Cubit<SpaceState> {
  SpaceCubit({
    required RecordRepository records,
    required CloseSpaceUseCase closeSpace,
  }) : _records = records,
       _closeSpace = closeSpace,
       super(const SpaceLoading());

  final RecordRepository _records;
  final CloseSpaceUseCase _closeSpace;

  Future<void> load() async {
    final result = await _records.records();
    // A Cubit closed by `onPause` has already zeroed its keys, and an emit
    // afterwards is code running against a dead handle.
    if (isClosed) return;
    emit(
      result.match(
        (_) => const SpaceFailure(),
        (records) => SpaceLoaded(records),
      ),
    );
  }

  /// Whether the space can keep a new capture of [kind].
  bool captureAllowed(RecordKind kind) => _records.captureAllowed(kind);

  /// Leaving the space, by any of the three paths.
  Future<void> leave() async {
    await _closeSpace();
    if (isClosed) return;
    emit(const SpaceClosed());
  }

  /// Zeroes the DEK and every derived key.
  @override
  Future<void> close() async {
    await _closeSpace();
    return super.close();
  }
}
