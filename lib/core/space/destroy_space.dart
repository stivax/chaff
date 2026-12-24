/// Crypto-erase, and nothing more.
library;

import '../container/container_file.dart';
import '../container/copy_on_write.dart';
import '../container/geometry.dart' show rootGenerations;
import '../container/occupancy_store.dart';
import '../container/root_locator.dart';
import '../container/space_allocator.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/file_times.dart';
import 'open_space.dart';

/// Destroys a space by making its roots unopenable.
class SpaceDestroyer {
  const SpaceDestroyer({
    required CopyOnWriteWriter writer,
    required RootLocator locator,
    required OccupancyStore occupancy,
    required SecureKeyAllocator allocator,
    required FileTimes fileTimes,
  }) : _writer = writer,
       _locator = locator,
       _occupancy = occupancy,
       _allocator = allocator,
       _fileTimes = fileTimes;

  final CopyOnWriteWriter _writer;
  final RootLocator _locator;
  final OccupancyStore _occupancy;
  final SecureKeyAllocator _allocator;
  final FileTimes _fileTimes;

  /// Overwrites both roots with noise, returns the blocks, wipes the keys.
  Future<void> destroy({
    required ContainerFile container,
    required OpenedSpace space,
    required SpaceOwnership ownership,
    required SecureKey occupancyKey,
  }) async {
    try {
      // The live one is `space.rootPosition`.
      for (var g = 0; g < rootGenerations; g++) {
        final position = _locator.positionFor(
          kek: space.kek,
          geometry: container.geometry,
          generation: g,
          probe: space.rootProbe,
        );
        final ephemeral = _allocator.allocate(32);
        try {
          // Seeded, or the noise is a label. This line was missing:
          // `sodium_malloc` fills with `0xDB`, so both destroyed roots
          // authenticated under the public key `DB × 32` and an offline reader
          // could point at them without any secret.
          _writer.reseed(ephemeral);
          await container.writeBlock(
            position,
            _writer.noise(ephemeralKey: ephemeral),
          );
        } finally {
          ephemeral.dispose();
        }
      }
      await container.flush();

      final occ = await _occupancy.loadOrExhausted(
        container: container,
        occupancyKey: occupancyKey,
      );
      occ.ledger.restore(<int>[
        for (final run in ownership.runs)
          for (var i = run.start; i < run.start + run.count; i++) i,
      ]);
      await _occupancy.save(
        container: container,
        occupancyKey: occupancyKey,
        occupancy: occ,
      );
      _fileTimes.reset(container.path);
    } finally {
      // `wipe(space.dek); wipe(space.kek)` — and it runs even if the release
      // above threw. A space whose roots are already noise but whose keys are
      // still live in this process is strictly worse than either end state.
      space.dispose();
    }
  }
}
