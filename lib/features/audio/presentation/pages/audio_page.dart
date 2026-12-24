/// The recording screen — the recorder.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/audio_cubit.dart';
import '../cubit/audio_state.dart';

class AudioPage extends StatefulWidget {
  const AudioPage({required this.onLeft, super.key});

  /// Where leaving goes — the record list. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  @override
  State<AudioPage> createState() => _AudioPageState();
}

class _AudioPageState extends State<AudioPage> {
  bool _left = false;

  /// Drives the confirmation. Owned by this state, so it dies with the screen.
  double _flash = 0;

  /// Holds the screen for the length of the confirmation, then leaves.
  Timer? _fade;

  @override
  void initState() {
    super.initState();
    // Without this the user would sit on a blank screen with no way off it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(context.read<AudioCubit>().state);
    });
  }

  void _apply(AudioState state) {
    if (state is! AudioClosed && state is! AudioFailure) return;
    if (_left) return;
    _left = true;
    // A press cannot fail; reaching the session can, and that is the event
    // worth reporting.
    if (state is AudioClosed && state.kept) {
      _confirm();
      return;
    }
    widget.onLeft();
  }

  /// Flash, haptic, and then the record list.
  void _confirm() {
    // Haptic first, and it is allowed to do nothing. `HapticFeedback` goes
    // through the platform's own `performHapticFeedback`, which needs no
    // `VIBRATE` permission.
    unawaited(HapticFeedback.mediumImpact());
    setState(() => _flash = 1);
    _fade?.cancel();
    _fade = Timer(const Duration(milliseconds: 120), () {
      if (mounted) widget.onLeft();
    });
  }

  @override
  void dispose() {
    _fade?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;

    return BlocConsumer<AudioCubit, AudioState>(
      listener: (context, state) => _apply(state),
      builder: (context, state) {
        final recording = state is AudioRecording;

        return PopScope(
          // Backing out abandons the recording rather than storing it: the
          // gesture means "not this", and a half-recording the user did not ask
          // to keep is a row on the record list they cannot account for.
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) context.read<AudioCubit>().abandon();
          },
          child: Scaffold(
            body: Stack(
              // `expand`, and it is load-bearing rather than tidy. Under the
              // default loose fit a `ColoredBox` with no child paints nothing.
              fit: StackFit.expand,
              children: <Widget>[
                SafeArea(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          // Tabular mono, so the column does not shift as the
                          // seconds change.
                          _mmss(
                            state is AudioRecording
                                ? state.elapsed
                                : Duration.zero,
                          ),
                          key: const Key('recorder_elapsed'),
                          style: ChaffType.meta,
                        ),
                        const SizedBox(height: ChaffMetrics.rhythm),
                        SizedBox(
                          width: ChaffMetrics.minTarget * 1.5,
                          height: ChaffMetrics.minTarget * 1.5,
                          child: IconButton(
                            key: const Key('recorder_control'),
                            // Inert until recording starts, because the only
                            // thing this control can do before then is stop a
                            // recording that does not exist.
                            onPressed: recording
                                ? context.read<AudioCubit>().stop
                                : null,
                            // The label names the action and changes with it:
                            // an accessibility service reads this, never the
                            // glyph.
                            icon: Semantics(
                              label: recording
                                  ? l10n.recordStopSemantics
                                  : l10n.recordStartSemantics,
                              child: ChaffIcon(
                                ChaffGlyph.audio,
                                size: 32,
                                color: recording
                                    ? ChaffColors.amber
                                    : ChaffColors.boneDim,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // Shorter than the camera screen's fade, and the reason is that
                // this screen leaves.
                IgnorePointer(
                  child: AnimatedOpacity(
                    key: const Key('recorder_flash'),
                    opacity: _flash,
                    duration: _flash == 1
                        ? Duration.zero
                        : const Duration(milliseconds: 120),
                    child: const ColoredBox(color: ChaffColors.bone),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static String _mmss(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}
