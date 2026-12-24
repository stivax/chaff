/// The design tokens, and the only place a colour, a size or a duration is
/// written down.
library;

import 'package:flutter/material.dart';

/// Colour.
abstract final class ChaffColors {
  /// Application background, every screen.
  static const Color voidGround = Color(0xFF0B0C0B);

  /// Input field, list row, any raised plane.
  static const Color field = Color(0xFF131513);

  /// Pressed state of a raised plane.
  static const Color raised = Color(0xFF1B1E1B);

  static const Color edgeControl = Color(0xFF616660);

  /// Decorative separation only — list rows, where the row's own text is the
  /// affordance. Never the sole identifier of a control.
  static const Color edgeRule = Color(0xFF2A2E29);

  /// Primary text. 15.29 on [voidGround].
  static const Color bone = Color(0xFFE6E3DC);

  /// Secondary text and timestamps. 7.20 on [voidGround].
  static const Color boneDim = Color(0xFF9A9E97);

  /// Disabled, and large text only. 4.06 — clears AA for large text and UI
  /// components, not for body copy.
  static const Color boneFaint = Color(0xFF6E7370);

  /// The single accent: focus ring, caret, active capture control. 8.71.
  static const Color amber = Color(0xFFD9A441);

  /// Pressed accent, and accent underlay only. 3.90.
  static const Color amberDeep = Color(0xFF8A6A2B);
}

/// Grid and shape.
abstract final class ChaffMetrics {
  static const double base = 4;
  static const double rhythm = 8;
  static const double gutter = 16;

  static const double minTarget = 48;

  /// Zero everywhere. Material 3's rounded defaults are overridden explicitly
  /// rather than left to a theme extension, because a component added later
  /// inherits the default and nothing fails.
  static const double radius = 0;

  /// Depth is a hairline and a step in surface token. There are no shadows: a
  /// shadow on [ChaffColors.voidGround] is invisible anyway, and Material 3's
  /// tonal elevation tints surfaces toward a seed colour this system does not
  /// have.
  static const double elevation = 0;

  static const double hairline = 1;
}

abstract final class ChaffMotion {
  /// One duration, and one curve. Not an aesthetic preference: an eased curve
  /// has a perceptible acceleration profile, and two profiles are two states.
  static const Duration duration = Duration(milliseconds: 120);
  static const Curve curve = Curves.linear;
}

/// The type scale.
abstract final class ChaffType {
  // IBM Plex, subset; its licence keeps the name for unmodified files.
  static const String sans = 'Chaff Sans';
  static const String mono = 'Chaff Mono';

  /// Never above 0.5 on Cyrillic. Wide tracking is the standard shortcut to
  /// "military" and it damages Cyrillic legibility more than Latin.
  static const double maxTracking = 0.5;

  static const TextStyle body = TextStyle(
    fontFamily: sans,
    fontSize: 16,
    fontWeight: FontWeight.w400,
    height: 24 / 16,
    color: ChaffColors.bone,
  );

  static const TextStyle bodyStrong = TextStyle(
    fontFamily: sans,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 24 / 16,
    color: ChaffColors.bone,
  );

  static const TextStyle record = TextStyle(
    fontFamily: sans,
    fontSize: 16,
    fontWeight: FontWeight.w500,
    height: 20 / 16,
    color: ChaffColors.bone,
  );

  /// Timestamps on the record list and the running duration on the recording
  /// screen.
  static const TextStyle meta = TextStyle(
    fontFamily: mono,
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 16 / 13,
    color: ChaffColors.boneDim,
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
  );

  static const TextStyle caption = TextStyle(
    fontFamily: sans,
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 18 / 13,
    color: ChaffColors.boneDim,
  );

  /// The one failure string, and nothing else.
  static const TextStyle failure = TextStyle(
    fontFamily: sans,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    height: 20 / 15,
    color: ChaffColors.bone,
  );
}
