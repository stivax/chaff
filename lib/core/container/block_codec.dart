/// Turning a 64 KiB block on disk into a payload, and back.
library;

import 'dart:math';
import 'dart:typed_data';

import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import 'block.dart';
import 'geometry.dart';

/// Reads and writes the on-disk block envelope. The read half of [BlockCodec].
abstract interface class BlockOpener {
  /// [onAuthenticated] fires when the tag holds, before the payload is read: a
  /// `null` after it is a block this key opened and this build cannot use.
  BlockPayload? open({
    required SecureKey key,
    required Uint8List block,
    void Function()? onAuthenticated,
  });
}

class BlockCodec implements BlockOpener {
  BlockCodec({required CryptoPrimitives crypto, Random? random})
    : _crypto = crypto,
      _random = random ?? Random.secure();

  final CryptoPrimitives _crypto;
  final Random _random;

  /// Decrypts and parses a block.
  @override
  BlockPayload? open({
    required SecureKey key,
    required Uint8List block,
    void Function()? onAuthenticated,
  }) {
    if (block.length != blockBytes) return null;
    final nonce = Uint8List.sublistView(block, 0, nonceBytes);
    final ciphertext = Uint8List.sublistView(block, nonceBytes);
    final payload = _crypto.open(
      key: key,
      nonce: nonce,
      ciphertext: ciphertext,
    );
    if (payload == null) return null;
    onAuthenticated?.call();
    final parsed = BlockPayload.parse(payload);
    if (parsed == null) payload.fillRange(0, payload.length, 0);
    return parsed;
  }

  /// Seals a payload into a full block with a fresh random nonce.
  Uint8List seal({required SecureKey key, required BlockPayload payload}) {
    final nonce = randomBytes(nonceBytes);
    final plaintext = payload.serialise(randomBytes);
    final sealed = _crypto.seal(key: key, nonce: nonce, plaintext: plaintext);
    if (sealed.length != blockBytes - nonceBytes) {
      throw StateError(
        'sealed length ${sealed.length} is not $payloadBytes '
        'plus a tag — the block geometry and the AEAD disagree',
      );
    }
    final out = Uint8List(blockBytes);
    out.setRange(0, nonceBytes, nonce);
    out.setRange(nonceBytes, blockBytes, sealed);
    return out;
  }

  /// A block that no key opens.
  Uint8List noiseBlock({required SecureKey ephemeralKey}) {
    final k = ephemeralKey.bytes;
    if (k.every((b) => b == k[0])) {
      throw StateError('noise under an unseeded key');
    }
    final nonce = randomBytes(nonceBytes);
    final seedNonce = _distinctNonce(nonce);

    // Through the AEAD it is 0.8 minutes.
    final generated = _crypto.seal(
      key: ephemeralKey,
      nonce: seedNonce,
      plaintext: _zeroPayload,
    );
    final sealed = _crypto.seal(
      key: ephemeralKey,
      nonce: nonce,
      plaintext: Uint8List.sublistView(generated, 0, payloadBytes),
    );
    final out = Uint8List(blockBytes);
    out.setRange(0, nonceBytes, nonce);
    out.setRange(nonceBytes, blockBytes, sealed);
    return out;
  }

  /// A nonce that is not [other], for the seed stream.
  Uint8List _distinctNonce(Uint8List other) {
    while (true) {
      final candidate = randomBytes(nonceBytes);
      for (var i = 0; i < nonceBytes; i++) {
        if (candidate[i] != other[i]) return candidate;
      }
    }
  }

  /// Reused, because allocating 64 KiB of zeros per block is the cost was about
  /// removing.
  static final Uint8List _zeroPayload = Uint8List(payloadBytes);

  /// Random bytes for nonces and padding.
  Uint8List randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }
}
