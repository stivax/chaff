/// `OpenSpace(secret) → Space | Failure`.
library;

import 'package:fpdart/fpdart.dart';

import '../failure.dart';
import 'space_session_handle.dart';
import 'space_repository.dart';

class OpenSpaceUseCase {
  const OpenSpaceUseCase(this._repository);

  final SpaceRepository _repository;

  Future<Either<Failure, SpaceSessionHandle>> call(List<int> secret) =>
      _repository.open(secret);
}
