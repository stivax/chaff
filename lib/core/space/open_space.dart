library;

import '../container/block.dart';
import '../container/block_codec.dart';
import '../container/container_file.dart';
import '../container/root_block.dart';
import '../container/root_locator.dart';
import '../crypto/libsodium_bindings.dart';
import '../crypto/primitives.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import 'envelope.dart';
import 'kek.dart';

/// A space that opened, and everything needed to work in it.
class OpenedSpace {
  OpenedSpace({
    required this.kek,
    required this.dek,
    required this.root,
    required this.rootPosition,
    required this.rootProbe,
    required this.hardware,
    required this.classVariant,
    this.newlyCreated = false,
  });

  /// True only for the attempt that allocated this space. Never persisted or
  /// exposed through the session handle.
  final bool newlyCreated;

  /// Caller owns both; [dispose] releases them.
  final SecureKey kek;
  final SecureKey dek;

  final RootBlock root;
  final int rootPosition;
  final int rootProbe;
  final HardwareVariant hardware;
  final ClassVariant classVariant;

  /// For the fallback from a live root over a dead chain to the generation
  /// before it.
  OpenedSpace atRoot({required RootBlock root, required int rootPosition}) =>
      OpenedSpace(
        kek: kek,
        dek: dek,
        root: root,
        rootPosition: rootPosition,
        rootProbe: rootProbe,
        hardware: hardware,
        classVariant: classVariant,
        newlyCreated: newlyCreated,
      );

  /// Zeroes both keys. One explicit teardown, greppable.
  void dispose() {
    kek.dispose();
    dek.dispose();
  }
}

/// What [SpaceOpener.probe] saw: the root a secret reaches, untouched, and the
/// KEK the secret derives for the requested variant.
class SecretProbe {
  SecretProbe._({required this.found, required this.kek});

  /// The raw find — possibly a duress root, never followed, never burned.
  final OpenedSpace? found;

  /// The secret's KEK for `(keep, ordinary)`, whether or not anything was
  /// found. A copy the probe owns alone.
  final SecureKey kek;

  void dispose() {
    found?.dispose();
    kek.dispose();
  }
}

/// How an open ended, for the one caller that keeps a count.
class OpenAttempt {
  const OpenAttempt({required this.space, required this.missed});

  final OpenedSpace? space;

  /// The whole search ran, and nothing in the container authenticated under
  /// this secret.
  final bool missed;
}

/// What an open should do about the burn class before it returns.
typedef BurnTrigger = Future<void> Function();

/// Opens a space, or does not, in the same amount of time either way.
class SpaceOpener {
  SpaceOpener({
    required CryptoPrimitives crypto,
    required SecureKeyAllocator allocator,
    required KekDeriver kekDeriver,
    required RootLocator locator,
    required BlockOpener codec,
    required BurnTrigger burnClassKeys,
    Duration budget = ConstantDelay.openTimeBudget,
    Future<void> Function(Duration)? sleep,
  }) : _crypto = crypto,
       _allocator = allocator,
       _kekDeriver = kekDeriver,
       _locator = locator,
       _codec = codec,
       _burnClassKeys = burnClassKeys,
       _envelope = ConstantDelay(budget: budget, sleep: sleep);

  final CryptoPrimitives _crypto;
  final SecureKeyAllocator _allocator;
  final KekDeriver _kekDeriver;
  final RootLocator _locator;
  final BlockOpener _codec;
  final BurnTrigger _burnClassKeys;
  final ConstantDelay _envelope;

  /// `OPEN_TIME_BUDGET` ≈ 4.9 s. See [ConstantDelay].
  static const Duration openTimeBudget = ConstantDelay.openTimeBudget;

  /// Returns the space, or `null`. `null` carries no cause.
  Future<OpenedSpace?> open({
    required ContainerFile container,
    required SecureKey secret,
  }) async => (await attempt(container: container, secret: secret)).space;

