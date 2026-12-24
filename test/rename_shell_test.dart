/// The record list → the rename screen → the record list, through the real
/// shell.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:chaff/app.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/session/close_space_usecase.dart';
import 'package:chaff/core/session/create_space_usecase.dart';
import 'package:chaff/core/session/open_space_usecase.dart';
import 'package:chaff/core/session/record_ref.dart';
import 'package:chaff/core/session/space_repository.dart';
import 'package:chaff/core/session/space_session_handle.dart';
import 'package:chaff/features/rename/domain/entities/rename_target.dart';
import 'package:chaff/features/rename/domain/repositories/rename_repository.dart';
import 'package:chaff/features/rename/presentation/cubit/rename_cubit.dart';
import 'package:chaff/features/rename/presentation/cubit/rename_state.dart';
import 'package:chaff/features/rename/presentation/pages/rename_page.dart';
import 'package:chaff/features/space/domain/entities/space_record.dart';
import 'package:chaff/features/space/domain/repositories/record_repository.dart';
import 'package:chaff/features/space/presentation/cubit/space_cubit.dart';
import 'package:chaff/features/space/presentation/pages/space_page.dart';
import 'package:chaff/features/unlock/presentation/cubit/unlock_cubit.dart';
import 'package:chaff/features/unlock/presentation/pages/unlock_page.dart';
import 'package:chaff/l10n/app_localizations_en.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';
import 'package:get_it/get_it.dart';

final RecordRef _theRecord = RecordRef(Uint8List.fromList('rec'.codeUnits));

/// One record, whose name is whatever the rename repository last wrote — which
/// is how the record list behaves: it renders the session's own buffer.
class _Records implements RecordRepository {
  @override
  bool captureAllowed(RecordKind kind) => true;

  _Records(this._names, this._loads);

  final _Names _names;
  final List<int> _loads;

  @override
  Future<Either<Failure, List<SpaceRecord>>> records() async {
    _loads.add(1);
    return Right(<SpaceRecord>[
      SpaceRecord(
        ref: _theRecord,
        kind: RecordKind.photo,
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
        preview: '',
        name: _names.name,
      ),
    ]);
  }
}

class _Names implements RenameRepository {
  String name = '';

  @override
  int get maximumNameBytes => 64;

  @override
  Future<Either<Failure, RenameTarget>> read(RecordRef ref) async =>
      Right(RenameTarget(kind: RenameKind.photo, name: name));

  @override
  Future<Either<Failure, void>> rename({
    required RecordRef ref,
    required String name,
  }) async {
    this.name = name;
    return const Right(null);
  }
}

class _Repository implements SpaceRepository {
  int closed = 0;

  @override
  Future<Either<Failure, SpaceSessionHandle>> open(List<int> secret) async =>
      Right(SpaceSessionHandle());

  @override
  Future<Either<Failure, SpaceSessionHandle>> create(
    List<int> secret, {
    SpaceClass spaceClass = SpaceClass.ordinary,
  }) async => Right(SpaceSessionHandle());

  @override
  Future<void> closeSpace({bool commit = true}) async => closed++;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Repository repository;
  late _Names names;
  late List<int> loads;
  late GetIt locator;

  setUp(() {
    repository = _Repository();
    names = _Names();
    loads = <int>[];
    locator = GetIt.asNewInstance();
    locator.registerFactory<UnlockCubit>(
      () => UnlockCubit(
        openSpace: OpenSpaceUseCase(repository),
        createSpace: CreateSpaceUseCase(repository),
        closeSpace: CloseSpaceUseCase(repository),
      ),
    );
    locator.registerFactory<SpaceCubit>(
      () => SpaceCubit(
        records: _Records(names, loads),
        closeSpace: CloseSpaceUseCase(repository),
      ),
    );
    locator.registerFactory<RenameCubit>(() => RenameCubit(names: names));
  });

  Future<void> pumpIntoSpace(WidgetTester tester) async {
    await tester.pumpWidget(ChaffApp(locator: locator, hasContainer: true));
    await tester.pump();
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a long press opens Screen 9, and confirming returns with the '
      'new label', (tester) async {
    await pumpIntoSpace(tester);
    expect(find.byType(SpacePage), findsOneWidget);
    expect(find.text(L10nEn().recordPhotoLabel), findsOneWidget);

    await tester.longPress(find.byKey(const Key('record_0')));
    await tester.pumpAndSettle();
    expect(
      find.byType(RenamePage),
      findsOneWidget,
      reason: 'the long press did not reach Screen 9 through the real shell',
    );
    expect(find.byType(SpacePage), findsNothing);

    await tester.enterText(
      find.byKey(const Key('rename_field')),
      'схема блокпоста',
    );
    await tester.tap(find.byKey(const Key('rename_confirm')));
    await tester.pumpAndSettle();

    expect(find.byType(SpacePage), findsOneWidget);
    expect(
      find.text('схема блокпоста'),
      findsOneWidget,
      reason:
          'the list was not re-read after the rename, so the row shows the '
          'label the session no longer has — the user would name it again',
    );
    expect(find.text(L10nEn().recordPhotoLabel), findsNothing);
  });

