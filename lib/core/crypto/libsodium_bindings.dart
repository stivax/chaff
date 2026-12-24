/// Hand-written `dart:ffi` bindings to libsodium.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// Native signatures

typedef _SodiumInitNative = Int32 Function();
typedef SodiumInitDart = int Function();

typedef _PwhashNative =
    Int32 Function(
      Pointer<Uint8> out,
      Uint64 outlen,
      Pointer<Uint8> passwd,
      Uint64 passwdlen,
      Pointer<Uint8> salt,
      Uint64 opslimit,
      Size memlimit,
      Int32 alg,
    );
typedef PwhashDart =
    int Function(
      Pointer<Uint8> out,
      int outlen,
      Pointer<Uint8> passwd,
      int passwdlen,
      Pointer<Uint8> salt,
      int opslimit,
      int memlimit,
      int alg,
    );

typedef _HkdfExtractNative =
    Int32 Function(
      Pointer<Uint8> prk,
      Pointer<Uint8> salt,
      Size saltLen,
      Pointer<Uint8> ikm,
      Size ikmLen,
    );
typedef HkdfExtractDart =
    int Function(
      Pointer<Uint8> prk,
      Pointer<Uint8> salt,
      int saltLen,
      Pointer<Uint8> ikm,
      int ikmLen,
    );

typedef _HkdfExpandNative =
    Int32 Function(
      Pointer<Uint8> out,
      Size outLen,
      Pointer<Uint8> ctx,
      Size ctxLen,
      Pointer<Uint8> prk,
    );
typedef HkdfExpandDart =
    int Function(
      Pointer<Uint8> out,
      int outLen,
      Pointer<Uint8> ctx,
      int ctxLen,
      Pointer<Uint8> prk,
    );

typedef _AeadEncryptNative =
    Int32 Function(
      Pointer<Uint8> c,
      Pointer<Uint64> clen,
      Pointer<Uint8> m,
      Uint64 mlen,
      Pointer<Uint8> ad,
      Uint64 adlen,
      Pointer<Uint8> nsec,
      Pointer<Uint8> npub,
      Pointer<Uint8> k,
    );
typedef AeadEncryptDart =
    int Function(
      Pointer<Uint8> c,
      Pointer<Uint64> clen,
      Pointer<Uint8> m,
      int mlen,
      Pointer<Uint8> ad,
      int adlen,
      Pointer<Uint8> nsec,
      Pointer<Uint8> npub,
      Pointer<Uint8> k,
    );

typedef _AeadDecryptNative =
    Int32 Function(
      Pointer<Uint8> m,
      Pointer<Uint64> mlen,
      Pointer<Uint8> nsec,
      Pointer<Uint8> c,
      Uint64 clen,
      Pointer<Uint8> ad,
      Uint64 adlen,
      Pointer<Uint8> npub,
      Pointer<Uint8> k,
    );
typedef AeadDecryptDart =
    int Function(
      Pointer<Uint8> m,
      Pointer<Uint64> mlen,
      Pointer<Uint8> nsec,
      Pointer<Uint8> c,
      int clen,
      Pointer<Uint8> ad,
      int adlen,
      Pointer<Uint8> npub,
      Pointer<Uint8> k,
    );

typedef _MallocNative = Pointer<Uint8> Function(Size size);
typedef MallocDart = Pointer<Uint8> Function(int size);
typedef _FreeNative = Void Function(Pointer<Uint8> p);
typedef FreeDart = void Function(Pointer<Uint8> p);
typedef _MemzeroNative = Void Function(Pointer<Uint8> p, Size len);
typedef MemzeroDart = void Function(Pointer<Uint8> p, int len);
typedef _VersionNative = Pointer<Utf8> Function();
typedef VersionDart = Pointer<Utf8> Function();

