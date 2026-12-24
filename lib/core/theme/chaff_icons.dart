/// The drawn icon set.
library;

import 'package:flutter/widgets.dart';

import 'tokens.dart';

enum ChaffGlyph {
  /// A note. Replaces `Icons.circle`, which was a dot with no reason to be
  /// round in a system whose corner radius is zero.
  note,

  /// A recording, and the running level on the recording screen. Replaces
  /// `Icons.music_note` — this is a field recording, not music.
  audio,

  /// A photograph. Replaces `Icons.crop_square`.
  photo,

  /// The confirm control on the unlock screen. Replaces `Icons.arrow_forward`.
  confirm,

  /// Stop, on the playback screen. A filled square, the universal stop mark.
  stop,

  /// Play, on the playback screen. The one glyph in the set that is not built
  /// on 0°, 45° and 90°, and the exception is recorded rather than quietly
  /// taken.
  play,

  /// The shutter on the camera screen.
  shutter,

  /// The front/back toggle on the camera screen.
  facing,

  /// Jump back, on the playback screen — two filled triangles pointing left.
  skipBack,

  skipForward,

  /// A pencil at 45°: two parallel shaft sides, the end edge opposite the tip,
  /// and a filled cone where the writing end is. The set's construction rules
  /// hold — 0°/45°/90°, one fill, and the fill is a solid mark rather than
  /// shading.
  edit,

  /// A check built from two 45° segments, the same stroke as everything else;
  /// the miter join at the vertex is the point of the glyph.
  save,

  /// More, in the record list's corner.
  more,
}

/// The geometry of one glyph: straight segments and rectangles on the 24 unit
/// canvas. Data rather than paint calls, for one reason.
sealed class GlyphOp {
  const GlyphOp();
}

/// A straight segment, butt-capped.
class GlyphLine extends GlyphOp {
  const GlyphLine(this.x1, this.y1, this.x2, this.y2);
  final double x1, y1, x2, y2;
}

/// A rectangle, stroked or filled.
class GlyphRect extends GlyphOp {
  const GlyphRect(this.x, this.y, this.w, this.h, {this.filled = false});
  final double x, y, w, h;
  final bool filled;
}

/// A polyline through [points] as `[x0, y0, x1, y1, …]`.
class GlyphPath extends GlyphOp {
  const GlyphPath(this.points, {this.filled = false});
  final List<double> points;
  final bool filled;
}

/// One half of [ChaffGlyph.facing], derived from [side] (-1 left, +1 right) so
/// the two are mirror images by construction. Two hand-written coordinate sets
/// drift apart under editing, and the drift shows up as an asymmetric icon
/// nobody reports.
List<double> _facingHalf(double side) {
  const centre = 12.0;
  final near = centre + 4 * side;
  final far = centre + 8 * side;
  return <double>[near, 4, far, 4, far, 20, near, 20];
}

/// One triangle of the skip pair, pointing at [direction] (-1 left, +1 right)
/// with its nose at [x].
List<double> _skipTriangle(double direction, double x) => <double>[
  x,
  5,
  x + 7 * direction,
  12,
  x,
  19,
];

/// One corner bracket opening away from its corner.
List<double> _corner(double x, double y, double sx, double sy) => <double>[
  x,
  y + 5 * sy,
  x,
  y,
  x + 5 * sx,
  y,
];