  testWidgets('the back gesture returns to Screen 2 with nothing written', (
    tester,
  ) async {
    await pumpIntoSpace(tester);
    await tester.longPress(find.byKey(const Key('record_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('rename_field')), 'недописана');

    // The real back gesture, dispatched as the platform dispatches it — not a
    // call on the Cubit. If the page's `PopScope` ever stops intercepting, this
    // pop leaves the application instead and the record list never appears.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byType(SpacePage), findsOneWidget);
    expect(names.name, '', reason: 'a name nobody confirmed is not a name');
    expect(find.text(L10nEn().recordPhotoLabel), findsOneWidget);
  });

  testWidgets('a pause on Screen 9 lands on Screen 1, and coming back does '
      'not reopen it', (tester) async {
    await pumpIntoSpace(tester);
    await tester.longPress(find.byKey(const Key('record_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('rename_field')), 'недописана');

    // The edges the platform actually walks on the way down — `inactive` is the
    // one the shell tears down on, and `hidden`/`paused` follow it.
    for (final state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();

    expect(
      find.byType(UnlockPage),
      findsOneWidget,
      reason:
          'the naming screen survived the teardown with a typed name still '
          'on it — the exact failure a dialog would produce',
    );
    expect(find.byType(RenamePage), findsNothing);
    expect(repository.closed, greaterThanOrEqualTo(1));
    expect(names.name, '');

    // Re-entering the space must land on the record list. If `_renaming` were
    // not cleared, the reference would outlive the space that could read it.
    for (final state in <AppLifecycleState>[
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    final unlock = tester.element(find.byType(UnlockPage));
    await unlock.read<UnlockCubit>().submit(
      secret: Uint8List(8),
      intent: UnlockIntent.open,
    );
    await tester.pumpAndSettle();
    expect(find.byType(SpacePage), findsOneWidget);
    expect(find.byType(RenamePage), findsNothing);
  });

  testWidgets('the shell hands the row the install-time deadline', (
    tester,
  ) async {
    // Read off the built widget against the choice on disk, because the page's
    // own default is `kLongPressTimeout`.
    final dir = Directory.systemTemp.createTempSync('chaff_rename_shell');
    addTearDown(() => dir.deleteSync(recursive: true));
    final location = ContainerLocation(internalDir: dir.path);
    // `version, armed, longPress, quickExit` — the longer press, chosen at
    // install for gloves or a trembling hand.
    File(location.settingsFile).writeAsBytesSync(
      Uint8List.fromList(<int>[1, 0, LongPressMode.longer.index, 0]),
    );
    locator.registerSingleton<SetupSettingsStore>(
      SetupSettingsStore(location: location),
    );

    await pumpIntoSpace(tester);
    final page = tester.widget<SpacePage>(find.byType(SpacePage));
    expect(page.longPressDeadline, longPressLongerDeadline);
  });

  testWidgets('a pause with no frame after it clears the half-typed name and '
      'closes Screen 9\'s Cubit at once', (tester) async {
    await pumpIntoSpace(tester);
    await tester.longPress(find.byKey(const Key('record_0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('rename_field')), 'недописана');
    final field = tester.widget<TextField>(
      find.byKey(const Key('rename_field')),
    );
    final cubit = tester.element(find.byType(RenamePage)).read<RenameCubit>();
    expect(field.controller!.text, 'недописана', reason: 'the premise');

    // The edges a power button walks, with no pump between them or after — a
    // device whose frames stopped at `hidden` draws none.
    for (final state in <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    addTearDown(() {
      for (final state in <AppLifecycleState>[
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    });

    expect(
      field.controller!.text,
      isEmpty,
      reason:
          'the clear lived in dispose(), which runs on a frame the pause '
          'does not draw',
    );
    expect(cubit.isClosed, isTrue);
    expect(cubit.state, isA<RenameLoading>());
    expect(names.name, '', reason: 'a pause still writes no name');
  });
}
