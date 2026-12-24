/// No test built one, so every green suite below it exercised `SpaceCreator`
/// and `SpaceOpener` directly, with a container the test had opened and an
/// occupancy key the test owned.
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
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
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/initialised_container.dart';

/// Deterministic stand-in for the real Keystore, as `space_suite.dart` uses.
class _StubKeystore implements Keystore {
  _StubKeystore(this._allocator);

  final SecureKeyAllocator _allocator;

  /// Every key this stub has ever handed out, kept so a test can ask whether
  /// one was freed too early.
  final List<SecureKey> issued = <SecureKey>[];

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final key = _allocator.allocate(32);
    for (var i = 0; i < 32; i++) {
      key.bytes[i] = (data[i % data.length] + alias.index * 31 + i) & 0xFF;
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
  Future<void> burn() async {}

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
class _FileContainerSource implements ContainerSource {
  _FileContainerSource(this.file);

  final File file;

  @override
  Future<ContainerFile?> open() async =>
      file.existsSync() ? ContainerFile.openWrite(file) : null;
}

/// A creator that answers one question: was the occupancy key still alive after
/// an asynchronous gap inside `create`?
class _KeyWatchingCreator implements SpaceCreator {
  _KeyWatchingCreator(this._inner);

  final SpaceCreator _inner;

  /// `isDisposed` of the occupancy key, sampled after one `await`.
  bool? disposedAfterGap;

  @override
  Future<OpenedSpace?> create({
    required ContainerFile container,
    required SecureKey secret,
    required SecureKey occupancyKey,
    HardwareVariant hardware = HardwareVariant.passphraseOnly,
    ClassVariant classVariant = ClassVariant.ordinary,
  }) async {
    // One turn of the event loop — exactly what `CREATE_SPACE` does before it
    // first touches this key, and exactly what the missing `await` let the
    // caller's `finally` run inside.
    await Future<void>.delayed(Duration.zero);
    disposedAfterGap = occupancyKey.isDisposed;
    return _inner.create(
      container: container,
      secret: secret,
      occupancyKey: occupancyKey,
      hardware: hardware,
      classVariant: classVariant,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late RootLocator locator;
  late OccupancyStore store;
  late CopyOnWriteWriter writer;
  late BlockKeyDeriver blockKeys;
  late Directory tmp;
  late _StubKeystore keystore;
  late File containerFile;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    locator = RootLocator(crypto: crypto, allocator: allocator);
    store = OccupancyStore(codec: codec);
    writer = CopyOnWriteWriter(codec: codec, locator: locator);
    blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);
  });

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('chaff_repo');
    keystore = _StubKeystore(allocator);
    containerFile = File('${tmp.path}/container');

    // The container is built by the product initialiser, then closed: from here
    // on the repository opens it through its own source, which is the
    // arrangement `main()` wires.
    final occKey = await keystore.occupancyKey(crypto: crypto);
    try {
      final built = await initialisedContainer(
        file: containerFile,
        allocator: allocator,
        codec: codec,
        store: store,
        occupancyKey: occKey,
      );
      await built.close();
    } finally {
      occKey.dispose();
    }
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  KekDeriver kekDeriver() =>
      KekDeriver(crypto: crypto, allocator: allocator, keystore: keystore);

  SpaceOpener openerOf() => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: locator,
    codec: codec,
    burnClassKeys: () async {},
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceCreator creatorOf(SpaceOpener opener) => SpaceCreator(
    opener: opener,
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver(),
    locator: locator,
    writer: writer,
    codec: codec,
    chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
    occupancy: store,
    spaceAllocator: SpaceAllocator(
      policy: RandomisedGrantPolicy(minimumBlocks: 4, maximumBlocks: 8),
    ),
    fileTimes: FileTimes(),
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SpaceWorkspaceOpener workspaceOpener() => SpaceWorkspaceOpener(
    reader: IndexChainReader(codec: codec, blockKeys: blockKeys),
    chain: IndexChainWriter(writer: writer, blockKeys: blockKeys),
    occupancy: store,
    writer: writer,
    locator: locator,
    codec: codec,
    blockKeys: blockKeys,
    allocator: allocator,
    spaceAllocator: SpaceAllocator(policy: RandomisedGrantPolicy()),
    fileTimes: FileTimes(),
    budget: const WriteBudget(),
  );

  SpaceRepositoryImpl repositoryWith({SpaceCreator? creator}) {
    final opener = openerOf();
    return SpaceRepositoryImpl(
      opener: opener,
      creator: creator ?? creatorOf(opener),
      containers: _FileContainerSource(containerFile),
      allocator: allocator,
      keystore: keystore,
      crypto: crypto,
      workspaces: workspaceOpener(),
    );
  }

  List<int> secretBytes(String text) => utf8.encode(text);

  group('SpaceRepositoryImpl.create', () {
    test(
      'a create through the repository succeeds and the space reopens',
      () async {
        final repository = repositoryWith();
        addTearDown(repository.closeSpace);

        final created = await repository.create(secretBytes('перше сховище'));
        expect(
          created.isRight(),
          isTrue,
          reason:
              'this is the whole defect: the repository fetched the occupancy '
              'key, disposed it before CREATE_SPACE had awaited, and the '
              "resulting `SecureKey used after dispose` became the "
              'indistinguishable Left(failure). Every space_suite test stayed '
              'green because none of them went through this class.',
        );

        // Reopening proves the create actually landed on disk, rather than merely
        // returning a Right — a repository that returned success without writing
        // a root would pass the assertion above.
        await repository.closeSpace();
        final reopened = await repository.open(secretBytes('перше сховище'));
        expect(
          reopened.isRight(),
          isTrue,
          reason: 'the created space must authenticate on a fresh open',
        );
      },
    );

    test(
      'the occupancy key is still live after CREATE_SPACE suspends',
      () async {
        final opener = openerOf();
        final spy = _KeyWatchingCreator(creatorOf(opener));
        final repository = SpaceRepositoryImpl(
          opener: opener,
          creator: spy,
          containers: _FileContainerSource(containerFile),
          allocator: allocator,
          keystore: keystore,
          crypto: crypto,
          workspaces: workspaceOpener(),
        );
        addTearDown(repository.closeSpace);

        await repository.create(secretBytes('ключ має пережити await'));

        expect(
          spy.disposedAfterGap,
          isFalse,
          reason:
              "`return _creator.create(...)` without `await` runs the caller's "
              '`finally` during this gap, so the key the creator is holding is '
              'already freed. This is the mechanism, asserted directly rather '
              'than through its symptom.',
        );
      },
    );

    test('the occupancy key IS freed once the create has returned', () async {
      final repository = repositoryWith();
      addTearDown(repository.closeSpace);

      await repository.create(secretBytes('але не пізніше'));

      // The negative control for the fix.
      expect(
        keystore.issued,
        isNotEmpty,
        reason: 'the create path must actually ask the Keystore for a key',
      );
      expect(
        keystore.issued.every((k) => k.isDisposed),
        isTrue,
        reason:
            'every key the Keystore handed out during a create is freed by '
            'the time the create returns — the fix delays the dispose, it '
            'does not drop it',
      );
    });

    for (final (spaceClass, variant) in <(SpaceClass, ClassVariant)>[
      (SpaceClass.burn, ClassVariant.burn),
      (SpaceClass.ordinary, ClassVariant.ordinary),
    ]) {
      test('a create asked for ${spaceClass.name} writes a '
          '${variant.name}-class root', () async {
        final repository = repositoryWith();
        addTearDown(repository.closeSpace);

        final created = await repository.create(
          secretBytes('клас ${spaceClass.name}'),
          spaceClass: spaceClass,
        );
        expect(created.isRight(), isTrue);
        await repository.closeSpace();

        final reopened = await repository.open(
          secretBytes('клас ${spaceClass.name}'),
        );
        expect(reopened.isRight(), isTrue);
        expect(repository.openedSpace?.classVariant, variant);
      });
    }
  });

  group('CREATE_SPACE key derivation', () {
    // `_deriveKek` returned `_kekDeriver.derive(...)` without `await` inside a
    // `try` whose `finally` disposed `argonOut` — and `derive` reads
    // `argonOut.bytes` after its own `await` on the Keystore, but only for the
    // bound and burn variants.
    for (final variant in <(HardwareVariant, ClassVariant, String)>[
      (HardwareVariant.bound, ClassVariant.ordinary, 'hardware-bound'),
      (HardwareVariant.passphraseOnly, ClassVariant.burn, 'burn-class'),
      (HardwareVariant.bound, ClassVariant.burn, 'bound burn-class'),
    ]) {
      test('a ${variant.$3} space derives its KEK without freeing the Argon2id '
          'output first', () async {
        final container = await ContainerFile.openWrite(containerFile);
        addTearDown(container.close);
        final opener = openerOf();

        final occKey = await keystore.occupancyKey(crypto: crypto);
        final secret = allocator.allocate(16);
        secret.bytes.setAll(0, utf8.encode('варіант ключа').take(16).toList());
        OpenedSpace? created;
        try {
          created = await creatorOf(opener).create(
            container: container,
            secret: secret,
            occupancyKey: occKey,
            hardware: variant.$1,
            classVariant: variant.$2,
          );
        } finally {
          secret.dispose();
          occKey.dispose();
        }
        addTearDown(() => created?.dispose());

        expect(
          created,
          isNotNull,
          reason:
              'derive() reads argonOut.bytes after awaiting the Keystore on '
              'this variant, so a bare `return` in _deriveKek frees the '
              'Argon2id output while it is still an input',
        );
      });
    }
  });
}