/// The single source for both the painter and the design page.
final Map<ChaffGlyph, List<GlyphOp>> chaffGlyphGeometry =
    Map<ChaffGlyph, List<GlyphOp>>.unmodifiable(<ChaffGlyph, List<GlyphOp>>{
      ChaffGlyph.note: <GlyphOp>[const GlyphRect(7, 7, 10, 10, filled: true)],
      // Four bars of falling height: a level meter, not a quaver.
      ChaffGlyph.audio: const <GlyphOp>[
        GlyphLine(5, 9, 5, 15),
        GlyphLine(9, 5, 9, 19),
        GlyphLine(13, 8, 13, 16),
        GlyphLine(17, 11, 17, 13),
      ],
      ChaffGlyph.photo: const <GlyphOp>[
        GlyphRect(4, 6, 16, 12),
        GlyphRect(9, 10, 6, 4, filled: true),
      ],
      // A chevron standing on a rule — a direction, not a "send".
      ChaffGlyph.confirm: const <GlyphOp>[
        GlyphLine(3, 19, 21, 19),
        GlyphPath(<double>[9, 4, 15, 10, 9, 16]),
      ],
      ChaffGlyph.stop: const <GlyphOp>[GlyphRect(6, 6, 12, 12, filled: true)],
      // Vertices (8,4) (19,12) (8,20). Not 45°, and that is the one deliberate
      // exception in the set — see [ChaffGlyph.play].
      ChaffGlyph.play: const <GlyphOp>[
        GlyphPath(<double>[8, 4, 19, 12, 8, 20], filled: true),
      ],
      // Four corner brackets: an aperture without a circle.
      ChaffGlyph.shutter: <GlyphOp>[
        GlyphPath(_corner(4, 4, 1, 1)),
        GlyphPath(_corner(20, 4, -1, 1)),
        GlyphPath(_corner(4, 20, 1, -1)),
        GlyphPath(_corner(20, 20, -1, -1)),
      ],
      ChaffGlyph.facing: <GlyphOp>[
        GlyphPath(_facingHalf(-1)),
        GlyphPath(_facingHalf(1)),
      ],
      ChaffGlyph.skipBack: <GlyphOp>[
        GlyphPath(_skipTriangle(-1, 11), filled: true),
        GlyphPath(_skipTriangle(-1, 20), filled: true),
      ],
      ChaffGlyph.skipForward: <GlyphOp>[
        GlyphPath(_skipTriangle(1, 13), filled: true),
        GlyphPath(_skipTriangle(1, 4), filled: true),
      ],
      // A pencil at 45°: the two shaft sides, the end edge opposite the tip,
      // and the filled cone at the writing end.
      ChaffGlyph.edit: const <GlyphOp>[
        GlyphLine(6, 14, 14, 6),
        GlyphLine(10, 18, 18, 10),
        GlyphLine(14, 6, 18, 10),
        GlyphPath(<double>[6, 14, 10, 18, 5, 19], filled: true),
      ],
      ChaffGlyph.save: const <GlyphOp>[
        GlyphPath(<double>[5, 13, 10, 18, 19, 7]),
      ],
      ChaffGlyph.more: const <GlyphOp>[
        GlyphRect(4, 10, 4, 4, filled: true),
        GlyphRect(10, 10, 4, 4, filled: true),
        GlyphRect(16, 10, 4, 4, filled: true),
      ],
    });

/// [glyph] as SVG element markup on a 24 unit viewBox.
String svgFor(ChaffGlyph glyph) {
  String n(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();
  final parts = <String>[];
  for (final op in chaffGlyphGeometry[glyph]!) {
    switch (op) {
      case GlyphRect(:final x, :final y, :final w, :final h, :final filled):
        parts.add(
          '<rect x="${n(x)}" y="${n(y)}" width="${n(w)}" height="${n(h)}" '
          '${filled ? 'fill="currentColor"' : 'stroke="currentColor" '
                    'stroke-width="2" fill="none"'}/>',
        );
      case GlyphLine(:final x1, :final y1, :final x2, :final y2):
        parts.add(
          '<path d="M${n(x1)} ${n(y1)}L${n(x2)} ${n(y2)}" '
          'stroke="currentColor" stroke-width="2" fill="none"/>',
        );
      case GlyphPath(:final points, :final filled):
        final d = StringBuffer('M${n(points[0])} ${n(points[1])}');
        for (var i = 2; i < points.length; i += 2) {
          d.write('L${n(points[i])} ${n(points[i + 1])}');
        }
        if (filled) d.write('Z');
        parts.add(
          '<path d="$d" ${filled ? 'fill="currentColor"' : 'stroke="currentColor" '
                    'stroke-width="2" fill="none"'}/>',
        );
    }
  }
  return parts.join();
}

class ChaffIcon extends StatelessWidget {
  const ChaffIcon(this.glyph, {this.size = 24, this.color, super.key});

  final ChaffGlyph glyph;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? IconTheme.of(context).color ?? ChaffColors.bone;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _GlyphPainter(glyph, resolved),
        // The glyph carries no meaning of its own to a screen reader; the
        // control that contains it owns the label.
        isComplex: false,
      ),
    );
  }
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color);

  final ChaffGlyph glyph;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 24.0;
    canvas.save();
    canvas.scale(k);

    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.butt
      ..strokeJoin = StrokeJoin.miter;
    final fill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;

    for (final op in chaffGlyphGeometry[glyph]!) {
      switch (op) {
        case GlyphRect(:final x, :final y, :final w, :final h, :final filled):
          canvas.drawRect(Rect.fromLTWH(x, y, w, h), filled ? fill : stroke);
        case GlyphLine(:final x1, :final y1, :final x2, :final y2):
          canvas.drawLine(Offset(x1, y1), Offset(x2, y2), stroke);
        case GlyphPath(:final points, :final filled):
          final path = Path()..moveTo(points[0], points[1]);
          for (var i = 2; i < points.length; i += 2) {
            path.lineTo(points[i], points[i + 1]);
          }
          if (filled) path.close();
          canvas.drawPath(path, filled ? fill : stroke);
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlyphPainter old) =>
      old.glyph != glyph || old.color != color;
}
