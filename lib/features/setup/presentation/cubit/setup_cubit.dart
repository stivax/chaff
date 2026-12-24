/// The setup screen's Cubit: estimate, choose, fill — one pass, no re-entry
/// past the point of no return except through [retry] after a failure.
library;

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/container/geometry.dart' show containerSizes;
import '../../../../core/container/setup_settings.dart';
import 'setup_state.dart';

class SetupCubit extends Cubit<SetupState> {
  SetupCubit({
    required Future<Map<int, Duration?>> Function() estimates,
    required Future<bool> Function({
      required int sizeBytes,
      required bool armDestruction,
      required LongPressMode longPress,
      required QuickExitMode quickExit,
    })
    install,
  }) : _estimates = estimates,
       _install = install,
       super(const SetupEstimating());

  final Future<Map<int, Duration?>> Function() _estimates;
  final Future<bool> Function({
    required int sizeBytes,
    required bool armDestruction,
    required LongPressMode longPress,
    required QuickExitMode quickExit,
  })
  _install;

  void begin() async {
    if (state is! SetupEstimating) return;
    try {
      final figures = await _estimates();
      if (isClosed) return;
      emit(
        SetupChoices(
          step: 1,
          estimates: figures,
          sizeBytes: containerSizes.first,
          armDestruction: false,
          longPress: LongPressMode.standard,
          quickExit: QuickExitMode.chord,
        ),
      );
    } catch (_) {
      // Even estimation refuses to become a second outcome: the choices arrive
      // with all-null figures instead's degradation.
      if (isClosed) return;
      emit(
        SetupChoices(
          step: 1,
          estimates: <int, Duration?>{},
          sizeBytes: containerSizes.first,
          armDestruction: false,
          longPress: LongPressMode.standard,
          quickExit: QuickExitMode.chord,
        ),
      );
    }
  }

  void selectSize(int sizeBytes) =>
      _emitChoice((c) => c.copyWith(sizeBytes: sizeBytes));

  void setArmDestruction(bool armed) =>
      _emitChoice((c) => c.copyWith(armDestruction: armed));

  void setLongPress(LongPressMode mode) =>
      _emitChoice((c) => c.copyWith(longPress: mode));

  void setQuickExit(QuickExitMode mode) =>
      _emitChoice((c) => c.copyWith(quickExit: mode));

  /// Forward through steps 1–2; step 3's forward control is the point of no
  /// return and goes straight to the fill.
  void next() {
    final current = state;
    if (current is SetupChoices && current.step < 3) {
      emit(current.copyWith(step: current.step + 1));
    }
  }

  void back() {
    final current = state;
    if (current is SetupChoices && current.step > 1) {
      emit(current.copyWith(step: current.step - 1));
    }
  }

  /// From here the only exits are done or failed.
  Future<void> install() async {
    // One fill at a time.
    if (_filling) return;
    final chosen = state is SetupChoices ? state as SetupChoices : _chosen;
    if (chosen == null) return;
    _chosen = chosen;
    _filling = true;
    emit(const SetupFilling());
    bool ok;
    try {
      ok = await _install(
        sizeBytes: chosen.sizeBytes,
        armDestruction: chosen.armDestruction,
        longPress: chosen.longPress,
        quickExit: chosen.quickExit,
      );
    } catch (_) {
      // Not redundant with the repository's own envelope — the same argument
      // [UnlockCubit.submit] records verbatim: uniform failure that exists only
      // because the layer below catches everything is the "remember not to show
      // it" version of the rule.
      ok = false;
    } finally {
      // Cleared however this ended, so [retry] is reachable after a refusal.
      _filling = false;
    }
    // The shell can have closed this Cubit from a backgrounding that landed
    // mid-fill; a dead Cubit emits nothing and holds nothing to zero.
    if (isClosed) return;
    emit(ok ? const SetupDone() : const SetupFailed());
  }

  /// Whether a fill is in flight. Not part of the state: it guards re-entry,
  /// and the screen already renders from `SetupFilling`.
  bool _filling = false;

  /// Re-enters the fill on the same selections. Safe because an interrupted
  /// initialisation leaves only a scratch file behind, which the next run
  /// deletes first.
  Future<void> retry() => install();

  /// What step 3 committed to, kept across a `SetupFailed` so [retry] has
  /// something to re-run. Sizes and enum modes only — never a key.
  SetupChoices? _chosen;

  SetupChoices? _choices() {
    final current = state;
    return current is SetupChoices ? current : null;
  }

  void _emitChoice(SetupChoices Function(SetupChoices) change) {
    final current = _choices();
    if (current != null) emit(change(current));
  }
}
