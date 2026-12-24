/// Choosing a test secret whose root preconditions hold.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart' show Argon2Profile;
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:flutter_test/flutter_test.dart';

/// The two generations' probe chains a secret names in one container.
typedef RootChains = ({List<int> g0, List<int> g1});

class RootPreflight {
  RootPreflight({
    required this.crypto,
    required this.allocator,
    required this.kekDeriver,
    required this.locator,
  });

  final CryptoPrimitives crypto;
  final SecureKeyAllocator allocator;
  final KekDeriver kekDeriver;
  final RootLocator locator;

  /// Upper bound on candidates tried. A selector that rejects them all is
  /// broken, or the fixture is full.
  static const int candidateLimit = 16;

  /// One Argon2id, as `CREATE_SPACE` and `probe` each pay.
  Future<RootChains> chains({
    required ContainerFile container,
    required String secret,
    HardwareVariant hardware = HardwareVariant.passphraseOnly,
    ClassVariant classVariant = ClassVariant.ordinary,
  }) async {
    final bytes = Uint8List.fromList(utf8.encode(secret));
    final key = allocator.allocate(bytes.length)..bytes.setAll(0, bytes);
    final argonOut = allocator.allocate(32);
    SecureKey? kek;
    try {
      crypto.argon2id(
        secret: key,
        salt: await container.readSalt(),
        profile: Argon2Profile.p0,
        out: argonOut,
      );
      kek = await kekDeriver.derive(
        argonOut: argonOut,
        hardware: hardware,
        classVariant: classVariant,
      );
      List<int> chain(int generation) => <int>[
        for (var j = 0; j < probeDepth; j++)
          locator.positionFor(
            kek: kek!,
            geometry: container.geometry,
            generation: generation,
            probe: j,
          ),
      ];
      return (g0: chain(0), g1: chain(1));
    } finally {
      kek?.dispose();
      argonOut.dispose();
      key.dispose();
    }
  }

  /// `CREATE_SPACE`'s preconditions, as `_freeRootSlot` and the first claim
  /// state them: some probe names two distinct free positions, and the reserve
  /// still holds the creation's minimum of two blocks after them.
  static bool createPossible(
    RootChains chains, {
    required bool Function(int) free,
    required int available,
  }) {
    if (available - rootGenerations < 2) return false;
    for (var j = 0; j < probeDepth; j++) {
      final a = chains.g0[j];
      final b = chains.g1[j];
      if (a != b && free(a) && free(b)) return true;
    }
    return false;
  }

  static bool duressAddPossible(
    RootChains chains, {
    required bool Function(int) free,
    required Set<int> queued,
  }) => !chains.g0.any(queued.contains) && chains.g0.any(free);

  /// The candidates are fresh strings, so none of them opens a space that
  /// already exists — the one precondition this does not compute.
  static Future<String> choose(
    String base,
    Future<bool> Function(String secret) eligible,
  ) async {
    for (var i = 0; i < candidateLimit; i++) {
      final secret = i == 0 ? base : '$base·$i';
      if (await eligible(secret)) return secret;
    }
    fail(
      'no candidate of "$base" met its root preconditions in '
      '$candidateLimit tries — the selector is broken or the fixture is full',
    );
  }
}
