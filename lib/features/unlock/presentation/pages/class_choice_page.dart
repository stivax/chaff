/// The class choice after a long press.
library;

import 'dart:async';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/space_repository.dart' show SpaceClass;
import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/unlock_cubit.dart';

enum _Step { choose, warn, confirm }

class ClassChoicePage extends StatefulWidget {
  const ClassChoicePage({super.key});

  /// The platform's own bound on a double tap — two taps closer than this are
  /// one gesture to Flutter's recognisers, and to Android's
  /// `ViewConfiguration.getDoubleTapTimeout()` that it mirrors.
  static const Duration stepSettle = kDoubleTapTimeout;

  @override
  State<ClassChoicePage> createState() => _ClassChoicePageState();
}

class _ClassChoicePageState extends State<ClassChoicePage> {
  _Step _step = _Step.choose;

  /// Running while the step on screen is younger than
  /// [ClassChoicePage.stepSettle].
  Timer? _settling;

  SpaceClass _selected = SpaceClass.ordinary;

  /// [drawnFor] is the step the pressed control was built for.
  void _forward(_Step drawnFor) {
    if (drawnFor != _step) return;
    if (_settling?.isActive ?? false) return;
    final cubit = context.read<UnlockCubit>();
    switch (_step) {
      case _Step.choose when _selected == SpaceClass.ordinary:
        cubit.choose(SpaceClass.ordinary);
      case _Step.choose:
        _moveTo(_Step.warn);
      case _Step.warn:
        _moveTo(_Step.confirm);
      case _Step.confirm:
        cubit.choose(SpaceClass.burn);
    }
  }

  void _moveTo(_Step next) {
    _settling?.cancel();
    _settling = Timer(ClassChoicePage.stepSettle, () {});
    setState(() => _step = next);
  }

  @override
  void dispose() {
    _settling?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    final drawn = _step;
    return PopScope(
      // The back gesture leaves with nothing created. Intercepted rather than
      // allowed, so the leaving goes through the Cubit, which zeroes the secret
      // — the same shape as the rename screen's.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        context.read<UnlockCubit>().cancelChoice();
      },
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(ChaffMetrics.gutter),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: SingleChildScrollView(
                    child: switch (_step) {
                      _Step.choose => _ChooseStep(
                        selected: _selected,
                        onSelect: (value) => setState(() => _selected = value),
                      ),
                      _Step.warn => const _WarnStep(),
                      _Step.confirm => const _ConfirmStep(),
                    },
                  ),
                ),
                const SizedBox(height: ChaffMetrics.rhythm),
                SizedBox(
                  height: ChaffMetrics.minTarget + 4,
                  child: OutlinedButton(
                    key: ValueKey<String>('class_forward_${_step.name}'),
                    // `drawn`, a local captured at build — not `_step`, which a
                    // closure would read at tap time and so check nothing.
                    onPressed: () => _forward(drawn),
                    // The label is the button's own child, so it lands on the
                    // node that carries the tap.
                    child: Text(
                      _step == _Step.confirm
                          ? l10n.burnConfirm
                          : l10n.classProceed,
                      style: ChaffType.bodyStrong,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ChooseStep extends StatelessWidget {
  const _ChooseStep({required this.selected, required this.onSelect});

  final SpaceClass selected;
  final ValueChanged<SpaceClass> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _OptionRow(
          key: const Key('class_ordinary'),
          label: l10n.classOrdinary,
          selected: selected == SpaceClass.ordinary,
          onTap: () => onSelect(SpaceClass.ordinary),
        ),
        _OptionRow(
          key: const Key('class_burn'),
          label: l10n.classBurn,
          selected: selected == SpaceClass.burn,
          onTap: () => onSelect(SpaceClass.burn),
        ),
        const SizedBox(height: ChaffMetrics.rhythm),
        // One fixed line, the same words for everyone.
        Text(
          l10n.classIgnored,
          key: const Key('class_ignored'),
          style: ChaffType.caption,
        ),
      ],
    );
  }
}

class _WarnStep extends StatelessWidget {
  const _WarnStep();

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    final lines = <String>[
      l10n.burnWarningAll,
      l10n.burnWarningStorage,
      l10n.burnWarningSuspicion,
      l10n.burnWarningUninstall,
      l10n.burnWarningPermanent,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(l10n.burnWarningTitle, style: ChaffType.bodyStrong),
        for (var i = 0; i < lines.length; i++) ...<Widget>[
          const SizedBox(height: ChaffMetrics.rhythm),
          // Keyed per line, so a deleted honesty sentence is a missing key in a
          // test rather than an easy-to-miss reflow — the setup screen's
          // pattern.
          Text(
            lines[i],
            key: ValueKey<String>('burn_warning_$i'),
            style: ChaffType.caption,
          ),
        ],
      ],
    );
  }
}

class _ConfirmStep extends StatelessWidget {
  const _ConfirmStep();

  @override
  Widget build(BuildContext context) => Text(
    L10n.of(context)!.burnConfirmQuestion,
    key: const Key('burn_confirm_question'),
    style: ChaffType.bodyStrong,
  );
}

/// One selectable row — the setup screen's shape: ≥ 48 dp, selection is border
/// and amber glyph, never colour alone.
class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      button: true,
      container: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(
            minHeight: ChaffMetrics.minTarget + 8,
          ),
          margin: const EdgeInsets.symmetric(vertical: ChaffMetrics.base),
          padding: const EdgeInsets.symmetric(
            horizontal: ChaffMetrics.gutter,
            vertical: ChaffMetrics.rhythm,
          ),
          decoration: BoxDecoration(
            color: ChaffColors.field,
            border: Border.all(
              color: selected ? ChaffColors.edgeControl : ChaffColors.edgeRule,
              width: ChaffMetrics.hairline,
            ),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                // Excluded: the row's own label already says it, and a second
                // text node would read the word twice.
                child: ExcludeSemantics(
                  child: Text(label, style: ChaffType.body),
                ),
              ),
              const SizedBox(width: ChaffMetrics.rhythm),
              if (selected)
                ChaffIcon(
                  ChaffGlyph.confirm,
                  size: 20,
                  color: ChaffColors.amber,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
