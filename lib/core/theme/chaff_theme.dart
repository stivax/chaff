/// The single [ThemeData], built from `tokens.dart`.
library;

import 'package:flutter/material.dart';

import 'tokens.dart';

abstract final class ChaffTheme {
  static ThemeData get dark {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      // `primary` is the single accent. There is no secondary and no tertiary
      // that means anything: both are aliased to it so that a widget reaching
      // for one cannot introduce a colour the system does not have.
      primary: ChaffColors.amber,
      onPrimary: ChaffColors.voidGround,
      secondary: ChaffColors.amber,
      onSecondary: ChaffColors.voidGround,
      // `error` is deliberately not an error colour. Material insists on the
      // slot.
      error: ChaffColors.bone,
      onError: ChaffColors.voidGround,
      surface: ChaffColors.voidGround,
      onSurface: ChaffColors.bone,
      surfaceContainerHighest: ChaffColors.field,
      onSurfaceVariant: ChaffColors.boneDim,
      outline: ChaffColors.edgeControl,
      outlineVariant: ChaffColors.edgeRule,
    );

    const zero = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(ChaffMetrics.radius)),
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: ChaffColors.voidGround,
      canvasColor: ChaffColors.voidGround,
      splashColor: ChaffColors.amberDeep.withValues(alpha: 0.25),
      highlightColor: ChaffColors.raised,
      dividerColor: ChaffColors.edgeRule,
      fontFamily: ChaffType.sans,

      textTheme: const TextTheme(
        bodyLarge: ChaffType.body,
        bodyMedium: ChaffType.body,
        bodySmall: ChaffType.caption,
        titleMedium: ChaffType.record,
        labelLarge: ChaffType.failure,
        labelMedium: ChaffType.meta,
      ),

      iconTheme: const IconThemeData(color: ChaffColors.bone, size: 24),

      dividerTheme: const DividerThemeData(
        color: ChaffColors.edgeRule,
        thickness: ChaffMetrics.hairline,
        space: ChaffMetrics.hairline,
      ),

      // Square, hairline-bounded, filled with the raised surface. The focused
      // border is the one place the accent appears on the unlock screen.
      inputDecorationTheme: const InputDecorationTheme(
        filled: true,
        fillColor: ChaffColors.field,
        // `counterText` is not a theme property; the field sets it. There is no
        // character counter anywhere — it is a measurement of the secret,
        // visible over a shoulder.
        border: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: ChaffColors.edgeControl,
            width: ChaffMetrics.hairline,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: ChaffColors.edgeControl,
            width: ChaffMetrics.hairline,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: ChaffColors.amber,
            width: ChaffMetrics.hairline * 2,
          ),
        ),
        // `errorBorder` is the enabled border, unchanged.
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: ChaffColors.edgeControl,
            width: ChaffMetrics.hairline,
          ),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.zero,
          borderSide: BorderSide(
            color: ChaffColors.amber,
            width: ChaffMetrics.hairline * 2,
          ),
        ),
      ),

      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: ChaffColors.field,
        foregroundColor: ChaffColors.bone,
        elevation: ChaffMetrics.elevation,
        focusElevation: ChaffMetrics.elevation,
        hoverElevation: ChaffMetrics.elevation,
        highlightElevation: ChaffMetrics.elevation,
        shape: zero,
      ),

      listTileTheme: const ListTileThemeData(
        shape: zero,
        iconColor: ChaffColors.boneDim,
        textColor: ChaffColors.bone,
        minVerticalPadding: ChaffMetrics.rhythm,
      ),

      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: ChaffColors.amber,
        linearTrackColor: ChaffColors.field,
        circularTrackColor: ChaffColors.field,
      ),

      // No `pageTransitionsTheme`, and the absence is the honest answer.
    );
  }
}
