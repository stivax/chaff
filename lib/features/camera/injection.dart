/// `camera`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/platform/capture.dart';
import '../../core/session/space_repository_impl.dart';
import 'data/repositories/camera_repository_impl.dart';
import 'domain/repositories/camera_repository.dart';
import 'presentation/cubit/camera_cubit.dart';

void registerCamera(GetIt getIt) {
  getIt.registerSingleton<CameraCapture>(const CameraCapture());

  // A singleton: the bound camera lives in it, and a second instance would be a
  // second binding — and a `close()` releasing only one of them.
  getIt.registerSingleton<CameraRepository>(
    CameraRepositoryImpl(
      session: getIt<SpaceRepositoryImpl>(),
      capture: getIt<CameraCapture>(),
      permissions: getIt<CapturePermissions>(),
    ),
  );

  // A factory: a Cubit that outlived its screen is a Cubit whose `close()`
  // never ran, and `close()` is what releases the camera.
  getIt.registerFactory(() => CameraCubit(camera: getIt<CameraRepository>()));
}
