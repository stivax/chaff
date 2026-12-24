/// A thin wrapper over [ContainerInitialiser], and deliberately nothing more.
/// The product operation lives in `lib/core/container`.
library;

import 'dart:io';
import 'dart:math';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/geometry.dart' show blockBytes;
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/platform/file_times.dart';

/// Writes a container filled with noise and a bitmap written exactly once.
Future<ContainerFile> initialisedContainer({
  required File file,
  required SecureKeyAllocator allocator,
  required BlockCodec codec,
  required OccupancyStore store,
  required SecureKey occupancyKey,
  int blocks = 64,
  int seed = 11,
}) async {
  Future<SecureKey> freshCopy() async {
    final copy = allocator.allocate(32);
    try {
      copy.bytes.setAll(0, occupancyKey.bytes);
      return copy;
    } catch (_) {
      copy.dispose();
      rethrow;
    }
  }

  // A test asks for a fresh initialised container at this path, so any previous
  // file is removed first. The initialiser itself refuses an existing target.
  if (file.existsSync()) file.deleteSync();

  final opened =
      await ContainerInitialiser(
        codec: codec,
        allocator: allocator,
        store: store,
        fileTimes: FileTimes(),
      ).initialise(
        target: file,
        sizeBytes: blocks * blockBytes,
        occupancyKey: freshCopy,
        subsetRandom: Random(seed),
      );
  if (opened == null) {
    throw StateError(
      'initialisedContainer: the initialiser refused '
      '(${file.path}) — tests must fail loudly, not read a missing file',
    );
  }
  return opened;
}
