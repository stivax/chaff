/// `ADD_DURESS_SECRET` and `REMOVE_DURESS_SECRET`.
library;

import 'dart:typed_data';

import '../container/copy_on_write.dart';
import '../container/geometry.dart' show probeDepth;
import '../container/root_block.dart';
import '../container/root_locator.dart';
import '../keys/secure_key.dart';
import 'envelope.dart';
import 'kek.dart';
import 'open_space.dart';
import 'space_workspace.dart';

/// Adds and removes duress secrets on the space a workspace has open.
class DuressSecrets {
  DuressSecrets({
    required SpaceOpener opener,
    required RootLocator locator,
    required CopyOnWriteWriter writer,
    Duration budget = ConstantDelay.openTimeBudget,
    Future<void> Function(Duration)? sleep,
  }) : _opener = opener,
       _locator = locator,
       _writer = writer,
       _envelope = ConstantDelay(budget: budget, sleep: sleep);

  final SpaceOpener _opener;
  final RootLocator _locator;
  final CopyOnWriteWriter _writer;

  /// Every refusal, and success, take the same time: the add field is otherwise
  /// a faster oracle than the unlock screen for "does this secret open
  /// something?".
  final ConstantDelay _envelope;

  /// Attaches [duressSecret] to the workspace's space. `false` for every
  /// refusal, with no cause.
  Future<bool> add({
    required SpaceWorkspace workspace,
    required SecureKey duressSecret,
  }) async =>
      await _envelope.run(
        () => _add(workspace: workspace, duressSecret: duressSecret),
      ) ??
      false;

  /// Removes [duressSecret] from the workspace's space, if it is one of its
  /// duress secrets.
  Future<void> remove({
    required SpaceWorkspace workspace,
    required SecureKey duressSecret,
  }) async {
    await _envelope.run<void>(
      () => _remove(workspace: workspace, duressSecret: duressSecret),
    );
  }

  Future<bool> _add({
    required SpaceWorkspace workspace,
    required SecureKey duressSecret,
  }) async {
    final space = workspace.space;
    if (space.root.flags.burnClass) return false;

    final probe = await _opener.probe(
      container: workspace.container,
      secret: duressSecret,
      keep: space.hardware,
    );
    try {
      if (probe.found != null) return false;

      final kek2 = probe.kek;
      final geometry = workspace.container.geometry;
      final chain = <int>[
        for (var j = 0; j < probeDepth; j++)
          _locator.positionFor(
            kek: kek2,
            geometry: geometry,
            generation: 0,
            probe: j,
          ),
      ];
      // The disk cannot show a root this sitting has not committed yet.
      if (chain.any(workspace.claimedDuressSlots.contains)) return false;

      for (var j = 0; j < probeDepth; j++) {
        // Sealed before it is claimed, so nothing after the claim can throw and
        // leave a position taken out of the ledger with no root on it.
        final sealed = _writer.sealRoot(
          kek: kek2,
          root: RootBlock.duress(
            targetKek: Uint8List.fromList(space.kek.bytes),
            hardwareBound: space.hardware == HardwareVariant.bound,
          ),
          probe: j,
          geometry: geometry,
        );
        if (!workspace.claimDuressSlot(sealed.position)) continue;
        workspace.queueUnowned(
          PendingWrite(position: sealed.position, bytes: sealed.bytes),
        );
        return true;
      }
      return false;
    } finally {
      probe.dispose();
    }
  }

  Future<void> _remove({
    required SpaceWorkspace workspace,
    required SecureKey duressSecret,
  }) async {
    final space = workspace.space;
    final probe = await _opener.probe(
      container: workspace.container,
      secret: duressSecret,
      keep: space.hardware,
    );
    try {
      // A root this sitting added is not on the disk yet, so the probe below
      // cannot see it.
      final geometry = workspace.container.geometry;
      for (var j = 0; j < probeDepth; j++) {
        final at = _locator.positionFor(
          kek: probe.kek,
          geometry: geometry,
          generation: 0,
          probe: j,
        );
        if (workspace.claimedDuressSlots.contains(at)) {
          workspace.withdrawDuressSlot(at);
          return;
        }
      }

      final found = probe.found;
      if (found == null || !found.root.flags.duressRoot) return;
      // `found.dek` holds the root's `target_kek` [RootBlock.targetKek].
      if (!_sameBytes(found.dek.bytes, space.kek.bytes)) return;
      workspace.overwriteOwnDuressRoot(found.rootPosition);
    } finally {
      probe.dispose();
    }
  }

  /// No early exit. Inside the envelope either way; written so that it would
  /// not matter if it were not.
  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
