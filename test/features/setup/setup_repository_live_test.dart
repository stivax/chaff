/// The real `SetupRepositoryImpl`, over a real container it builds itself.
@Timeout(Duration(minutes: 3))
@TestOn('vm')
library;

import 'dart:io';
import 'dart:math';

import 'package:chaff/core/container/block_codec.dart';
import 'package:chaff/core/container/container_file.dart';
import 'package:chaff/core/container/container_initialiser.dart';
import 'package:chaff/core/container/container_location.dart';
import 'package:chaff/core/container/destruction_state.dart';
import 'package:chaff/core/container/fill_estimator.dart';
import 'package:chaff/core/container/geometry.dart'
    show blockBytes, containerSizes;
import 'package:chaff/core/container/occupancy_store.dart';
import 'package:chaff/core/container/setup_settings.dart';
import 'package:chaff/core/crypto/libsodium_bindings.dart';
import 'package:chaff/core/crypto/primitives.dart';
import 'package:chaff/core/failure.dart';
import 'package:chaff/core/keys/platform_limits.dart';
import 'package:chaff/core/keys/secure_key.dart';
import 'package:chaff/core/keys/secure_key_allocator.dart';
import 'package:chaff/core/keys/sodium_memory.dart';
import 'package:chaff/core/platform/file_times.dart';
import 'package:chaff/features/setup/data/repositories/setup_repository_impl.dart';
import 'package:chaff/features/setup/domain/repositories/setup_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fpdart/fpdart.dart';

import '../../support/live_repository.dart';

/// The container this file installs: 64 blocks, for the reason in the header.
const int _fixtureBlocks = 64;
const int _fixtureBytes = _fixtureBlocks * blockBytes;

/// A Keystore that throws where the real one would be unavailable.
class _ThrowingKeystore extends StubKeystore {
  _ThrowingKeystore(super.allocator);

  @override
  Future<SecureKey> occupancyKey({required CryptoPrimitives crypto}) async {
    throw StateError('the Keystore is unavailable');
  }
}

/// A counter file that will neither be rewritten nor deleted.
class _StuckAttempts extends DestructionStateStore {
  _StuckAttempts({required super.location});

  bool stuck = false;

  @override
  bool save(DestructionState state) => !stuck && super.save(state);

  @override
  void delete() {
    if (!stuck) super.delete();
  }
}

/// The initialiser, stood in for only so an ordering becomes observable.
class _ObservingInitialiser extends ContainerInitialiser {
  _ObservingInitialiser({
    required super.codec,
    required super.allocator,
    required super.store,
    required super.fileTimes,
    required this.settings,
  });

  final SetupSettingsStore settings;

  /// What the settings file said at the moment the fill was asked to start.
  SetupSettings? sawOnDisk;
  int calls = 0;

  @override
  Future<ContainerFile?> initialise({
    required File target,
    required int sizeBytes,
    required Future<SecureKey> Function() occupancyKey,
    Random? subsetRandom,
    void Function(int blocksDone)? onFillProgress,
  }) async {
    calls++;
    sawOnDisk = settings.load();
    return null;
  }
}

/// Everything `main()` builds around the repository, over a temporary
/// directory.
class _Harness {
  _Harness._({
    required this.crypto,
    required this.allocator,
    required this.codec,
    required this.keystore,
    required this.location,
    required this.directory,
    required this.repository,
  });

  final CryptoPrimitives crypto;
  final SecureKeyAllocator allocator;
  final BlockCodec codec;
  final StubKeystore keystore;
  final ContainerLocation location;
  final Directory directory;
  final SetupRepository repository;