  /// [open], and whether it was a guess.
  Future<OpenAttempt> attempt({
    required ContainerFile container,
    required SecureKey secret,
  }) async {
    var authenticated = false;
    var completed = false;
    final space = await _envelope.run(
      // A refused 256 MB allocation, an unavailable Keystore and a short
      // container are one event, and [ConstantDelay.run] swallows the throw
      // inside the envelope — so a thrown failure is not faster than a quiet
      // one.
      () async {
        final found = await search(
          container: container,
          secret: secret,
          onAuthenticated: () => authenticated = true,
        );
        completed = true;
        return found;
      },
    );
    return OpenAttempt(space: space, missed: completed && !authenticated);
  }

  /// The search proper — Argon2id once, then every candidate, then the duress
  /// branch. No envelope.
  Future<OpenedSpace?> search({
    required ContainerFile container,
    required SecureKey secret,
    void Function()? onAuthenticated,
  }) async {
    // The burn is tied to authenticating a duress root, not to the search
    // finishing.
    var sawDuressRoot = false;
    final OpenedSpace? found;
    try {
      found = await _rawSearch(
        container: container,
        secret: secret,
        onAuthenticated: onAuthenticated,
        onDuressRoot: () => sawDuressRoot = true,
      );
    } finally {
      if (sawDuressRoot) await _burnQuietly();
    }
    if (found == null || !found.root.flags.duressRoot) return found;
    return _throughDuressRoot(container: container, duress: found);
  }

  /// A burn that could not run must not change what the user sees.
  Future<void> _burnQuietly() async {
    try {
      await _burnClassKeys();
    } catch (_) {}
  }

  /// The burn has already run — [search] fires it the moment the duress root
  /// authenticates.
  Future<OpenedSpace?> _throughDuressRoot({
    required ContainerFile container,
    required OpenedSpace duress,
  }) async {
    // [_probeAll] copied the root's 32 bytes into `dek`.
    final targetKek = duress.dek;
    duress.kek.dispose();
    OpenedSpace? target;
    try {
      target = await _probeAll(
        container: container,
        candidate: KekCandidate(
          hardware: duress.hardware,
          classVariant: ClassVariant.ordinary,
          kek: targetKek,
        ),
        best: null,
      );
    } finally {
      if (!identical(target?.kek, targetKek)) targetKek.dispose();
    }
    if (target == null) return null;

    // A duress root may not lead to a burn-class space — `target_kek` is stored
    // whole and needs no `burn_key`, so such a space would outlive its own burn
    // through this very root.
    final flags = target.root.flags;
    if (flags.burnClass || flags.duressRoot) {
      target.dispose();
      return null;
    }
    return target;
  }

  /// What a secret reaches, without burning and without following — for
  /// `ADD_DURESS_SECRET` and `REMOVE_DURESS_SECRET` only.
  Future<SecretProbe> probe({
    required ContainerFile container,
    required SecureKey secret,
    required HardwareVariant keep,
  }) async {
    SecureKey? kept;
    try {
      final found = await _rawSearch(
        container: container,
        secret: secret,
        retain: (candidate) {
          if (candidate.hardware != keep ||
              candidate.classVariant != ClassVariant.ordinary) {
            return;
          }
          kept = _allocator.allocate(candidate.kek.length)
            ..bytes.setAll(0, candidate.kek.bytes);
        },
      );
      return SecretProbe._(found: found, kek: kept!);
    } catch (_) {
      kept?.dispose();
      rethrow;
    }
  }

