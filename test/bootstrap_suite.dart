/// The startup graph, replayed — one body, two entry points.
library;

import 'package:chaff/core/container/container_destroyer.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/destruction_state.dart';
import 'package:chaff/core/container/fill_estimator.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/di/injection.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/platform/quick_exit.dart';
import 'package:chaff/core/platform/root_back.dart';
import 'package:chaff/core/platform/storage.dart';
import 'package:chaff/core/session/container_source.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/features/audio/domain/repositories/recording_repository.dart';
import 'package:chaff/features/audio/presentation/cubit/audio_cubit.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_cubit.dart';
import 'package:chaff/features/duress/domain/repositories/duress_repository.dart';
import 'package:chaff/features/duress/presentation/cubit/duress_cubit.dart';
import 'package:chaff/features/note/presentation/cubit/note_cubit.dart';
import 'package:chaff/features/photo_view/domain/repositories/photo_view_repository.dart';
import 'package:chaff/features/photo_view/presentation/cubit/photo_view_cubit.dart';
import 'package:chaff/features/playback/domain/repositories/playback_repository.dart';
import 'package:chaff/features/playback/presentation/cubit/playback_cubit.dart';
import 'package:chaff/features/rename/domain/repositories/rename_repository.dart';
import 'package:chaff/features/rename/presentation/cubit/rename_cubit.dart';
import 'package:chaff/features/setup/domain/repositories/setup_repository.dart';
import 'package:chaff/features/setup/presentation/cubit/setup_cubit.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/main.dart' show bootstrapRegistrations;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Directory the mocked channel answers with on host.
const String fakeContainerDir = '/data/user/0/ua.chaff.notebook/files';

/// Runs the startup-graph suite.
void runBootstrapSuite({required bool mockStorageChannel}) {
  const storageChannel = MethodChannel('ua.chaff.notebook/storage');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  // `reset()` returns a Future and must be awaited. Un-awaited, it is a pending
  // operation that lands wherever the next `await` yields — and
  // `bootstrapRegistrations` awaits the storage channel between
  // `registerCore()` and `registerUnlock()`.
  setUp(() async {
    await getIt.reset();
    if (mockStorageChannel) {
      // The production object over its production channel name — only the
      // transport is faked. An injection that skipped registering AppStorage
      // would die resolving it inside the bootstrap, which is the point.
      messenger.setMockMethodCallHandler(
        storageChannel,
        (_) async => fakeContainerDir,
      );
    }
  });

  tearDown(() async {
    if (mockStorageChannel) {
      messenger.setMockMethodCallHandler(storageChannel, null);
    }
    await getIt.reset();
  });

  test('bootstrap resolves every type main() depends on', () async {
    await bootstrapRegistrations();

    void registered<T extends Object>(String name) => expect(
      () => getIt<T>(),
      returnsNormally,
      reason:
          '$name is not resolvable after the exact startup sequence — '
          'main() would crash at launch before rendering anything',
    );

    // What registerCore lays down.
    registered<Keystore>('Keystore');
    registered<AppStorage>('AppStorage');
    registered<CryptoPrimitives>('CryptoPrimitives');

    // What main() itself builds from the channel answer.
    registered<ContainerLocation>('ContainerLocation');
    registered<SetupSettingsStore>('SetupSettingsStore');
    registered<DestructionStateStore>('DestructionStateStore');
    registered<ContainerDestroyer>('ContainerDestroyer');
    registered<QuickExit>('QuickExit');
    registered<RootBack>('RootBack');
    if (mockStorageChannel) {
      expect(
        getIt<ContainerLocation>().containerPath,
        '$fakeContainerDir/container',
        reason: 'the one channel answer must be exactly what names the path',
      );
    } else {
      // On device the bridge names the directory.
      expect(getIt<ContainerLocation>().containerPath, endsWith('/container'));
      expect(
        getIt<ContainerLocation>().containerPath,
        contains('ua.chaff.notebook'),
      );
    }

    // What the feature registrations contribute to it.
    registered<ContainerSource>('ContainerSource');
    registered<ContainerInitialiser>('ContainerInitialiser');
    registered<FillEstimator>('FillEstimator');
    registered<OccupancyStore>('OccupancyStore');
    registered<CopyOnWriteWriter>('CopyOnWriteWriter');
    registered<RootLocator>('RootLocator');

    // Every Cubit factory main()'s screens resolve.
    registered<UnlockCubit>('UnlockCubit');
    registered<SetupCubit>('SetupCubit');
    registered<SpaceCubit>('SpaceCubit');
    registered<NoteCubit>('NoteCubit');
    registered<AudioCubit>('AudioCubit');
    registered<CameraCubit>('CameraCubit');
    // The three screens the post-MVP block added. `PlaybackCubit` and
    // `PhotoViewCubit` were missed when they landed.
    registered<PlaybackCubit>('PlaybackCubit');
    registered<PhotoViewCubit>('PhotoViewCubit');
    registered<RenameCubit>('RenameCubit');
    registered<DuressCubit>('DuressCubit');

    registered<SpaceRepository>('SpaceRepository');
    registered<RecordRepository>('RecordRepository');
    registered<RecordingRepository>('RecordingRepository');
    registered<SetupRepository>('SetupRepository');
    registered<PlaybackRepository>('PlaybackRepository');
    registered<PhotoViewRepository>('PhotoViewRepository');
    registered<RenameRepository>('RenameRepository');
    registered<DuressRepository>('DuressRepository');

    // Singletons are singletons where the application says so: two resolves
    // must not be two objects holding the container path.
    expect(
      identical(getIt<ContainerLocation>(), getIt<ContainerLocation>()),
      isTrue,
    );
  });

  test('the startup sequence survives this kernel\'s memlock answer '
      '', () async {
    // `registerCore()` calls `PlatformLimits.read()`; on firmware answering
    // RLIM_INFINITY that threw right here and the app never started. Reaching
    // the assertions below at all is the measurement.
    await bootstrapRegistrations();

    final limits = getIt<PlatformLimits>();
    final allocator = getIt<SecureKeyAllocator>();
    expect(limits.isPlausible, isTrue, reason: '$limits');

    if (limits.isMemlockUnlimited) {
      expect(allocator.hasCeiling, isFalse);
      expect(allocator.ceiling, unlimitedLockablePages);
      expect(limits.toString(), contains('unlimited'));
      final keys = [for (var i = 0; i < 24; i++) allocator.allocate(32)];
      expect(allocator.livePages, 24);
      for (final k in keys) {
        k.dispose();
      }
    } else {
      expect(allocator.hasCeiling, isTrue);
      expect(allocator.ceiling, greaterThan(0));
      expect(allocator.ceiling, limits.lockablePages);
    }
  });

  test('the control: without the bootstrap, nothing is resolvable', () {
    // Proves the assertions above are capable of failing — a suite that passed
    // against an unregistered graph would guard nothing.
    expect(() => getIt<AppStorage>(), throwsStateError);
    expect(() => getIt<ContainerLocation>(), throwsStateError);
  });
}
