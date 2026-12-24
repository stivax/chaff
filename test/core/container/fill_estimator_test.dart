/// The repo's deepest lesson applied to: an estimate that cannot fail is
/// measuring nothing.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/fill_estimator.dart';
import 'package:chaff/core/container/geometry.dart' show blockBytes;
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:flutter_test/flutter_test.dart';

const gib = 1024 * 1024 * 1024;

void main() {
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late Directory tmp;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('chaff_estimator');
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  FillEstimator estimator() =>
      FillEstimator(codec: codec, allocator: allocator);

  String probePath() => '${tmp.path}/container.probe';

  group('the fill-time estimator', () {
    test('(i) the estimate is the measured per-block cost scaled by the '
        'target block count — MUTATION CONTROL: removing extrapolation '
        'turns this red', () async {
      // The probe writes `writeBudgetBlocks` (512) blocks and reports a
      // per-block cost; an 8 MiB target is 128 blocks, so `estimate` must
      // return ≈128× what `measurePerBlock` returns through the same writer.
      const targetBytes = 8 * 1024 * 1024;
      const targetBlocks = targetBytes ~/ blockBytes; // 128
      Future<void> writer(int index, Uint8List block) => Future<void>.value();

      final perBlock = await estimator().measurePerBlock(
        probePath: probePath(),
        writer: writer,
      );
      final estimate = await estimator().estimate(
        probePath: probePath(),
        sizeBytes: targetBytes,
        writer: writer,
      );

      expect(perBlock, isNotNull);
      expect(estimate, isNotNull);
      expect(
        perBlock!.inMicroseconds,
        greaterThan(0),
        reason:
            'a per-block cost of zero would make the ratio below '
            'meaningless rather than merely wrong',
      );

      final ratio = estimate!.inMicroseconds / perBlock.inMicroseconds;
      // Dropping the ×blocks scaling returns ratio ≈ 1, which is red by 16×
      // against the lower edge — the control still fails decisively without the
      // bound depending on how fast the machine is.
      expect(
        ratio,
        greaterThan(targetBlocks / 8),
        reason:
            '$ratio× — `estimate` came back near the raw per-block '
            'figure, so the ×$targetBlocks scaling is missing',
      );
      expect(
        ratio,
        lessThan(targetBlocks * 8),
        reason:
            '$ratio× — beyond any probe-to-probe drift; a runaway '
            'constant has been multiplied in',
      );
    });

    test('(ii) figures grow with size, in exact proportion', () {
      final perBlock = const Duration(microseconds: 1379);
      final oneGiB = FillEstimator.extrapolate(perBlock, gib);
      expect(oneGiB, perBlock * (gib ~/ blockBytes));
      expect(FillEstimator.extrapolate(perBlock, 2 * gib), oneGiB! * 2);
      expect(FillEstimator.extrapolate(perBlock, 4 * gib), oneGiB * 4);
      expect(FillEstimator.extrapolate(perBlock, 8 * gib), oneGiB * 8);
    });

    test('(iii) the scratch exists at full length DURING the probe and is '
        'gone after it — whoever wins or loses', () async {
      int? seenLength;
      final estimate = await estimator().estimate(
        probePath: probePath(),
        sizeBytes: gib,
        writer: (index, block) {
          final f = File('${probePath()}.tmp');
          if (index == 0) {
            seenLength = f.existsSync() ? f.lengthSync() : null;
          }
          return Future.value();
        },
      );
      expect(estimate, isNotNull);
      expect(
        seenLength,
        512 * blockBytes,
        reason:
            'the probe did not claim its whole extent up front — the '
            'measurement would include allocation, which differs per device',
      );
      expect(
        File('${probePath()}.tmp').existsSync(),
        isFalse,
        reason:
            'a leftover scratch beside every container forever is exactly '
            'the litter the container format refuses',
      );
    });

    test(
      '(iv) a failed probe degrades to null — once, quietly, cleaned up',
      () async {
        Uint8List? lastSeen;
        final estimate = await estimator().estimate(
          probePath: probePath(),
          sizeBytes: gib,
          writer: (index, block) async {
            lastSeen = block;
            if (index == 7) throw StateError('the volume went away');
          },
        );

        expect(estimate, isNull);
        expect(
          lastSeen,
          isNotNull,
          reason: 'the premise: the probe ran before it died',
        );
        expect(
          File('${probePath()}.tmp').existsSync(),
          isFalse,
          reason: 'failure cleans up too',
        );
      },
    );
  });
}
