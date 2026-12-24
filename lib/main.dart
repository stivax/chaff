/// Chaff — entry point.
library;

import 'package:flutter/material.dart';

import 'app.dart';
import 'core/container/block_codec.dart';
import 'core/container/container_destroyer.dart';
import 'core/container/container_initialiser.dart';
import 'core/container/container_location.dart';
import 'core/container/destruction_state.dart';
import 'core/container/setup_settings.dart';
import 'core/crypto/primitives.dart';
import 'core/keys/secure_key_allocator.dart';
import 'core/di/injection.dart';
import 'core/platform/keystore.dart';
import 'core/platform/quick_exit.dart';
import 'core/platform/root_back.dart';
import 'core/platform/storage.dart';
import 'features/audio/injection.dart';
import 'features/camera/injection.dart';
import 'features/photo_view/injection.dart';
import 'features/duress/injection.dart';
import 'features/rename/injection.dart';
import 'features/playback/injection.dart';
import 'features/note/injection.dart';
import 'features/setup/injection.dart';
import 'features/space/injection.dart';
import 'features/unlock/injection.dart';

@visibleForTesting
Future<void> bootstrapRegistrations() async {
  registerCore();

  // Failure here has no uniform UI to fall back to yet (setup itself needs the
  // path), so it stays loud rather than silently degrading into a misdirected
  // file.
  final storageDir = await getIt<AppStorage>().containerDir();
  getIt
    ..registerSingleton<ContainerLocation>(
      ContainerLocation(internalDir: storageDir),
    )
    ..registerSingleton<SetupSettingsStore>(
      SetupSettingsStore(location: getIt<ContainerLocation>()),
    )
    ..registerSingleton<DestructionStateStore>(
      DestructionStateStore(location: getIt<ContainerLocation>()),
    )
    ..registerSingleton<ContainerDestroyer>(
      ContainerDestroyer(
        location: getIt<ContainerLocation>(),
        initialiser: getIt<ContainerInitialiser>(),
        state: getIt<DestructionStateStore>(),
        keystore: getIt<Keystore>(),
        codec: getIt<BlockCodec>(),
        allocator: getIt<SecureKeyAllocator>(),
        crypto: getIt<CryptoPrimitives>(),
      ),
    )
    ..registerSingleton<QuickExit>(QuickExit())
    ..registerSingleton<RootBack>(RootBack());

  registerUnlock(getIt);
  registerSetup(getIt);
  registerSpace(getIt);
  registerNote(getIt);
  registerAudio(getIt);
  registerCamera(getIt);
  registerPlayback(getIt);
  registerPhotoView(getIt);
  registerRename(getIt);
  registerDuress(getIt);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await bootstrapRegistrations();

  // The three Keystore aliases exist from installation, whether or not a
  // hardware-bound space or the burn class is ever used, so the footprint is a
  // constant of the device rather than a function of how the app is used.
  try {
    await getIt<Keystore>().ensureKeys();
  } on KeystoreUnavailable {
    // Intentionally silent.
  }

  // A `DESTROY_CONTAINER` is minutes of overwrites.
  try {
    await getIt<ContainerDestroyer>().resumeIfInterrupted();
  } catch (_) {
    // Intentionally silent.
  }

  runApp(
    ChaffApp(
      locator: getIt,
      hasContainer: getIt<ContainerLocation>().hasContainer(),
    ),
  );
}
