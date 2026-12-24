/// The secret a long press parks for the class choice.
@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _Repository implements SpaceRepository {
  int opens = 0;
  final List<(List<int>, SpaceClass)> creates = <(List<int>, SpaceClass)>[];

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async {
    opens++;
    return const Left(failure);
  }

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async {
    creates.add((List<int>.of(secret), spaceClass));
    return const Right(SpaceSessionHandle());
  }

  @override
  Future<void> closeSpace({bool commit = true}) async {}
}

void main() {
  late _Repository repository;
  late UnlockCubit cubit;

  setUp(() {
    repository = _Repository();
    cubit = UnlockCubit(
      openSpace: OpenSpaceUseCase(repository),
      createSpace: CreateSpaceUseCase(repository),
      closeSpace: CloseSpaceUseCase(repository),
    );
  });

  tearDown(() async {
    if (!cubit.isClosed) await cubit.close();
  });

  Uint8List secret() => Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]);

  bool zeroed(Uint8List bytes) => bytes.every((b) => b == 0);

  test('a long press parks the secret, derives nothing, and asks', () async {
    final bytes = secret();
    await cubit.submit(secret: bytes, intent: UnlockIntent.create);
    expect(cubit.state, isA<UnlockChoosing>());
    expect(repository.creates, isEmpty);
    expect(repository.opens, 0);
    expect(zeroed(bytes), isFalse, reason: 'parked, still needed');
  });

  test('the answer creates in that class with the parked secret, then zeroes '
      'it', () async {
    final bytes = secret();
    await cubit.submit(secret: bytes, intent: UnlockIntent.create);
    await cubit.choose(SpaceClass.burn);
    expect(repository.creates, hasLength(1));
    expect(repository.creates.single.$1, <int>[1, 2, 3, 4, 5, 6, 7, 8]);
    expect(repository.creates.single.$2, SpaceClass.burn);
    expect(zeroed(bytes), isTrue);
    expect(cubit.state, isA<UnlockSuccess>());
  });

  test('a second answer creates nothing', () async {
    await cubit.submit(secret: secret(), intent: UnlockIntent.create);
    final first = cubit.choose(SpaceClass.ordinary);
    final second = cubit.choose(SpaceClass.burn);
    await Future.wait(<Future<void>>[first, second]);
    expect(repository.creates, hasLength(1));
    expect(repository.creates.single.$2, SpaceClass.ordinary);
  });

  test(
    'back zeroes the secret, creates nothing, and returns to Idle',
    () async {
      final bytes = secret();
      await cubit.submit(secret: bytes, intent: UnlockIntent.create);
      cubit.cancelChoice();
      expect(zeroed(bytes), isTrue);
      expect(cubit.state, isA<UnlockIdle>());
      await cubit.choose(SpaceClass.ordinary);
      expect(
        repository.creates,
        isEmpty,
        reason: 'an answer after leaving has nothing to create with',
      );
    },
  );

  test('close zeroes the secret — the onPause path', () async {
    final bytes = secret();
    await cubit.submit(secret: bytes, intent: UnlockIntent.create);
    final closing = cubit.close();
    expect(
      zeroed(bytes),
      isTrue,
      reason: 'synchronously, before any future the repository owns',
    );
    await closing;
    expect(repository.creates, isEmpty);
  });

  test('reset zeroes the secret', () async {
    final bytes = secret();
    await cubit.submit(secret: bytes, intent: UnlockIntent.create);
    cubit.reset();
    expect(zeroed(bytes), isTrue);
  });

  test(
    'a second long press while asking is refused, and its secret zeroed',
    () async {
      final first = secret();
      final second = Uint8List.fromList(<int>[9, 9, 9, 9]);
      await cubit.submit(secret: first, intent: UnlockIntent.create);
      await cubit.submit(secret: second, intent: UnlockIntent.create);
      expect(zeroed(second), isTrue);
      expect(
        zeroed(first),
        isFalse,
        reason: 'the first is still the one asked',
      );
      await cubit.choose(SpaceClass.ordinary);
      expect(repository.creates.single.$1, <int>[1, 2, 3, 4, 5, 6, 7, 8]);
    },
  );

  test('a tap while the class is being asked is refused, and the parked '
      'secret stays the one asked about', () async {
    final parked = secret();
    await cubit.submit(secret: parked, intent: UnlockIntent.create);
    final tapped = Uint8List.fromList(<int>[7, 7, 7]);
    await cubit.submit(secret: tapped, intent: UnlockIntent.open);
    expect(
      repository.opens,
      0,
      reason:
          'an open during the choice would leave the parked secret '
          'alive for the whole session that followed',
    );
    expect(cubit.state, isA<UnlockChoosing>());
    expect(zeroed(tapped), isTrue);
    expect(zeroed(parked), isFalse);
  });
}
