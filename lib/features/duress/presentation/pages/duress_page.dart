/// The duress screen — attach or remove a duress secret, from inside an open
/// space.
library;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/session/secret_bytes.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/exit_scrub.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/duress_cubit.dart';
import '../cubit/duress_state.dart';

class DuressPage extends StatefulWidget {
  const DuressPage({required this.onLeft, this.scrub, super.key});

  /// Back to the record list — after an accepted add, after any removal, and on
  /// the back gesture.
  final VoidCallback onLeft;

  final ExitScrub? scrub;

  @override
  State<DuressPage> createState() => _DuressPageState();
}

class _DuressPageState extends State<DuressPage> {
  final TextEditingController _secret = TextEditingController();
  final TextEditingController _repeat = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.scrub?.add(_clear);
  }

  void _clear() {
    _secret.clear();
    _repeat.clear();
  }

  @override
  void dispose() {
    widget.scrub?.remove(_clear);
    // Dropping the references is strictly better than keeping them, and that is
    // all it is.
    _secret.text = '';
    _repeat.text = '';
    _secret.dispose();
    _repeat.dispose();
    super.dispose();
  }

  void _submit(DuressAction action) {
    final secret = bytesOf(_secret.text);
    final repeat = bytesOf(_repeat.text);
    _secret.text = '';
    _repeat.text = '';
    context.read<DuressCubit>().submit(
      secret: secret,
      repeat: repeat,
      action: action,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        // A derivation in flight is not stopped by leaving; its result has
        // nowhere to go, which is `DuressRepositoryImpl`'s documented case.
        widget.onLeft();
      },
      child: Scaffold(
        body: SafeArea(
          child: BlocConsumer<DuressCubit, DuressState>(
            listener: (context, state) {
              if (state is DuressDone) widget.onLeft();
            },
            builder: (context, state) {
              final working = state is DuressWorking;
              return Padding(
                padding: const EdgeInsets.all(ChaffMetrics.gutter),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(l10n.duressTitle, style: ChaffType.bodyStrong),
                            for (final (i, line) in <String>[
                              l10n.duressExplain,
                              l10n.duressRemoveNote,
                              l10n.duressWhen,
                            ].indexed) ...<Widget>[
                              const SizedBox(height: ChaffMetrics.rhythm),
                              Text(
                                line,
                                key: ValueKey<String>('duress_copy_$i'),
                                style: ChaffType.caption,
                              ),
                            ],
                            const SizedBox(height: ChaffMetrics.gutter),
                            _SecretField(
                              key: const Key('duress_secret'),
                              controller: _secret,
                              hint: l10n.duressSecretHint,
                              enabled: !working,
                              onChanged: context.read<DuressCubit>().reset,
                            ),
                            const SizedBox(height: ChaffMetrics.rhythm),
                            _SecretField(
                              key: const Key('duress_repeat'),
                              controller: _repeat,
                              hint: l10n.duressRepeatHint,
                              enabled: !working,
                              onChanged: context.read<DuressCubit>().reset,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: ChaffMetrics.rhythm),
                    // A fixed-height slot, so the failure appearing does not
                    // move the controls — the same rule as the unlock screen.
                    SizedBox(
                      height: 24,
                      child: state is DuressFailure
                          ? Text(
                              l10n.unlockFailed,
                              key: const Key('duress_failure'),
                              style: ChaffType.failure,
                            )
                          : null,
                    ),
                    SizedBox(
                      height: ChaffMetrics.minTarget + 4,
                      child: working
                          ? const Center(
                              child: SizedBox(
                                key: Key('duress_working'),
                                width: 24,
                                height: 24,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          : Row(
                              children: <Widget>[
                                Expanded(
                                  child: OutlinedButton(
                                    key: const Key('duress_add'),
                                    onPressed: () => _submit(DuressAction.add),
                                    child: Text(
                                      l10n.duressAdd,
                                      style: ChaffType.bodyStrong,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: ChaffMetrics.gutter),
                                Expanded(
                                  child: OutlinedButton(
                                    key: const Key('duress_remove'),
                                    onPressed: () =>
                                        _submit(DuressAction.remove),
                                    child: Text(
                                      l10n.duressRemove,
                                      style: ChaffType.bodyStrong,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _SecretField extends StatelessWidget {
  const _SecretField({
    required this.controller,
    required this.hint,
    required this.enabled,
    required this.onChanged,
    super.key,
  });

  final TextEditingController controller;
  final String hint;
  final bool enabled;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    enabled: enabled,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    keyboardType: TextInputType.visiblePassword,
    onChanged: (_) => onChanged(),
    style: ChaffType.body,
    cursorColor: ChaffColors.amber,
    cursorWidth: ChaffMetrics.hairline * 2,
    cursorRadius: Radius.zero,
    // No counter: a character count is a measurement of the secret.
    decoration: InputDecoration(hintText: hint, counterText: ''),
  );
}
