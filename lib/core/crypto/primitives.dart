/// Ergonomic wrappers over the raw FFI bindings.
library;

import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../keys/secure_key.dart';
import 'libsodium_bindings.dart';

/// HKDF-SHA-512 and XChaCha20-Poly1305 over Dart buffers.
class CryptoPrimitives {
  const CryptoPrimitives(this._sodium);

  final LibsodiumBindings _sodium;

  /// `Argon2id(secret, salt, profile) → out`.
  void argon2id({
    required SecureKey secret,
    required Uint8List salt,
    required Argon2Profile profile,
    required SecureKey out,
  }) {
    if (salt.length != saltBytes) {
      throw ArgumentError.value(
        salt.length,
        'salt',
        'must be exactly $saltBytes bytes',
      );
    }
    final saltPtr = calloc<Uint8>(saltBytes);
    try {
      saltPtr.asTypedList(saltBytes).setAll(0, salt);
      final rc = _sodium.pwhash(
        _pointerOf(out),
        out.length,
        _pointerOf(secret),
        secret.length,
        saltPtr,
        profile.opsLimit,
        profile.memLimit,
        argon2id13,
      );
      if (rc != 0) {
        throw StateError('crypto_pwhash failed — memory refused');
      }
    } finally {
      calloc.free(saltPtr);
    }
  }

  /// `HKDF-SHA-512(ikm, salt, info) → out`, RFC 5869.
  void hkdf({
    required SecureKey ikm,
    required Uint8List salt,
    required Uint8List info,
    required SecureKey out,
  }) {
    final prk = calloc<Uint8>(hkdfPrkBytes);
    final saltPtr = calloc<Uint8>(salt.length);
    final infoPtr = calloc<Uint8>(info.length);
    try {
      if (salt.isNotEmpty) saltPtr.asTypedList(salt.length).setAll(0, salt);
      if (info.isNotEmpty) infoPtr.asTypedList(info.length).setAll(0, info);

      final ikmPtr = _pointerOf(ikm);
      if (_sodium.hkdfExtract(prk, saltPtr, salt.length, ikmPtr, ikm.length) !=
          0) {
        throw StateError('hkdf extract failed');
      }
      if (_sodium.hkdfExpand(
            _pointerOf(out),
            out.length,
            infoPtr,
            info.length,
            prk,
          ) !=
          0) {
        throw StateError('hkdf expand failed');
      }
    } finally {
      _sodium.memzero(prk, hkdfPrkBytes);
      calloc
        ..free(prk)
        ..free(saltPtr)
        ..free(infoPtr);
    }
  }

  /// Seals [plaintext] into `ciphertext ‖ tag`.
  Uint8List seal({
    required SecureKey key,
    required Uint8List nonce,
    required Uint8List plaintext,
  }) {
    _checkAead(key, nonce);
    final cLen = calloc<Uint64>();
    final c = calloc<Uint8>(plaintext.length + aeadTagBytes);
    final m = calloc<Uint8>(plaintext.length);
    final n = calloc<Uint8>(aeadNonceBytes);
    try {
      m.asTypedList(plaintext.length).setAll(0, plaintext);
      n.asTypedList(aeadNonceBytes).setAll(0, nonce);
      final rc = _sodium.aeadEncrypt(
        c,
        cLen,
        m,
        plaintext.length,
        nullptr,
        0,
        nullptr,
        n,
        _pointerOf(key),
      );
      if (rc != 0) throw StateError('aead seal failed');
      return Uint8List.fromList(c.asTypedList(cLen.value));
    } finally {
      _sodium.memzero(m, plaintext.length);
      calloc
        ..free(cLen)
        ..free(c)
        ..free(m)
        ..free(n);
    }
  }

  /// Opens `ciphertext ‖ tag`, or returns `null`.
  Uint8List? open({
    required SecureKey key,
    required Uint8List nonce,
    required Uint8List ciphertext,
  }) {
    _checkAead(key, nonce);
    if (ciphertext.length < aeadTagBytes) return null;
    final mLen = calloc<Uint64>();
    final m = calloc<Uint8>(ciphertext.length);
    final c = calloc<Uint8>(ciphertext.length);
    final n = calloc<Uint8>(aeadNonceBytes);
    try {
      c.asTypedList(ciphertext.length).setAll(0, ciphertext);
      n.asTypedList(aeadNonceBytes).setAll(0, nonce);
      final rc = _sodium.aeadDecrypt(
        m,
        mLen,
        nullptr,
        c,
        ciphertext.length,
        nullptr,
        0,
        n,
        _pointerOf(key),
      );
      if (rc != 0) return null;
      return Uint8List.fromList(m.asTypedList(mLen.value));
    } finally {
      _sodium.memzero(m, ciphertext.length);
      calloc
        ..free(mLen)
        ..free(m)
        ..free(c)
        ..free(n);
    }
  }

  /// Checked in Dart because the C side cannot check: it takes bare pointers.
  static void _checkAead(SecureKey key, Uint8List nonce) {
    if (key.length != aeadKeyBytes) {
      throw ArgumentError.value(
        key.length,
        'key',
        'must be exactly $aeadKeyBytes bytes',
      );
    }
    if (nonce.length != aeadNonceBytes) {
      throw ArgumentError.value(
        nonce.length,
        'nonce',
        'must be exactly $aeadNonceBytes bytes',
      );
    }
  }

  static Pointer<Uint8> _pointerOf(SecureKey key) => key.pointer;
}
