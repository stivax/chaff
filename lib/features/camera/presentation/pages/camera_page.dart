/// The camera screen — the camera.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/camera_cubit.dart';
import '../cubit/camera_state.dart';

class CameraPage extends StatefulWidget {
  const CameraPage({
    required this.onLeft,
    required this.onExhausted,
    super.key,
  });

  /// Where leaving goes — the record list. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  /// Where the wall goes — the unlock screen, by way of the shell's
  /// `_leaveSpace()`. Injected for the same reason [onLeft] is: this page holds
  /// no routes, and the application has no dialogs by decision.
  final VoidCallback onExhausted;

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> with WidgetsBindingObserver {
  bool _left = false;

  /// The last tick the screen has already confirmed.
  int _confirmed = 0;

  /// Drives the flash. Owned by this state, so it dies with the screen.
  double _flash = 0;

  /// Starts the fade back down.
  Timer? _fade;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(context.read<CameraCubit>().state);
    });
  }

  @override
  void didChangeMetrics() {
    // Every metrics change is forwarded; the Cubit decides.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<CameraCubit>().reorient();
    });
  }

  void _apply(CameraState state) {
    if (state is CameraReady) {
      _confirm(state);
      return;
    }
    if (state is CameraExhausted) {
      if (_left) return;
      _left = true;
      widget.onExhausted();
      return;
    }
    if (state is! CameraClosed && state is! CameraFailure) return;
    if (_left) return;
    _left = true;
    widget.onLeft();
  }

  /// Confirms a photograph that is in the session — never a shutter press.
  void _confirm(CameraReady state) {
    if (state.kept == _confirmed) return;
    _confirmed = state.kept;

    // Haptic first, and it is allowed to do nothing. `HapticFeedback` goes
    // through the platform's own `performHapticFeedback`, which needs no
    // `VIBRATE` permission.
    unawaited(HapticFeedback.mediumImpact());

    setState(() => _flash = 1);
    _fade?.cancel();
    _fade = Timer(const Duration(milliseconds: 60), () {
      if (mounted) setState(() => _flash = 0);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _fade?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;

    return BlocConsumer<CameraCubit, CameraState>(
      listener: (context, state) => _apply(state),
      builder: (context, state) {
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) context.read<CameraCubit>().leave();
          },
          child: Scaffold(
            backgroundColor: ChaffColors.voidGround,
            body: SafeArea(
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (state is CameraReady)
                    // The viewfinder is a platform texture, drawn by the engine
                    // from the surface CameraX renders into.
                    Center(
                      child: _Fitted(
                        aspectRatio: state.aspectRatio,
                        child: RotatedBox(
                          quarterTurns: state.quarterTurns,
                          child: Texture(
                            key: const Key('viewfinder'),
                            textureId: state.textureId,
                          ),
                        ),
                      ),
                    ),
                  // The flash, above the viewfinder and below the controls.
                  // `IgnorePointer`, because a confirmation that could swallow
                  // the next shutter press would make the control it confirms
                  // unreliable.
                  IgnorePointer(
                    child: AnimatedOpacity(
                      key: const Key('capture_flash'),
                      opacity: _flash,
                      // Up at once, down slowly. A flash that faded in would
                      // arrive after the moment it is confirming, and the
                      // confirmation is about a moment.
                      duration: _flash == 1
                          ? Duration.zero
                          : const Duration(milliseconds: 220),
                      child: const ColoredBox(color: ChaffColors.bone),
                    ),
                  ),
                  Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.all(ChaffMetrics.gutter),
                      // `spaceEvenly` spreads the row across whatever width the
                      // screen has, and a landscape screen is twice a portrait
                      // one — the flip ended up pushed against the edge, a
                      // stretch away from the shutter it sits beside in
                      // portrait.
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          IconButton(
                            key: const Key('camera_flip'),
                            onPressed: state is CameraReady
                                ? context.read<CameraCubit>().flip
                                : null,
                            icon: Semantics(
                              label: l10n.flipCameraSemantics,
                              child: const ChaffIcon(
                                ChaffGlyph.photo,
                                size: 22,
                                color: ChaffColors.boneDim,
                              ),
                            ),
                          ),
                          const SizedBox(width: ChaffMetrics.minTarget),
                          SizedBox(
                            width: ChaffMetrics.minTarget * 1.5,
                            height: ChaffMetrics.minTarget * 1.5,
                            // Dimmed with it, in the vocabulary this file
                            // already uses: amber is available, `boneDim` is
                            // not.
                            child: IconButton(
                              key: const Key('camera_shutter'),
                              onPressed:
                                  state is CameraReady && !state.capturing
                                  ? context.read<CameraCubit>().capture
                                  : null,
                              icon: Semantics(
                                label: l10n.shutterSemantics,
                                child: ChaffIcon(
                                  ChaffGlyph.photo,
                                  size: 32,
                                  color:
                                      state is CameraReady && !state.capturing
                                      ? ChaffColors.amber
                                      : ChaffColors.boneDim,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: ChaffMetrics.minTarget * 2),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Holds [child] to [aspectRatio], or lets it fill when there is none.
class _Fitted extends StatelessWidget {
  const _Fitted({required this.aspectRatio, required this.child});

  final double? aspectRatio;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ratio = aspectRatio;
    if (ratio == null || ratio <= 0) return child;
    return AspectRatio(aspectRatio: ratio, child: child);
  }
}
