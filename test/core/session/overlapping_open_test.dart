/// Two attempts may overlap in time.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/geometry.dart';
import 'package:chaff/core/container/root_block.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/session/container_source.dart';
import 'package:chaff/core/session/space_repository_impl.dart';
import 'package:chaff/core/space/kek.dart';
import 'package:chaff/core/space/open_space.dart';
import 'package:chaff/core/space/space_workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/live_repository.dart';

/// Counts the handles this source handed out and got back.
class _CountingSource implements ContainerSource {
  _CountingSource(this._inner);

  final ContainerSource _inner;
  int opened = 0;
  int closed = 0;
  int get outstanding => opened - closed;

  @override
  Future<ContainerFile?> open() async {
    final file = await _inner.open();
    if (file == null) return null;
    opened++;
    return _CountingContainer(file, () => closed++);
  }
}

/// Wraps one handle, counting its close. The rest of the surface is spelled out
/// rather than delegated: a hand-rolled `noSuchMethod` cannot forward to a
/// class that implements the member, and the copy is small.
class _CountingContainer implements ContainerFile {
  _CountingContainer(this._inner, this._onClosed);

  final ContainerFile _inner;
  final void Function() _onClosed;
  bool _done = false;

  @override
  ContainerGeometry get geometry => _inner.geometry;

  @override
  String get path => _inner.path;

  @override
  int get blocksRead => _inner.blocksRead;

  @override
  Future<Uint8List> readBlock(int index) => _inner.readBlock(index);

  @override
  Future<Uint8List> readSalt() => _inner.readSalt();

  @override
  Future<void> writeBlock(int index, Uint8List bytes) =>
      _inner.writeBlock(index, bytes);

  @override
  Future<void> flush() => _inner.flush();

  @override
  Future<void> close() async {
    if (_done) return;
    _done = true;
    try {
      await _inner.close();
    } finally {
      _onClosed();
    }
  }
}

/// Parks the workspace open it is told to, and remembers the space of the last
/// call.
class _ParkedWorkspaces implements SpaceWorkspaceOpener {
  _ParkedWorkspaces(this._inner);

  final SpaceWorkspaceOpener _inner;
  final Completer<void> gate = Completer<void>();
  bool parkNext = false;
  bool started = false;
  OpenedSpace? lastSpace;
  bool throwNext = false;

  @override
  Future<SpaceWorkspace?> open({
    required ContainerFile container,
    required OpenedSpace space,
    required OccupancyKeySource occupancyKey,
  }) async {
    final park = parkNext;
    parkNext = false;
    started = true;
    lastSpace = space;
    if (throwNext) {
      throwNext = false;
      throw const FileSystemException('the workspace cannot be built');
    }
    if (park) {
      await gate.future;
    }
    return _inner.open(
      container: container,
      space: space,
      occupancyKey: occupancyKey,
    );
  }
}

/// An `OpenedSpace` whose [dispose] is counted — the keys are real, because the
/// cleanup under test frees real ones.
class _CountingOpenedSpace implements OpenedSpace {
  _CountingOpenedSpace(this.kek, this.dek);

  int disposals = 0;

  @override
  final SecureKey kek;
  @override
  final SecureKey dek;
  @override
  RootBlock get root => RootBlock(
    formatVersion: RootBlock.currentVersion,
    generation: 0,
    dek: Uint8List(32),
    indexHead: 0,
    indexBlocks: 0,
    ownedBlocks: 0,
    flags: const SpaceFlags(0),
    createdProfile: 0,
  );
  @override
  final int rootPosition = 0;
  @override
  final int rootProbe = 0;
  @override
  final bool newlyCreated = false;
  @override
  final HardwareVariant hardware = HardwareVariant.passphraseOnly;
  @override
  final ClassVariant classVariant = ClassVariant.ordinary;

  @override
  OpenedSpace atRoot({required RootBlock root, required int rootPosition}) =>
      throw StateError('no older generation in this fixture');

  @override
  void dispose() {
    disposals++;
    kek.dispose();
    dek.dispose();
  }
}

/// The opener seam: hands out a fixed space instead of deriving one, so a lock
/// can own the exact object the repository ends up responsible for.
class _ScriptedOpener implements SpaceOpener {
  _ScriptedOpener({required OpenedSpace? Function() script}) : _script = script;

