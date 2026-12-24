/// The setup screen — the one-time setup: four reviewed choices, then an
/// unskippable fill.
library;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/container/geometry.dart' show containerSizes;
import '../../../../core/container/setup_settings.dart';
import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/setup_cubit.dart';
import '../cubit/setup_state.dart';

class SetupPage extends StatelessWidget {
  const SetupPage({required this.onDone, super.key});

  /// Where a successful fill goes. Injected so this page has no route table.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return Scaffold(
      body: SafeArea(
        child: BlocConsumer<SetupCubit, SetupState>(
          listener: (context, state) {
            if (state is SetupDone) onDone();
          },
          builder: (context, state) => switch (state) {
            // One indeterminate indicator.
            SetupEstimating() => const Center(
              child: SizedBox(
                key: Key('setup_estimating'),
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
            final SetupChoices choices => _ChoicesView(
              key: const Key('setup_choices'),
              choices: choices,
            ),
            SetupFilling() => Center(
              child: Column(
                key: const Key('setup_filling'),
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  const SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(height: ChaffMetrics.gutter),
                  Text(l10n.setupFilling, style: ChaffType.body),
                  const SizedBox(height: ChaffMetrics.rhythm),
                  SizedBox(
                    width: 280,
                    child: Text(
                      l10n.setupFillingHint,
                      style: ChaffType.caption,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
            SetupFailed() => Center(
              child: Column(
                key: const Key('setup_failed'),
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(l10n.setupFailed, style: ChaffType.failure),
                  const SizedBox(height: ChaffMetrics.gutter),
                  SizedBox(
                    width: 200,
                    height: ChaffMetrics.minTarget,
                    child: TextButton(
                      key: const Key('setup_retry'),
                      onPressed: () => context.read<SetupCubit>().retry(),
                      child: Text(l10n.setupRetry, style: ChaffType.body),
                    ),
                  ),
                ],
              ),
            ),
            // Rendered only between the fill finishing and `onDone` moving the
            // shell off this page: intentionally empty.
            SetupDone() => const SizedBox.shrink(),
          },
        ),
      ),
    );
  }
}

class _ChoicesView extends StatelessWidget {
  const _ChoicesView({required this.choices, super.key});

  final SetupChoices choices;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    final cubit = context.read<SetupCubit>();
    return Padding(
      padding: const EdgeInsets.all(ChaffMetrics.gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: SingleChildScrollView(
              child: switch (choices.step) {
                1 => _SizesStep(choices: choices),
                2 => _DestroyStep(choices: choices),
                // Step 4 asked which quick-exit gesture to use. The gesture is
                // withdrawn, so the question is gone with it: asking a user to
                // configure something that does nothing is the product rule
                // broken at the input.
                _ => _DurationStep(choices: choices),
              },
            ),
          ),
          SizedBox(height: ChaffMetrics.rhythm),
          Row(
            children: <Widget>[
              if (choices.step > 1)
                Expanded(
                  child: SizedBox(
                    height: ChaffMetrics.minTarget + 4,
                    key: const Key('setup_back'),
                    child: OutlinedButton(
                      onPressed: cubit.back,
                      child: Text(l10n.setupBack, style: ChaffType.body),
                    ),
                  ),
                ),
              if (choices.step > 1) const SizedBox(width: ChaffMetrics.gutter),
              Expanded(
                child: SizedBox(
                  height: ChaffMetrics.minTarget + 4,
                  child: OutlinedButton(
                    key: Key(choices.step == 3 ? 'setup_begin' : 'setup_next'),
                    // Step 4's forward control is the point of no return: one
                    // press starts the fill.
                    onPressed: () async {
                      if (choices.step == 3) {
                        await cubit.install();
                      } else {
                        cubit.next();
                      }
                    },
                    child: Text(
                      choices.step == 3 ? l10n.setupBegin : l10n.setupNext,
                      style: ChaffType.bodyStrong,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One selectable row. ≥ 48 dp tall; selection is border and amber glyph, never
/// colour alone.
class _OptionRow extends StatelessWidget {
  const _OptionRow({
    required this.label,
    required this.subtext,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String? subtext;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(label, style: ChaffType.body),
                    if (subtext != null) ...<Widget>[
                      const SizedBox(height: ChaffMetrics.base),
                      Text(subtext!, style: ChaffType.caption),
                    ],
                  ],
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

class _StepHeading extends StatelessWidget {
  const _StepHeading({required this.title, required this.body});

  final String title;
  final List<String> body;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: <Widget>[
      Text(title, style: ChaffType.bodyStrong),
      for (var i = 0; i < body.length; i++) ...<Widget>[
        const SizedBox(height: ChaffMetrics.rhythm),
        // Anchored by the heading's own words so a deleted honesty sentence is
        // a missing [ValueKey] in tests, not an easy-to-miss reflow.
        Text(
          body[i],
          key: ValueKey<String>('copy_$title/$i'),
          style: ChaffType.caption,
        ),
      ],
      const SizedBox(height: ChaffMetrics.rhythm),
    ],
  );
}

class _SizesStep extends StatelessWidget {
  const _SizesStep({required this.choices});

  final SetupChoices choices;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _StepHeading(
          title: l10n.setupSizeTitle,
          body: <String>[l10n.setupSizeIrreversible, l10n.setupSizeTrade],
        ),
        for (final size in containerSizes)
          _OptionRow(
            label: l10n.setupSizeOption(size ~/ (1024 * 1024 * 1024)),
            subtext: _figure(choices.estimates[size], l10n),
            selected: choices.sizeBytes == size,
            onTap: () => context.read<SetupCubit>().selectSize(size),
          ),
      ],
    );
  }

  static String _figure(Duration? estimate, L10n l10n) {
    if (estimate == null) return l10n.setupNoEstimate;
    final seconds = estimate.inMicroseconds / 1e6;
    if (seconds < 90) {
      return l10n.setupEstimateSeconds(seconds.round().clamp(1, 1 << 30));
    }
    return l10n.setupEstimateMinutes((seconds / 60).ceil());
  }
}

class _DestroyStep extends StatelessWidget {
  const _DestroyStep({required this.choices});

  final SetupChoices choices;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _StepHeading(
          title: l10n.setupDestroyTitle,
          body: <String>[l10n.setupDestroyTrade],
        ),
        _OptionRow(
          label: l10n.setupDestroyOff,
          subtext: null,
          selected: !choices.armDestruction,
          onTap: () => context.read<SetupCubit>().setArmDestruction(false),
        ),
        _OptionRow(
          label: l10n.setupDestroyOn,
          subtext: null,
          selected: choices.armDestruction,
          onTap: () => context.read<SetupCubit>().setArmDestruction(true),
        ),
      ],
    );
  }
}

class _DurationStep extends StatelessWidget {
  const _DurationStep({required this.choices});

  final SetupChoices choices;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _StepHeading(
          title: l10n.setupDurationTitle,
          body: <String>[l10n.setupDurationHint],
        ),
        // The gesture is named here and nowhere else.
        _OptionRow(
          label: l10n.setupDurationStandard,
          subtext: null,
          selected: choices.longPress == LongPressMode.standard,
          onTap: () =>
              context.read<SetupCubit>().setLongPress(LongPressMode.standard),
        ),
        _OptionRow(
          label: l10n.setupDurationLonger,
          subtext: null,
          selected: choices.longPress == LongPressMode.longer,
          onTap: () =>
              context.read<SetupCubit>().setLongPress(LongPressMode.longer),
        ),
      ],
    );
  }
}
