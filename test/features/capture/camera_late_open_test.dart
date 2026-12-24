/// A camera screen that is gone does not open the camera.
@TestOn('vm')
library;

import 'dart:async';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/platform/capture.dart';
import 'package:chaff/features/camera/domain/repositories/camera_repository.dart';
import 'package:chaff/features/camera/presentation/cubit/camera_cubit.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _Camera implements CameraRepository {
  final calls = <String>[];
  final answer = Completer<bool>();

  @override
  Future<bool> requestCamera() {
    calls.add('permission');
    return answer.future;
  }

  @override
  Future<Either<Failure, CameraBinding>> open() async {
    calls.add('open');
    return const Right(CameraBinding(textureId: 7));
  }

  @override
  Future<Either<Failure, CameraBinding>> flip() async {
    calls.add('flip');
    return const Right(CameraBinding(textureId: 8));
  }

  @override
  Future<int?> displayRotation() async => null;

  @override
  Future<Either<Failure, Unit>> capture() async {
    calls.add('capture');
    return const Right(unit);
  }

  @override
  bool roomForAnother() => true;

  @override
  Future<void> close() async => calls.add('close');
}

void main() {
  test('a permission granted after the screen closed opens nothing', () async {
    final camera = _Camera();
    final cubit = CameraCubit(camera: camera);

    final begun = cubit.begin();
    await cubit.close();
    camera.answer.complete(true);
    await begun;

    expect(camera.calls, <String>['permission', 'close']);
  });

  test(
    'control: a permission granted while the screen is up opens it',
    () async {
      final camera = _Camera();
      final cubit = CameraCubit(camera: camera);

      final begun = cubit.begin();
      camera.answer.complete(true);
      await begun;
      await cubit.close();

      expect(camera.calls, <String>['permission', 'open', 'close']);
    },
  );

  test(
    'a refusal after the screen closed emits nothing and opens nothing',
    () async {
      final camera = _Camera();
      final cubit = CameraCubit(camera: camera);

      final begun = cubit.begin();
      await cubit.close();
      camera.answer.complete(false);
      await begun; // An emit on a closed Cubit would throw here.

      expect(camera.calls, <String>['permission', 'close']);
    },
  );
}
