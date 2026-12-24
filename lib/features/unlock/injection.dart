/// `unlock`'s registrations. Manual, never generated.
library;

import 'package:get_it/get_it.dart';

import '../../core/container/container_destroyer.dart';
import '../../core/container/container_location.dart';
import '../../core/container/setup_settings.dart';
import '../../core/crypto/primitives.dart';
import '../../core/keys/secure_key_allocator.dart';
import '../../core/platform/keystore.dart';
import '../../core/space/create_space.dart';
import '../../core/space/open_space.dart';
import '../../core/space/space_workspace.dart';
import '../../core/session/container_source.dart';
import '../../core/session/space_repository_impl.dart';
import '../../core/session/space_repository.dart';
import '../../core/session/close_space_usecase.dart';
import '../../core/session/create_space_usecase.dart';
import '../../core/session/open_space_usecase.dart';
import 'presentation/cubit/unlock_cubit.dart';

void registerUnlock(GetIt getIt) {
  getIt.registerSingleton<ContainerSource>(
    InternalStorageContainerSource(location: getIt<ContainerLocation>()),
  );

  // A singleton, deliberately. The open space lives in it, and two instances
  // would mean two places holding keys — and a `closeSpace()` that zeroed one
  // of them.
  getIt.registerSingleton<SpaceRepositoryImpl>(
    SpaceRepositoryImpl(
      destroyer: getIt<ContainerDestroyer>(),
      settings: getIt<SetupSettingsStore>(),
      opener: getIt<SpaceOpener>(),
      creator: getIt<SpaceCreator>(),
      containers: getIt<ContainerSource>(),
      allocator: getIt<SecureKeyAllocator>(),
      keystore: getIt<Keystore>(),
      crypto: getIt<CryptoPrimitives>(),
      workspaces: getIt<SpaceWorkspaceOpener>(),
    ),
  );
  getIt.registerSingleton<SpaceRepository>(getIt<SpaceRepositoryImpl>());

  getIt.registerFactory(() => OpenSpaceUseCase(getIt<SpaceRepository>()));
  getIt.registerFactory(() => CreateSpaceUseCase(getIt<SpaceRepository>()));
  getIt.registerFactory(() => CloseSpaceUseCase(getIt<SpaceRepository>()));

  // A factory, not a singleton: a Cubit that outlived its screen would be a
  // Cubit whose `close()` never ran, and `close()` is the teardown.
  getIt.registerFactory(
    () => UnlockCubit(
      openSpace: getIt<OpenSpaceUseCase>(),
      createSpace: getIt<CreateSpaceUseCase>(),
      closeSpace: getIt<CloseSpaceUseCase>(),
    ),
  );
}
