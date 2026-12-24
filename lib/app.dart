/// The application shell: eleven screens, one lifecycle rule.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get_it/get_it.dart';

import 'core/container/container_location.dart';
import 'core/container/setup_settings.dart';
import 'core/platform/capture.dart';
import 'core/platform/quick_exit.dart';
import 'core/platform/root_back.dart';
import 'core/theme/chaff_theme.dart';
import 'core/widgets/exit_scrub.dart';
import 'features/audio/presentation/cubit/audio_cubit.dart';
import 'features/audio/presentation/pages/audio_page.dart';
import 'features/camera/presentation/cubit/camera_cubit.dart';
import 'features/camera/presentation/pages/camera_page.dart';
import 'features/duress/presentation/cubit/duress_cubit.dart';
import 'features/duress/presentation/pages/duress_page.dart';
import 'features/photo_view/presentation/cubit/photo_view_cubit.dart';
import 'features/photo_view/presentation/pages/photo_view_page.dart';
import 'features/playback/presentation/cubit/playback_cubit.dart';
import 'features/playback/presentation/pages/playback_page.dart';
import 'features/rename/presentation/cubit/rename_cubit.dart';
import 'features/rename/presentation/pages/rename_page.dart';
import 'features/note/presentation/cubit/note_cubit.dart';
import 'features/note/presentation/pages/note_page.dart';
import 'features/setup/presentation/cubit/setup_cubit.dart';
import 'features/setup/presentation/pages/setup_page.dart';
import 'core/session/record_ref.dart';
import 'features/space/domain/entities/space_record.dart';
import 'features/space/presentation/cubit/space_cubit.dart';
import 'features/space/presentation/pages/space_page.dart';
import 'features/unlock/presentation/cubit/unlock_cubit.dart';
import 'features/unlock/presentation/cubit/unlock_state.dart';
import 'features/unlock/presentation/pages/class_choice_page.dart';
import 'features/unlock/presentation/pages/unlock_page.dart';
import 'features/unlock/presentation/widgets/confirm_control.dart'
    show confirmLongPressDeadline;
import 'l10n/app_localizations.dart';

class ChaffApp extends StatelessWidget {
  const ChaffApp({
    required this.locator,
    required this.hasContainer,
    super.key,
  });

  final GetIt locator;

  /// Whether a container file already exists — read once in `main()` and
  /// carried in; `false` routes the first thing on screen to setup.
  final bool hasContainer;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // No title string.
      title: '',
      debugShowCheckedModeBanner: false,
      // One theme, and `themeMode` pinned so the device's light setting cannot
      // produce a second one.
      theme: ChaffTheme.dark,
      darkTheme: ChaffTheme.dark,
      themeMode: ThemeMode.dark,
      localizationsDelegates: const <LocalizationsDelegate<Object>>[
        L10n.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: L10n.supportedLocales,
      // No `locale:` here, so the phone decides: the first of its languages
      // that Chaff has, otherwise English, which is first in
      // [L10n.supportedLocales].
      home: ChaffHome(locator: locator, hasContainer: hasContainer),
    );
  }
}

/// `photo` is the camera and `viewer` is the photo viewer, and the two are
/// named apart on purpose: one takes a photograph and one looks at one, and a
/// single value doing both would make the screen the user is on depend on how
/// they got there.
enum _Screen {
  setup,
  unlock,

  /// The class question after a long press — the unlock screen's Cubit, a
  /// screen of its own so that `_leaveSpace` removes it like any other.
  classChoice,
  space,
  note,
  audio,
  photo,
  playback,
  viewer,
  rename,

  /// The duress screen — the duress secret, from the record list's corner.
  duress,
}

/// The lifecycle rule as one pure decision, so the table is pinned by a test
/// rather than by reading this file.
bool leavesSpaceOn(
  AppLifecycleState state, {
  required bool captureRequestInFlight,
}) => switch (state) {
  AppLifecycleState.paused ||
  AppLifecycleState.hidden ||
  AppLifecycleState.detached => true,
  AppLifecycleState.inactive => !captureRequestInFlight,
  _ => false,
};

