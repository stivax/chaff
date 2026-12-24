/// Where every failure cause stops being distinguishable.
library;

import 'package:fpdart/fpdart.dart';

import '../container/container_destroyer.dart';
import '../container/container_file.dart';
import '../container/setup_settings.dart';
import '../failure.dart';
import '../keys/secure_key.dart';
import '../keys/secure_key_allocator.dart';
import '../platform/keystore.dart';
import '../crypto/primitives.dart';
import '../space/create_space.dart';
import '../space/kek.dart' show ClassVariant;
import '../space/open_space.dart';
import '../space/space_workspace.dart';
import 'secret_bytes.dart' show derivesLikeEmpty;
import 'space_session.dart' show SealCountMismatch;
import 'space_session_handle.dart';
import 'space_repository.dart';
import 'container_source.dart';

class SpaceRepositoryImpl implements SpaceRepository {
  SpaceRepositoryImpl({
    required SpaceOpener opener,
    required SpaceCreator creator,
    required ContainerSource containers,
    required SecureKeyAllocator allocator,
    required Keystore keystore,
    required CryptoPrimitives crypto,
    required SpaceWorkspaceOpener workspaces,
    ContainerDestroyer? destroyer,
    SetupSettingsStore? settings,
    Duration commitHoldLimit = defaultCommitHoldLimit,
    Duration photoHoldLimit = defaultPhotoHoldLimit,
  }) : _opener = opener,
       _commitHoldLimit = commitHoldLimit,
       _photoHoldLimit = photoHoldLimit,
       _destroyer = destroyer,
       _settings = settings,
       _workspaces = workspaces,
       _creator = creator,
       _containers = containers,
       _allocator = allocator,
       _keystore = keystore,
       _crypto = crypto;

  final SpaceOpener _opener;
  final SpaceCreator _creator;
  final ContainerSource _containers;
  final SecureKeyAllocator _allocator;
  final Keystore _keystore;
  final CryptoPrimitives _crypto;
  final SpaceWorkspaceOpener _workspaces;

  /// Wired here rather than in the Cubit, and it is the same argument
  /// `UnlockCubit` already records for the timing envelope: a rule applied in
  /// presentation can be skipped by a future code path that calls the
  /// repository directly.
  final ContainerDestroyer? _destroyer;
  final SetupSettingsStore? _settings;

  /// Asked only before counting a miss: a choices file that cannot be read says
  /// no, and only there is that the safe answer.
  bool get _armed => _settings?.load().destructionArmed ?? false;

  /// The open space, held here and never above.
  OpenedSpace? _open;
  ContainerFile? _container;

  SpaceWorkspace? _workspace;

  /// Visible to `data` only. `RecordRepositoryImpl` needs the DEK and the index
  /// head to read the chain, and both are `core` values that must not travel
  /// further.
  OpenedSpace? get openedSpace => _open;
  ContainerFile? get container => _container;

  /// The one session, for `data` to enqueue into. Never above `data`.
  SpaceWorkspace? get workspace => _workspace;

  /// The shutter and the recorder's stop both cross the platform before their
  /// bytes exist: `takePicture` and a JPEG encode, a native stop and the
  /// encoder's tail.
  bool holdCommitFor(
    SpaceWorkspace owner,
    Future<void> work, {
    Duration? limit,
  }) {
    if (_workspace == null || !identical(_workspace, owner)) return false;
    _holds.add(
      work
          .then<void>((_) {}, onError: (Object _) {})
          .timeout(limit ?? _commitHoldLimit, onTimeout: () {}),
    );
    return true;
  }

  /// How long a commit waits for a photograph already under way.
  static const Duration defaultPhotoHoldLimit = Duration(seconds: 8);
  final Duration _photoHoldLimit;

  /// The bound a photograph's hold asks for — [defaultPhotoHoldLimit] unless a
  /// test built this with a smaller one.
  Duration get photoHoldLimit => _photoHoldLimit;

  /// Captures still arriving for the session that is open now. Taken by
  /// [_close] in the same synchronous stretch that clears [_workspace], so a
  /// hold can never outlive the session it belongs to.
  List<Future<void>> _holds = <Future<void>>[];

