/// `space`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/session/space_repository_impl.dart';
import '../../core/session/close_space_usecase.dart';
import 'data/repositories/record_repository_impl.dart';
import 'domain/repositories/record_repository.dart';
import 'presentation/cubit/space_cubit.dart';

void registerSpace(GetIt getIt) {
  getIt.registerSingleton<RecordRepository>(
    RecordRepositoryImpl(session: getIt<SpaceRepositoryImpl>()),
  );

  getIt.registerFactory(
    () => SpaceCubit(
      records: getIt<RecordRepository>(),
      closeSpace: getIt<CloseSpaceUseCase>(),
    ),
  );
}
