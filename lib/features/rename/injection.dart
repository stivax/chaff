/// `rename`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/session/space_repository_impl.dart';
import 'data/repositories/rename_repository_impl.dart';
import 'domain/repositories/rename_repository.dart';
import 'presentation/cubit/rename_cubit.dart';

void registerRename(GetIt getIt) {
  getIt.registerSingleton<RenameRepository>(
    RenameRepositoryImpl(session: getIt<SpaceRepositoryImpl>()),
  );

  // A factory: a Cubit that outlived its screen is a Cubit holding a name the
  // user typed after the screen that justified it is gone.
  getIt.registerFactory(() => RenameCubit(names: getIt<RenameRepository>()));
}
