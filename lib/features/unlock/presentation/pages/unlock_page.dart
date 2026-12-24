/// The unlock screen — the only entry point.
library;

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/exit_scrub.dart';
import '../../../../l10n/app_localizations.dart';
import '../../../../core/session/secret_bytes.dart';
import '../cubit/unlock_cubit.dart';
import '../cubit/unlock_state.dart';
import '../widgets/confirm_control.dart';

class UnlockPage extends StatefulWidget {
  const UnlockPage({
    required this.onOpened,
    this.longPressDeadline = kLongPressTimeout,
    this.scrub,
    super.key,
  });

  /// Where a successful open goes. Injected so this page has no route table and
  /// cannot navigate anywhere else.
  final VoidCallback onOpened;

  final Duration longPressDeadline;

  /// The shell's exit scrub. A secret typed and never submitted is cleared by
  /// it the moment the application is left — the rebuild that follows reuses
  /// this state, so [State.dispose] is not where that happens.
  final ExitScrub? scrub;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final TextEditingController _field = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.scrub?.add(_clear);
  }

  @override
  void didUpdateWidget(UnlockPage old) {
    super.didUpdateWidget(old);
    if (!identical(old.scrub, widget.scrub)) {
      old.scrub?.remove(_clear);
      widget.scrub?.add(_clear);
    }
  }

  void _clear() => _field.text = '';

  @override
  void dispose() {
    widget.scrub?.remove(_clear);
    // `TextEditingController.text` is a Dart `String`, immutable, possibly
    // relocated by the collector; assigning '' drops one reference and nothing
    // more. It is done because leaving the reference live is strictly worse,
    // not because it is a fix.
    _field.text = '';
    _field.dispose();
    super.dispose();
  }

  void _submit(UnlockIntent intent) {
    final typed = _field.text;
    _field.text = '';
    context.read<UnlockCubit>().submit(secret: bytesOf(typed), intent: intent);
  }

  @override
  Widget build(BuildContext context) {
    // `L10n.of` is nullable because a delegate can be missing.
    final l10n = L10n.of(context)!;
    return Scaffold(
      body: SafeArea(
        child: BlocConsumer<UnlockCubit, UnlockState>(
          listener: (context, state) {
            if (state is UnlockSuccess) widget.onOpened();
            // The field clears on failure.
            if (state is UnlockFailure) _field.text = '';
          },
          builder: (context, state) {
            final working = state is UnlockWorking;
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  SizedBox(
                    width: 240,
                    child: Semantics(
                      label: l10n.secretFieldSemantics,
                      textField: true,
                      obscured: true,
                      child: TextField(
                        key: const Key('secret_field'),
                        controller: _field,
                        enabled: !working,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        keyboardType: TextInputType.visiblePassword,
                        // No counter, no strength meter: both are measurements
                        // of the secret, visible over a shoulder.
                        maxLength: null,
                        // Borders, fill and caret come from the theme; only the
                        // counter suppression is per-field, because
                        // `counterText` is not a theme property. A character
                        // counter is a measurement of the secret, visible over
                        // a shoulder.
                        style: ChaffType.body,
                        cursorColor: ChaffColors.amber,
                        cursorWidth: ChaffMetrics.hairline * 2,
                        cursorRadius: Radius.zero,
                        decoration: const InputDecoration(counterText: ''),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                  // One indeterminate indicator, no text, no percentage.
                  SizedBox(
                    height: 56,
                    child: working
                        ? const Center(
                            child: SizedBox(
                              key: Key('working'),
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : ConfirmControl(
                            key: const Key('confirm'),
                            semanticLabel: l10n.confirmSemantics,
                            onOpen: () => _submit(UnlockIntent.open),
                            onCreate: () => _submit(UnlockIntent.create),
                            longPressDeadline: widget.longPressDeadline,
                          ),
                  ),
                  const SizedBox(height: 16),
                  // Rendered in a fixed-height box so that its appearance does
                  // not move the controls — a layout shift is a second signal
                  // carrying the same information.
                  SizedBox(
                    height: 24,
                    child: state is UnlockFailure
                        ? Text(
                            l10n.unlockFailed,
                            key: const Key('failure'),
                            style: ChaffType.failure,
                          )
                        : null,
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
