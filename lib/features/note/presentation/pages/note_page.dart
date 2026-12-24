/// The note screen — the note, in two modes.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/widgets/byte_limit.dart';
import '../../../../l10n/app_localizations.dart';
import '../cubit/note_cubit.dart';
import '../cubit/note_state.dart';
import '../../../../core/widgets/exit_scrub.dart';

class NotePage extends StatefulWidget {
  const NotePage({required this.onLeft, this.scrub, super.key});

  /// Where leaving goes — the record list. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  /// The shell's exit scrub: the field is cleared when the space is left, not
  /// when a frame nobody draws disposes this page.
  final ExitScrub? scrub;

  @override
  State<NotePage> createState() => _NotePageState();
}

class _NotePageState extends State<NotePage> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _seeded = false;
  bool _left = false;

  @override
  void initState() {
    super.initState();
    // The draft exists for the pause path: every keystroke is reported to the
    // Cubit so the shell can buffer the text on a teardown this page never
    // sees.
    _controller.addListener(_draftChanged);
    widget.scrub?.add(_clear);
    // `load` is asynchronous and a `BlocListener` is only told about states
    // emitted after it attaches, so a note that failed to read in the same
    // frame would leave the screen showing nothing with no way off it.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(context.read<NoteCubit>().state);
    });
  }

  /// Silently — the listener goes first, for [dispose]'s reason: a report of
  /// `''` after the draft was buffered is a report nobody needs. The same
  /// non-claim as [dispose]: one reference dropped.
  void _clear() {
    _controller.removeListener(_draftChanged);
    _controller.clear();
  }

  @override
  void dispose() {
    widget.scrub?.remove(_clear);
    // The draft listener goes before the clear.
    _controller.removeListener(_draftChanged);
    // Cleared before disposal.
    _controller.clear();
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _draftChanged() {
    if (!mounted) return;
    context.read<NoteCubit>().draftChanged(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    // `L10n.of` is nullable because a delegate can be missing. Asserted rather
    // than defaulted: a missing delegate would otherwise show English copy to a
    // Ukrainian-speaking user, silently.
    final l10n = L10n.of(context)!;

    return BlocConsumer<NoteCubit, NoteState>(
      listener: (context, state) => _apply(state),
      builder: (context, state) {
        // A note that is loading, has failed, or is on its way out renders as
        // nothing at all — the same nothing the record list renders for a
        // failure. There is one failure string in the application and it is the
        // unlock screen's.
        if (state is! NoteViewing && state is! NoteEditing) {
          return const Scaffold(body: SizedBox.shrink());
        }

        final viewing = state is NoteViewing;
        return PopScope(
          // In view mode there is nothing unsaved to save — what it shows is
          // already in the session.
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (viewing) {
              context.read<NoteCubit>().leaveView();
            } else {
              _leave(context);
            }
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
                    Align(
                      alignment: Alignment.centerRight,
                      child: _control(l10n, viewing: viewing),
                    ),
                    Expanded(
                      child: viewing ? _viewText(state) : _field(context),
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

  /// The one control this screen has, swapping with the mode.
  Widget _control(L10n l10n, {required bool viewing}) {
    final cubit = context.read<NoteCubit>();
    return IconButton(
      key: viewing ? const Key('note_edit') : const Key('note_save'),
      onPressed: viewing
          ? cubit.beginEdit
          // Read before the async gap, as [_leave] does: the controller is
          // disposed with this widget and the Cubit's save outlives the frame
          // that started it.
          : () => cubit.save(_controller.text),
      icon: Semantics(
        label: viewing ? l10n.noteEditSemantics : l10n.noteSaveSemantics,
        child: ChaffIcon(
          viewing ? ChaffGlyph.edit : ChaffGlyph.save,
          size: 24,
          color: ChaffColors.amber,
        ),
      ),
    );
  }

  /// View mode: rendered text, and nothing that could export it.
  Widget _viewText(NoteViewing state) {
    return SingleChildScrollView(
      child: Text(
        state.text,
        key: const Key('note_view_text'),
        style: ChaffType.body,
      ),
    );
  }

  /// Edit mode: the field.
  Widget _field(BuildContext context) {
    return Semantics(
      // Read by TalkBack, which is audible to anyone nearby, so it says what
      // the control is and nothing about what the application does.
      label: L10n.of(context)!.noteFieldSemantics,
      textField: true,
      multiline: true,
      child: TextField(
        key: const Key('note_field'),
        controller: _controller,
        focusNode: _focus,
        autofocus: true,
        maxLines: null,
        expands: false,
        keyboardType: TextInputType.multiline,
        textCapitalization: TextCapitalization.sentences,
        autocorrect: false,
        enableSuggestions: false,
        // `body`, not `record`.
        style: ChaffType.body,
        inputFormatters: <TextInputFormatter>[
          ByteLimitFormatter(context.read<NoteCubit>().maximumTextBytes),
        ],
        // No hint, no label, no counter.
        decoration: const InputDecoration(
          border: InputBorder.none,
          counterText: '',
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }

  /// The one place a state becomes an effect.
  void _apply(NoteState state) {
    if (state is NoteEditing) {
      if (!_seeded) {
        _seeded = true;
        _controller.text = state.initialText;
        _controller.selection = TextSelection.collapsed(
          offset: state.initialText.length,
        );
      }
    } else {
      _seeded = false;
    }
    if ((state is NoteClosed || state is NoteFailure) && !_left) {
      _left = true;
      widget.onLeft();
    }
  }

  void _leave(BuildContext context) {
    // Read before the await: the controller is disposed with this widget, and
    // the Cubit's `leave` outlives the frame that started it.
    final text = _controller.text;
    context.read<NoteCubit>().leave(text);
  }
}
