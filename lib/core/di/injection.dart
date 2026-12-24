/// `get_it` registration for `core`.
library;

import 'package:get_it/get_it.dart';

import '../container/block_codec.dart';
import '../container/block_key.dart';
import '../container/container_initialiser.dart';
import '../container/copy_on_write.dart';
import '../container/fill_estimator.dart';
import '../container/occupancy_store.dart';
import '../container/reserve_ledger.dart';
import '../container/root_locator.dart';
import '../container/space_allocator.dart';
import '../crypto/libsodium_bindings.dart';
import '../crypto/primitives.dart';
import '../keys/libsodium_memory.dart';
import '../keys/platform_limits.dart';
import '../keys/secure_key_allocator.dart';
import '../keys/sodium_memory.dart';
import '../platform/file_times.dart';
import '../platform/keystore.dart';
import '../platform/storage.dart';
import '../space/create_space.dart';
import '../space/destroy_space.dart';
import '../space/index_chain.dart';
import '../space/kek.dart';
import '../space/open_space.dart';
import '../space/space_workspace.dart';

final getIt = GetIt.instance;

/// Registers `core/crypto` and `core/keys`.
void registerCore({String? hostLibraryPath}) {
  final bindings = LibsodiumBindings.open(hostLibraryPath: hostLibraryPath);
  getIt.registerSingleton<LibsodiumBindings>(bindings);
  getIt.registerSingleton<LibsodiumMemory>(SodiumMemory(bindings));

  final limits = PlatformLimits.read();
  getIt.registerSingleton<PlatformLimits>(limits);
  getIt.registerSingleton<SecureKeyAllocator>(
    SecureKeyAllocator(memory: getIt<LibsodiumMemory>(), limits: limits),
  );
  getIt.registerSingleton<CryptoPrimitives>(CryptoPrimitives(bindings));

  // `core/platform` — the single Keystore surface. Registered here rather than
  // in a feature, because a second construction site is a second place that can
  // hold key material, which is the whole reason DI is manual.
  getIt.registerSingleton<Keystore>(
    Keystore(allocator: getIt<SecureKeyAllocator>()),
  );

  getIt.registerSingleton<AppStorage>(AppStorage());

  registerCoreSpace();
}

/// Registers `core/container` and `core/space`.
void registerCoreSpace() {
  final crypto = getIt<CryptoPrimitives>();
  final allocator = getIt<SecureKeyAllocator>();

  final codec = BlockCodec(crypto: crypto);
  final locator = RootLocator(crypto: crypto, allocator: allocator);
  final writer = CopyOnWriteWriter(codec: codec, locator: locator);
  final blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);

  getIt.registerSingleton<BlockCodec>(codec);
  getIt.registerSingleton<RootLocator>(locator);
  getIt.registerSingleton<CopyOnWriteWriter>(writer);
  getIt.registerSingleton<BlockKeyDeriver>(blockKeys);
  getIt.registerSingleton<OccupancyStore>(OccupancyStore(codec: codec));
  getIt.registerSingleton<IndexChainReader>(
    IndexChainReader(codec: codec, blockKeys: blockKeys),
  );

  getIt.registerSingleton<ContainerInitialiser>(
    ContainerInitialiser(
      codec: codec,
      allocator: allocator,
      store: getIt<OccupancyStore>(),
      fileTimes: FileTimes(),
    ),
  );
  getIt.registerSingleton<FillEstimator>(
    FillEstimator(codec: codec, allocator: allocator),
  );

  final kekDeriver = KekDeriver(
    crypto: crypto,
    allocator: allocator,
    keystore: getIt<Keystore>(),
  );
  getIt.registerSingleton<KekDeriver>(kekDeriver);

  final opener = SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver,
    locator: locator,
    codec: codec,
    // `burnVerified`, not `burn`: retried until the key has observably changed,
    // because one attempt swallowed by `_burnQuietly` left the class alive
    // behind a notebook that looked exactly the same.
    burnClassKeys: getIt<Keystore>().burnVerified,
  );
  getIt.registerSingleton<SpaceOpener>(opener);

  getIt.registerSingleton<SpaceCreator>(
    SpaceCreator(
      opener: opener,
      crypto: crypto,
      allocator: allocator,
      kekDeriver: kekDeriver,
      locator: locator,
      writer: writer,
      codec: codec,
      chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
      occupancy: getIt<OccupancyStore>(),
      // `GRANT_MIN`/`GRANT_MAX` are `WRITE_BUDGET` and `2 × WRITE_BUDGET`.
      // Registered as a policy object rather than inlined so the choice stays
      // one line to find if it is ever revisited.
      spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
      fileTimes: FileTimes(),
    ),
  );

  // Registered in `core` beside the operations it composes, and given the same
  // `GrantPolicy` object as `SpaceCreator` for the reason that policy is
  // injected at all: the settled numbers must stay one line to find.
  getIt.registerSingleton<SpaceWorkspaceOpener>(
    SpaceWorkspaceOpener(
      reader: getIt<IndexChainReader>(),
      chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
      occupancy: getIt<OccupancyStore>(),
      writer: writer,
      locator: locator,
      codec: codec,
      blockKeys: blockKeys,
      allocator: allocator,
      spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
      fileTimes: FileTimes(),
    ),
  );

  getIt.registerSingleton<SpaceDestroyer>(
    SpaceDestroyer(
      writer: writer,
      locator: locator,
      occupancy: getIt<OccupancyStore>(),
      allocator: allocator,
      fileTimes: FileTimes(),
    ),
  );
}
