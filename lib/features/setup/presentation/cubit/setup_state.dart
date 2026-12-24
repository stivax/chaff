/// The setup screen's five states — and there is no sixth, because a sixth
/// would be a cause.
library;

import 'package:flutter/foundation.dart';

import '../../../../core/container/setup_settings.dart';

sealed class SetupState {
  const SetupState();
}

/// The one probe running at the top of setup.
class SetupEstimating extends SetupState {
  const SetupEstimating();
}

class SetupChoices extends SetupState {
  const SetupChoices({
    required this.step,
    required this.estimates,
    required this.sizeBytes,
    required this.armDestruction,
    required this.longPress,
    required this.quickExit,
  });

  /// 1..4 — sizes, destruction, long press, quick exit.
  final int step;
  final Map<int, Duration?> estimates;

  final int sizeBytes;
  final bool armDestruction;
  final LongPressMode longPress;
  final QuickExitMode quickExit;

  SetupChoices copyWith({
    int? step,
    int? sizeBytes,
    bool? armDestruction,
    LongPressMode? longPress,
    QuickExitMode? quickExit,
  }) => SetupChoices(
    step: step ?? this.step,
    estimates: estimates,
    sizeBytes: sizeBytes ?? this.sizeBytes,
    armDestruction: armDestruction ?? this.armDestruction,
    longPress: longPress ?? this.longPress,
    quickExit: quickExit ?? this.quickExit,
  );

  @override
  bool operator ==(Object other) =>
      other is SetupChoices &&
      other.step == step &&
      mapEquals(other.estimates, estimates) &&
      other.sizeBytes == sizeBytes &&
      other.armDestruction == armDestruction &&
      other.longPress == longPress &&
      other.quickExit == quickExit;

  @override
  int get hashCode => Object.hash(step, estimates, sizeBytes);
}

/// The fill. Non-skippable by construction: nothing in this state reads any
/// input.
class SetupFilling extends SetupState {
  const SetupFilling();
}

class SetupDone extends SetupState {
  const SetupDone();
}

/// One fixed message, one retry control. That is everything there is.
class SetupFailed extends SetupState {
  const SetupFailed();
}
