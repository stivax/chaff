/// `note`'s registrations.
library;

import 'package:get_it/get_it.dart';

import '../../core/session/space_repository_impl.dart';
import 'data/repositories/note_repository_impl.dart';
import 'domain/repositories/note_repository.dart';
import 'presentation/cubit/note_cubit.dart';

void registerNote(GetIt getIt) {
  getIt.registerSingleton<NoteRepository>(
    NoteRepositoryImpl(session: getIt<SpaceRepositoryImpl>()),
  );

  // A factory, not a singleton: a Cubit that outlived its screen would be a
  // Cubit holding typed plaintext after the screen showing it was gone.
  getIt.registerFactory(() => NoteCubit(notes: getIt<NoteRepository>()));
}
