library;

import 'dart:typed_data';

import '../container/block_codec.dart';
import '../container/container_file.dart';
import '../container/copy_on_write.dart';
import '../container/geometry.dart' show probeDepth, rootGenerations;
import '../container/index_block.dart';
import '../container/occupancy_store.dart';
import '../container/reserve_ledger.dart';
import '../container/root_block.dart';
import '../container/root_locator.dart';
import '../container/space_allocator.dart';
import '../crypto/libsodium_bindings.dart' show Argon2Profile;
import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/file_times.dart';
import 'envelope.dart';
import 'index_chain.dart';
import 'kek.dart';
import 'open_space.dart';

/// Creates a space, or opens the one that secret already had.
class SpaceCreator {
  SpaceCreator({
    required SpaceOpener opener,
    required CryptoPrimitives crypto,
    required SecureKeyAllocator allocator,
    required KekDeriver kekDeriver,
    required RootLocator locator,
    required CopyOnWriteWriter writer,
    required BlockCodec codec,
    required IndexChainWriter chain,
    required OccupancyStore occupancy,
    required SpaceAllocator spaceAllocator,
    required FileTimes fileTimes,
    Duration budget = ConstantDelay.openTimeBudget,
    Future<void> Function(Duration)? sleep,
  }) : _opener = opener,
       _crypto = crypto,
       _allocator = allocator,
       _kekDeriver = kekDeriver,
       _locator = locator,
       _writer = writer,
       _codec = codec,
       _chain = chain,
       _occupancy = occupancy,
       _spaceAllocator = spaceAllocator,
       _fileTimes = fileTimes,
       _envelope = ConstantDelay(budget: budget, sleep: sleep);

  final SpaceOpener _opener;
  final CryptoPrimitives _crypto;
  final SecureKeyAllocator _allocator;
  final KekDeriver _kekDeriver;
  final RootLocator _locator;
  final CopyOnWriteWriter _writer;
  final BlockCodec _codec;
  final IndexChainWriter _chain;
  final OccupancyStore _occupancy;
  final SpaceAllocator _spaceAllocator;
  final FileTimes _fileTimes;
  final ConstantDelay _envelope;

  /// How many blocks a brand-new space asks for.
  static const int minimumBlocks = 2;

  /// Creates, or returns the space that secret already opens.
  Future<OpenedSpace?> create({
    required ContainerFile container,
    required SecureKey secret,
    required SecureKey occupancyKey,
    HardwareVariant hardware = HardwareVariant.passphraseOnly,
    ClassVariant classVariant = ClassVariant.ordinary,
  }) => _envelope.run(
    () => _create(
      container: container,
      secret: secret,
      occupancyKey: occupancyKey,
      hardware: hardware,
      classVariant: classVariant,
    ),
  );

