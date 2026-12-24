/// The padding plan must retain positions, not budget × 64 KiB of noise. Counts
/// at the real cipher and file boundaries also lock equal preparation work for
/// every shuffled data slot, including all-real plans.
@Timeout(Duration(minutes: 2))
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chaff/core/container/block.dart';
import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/block_key.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/copy_on_write.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/index_block.dart';
import 'package:chaff/core/container/reserve_ledger.dart';
import 'package:chaff/core/container/root_block.dart';
import 'package:chaff/core/container/root_locator.dart';
import 'package:chaff/core/container/space_allocator.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/session/session_plan.dart';
import 'package:chaff/core/session/space_session.dart';
import 'package:chaff/core/session/write_budget.dart';
import 'package:flutter_test/flutter_test.dart';

class _CipherMeter extends CopyOnWriteWriter {
  _CipherMeter({required super.codec, required super.locator});

  int calls = 0;
  int? failOnCall;
  void Function()? beforeNoise;

  @override
  Uint8List noise({required SecureKey ephemeralKey}) {
    beforeNoise?.call();
    if (++calls == failOnCall) throw StateError('synthetic cipher failure');
    return super.noise(ephemeralKey: ephemeralKey);
  }
}

class _PlanningMeter extends SessionPlanner {
  int choices = 0;

  @override
  PaddingSource chooseOne() {
    choices++;
    return PaddingSource.ownFree;
  }
}

class _DiskMeter implements ContainerFile {
  _DiskMeter(this.inner);
  final ContainerFile inner;
  int writes = 0;
  final List<int> positions = [];
  final List<int> noiseCallsAtWrite = [];
  final List<String> operations = [];
  late _CipherMeter cipher;
  int? failAfterWrites;
  void Function()? beforeWrite;

  @override
  ContainerGeometry get geometry => inner.geometry;
  @override
  String get path => inner.path;
  @override
  int get blocksRead => inner.blocksRead;
  @override
  Future<Uint8List> readBlock(int index) => inner.readBlock(index);
  @override
  Future<Uint8List> readSalt() => inner.readSalt();
  @override
  Future<void> writeBlock(int index, Uint8List bytes) async {
    beforeWrite?.call();
    if (writes == failAfterWrites) {
      throw const FileSystemException('synthetic disk failure');
    }
    noiseCallsAtWrite.add(cipher.calls);
    positions.add(index);
    operations.add('write');
    await inner.writeBlock(index, bytes);
    writes++;
  }

  @override
  Future<void> flush() async {
    operations.add('flush');
    await inner.flush();
  }

  @override
  Future<void> close() => inner.close();
}

