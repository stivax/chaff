/// The palette's contrast figures, recomputed rather than remembered.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:chaff/core/theme/tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// WCAG 2.x relative luminance.
double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

double contrast(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  group('measured contrast', () {
    test('body text clears AAA on every surface', () {
      for (final surface in <Color>[
        ChaffColors.voidGround,
        ChaffColors.field,
        ChaffColors.raised,
      ]) {
        expect(
          contrast(ChaffColors.bone, surface),
          greaterThanOrEqualTo(7.0),
          reason: 'bone must stay AAA',
        );
      }
    });

    test('secondary text clears AA on every surface', () {
      for (final surface in <Color>[
        ChaffColors.voidGround,
        ChaffColors.field,
        ChaffColors.raised,
      ]) {
        expect(
          contrast(ChaffColors.boneDim, surface),
          greaterThanOrEqualTo(4.5),
        );
      }
    });

    test('the accent clears AAA, so it may set text and not only borders', () {
      expect(
        contrast(ChaffColors.amber, ChaffColors.voidGround),
        greaterThanOrEqualTo(7.0),
      );
    });

    test('an interactive boundary clears WCAG 1.4.11 on void and on field', () {
      // The 3.0 threshold for a non-text component. `edgeControl` measures 3.34
      // and 3.13; anything darker fails, and the unlock screen would then have
      // a field whose only boundary is invisible to a low-vision user.
      expect(
        contrast(ChaffColors.edgeControl, ChaffColors.voidGround),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        contrast(ChaffColors.edgeControl, ChaffColors.field),
        greaterThanOrEqualTo(3.0),
      );
    });

    test('the decorative rule is NOT a control boundary, and is proven so', () {
      // A negative control. If this ever clears 3.0 the two tokens have
      // converged, and the distinction the palette is built on has quietly
      // disappeared — at which point the positive assertion above passes for
      // the wrong reason.
      expect(
        contrast(ChaffColors.edgeRule, ChaffColors.voidGround),
        lessThan(3.0),
      );
    });

    test('bone.faint is not usable as body text, and the palette knows it', () {
      // Documented as large-text-and-UI only, at 4.06. The assertion states the
      // limit rather than the value, so a future adjustment upward is allowed
      // and an adjustment downward past the UI floor is not.
      final c = contrast(ChaffColors.boneFaint, ChaffColors.voidGround);
      expect(c, greaterThanOrEqualTo(3.0));
      expect(c, lessThan(4.5));
    });
  });

  group('there is no semantic colour', () {
    test('the palette contains no red, green or blue-dominant token', () {
      // Every token is a neutral or the single amber. A token whose hue is
      // dominated by one channel is how a success green or a failure red
      // enters.
      const palette = <Color>[
        ChaffColors.voidGround,
        ChaffColors.field,
        ChaffColors.raised,
        ChaffColors.edgeControl,
        ChaffColors.edgeRule,
        ChaffColors.bone,
        ChaffColors.boneDim,
        ChaffColors.boneFaint,
        ChaffColors.amber,
        ChaffColors.amberDeep,
      ];
      for (final c in palette) {
        final hsl = HSLColor.fromColor(c);
        final warm = hsl.hue >= 30 && hsl.hue <= 100;
        expect(
          hsl.saturation < 0.08 || warm,
          isTrue,
          reason: 'a saturated non-amber token entered the palette: $c',
        );
      }
    });
  });

  group('the launch window matches the application', () {
    test('colors.xml ink_void equals ChaffColors.voidGround', () {
      // The launch window exists in the interval where no Dart has run, so it
      // cannot read `tokens.dart` and the value is duplicated.
      final xml = File(
        'android/app/src/main/res/values/colors.xml',
      ).readAsStringSync();
      final match = RegExp(
        r'<color name="ink_void">#([0-9A-Fa-f]{6})</color>',
      ).firstMatch(xml);
      expect(match, isNotNull, reason: 'ink_void is missing from colors.xml');
      final fromXml = int.parse('FF${match!.group(1)!}', radix: 16);
      expect(fromXml, ChaffColors.voidGround.toARGB32());
    });

    test('no launch theme inherits a light parent, in any configuration', () {
      // The Flutter template shipped Theme.Light in values/ and Theme.Black in
      // values-night/, which is a white flash on every cold start for a device
      // in light mode.
      final dir = Directory('android/app/src/main/res');
      final styleFiles = dir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('styles.xml'))
          .toList();
      expect(styleFiles, isNotEmpty, reason: 'styles.xml disappeared');

      for (final f in styleFiles) {
        final parents = RegExp(
          r'parent="([^"]+)"',
        ).allMatches(f.readAsStringSync()).map((m) => m.group(1)!);
        expect(parents, isNotEmpty, reason: '${f.path} declares no parent');
        for (final parent in parents) {
          expect(
            parent.contains('Light'),
            isFalse,
            reason: '${f.path} inherits $parent',
          );
        }
      }
    });

    test('the launch window carries no mark, name or image', () {
      for (final path in <String>[
        'android/app/src/main/res/drawable/launch_background.xml',
        'android/app/src/main/res/drawable-v21/launch_background.xml',
      ]) {
        final body = File(path).readAsStringSync();
        expect(body, isNot(contains('<bitmap')));
        expect(body, isNot(contains('ic_launcher')));
      }
    });
  });
}
