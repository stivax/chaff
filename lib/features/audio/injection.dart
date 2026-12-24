/// `audio`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/platform/capture.dart';
import '../../core/session/space_repository_impl.dart';
import 'data/repositories/recording_repository_impl.dart';
import 'domain/repositories/recording_repository.dart';
import 'presentation/cubit/audio_cubit.dart';

void registerAudio(GetIt getIt) {
  getIt.registerSingleton<AudioCapture>(AudioCapture());
  getIt.registerSingleton<CapturePermissions>(const CapturePermissions());

  // A singleton, deliberately. A recording in progress lives in it, and a
  // second instance would be a second microphone holder — and a `discard()`
  // that released only one of them.
  getIt.registerSingleton<RecordingRepository>(
    RecordingRepositoryImpl(
      session: getIt<SpaceRepositoryImpl>(),
      capture: getIt<AudioCapture>(),
      permissions: getIt<CapturePermissions>(),
    ),
  );

  // A factory: a Cubit that outlived its screen is a Cubit whose `close()`
  // never ran, and `close()` is what releases the microphone.
  getIt.registerFactory(
    () => AudioCubit(recordings: getIt<RecordingRepository>()),
  );
}