  Future<OpenedSpace?> _create({
    required ContainerFile container,
    required SecureKey secret,
    required SecureKey occupancyKey,
    required HardwareVariant hardware,
    required ClassVariant classVariant,
  }) async {
    // `if OPEN_SPACE(secret) succeeds: return that space` — and it runs without
    // an envelope of its own, or this operation would carry two.
    final existing = await _opener.search(container: container, secret: secret);
    if (existing != null) return existing;

    final kek = await _deriveKek(
      container: container,
      secret: secret,
      hardware: hardware,
      classVariant: classVariant,
    );
    var keepKek = false;
    try {
      final occ = await _occupancy.loadOrExhausted(
        container: container,
        occupancyKey: occupancyKey,
      );

      // A free position on the probe chain — taken, not merely tested. A
      // position already holding another space's root is occupied and not in
      // the ledger, so it is skipped without this code ever learning what is
      // there.
      final slot = _freeRootSlot(
        kek: kek,
        container: container,
        ledger: occ.ledger,
      );
      if (slot == null) return null; // chain exhausted — the same failure

      final blocks = _spaceAllocator.claim(
        ledger: occ.ledger,
        ownership: SpaceOwnership(const <BlockRun>[]),
        needed: minimumBlocks,
        totalBlocks: container.geometry.totalBlocks,
      );
      final ownership = SpaceOwnership(const <BlockRun>[])..add(blocks);

      // The two root positions leave the reserve and join the space.
      // `_freeRootSlot` has already taken them out of the ledger.
      ownership.add(slot.roots);

      final dek = _allocator.allocate(RootBlock.dekBytes);
      var keepDek = false;
      try {
        // `dek ← rand(32)`.
        final seed = _codec.randomBytes(RootBlock.dekBytes);
        dek.bytes.setAll(0, seed);
        seed.fillRange(0, seed.length, 0);

        // `records = [ OWNED_RUN(blocks), BALLAST_RUN(blocks minus index) ]`.
        final head = blocks.first;
        // The roots are owned and they are not ballast: ballast means owned and
        // deliberately holding nothing, and a block a reader will find a root
        // in holds something.
        final spokenFor = <int>{head, ...slot.roots};
        final records = <IndexRecord>[
          for (final run in ownership.runs)
            IndexRecord(type: RecordType.ownedRun, body: run.encode()),
          for (final run in _ballast(ownership, spokenFor))
            IndexRecord(type: RecordType.ballastRun, body: run.encode()),
        ];

        final chainWrites = _chain.seal(
          dek: dek,
          positions: <int>[head],
          records: records,
          ownership: ownership,
          ledger: occ.ledger,
        );

        final root = RootBlock(
          formatVersion: RootBlock.currentVersion,
          generation: 1,
          dek: Uint8List.fromList(dek.bytes),
          indexHead: head,
          indexBlocks: chainWrites.length,
          ownedBlocks: ownership.blockCount,
          flags: SpaceFlags(
            (hardware == HardwareVariant.bound ? 0x01 : 0) |
                (classVariant == ClassVariant.burn ? 0x02 : 0),
          ),
          createdProfile: RootBlock.profileP0,
        );
        final sealedRoot = _writer.sealRoot(
          kek: kek,
          root: root,
          probe: slot.probe,
          geometry: container.geometry,
        );
        // `sealRoot` has encoded it into the sealed bytes; this copy then rode
        // in `OpenedSpace.root` for the whole first sitting, while an opened
        // space's root carries only the wiped view.
        root.dek.fillRange(0, root.dek.length, 0);

        // Ledger first, then data, then the root that describes the data.
        await _occupancy.save(
          container: container,
          occupancyKey: occupancyKey,
          occupancy: occ,
        );

        // Data before the root that describes it, exactly as a session commits
        // — a crash between the two leaves no root at all, which is a container
        // that never had this space rather than a broken one.
        await _writer.commit(
          container: container,
          plan: chainWrites,
          root: sealedRoot,
        );
        _fileTimes.reset(container.path);

        keepKek = true;
        keepDek = true;
        return OpenedSpace(
          newlyCreated: true,
          kek: kek,
          dek: dek,
          root: root,
          rootPosition: sealedRoot.position,
          rootProbe: slot.probe,
          hardware: hardware,
          classVariant: classVariant,
        );
      } finally {
        if (!keepDek) dek.dispose();
      }
    } finally {
      if (!keepKek) kek.dispose();
    }
  }

  /// Everything the space owns except the blocks that already hold something.
  List<BlockRun> _ballast(SpaceOwnership ownership, Set<int> spokenFor) {
    final out = <BlockRun>[];
    for (final run in ownership.runs) {
      var start = run.start;
      for (var i = run.start; i < run.start + run.count; i++) {
        if (!spokenFor.contains(i)) continue;
        if (i > start) out.add(BlockRun(start: start, count: i - start));
        start = i + 1;
      }
      final end = run.start + run.count;
      if (end > start) out.add(BlockRun(start: start, count: end - start));
    }
    return out;
  }

  /// Distinct, because a set deduplicates what a probe must not.
  ({int probe, int position, List<int> roots})? _freeRootSlot({
    required SecureKey kek,
    required ContainerFile container,
    required ReserveLedger ledger,
  }) {
    for (var probe = 0; probe < probeDepth; probe++) {
      final positions = <int>{
        for (var generation = 0; generation < rootGenerations; generation++)
          _locator.positionFor(
            kek: kek,
            geometry: container.geometry,
            generation: generation,
            probe: probe,
          ),
      };
      if (positions.length < rootGenerations) continue;
      final claimed = <int>[];
      for (final position in positions) {
        if (!ledger.claimAt(position)) break;
        claimed.add(position);
      }
      if (claimed.length == positions.length) {
        return (
          probe: probe,
          position: _locator.positionFor(
            kek: kek,
            geometry: container.geometry,
            generation: 0,
            probe: probe,
          ),
          roots: claimed,
        );
      }
      ledger.restore(claimed);
    }
    return null;
  }

  Future<SecureKey> _deriveKek({
    required ContainerFile container,
    required SecureKey secret,
    required HardwareVariant hardware,
    required ClassVariant classVariant,
  }) async {
    final salt = await container.readSalt();
    final argonOut = _allocator.allocate(32);
    try {
      _crypto.argon2id(
        secret: secret,
        salt: salt,
        profile: Argon2Profile.p0,
        out: argonOut,
      );
      // `derive` reads `argonOut.bytes` after its own `await _hmacOver(...)` on
      // the bound and burn variants, so a bare `return` frees the Argon2id
      // output while it is still an input.
      return await _kekDeriver.derive(
        argonOut: argonOut,
        hardware: hardware,
        classVariant: classVariant,
      );
    } finally {
      argonOut.dispose();
    }
  }
}
