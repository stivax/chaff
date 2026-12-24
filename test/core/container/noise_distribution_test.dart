/// Noise and real ciphertext are one distributional family.
@TestOn('vm')
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:flutter_test/flutter_test.dart';

/// Proportion of one bits. Uniform data sits at 0.5.
double onesFraction(List<int> bytes) {
  var ones = 0;
  for (final b in bytes) {
    ones +=
        (b & 1) +
        ((b >> 1) & 1) +
        ((b >> 2) & 1) +
        ((b >> 3) & 1) +
        ((b >> 4) & 1) +
        ((b >> 5) & 1) +
        ((b >> 6) & 1) +
        ((b >> 7) & 1);
  }
  return ones / (bytes.length * 8);
}

/// Chi-square over the 256 byte values, 255 degrees of freedom.
double byteChiSquare(List<int> bytes) {
  final counts = List<int>.filled(256, 0);
  for (final b in bytes) {
    counts[b]++;
  }
  final expected = bytes.length / 256;
  var chi = 0.0;
  for (final c in counts) {
    final d = c - expected;
    chi += d * d / expected;
  }
  return chi;
}

/// Where a uniform source's chi-square lies, with a false-red rate this suite
/// can afford.
const double chiUpper = 450;
const double chiLower = 120;

void main() {
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    crypto = CryptoPrimitives(sodium);
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    codec = BlockCodec(crypto: crypto);
  });

  tearDownAll(() => allocator.disposeAll());

  SecureKey keyOf(int seed) {
    final k = allocator.allocate(32);
    for (var i = 0; i < 32; i++) {
      k.bytes[i] = (seed * 31 + i * 7) & 0xFF;
    }
    return k;
  }

  /// The ciphertext of [count] noise blocks, nonces excluded.
  Uint8List noiseBytes(int count) {
    final out = BytesBuilder();
    for (var i = 0; i < count; i++) {
      final key = keyOf(i + 1);
      try {
        out.add(
          Uint8List.sublistView(
            codec.noiseBlock(ephemeralKey: key),
            nonceBytes,
          ),
        );
      } finally {
        key.dispose();
      }
    }
    return out.takeBytes();
  }

  /// The ciphertext of [count] real blocks carrying ordinary content.
  Uint8List realBytes(int count) {
    final out = BytesBuilder();
    for (var i = 0; i < count; i++) {
      final key = keyOf(i + 5000);
      try {
        out.add(
          Uint8List.sublistView(
            codec.seal(
              key: key,
              payload: BlockPayload(
                type: BlockType.indexBlock,
                flags: 0,
                // Text, which is about as far from uniform as a body gets.
                body: Uint8List.fromList(
                  List<int>.generate(4096, (j) => 0x20 + (j % 60)),
                ),
              ),
            ),
            nonceBytes,
          ),
        );
      } finally {
        key.dispose();
      }
    }
    return out.takeBytes();
  }

  group('cipher-generated noise is still uniform', () {
    test('the bits are balanced, and the control is not', () {
      final noise = noiseBytes(24);
      expect(noise.length, greaterThan(1000000));

      expect(
        onesFraction(noise),
        closeTo(0.5, 0.002),
        reason: 'a stream cipher output that is not bit-balanced is not one',
      );

      // The control. A body of ASCII text has its high bit clear, so its
      // ones-fraction is far from 0.5.
      final skewed = Uint8List.fromList(
        List<int>.generate(noise.length, (i) => 0x41 + (i % 26)),
      );
      expect(onesFraction(skewed), isNot(closeTo(0.5, 0.002)));
    });

    test('the byte distribution is flat, and the control is not', () {
      final chi = byteChiSquare(noiseBytes(24));
      expect(
        chi,
        lessThan(chiUpper),
        reason:
            'chi-square over 255 d.f. exceeded a bound a uniform source '
            'crosses once in 10¹² runs',
      );
      expect(
        chi,
        greaterThan(chiLower),
        reason:
            'a chi-square that is too *low* is its own defect — it means the '
            'bytes are more evenly spread than chance allows, which is what a '
            'counter or a permutation looks like, not a cipher',
      );

      // The controls, one per bound. A source with only 26 values used must
      // land above the upper one; a counter — every byte value equally often,
      // the "too even" defect — must land below the lower one.
      expect(
        byteChiSquare(
          Uint8List.fromList(
            List<int>.generate(1 << 20, (i) => 0x41 + (i % 26)),
          ),
        ),
        greaterThan(chiUpper),
      );
      expect(
        byteChiSquare(
          Uint8List.fromList(List<int>.generate(1 << 20, (i) => i & 0xFF)),
        ),
        lessThan(chiLower),
      );
    });

    test('noise and real ciphertext agree on both statistics', () {
      final noise = noiseBytes(16);
      final real = realBytes(16);

      expect(
        (onesFraction(noise) - onesFraction(real)).abs(),
        lessThan(0.002),
        reason:
            'a gap here is a distinguisher, and comparing two images would show it',
      );
      expect(byteChiSquare(noise), lessThan(chiUpper));
      expect(byteChiSquare(real), lessThan(chiUpper));
    });

    test('two noise blocks are never equal, and never zero', () {
      // The payload is `AEAD(k, n_seed, 0)`, which is the keystream; sealing it
      // under the same nonce would compute `keystream ⊕ keystream` — a block of
      // zeros, written across the whole container. `_distinctNonce` is what
      // prevents it.
      final key = keyOf(9);
      try {
        final blocks = <String>{};
        for (var i = 0; i < 32; i++) {
          final block = codec.noiseBlock(ephemeralKey: key);
          final body = Uint8List.sublistView(block, nonceBytes);
          expect(
            body.any((b) => b != 0),
            isTrue,
            reason:
                'a noise block of zeros means the seed nonce equalled the '
                'seal nonce — every space in the container would be lost',
          );
          expect(blocks.add(body.join(',')), isTrue, reason: 'blocks repeated');
        }
      } finally {
        key.dispose();
      }
    });

    test('a seed nonce forced onto the seal nonce is re-rolled '
        '', () {
      // The deterministic negative control the test above cannot be.
      final script = _ScriptedRandom([
        ...List<int>.filled(24, 0xAA), // The seal nonce
        ...List<int>.filled(24, 0xAA), // first seed candidate — collides
        ...List<int>.filled(24, 0xBB), // second candidate — accepted
      ]);
      final forced = BlockCodec(crypto: crypto, random: script);

      final key = keyOf(9);
      try {
        final block = forced.noiseBlock(ephemeralKey: key);

        // The collision really was arranged: the on-disk nonce is the
        // scripted one. Without this line the test could pass while forcing
        // nothing.
        expect(
          Uint8List.sublistView(block, 0, nonceBytes),
          everyElement(0xAA),
          reason: 'the scripted seal nonce did not land on disk',
        );

        final body = Uint8List.sublistView(block, nonceBytes);
        expect(
          body.any((b) => b != 0),
          isTrue,
          reason:
              'the seed nonce was forced onto the seal nonce and the guard '
              'did not save it — this is keystream ⊕ keystream, zeros '
              'across a whole container',
        );
        expect(
          script.draws,
          72,
          reason:
              'one seal nonce plus a rejected '
              'and an accepted seed candidate — a different count means the '
              'draw protocol drifted',
        );
      } finally {
        key.dispose();
      }
    });
  });
}

/// A `Random` over a fixed byte sequence, for forcing nonce collisions.
class _ScriptedRandom implements Random {
  _ScriptedRandom(this._bytes);

  final List<int> _bytes;
  int _i = 0;

  /// Bytes handed out so far — an assertion surface, not just bookkeeping.
  int get draws => _i;

  @override
  int nextInt(int max) {
    assert(max == 256, 'the codec draws bytes; anything else is unexpected');
    final b = _bytes[_i % _bytes.length];
    _i++;
    return b;
  }

  @override
  bool nextBool() => throw UnimplementedError();

  @override
  double nextDouble() => throw UnimplementedError();
}
