/// Where a duress operation reaches the open session, and where every cause of
/// refusal stops.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/keys/secure_key.dart';
import '../../../../core/keys/secure_key_allocator.dart';
import '../../../../core/session/secret_bytes.dart' show derivesLikeEmpty;
import '../../../../core/session/space_repository_impl.dart';
import '../../../../core/space/duress_secret.dart';
import '../../../../core/space/space_workspace.dart';
import '../../domain/repositories/duress_repository.dart';

class DuressRepositoryImpl implements DuressRepository {
  const DuressRepositoryImpl({
    required SpaceRepositoryImpl session,
    required DuressSecrets duress,
    required SecureKeyAllocator allocator,
  }) : _session = session,
       _duress = duress,
       _allocator = allocator;

  final SpaceRepositoryImpl _session;
  final DuressSecrets _duress;
  final SecureKeyAllocator _allocator;

  @override
  Future<Either<Failure, Unit>> add(List<int> secret) async {
    try {
      final added = await _withKey(
        secret,
        (workspace, key) =>
            _duress.add(workspace: workspace, duressSecret: key),
      );
      return added == true ? const Right(unit) : const Left(failure);
    } catch (_) {
      return const Left(failure);
    }
  }

  @override
  Future<void> remove(List<int> secret) async {
    try {
      await _withKey(
        secret,
        (workspace, key) =>
            _duress.remove(workspace: workspace, duressSecret: key),
      );
    } catch (_) {
      // Nothing to report, by design — see [DuressRepository.remove].
    }
  }

  /// Runs [body] against the session open now, with [secret] in native memory.
  /// `null` when no space is open.
  Future<T?> _withKey<T>(
    List<int> secret,
    Future<T> Function(SpaceWorkspace, SecureKey) body,
  ) async {
    final workspace = _session.workspace;
    // Not `isEmpty`: `[0]` is the empty field's own secret, and a duress secret
    // equal to it would fire on an empty tap on the unlock screen.
    if (workspace == null || derivesLikeEmpty(secret)) return null;
    final key = _allocator.allocate(secret.length);
    try {
      key.bytes.setRange(0, secret.length, secret);
      // `await`, and it is load-bearing: without it the `finally` frees the key
      // while the derivation is still reading it.
      return await body(workspace, key);
    } finally {
      key.dispose();
    }
  }
}
