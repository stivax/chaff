/// A wrong generator produces tests that pass against the wrong format, which
/// is worse than no tests: it is a green suite asserting a defect.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/index_block.dart';
import 'package:chaff/core/container/root_block.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart' show saltBytes;
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';

/// A container written to disk, plus the secrets needed to read it back.
class FixtureContainer {
  FixtureContainer({
    required this.file,
    required this.geometry,
    required this.rootPositions,
  });

  final File file;
  final ContainerGeometry geometry;

  /// Where the generator actually put each root, by generation.
  final Map<int, int> rootPositions;

  /// Where the duress root went, if one was asked for.
  int? duressPosition;
}

/// Writes containers for tests.
class FixtureBuilder {
  FixtureBuilder({
    required this.crypto,
    required this.allocator,
    required this.codec,
    required this.locator,
    Random? random,
  }) : _random = random ?? Random(20260823);

  final CryptoPrimitives crypto;
  final SecureKeyAllocator allocator;
  final BlockCodec codec;
  final RootLocator locator;
  final Random _random;

  /// Builds a container holding one space reachable by [kek].
  Future<FixtureContainer> build({
    required File file,
    required SecureKey kek,
    required SecureKey dek,
    int sizeBytes = 64 * blockBytes,
    int formatVersion = RootBlock.currentVersion,
    int spaceFlags = 0,
    Uint8List? salt,
    List<IndexRecord> records = const <IndexRecord>[],
    Set<int> generations = const {0, 1},
    int Function(int generation)? generationValue,
    SecureKey? duressKek,
    Uint8List? duressTarget,
    bool duressHardwareBound = false,
  }) async {
    final geometry = ContainerGeometry(sizeBytes: sizeBytes);
    final grid = Uint8List(sizeBytes);

    // Every block starts as noise produced by the cipher, not the CSPRNG — so a
    // freshly created container and a heavily used one are the same
    // construction end to end.
    for (var i = 1; i < geometry.totalBlocks; i++) {
      final ephemeral = allocator.allocate(32);
      try {
        ephemeral.bytes.setAll(0, _randomBytes(32));
        grid.setRange(
          geometry.offsetOf(i),
          geometry.offsetOf(i) + blockBytes,
          codec.noiseBlock(ephemeralKey: ephemeral),
        );
      } finally {
        ephemeral.dispose();
      }
    }

    // Block 0 is 65 536 random bytes, of which the first 16 are the salt —
    // `crypto_pwhash` has no salt-length parameter and reads exactly
    // `crypto_pwhash_argon2id_SALTBYTES`.
    grid.setRange(0, blockBytes, _randomBytes(blockBytes));
    // A test that has to derive a KEK from this container must know the salt
    // BEFORE the container exists, because the root positions depend on it.
    if (salt != null) {
      if (salt.length != saltBytes) {
        throw ArgumentError.value(salt.length, 'salt', 'must be $saltBytes');
      }
      grid.setRange(0, saltBytes, salt);
    }

    // One INDEX block in the general region, or the base region on a grid too
    // small to have one — legal either way, since nothing distinguishes the
    // regions except which addresses roots may occupy.
    final indexPosition = geometry.hasGeneralRegion
        ? geometry.generalRegionStart
        : 2;
    final indexKey = BlockKeyDeriver(
      crypto: crypto,
      allocator: allocator,
    ).keyFor(dek: dek, index: indexPosition);
    try {
      final index = IndexBlock(nextIndex: 0, records: records);
      final block = codec.seal(
        key: indexKey,
        payload: BlockPayload(
          type: BlockType.indexBlock,
          flags: 0,
          body: index.encode(),
        ),
      );
      grid.setRange(
        geometry.offsetOf(indexPosition),
        geometry.offsetOf(indexPosition) + blockBytes,
        block,
      );
    } finally {
      indexKey.dispose();
    }

    final rootPositions = <int, int>{};
    for (final g in generations) {
      final position = locator.positionFor(
        kek: kek,
        geometry: geometry,
        generation: g,
        probe: 0,
      );
      final key = locator.keyFor(kek: kek, generation: g, probe: 0);
      try {
        final root = RootBlock(
          formatVersion: formatVersion,
          generation: generationValue?.call(g) ?? (g + 1),
          dek: Uint8List.fromList(dek.bytes),
          indexHead: indexPosition,
          indexBlocks: 1,
          ownedBlocks: generations.length + 1,
          flags: SpaceFlags(spaceFlags),
          createdProfile: 0,
        );
        final block = codec.seal(
          key: key,
          payload: BlockPayload(
            type: BlockType.rootBlock,
            flags: 0,
            body: root.encode(),
          ),
        );
        grid.setRange(
          geometry.offsetOf(position),
          geometry.offsetOf(position) + blockBytes,
          block,
        );
        rootPositions[g] = position;
      } finally {
        key.dispose();
      }
    }

    // A duress root: one root, generation 0, on the duress KEK's own probe
    // chain, pointing at [duressTarget] — the space's KEK unless a test asks
    // for a pointer to somewhere else.
    int? duressPosition;
    if (duressKek != null) {
      final position = locator.positionFor(
        kek: duressKek,
        geometry: geometry,
        generation: 0,
        probe: 0,
      );
      // Not a coin flip the test can lose silently: a collision would put the
      // duress root on top of the space it is meant to find.
      if (position == indexPosition || rootPositions.containsValue(position)) {
        throw StateError(
          'the duress root landed on the space at $position; change the '
          'duress secret, not the assertion',
        );
      }
      final key = locator.keyFor(kek: duressKek, generation: 0, probe: 0);
      try {
        final root = RootBlock.duress(
          targetKek: duressTarget ?? Uint8List.fromList(kek.bytes),
          hardwareBound: duressHardwareBound,
        );
        grid.setRange(
          geometry.offsetOf(position),
          geometry.offsetOf(position) + blockBytes,
          codec.seal(
            key: key,
            payload: BlockPayload(
              type: BlockType.rootBlock,
              flags: 0,
              body: root.encode(),
            ),
          ),
        );
        duressPosition = position;
      } finally {
        key.dispose();
      }
    }

    await file.writeAsBytes(grid, flush: true);
    return FixtureContainer(
      file: file,
      geometry: geometry,
      rootPositions: rootPositions,
    )..duressPosition = duressPosition;
  }

  Uint8List _randomBytes(int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }
}
