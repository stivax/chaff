library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:cryptography/cryptography.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// Runs `crypto_pwhash` over a fixed input and returns the tag.
Uint8List _argon2id(
  LibsodiumBindings s,
  String password,
  Uint8List salt,
  Argon2Profile profile, {
  int outLen = 32,
}) {
  // `utf8`, not `codeUnits` — the production path encodes the typed secret as
  // UTF-8 (`secret_bytes.dart`), and a helper that disagreed would test
  // Argon2id over different bytes than any user ever produces.
  final pw = utf8.encode(password);
  final out = calloc<Uint8>(outLen);
  final pwPtr = calloc<Uint8>(pw.length);
  final saltPtr = calloc<Uint8>(saltBytes);
  try {
    pwPtr.asTypedList(pw.length).setAll(0, pw);
    saltPtr.asTypedList(saltBytes).setAll(0, salt);
    final rc = s.pwhash(
      out,
      outLen,
      pwPtr,
      pw.length,
      saltPtr,
      profile.opsLimit,
      profile.memLimit,
      argon2id13,
    );
    expect(rc, 0, reason: 'crypto_pwhash failed (out of memory?)');
    return Uint8List.fromList(out.asTypedList(outLen));
  } finally {
    calloc
      ..free(out)
      ..free(pwPtr)
      ..free(saltPtr);
  }
}