  final OpenedSpace? Function() _script;

  @override
  Future<OpenedSpace?> open({
    required ContainerFile container,
    required SecureKey secret,
  }) async => _script();

  @override
  Future<OpenAttempt> attempt({
    required ContainerFile container,
    required SecureKey secret,
  }) async {
    final space = _script();
    return OpenAttempt(space: space, missed: space == null);
  }

  @override
  Future<OpenedSpace?> search({
    required ContainerFile container,
    required SecureKey secret,
    void Function()? onAuthenticated,
  }) => throw UnimplementedError('the repository opens through open() only');

  @override
  Future<SecretProbe> probe({
    required ContainerFile container,
    required SecureKey secret,
    required HardwareVariant keep,
  }) => throw UnimplementedError('the repository opens through open() only');
}

void main() {
  late LiveRepositoryFixture fixture;
  late _CountingSource source;
  late _ParkedWorkspaces workspaces;

  setUp(() async {
    fixture = await LiveRepositoryFixture.create(blocks: 96);
    source = _CountingSource(fixture.source);
    workspaces = _ParkedWorkspaces(fixture.workspaceOpener());
  });

  tearDown(() async {
    fixture.dispose();
  });

  SpaceRepositoryImpl repositoryWith({
    SpaceOpener? opener,
    SpaceWorkspaceOpener? workspacesOverride,
  }) => SpaceRepositoryImpl(
    opener: opener ?? fixture.openerOf(),
    creator: fixture.creatorOf(fixture.openerOf()),
    containers: source,
    allocator: fixture.allocator,
    keystore: fixture.keystore,
    crypto: fixture.crypto,
    workspaces: workspacesOverride ?? workspaces,
  );

  test('a close that overtakes an attempt cancels it, and the next attempt '
      'owns the repository', () async {
    final repository = repositoryWith();
    expect((await repository.create('перекриття'.codeUnits)).isRight(), isTrue);
    await repository.closeSpace();

    workspaces
      ..started = false
      ..parkNext = true;
    final first = repository.open('перекриття'.codeUnits);
    while (!workspaces.started) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }

    // Exactly what the shell does: `_leaveSpace` fires the close without
    // awaiting it, and the screen is already gone.
    unawaited(repository.closeSpace());

    final second = repository.open('перекриття'.codeUnits);

    workspaces.gate.complete();
    expect(
      (await first).isLeft(),
      isTrue,
      reason:
          'the overtaken attempt must not publish a space onto a screen that '
          'has already left',
    );
    expect((await second).isRight(), isTrue);
    expect(
      identical(workspaces.lastSpace, repository.openedSpace),
      isTrue,
      reason:
          'the repository holds the surviving attempt\'s space — a stale '
          'publish would substitute its own and orphan these keys',
    );

    await repository.closeSpace();
    expect(
      source.outstanding,
      0,
      reason:
          'every handle every attempt opened is closed: the stale one by its '
          'own cleanup, the survivor by the close above',
    );
    expect(
      repository.lastCommit,
      CommitOutcome.written,
      reason:
          'the surviving sitting committed like any other — the stale '
          'attempt\'s cancellation cost it nothing',
    );
  });

  test('ten wrong secrets leave ten handles behind — closed, not leaked '
      '', () async {
    final repository = repositoryWith();
    for (var i = 0; i < 10; i++) {
      final result = await repository.open('не той секрет'.codeUnits);
      expect(result.isLeft(), isTrue, reason: 'attempt $i');
      expect(
        source.outstanding,
        0,
        reason:
            'attempt $i returned without closing the container it opened — '
            'the wrong-secret branch',
      );
    }
  });

  test('a throw while building the workspace frees the opened keys and the '
      'handle', () async {
    final fake = _CountingOpenedSpace(
      fixture.allocator.allocate(32),
      fixture.allocator.allocate(32),
    );
    workspaces.throwNext = true;
    final result = await repositoryWith(
      opener: _ScriptedOpener(script: () => fake),
    ).open('будь-який'.codeUnits);

    expect(result.isLeft(), isTrue);
    expect(
      fake.disposals,
      1,
      reason:
          'the OpenedSpace the attempt had already received was never freed '
          'on the throw path — its keys stay live with no owner',
    );
    expect(
      source.outstanding,
      0,
      reason: 'the handle leaked through the blanket catch',
    );
  });
}