  /// Wired exactly as `registerCore()` and `registerSetup()` wire it — the same
  /// constructor arguments, resolved by hand instead of by `get_it`.
  static _Harness create({
    StubKeystore Function(SecureKeyAllocator)? keystore,
    DestructionStateStore Function(ContainerLocation)? attempts,
  }) {
    final sodium = LibsodiumBindings.open();
    final crypto = CryptoPrimitives(sodium);
    final allocator = SecureKeyAllocator(
      memory: SodiumMemory(sodium),
      limits: PlatformLimits.read(),
    );
    final codec = BlockCodec(crypto: crypto);
    final directory = Directory.systemTemp.createTempSync('chaff_setup_live');
    final location = ContainerLocation(internalDir: directory.path);
    final store = (keystore ?? StubKeystore.new)(allocator);

    return _Harness._(
      crypto: crypto,
      allocator: allocator,
      codec: codec,
      keystore: store,
      location: location,
      directory: directory,
      repository: SetupRepositoryImpl(
        initialiser: ContainerInitialiser(
          codec: codec,
          allocator: allocator,
          store: OccupancyStore(codec: codec),
          fileTimes: FileTimes(),
        ),
        estimator: FillEstimator(codec: codec, allocator: allocator),
        settings: SetupSettingsStore(location: location),
        location: location,
        attempts:
            attempts?.call(location) ??
            DestructionStateStore(location: location),
        keystore: store,
        crypto: crypto,
      ),
    );
  }

  SetupSettings get storedSettings =>
      SetupSettingsStore(location: location).load();

  void dispose() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
    allocator.disposeAll();
  }
}

