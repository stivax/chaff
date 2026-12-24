/// `playback`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/platform/audio_playback.dart';
import '../../core/session/space_repository_impl.dart';
import 'data/repositories/playback_repository_impl.dart';
import 'domain/repositories/playback_repository.dart';
import 'presentation/cubit/playback_cubit.dart';

void registerPlayback(GetIt getIt) {
  getIt.registerSingleton<AudioPlayback>(AudioPlayback());

  // A singleton, deliberately, on the same argument as the recorder's: a
  // playback in progress lives in it, and a second instance would be a second
  // decoder feeding one output track — with a `stop()` that silenced only one
  // of them.
  getIt.registerSingleton<PlaybackRepository>(
    PlaybackRepositoryImpl(
      session: getIt<SpaceRepositoryImpl>(),
      player: getIt<AudioPlayback>(),
    ),
  );

  // A factory: a Cubit that outlived its screen is a Cubit whose `close()`
  // never ran, and `close()` is what stops the sound.
  getIt.registerFactory(
    () => PlaybackCubit(playback: getIt<PlaybackRepository>()),
  );
}
