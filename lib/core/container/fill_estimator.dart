/// Extrapolating from one budget rather than writing the real container twice
/// keeps the probe a fraction of the thing it estimates.
library;

import 'dart:io';
import 'dart:typed_data';

import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import 'block_codec.dart';
import 'container_file.dart';
import 'geometry.dart' show blockBytes;
import '../session/write_budget.dart' show writeBudgetBlocks;

/// How many blocks are written between forced flushes. Small enough that
/// dirty-page writeback dominates the measurement; large enough that flush
/// overhead does not.
const int fillProbeFlushEvery = 64;

/// How a prober puts one sealed block somewhere. The product implementation
/// writes the scratch file; a test replaces it with a sleeping writer.
typedef ProbeWriter = Future<void> Function(int index, Uint8List block);

class FillEstimator {
  FillEstimator({
    required BlockCodec codec,
    required SecureKeyAllocator allocator,
  }) : _codec = codec,
       _allocator = allocator;

  static final int _probeBlocks = writeBudgetBlocks;

  final BlockCodec _codec;
  final SecureKeyAllocator _allocator;

  /// One real probe, returning the per-block cost.
  Future<Duration?> measurePerBlock({
    required String probePath,
    ProbeWriter? writer,
  }) async {
    final scratch = File('$probePath.tmp');
    ContainerFile? container;
    try {
      if (scratch.existsSync()) scratch.deleteSync();
      container = await ContainerFile.createWrite(
        scratch,
        _probeBlocks * blockBytes,
      );

      var sinceFlush = 0;
      final clock = Stopwatch()..start();
      for (var i = 0; i < _probeBlocks; i++) {
        final key = _ephemeral();
        late final Uint8List block;
        try {
          block = _codec.noiseBlock(ephemeralKey: key);
        } finally {
          key.dispose();
        }
        if (writer == null) {
          await container.writeBlock(i, block);
        } else {
          await writer(i, block);
        }
        sinceFlush++;
        if (sinceFlush == fillProbeFlushEvery) {
          sinceFlush = 0;
          await container.flush();
        }
      }
      await container.flush();
      clock.stop();

      return Duration(microseconds: clock.elapsedMicroseconds ~/ _probeBlocks);
    } catch (_) {
      return null;
    } finally {
      try {
        await container?.close();
      } catch (_) {
        // Already dead — that is what the null above was about.
      }
      try {
        if (scratch.existsSync()) scratch.deleteSync();
      } catch (_) {
        // Best effort.
      }
    }
  }

  /// `estimate(sizeBytes)` — pure arithmetic over one measurement.
  static Duration? extrapolate(Duration? perBlock, int sizeBytes) =>
      perBlock == null ? null : perBlock * (sizeBytes ~/ blockBytes);

  /// The product entry: probe once, answer once.
  Future<Duration?> estimate({
    required String probePath,
    required int sizeBytes,
    ProbeWriter? writer,
  }) async => extrapolate(
    await measurePerBlock(probePath: probePath, writer: writer),
    sizeBytes,
  );

  SecureKey _ephemeral() {
    final key = _allocator.allocate(32);
    final seed = _codec.randomBytes(32);
    key.bytes.setAll(0, seed);
    seed.fillRange(0, seed.length, 0);
    return key;
  }
}
