/// A refused initialiser, an unavailable Keystore mid-derivation, a full disk,
/// a probe that threw.
library;

import 'package:fpdart/fpdart.dart';

import '../../../../core/container/container_initialiser.dart';
import '../../../../core/container/container_location.dart';
import '../../../../core/container/destruction_state.dart';
import '../../../../core/container/fill_estimator.dart';
import '../../../../core/container/geometry.dart' show containerSizes;
import '../../../../core/container/setup_settings.dart';
import '../../../../core/crypto/primitives.dart';
import '../../../../core/failure.dart';
import '../../../../core/keys/secure_key.dart';
import '../../../../core/platform/keystore.dart';
import '../../domain/repositories/setup_repository.dart';

class SetupRepositoryImpl implements SetupRepository {
  SetupRepositoryImpl({
    required ContainerInitialiser initialiser,
    required FillEstimator estimator,
    required SetupSettingsStore settings,
    required ContainerLocation location,
    required DestructionStateStore attempts,
    required Keystore keystore,
    required CryptoPrimitives crypto,
  }) : _initialiser = initialiser,
       _estimator = estimator,
       _settings = settings,
       _location = location,
       _attempts = attempts,
       _keystore = keystore,
       _crypto = crypto;

  final ContainerInitialiser _initialiser;
  final FillEstimator _estimator;
  final SetupSettingsStore _settings;
  final ContainerLocation _location;
  final DestructionStateStore _attempts;
  final Keystore _keystore;
  final CryptoPrimitives _crypto;

  /// Fetched late inside the initialiser; disposed there.
  Future<SecureKey> _occupancyKey() => _keystore.occupancyKey(crypto: _crypto);

  @override
  Future<Map<int, Duration?>> estimates() async {
    final perBlock = await _estimator.measurePerBlock(
      probePath: _location.probePath,
    );
    return <int, Duration?>{
      for (final size in containerSizes)
        size: FillEstimator.extrapolate(perBlock, size),
    };
  }

  @override
  Future<Either<Failure, Unit>> install({
    required int sizeBytes,
    required bool armDestruction,
    required LongPressMode longPress,
    required QuickExitMode quickExit,
  }) async {
    try {
      // Nothing an earlier container left may outlive it.
      if (!_location.containerIsAbsent() || !_attempts.clearForNewContainer()) {
        return const Left(failure);
      }

      // Settings land before the fill starts, on purpose: a fill is minutes
      // long and interruptible, and re-running it overwrites nothing of the
      // choices.
      _settings.save(
        SetupSettings(
          destructionArmed: armDestruction,
          longPress: longPress,
          quickExit: quickExit,
        ),
      );

      // Any refusal below is null; anything else throws into the same envelope.
      // One failure either way.
      final opened = await _initialiser.initialise(
        target: _location.containerFile,
        sizeBytes: sizeBytes,
        occupancyKey: _occupancyKey,
      );
      return opened == null ? const Left(failure) : const Right(unit);
    } catch (_) {
      return const Left(failure);
    }
  }
}