/// The one exception to three paths, one behaviour, as a pure decision — the
/// shape of [leavesSpaceOn], so the table is pinned by a test rather than by
/// reading this file.
bool buffersNoteDraft({required bool fromQuickExit}) => !fromQuickExit;

/// An ordinary lifecycle pause — a call, the notification shade, Home, the task
/// switcher — finishes the recording and adds its record; the quick exit and
/// the back gesture discard it.
bool keepsRecording({required bool fromQuickExit}) => !fromQuickExit;

class ChaffHome extends StatefulWidget {
  const ChaffHome({
    required this.locator,
    required this.hasContainer,
    super.key,
  });

  final GetIt locator;
  final bool hasContainer;

  @override
  State<ChaffHome> createState() => _ChaffHomeState();
}

class _ChaffHomeState extends State<ChaffHome> with WidgetsBindingObserver {
  _Screen _screen = _Screen.unlock;

  /// The one "initialised" signal, snapshot at startup and flipped by exactly
  /// two events: setup completing in front of us, or a resumed check finding
  /// the fill completed behind our backs.
  late bool _hasContainer = widget.hasContainer;

  /// Read once at startup, synchronously: these are choices from a file, and an
  /// async hop here would mean a frame rendered under defaults the user may
  /// have overridden.
  SetupSettings get _settings => _settingsCache ??= _readSettings();
  SetupSettings? _settingsCache;

  SetupSettings _readSettings() {
    try {
      return widget.locator<SetupSettingsStore>().load();
    } catch (_) {
      return const SetupSettings.defaults();
    }
  }

  /// Install-time choices govern from first use, not from next launch.
  void _adoptInstallChoices() {
    _settingsCache = null;
    _quickExit?.mode = _settings.quickExit;
  }

  QuickExit? _quickExit;
  StreamSubscription<void>? _quickExitSub;
  StreamSubscription<void>? _rootBackSub;

  /// Held, not provided per screen.
  SpaceCubit? _space;

  /// Held like [_space], and for the same reason.
  UnlockCubit? _unlock;

  /// Held like [_space], and for its reason plus one more.
  NoteCubit? _note;

  /// Held for [_note]'s reason, one screen over.
  AudioCubit? _audio;

  /// A `create:` provider closes its Cubit when the screen is disposed, which
  /// is on the frame after `_leaveSpace()` — and a pause that goes on to
  /// `paused` draws no frame.
  PlaybackCubit? _player;
  PhotoViewCubit? _viewer;
  RenameCubit? _renamer;

  /// The duress screen's Cubit, held here for the same reason.
  DuressCubit? _duress;

  /// The pages holding typed text register their clear here, and [_leaveSpace]
  /// runs them without waiting for a frame.
  final ExitScrub _scrub = ExitScrub();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _screen = _hasContainer ? _Screen.unlock : _Screen.setup;

    try {
      final quickExit = widget.locator<QuickExit>()..mode = _settings.quickExit;
      _quickExit = quickExit;
      // The volume-key quick exit is withdrawn to post-MVP.
    } catch (_) {
      // No registration (tests pump `ChaffApp` without one): the quick exit
      // simply does not exist in that process, which is also its behaviour on
      // any device where the channel never answers.
    }

