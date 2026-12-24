/// `setup`'s registrations. Manual, never generated.
library;

import 'package:get_it/get_it.dart';

import '../../core/container/container_initialiser.dart';
import '../../core/container/container_location.dart';
import '../../core/container/destruction_state.dart';
import '../../core/container/fill_estimator.dart';
import '../../core/container/setup_settings.dart';
import '../../core/crypto/primitives.dart';
import '../../core/platform/keystore.dart';
import 'data/repositories/setup_repository_impl.dart';
import 'domain/repositories/setup_repository.dart';
import 'presentation/cubit/setup_cubit.dart';

void registerSetup(GetIt getIt) {
  // Resolution is lazy (inside the factory bodies), so registration order
  // against `ContainerLocation`/`SetupSettingsStore` — which `main()` only has
  // after the storage channel answers — cannot bite.
  getIt.registerSingleton<SetupRepository>(
    SetupRepositoryImpl(
      initialiser: getIt<ContainerInitialiser>(),
      estimator: getIt<FillEstimator>(),
      settings: getIt<SetupSettingsStore>(),
      location: getIt<ContainerLocation>(),
      attempts: getIt<DestructionStateStore>(),
      keystore: getIt<Keystore>(),
      crypto: getIt<CryptoPrimitives>(),
    ),
  );

  // A factory, like every other Cubit: a Cubit that outlived its screen would
  // be a Cubit whose `close()` never ran. The fill itself runs on the
  // repository, which outlives the widget tree.
  getIt.registerFactory(
    () => SetupCubit(
      estimates: () => getIt<SetupRepository>().estimates(),
      install:
          ({
            required int sizeBytes,
            required bool armDestruction,
            required LongPressMode longPress,
            required QuickExitMode quickExit,
          }) => getIt<SetupRepository>()
              .install(
                sizeBytes: sizeBytes,
                armDestruction: armDestruction,
                longPress: longPress,
                quickExit: quickExit,
              )
              .then((result) => result.isRight()),
    ),
  );
}
