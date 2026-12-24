/// The record list — inside a space. The only screen that shows content.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';
import '../../../../core/session/record_ref.dart';
import '../../../../l10n/app_localizations.dart';
import '../../domain/entities/space_record.dart';
import '../cubit/space_cubit.dart';
import '../cubit/space_state.dart';

/// The row's trailing time, which learns the calendar.
String recordTrailing(DateTime created, DateTime now, String yesterday) {
  final day = DateTime(created.year, created.month, created.day);
  final today = DateTime(now.year, now.month, now.day);
  if (day == today) return _RecordList._hhmm(created);
  // `day - 1` underflows into the previous month and year correctly — this is
  // calendar arithmetic on a constructor, not subtraction of a Duration, which
  // is where a DST transition would move the answer by an hour.
  if (day == DateTime(today.year, today.month, today.day - 1)) {
    return '$yesterday ${_RecordList._hhmm(created)}';
  }
  final d = created.day.toString().padLeft(2, '0');
  final m = created.month.toString().padLeft(2, '0');
  return '$d.$m.${created.year} ${_RecordList._hhmm(created)}';
}

class SpacePage extends StatelessWidget {
  const SpacePage({
    required this.onLeft,
    required this.onNote,
    required this.onAudio,
    required this.onPhoto,
    required this.onPlay,
    required this.onView,
    required this.onRename,
    this.onDuress,
    this.longPressDeadline = kLongPressTimeout,
    super.key,
  });

  /// Where leaving goes — the unlock screen. Injected, so this page holds no
  /// routes.
  final VoidCallback onLeft;

  /// Where a note goes — the note screen, with the record to open or `null` for
  /// a new one. Injected for the same reason [onLeft] is: this page holds no
  /// routes, so there is no navigator here that could keep the record list
  /// alive underneath.
  final void Function(RecordRef?) onNote;

  /// Where a recording and a photograph go.
  final VoidCallback onAudio;
  final VoidCallback onPhoto;

  /// Where a recording's row goes — the playback screen. Injected for the same
  /// reason [onLeft] is: this page holds no routes.
  final void Function(RecordRef) onPlay;

  /// Where a photograph's row goes — the photo viewer. Injected for the same
  /// reason [onLeft] is: this page holds no routes.
  final void Function(RecordRef) onView;

  /// Where a long press on any row goes — the rename screen. Injected for the
  /// same reason [onLeft] is: this page holds no routes.
  final void Function(RecordRef) onRename;

  /// Where the corner control goes — the duress screen, the duress secret.
  final VoidCallback? onDuress;

  /// A user who chose the longer threshold for gloves or a trembling hand gets
  /// it on both of the app's long presses, or the setting is half applied.
  final Duration longPressDeadline;

  @override
  Widget build(BuildContext context) {
    return BlocConsumer<SpaceCubit, SpaceState>(
      listener: (context, state) {
        if (state is SpaceClosed) onLeft();
      },
      builder: (context, state) {
        return Scaffold(
          // No AppBar at all: a title bar is a place a space name would go.
          body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // In every state and in every space — loading, failed, empty,
                // full; ordinary, burn-class, opened through a duress secret.
                Align(
                  alignment: Alignment.topRight,
                  child: _MoreButton(onPressed: onDuress),
                ),
                Expanded(
                  child: switch (state) {
                    // A failure inside a space renders as an empty list, not as
                    // a message. There is one failure string in the application
                    // and it belongs to the unlock screen.
                    SpaceLoading() ||
                    SpaceFailure() ||
                    SpaceClosed() => const SizedBox.shrink(),
                    SpaceLoaded(records: final records) => _RecordList(
                      records,
                      onNote: onNote,
                      onPlay: onPlay,
                      onView: onView,
                      onRename: onRename,
                      longPressDeadline: longPressDeadline,
                    ),
                  },
                ),
              ],
            ),
          ),
          floatingActionButton: _CaptureActions(
            onNote: onNote,
            onAudio: onAudio,
            onPhoto: onPhoto,
          ),
        );
      },
    );
  }
}

