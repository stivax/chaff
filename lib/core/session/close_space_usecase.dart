/// Zero the open space's keys.
library;

import 'space_repository.dart';

class CloseSpaceUseCase {
  const CloseSpaceUseCase(this._repository);

  final SpaceRepository _repository;

  Future<void> call({bool commit = true}) =>
      _repository.closeSpace(commit: commit);
}
