/// The three choices the setup screen records, and the file they live in.
library;

import 'dart:io';
import 'dart:typed_data';

import 'container_location.dart';

/// The long-press deadline.
enum LongPressMode {
  /// The framework's own `kLongPressTimeout` (500 ms).
  standard,

  /// A steadier target: gloves or a trembling hand. Exactly 1000 ms.
  longer,
}

/// `longer`'s deadline. Recorded beside the enum so the choice and its value
/// are one fact; `standard` deliberately has no twin here — its value is the
/// framework's `kLongPressTimeout`, and copying it here would let them drift.
const Duration longPressLongerDeadline = Duration(milliseconds: 1000);

/// How the quick exit is keyed.
enum QuickExitMode {
  chord,

  /// One volume key — faster, and easier to trigger while reaching.
  single,
}

class SetupSettings {
  const SetupSettings({
    required this.destructionArmed,
    required this.longPress,
    required this.quickExit,
  });

  const SetupSettings.defaults()
    : destructionArmed = false,
      longPress = LongPressMode.standard,
      quickExit = QuickExitMode.chord;

  /// Whether the container should destroy itself after ten wrong attempts. Off
  /// by default, and that direction is safe: an absent or unreadable file
  /// degrades to the setting that destroys nothing.
  final bool destructionArmed;

  final LongPressMode longPress;

  final QuickExitMode quickExit;

  @override
  bool operator ==(Object other) =>
      other is SetupSettings &&
      other.destructionArmed == destructionArmed &&
      other.longPress == longPress &&
      other.quickExit == quickExit;

  @override
  int get hashCode => Object.hash(destructionArmed, longPress, quickExit);
}

/// Four fixed bytes: `version, armed, longPress, quickExit`.
class SetupSettingsStore {
  SetupSettingsStore({required ContainerLocation location})
    : _file = File(location.settingsFile);

  static const int _version = 1;

  final File _file;

  /// Reads the choices, or returns the defaults.
  SetupSettings load() {
    Uint8List bytes;
    try {
      bytes = _file.readAsBytesSync();
    } catch (_) {
      return const SetupSettings.defaults();
    }
    if (bytes.length != 4 || bytes[0] != _version) {
      return const SetupSettings.defaults();
    }
    final armedByte = bytes[1];
    if (armedByte != 0 && armedByte != 1) {
      return const SetupSettings.defaults();
    }
    final longPress = LongPressMode.values.elementAtOrNull(bytes[2]);
    final quickExit = QuickExitMode.values.elementAtOrNull(bytes[3]);
    if (longPress == null || quickExit == null) {
      return const SetupSettings.defaults();
    }
    return SetupSettings(
      destructionArmed: armedByte == 1,
      longPress: longPress,
      quickExit: quickExit,
    );
  }

  /// Writes the choices. Best-effort `bool`: setup proceeds either way.
  bool save(SetupSettings settings) {
    final out = Uint8List(4);
    out[0] = _version;
    out[1] = settings.destructionArmed ? 1 : 0;
    out[2] = settings.longPress.index;
    out[3] = settings.quickExit.index;
    try {
      _file.writeAsBytesSync(out, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
