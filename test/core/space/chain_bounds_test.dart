/// A chain whose records name more than the container holds is refused by the
/// walk, not iterated.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/content_record.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/index_block.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/space/index_chain.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers every block with one fixed INDEX body.
class _Opener implements BlockOpener {
  _Opener(this.body);

  final Uint8List body;
  int opened = 0;

  @override
  BlockPayload? open({
    required SecureKey key,
    required Uint8List block,
    void Function()? onAuthenticated,
  }) {
    opened++;
    return BlockPayload(
      type: BlockType.indexBlock,
      flags: 0,
      body: Uint8List.fromList(body),
    );
  }
}

const int _total = 64;

void main() {
  late SecureKeyAllocator allocator;
  late BlockKeyDeriver blockKeys;
  late Directory tmp;
  late ContainerFile container;
  late SecureKey dek;

  setUpAll(() {
    final sodium = LibsodiumBindings.open();
    allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    blockKeys = BlockKeyDeriver(
      crypto: CryptoPrimitives(sodium),
      allocator: allocator,
    );
  });

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('chaff_chain_bounds');
    final file = File('${tmp.path}/container')
      ..writeAsBytesSync(Uint8List(_total * blockBytes));
    container = await ContainerFile.openRead(file);
    dek = allocator.allocate(32)..bytes.fillRange(0, 32, 7);
  });

  tearDown(() async {
    dek.dispose();
    await container.close();
    tmp.deleteSync(recursive: true);
  });

  Uint8List id(int n) => Uint8List(16)..[0] = n;

  IndexRecord photo(List<Extent> extents, {int n = 1, int? byteLength}) =>
      PhotoRecord(
        id: id(n),
        created: 1,
        width: 8,
        height: 8,
        byteLength: byteLength ?? extents.fold<int>(0, (s, e) => s + e.blocks),
        extents: extents,
      ).toIndexRecord();

  IndexRecord audio(List<Extent> extents) => AudioRecord(
    id: id(9),
    created: 1,
    durationMs: 1000,
    byteLength: 100,
    codecConfig: Uint8List.fromList(<int>[0x12, 0x10]),
    extents: extents,
  ).toIndexRecord();

  IndexRecord run(RecordType type, int start, int count) => IndexRecord(
    type: type,
    body: BlockRun(start: start, count: count).encode(),
  );

  Future<ChainWalk?> walkOf(List<IndexRecord> records) {
    final opener = _Opener(IndexBlock(nextIndex: 0, records: records).encode());
    return IndexChainReader(
      codec: opener,
      blockKeys: blockKeys,
    ).walk(container: container, dek: dek, head: 3);
  }

  group('the control: what a conforming writer produces walks', () {
    test('media inside the grid, runs inside it, sums within it', () async {
      final walked = await walkOf(<IndexRecord>[
        photo(<Extent>[
          const Extent(start: 10, blocks: 4),
          const Extent(start: 20, blocks: 1),
        ]),
        photo(<Extent>[const Extent(start: 30, blocks: 3)], n: 2),
        audio(<Extent>[const Extent(start: 40, blocks: 2)]),
        run(RecordType.ownedRun, 1, 62),
        run(RecordType.ballastRun, 50, 10),
      ]);
      expect(walked, isNotNull, reason: 'a conforming chain must still open');
      expect(walked!.records, hasLength(5));
    });

    test('the last block of the grid is inside it', () async {
      expect(
        await walkOf(<IndexRecord>[
          photo(<Extent>[const Extent(start: _total - 1, blocks: 1)]),
          run(RecordType.ownedRun, _total - 1, 1),
        ]),
        isNotNull,
      );
    });
  });

  group('refused, and refused fast', () {
    final cases = <String, List<IndexRecord> Function()>{
      'an extent of 2³² − 1 blocks — a minimised input': () => <IndexRecord>[
        photo(<Extent>[const Extent(start: 2, blocks: 0xFFFFFFFF)]),
      ],
      'an audio extent past the grid': () => <IndexRecord>[
        audio(<Extent>[const Extent(start: 60, blocks: 10)]),
      ],
      'an extent at block 0, the entropy block': () => <IndexRecord>[
        photo(<Extent>[const Extent(start: 0, blocks: 1)]),
      ],
      'one block named twice by one object': () => <IndexRecord>[
        photo(<Extent>[
          const Extent(start: 5, blocks: 1),
          const Extent(start: 5, blocks: 1),
        ]),
      ],
      'objects that together name more blocks than exist': () => <IndexRecord>[
        photo(<Extent>[const Extent(start: 1, blocks: 40)]),
        photo(<Extent>[const Extent(start: 20, blocks: 40)], n: 2),
      ],
      'an OWNED_RUN of 0xFFFFFFF0 blocks': () => <IndexRecord>[
        run(RecordType.ownedRun, 1, 0xFFFFFFF0),
      ],
      'OWNED_RUNs that together own more than exists': () => <IndexRecord>[
        run(RecordType.ownedRun, 1, 40),
        run(RecordType.ownedRun, 1, 40),
      ],
      'a BALLAST_RUN past the grid': () => <IndexRecord>[
        run(RecordType.ballastRun, 63, 2),
      ],
    };

    for (final MapEntry(key: name, value: records) in cases.entries) {
      test(name, () async {
        final clock = Stopwatch()..start();
        final walked = await walkOf(records());
        clock.stop();
        expect(walked, isNull, reason: 'no conforming writer produces this');
        // Not a hardware assertion: the unbounded version of the first case
        // takes minutes, and every refusal here is a constant number of field
        // reads.
        expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
      });
    }
  });

  group('the walk bound itself has a lock', () {
    test('a chain longer than maxBlocks is refused', () async {
      // Each block names the next, so the walk would go on until it ran off the
      // grid; maxBlocks stops it first.
      final reader = IndexChainReader(
        codec: _ChainOpener(),
        blockKeys: blockKeys,
      );
      expect(
        await reader.walk(
          container: container,
          dek: dek,
          head: 1,
          maxBlocks: 5,
        ),
        isNull,
      );
      expect(
        await reader.walk(
          container: container,
          dek: dek,
          head: 1,
          maxBlocks: 100,
        ),
        isNotNull,
        reason: 'the control: the same chain walks when the bound allows it',
      );
    });

    test('a cycle is refused after one lap, not walked forever', () async {
      final opener = _CycleOpener();
      final walked = await IndexChainReader(
        codec: opener,
        blockKeys: blockKeys,
      ).walk(container: container, dek: dek, head: 1);
      expect(walked, isNull);
      expect(opener.opened, 3, reason: 'one lap of 1 → 2 → 3 → 1');
    });
  });
}

/// Block n names n + 1, ending at block 20.
class _ChainOpener implements BlockOpener {
  int _next = 1;

  @override
  BlockPayload? open({
    required SecureKey key,
    required Uint8List block,
    void Function()? onAuthenticated,
  }) {
    final here = _next;
    _next = here >= 20 ? 1 : here + 1;
    return BlockPayload(
      type: BlockType.indexBlock,
      flags: 0,
      body: IndexBlock(
        nextIndex: here >= 20 ? 0 : here + 1,
        records: const <IndexRecord>[],
      ).encode(),
    );
  }
}

/// Blocks 1 → 2 → 3 → 1.
class _CycleOpener implements BlockOpener {
  int opened = 0;

  @override
  BlockPayload? open({
    required SecureKey key,
    required Uint8List block,
    void Function()? onAuthenticated,
  }) {
    opened++;
    final here = (opened - 1) % 3 + 1;
    return BlockPayload(
      type: BlockType.indexBlock,
      flags: 0,
      body: IndexBlock(
        nextIndex: here % 3 + 1,
        records: const <IndexRecord>[],
      ).encode(),
    );
  }
}
