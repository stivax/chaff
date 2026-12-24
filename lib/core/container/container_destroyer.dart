/// What is honestly destroyed, and what is not. Replacing the keys makes the
/// old occupancy structures and every burn-class or hardware-bound space
/// underivable.
library;

import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/keystore.dart';
import 'block_codec.dart';
import 'container_file.dart';
import 'container_initialiser.dart';
import 'container_location.dart';
import 'destruction_state.dart';
import 'geometry.dart';

class ContainerDestroyer {
  ContainerDestroyer({
    required ContainerLocation location,
    required ContainerInitialiser initialiser,
    required DestructionStateStore state,
    required Keystore keystore,
    required BlockCodec codec,
    required SecureKeyAllocator allocator,
    required CryptoPrimitives crypto,
  }) : _location = location,
       _initialiser = initialiser,
       _state = state,
       _keystore = keystore,
       _codec = codec,
       _allocator = allocator,
       _crypto = crypto;

  final ContainerLocation _location;
  final ContainerInitialiser _initialiser;
  final DestructionStateStore _state;
  final Keystore _keystore;
  final BlockCodec _codec;
  final SecureKeyAllocator _allocator;
  final CryptoPrimitives _crypto;

  /// Two, and the number is load-bearing.
  static const int passes = 2;

  /// Finishes a destruction that is owed. Called at every launch and before
  /// every open or create attempt.
  Future<bool> resumeIfInterrupted() async {
    if (!_state.load().owed) return false;
    if (_location.containerIsAbsent()) {
      // The interruption landed after the unlink and before the re-fill. No
      // container is the finished state as far as anything above here is
      // concerned: the shell routes to setup, which is what a destroyed
      // installation is supposed to look like.
      _state.delete();
      return true;
    }
    await _destroy();
    return true;
  }

  /// One failed open. Destroys the container when the run reaches the threshold
  /// and the user armed it.
  Future<bool> onFailedOpen({required bool armed}) async {
    // Unarmed installations keep no count at all: see `destruction_state.dart`
    // on why the absence of the file is itself worth having.
    if (!armed) return false;
    // The count as saved, never as computed: an unsaved failure does not count,
    // which is the direction that destroys nothing.
    if (_state.recordFailure() < destructionThreshold) return false;
    await _destroy();
    return true;
  }

  /// One successful entry into an existing space. Ends the run.
  void onSuccess() => _state.clearFailures();

  /// The space is being left: the last moment a reset that did not land can be
  /// tried again before the process may end.
  void onLeave() => _state.retryReset();

  Future<void> _destroy() async {
    final file = _location.containerFile;
    // One that cannot be examined throws at the next line, and stays owed.
    if (_location.containerIsAbsent()) {
      _state.delete();
      return;
    }
    final sizeBytes = file.lengthSync();

    // Durable before the first byte changes, and read back before it is
    // believed.
    if (!_state.markDestroying()) {
      throw StateError('the destruction marker did not persist');
    }

    final container = await ContainerFile.openWrite(file);
    try {
      final total = ContainerGeometry(sizeBytes: sizeBytes).totalBlocks;
      // One allocation across both passes, re-seeded per block.
      final ephemeral = _allocator.allocate(32);
      try {
        for (var pass = 0; pass < passes; pass++) {
          for (var i = 0; i < total; i++) {
            _reseed(ephemeral);
            await container.writeBlock(
              i,
              _codec.noiseBlock(ephemeralKey: ephemeral),
            );
          }
          await container.flush();
        }
      } finally {
        ephemeral.dispose();
      }
    } finally {
      await container.close();
    }

    // The irreversible half, and the only one that is. All three keys, not the
    // occupancy key alone.
    await _keystore.replaceAllKeys();

    // The bytes are already twice overwritten.
    file.deleteSync();

    // The marker is cleared here — before a new container exists, never after.
    // Everything the destruction owed is done at this line: the bytes are twice
    // overwritten, the old keys are gone, the name is unlinked.
    if (!_state.clearDestroying()) {
      throw StateError('the destruction marker did not clear');
    }

    // Closed here rather than leaked: `initialise` hands back the container
    // open for writing, and nothing in this path is going to write through it.
    final refilled = await _initialiser.initialise(
      target: file,
      sizeBytes: sizeBytes,
      occupancyKey: () => _keystore.occupancyKey(crypto: _crypto),
    );
    await refilled?.close();
    if (!_location.hasContainer()) _state.delete();
  }

  /// Fresh key material into a reused allocation — `INITIALISE_CONTAINER`'s
  /// `_reseed`, with the identical argument: the key of each block must be
  /// fresh, its address need not be.
  void _reseed(SecureKey key) {
    final seed = _codec.randomBytes(32);
    key.bytes.setAll(0, seed);
    seed.fillRange(0, seed.length, 0);
  }
}
