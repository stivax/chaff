/// A real [SpaceRepositoryImpl] over a real container, for feature tests.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/space_allocator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/session/container_source.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/duress_secret.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';

import 'initialised_container.dart';

/// Deterministic stand-in for the real Keystore, as `space_suite.dart` uses.
class StubKeystore implements Keystore {
  StubKeystore(this._allocator);

  final SecureKeyAllocator _allocator;

  /// Every key this stub has ever handed out, kept so a test can ask whether
  /// one was freed too early.
  final List<SecureKey> issued = <SecureKey>[];

  /// How many times [burn] ran.
  int burns = 0;

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final key = _allocator.allocate(32);
    final generation = alias == KeystoreAlias.burn ? burns * 97 : 0;
    for (var i = 0; i < 32; i++) {
      key.bytes[i] =
          (data[i % data.length] + alias.index * 31 + i + generation) & 0xFF;
    }
    issued.add(key);
    return key;
  }

  @override
  Future<Map<KeystoreAlias, KeyBacking>> ensureKeys() async =>
      <KeystoreAlias, KeyBacking>{
        for (final a in KeystoreAlias.values) a: KeyBacking.hardware,
      };

  @override
  Future<List<String>> aliases() async =>
      KeystoreAlias.values.map((a) => a.alias).toList();

  @override
  Future<void> burn() async => burns++;

  // A stand-in's burn is its own; the retry lives in the real Keystore and is
  // tested in keystore_suite.dart.
  @override
  Future<void> burnVerified() => burn();

  @override
  Future<void> replaceAllKeys() async {}

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) =>
      hmac(alias: KeystoreAlias.device, data: Uint8List(4));
}

/// Reopens the one container file on every call.
class FileContainerSource implements ContainerSource {
  FileContainerSource(this.file);

  final File file;

  /// The handle handed out most recently, kept so a test can read its
  /// [ContainerFile.blocksRead].
  ContainerFile? last;

  @override
  Future<ContainerFile?> open() async {
    if (!file.existsSync()) return null;
    return last = await ContainerFile.openWrite(file);
  }
}

/// Everything a feature test needs, wired the way `main()` wires it.
class LiveRepositoryFixture {
  LiveRepositoryFixture._({
    required this.crypto,
    required this.allocator,
    required this.codec,
    required this.keystore,
    required this.containerFile,
    required this.directory,
  });

  final CryptoPrimitives crypto;
  final SecureKeyAllocator allocator;
  final BlockCodec codec;
  final StubKeystore keystore;
  final File containerFile;
  final Directory directory;

  late final RootLocator _locator = RootLocator(
    crypto: crypto,
    allocator: allocator,
  );
  late final OccupancyStore _store = OccupancyStore(codec: codec);
  late final CopyOnWriteWriter _writer = CopyOnWriteWriter(
    codec: codec,
    locator: _locator,
  );
  late final BlockKeyDeriver _blockKeys = BlockKeyDeriver(
    crypto: crypto,
    allocator: allocator,
  );

  /// Builds the container with the product initialiser, then closes it: from
  /// here the repository opens it through its own source.
  static Future<LiveRepositoryFixture> create({int blocks = 64}) async {
    final sodium = LibsodiumBindings.open();
    final crypto = CryptoPrimitives(sodium);
    final allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    final codec = BlockCodec(crypto: crypto);
    final store = OccupancyStore(codec: codec);
    final tmp = Directory.systemTemp.createTempSync('chaff_live_repo');
    final keystore = StubKeystore(allocator);
    final containerFile = File('${tmp.path}/container');

    final occKey = await keystore.occupancyKey(crypto: crypto);
    try {
      final built = await initialisedContainer(
        file: containerFile,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: occKey,
        blocks: blocks,
      );
      await built.close();
    } finally {
      occKey.dispose();
    }

    return LiveRepositoryFixture._(
      crypto: crypto,
      allocator: allocator,
      codec: codec,
      keystore: keystore,
      containerFile: containerFile,
      directory: tmp,
    );
  }

