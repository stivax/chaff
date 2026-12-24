/// The rename screen — naming a record.
library;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/byte_limit.dart';
import '../../domain/entities/rename_target.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/rename_cubit.dart';
import '../cubit/rename_state.dart';
import '../../../../core/widgets/exit_scrub.dart';

class RenamePage extends StatefulWidget {
  const RenamePage({required this.onLeft, this.scrub, super.key});

  /// Where leaving goes — the record list. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  /// The shell's exit scrub — the half-typed name is cleared when the space is
  /// left, not on a frame a pause may never draw.
  final ExitScrub? scrub;

  @override
  State<RenamePage> createState() => _RenamePageState();
}

class _RenamePageState extends State<RenamePage> {
  final TextEditingController _controller = TextEditingController();
  bool _seeded = false;
  bool _left = false;

  @override
  void initState() {
    super.initState();
    widget.scrub?.add(_controller.clear);
    // `load` is asynchronous and a `BlocListener` is only told about states
    // emitted after it attaches, so a record that failed to read in the same
    // frame would leave the screen showing nothing with no way off it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(context.read<RenameCubit>().state);
    });
  }

  @override
  void dispose() {
    widget.scrub?.remove(_controller.clear);
    // `TextEditingController.text` is a Dart `String`, immutable and possibly
    // relocated by the collector; clearing drops one reference and nothing
    // more. It is done because leaving the reference live is strictly worse,
    // not because it is a fix.
    _controller.clear();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // `L10n.of` is nullable because a delegate can be missing. Asserted rather
    // than defaulted: a fallback literal would be English copy shown to a
    // Ukrainian-speaking user, silently.
    final l10n = L10n.of(context)!;

    return BlocConsumer<RenameCubit, RenameState>(
      listener: (context, state) => _apply(state),
      builder: (context, state) {
        // Loading, failed, or on the way out: the identical nothing every
        // failure in this application renders. There is one failure string and
        // it belongs to the unlock screen.
        if (state is! RenameEditing) {
          return const Scaffold(body: SizedBox.shrink());
        }

        return PopScope(
          // The back gesture leaves without writing: a name nobody confirmed is
          // not a name. Intercepted rather than allowed so the leaving goes
          // through the Cubit, which is the one place this screen ends.
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            context.read<RenameCubit>().leave();
          },
          child: Scaffold(
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ChaffMetrics.gutter,
                  vertical: ChaffMetrics.rhythm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    // The control sits above the field, top-right, where the
                    // note screen puts its own single control. On the unlock
                    // screen it is below a centred field; that inversion is
                    // most of what separates the two screens at a glance.
                    Align(
                      alignment: Alignment.centerRight,
                      child: _confirm(context, l10n),
                    ),
                    const SizedBox(height: ChaffMetrics.rhythm),
                    _field(context, l10n, state.kind),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _field(BuildContext context, L10n l10n, RenameKind kind) {
    return Semantics(
      // Read by TalkBack, which is audible to anyone nearby, so it names the
      // control and says nothing about the application or about what is being
      // named.
      label: l10n.renameFieldSemantics,
      textField: true,
      child: TextField(
        key: const Key('rename_field'),
        controller: _controller,
        autofocus: true,
        maxLines: 1,
        // Not obscured. The name is what the row already shows; hiding it here
        // would hide it from the person typing and from nobody else.
        autocorrect: false,
        enableSuggestions: false,
        style: ChaffType.body,
        cursorColor: ChaffColors.amber,
        cursorWidth: ChaffMetrics.hairline * 2,
        cursorRadius: Radius.zero,
        inputFormatters: <ByteLimitFormatter>[
          ByteLimitFormatter(context.read<RenameCubit>().maximumNameBytes),
        ],
        // No hint, no label, no counter. A placeholder would be copy describing
        // what the app is for, on a screen someone else may be holding.
        decoration: InputDecoration(
          counterText: '',
          prefixIcon: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: ChaffMetrics.rhythm,
            ),
            child: ChaffIcon(
              switch (kind) {
                RenameKind.note => ChaffGlyph.note,
                RenameKind.audio => ChaffGlyph.audio,
                RenameKind.photo => ChaffGlyph.photo,
              },
              key: const Key('rename_kind'),
              size: 18,
              color: ChaffColors.boneDim,
            ),
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 0),
        ),
      ),
    );
  }

  /// The one control, and it is never disabled.
  Widget _confirm(BuildContext context, L10n l10n) {
    return Semantics(
      label: l10n.renameConfirmSemantics,
      button: true,
      child: InkWell(
        key: const Key('rename_confirm'),
        // Read before the async gap: the controller is disposed with this
        // widget and the Cubit's save outlives the frame that started it.
        onTap: () => context.read<RenameCubit>().save(_controller.text),
        borderRadius: BorderRadius.zero,
        child: Container(
          width: 72,
          height: ChaffMetrics.minTarget + ChaffMetrics.rhythm,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: ChaffColors.field,
            border: Border.all(
              color: ChaffColors.edgeControl,
              width: ChaffMetrics.hairline,
            ),
          ),
          child: const ChaffIcon(
            ChaffGlyph.confirm,
            size: 26,
            color: ChaffColors.amber,
          ),
        ),
      ),
    );
  }

  /// The one place a state becomes an effect.
  void _apply(RenameState state) {
    if (state is RenameEditing) {
      if (!_seeded) {
        _seeded = true;
        _controller.text = state.initialName;
        _controller.selection = TextSelection.collapsed(
          offset: state.initialName.length,
        );
      }
    }
    if ((state is RenameClosed || state is RenameFailure) && !_left) {
      _left = true;
      widget.onLeft();
    }
  }
}
