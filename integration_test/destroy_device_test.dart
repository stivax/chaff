library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_destroyer.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/destruction_state.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/platform/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const bool _allowRealBurn = bool.fromEnvironment('CHAFF_ALLOW_REAL_BURN');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (!_allowRealBurn) {
    test('destroys a container', () {}, skip: 'CHAFF_ALLOW_REAL_BURN');
    return;
  }

  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late OccupancyStore store;
  late Keystore keystore;
  late ContainerInitialiser initialiser;

  setUpAll(() async {
    final sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    store = OccupancyStore(codec: codec);
    keystore = Keystore(allocator: allocator);
    await keystore.ensureKeys();
    initialiser = ContainerInitialiser(
      codec: codec,
      allocator: allocator,
      store: store,
      fileTimes: FileTimes(),
    );
  });

  /// A private directory of our own per case, so a failed run never leaves a
  /// half-destroyed file where the real container lives.
  Future<ContainerLocation> scratchDir(String name) async {
    final base = await AppStorage().containerDir();
    final dir = Directory('$base/s11_$name');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    return ContainerLocation(internalDir: dir.path);
  }

  Future<void> makeContainer(ContainerLocation location, int sizeBytes) async {
    final opened = await initialiser.initialise(
      target: location.containerFile,
      sizeBytes: sizeBytes,
      occupancyKey: () => keystore.occupancyKey(crypto: crypto),
    );
    expect(opened, isNotNull, reason: 'the fixture itself must be real');
    await opened!.close();
  }

  /// Whether the bitmap decrypts under the device key as it is now.
  Future<bool> bitmapReadable(ContainerLocation location) async {
    if (!location.hasContainer()) return false;
    try {
      final container = await ContainerFile.openRead(location.containerFile);
      try {
        final key = await keystore.occupancyKey(crypto: crypto);
        try {
          return await store.load(container: container, occupancyKey: key) !=
              null;
        } finally {
          key.dispose();
        }
      } finally {
        await container.close();
      }
    } catch (_) {
      return false;
    }
  }

  ContainerDestroyer destroyerFor(
    ContainerLocation location,
    DestructionStateStore state,
  ) => ContainerDestroyer(
    location: location,
    initialiser: initialiser,
    state: state,
    keystore: keystore,
    codec: codec,
    allocator: allocator,
    crypto: crypto,
  );

  testWidgets('destruction runs on the real Keystore, and the old bitmap dies with '
      'the device key', (_) async {
    final location = await scratchDir('semantics');
    final state = DestructionStateStore(location: location);
    const sizeBytes = 64 * blockBytes; // 4 MiB — semantics, not timing.

    await makeContainer(location, sizeBytes);
    expect(await bitmapReadable(location), isTrue, reason: 'premise');

    // The bytes at a block the old container really used, off the disk.
    final raf = await location.containerFile.open();
    late Uint8List before;
    try {
      await raf.setPosition(blockBytes);
      before = await raf.read(blockBytes);
    } finally {
      await raf.close();
    }

    final aliasesBefore = (await keystore.aliases()).toSet();

    final sw = Stopwatch()..start();
    expect(
      await destroyerFor(location, state).onFailedOpen(armed: true),
      isFalse,
      reason: 'one failure is not ten',
    );
    for (var i = 2; i < destructionThreshold; i++) {
      await destroyerFor(location, state).onFailedOpen(armed: true);
    }
    expect(
      await destroyerFor(location, state).onFailedOpen(armed: true),
      isTrue,
      reason: 'the tenth failure must destroy',
    );
    sw.stop();
    // ignore: avoid_print
    print(' 4 MiB destroy end-to-end: ${sw.elapsedMilliseconds} ms');

    // The Kotlin half really ran. If the key replacement had not been wired, or
    // had thrown, the alias set or the readability below would say so — this is
    // the assertion the host suite could not make.
    expect(
      (await keystore.aliases()).toSet(),
      aliasesBefore,
      reason:
          'the alias set must be whole after a destroy: a missing entry in a '
          'published format announces that a destruction happened',
    );

    expect(
      location.hasContainer(),
      isTrue,
      reason: 'destruction re-initialises',
    );
    expect(location.containerFile.lengthSync(), sizeBytes);

    final rafAfter = await location.containerFile.open();
    late Uint8List after;
    try {
      await rafAfter.setPosition(blockBytes);
      after = await rafAfter.read(blockBytes);
    } finally {
      await rafAfter.close();
    }
    expect(after, isNot(before), reason: 'the old bytes must not survive');

    expect(
      await bitmapReadable(location),
      isTrue,
      reason:
          'the NEW bitmap must read under the NEW device key — the end state '
          'is indistinguishable from a fresh install, not a wreck',
    );
    expect(state.load(), const DestructionState.clean());

    Directory(location.containerPath).parent.deleteSync(recursive: true);
  });

  testWidgets('an unarmed installation writes no counter file at all', (
    _,
  ) async {
    final location = await scratchDir('unarmed');
    final state = DestructionStateStore(location: location);
    await makeContainer(location, 32 * blockBytes);

    for (var i = 0; i < destructionThreshold * 2; i++) {
      expect(
        await destroyerFor(location, state).onFailedOpen(armed: false),
        isFalse,
      );
    }
    expect(
      File(location.attemptsFile).existsSync(),
      isFalse,
      reason:
          'on real storage as on host: an unarmed installation must leave no '
          'file whose timestamps record when attempts happened',
    );
    Directory(location.containerPath).parent.deleteSync(recursive: true);
  });

  testWidgets('THE FIGURE: a 1 GiB destruction, measured not extrapolated '
      '', (_) async {
    // The passes overwrite an allocated extent where the fill wrote into a
    // fresh one, so the extrapolation is a hypothesis.
    final location = await scratchDir('gib');
    final state = DestructionStateStore(location: location);
    const sizeBytes = 1024 * 1024 * 1024;

    final fill = Stopwatch()..start();
    await makeContainer(location, sizeBytes);
    fill.stop();
    // ignore: avoid_print
    print(' 1 GiB initialise: ${fill.elapsed.inSeconds} s');

    final destroy = Stopwatch()..start();
    for (var i = 1; i < destructionThreshold; i++) {
      await destroyerFor(location, state).onFailedOpen(armed: true);
    }
    expect(
      await destroyerFor(location, state).onFailedOpen(armed: true),
      isTrue,
    );
    destroy.stop();
    // ignore: avoid_print
    print(
      ' 1 GiB DESTROY_CONTAINER (2 passes + key + re-init): '
      '${destroy.elapsed.inSeconds} s '
      '— ratio to one fill: '
      '${(destroy.elapsedMilliseconds / fill.elapsedMilliseconds).toStringAsFixed(2)}×',
    );

    expect(location.hasContainer(), isTrue);
    expect(location.containerFile.lengthSync(), sizeBytes);
    expect(await bitmapReadable(location), isTrue);
    expect(state.load(), const DestructionState.clean());

    Directory(location.containerPath).parent.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 20)));
}