void main() {
  late _Harness harness;

  setUp(() => harness = _Harness.create());
  tearDown(() => harness.dispose());

  test('install builds a container the session can then create a space in '
      '', () async {
    final installed = await harness.repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: false,
      longPress: LongPressMode.standard,
      quickExit: QuickExitMode.chord,
    );

    expect(installed.isRight(), isTrue);
    expect(File(harness.location.containerPath).existsSync(), isTrue);
    expect(
      File(harness.location.containerPath).lengthSync(),
      _fixtureBytes,
      reason: 'the whole container is allocated at creation',
    );
    expect(
      File(harness.location.tempPath).existsSync(),
      isFalse,
      reason:
          'the scratch file is renamed onto the container, so one left '
          'behind is a second file an observer of the filesystem can see',
    );

    // The session the user runs opens it, creates a space, and finds that
    // space again after a close — through the real `SpaceRepositoryImpl`,
    // over the occupancy key this same Keystore issued to the installer.
    final live = LiveRepositoryFixture.adopt(
      crypto: harness.crypto,
      allocator: harness.allocator,
      codec: harness.codec,
      keystore: harness.keystore,
      containerFile: File(harness.location.containerPath),
      directory: harness.directory,
    );

    final creating = live.repository();
    expect((await creating.create('встановлення'.codeUnits)).isRight(), isTrue);
    await creating.closeSpace();

    final reopening = live.repository();
    addTearDown(reopening.closeSpace);
    expect(
      (await reopening.open('встановлення'.codeUnits)).isRight(),
      isTrue,
      reason:
          'a container the installer built and the session cannot open is '
          'exactly the failure no user ever reports',
    );
  });

  test('the occupancy key is fetched late and freed by the operation', () async {
    expect(
      harness.keystore.issued,
      isEmpty,
      reason:
          'nothing on `setup/injection.dart` holds a key: the repository asks '
          'the Keystore at the moment the initialiser wants it',
    );

    final installed = await harness.repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: false,
      longPress: LongPressMode.standard,
      quickExit: QuickExitMode.chord,
    );
    expect(installed.isRight(), isTrue);

    expect(
      harness.keystore.issued.length,
      1,
      reason: 'one fetch for the whole installation',
    );
    expect(
      harness.keystore.issued.single.isDisposed,
      isTrue,
      reason:
          'fetch-use-dispose is the initialiser contract; a key still '
          'live here is a key live for the rest of the process',
    );
    // A disposal assertion alone is green on that defect.
  });

  test('the choices land before the fill starts', () async {
    // `install` saves the settings first and says why in a comment.
    final settings = SetupSettingsStore(location: harness.location);
    final observer = _ObservingInitialiser(
      codec: harness.codec,
      allocator: harness.allocator,
      store: OccupancyStore(codec: harness.codec),
      fileTimes: FileTimes(),
      settings: settings,
    );
    final repository = SetupRepositoryImpl(
      initialiser: observer,
      estimator: FillEstimator(
        codec: harness.codec,
        allocator: harness.allocator,
      ),
      settings: settings,
      location: harness.location,
      attempts: DestructionStateStore(location: harness.location),
      keystore: harness.keystore,
      crypto: harness.crypto,
    );

    expect(
      File(harness.location.settingsFile).existsSync(),
      isFalse,
      reason: 'the premise: nothing has been chosen yet on this installation',
    );

    final outcome = await repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: true,
      longPress: LongPressMode.longer,
      quickExit: QuickExitMode.single,
    );

    expect(observer.calls, 1, reason: 'the fill was reached at all');
    expect(
      observer.sawOnDisk,
      const SetupSettings(
        destructionArmed: true,
        longPress: LongPressMode.longer,
        quickExit: QuickExitMode.single,
      ),
      reason:
          'all three differ from the defaults, so this cannot pass on a file '
          'the fill started without the choice',
    );
    expect(
      outcome,
      const Left<Failure, Unit>(failure),
      reason:
          'and this stand-in refuses, which is one more cause, shown as nothing',
    );
  });

  group('nothing an earlier container left reaches the new one', () {
    const marked = DestructionState(failures: 0, destroying: true);

    Future<bool> install(_Harness on) async => (await on.repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: true,
      longPress: LongPressMode.standard,
      quickExit: QuickExitMode.chord,
    )).isRight();

    test(
      'a leftover marker or count is gone before the container exists',
      () async {
        for (final left in [
          marked,
          const DestructionState(failures: 9, destroying: false),
        ]) {
          final fresh = _Harness.create();
          addTearDown(fresh.dispose);
          final attempts = DestructionStateStore(location: fresh.location);
          expect(attempts.save(left), isTrue, reason: 'the premise');

          expect(await install(fresh), isTrue);
          expect(attempts.load(), const DestructionState.clean());
        }
      },
    );

    test(
      'a marker that will not go stops setup, and a retry succeeds',
      () async {
        late _StuckAttempts attempts;
        final stuck = _Harness.create(
          attempts: (location) => attempts = _StuckAttempts(location: location),
        );
        addTearDown(stuck.dispose);
        attempts
          ..save(marked)
          ..stuck = true;

        expect(await install(stuck), isFalse);
        expect(
          stuck.location.hasContainer(),
          isFalse,
          reason:
              'the next launch would have read the marker as owed by this '
              'container, and destroyed it with everything saved in it',
        );
        expect(File(stuck.location.settingsFile).existsSync(), isFalse);

        attempts.stuck = false;
        expect(await install(stuck), isTrue);
        expect(attempts.load(), const DestructionState.clean());
      },
    );

    test('a file that cannot be read is not taken for a clean one', () async {
      late _StuckAttempts attempts;
      final unreadable = _Harness.create(
        attempts: (location) => attempts = _StuckAttempts(location: location),
      );
      addTearDown(unreadable.dispose);
      File(unreadable.location.attemptsFile).writeAsBytesSync(<int>[1]);
      attempts.stuck = true;
      expect(
        attempts.load(),
        const DestructionState.clean(),
        reason: 'the premise: `load` guesses clean',
      );

      expect(await install(unreadable), isFalse);
    });

    test('a container that cannot be examined is not a free place', () async {
      final path = harness.location.containerPath;
      Link(path).createSync(path);
      expect(harness.location.hasContainer(), isFalse, reason: 'the premise');
      final attempts = DestructionStateStore(location: harness.location);
      const three = DestructionState(failures: 3, destroying: false);
      attempts.save(three);

      expect(await install(harness), isFalse);
      expect(attempts.load(), three);
      expect(File(harness.location.settingsFile).existsSync(), isFalse);
    });

    test(
      'a refused second setup leaves a live container\'s count alone',
      () async {
        expect(await install(harness), isTrue);
        final attempts = DestructionStateStore(location: harness.location);
        const three = DestructionState(failures: 3, destroying: false);
        attempts.save(three);

        expect(await install(harness), isFalse);
        expect(attempts.load(), three);
      },
    );
  });

  test('every cause leaves as the one Failure', () async {
    // Two causes that start in different places — the target already existing,
    // and the Keystore being unavailable — and above this class they are one
    // value. `Failure` has no field to tell them apart and this asserts that
    // the repository adds none.
    final built = await harness.repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: false,
      longPress: LongPressMode.standard,
      quickExit: QuickExitMode.chord,
    );
    expect(built.isRight(), isTrue);

    final refused = await harness.repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: false,
      longPress: LongPressMode.standard,
      quickExit: QuickExitMode.chord,
    );

    final throwing = _Harness.create(keystore: _ThrowingKeystore.new);
    addTearDown(throwing.dispose);
    final threw = await throwing.repository.install(
      sizeBytes: _fixtureBytes,
      armDestruction: false,
      longPress: LongPressMode.standard,
      quickExit: QuickExitMode.chord,
    );

    expect(refused.isLeft(), isTrue);
    expect(threw.isLeft(), isTrue);
    expect(
      refused,
      threw,
      reason:
          'a refused initialiser and an unavailable Keystore are the same '
          'outcome, and the type makes a second one unrepresentable',
    );
    expect(
      File(throwing.location.containerPath).existsSync(),
      isFalse,
      reason: 'a failed install leaves no container behind',
    );
    expect(
      File(throwing.location.tempPath).existsSync(),
      isFalse,
      reason: 'nor its scratch file',
    );
  });

  group('estimates', () {
    test('answers every size offered, and cleans up after its probe', () async {
      final answers = await harness.repository.estimates();

      expect(answers.keys, containerSizes);
      for (final size in containerSizes) {
        expect(
          answers[size],
          isNotNull,
          reason: 'a real probe ran, so every size extrapolates',
        );
      }
      // Larger container, longer fill — the probe measures per block and the
      // sizes are ordered, so the answers must be too.
      for (var i = 1; i < containerSizes.length; i++) {
        expect(
          answers[containerSizes[i]]!,
          greaterThan(answers[containerSizes[i - 1]]!),
        );
      }
      expect(
        File(harness.location.probePath).existsSync(),
        isFalse,
        reason: 'a probe that skipped its cleanup leaves a file per install',
      );
      expect(
        File('${harness.location.probePath}.tmp').existsSync(),
        isFalse,
        reason: 'including the scratch it actually writes',
      );
    });

    test('cannot fail upward: a null per size is the whole vocabulary', () async {
      // The degradation the repository's own header describes. A probe that
      // cannot write has no number to give, and `estimates` still has to answer
      // — the setup screen offers the four sizes either way, without a time.
      final unwritable = _Harness.create();
      addTearDown(unwritable.dispose);
      final nowhere = ContainerLocation(
        internalDir: '${unwritable.directory.path}/absent/deeper',
      );
      final repository = SetupRepositoryImpl(
        initialiser: ContainerInitialiser(
          codec: unwritable.codec,
          allocator: unwritable.allocator,
          store: OccupancyStore(codec: unwritable.codec),
          fileTimes: FileTimes(),
        ),
        estimator: FillEstimator(
          codec: unwritable.codec,
          allocator: unwritable.allocator,
        ),
        settings: SetupSettingsStore(location: nowhere),
        attempts: DestructionStateStore(location: nowhere),
        location: nowhere,
        keystore: unwritable.keystore,
        crypto: unwritable.crypto,
      );

      final answers = await repository.estimates();
      expect(answers.keys, containerSizes);
      expect(
        answers.values.every((value) => value == null),
        isTrue,
        reason:
            'no throw, no partial map, and nothing that names the cause '
            'of it',
      );
    });
  });
}
