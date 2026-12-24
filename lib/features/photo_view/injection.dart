/// `photo_view`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/session/space_repository_impl.dart';
import 'data/repositories/photo_view_repository_impl.dart';
import 'domain/repositories/photo_view_repository.dart';
import 'presentation/cubit/photo_view_cubit.dart';

void registerPhotoView(GetIt getIt) {
  // A singleton is safe here where it was necessary for playback, and the
  // reason differs: the player holds a decoder and an output track, so a second
  // instance would be a second thing making sound.
  getIt.registerSingleton<PhotoViewRepository>(
    PhotoViewRepositoryImpl(session: getIt<SpaceRepositoryImpl>()),
  );

  // A factory: a Cubit that outlived its screen is a Cubit holding a plaintext
  // JPEG after the screen that justified it is gone.
  getIt.registerFactory(
    () => PhotoViewCubit(photos: getIt<PhotoViewRepository>()),
  );
}
