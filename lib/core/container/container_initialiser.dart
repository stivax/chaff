library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/file_times.dart';
import 'bitmap_block.dart' show BitmapBlock, occupancyTarget;
import 'block_codec.dart';
import 'container_file.dart';
import 'geometry.dart';
import 'occupancy_store.dart';
import 'reserve_ledger.dart';

class ContainerInitialiser {
  ContainerInitialiser({
    required BlockCodec codec,
    required SecureKeyAllocator allocator,
    required OccupancyStore store,
    required FileTimes fileTimes,
  }) : _codec = codec,
       _allocator = allocator,
       _store = store,
       _fileTimes = fileTimes;

  final BlockCodec _codec;
  final SecureKeyAllocator _allocator;
  final OccupancyStore _store;
  final FileTimes _fileTimes;

  /// Fills [sizeBytes] of noise into a scratch sibling of [target], writes the
  /// occupancy bitmap, then swaps it onto [target].
  Future<ContainerFile?> initialise({
    required File target,
    required int sizeBytes,
    required Future<SecureKey> Function() occupancyKey,
    Random? subsetRandom,
    void Function(int blocksDone)? onFillProgress,
  }) {
    if (target.existsSync()) return Future.value(null);
    return _run(
      target,
      sizeBytes,
      occupancyKey,
      subsetRandom ?? Random.secure(),
      onFillProgress,
    );
  }

  Future<ContainerFile?> _run(
    File target,
    int sizeBytes,
    Future<SecureKey> Function() occupancyKey,
    Random random,
    void Function(int blocksDone)? onFillProgress,
  ) async {
    // Sibling scratch name, per `ContainerLocation.tempPath`; derived rather
    // than injected so the initialiser cannot be pointed across directories.
    final temp = File('${target.path}.part');
    try {
      if (temp.existsSync()) temp.deleteSync();

      final geometry = ContainerGeometry(sizeBytes: sizeBytes);
      final total = geometry.totalBlocks;

      final ContainerFile container = await ContainerFile.createWrite(
        temp,
        sizeBytes,
      );
      try {
        // One allocation for the whole fill, re-seeded per block — and the
        // distinction is the whole of it: what must be fresh per block is the
        // key material, and [_reseed] refreshes exactly that.
        final ephemeral = _allocator.allocate(32);
        try {
          for (var i = 0; i < total; i++) {
            _reseed(ephemeral);
            await container.writeBlock(
              i,
              _codec.noiseBlock(ephemeralKey: ephemeral),
            );
            onFillProgress?.call(i + 1);
          }
          await container.flush();
        } finally {
          ephemeral.dispose();
        }

        // Occupancy last, under a key fetched now: minimal lifetime.
        SecureKey? occKey;
        try {
          occKey = await occupancyKey();
          final bitmap = _chooseOccupied(total, random);
          await _store.save(
            container: container,
            occupancyKey: occKey,
            occupancy: bitmap,
          );
        } finally {
          occKey?.dispose();
        }
        await container.flush();
      } finally {
        await container.close();
      }

      // The existence check ran before the fill; re-checked because the winning
      // rename must never overwrite anything that appeared meanwhile.
      if (target.existsSync()) {
        if (temp.existsSync()) temp.deleteSync();
        return null;
      }
      await temp.rename(target.path);

      // Past this line the container exists at the one name that means
      // "initialised", so a failure here cannot simply be reported as one.
      try {
        // Returns false rather than throwing, so it cannot reach the rollback.
        _fileTimes.reset(target.path);
        return await ContainerFile.openWrite(target);
      } catch (_) {
        try {
          if (target.existsSync()) target.deleteSync();
        } catch (_) {
          // A target that cannot be removed is the one case this cannot repair,
          // and it fails like everything else rather than saying so.
        }
        return null;
      }
    } catch (_) {
      if (temp.existsSync()) {
        try {
          temp.deleteSync();
        } catch (_) {
          // Best effort: a leftover temporary file is replaced next time.
        }
      }
      return null;
    }
  }

  /// A test records the key material per block and asserts every one is
  /// distinct.
  void _reseed(SecureKey key) {
    final seed = _codec.randomBytes(32);
    key.bytes.setAll(0, seed);
    seed.fillRange(0, seed.length, 0);
  }

  /// `occupied ← uniformly random subset of {1 … TOTAL−3}` of size
  /// `⌊occupancyTarget × TOTAL⌋`; the reserve begins holding exactly that set.
  /// Block 0 is excluded (entropy), as are both bitmap blocks.
  Occupancy _chooseOccupied(int total, Random random) {
    final bits = Uint8List(BitmapBlock.bitsBytesFor(total));
    final reserve = Uint8List(BitmapBlock.bitsBytesFor(total));
    final wanted = (total * occupancyTarget).floor();
    if (wanted > total - 3) {
      throw ArgumentError(
        'no container this small can hold its own bitmap: TOTAL=$total '
        'needs $wanted occupied of ${total - 3} allocatable slots',
      );
    }
    final chosen = <int>{};
    while (chosen.length < wanted) {
      final candidate = random.nextInt(total);
      if (candidate == 0 || candidate >= total - 2) continue;
      chosen.add(candidate);
    }
    for (final b in chosen) {
      final mask = 1 << (b & 7);
      bits[b >> 3] |= mask;
      reserve[b >> 3] |= mask;
    }
    return Occupancy(
      bitmap: BitmapBlock(
        generation: 0,
        bitCount: total,
        bits: bits,
        reserve: reserve,
      ),
      ledger: ReserveLedger.fromReserve(reserve),
    );
  }
}