/// Thin, hand-written access to the four primitive groups.
class LibsodiumBindings {
  LibsodiumBindings._(DynamicLibrary lib)
    : _init = lib.lookupFunction<_SodiumInitNative, SodiumInitDart>(
        'sodium_init',
      ),
      _version = lib.lookupFunction<_VersionNative, VersionDart>(
        'sodium_version_string',
      ),
      pwhash = lib.lookupFunction<_PwhashNative, PwhashDart>('crypto_pwhash'),
      hkdfExtract = lib.lookupFunction<_HkdfExtractNative, HkdfExtractDart>(
        'crypto_kdf_hkdf_sha512_extract',
      ),
      hkdfExpand = lib.lookupFunction<_HkdfExpandNative, HkdfExpandDart>(
        'crypto_kdf_hkdf_sha512_expand',
      ),
      aeadEncrypt = lib.lookupFunction<_AeadEncryptNative, AeadEncryptDart>(
        'crypto_aead_xchacha20poly1305_ietf_encrypt',
      ),
      aeadDecrypt = lib.lookupFunction<_AeadDecryptNative, AeadDecryptDart>(
        'crypto_aead_xchacha20poly1305_ietf_decrypt',
      ),
      secureMalloc = lib.lookupFunction<_MallocNative, MallocDart>(
        'sodium_malloc',
      ),
      secureFree = lib.lookupFunction<_FreeNative, FreeDart>('sodium_free'),
      memzero = lib.lookupFunction<_MemzeroNative, MemzeroDart>(
        'sodium_memzero',
      );

  final SodiumInitDart _init;
  final VersionDart _version;

  final PwhashDart pwhash;
  final HkdfExtractDart hkdfExtract;
  final HkdfExpandDart hkdfExpand;
  final AeadEncryptDart aeadEncrypt;
  final AeadDecryptDart aeadDecrypt;
  final MallocDart secureMalloc;
  final FreeDart secureFree;
  final MemzeroDart memzero;

  static LibsodiumBindings? _instance;

  /// Opens libsodium and initialises it.
  factory LibsodiumBindings.open({String? hostLibraryPath}) {
    final existing = _instance;
    if (existing != null) return existing;

    final DynamicLibrary lib;
    if (Platform.isAndroid) {
      lib = DynamicLibrary.open('libsodium.so');
    } else {
      lib = hostLibraryPath == null
          ? _openDefaultHost()
          : DynamicLibrary.open(hostLibraryPath);
    }

    final bindings = LibsodiumBindings._(lib);
    // sodium_init returns 0 on success, 1 if already initialised, -1 on
    // failure.
    if (bindings._init() < 0) {
      throw StateError('sodium_init failed');
    }
    return _instance = bindings;
  }

  static DynamicLibrary _openDefaultHost() {
    if (Platform.isMacOS) {
      const library = 'opt/libsodium/lib/libsodium.dylib';
      try {
        return DynamicLibrary.open('/usr/local/$library');
      } on ArgumentError {
        return DynamicLibrary.open('/opt/homebrew/$library');
      }
    }
    // 1.0.20's SONAME. Ubuntu's apt package is a different library (1.0.18,
    // `.so.23`) missing HKDF entirely.
    if (Platform.isLinux) return DynamicLibrary.open('libsodium.so.26');
    throw UnsupportedError('no default libsodium path for this host');
  }

  String get versionString => _version().toDartString();
}

/// Argon2id parameters.
class Argon2Profile {
  const Argon2Profile._({required this.opsLimit, required this.memLimit});

  /// `P0` — 256 MB, 3 iterations.
  static const p0 = Argon2Profile._(opsLimit: 3, memLimit: 256 * 1024 * 1024);

  final int opsLimit;
  final int memLimit;
}

/// `crypto_pwhash_ALG_ARGON2ID13`.
const int argon2id13 = 2;

/// Sizes, named so call sites do not carry bare integers.
const int saltBytes = 16;
const int aeadKeyBytes = 32;
const int aeadNonceBytes = 24;
const int aeadTagBytes = 16;
const int hkdfPrkBytes = 64;
