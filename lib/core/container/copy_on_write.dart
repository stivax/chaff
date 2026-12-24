/// Nothing is updated in place. A block that changes is written to a new
/// position the space owns, and the root that points at the new arrangement is
/// written to the other generation.
library;

import 'dart:typed_data';

import '../keys/secure_key.dart';
import 'block.dart';
import 'block_codec.dart';
import 'container_file.dart';
import 'geometry.dart';
import 'reserve_ledger.dart';
import 'root_block.dart';
import 'root_locator.dart';
import 'space_allocator.dart';

/// One block to be written at commit.
class PendingWrite {
  const PendingWrite({required this.position, required Uint8List bytes})
    : _bytes = bytes;

  /// A checked position, with no ciphertext retained until its write slot. This
  /// descriptor owns neither a key nor a closure holding one.
  const PendingWrite.noise({required this.position}) : _bytes = null;

  final int position;
  final Uint8List? _bytes;

  bool get isNoise => _bytes == null;

  /// Already sealed content. Noise is materialised only by [CopyOnWriteWriter].
  Uint8List get bytes =>
      _bytes ?? (throw StateError('noise has no prepared bytes'));
}

/// Builds and applies a copy-on-write commit.
class CopyOnWriteWriter {
  const CopyOnWriteWriter({
    required BlockCodec codec,
    required RootLocator locator,
  }) : _codec = codec,
       _locator = locator;

  final BlockCodec _codec;
  final RootLocator _locator;

  /// Seals a payload for a position the space is allowed to write.
  PendingWrite prepare({
    required SecureKey key,
    required BlockPayload payload,
    required int position,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
  }) {
    if (!SpaceAllocator.mayWrite(
      index: position,
      ownership: ownership,
      ledger: ledger,
    )) {
      throw const AllocationRefused();
    }
    return PendingWrite(
      position: position,
      bytes: _codec.seal(key: key, payload: payload),
    );
  }

  Uint8List noise({required SecureKey ephemeralKey}) =>
      _codec.noiseBlock(ephemeralKey: ephemeralKey);

  /// Fills [key] from the CSPRNG — what every key handed to [noise] needs
  /// first. `sodium_malloc` returns a fixed canary pattern, not randomness, and
  /// noise sealed under a known key is a block anyone can recognise.
  void reseed(SecureKey key) {
    final seed = _codec.randomBytes(32);
    key.bytes.setAll(0, seed);
    seed.fillRange(0, seed.length, 0);
  }

  Future<Relocation?> relocate({
    required ContainerFile container,
    required SecureKey fromKey,
    required SecureKey toKey,
    required int from,
    required int to,
    required SpaceOwnership ownership,
    required ReserveLedger ledger,
  }) async {
    final payload = _codec.open(
      key: fromKey,
      block: await container.readBlock(from),
    );
    if (payload == null) return null;
    if (!SpaceAllocator.mayWrite(
      index: from,
      ownership: ownership,
      ledger: ledger,
    )) {
      throw const AllocationRefused();
    }
    return Relocation(
      from: from,
      to: to,
      moved: prepare(
        key: toKey,
        payload: payload,
        position: to,
        ownership: ownership,
        ledger: ledger,
      ),
      vacated: PendingWrite.noise(position: from),
    );
  }

  /// Applies a plan, then swaps the root generation.
  Future<void> commit({
    required ContainerFile container,
    required List<PendingWrite> plan,
    required RootCommit root,
    SecureKey Function()? ephemeralKey,
  }) async {
    if (ephemeralKey == null && plan.any((write) => write.isNoise)) {
      throw StateError('noise plan needs an ephemeral key source');
    }
    for (final write in plan) {
      // Every slot pays the same cipher preparation, even an all-real plan.
      // Otherwise only noise slots would pause before I/O.
      Uint8List? cover;
      if (ephemeralKey != null) {
        final key = ephemeralKey();
        try {
          cover = noise(ephemeralKey: key);
        } finally {
          key.dispose();
        }
      }
      await container.writeBlock(
        write.position,
        write.isNoise ? cover! : write.bytes,
      );
    }
    await container.flush();

    await container.writeBlock(root.position, root.bytes);
    await container.flush();
  }

  /// Seals the root for the generation that is not currently live.
  RootCommit sealRoot({
    required SecureKey kek,
    required RootBlock root,
    required int probe,
    required ContainerGeometry geometry,
  }) {
    final g = root.generation % 2;
    final position = _locator.positionFor(
      kek: kek,
      geometry: geometry,
      generation: g,
      probe: probe,
    );
    final key = _locator.keyFor(kek: kek, generation: g, probe: probe);
    try {
      final bytes = _codec.seal(
        key: key,
        payload: BlockPayload(
          type: BlockType.rootBlock,
          flags: 0,
          body: root.encode(),
        ),
      );
      return RootCommit(position: position, bytes: bytes, generation: g);
    } finally {
      key.dispose();
    }
  }
}

/// A sealed root, ready to become live.
class RootCommit {
  const RootCommit({
    required this.position,
    required this.bytes,
    required this.generation,
  });

  final int position;
  final Uint8List bytes;
  final int generation;
}

/// One block moved to a new position, and the noise that replaces it.
class Relocation {
  const Relocation({
    required this.from,
    required this.to,
    required this.moved,
    required this.vacated,
  });

  final int from;
  final int to;

  final PendingWrite moved;

  final PendingWrite vacated;
}
