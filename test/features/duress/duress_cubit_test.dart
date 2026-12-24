/// The duress screen's Cubit: typed twice, empty refused, removal silent,
/// secrets zeroed on every path.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:chaff/core/failure.dart';
import 'package:chaff/features/duress/domain/repositories/duress_repository.dart';
import 'package:chaff/features/duress/presentation/cubit/duress_cubit.dart';
import 'package:chaff/features/duress/presentation/cubit/duress_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

class _Repository implements DuressRepository {
  bool accept = true;
  bool throws = false;

  /// When set, a call waits on it — an envelope the screen was closed inside.
  Completer<void>? hold;
  final List<List<int>> adds = <List<int>>[];
  final List<List<int>> removes = <List<int>>[];

  @override
  Future<Either<Failure, Unit>> add(List<int> secret) async {
    adds.add(List<int>.of(secret));
    await hold?.future;
    if (throws) throw StateError('below data');
    return accept ? const Right(unit) : const Left(failure);
  }

  @override
  Future<void> remove(List<int> secret) async {
    removes.add(List<int>.of(secret));
    if (throws) throw StateError('below data');
  }
}

void main() {
  late _Repository repository;
  late DuressCubit cubit;

  setUp(() {
    repository = _Repository();
    cubit = DuressCubit(duress: repository);
  });

  tearDown(() => cubit.close());

  Uint8List bytes(List<int> v) => Uint8List.fromList(v);
  bool zeroed(Uint8List v) => v.every((b) => b == 0);

  test('an accepted add is Done, and both entries are zeroed', () async {
    final a = bytes(<int>[1, 2, 3]);
    final b = bytes(<int>[1, 2, 3]);
    await cubit.submit(secret: a, repeat: b, action: DuressAction.add);
    expect(cubit.state, isA<DuressDone>());
    expect(repository.adds, <List<int>>[
      <int>[1, 2, 3],
    ]);
    expect(zeroed(a) && zeroed(b), isTrue);
  });

  test('a refused add is the one failure', () async {
    repository.accept = false;
    await cubit.submit(
      secret: bytes(<int>[1]),
      repeat: bytes(<int>[1]),
      action: DuressAction.add,
    );
    expect(cubit.state, isA<DuressFailure>());
  });

  test('two entries that differ fail at once and reach nothing', () async {
    final a = bytes(<int>[1, 2, 3]);
    final b = bytes(<int>[1, 2, 4]);
    await cubit.submit(secret: a, repeat: b, action: DuressAction.add);
    expect(cubit.state, isA<DuressFailure>());
    expect(repository.adds, isEmpty);
    expect(zeroed(a) && zeroed(b), isTrue);

    await cubit.submit(
      secret: bytes(<int>[1, 2, 3]),
      repeat: bytes(<int>[1, 2, 4]),
      action: DuressAction.remove,
    );
    expect(
      repository.removes,
      isEmpty,
      reason: 'a mistyped removal must not look like a removal',
    );
  });

  test('an empty secret is refused — an empty tap on Screen 1 must never '
      'burn', () async {
    await cubit.submit(
      secret: Uint8List(0),
      repeat: Uint8List(0),
      action: DuressAction.add,
    );
    expect(cubit.state, isA<DuressFailure>());
    expect(repository.adds, isEmpty);
  });

  test('U+0000 is refused like an empty secret — it is the empty field\'s '
      'own bytes on Screen 1', () async {
    await cubit.submit(
      secret: bytes(<int>[0]),
      repeat: bytes(<int>[0]),
      action: DuressAction.add,
    );
    expect(cubit.state, isA<DuressFailure>());
    expect(repository.adds, isEmpty);
  });

  test('a removal is Done whatever happened below, a throw included', () async {
    await cubit.submit(
      secret: bytes(<int>[5]),
      repeat: bytes(<int>[5]),
      action: DuressAction.remove,
    );
    expect(cubit.state, isA<DuressDone>());

    final again = DuressCubit(duress: repository..throws = true);
    addTearDown(again.close);
    await again.submit(
      secret: bytes(<int>[5]),
      repeat: bytes(<int>[5]),
      action: DuressAction.remove,
    );
    expect(
      again.state,
      isA<DuressDone>(),
      reason: 'a removal that threw must look exactly like one that did not',
    );
  });

  test('an add that throws below is the one failure, not a spinner', () async {
    repository.throws = true;
    await cubit.submit(
      secret: bytes(<int>[5]),
      repeat: bytes(<int>[5]),
      action: DuressAction.add,
    );
    expect(cubit.state, isA<DuressFailure>());
  });

  test('a second press while working reaches the repository once', () async {
    final first = cubit.submit(
      secret: bytes(<int>[7]),
      repeat: bytes(<int>[7]),
      action: DuressAction.add,
    );
    final second = bytes(<int>[8]);
    final secondRepeat = bytes(<int>[8]);
    final other = cubit.submit(
      secret: second,
      repeat: secondRepeat,
      action: DuressAction.add,
    );
    await Future.wait(<Future<void>>[first, other]);
    expect(repository.adds, hasLength(1));
    expect(
      zeroed(second) && zeroed(secondRepeat),
      isTrue,
      reason: 'the refused attempt is zeroed too',
    );
  });

  test('close zeroes the entries at once, not when the call below finishes '
      '', () async {
    repository.hold = Completer<void>();
    final a = bytes(<int>[65, 66, 67]);
    final b = bytes(<int>[65, 66, 67]);
    final pending = cubit.submit(
      secret: a,
      repeat: b,
      action: DuressAction.add,
    );
    await cubit.close();
    expect(
      zeroed(a) && zeroed(b),
      isTrue,
      reason: 'the envelope is still running; close must not wait on it',
    );
    expect(
      repository.adds.single,
      <int>[65, 66, 67],
      reason: 'the repository had its own copy before close ran',
    );
    repository.hold!.complete();
    await pending;
  });

  test('typing after a failure returns to Idle', () async {
    repository.accept = false;
    await cubit.submit(
      secret: bytes(<int>[1]),
      repeat: bytes(<int>[1]),
      action: DuressAction.add,
    );
    cubit.reset();
    expect(cubit.state, isA<DuressIdle>());
  });
}
