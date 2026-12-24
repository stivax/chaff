/// The key ladder's labels, pinned to bytes computed outside the product.
library;

import 'dart:typed_data';

import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/keystore.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

String _hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

/// A Keystore whose HMACs are constants, so the reference can reproduce them.
class _FixedKeystore extends StubKeystore {
  _FixedKeystore(this._allocator) : super(_allocator);

  final SecureKeyAllocator _allocator;

  @override
  Future<SecureKey> hmac({
    required KeystoreAlias alias,
    required Uint8List data,
  }) async {
    final key = _allocator.allocate(32);
    final fill = switch (alias) {
      KeystoreAlias.hardware => 0x11,
      KeystoreAlias.burn => 0x22,
      _ => throw StateError('the KEK ladder asked for $alias'),
    };
    key.bytes.fillRange(0, 32, fill);
    return key;
  }
}

void main() {
  late SecureKeyAllocator allocator;
  late CryptoPrimitives crypto;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    crypto = CryptoPrimitives(sodium);
  });

  SecureKey keyFrom(List<int> bytes) =>
      allocator.allocate(32)..bytes.setAll(0, bytes);

  test('KEK: every variant of the ladder reproduces the reference', () async {
    final deriver = KekDeriver(
      crypto: crypto,
      allocator: allocator,
      keystore: _FixedKeystore(allocator),
    );
    final argonOut = keyFrom(List<int>.generate(32, (i) => 0x40 + i));

    const expected = <(HardwareVariant, ClassVariant), String>{
      (HardwareVariant.passphraseOnly, ClassVariant.ordinary):
          'cab9c9e02db0e8291d96e806b651303f37f37d0399c8c0616e2cf95bd0d58a72',
      (HardwareVariant.passphraseOnly, ClassVariant.burn):
          '5042a66dd136c09cfb7b98c0e679a5f2a01161f505824c4baa95b04e6f40809f',
      (HardwareVariant.bound, ClassVariant.ordinary):
          '952ac136dfe3cfbb7a14796395f05b590462658c31b79a797a3e272c3bbc2f96',
      (HardwareVariant.bound, ClassVariant.burn):
          'a5dba32a9a14861981f5b983c2cea9ed9310436307d07bee7c0bae3697365f96',
    };

    final derived = <(HardwareVariant, ClassVariant), String>{};
    try {
      await deriver.forEachCandidate(
        argonOut: argonOut,
        visit: (c) async {
          derived[(c.hardware, c.classVariant)] = _hex(c.kek.bytes);
          c.kek.dispose();
        },
      );
    } finally {
      argonOut.dispose();
    }

    expect(
      derived,
      expected,
      reason:
          'a KEK changed for a fixed argon_out: no container written by '
          'an earlier build would open, and on an armed install ten tries '
          'destroy it. This is a format change and needs an ADR',
    );
  });

  group('root location: positions and keys reproduce the reference', () {
    // A fixed KEK rather than one from the ladder above, so a defect here is
    // attributed to the locator and not to the deriver.
    late SecureKey kek;
    late RootLocator locator;

    setUp(() {
      kek = keyFrom(List<int>.generate(32, (i) => (i * 13 + 5) & 0xFF));
      locator = RootLocator(crypto: crypto, allocator: allocator);
    });
    tearDown(() => kek.dispose());

    test('the candidate set is two generations of eight probes', () {
      expect(
        locator.candidates().toList(),
        <({int generation, int probe})>[
          for (var g = 0; g < 2; g++)
            for (var j = 0; j < 8; j++) (generation: g, probe: j),
        ],
        reason:
            'PROBE_DEPTH and the two generations are part of the format '
            '; changing them moves every root',
      );
    });

    // Six of the sixteen HKDF outputs have the top bit set, so the unsigned
    // reduction `RootLocator._unsignedMod` exists for is exercised here: a
    // signed `%` would disagree on those six.
    for (final (blocks, base, positions) in <(int, int, List<int>)>[
      (
        20000,
        16384,
        <int>[
          2617,
          8057,
          10884,
          2262,
          8480,
          7774,
          4262,
          5681,
          7162,
          12476,
          5185,
          16226,
          3818,
          3590,
          11241,
          2859,
        ],
      ),
      (
        1000,
        997,
        <int>[
          513,
          661,
          509,
          373,
          27,
          592,
          584,
          666,
          566,
          678,
          90,
          501,
          372,
          834,
          228,
          968,
        ],
      ),
    ]) {
      test('positions on a $blocks-block container (BASE_BLOCKS $base)', () {
        final geometry = ContainerGeometry(sizeBytes: blocks * blockBytes);
        expect(geometry.baseBlocks, base);
        expect(
          <int>[
            for (final c in locator.candidates())
              locator.positionFor(
                kek: kek,
                geometry: geometry,
                generation: c.generation,
                probe: c.probe,
              ),
          ],
          positions,
          reason:
              'root positions moved: every existing space becomes '
              'unfindable and indistinguishable from a wrong secret',
        );
      });
    }

    test('root block keys', () {
      for (final (g, j, hex) in <(int, int, String)>[
        (
          0,
          0,
          'de5f21e70d34c2a988e14d96a69fec1f50849a9a38dd07070deaf4c93e6e9921',
        ),
        (
          1,
          7,
          '13b2be91fd07690b3357d609c9492286ec275ff3f79727461d97f2e06cf3a484',
        ),
      ]) {
        final key = locator.keyFor(kek: kek, generation: g, probe: j);
        try {
          expect(_hex(key.bytes), hex, reason: 'root key g$g/p$j changed');
        } finally {
          key.dispose();
        }
      }
    });
  });
}
