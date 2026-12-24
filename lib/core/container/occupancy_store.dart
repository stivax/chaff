/// Reading and writing the occupancy structures, under `device_key`.
library;

import 'dart:typed_data';

import '../keys/secure_key.dart';
import 'bitmap_block.dart';
import 'block.dart';
import 'block_codec.dart';
import 'container_file.dart';
import 'index_block.dart' show BlockRun;
import 'reserve_ledger.dart';

/// The occupancy pair, loaded and saved as one.
class Occupancy {
  Occupancy({required this.bitmap, required this.ledger}) : synthetic = false;

  /// The [OccupancyStore.loadOrExhausted] stand-in, marked as such.
  const Occupancy.synthetic({required this.bitmap, required this.ledger})
    : synthetic = true;

  final BitmapBlock bitmap;
  final ReserveLedger ledger;

  /// The flag exists for exactly one consumer: [OccupancyStore.save], whose
  /// contract forbids writing the stand-in back. Nothing above `core` sees it.
  final bool synthetic;
}

/// Loads and stores the two bitmap generations.
class OccupancyStore {
  const OccupancyStore({required BlockCodec codec}) : _codec = codec;

  final BlockCodec _codec;

  /// Reads the live generation — the higher of the two that parses.
  Future<Occupancy?> load({
    required ContainerFile container,
    required SecureKey occupancyKey,
  }) async {
    BitmapBlock? best;
    for (var g = 0; g < 2; g++) {
      final index = container.geometry.bitmapBlock(g);
      final payload = _codec.open(
        key: occupancyKey,
        block: await container.readBlock(index),
      );
      if (payload == null || payload.type != BlockType.bitmapBlock) continue;
      final parsed = BitmapBlock.parse(payload.body);
      if (parsed == null) continue;
      // A bitmap of another grid is not this container's bitmap. `parse` takes
      // any bit count its body can carry, so a forged or reseated slot could
      // license positions past the last block.
      if (parsed.bitCount != container.geometry.totalBlocks) continue;
      if (best == null || parsed.generation > best.generation) best = parsed;
    }
    if (best == null) return null;
    return Occupancy(
      bitmap: best,
      ledger: ReserveLedger.fromReserve(best.reserve),
    );
  }

  /// The live occupancy, or an exhausted reserve if neither generation
  /// decrypts.
  Future<Occupancy> loadOrExhausted({
    required ContainerFile container,
    required SecureKey occupancyKey,
  }) async {
    final live = await load(container: container, occupancyKey: occupancyKey);
    if (live != null) return live;
    final bits = container.geometry.totalBlocks;
    final width = BitmapBlock.bitsBytesFor(bits);
    return Occupancy.synthetic(
      bitmap: BitmapBlock(
        generation: 0,
        bitCount: bits,
        bits: Uint8List(width),
        reserve: Uint8List(width),
      ),
      ledger: ReserveLedger(const <BlockRun>[]),
    );
  }

  /// Writes the next generation into both slots, one after the other.
  Future<void> save({
    required ContainerFile container,
    required SecureKey occupancyKey,
    required Occupancy occupancy,
  }) async {
    if (occupancy.synthetic) return;
    final bitmap = occupancy.bitmap;
    final ledger = occupancy.ledger;
    final next = BitmapBlock(
      generation: bitmap.generation + 1,
      bitCount: bitmap.bitCount,
      bits: bitmap.bits,
      reserve: ledger.reserveBits(bitmap.bitCount),
    );
    final body = next.encode();
    // Each slot under its own nonce: the two copies are one plaintext, and
    // identical ciphertext in two places would say so to anyone comparing.
    for (final slot in <int>[next.generation % 2, (next.generation + 1) % 2]) {
      final block = _codec.seal(
        key: occupancyKey,
        payload: BlockPayload(
          type: BlockType.bitmapBlock,
          flags: 0,
          body: body,
        ),
      );
      await container.writeBlock(container.geometry.bitmapBlock(slot), block);
      await container.flush();
    }
  }

  static Uint8List get occupancyInfo =>
      Uint8List.fromList('chaff/v1/occupancy'.codeUnits);
}