void main() {
  group('SpaceSession bounded padding', () {
    late Directory directory;
    late SecureKeyAllocator allocator;
    late BlockCodec codec;
    late BlockKeyDeriver blockKeys;
    late _CipherMeter cipher;
    late _DiskMeter disk;
    late SpaceSession session;
    late SpaceAllocator placement;
    late SecureKey dek;
    late SecureKey kek;
    late List<SecureKey> ephemeral;
    late List<int> writesAtNoise;
    late RootBlock root;
    var callsAtSealLast = -1;

    SecureKey freshKey() {
      final key = allocator.allocate(32);
      cipher.reseed(key);
      return key;
    }

    setUp(() async {
      directory = Directory.systemTemp.createTempSync('chaff_padding_lock_');
      final sodium = LibsodiumBindings.open();
      allocator = SecureKeyAllocator(
        memory: SodiumMemory(sodium),
        limits: PlatformLimits.read(),
      );
      final crypto = CryptoPrimitives(sodium);
      codec = BlockCodec(crypto: crypto);
      final locator = RootLocator(crypto: crypto, allocator: allocator);
      blockKeys = BlockKeyDeriver(crypto: crypto, allocator: allocator);
      cipher = _CipherMeter(codec: codec, locator: locator);
      dek = freshKey();
      kek = freshKey();
      disk = _DiskMeter(
        await ContainerFile.createWrite(
          File('${directory.path}/container'),
          256 * blockBytes,
        ),
      )..cipher = cipher;
      // Synthetic session ownership, as in session_suite.dart. Root slots are
      // excluded explicitly; workspace suites cover real generation closures.
      final ownership = SpaceOwnership([const BlockRun(start: 3, count: 251)]);
      session = SpaceSession(
        container: disk,
        writer: cipher,
        planner: SessionPlanner(random: Random(791)),
        ownership: ownership,
        ledger: ReserveLedger([]),
        dek: dek,
        blockKeys: blockKeys,
        budget: const WriteBudget(base: 16),
      );
      session.protect([
        for (var g = 0; g < 2; g++)
          locator.positionFor(
            kek: kek,
            geometry: disk.geometry,
            generation: g,
            probe: 0,
          ),
      ]);
      placement = SpaceAllocator(policy: RandomisedGrantPolicy());
      ephemeral = [];
      disk.beforeWrite = () {
        expect(
          allocator.liveCount,
          2,
          reason: 'the preparation key must die before I/O',
        );
        expect(ephemeral.every((key) => key.isDisposed), isTrue);
      };
      writesAtNoise = [];
      callsAtSealLast = -1;
      cipher.beforeNoise = () => writesAtNoise.add(disk.writes);
      root = RootBlock(
        formatVersion: RootBlock.currentVersion,
        generation: 1,
        dek: Uint8List.fromList(dek.bytes),
        indexHead: 3,
        indexBlocks: 1,
        ownedBlocks: ownership.blockCount,
        flags: const SpaceFlags(0),
        createdProfile: 0,
      );
    });
    tearDown(() async {
      await disk.close();
      dek.dispose();
      kek.dispose();
      for (final key in ephemeral) {
        key.dispose();
      }
      expect(allocator.liveCount, 0);
      directory.deleteSync(recursive: true);
    });

    Future<CommitShape> commit() => session.commit(
      kek: kek,
      root: () => root,
      rootProbe: 0,
      ephemeralKey: () {
        final key = freshKey();
        ephemeral.add(key);
        return key;
      },
      onRelocated: ({required int from, required int to}) {},
      sealLast: () {
        callsAtSealLast = cipher.calls;
        return [];
      },
    );

    for (final count in [0, 7, 16]) {
      test(
        'should prepare one noise block per write, with $count real blocks',
        () async {
          final positions = session.positionsFor(
            count: count,
            allocator: placement,
            totalBlocks: disk.geometry.totalBlocks,
          );
          for (var i = 0; i < positions.length; i++) {
            session.enqueue(
              QueuedWrite(
                position: positions[i],
                payload: BlockPayload(
                  type: BlockType.extentBlock,
                  flags: 0,
                  body: Uint8List.fromList([i, 7, 19]),
                ),
              ),
            );
          }
          final shape = await commit();
          expect(shape.realBlocks, count);
          expect(shape.totalBlocks, 16);
          expect(
            callsAtSealLast,
            0,
            reason: 'planning must not accumulate noise ciphertext',
          );
          expect(
            writesAtNoise,
            List.generate(16, (i) => i),
            reason:
                'exactly one preparation between successive writes, '
                'also when that write uses an already sealed real block',
          );
          expect(disk.noiseCallsAtWrite, [
            ...List.generate(16, (i) => i + 1),
            16,
          ]);
          expect(ephemeral, hasLength(16));
          expect(ephemeral.every((key) => key.isDisposed), isTrue);
          expect(disk.positions.toSet(), hasLength(17));
          expect(disk.operations, [
            ...List.filled(16, 'write'),
            'flush',
            'write',
            'flush',
          ]);
          for (var i = 0; i < positions.length; i++) {
            final key = blockKeys.keyFor(dek: dek, index: positions[i]);
            try {
              final opened = codec.open(
                key: key,
                block: await disk.readBlock(positions[i]),
              );
              expect(opened, isNotNull);
              expect(opened!.body, [i, 7, 19]);
            } finally {
              key.dispose();
            }
          }
        },
      );
    }

    test('should yield within the planning loop before any I/O', () async {
      final planner = _PlanningMeter();
      final bounded = SpaceSession(
        container: disk,
        writer: cipher,
        planner: planner,
        ownership: SpaceOwnership([const BlockRun(start: 3, count: 251)]),
        ledger: ReserveLedger([]),
        dek: dek,
        blockKeys: blockKeys,
        budget: const WriteBudget(base: 128),
      );
      // The root must not overlap a noise position in this synthetic fixture.
      final rootPosition = cipher
          .sealRoot(kek: kek, root: root, probe: 0, geometry: disk.geometry)
          .position;
      bounded.protect([rootPosition]);
      var turns = 0;
      var lastChoices = 0;
      var longestChoices = 0;
      final ticker = Timer.periodic(Duration.zero, (_) {
        turns++;
        longestChoices = max(longestChoices, planner.choices - lastChoices);
        lastChoices = planner.choices;
      });
      addTearDown(ticker.cancel);
      await bounded.commit(
        kek: kek,
        root: () => root,
        rootProbe: 0,
        ephemeralKey: freshKey,
        onRelocated: ({required int from, required int to}) {},
        sealLast: () {
          ticker.cancel();
          longestChoices = max(longestChoices, planner.choices - lastChoices);
          expect(disk.writes, 0);
          expect(cipher.calls, 0);
          expect(planner.choices, 128);
          expect(turns, greaterThan(0));
          expect(longestChoices, lessThanOrEqualTo(paddingYieldEvery));
          return [];
        },
      );
    });

    test('should reject an unmaterialised noise plan before any I/O', () async {
      final deferred = PendingWrite.noise(position: 4);
      expect(() => deferred.bytes, throwsStateError);
      final sealedRoot = cipher.sealRoot(
        kek: kek,
        root: root,
        probe: 0,
        geometry: disk.geometry,
      );
      await expectLater(
        cipher.commit(
          container: disk,
          plan: [
            PendingWrite(position: 3, bytes: Uint8List(blockBytes)),
            deferred,
          ],
          root: sealedRoot,
        ),
        throwsStateError,
      );
      expect(disk.writes, 0);
      expect(cipher.calls, 0);
    });

    test(
      'should dispose the preparation key on cipher failure, before root',
      () async {
        cipher.failOnCall = 3;
        await expectLater(commit(), throwsStateError);
        expect(disk.writes, 2);
        expect(ephemeral, hasLength(3));
        expect(ephemeral.every((key) => key.isDisposed), isTrue);
        expect(disk.operations, ['write', 'write']);
      },
    );

    test(
      'should stop on a data write failure without publishing the root',
      () async {
        disk.failAfterWrites = 2;
        await expectLater(commit(), throwsA(isA<FileSystemException>()));
        expect(cipher.calls, 3);
        expect(disk.writes, 2);
        expect(ephemeral.every((key) => key.isDisposed), isTrue);
        expect(disk.operations, ['write', 'write']);
      },
    );
  });
}