  /// How long a commit waits for a hold that names no limit of its own — the
  /// recording's.
  static const Duration defaultCommitHoldLimit = Duration(seconds: 3);
  final Duration _commitHoldLimit;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) => _run(
    secret,
    (container, key) => _opener.attempt(container: container, secret: key),
  );

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) =>
      // The empty secret, and U+0000 which derives like it, create nothing —
      // held here as well as in the Cubit, because a rule applied only in
      // presentation can be skipped by the next caller.
      derivesLikeEmpty(secret)
      ? Future<Either<Failure, SpaceSessionHandle>>.value(const Left(failure))
      : _run(secret, (container, key) async {
          final occupancyKey = await _keystore.occupancyKey(crypto: _crypto);
          try {
            // `await`, and it is load-bearing. `return f()` in an `async` function
            // runs the `finally` before the returned future completes, so without it
            // `occupancyKey` is freed while `CREATE_SPACE` is still inside its first
            // `await`.
            final space = await _creator.create(
              container: container,
              secret: key,
              occupancyKey: occupancyKey,
              classVariant: switch (spaceClass) {
                SpaceClass.ordinary => ClassVariant.ordinary,
                SpaceClass.burn => ClassVariant.burn,
              },
            );
            return OpenAttempt(space: space, missed: false);
          } finally {
            occupancyKey.dispose();
          }
        });

  /// The one place a cause becomes [failure].
  Future<Either<Failure, SpaceSessionHandle>> _run(
    List<int> secret,
    Future<OpenAttempt> Function(ContainerFile, SecureKey) body,
  ) {
    final gated = _gate.then((_) => _attempt(secret, body));
    _gate = gated.then<void>((_) {}, onError: (Object _) {});
    return gated;
  }

  /// The open/create gate: the previous attempt, whatever its outcome.
  Future<void> _gate = Future<void>.value();

  /// Bumped by every [closeSpace].
  int _closeEpoch = 0;

  Future<Either<Failure, SpaceSessionHandle>> _attempt(
    List<int> secret,
    Future<OpenAttempt> Function(ContainerFile, SecureKey) body,
  ) async {
    // A commit that is still writing is waited for here, and nowhere else.
    await _awaitPendingCommit();
    await closeSpace();
    final attempt = _closeEpoch;

    SecureKey? key;
    ContainerFile? container;
    OpenedSpace? opened;
    var published = false;
    try {
      // A destruction that is owed finishes before anything opens.
      await _destroyer?.resumeIfInterrupted();

      container = await _containers.open();
      // One more indistinguishable cause, converted here rather than reported.
      if (container == null) return const Left(failure);

      // An empty secret becomes one zero byte, which makes it the same secret
      // as U+0000 — `derivesLikeEmpty` is where that is owned.
      key = _allocator.allocate(secret.isEmpty ? 1 : secret.length);
      key.bytes.fillRange(0, key.length, 0);
      key.bytes.setRange(0, secret.length, secret);

      final result = await body(container, key);
      opened = result.space;
      if (opened == null) {
        // Only a miss is counted — see [OpenAttempt.missed]. A search that
        // threw arrives here as a `null` like any other, because the envelope
        // swallows it, and never reaches the `catch` below.
        final handle = container;
        container = null;
        await handle.close();
        if (result.missed) await _countFailure();
        return const Left(failure);
      }

      final workspace = await _workspaces.open(
        container: container,
        space: opened,
        occupancyKey: _occupancyKey,
      );
      if (workspace == null) {
        // Not counted toward destruction. A root authenticated under this
        // secret: it is the right secret, and what failed is the chain after it
        // — a torn block, flash that went bad.
        return const Left(failure);
      }

      // A close since this attempt began means its screen is gone.
      // `_leaveSpace` runs on the lifecycle and does not await the close; this
      // attempt belongs to the screen that existed before it.
      if (_closeEpoch != attempt) return const Left(failure);

      // The workspace's space, not the opener's: after a fallback from a dead
      // chain it is the older generation, over the same two keys.
      _open = workspace.space;
      _container = container;
      _workspace = workspace;
      published = true;
      // CREATE_SPACE can also open an existing root. Only that outcome proves
      // knowledge of a secret that predates this attempt.
      if (!opened.newlyCreated) _destroyer?.onSuccess();
      return const Right(SpaceSessionHandle());
    } catch (_) {
      // Every cause, without exception and without inspection. A refused 256 MB
      // allocation, an unavailable Keystore, a container whose length is not a
      // whole number of blocks, an unsupported format version.
      return const Left(failure);
    } finally {
      key?.dispose();
      // Ownership that never reached the fields is cleaned here and only here.
      if (!published) {
        try {
          opened?.dispose();
        } catch (_) {
          // A teardown that throws is a teardown that leaves keys live.
        }
        try {
          await container?.close();
        } catch (_) {
          // Ignored, so that whatever follows still runs.
        }
      }
    }
  }

  /// Awaited, and the multi-minute cost is accepted rather than hidden.
  Future<void> _countFailure() async {
    final destroyer = _destroyer;
    if (destroyer == null) return;
    await destroyer.onFailedOpen(armed: _armed);
  }

  @override
  Future<void> closeSpace({bool commit = true}) {
    // Every close cancels whatever attempt is in flight. The bump is
    // synchronous, before any await: an `_attempt` parked inside its body sees
    // it whenever it resumes, and cannot publish a space onto a screen that has
    // already left.
    _closeEpoch++;
    // Before the commit, and synchronous: Android may end the process while the
    // commit is still writing.
    _destroyer?.onLeave();
    // The future is kept, because the fields cannot be. [_close] nulls `_open`,
    // `_container` and `_workspace` before its first await, on purpose — a
    // second caller must not find a handle the first is disposing.
    final done = _close(commit: commit);
    final previous = _committing;
    _committing = previous == null
        ? done
        : Future.wait<void>(<Future<void>>[previous, done]);
    return done;
  }

  /// A close whose commit may still be writing, or `null`.
  Future<void>? _committing;

  /// Waits for the commit of an earlier close, if one is still writing.
  Future<void> _awaitPendingCommit() async {
    final pending = _committing;
    if (pending == null) return;
    try {
      await pending;
    } catch (_) {
      // A close cannot throw, and if it ever does, the only thing this method
      // is for is that the writing has finished.
    }
    if (identical(_committing, pending)) _committing = null;
  }

  Future<void> _close({required bool commit}) async {
    final open = _open;
    final container = _container;
    final workspace = _workspace;
    final holds = _holds;
    _open = null;
    _container = null;
    _workspace = null;
    _holds = <Future<void>>[];
    // Cleared before the awaits: `closeSpace` is reachable from `onPause`,
    // quick exit and ordinary navigation at once, and a second caller must not
    // find a handle the first is already disposing.

    // [commit] is `false` on no live path.
    if (!commit) {
      // A decision not to write, recorded as such, not an absence of work.
      _lastCommit = CommitOutcome.none;
    } else if (workspace == null) {
      // A close holding no session leaves the verdict alone.
    } else {
      // Captures that began in this session land before its commit — bounded,
      // so a platform that never answers costs the capture and never the
      // sitting.
      if (holds.isNotEmpty) {
        await Future.wait<void>(holds);
      }
      try {
        // The outcome is read, not discarded.
        _lastCommit = await workspace.commit() == null
            ? CommitOutcome.lost
            : CommitOutcome.written;
      } on SealCountMismatch {
        // Lost all the same, and said why, for a test to read.
        _lastCommit = CommitOutcome.miscounted;
      } catch (_) {
        // A commit that fails loses the session and nothing else.
        _lastCommit = CommitOutcome.lost;
      }
    }

    try {
      open?.dispose();
    } catch (_) {
      // A teardown that throws is a teardown that leaves keys live.
    }
    try {
      await container?.close();
    } catch (_) {
      // Ignored, so that whatever follows still runs.
    }
  }

  /// What the last [closeSpace] did with the session.
  CommitOutcome get lastCommit => _lastCommit;
  CommitOutcome _lastCommit = CommitOutcome.none;

  Future<SecureKey> _occupancyKey() => _keystore.occupancyKey(crypto: _crypto);
}

/// What a close did with the session it was holding.
enum CommitOutcome {
  none,

  /// The session reached the disk and the root was swapped.
  written,

  /// The commit failed. Everything buffered in the session is gone.
  lost,

  /// Lost, because this code miscounted its own last seal —
  /// `SealCountMismatch`, a defect rather than a property of the data. Kept
  /// apart from [lost] so a test that reads the outcome learns the cause
  /// instead of a symptom several causes share.
  miscounted,
}
