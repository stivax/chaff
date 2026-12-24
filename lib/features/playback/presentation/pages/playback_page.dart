/// The playback screen — playback.
library;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/playback_cubit.dart';
import '../cubit/playback_state.dart';

class PlaybackPage extends StatefulWidget {
  const PlaybackPage({required this.onLeft, super.key});

  /// Where leaving goes — the record list. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  @override
  State<PlaybackPage> createState() => _PlaybackPageState();
}

class _PlaybackPageState extends State<PlaybackPage> {
  bool _left = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(context.read<PlaybackCubit>().state);
    });
  }

  void _apply(PlaybackState state) {
    if (state is! PlaybackClosed && state is! PlaybackFailure) return;
    if (_left) return;
    _left = true;
    widget.onLeft();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;

    return BlocConsumer<PlaybackCubit, PlaybackState>(
      listener: (context, state) => _apply(state),
      builder: (context, state) {
        // Loading and every failure render the identical nothing.
        if (state is! PlaybackReady) {
          return const Scaffold(body: SafeArea(child: SizedBox.expand()));
        }

        final cubit = context.read<PlaybackCubit>();
        final total = state.total.inMilliseconds;
        final elapsed = state.elapsed.inMilliseconds.clamp(0, total);

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) cubit.leave();
          },
          child: Scaffold(
            body: SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ChaffMetrics.gutter,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    Text(
                      state.title,
                      key: const Key('playback_title'),
                      style: ChaffType.record,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: ChaffMetrics.gutter * 2),
                    Slider(
                      key: const Key('playback_position'),
                      value: elapsed.toDouble(),
                      max: total == 0 ? 1 : total.toDouble(),
                      activeColor: ChaffColors.amber,
                      inactiveColor: ChaffColors.edgeRule,
                      // The drag moves the marker; the release does the seek. A
                      // `Slider` emits continuously, and seeking per frame
                      // would restart the decoder dozens of times a second —
                      // each restart a fresh walk of the container and a fresh
                      // `AudioTrack`.
                      onChanged: (v) =>
                          cubit.scrub(Duration(milliseconds: v.round())),
                      onChangeEnd: (v) =>
                          cubit.seek(Duration(milliseconds: v.round())),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Text(
                          _mmss(state.elapsed),
                          key: const Key('playback_elapsed'),
                          style: ChaffType.meta,
                        ),
                        Text(
                          _mmss(state.total),
                          key: const Key('playback_total'),
                          style: ChaffType.meta,
                        ),
                      ],
                    ),
                    const SizedBox(height: ChaffMetrics.gutter * 2),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        IconButton(
                          key: const Key('playback_back'),
                          onPressed: () =>
                              cubit.skip(const Duration(seconds: -5)),
                          icon: Semantics(
                            label: l10n.playbackBackSemantics,
                            child: const ChaffIcon(
                              ChaffGlyph.skipBack,
                              size: 24,
                              color: ChaffColors.amber,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: ChaffMetrics.minTarget * 1.5,
                          height: ChaffMetrics.minTarget * 1.5,
                          child: IconButton(
                            key: const Key('playback_control'),
                            onPressed: state.playing
                                ? cubit.stop
                                : () => cubit.play(),
                            // A single filled square in both states meant the
                            // screen opened on what read as a stop button for a
                            // recording that was not playing.
                            icon: Semantics(
                              label: state.playing
                                  ? l10n.playbackStopSemantics
                                  : l10n.playbackPlaySemantics,
                              child: ChaffIcon(
                                state.playing
                                    ? ChaffGlyph.stop
                                    : ChaffGlyph.play,
                                size: 32,
                                // One colour for both states. The glyph already
                                // says which action the control offers;
                                // colouring play differently made it read as
                                // disabled next to the amber stop.
                                color: ChaffColors.amber,
                              ),
                            ),
                          ),
                        ),
                        IconButton(
                          key: const Key('playback_forward'),
                          onPressed: () =>
                              cubit.skip(const Duration(seconds: 5)),
                          icon: Semantics(
                            label: l10n.playbackForwardSemantics,
                            child: const ChaffIcon(
                              ChaffGlyph.skipForward,
                              size: 24,
                              color: ChaffColors.amber,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  static String _mmss(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}