  /// Argon2id once, then every candidate. What it finds may be a duress root.
  Future<OpenedSpace?> _rawSearch({
    required ContainerFile container,
    required SecureKey secret,
    void Function(KekCandidate candidate)? retain,
    void Function()? onAuthenticated,
    void Function()? onDuressRoot,
  }) async {
    final salt = await container.readSalt();
    OpenedSpace? best;
    try {
      // PROFILES is `P0` alone: a device that cannot allocate 256 MB opens
      // nothing rather than something weaker.
      for (final profile in const <Argon2Profile>[Argon2Profile.p0]) {
        final argonOut = _allocator.allocate(32);
        try {
          _crypto.argon2id(
            secret: secret,
            salt: salt,
            profile: profile,
            out: argonOut,
          );

          await _kekDeriver.forEachCandidate(
            argonOut: argonOut,
            visit: (candidate) async {
              try {
                retain?.call(candidate);
                best = await _probeAll(
                  container: container,
                  candidate: candidate,
                  best: best,
                  onAuthenticated: onAuthenticated,
                  onDuressRoot: onDuressRoot,
                );
              } finally {
                // Not disposed when it became `best`'s KEK — see _probeAll.
                if (!identical(candidate.kek, best?.kek)) {
                  candidate.kek.dispose();
                }
              }
            },
          );
        } finally {
          argonOut.dispose();
        }
      }
    } catch (_) {
      // A find that survived one candidate is this search's to free when a
      // later one throws. The allocator holds every live key in `_live`, so a
      // lost reference is locked pages kept until process death.
      best?.dispose();
      rethrow;
    }
    return best;
  }

  /// Every generation × probe position for one KEK. Never breaks early.
  Future<OpenedSpace?> _probeAll({
    required ContainerFile container,
    required KekCandidate candidate,
    required OpenedSpace? best,
    void Function()? onAuthenticated,
    void Function()? onDuressRoot,
  }) async {
    var winner = best;
    // Losers are freed when this call succeeds, not mid-loop. Freed mid-loop, a
    // throw later in the loop left the caller holding a `best` whose keys were
    // already gone; and a winner made here and then abandoned by the throw was
    // never freed at all.
    final losers = <OpenedSpace>[];
    final madeHere = <OpenedSpace>[];
    try {
      for (final probe in _locator.candidates()) {
        final position = _locator.positionFor(
          kek: candidate.kek,
          geometry: container.geometry,
          generation: probe.generation,
          probe: probe.probe,
        );
        final key = _locator.keyFor(
          kek: candidate.kek,
          generation: probe.generation,
          probe: probe.probe,
        );
        try {
          final payload = _codec.open(
            key: key,
            block: await container.readBlock(position),
            onAuthenticated: onAuthenticated,
          );
          if (payload == null) continue;
          // Everything past the tag is wiped on every path out, refusals
          // included.
          try {
            if (payload.type != BlockType.rootBlock) continue;

            final root = RootBlock.parse(payload.body);
            if (root == null) continue;
            // Authenticated, parsed, bit 2: the moment the burn is owed,
            // whatever happens to this search afterwards.
            if (root.flags.duressRoot) onDuressRoot?.call();

            // A crash mid-swap therefore costs one session of work and never
            // the space.
            if (winner != null && root.generation <= winner.root.generation) {
              continue;
            }

            final dek = _allocator.allocate(root.dek.length);
            dek.bytes.setAll(0, root.dek);

            final loser = winner;
            if (loser != null) losers.add(loser);

            winner = OpenedSpace(
              kek: candidate.kek,
              dek: dek,
              root: root,
              rootPosition: position,
              rootProbe: probe.probe,
              hardware: candidate.hardware,
              classVariant: candidate.classVariant,
            );
            madeHere.add(winner);
          } finally {
            // The wipe erases the copy the collector is currently showing us
            // and says nothing about copies left at addresses this code never
            // knew.
            payload.body.fillRange(0, payload.body.length, 0);
          }
        } finally {
          key.dispose();
        }
      }
    } catch (_) {
      // Everything made in this call dies with it; the candidate's KEK is the
      // caller's, and so is `best`, untouched here and still whole.
      for (final made in madeHere) {
        made.dek.dispose();
      }
      rethrow;
    }

    // Dispose each loser's keys individually, never through
    // `OpenedSpace.dispose()`.
    for (final loser in losers) {
      loser.dek.dispose();
      if (!identical(loser.kek, candidate.kek)) loser.kek.dispose();
    }
    return winner;
  }
}