class _RecordList extends StatelessWidget {
  const _RecordList(
    this.records, {
    required this.onNote,
    required this.onPlay,
    required this.onView,
    required this.onRename,
    required this.longPressDeadline,
  });

  final List<SpaceRecord> records;
  final void Function(RecordRef?) onNote;
  final void Function(RecordRef) onPlay;
  final void Function(RecordRef) onView;
  final void Function(RecordRef) onRename;
  final Duration longPressDeadline;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;

    // An empty list renders as an empty list. No "no notes yet" copy — it would
    // distinguish a new space from an emptied one.
    return ListView.builder(
      key: const Key('records'),
      itemCount: records.length,
      itemBuilder: (context, i) {
        final record = records[i];
        // A row, not a `ListTile`: the separator is a hairline rather than
        // Material's inset divider, and the trailing time is `ChaffType.meta`
        // with tabular figures so the column does not shift as values change.
        return RawGestureDetector(
          key: Key('record_$i'),
          // NOT `excludeFromSemantics`: the recognizer's semantics action is
          // what the engine translates into `long-clickable="true"`.
          gestures: <Type, GestureRecognizerFactory>{
            LongPressGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  LongPressGestureRecognizer
                >(
                  () => LongPressGestureRecognizer(duration: longPressDeadline),
                  (instance) {
                    // Every kind, the same gesture, the same destination.
                    instance.onLongPress = () => onRename(record.ref);
                  },
                ),
          },
          child: InkWell(
            onTap: switch (record.kind) {
              RecordKind.note => () => onNote(record.ref),
              RecordKind.audio => () => onPlay(record.ref),
              RecordKind.photo => () => onView(record.ref),
            },
            child: DecoratedBox(
              decoration: const BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: ChaffColors.edgeRule,
                    width: ChaffMetrics.hairline,
                  ),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: ChaffMetrics.gutter,
                  vertical: 14,
                ),
                child: LayoutBuilder(
                  // At ordinary size the room is always there, so the row is
                  // byte-for-byte the one-line shape it has always been; no
                  // scale threshold can fire it early.
                  builder: (context, constraints) {
                    final beside = _durationBeside(record);
                    // Not `InkWell`'s own node: the row's texts merge into the
                    // one node that carries the actions, so this string is what
                    // a screen reader reads between the name and the end of the
                    // row.
                    final trailing = recordTrailing(
                      record.createdAt,
                      DateTime.now(),
                      l10n.recordYesterday,
                    );
                    final scale = MediaQuery.textScalerOf(context);
                    final besideWidth = beside == null
                        ? 0.0
                        : _metaWidth('· $beside', scale) + 8;
                    final trailingWidth = _metaWidth(trailing, scale);
                    final nameRoom =
                        constraints.maxWidth -
                        18 - // The icon
                        24 - // The two 12 px gutters
                        besideWidth -
                        trailingWidth;
                    final wrapped = nameRoom < _minReadableName;

                    final name = Expanded(
                      child: Text(
                        _label(record, l10n),
                        key: Key('record_label_$i'),
                        style: ChaffType.record,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                    final icon = ChaffIcon(
                      switch (record.kind) {
                        RecordKind.note => ChaffGlyph.note,
                        RecordKind.audio => ChaffGlyph.audio,
                        RecordKind.photo => ChaffGlyph.photo,
                      },
                      size: 18,
                      color: ChaffColors.boneDim,
                    );
                    final duration = beside == null
                        ? null
                        : Text(
                            '· $beside',
                            key: Key('record_duration_$i'),
                            style: ChaffType.meta,
                          );

                    if (!wrapped) {
                      return Row(
                        children: <Widget>[
                          icon,
                          const SizedBox(width: 12),
                          name,
                          if (duration != null) ...<Widget>[
                            const SizedBox(width: 8),
                            duration,
                          ],
                          const SizedBox(width: 12),
                          Text(
                            trailing,
                            key: Key('record_time_$i'),
                            style: ChaffType.meta,
                          ),
                        ],
                      );
                    }
                    // Line 2 is the time alone, anchored where the trailing
                    // sits on a one-line row — the right edge. Everything the
                    // row carries is on screen; nothing ellipsizes but the
                    // name, and the name has the whole line.
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            icon,
                            const SizedBox(width: 12),
                            name,
                            if (duration != null) ...<Widget>[
                              const SizedBox(width: 8),
                              duration,
                            ],
                          ],
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          width: double.infinity,
                          child: Text(
                            trailing,
                            key: Key('record_time_$i'),
                            style: ChaffType.meta,
                            textAlign: TextAlign.right,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// What the row says.
  static String _label(SpaceRecord record, L10n l10n) {
    if (record.name.isNotEmpty) return record.name;
    return switch (record.kind) {
      RecordKind.note => record.preview,
      RecordKind.audio => _mmss(record.duration ?? Duration.zero),
      RecordKind.photo => l10n.recordPhotoLabel,
    };
  }

  /// The duration a named recording shows beside its name, or `null`.
  static String? _durationBeside(SpaceRecord record) {
    if (record.kind != RecordKind.audio || record.name.isEmpty) return null;
    return _mmss(record.duration ?? Duration.zero);
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';

  /// The width [text] occupies in `ChaffType.meta` at [scale].
  static double _metaWidth(String text, TextScaler scale) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: ChaffType.meta),
      textDirection: TextDirection.ltr,
      textScaler: scale,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  static String _mmss(Duration d) =>
      '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
}

/// Not a design figure — a floor, the same number the parked `textScaler` cases
/// in `text_scaling_screens_2_to_5_test.dart` assert against, so the fix and
/// its proof measure the same thing.
const double _minReadableName = 64;

/// The record list's corner control — the way to the duress screen.
class _MoreButton extends StatelessWidget {
  const _MoreButton({this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    key: const Key('duress_open'),
    onPressed: onPressed ?? () {},
    icon: Semantics(
      label: L10n.of(context)!.duressOpenSemantics,
      child: ChaffIcon(ChaffGlyph.more, size: 22, color: ChaffColors.boneDim),
    ),
  );
}

/// New note, new recording, new photograph.
class _CaptureActions extends StatelessWidget {
  const _CaptureActions({
    required this.onNote,
    required this.onAudio,
    required this.onPhoto,
  });

  final void Function(RecordRef?) onNote;
  final VoidCallback onAudio;
  final VoidCallback onPhoto;

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context)!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _CaptureButton(
          glyph: ChaffGlyph.note,
          tag: 'note',
          semanticLabel: l10n.captureNoteSemantics,
          // `null` opens an empty editor — there is no "new note" record until
          // something is typed, because an empty note would occupy a row the
          // user cannot tell from one they wrote and forgot.
          onPressed: () => onNote(null),
        ),
        const SizedBox(width: ChaffMetrics.rhythm),
        // The permission is asked for on the screen these open, not here.
        _CaptureButton(
          glyph: ChaffGlyph.audio,
          tag: 'audio',
          semanticLabel: l10n.captureAudioSemantics,
          onPressed: onAudio,
        ),
        const SizedBox(width: ChaffMetrics.rhythm),
        _CaptureButton(
          glyph: ChaffGlyph.photo,
          tag: 'photo',
          semanticLabel: l10n.capturePhotoSemantics,
          onPressed: onPhoto,
        ),
      ],
    );
  }
}

class _CaptureButton extends StatelessWidget {
  const _CaptureButton({
    required this.glyph,
    required this.tag,
    required this.semanticLabel,
    this.onPressed,
  });

  final ChaffGlyph glyph;
  final String tag;

  /// Button.
  final String semanticLabel;

  /// Kept nullable so that a control which is ever unavailable is inert rather
  /// than absent — the empty state of the record list is three capture buttons
  /// and nothing else, and a missing button would be a state that distinguishes
  /// itself.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    // `tap=true`, both with an empty label.
    return FloatingActionButton(
      heroTag: tag,
      key: Key('capture_$tag'),
      onPressed: onPressed ?? () {},
      // Square and unelevated by theme; the shape is restated here only so a
      // future Material default cannot round it silently.
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      child: Semantics(label: semanticLabel, child: ChaffIcon(glyph, size: 22)),
    );
  }
}
