/// The photo viewer — photograph.
library;

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../l10n/app_localizations.dart';
import '../cubit/photo_view_cubit.dart';
import '../cubit/photo_view_state.dart';

class PhotoViewPage extends StatefulWidget {
  const PhotoViewPage({required this.onLeft, super.key});

  /// Where leaving goes — the record list. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  @override
  State<PhotoViewPage> createState() => _PhotoViewPageState();
}

class _PhotoViewPageState extends State<PhotoViewPage> {
  bool _left = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(context.read<PhotoViewCubit>().state);
    });
  }

  void _apply(PhotoViewState state) {
    if (state is! PhotoViewClosed && state is! PhotoViewFailure) return;
    if (_left) return;
    _left = true;
    widget.onLeft();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;

    return BlocConsumer<PhotoViewCubit, PhotoViewState>(
      listener: (context, state) => _apply(state),
      builder: (context, state) {
        // Loading and every failure render the identical nothing.
        if (state is! PhotoViewReady) {
          return const Scaffold(body: SafeArea(child: SizedBox.expand()));
        }

        final cubit = context.read<PhotoViewCubit>();

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) cubit.leave();
          },
          child: Scaffold(
            body: SafeArea(
              child: Semantics(
                image: true,
                // The label is the same fixed word the row carries. A screen
                // reader is audible to anyone nearby, so it must not describe
                // the picture.
                label: l10n.recordPhotoLabel,
                child: InteractiveViewer(
                  key: const Key('photo_view'),
                  // `minScale: 1` keeps the whole photograph reachable: a
                  // viewer that can be zoomed out past its own frame loses the
                  // picture off-screen, and there is no control here to bring
                  // it back.
                  minScale: 1,
                  maxScale: 8,
                  child: Image.memory(
                    state.bytes,
                    fit: BoxFit.contain,
                    width: double.infinity,
                    height: double.infinity,
                    // Bytes that are not a picture leave the screen — the fifth
                    // failure cause, and the only one the repository cannot
                    // see.
                    errorBuilder: (context, error, stack) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        cubit.decodeFailed();
                      });
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
