/// The confirm control. A tap opens; a long press creates.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../../core/container/setup_settings.dart';
import '../../../../core/theme/chaff_icons.dart';
import '../../../../core/theme/tokens.dart';

/// The deadline [mode] resolves to. A function rather than inline arithmetic so
/// the mapping has one greppable home beside both constants it bridges: the
/// framework's own default here, `longPressLongerDeadline` in
/// `setup_settings.dart`.
Duration confirmLongPressDeadline(LongPressMode mode) =>
    mode == LongPressMode.longer ? longPressLongerDeadline : kLongPressTimeout;

class ConfirmControl extends StatelessWidget {
  const ConfirmControl({
    required this.semanticLabel,
    required this.onOpen,
    required this.onCreate,
    this.enabled = true,
    this.longPressDeadline = kLongPressTimeout,
    super.key,
  });

  final String semanticLabel;
  final VoidCallback onOpen;
  final VoidCallback onCreate;
  final bool enabled;

  /// The long press's deadline for this instance.
  final Duration longPressDeadline;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      // The label and the button class are declared here; BOTH actions are
      // deliberately not.
      button: true,
      enabled: enabled,
      label: semanticLabel,
      child: RawGestureDetector(
        // Only the long press lives here; the tap goes through `InkWell` below
        // unchanged. NOT `excludeFromSemantics`.
        gestures: <Type, GestureRecognizerFactory>{
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(duration: longPressDeadline),
                (instance) {
                  instance.onLongPress = enabled ? onCreate : null;
                },
              ),
        },
        child: InkWell(
          onTap: enabled ? onOpen : null,
          // On the unlock screen this border is the only thing that says a
          // control is there.
          borderRadius: BorderRadius.zero,
          child: Container(
            width: 72,
            height: ChaffMetrics.minTarget + ChaffMetrics.rhythm,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: ChaffColors.field,
              border: Border.all(
                color: enabled ? ChaffColors.edgeControl : ChaffColors.edgeRule,
                width: ChaffMetrics.hairline,
              ),
            ),
            child: ChaffIcon(
              ChaffGlyph.confirm,
              size: 26,
              color: enabled ? ChaffColors.amber : ChaffColors.boneFaint,
            ),
          ),
        ),
      ),
    );
  }
}
