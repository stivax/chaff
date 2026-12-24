/// What `DESTROY_CONTAINER` leaves of the Keystore keys that hold content.
library;

import 'dart:convert';
import 'dart:io';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_destroyer.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/destruction_state.dart';
import 'package:chaff/core/container/geometry.dart';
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
import 'package:chaff/core/space/create_space.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/root_preflight.dart';

/// On the host a test takes about 3 s; on an API 36 emulator the first one was
/// still going at the default 30 s, with nothing wrong but the limit.
const Timeout _limit = Timeout(Duration(minutes: 5));

/// [refuse] makes one alias impossible to replace, and `null` heals it. A real
/// Keystore cannot be told to fail, so only the host passes it.
void runDestructionKeysSuite({
  void Function()? beforeEach,
  void Function(KeystoreAlias?)? refuse,
}) {
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late RootLocator locator;
  late OccupancyStore store;
  late Keystore keystore;
  late KekDeriver kekDeriver;
  late ContainerInitialiser initialiser;
  late Directory tmp;
  late ContainerLocation location;
  late DestructionStateStore state;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    locator = RootLocator(crypto: crypto, allocator: allocator);
    store = OccupancyStore(codec: codec);
    keystore = Keystore(allocator: allocator);
    kekDeriver = KekDeriver(
      crypto: crypto,
      allocator: allocator,
      keystore: keystore,
    );
    initialiser = ContainerInitialiser(
      codec: codec,
      allocator: allocator,
      store: store,
      fileTimes: FileTimes(),
    );
  });

  setUp(() async {
    beforeEach?.call();
    await keystore.ensureKeys();
    tmp = Directory.systemTemp.createTempSync('chaff_destroy_keys');
    location = ContainerLocation(internalDir: tmp.path);
    state = DestructionStateStore(location: location);
    final built = await initialiser.initialise(
      target: location.containerFile,
      sizeBytes: 64 * blockBytes,
      occupancyKey: () => keystore.occupancyKey(crypto: crypto),
    );
    expect(built, isNotNull, reason: 'the fixture itself must be real');
    await built!.close();
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  SpaceOpener opener() => SpaceOpener(
    crypto: crypto,
    allocator: allocator,
    kekDeriver: kekDeriver,
    locator: locator,
    codec: codec,
    burnClassKeys: () async {},
    budget: Duration.zero,
    sleep: (_) async {},
  );

  SecureKey keyOf(String secret) {
    final bytes = utf8.encode(secret);
    return allocator.allocate(bytes.length)..bytes.setAll(0, bytes);
  }

  Future<String> createSpace(
    String base, {
    HardwareVariant hardware = HardwareVariant.passphraseOnly,
    ClassVariant classVariant = ClassVariant.ordinary,
  }) async {
    final container = await ContainerFile.openWrite(location.containerFile);
    final occupancyKey = await keystore.occupancyKey(crypto: crypto);
    try {
      final ledger = (await store.load(
        container: container,
        occupancyKey: occupancyKey,
      ))!.ledger;
      final check = RootPreflight(
        crypto: crypto,
        allocator: allocator,
        kekDeriver: kekDeriver,
        locator: locator,
      );
      final secret = await RootPreflight.choose(
        base,
        (s) async => RootPreflight.createPossible(
          await check.chains(
            container: container,
            secret: s,
            hardware: hardware,
            classVariant: classVariant,
          ),
          free: ledger.contains,
          available: ledger.availableBlocks,
        ),
      );
      final writer = CopyOnWriteWriter(codec: codec, locator: locator);
      final key = keyOf(secret);
      try {
        final space =
            await SpaceCreator(
              opener: opener(),
              crypto: crypto,
              allocator: allocator,
              kekDeriver: kekDeriver,
              locator: locator,
              writer: writer,
              codec: codec,
              chain: IndexChainWriter(
                writer: writer,
                blockKeys: BlockKeyDeriver(
                  crypto: crypto,
                  allocator: allocator,
                ),
              ),
              occupancy: store,
              spaceAllocator: SpaceAllocator(
                policy: RandomisedGrantPolicy(
                  minimumBlocks: 4,
                  maximumBlocks: 8,
                ),
              ),
              fileTimes: FileTimes(),
              budget: Duration.zero,
              sleep: (_) async {},
            ).create(
              container: container,
              secret: key,
              occupancyKey: occupancyKey,
              hardware: hardware,
              classVariant: classVariant,
            );
        expect(space, isNotNull, reason: 'the fixture itself: $base');
        space!.dispose();
        return secret;
      } finally {
        key.dispose();
      }
    } finally {
      occupancyKey.dispose();
      await container.close();
    }
  }

  /// Whether [secret] opens a space in the container now on disk.
  Future<bool> opens(String secret) async {
    final container = await ContainerFile.openRead(location.containerFile);
    final key = keyOf(secret);
    try {
      final space = await opener().open(container: container, secret: key);
      space?.dispose();
      return space != null;
    } finally {
      key.dispose();
      await container.close();
    }
  }

  ContainerDestroyer destroyer() => ContainerDestroyer(
    location: location,
    initialiser: initialiser,
    state: state,
    keystore: keystore,
    codec: codec,
    allocator: allocator,
    crypto: crypto,
  );

  Future<void> tenFailures() async {
    for (var i = 1; i < destructionThreshold; i++) {
      expect(await destroyer().onFailedOpen(armed: true), isFalse);
    }
    expect(await destroyer().onFailedOpen(armed: true), isTrue);
  }

  /// What each alias answers to one fixed question, as hex.
  Future<Map<KeystoreAlias, String>> fingerprints() async {
    final out = <KeystoreAlias, String>{};
    for (final alias in KeystoreAlias.values) {
      final mac = await keystore.hmac(alias: alias, data: Keystore.burnProbe);
      out[alias] = base64Encode(mac.bytes);
      mac.dispose();
    }
    return out;
  }

  group('DESTROY_CONTAINER and an old copy of the container', () {
    test('a burn-class space does not open from the old copy', () async {
      final secret = await createSpace(
        'burn class',
        classVariant: ClassVariant.burn,
      );
      final oldCopy = location.containerFile.readAsBytesSync();
      expect(await opens(secret), isTrue, reason: 'the premise');

      await tenFailures();
      expect(await opens(secret), isFalse, reason: 'the new container');

      location.containerFile.writeAsBytesSync(oldCopy, flush: true);
      expect(
        await opens(secret),
        isFalse,
        reason:
            'the duress secret makes this copy useless, and ten wrong '
            'secrets must not do less',
      );
    }, timeout: _limit);

    test('a hardware-bound space does not open from the old copy', () async {
      final secret = await createSpace(
        'bound',
        hardware: HardwareVariant.bound,
      );
      final oldCopy = location.containerFile.readAsBytesSync();
      expect(await opens(secret), isTrue, reason: 'the premise');

      await tenFailures();
      location.containerFile.writeAsBytesSync(oldCopy, flush: true);
      expect(await opens(secret), isFalse);
    }, timeout: _limit);

    test('an ordinary space DOES open from the old copy — the limit', () async {
      // Not a wish: no Keystore key enters this KEK, so none can take it away.
      // It is also the control for the two tests above, showing that the
      // restored copy is readable and only the keys made the difference.
      final secret = await createSpace('ordinary');
      final oldCopy = location.containerFile.readAsBytesSync();

      await tenFailures();
      expect(await opens(secret), isFalse, reason: 'the new container');
      location.containerFile.writeAsBytesSync(oldCopy, flush: true);
      expect(await opens(secret), isTrue);
    }, timeout: _limit);

    test('every key changes, no alias goes missing, and the new container '
        'takes a burn-class space', () async {
      final aliases = await keystore.aliases();
      final before = await fingerprints();
      expect(await fingerprints(), before, reason: 'a MAC is stable by itself');

      await tenFailures();

      expect(await keystore.aliases(), aliases, reason: 'the alias set');
      final after = await fingerprints();
      for (final alias in KeystoreAlias.values) {
        expect(after[alias], isNot(before[alias]), reason: alias.alias);
      }
      expect(state.load(), const DestructionState.clean());

      final secret = await createSpace(
        'after',
        classVariant: ClassVariant.burn,
      );
      expect(await opens(secret), isTrue);
    }, timeout: _limit);

    if (refuse == null) return;

    for (final stuck in KeystoreAlias.values) {
      test('${stuck.alias} that will not change spares no other key, and the '
          'destruction stays owed', () async {
        final before = await fingerprints();
        for (var i = 1; i < destructionThreshold; i++) {
          await destroyer().onFailedOpen(armed: true);
        }

        refuse(stuck);
        await expectLater(
          destroyer().onFailedOpen(armed: true),
          throwsA(isA<KeystoreUnavailable>()),
        );
        final half = await fingerprints();
        for (final alias in KeystoreAlias.values) {
          expect(
            half[alias],
            alias == stuck ? before[alias] : isNot(before[alias]),
            reason: alias.alias,
          );
        }
        expect(state.load().destroying, isTrue, reason: 'still owed');

        refuse(null);
        expect(await destroyer().resumeIfInterrupted(), isTrue);
        expect((await fingerprints())[stuck], isNot(before[stuck]));
        expect(state.load(), const DestructionState.clean());
        expect(location.hasContainer(), isTrue);
      }, timeout: _limit);
    }
  });
}
