/// `CreateSpace(secret) → Space | Failure` — the long press.
library;

import 'package:fpdart/fpdart.dart';

import '../failure.dart';
import 'space_session_handle.dart';
import 'space_repository.dart';

class CreateSpaceUseCase {
  const CreateSpaceUseCase(this._repository);

  final SpaceRepository _repository;

  Future<Either<Failure, SpaceSessionHandle>> call(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) => _repository.create(secret, spaceClass: spaceClass);
}
