/// The one seam between "a file exists" and "the shell opens a session" — with
/// its negative control: a containment assertion that cannot fail is not an
/// assertion.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/session/container_source.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/initialised_container.dart';

/// Deterministic Keystore stand-in — same fixture as every other container
/// suite; the chip has its own device suite.
class _StubKeystore implements Keystore {
  _StubKeystore(this._allocator);

  final SecureKeyAllocator _allocator;

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final key = _allocator.allocate(32);
    for (var i = 0; i < 32; i++) {
      key.bytes[i] = (data[i % data.length] + alias.index * 31 + i) & 0xFF;
    }
    return key;
  }

  @override
  Future<Map<KeystoreAlias, KeyBacking>> ensureKeys() async =>
      <KeystoreAlias, KeyBacking>{
        for (final a in KeystoreAlias.values) a: KeyBacking.hardware,
      };

  @override
  Future<List<String>> aliases() async =>
      KeystoreAlias.values.map((a) => a.alias).toList();

  @override
  Future<void> burn() async {}

  // A stand-in's burn is its own; the retry lives in the real Keystore and is
  // tested in keystore_suite.dart.
  @override
  Future<void> burnVerified() => burn();

  @override
  Future<void> replaceAllKeys() async {}

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) =>
      hmac(alias: KeystoreAlias.device, data: Uint8List(4));
}

void main() {
  late Directory tmp;
  late LibsodiumBindings sodium;
  late CryptoPrimitives crypto;
  late SecureKeyAllocator allocator;
  late BlockCodec codec;
  late _StubKeystore keystore;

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
    tmp = Directory.systemTemp.createTempSync('chaff_source');
    keystore = _StubKeystore(allocator);
  });

  tearDown(() {
    tmp.deleteSync(recursive: true);
    allocator.disposeAll();
  });

  Future<SecureKey> occupancyKey() => keystore.occupancyKey(crypto: crypto);

  Future<void> buildAt(ContainerLocation location, {int blocks = 24}) async {
    final key = await occupancyKey();
    try {
      final built = await initialisedContainer(
        file: File(location.containerPath),
        allocator: allocator,
        codec: codec,
        store: OccupancyStore(codec: codec),
        occupancyKey: key,
        blocks: blocks,
      );
      await built.close();
    } finally {
      key.dispose();
    }
  }

  group('InternalStorageContainerSource', () {
    test('a present container opens', () async {
      final location = ContainerLocation(internalDir: tmp.path);
      await buildAt(location, blocks: 32);

      final opened = await InternalStorageContainerSource(
        location: location,
      ).open();
      expect(opened, isNotNull);
      await opened!.close();
    });

    test('NO container — a stray temp file is not one — means null', () async {
      final location = ContainerLocation(internalDir: tmp.path);
      // An interrupted setup leaves exactly this state: scratch only.
      File(location.tempPath).writeAsBytesSync(List<int>.filled(64, 1));
      final opened = await InternalStorageContainerSource(
        location: location,
      ).open();
      expect(
        opened,
        isNull,
        reason:
            'existence of the FINAL file is the only initialised signal; '
            'anything less routes back to setup',
      );
    });

    test(
      'the source never escapes the directory it was given (containment)',
      () async {
        final realDir = '${tmp.path}/real-home';
        Directory(realDir).createSync();
        final location = ContainerLocation(internalDir: realDir);
        await buildAt(location);

        final opened = await InternalStorageContainerSource(
          location: location,
        ).open();
        expect(
          opened!.path,
          startsWith('$realDir/'),
          reason:
              'the container must live inside the directory the platform '
              'channel named, not beside it',
        );
        await opened.close();
      },
    );

    test('NEGATIVE CONTROL: the same construction aimed at another directory '
        'breaks that containment assertion', () async {
      // If `startsWith` could never fail, the previous test proves nothing.
      final elsewhere = '${tmp.path}/elsewhere';
      Directory(elsewhere).createSync();
      final mutated = ContainerLocation(internalDir: elsewhere);
      await buildAt(mutated);

      final realDir = '${tmp.path}/real-home';
      final opened = await InternalStorageContainerSource(
        location: mutated,
      ).open();
      expect(
        opened!.path.startsWith('$realDir/'),
        isFalse,
        reason:
            'pointing the same code at $elsewhere produces paths OUTSIDE '
            '$realDir — so the assertion above is capable of failing and '
            'therefore measures something',
      );
    });
  });
}
