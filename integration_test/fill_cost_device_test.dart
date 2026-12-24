@Timeout(Duration(hours: 2))
library;

import 'dart:io';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/fill_estimator.dart';
import 'package:chaff/core/container/geometry.dart' show containerSizes;
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/platform/storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const int _reps = 3;

const int _gib = 1024 * 1024 * 1024;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late SecureKeyAllocator allocator;
  late CryptoPrimitives crypto;
  late Keystore keystore;
  late BlockCodec codec;
  late ContainerLocation location;
  late ContainerInitialiser initialiser;
  late FillEstimator estimator;

  setUpAll(() async {
    final bindings = LibsodiumBindings.open();
    crypto = CryptoPrimitives(bindings);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(bindings),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
    keystore = Keystore(allocator: allocator);

    final dir = await AppStorage().containerDir();
    location = ContainerLocation(internalDir: dir);
    debugPrint('[fill_cost] filesDir = $dir');

    initialiser = ContainerInitialiser(
      codec: codec,
      allocator: allocator,
      store: OccupancyStore(codec: codec),
      fileTimes: FileTimes(),
    );
    estimator = FillEstimator(codec: codec, allocator: allocator);
  });

  tearDownAll(() => allocator.disposeAll());

  String seconds(Stopwatch clock) =>
      '${(clock.elapsedMicroseconds / 1e6).toStringAsFixed(1)} s';

  String durationOf(Duration? d) => d == null
      ? 'no figure (the probe failed)'
      : '${(d.inMicroseconds / 1e6).toStringAsFixed(0)} s';

  void deleteScratch(File target) {
    final temp = File('${target.path}.part');
    if (temp.existsSync()) temp.deleteSync();
    if (target.existsSync()) target.deleteSync();
  }

  testWidgets('the probe answers once, then every container size × '
      '$_reps runs are timed', (_) async {
    await keystore.ensureKeys();

    // One probe for everything: its figure is per block, and the sizes differ
    // only in how many blocks they own.
    final perBlock = await estimator.measurePerBlock(
      probePath: location.probePath,
    );
    expect(
      perBlock,
      isNotNull,
      reason:
          'the probe itself failed, so none of the figures below could '
          'be compared against it',
    );
    debugPrint(
      '[fill_cost] probe: ${perBlock!.inMicroseconds / 1000.0} ms/block '
      '(one WRITE_BUDGET, flushed every $fillProbeFlushEvery blocks)',
    );

    expect(
      containerSizes,
      <int>[_gib, 2 * _gib, 4 * _gib, 8 * _gib],
      reason: "the vehicle rides the specification's own size registry",
    );
    for (final size in containerSizes) {
      debugPrint(
        '[fill_cost] probe extrapolates $size bytes ≈ '
        '${durationOf(FillEstimator.extrapolate(perBlock, size))}',
      );
    }

    for (final size in containerSizes) {
      for (var rep = 1; rep <= _reps; rep++) {
        final target = File('${location.containerPath}.fillcost.$size.$rep');
        deleteScratch(target);
        final key = await keystore.occupancyKey(crypto: crypto);
        try {
          final clock = Stopwatch()..start();
          final opened = await initialiser.initialise(
            target: target,
            sizeBytes: size,
            occupancyKey: () async => key,
          );
          clock.stop();
          expect(
            opened,
            isNotNull,
            reason:
                '$size rep $rep refused — the measurement below would '
                'otherwise be missing its denominator',
          );
          await opened!.close();
          debugPrint(
            '[fill_cost] INITIALISE_CONTAINER $size bytes, rep $rep/$_reps: '
            '${seconds(clock)}',
          );
        } finally {
          key.dispose();
          deleteScratch(target);
        }
      }
    }
    expect(
      File(location.containerPath).existsSync(),
      isFalse,
      reason: 'the vehicle measures; it does not leave a container behind',
    );
  });
}