/// The parity suite, shared by the desktop test and the on-device test.
void runParitySuite() {
  late LibsodiumBindings sodium;

  setUpAll(() {
    sodium = LibsodiumBindings.open();
  });

  test('libsodium loads and reports a version', () {
    expect(sodium.versionString, isNotEmpty);
    // ignore: avoid_print
    print('libsodium ${sodium.versionString}');
  });

  group('Argon2id — the parameters are recorded, not chosen', () {
    // A change to this value means the library changed its internal
    // parallelism, which would silently invalidate every container.
    const expectedP0 =
        '299d53ee69f829efc97393a46aa40d43f33cff5a67f35105b40612964bfe10e4';

    test('P0 reproduces the recorded tag', () {
      final salt = Uint8List(saltBytes)..fillRange(0, saltBytes, 0x42);
      final tag = _argon2id(
        sodium,
        'correct horse battery staple',
        salt,
        Argon2Profile.p0,
      );
      expect(
        _hex(tag),
        expectedP0,
        reason:
            'Argon2id output changed — libsodium may have altered its '
            'fixed parallelism, which invalidates every container',
      );
    });
  });

  group('HKDF-SHA-512 parity with the Dart reference', () {
    test('extract+expand matches package:cryptography byte for byte', () async {
      final ikm = Uint8List.fromList(List.generate(32, (i) => i));
      final salt = Uint8List.fromList(List.generate(16, (i) => 0xA0 + i));
      final info = Uint8List.fromList('chaff/v1/parity'.codeUnits);
      const outLen = 32;

      final prk = calloc<Uint8>(hkdfPrkBytes);
      final out = calloc<Uint8>(outLen);
      final ikmPtr = calloc<Uint8>(ikm.length);
      final saltPtr = calloc<Uint8>(salt.length);
      final infoPtr = calloc<Uint8>(info.length);
      late Uint8List native;
      try {
        ikmPtr.asTypedList(ikm.length).setAll(0, ikm);
        saltPtr.asTypedList(salt.length).setAll(0, salt);
        infoPtr.asTypedList(info.length).setAll(0, info);
        expect(
          sodium.hkdfExtract(prk, saltPtr, salt.length, ikmPtr, ikm.length),
          0,
        );
        expect(sodium.hkdfExpand(out, outLen, infoPtr, info.length, prk), 0);
        native = Uint8List.fromList(out.asTypedList(outLen));
      } finally {
        calloc
          ..free(prk)
          ..free(out)
          ..free(ikmPtr)
          ..free(saltPtr)
          ..free(infoPtr);
      }

      final algorithm = Hkdf(hmac: Hmac.sha512(), outputLength: outLen);
      final derived = await algorithm.deriveKey(
        secretKey: SecretKey(ikm),
        nonce: salt,
        info: info,
      );
      final reference = Uint8List.fromList(await derived.extractBytes());

      expect(
        _hex(native),
        _hex(reference),
        reason:
            'HKDF-SHA-512 differs between libsodium and the Dart '
            'reference — this test exists to catch exactly this',
      );
    });
  });

  group('HKDF-SHA-512 with an empty salt and an empty info '
      '', () {
    // Every HKDF call in the product passes `salt: Uint8List(0)` — block keys,
    // root positions, the KEK and the occupancy key alike — so the product path
    // reaches `calloc(0)` on every open.
    final ikmBytes = Uint8List.fromList(List<int>.filled(22, 0x0b));
    const outLen = 42;
    const pinned =
        'f5fa02b18298a72a8c23898a8703472c6eb179dc204c03425c970e3b164bf90f'
        'ff22d04836d0e2343bac';

    Future<String> byHand() async {
      final hmac = Hmac.sha512();
      final prk = await hmac.calculateMac(
        ikmBytes,
        secretKey: SecretKey(Uint8List(64)),
      );
      final t1 = await hmac.calculateMac(<int>[
        1,
      ], secretKey: SecretKey(prk.bytes));
      return _hex(t1.bytes.sublist(0, outLen));
    }

    test(
      'the product HKDF agrees with RFC 5869 by hand, and with the pin',
      () async {
        final crypto = CryptoPrimitives(sodium);
        final allocator = SecureKeyAllocator(
          memory: SodiumMemory(sodium),
          limits: PlatformLimits.read(),
        );
        final ikm = allocator.allocate(ikmBytes.length);
        final out = allocator.allocate(outLen);
        try {
          ikm.bytes.setAll(0, ikmBytes);
          // Throws `StateError` if the empty-salt call fails on this libc.
          crypto.hkdf(
            ikm: ikm,
            salt: Uint8List(0),
            info: Uint8List(0),
            out: out,
          );
          final product = _hex(out.bytes);
          final hand = await byHand();
          final library = _hex(
            await (await Hkdf(
                  hmac: Hmac.sha512(),
                  outputLength: outLen,
                ).deriveKey(
                  secretKey: SecretKey(ikmBytes),
                  nonce: const <int>[],
                  info: const <int>[],
                ))
                .extractBytes(),
          );
          // ignore: avoid_print
          print('DT19/okm=$product');
          expect(hand, pinned, reason: 'the by-hand reference moved');
          expect(library, pinned, reason: 'package:cryptography disagrees');
          expect(product, pinned, reason: 'the product HKDF disagrees');
        } finally {
          ikm.dispose();
          out.dispose();
        }
      },
    );

    test('THE NEGATIVE CONTROL: the pin moves when the salt does', () async {
      // Were the pin insensitive to the salt, the test above could not tell a
      // libc that dropped the salt from one that honoured it.
      final crypto = CryptoPrimitives(sodium);
      final allocator = SecureKeyAllocator(
        memory: SodiumMemory(sodium),
        limits: PlatformLimits.read(),
      );
      String run(List<int> salt) {
        final ikm = allocator.allocate(ikmBytes.length);
        final out = allocator.allocate(outLen);
        try {
          ikm.bytes.setAll(0, ikmBytes);
          crypto.hkdf(
            ikm: ikm,
            salt: Uint8List.fromList(salt),
            info: Uint8List(0),
            out: out,
          );
          return _hex(out.bytes);
        } finally {
          ikm.dispose();
          out.dispose();
        }
      }

      expect(run(<int>[0]), pinned);
      expect(run(<int>[1]), isNot(pinned));
    });
  });

  group('XChaCha20-Poly1305 parity with the Dart reference', () {
    test('seal matches package:cryptography byte for byte', () async {
      final key = Uint8List.fromList(List.generate(aeadKeyBytes, (i) => i));
      final nonce = Uint8List.fromList(
        List.generate(aeadNonceBytes, (i) => 0x10 + i),
      );
      final plaintext = Uint8List.fromList(
        'the container has no space count, so no screen may display one'
            .codeUnits,
      );

      final cLen = calloc<Uint64>();
      final c = calloc<Uint8>(plaintext.length + aeadTagBytes);
      final m = calloc<Uint8>(plaintext.length);
      final n = calloc<Uint8>(aeadNonceBytes);
      final k = calloc<Uint8>(aeadKeyBytes);
      late Uint8List native;
      try {
        m.asTypedList(plaintext.length).setAll(0, plaintext);
        n.asTypedList(aeadNonceBytes).setAll(0, nonce);
        k.asTypedList(aeadKeyBytes).setAll(0, key);
        final rc = sodium.aeadEncrypt(
          c,
          cLen,
          m,
          plaintext.length,
          nullptr,
          0,
          nullptr,
          n,
          k,
        );
        expect(rc, 0);
        native = Uint8List.fromList(c.asTypedList(cLen.value));
      } finally {
        calloc
          ..free(cLen)
          ..free(c)
          ..free(m)
          ..free(n)
          ..free(k);
      }

      final algorithm = Xchacha20.poly1305Aead();
      final box = await algorithm.encrypt(
        plaintext,
        secretKey: SecretKey(key),
        nonce: nonce,
      );
      final reference = Uint8List.fromList([
        ...box.cipherText,
        ...box.mac.bytes,
      ]);

      expect(
        _hex(native),
        _hex(reference),
        reason:
            'XChaCha20-Poly1305 differs between libsodium and the Dart '
            'reference — a container written by one build would not open '
            'on another',
      );
    });

    test('round-trips through the native path', () {
      final key = Uint8List.fromList(List.generate(aeadKeyBytes, (i) => 0x5A));
      final nonce = Uint8List.fromList(List.generate(aeadNonceBytes, (i) => 7));
      final plaintext = Uint8List.fromList(
        List.generate(1024, (i) => i & 0xFF),
      );

      final cLen = calloc<Uint64>();
      final c = calloc<Uint8>(plaintext.length + aeadTagBytes);
      final m = calloc<Uint8>(plaintext.length);
      final back = calloc<Uint8>(plaintext.length);
      final backLen = calloc<Uint64>();
      final n = calloc<Uint8>(aeadNonceBytes);
      final k = calloc<Uint8>(aeadKeyBytes);
      try {
        m.asTypedList(plaintext.length).setAll(0, plaintext);
        n.asTypedList(aeadNonceBytes).setAll(0, nonce);
        k.asTypedList(aeadKeyBytes).setAll(0, key);
        expect(
          sodium.aeadEncrypt(
            c,
            cLen,
            m,
            plaintext.length,
            nullptr,
            0,
            nullptr,
            n,
            k,
          ),
          0,
        );
        expect(
          sodium.aeadDecrypt(
            back,
            backLen,
            nullptr,
            c,
            cLen.value,
            nullptr,
            0,
            n,
            k,
          ),
          0,
        );
        expect(backLen.value, plaintext.length);
        expect(back.asTypedList(plaintext.length), plaintext);
      } finally {
        calloc
          ..free(cLen)
          ..free(c)
          ..free(m)
          ..free(back)
          ..free(backLen)
          ..free(n)
          ..free(k);
      }
    });
  });

  group('secure allocator', () {
    test('sodium_malloc returns writable memory and frees it', () {
      final p = sodium.secureMalloc(32);
      expect(p, isNot(nullptr));
      p.asTypedList(32).fillRange(0, 32, 0xAA);
      expect(p.asTypedList(32).first, 0xAA);
      sodium.memzero(p, 32);
      expect(p.asTypedList(32).every((b) => b == 0), isTrue);
      sodium.secureFree(p);
    });
  });
}