  /// `SetupRepositoryImpl` is the object that creates the container, so a test
  /// of it cannot start from a container [create] already made.
  static LiveRepositoryFixture adopt({
    required CryptoPrimitives crypto,
    required SecureKeyAllocator allocator,
    required BlockCodec codec,
    required StubKeystore keystore,
    required File containerFile,
    required Directory directory,
  }) {
    if (!containerFile.existsSync()) {
      throw StateError(
        'LiveRepositoryFixture.adopt: no container at ${containerFile.path} '
        '— a test must fail loudly, not read a missing file',
      );
    }
    return LiveRepositoryFixture._(
      crypto: crypto,
      allocator: allocator,
      codec: codec,
      keystore: keystore,
      containerFile: containerFile,
      directory: directory,
    );
  }

  KekDeriver kekDeriver() =>
      KekDeriver(crypto: crypto, allocator: allocator, keystore: keystore);

  /// The timing envelope is off — `budget: Duration.zero`, `sleep` a no-op.
  SpaceOpener openerOf() => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: _locator,
    codec: codec,
    // The stub's own burn, so a duress open is observable —
    // [StubKeystore.burns] counts it, and the burn alias answers differently
    // afterwards. No existing suite opens through a duress root, so nothing
    // else changes.
    burnClassKeys: keystore.burn,
    budget: Duration.zero,
    sleep: (_) async {},
  );

  /// `ADD_DURESS_SECRET` / `REMOVE_DURESS_SECRET` over this fixture, with the
  /// envelope off for the same reason [openerOf] has it off.
  DuressSecrets duressOf() => DuressSecrets(
    opener: openerOf(),
    locator: _locator,
    writer: _writer,
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceCreator creatorOf(SpaceOpener opener) => SpaceCreator(
    opener: opener,
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: _locator,
    writer: _writer,
    codec: codec,
    chain: IndexChainWriter(writer: _writer, blockKeys: _blockKeys),
    occupancy: _store,
    spaceAllocator: SpaceAllocator(
      policy: RandomisedGrantPolicy(minimumBlocks: 4, maximumBlocks: 8),
    ),
    fileTimes: FileTimes(),
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceWorkspaceOpener workspaceOpener({
    WriteBudget budget = const WriteBudget(),
    GrantPolicy? grants,
  }) => SpaceWorkspaceOpener(
    reader: IndexChainReader(codec: codec, blockKeys: _blockKeys),
    chain: IndexChainWriter(writer: _writer, blockKeys: _blockKeys),
    occupancy: _store,
    writer: _writer,
    locator: _locator,
    codec: codec,
    blockKeys: _blockKeys,
    allocator: allocator,
    spaceAllocator: SpaceAllocator(policy: grants ?? RandomisedGrantPolicy()),
    fileTimes: FileTimes(),
    budget: budget,
  );

  /// The one source every repository this fixture builds reads through, so
  /// [FileContainerSource.last] is the handle the current session holds.
  late final FileContainerSource source = FileContainerSource(containerFile);

  SpaceRepositoryImpl repository({
    SpaceCreator? creator,
    WriteBudget budget = const WriteBudget(),
    GrantPolicy? grants,
    Duration commitHoldLimit = SpaceRepositoryImpl.defaultCommitHoldLimit,
    Duration photoHoldLimit = SpaceRepositoryImpl.defaultPhotoHoldLimit,
  }) {
    final opener = openerOf();
    return SpaceRepositoryImpl(
      opener: opener,
      creator: creator ?? creatorOf(opener),
      containers: source,
      allocator: allocator,
      keystore: keystore,
      crypto: crypto,
      workspaces: workspaceOpener(budget: budget, grants: grants),
      commitHoldLimit: commitHoldLimit,
      photoHoldLimit: photoHoldLimit,
    );
  }

  void dispose() {
    directory.deleteSync(recursive: true);
    allocator.disposeAll();
  }
}
