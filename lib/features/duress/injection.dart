/// `duress`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/container/copy_on_write.dart';
import '../../core/container/root_locator.dart';
import '../../core/keys/secure_key_allocator.dart';
import '../../core/session/space_repository_impl.dart';
import '../../core/space/duress_secret.dart';
import '../../core/space/open_space.dart';
import 'data/repositories/duress_repository_impl.dart';
import 'domain/repositories/duress_repository.dart';
import 'presentation/cubit/duress_cubit.dart';

void registerDuress(GetIt getIt) {
  getIt.registerSingleton<DuressSecrets>(
    DuressSecrets(
      opener: getIt<SpaceOpener>(),
      locator: getIt<RootLocator>(),
      writer: getIt<CopyOnWriteWriter>(),
    ),
  );
  getIt.registerSingleton<DuressRepository>(
    DuressRepositoryImpl(
      session: getIt<SpaceRepositoryImpl>(),
      duress: getIt<DuressSecrets>(),
      allocator: getIt<SecureKeyAllocator>(),
    ),
  );
  // A factory, for the reason every screen Cubit here is one.
  getIt.registerFactory(() => DuressCubit(duress: getIt<DuressRepository>()));
}
