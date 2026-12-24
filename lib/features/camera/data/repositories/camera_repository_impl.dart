/// Where the camera meets the session, and where every cause stops.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/failure.dart';
import '../../../../core/platform/capture.dart';
import '../../../../core/session/space_repository_impl.dart';
import '../../../../core/space/space_workspace.dart'
    show CaptureKind, SpaceWorkspace;
import '../../domain/repositories/camera_repository.dart';

class CameraRepositoryImpl implements CameraRepository {
  const CameraRepositoryImpl({
    required SpaceRepositoryImpl session,
    required CameraCapture capture,
    required CapturePermissions permissions,
  }) : _session = session,
       _capture = capture,
       _permissions = permissions;

  final SpaceRepositoryImpl _session;
  final CameraCapture _capture;
  final CapturePermissions _permissions;

  @override
  Future<bool> requestCamera() =>
      _permissions.request(CapturePermission.camera);

  @override
  Future<Either<Failure, CameraBinding>> open() => _bind(_capture.open);

  @override
  Future<Either<Failure, CameraBinding>> flip() => _bind(_capture.flip);

  @override
  Future<int?> displayRotation() => _capture.displayRotation();

  /// The shutter, into the session it was pressed in.
  @override
  Future<Either<Failure, Unit>> capture() {
    final workspace = _session.workspace;
    if (workspace == null) {
      return Future<Either<Failure, Unit>>.value(const Left(failure));
    }
    final kept = _keep(workspace);
    _session.holdCommitFor(workspace, kept, limit: _session.photoHoldLimit);
    return kept;
  }

  Future<Either<Failure, Unit>> _keep(SpaceWorkspace workspace) async {
    try {
      final frame = await _capture.capture();
      if (frame == null) return const Left(failure);

      // 23.9 MiB of raw sensor data never reached this line.
      final stored = workspace.addPhoto(
        id: workspace.newRecordId(),
        width: frame.width,
        height: frame.height,
        jpeg: frame.jpeg,
        now: DateTime.now(),
      );
      return stored ? const Right(unit) : const Left(failure);
    } catch (_) {
      return const Left(failure);
    }
  }

  @override
  bool roomForAnother() =>
      _session.workspace?.canKeep(CaptureKind.photo) ?? true;

  @override
  Future<void> close() => _capture.close();

  Future<Either<Failure, CameraBinding>> _bind(
    Future<CameraBinding?> Function() bind,
  ) async {
    try {
      final bound = await bind();
      return bound == null ? const Left(failure) : Right(bound);
    } catch (_) {
      return const Left(failure);
    }
  }
}