    // A root Back Android refused to send behind.
    if (widget.locator.isRegistered<RootBack>()) {
      _rootBackSub = widget.locator<RootBack>().refusals.listen(
        (_) => _leaveSpace(),
      );
    }
  }

  @override
  void dispose() {
    unawaited(_quickExitSub?.cancel());
    unawaited(_rootBackSub?.cancel());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (leavesSpaceOn(
      state,
      captureRequestInFlight: CapturePermissions.requestInFlight,
    )) {
      _leaveSpace();
    } else if (state == AppLifecycleState.resumed && !_hasContainer) {
      // The fill may have finished while we were backgrounded. Existence of the
      // file is still the only signal checked here; anything else (a corrupt
      // bitmap included) stays out of this decision.
      if (_containerExists()) {
        setState(() {
          _hasContainer = true;
          _screen = _Screen.unlock;
        });
        _adoptInstallChoices();
      }
      _quickExit?.reset();
    } else if (state == AppLifecycleState.resumed) {
      _quickExit?.reset();
    }
  }

  /// Ends whatever is open: commit, then zero.
  void _leaveSpace({bool fromQuickExit = false}) {
    final space = _space;
    final unlock = _unlock;
    final note = _note;
    final audio = _audio;
    final player = _player;
    final viewer = _viewer;
    final renamer = _renamer;
    final duress = _duress;
    _space = null;
    _unlock = null;
    _note = null;
    _audio = null;
    _player = null;
    _viewer = null;
    _renamer = null;
    _duress = null;
    setState(() {
      _screen = _hasContainer ? _Screen.unlock : _Screen.setup;
    });
    // A decoded photograph in `imageCache` is plaintext in memory that outlives
    // the session that decrypted it.
    imageCache
      ..clear()
      ..clearLiveImages();
    // An ordinary lifecycle pause buffers the open editor's draft into the
    // session before the commit below reads it; the quick exit does not.
    if (buffersNoteDraft(fromQuickExit: fromQuickExit)) {
      note?.bufferDraft();
    }
    // The quick exit and the back gesture keep discarding — the back gesture
    // through the page's own `PopScope`, which this path never reaches.
    if (keepsRecording(fromQuickExit: fromQuickExit)) {
      audio?.keep();
    }
    // Typed text, now, and after the draft is buffered.
    _scrub.run();
    unawaited(audio?.close());
    unawaited(note?.close());
    // Each drops what it shows inside `close()`'s synchronous stretch, and is
    // closed before a read still in flight can land in it.
    unawaited(player?.close());
    unawaited(viewer?.close());
    unawaited(renamer?.close());
    unawaited(duress?.close());
    unawaited(space?.close());
    unawaited(unlock?.close());
    // One frame asked for even if the lifecycle stops frames, so the old tree —
    // which holds its own references to what the Cubits just dropped — is torn
    // down without waiting for the user to come back.
    SchedulerBinding.instance.scheduleForcedFrame();
  }

  /// The unlock screen ⇄ the class choice.
  void _onUnlockState(BuildContext context, UnlockState state) {
    if (state is UnlockChoosing) {
      if (_screen != _Screen.classChoice) {
        setState(() => _screen = _Screen.classChoice);
      }
    } else if (state is UnlockSuccess) {
      _enterSpace();
    } else if (_screen == _Screen.classChoice) {
      setState(() => _screen = _Screen.unlock);
    }
  }

  /// Re-reads existence off the one registered location; environments without
  /// one simply cannot gain a container behind our backs.
  bool _containerExists() {
    try {
      return widget.locator<ContainerLocation>().hasContainer();
    } catch (_) {
      return false;
    }
  }

  /// The unlock screen → the record list. Idempotent — see [_onUnlockState]:
  /// two listeners may report one success, and a second [SpaceCubit] would be a
  /// Cubit nobody closes.
  void _enterSpace() {
    if (_space != null) return;
    setState(() {
      _space = widget.locator<SpaceCubit>()..load();
      _screen = _Screen.space;
    });
  }

  /// Setup finished: the fill either landed or was refused, and only landing
  /// brings the user forward.
  void _setupDone() {
    setState(() {
      _hasContainer = true;
      _screen = _Screen.unlock;
      _adoptInstallChoices();
    });
  }

  /// The record list → the note screen. `null` is a new note.
  void _openNote(RecordRef? ref) {
    setState(() {
      _note = widget.locator<NoteCubit>()..load(ref);
      _screen = _Screen.note;
    });
  }

  /// The gate is the wall, moved to before the screen opens, and it is the last
  /// resort rather than the working mode.
  void _openCapture(_Screen screen) {
    final kind = switch (screen) {
      _Screen.audio => RecordKind.audio,
      _Screen.photo => RecordKind.photo,
      _ => null,
    };
    final space = _space;
    if (kind != null && space != null && !space.captureAllowed(kind)) {
      _leaveSpace();
      return;
    }
    setState(() {
      if (screen == _Screen.audio) {
        _audio = widget.locator<AudioCubit>()..begin();
      }
      _screen = screen;
    });
  }

  /// The record list → the playback screen. Only a recording's row reaches
  /// this.
  void _openPlayback(RecordRef ref) {
    setState(() {
      _player = widget.locator<PlaybackCubit>()..load(ref);
      _screen = _Screen.playback;
    });
  }

  /// The playback screen → the record list. The sound has already stopped by
  /// here — the Cubit's `close()` does it, and `MainActivity.onPause` does it
  /// again on the lifecycle path.
  void _closePlayback() {
    final player = _player;
    setState(() {
      _player = null;
      _screen = _Screen.space;
    });
    unawaited(player?.close());
  }

  /// The record list → the photo viewer. Only a photograph's row reaches this.
  void _openViewer(RecordRef ref) {
    setState(() {
      _viewer = widget.locator<PhotoViewCubit>()..load(ref);
      _screen = _Screen.viewer;
    });
  }

  /// The photo viewer → the record list, dropping the decoded photograph.
  void _closeViewer() {
    final viewer = _viewer;
    setState(() {
      _viewer = null;
      _screen = _Screen.space;
    });
    imageCache
      ..clear()
      ..clearLiveImages();
    unawaited(viewer?.close());
  }

  /// The record list → the rename screen, from a long press on any row.
  void _openRename(RecordRef ref) {
    setState(() {
      _renamer = widget.locator<RenameCubit>()..load(ref);
      _screen = _Screen.rename;
    });
  }

  /// The record list → the duress screen.
  void _openDuress() {
    setState(() {
      // A second press in the same turn must not orphan the first Cubit.
      _duress ??= widget.locator<DuressCubit>();
      _screen = _Screen.duress;
    });
  }

  /// The duress screen → the record list. No reload: a duress secret is not a
  /// record, and the list reads nothing it changed.
  void _closeDuress() {
    final duress = _duress;
    setState(() {
      _duress = null;
      _screen = _Screen.space;
    });
    unawaited(duress?.close());
  }

  /// The rename screen → the record list, reloading the list.
  void _closeRename() {
    final renamer = _renamer;
    setState(() {
      _renamer = null;
      _screen = _Screen.space;
    });
    _space?.load();
    unawaited(renamer?.close());
  }

  /// The capture is in the session's buffer by now, not on disk, and the record
  /// list reads the session for exactly that reason.
  void _closeCapture() {
    final audio = _audio;
    setState(() {
      _audio = null;
      _screen = _Screen.space;
    });
    _space?.load();
    unawaited(audio?.close());
  }

  /// The note screen → the record list, reloading the list.
  void _closeNote() {
    final note = _note;
    setState(() {
      _note = null;
      _screen = _Screen.space;
    });
    _space?.load();
    unawaited(note?.close());
  }

  @override
  Widget build(BuildContext context) {
    final space = _space;
    if (_screen == _Screen.setup) {
      // `create:`, because setup is one pass: done removes the branch, and a
      // failure retry stays inside this same provider. Nothing before the fill
      // survives past [SetupDone], and nothing after it reuses this.
      return BlocProvider<SetupCubit>(
        create: (_) => widget.locator<SetupCubit>()..begin(),
        child: SetupPage(onDone: _setupDone),
      );
    }
    if (_screen == _Screen.unlock ||
        _screen == _Screen.classChoice ||
        space == null) {
      // `.value`, because this state owns the Cubit's life — see [_leaveSpace]
      // and the note on [_unlock]. Created lazily here: a lifecycle event can
      // close the previous one after the last build, and a Cubit is closed
      // once.
      return BlocProvider<UnlockCubit>.value(
        value: _unlock ??= widget.locator<UnlockCubit>(),
        // The listener is the shell's, and it sits above both screens, so the
        // one element outlives the switch between them.
        child: BlocListener<UnlockCubit, UnlockState>(
          listener: _onUnlockState,
          child: _screen == _Screen.classChoice
              ? const ClassChoicePage()
              : UnlockPage(
                  onOpened: _enterSpace,
                  scrub: _scrub,
                  longPressDeadline: confirmLongPressDeadline(
                    _settings.longPress,
                  ),
                ),
        ),
      );
    }

    // `.value`, because this state owns the Cubit's life — see [_leaveSpace]. A
    // `create:` here would dispose it on every move to the note screen.
    return BlocProvider<SpaceCubit>.value(
      value: space,
      child: switch (_screen) {
        // `_note` cannot be null here, for [_openPlayback]'s reason: the only
        // way into this branch is [_openNote], which sets it in the same
        // `setState`. `.value`, because this state owns the Cubit's life — see
        // the note on [_note].
        _Screen.note when _note != null => BlocProvider<NoteCubit>.value(
          value: _note!,
          child: NotePage(onLeft: _closeNote, scrub: _scrub),
        ),
        // `_audio` cannot be null here: the only way into this branch is
        // [_openCapture], which sets it in the same `setState`. `.value`,
        // because this state owns the Cubit's life — see the note on [_audio].
        _Screen.audio when _audio != null => BlocProvider<AudioCubit>.value(
          value: _audio!,
          child: AudioPage(onLeft: _closeCapture),
        ),
        _Screen.photo => BlocProvider<CameraCubit>(
          create: (_) => widget.locator<CameraCubit>()..begin(),
          child: CameraPage(
            onLeft: _closeCapture,
            // `_leaveSpace()` is exactly what the gate in [_openCapture] does
            // and exactly what a pause does — the commit, the keys, the unlock
            // screen.
            onExhausted: () => _leaveSpace(),
          ),
        ),
        // `_player` cannot be null here: the only way into this branch is
        // [_openPlayback], which sets it in the same `setState`. `.value`,
        // because this state owns the Cubit's life.
        _Screen.playback when _player != null =>
          BlocProvider<PlaybackCubit>.value(
            value: _player!,
            child: PlaybackPage(onLeft: _closePlayback),
          ),
        // `_viewer` cannot be null here, for [_openPlayback]'s reason.
        _Screen.viewer when _viewer != null =>
          BlocProvider<PhotoViewCubit>.value(
            value: _viewer!,
            child: PhotoViewPage(onLeft: _closeViewer),
          ),
        // `_renamer` cannot be null here, for [_openPlayback]'s reason.
        _Screen.rename when _renamer != null => BlocProvider<RenameCubit>.value(
          value: _renamer!,
          child: RenamePage(onLeft: _closeRename, scrub: _scrub),
        ),
        // `_duress` cannot be null here, for [_openPlayback]'s reason. Held by
        // the shell, not by a `create:` provider: the secret lives in the Cubit
        // for the length of one call, and that call may be in flight when the
        // space is left.
        _Screen.duress when _duress != null => BlocProvider<DuressCubit>.value(
          value: _duress!,
          child: DuressPage(onLeft: _closeDuress, scrub: _scrub),
        ),
        _ => SpacePage(
          onLeft: _leaveSpace,
          onDuress: _openDuress,
          onNote: _openNote,
          onAudio: () => _openCapture(_Screen.audio),
          onPhoto: () => _openCapture(_Screen.photo),
          onPlay: _openPlayback,
          onView: _openViewer,
          onRename: _openRename,
          longPressDeadline: confirmLongPressDeadline(_settings.longPress),
        ),
      },
    );
  }
}
