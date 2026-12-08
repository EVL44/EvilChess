import 'dart:ui' as ui;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

/// An arrow to draw on the board, e.g. the engine's best move or a hint.
@immutable
class BoardArrow {
  const BoardArrow({required this.from, required this.to, required this.color});

  /// From a UCI move like `g1f3` (null if it isn't a board move).
  static BoardArrow? fromUci(String uci, Color color) {
    final m = Move.parse(uci);
    return m is NormalMove && m.from != m.to
        ? BoardArrow(from: m.from, to: m.to, color: color)
        : null;
  }

  final Square from;
  final Square to;
  final Color color;

  @override
  bool operator ==(Object other) =>
      other is BoardArrow &&
      other.from == from &&
      other.to == to &&
      other.color == color;

  @override
  int get hashCode => Object.hash(from, to, color);
}

/// True for a knight-shaped jump (two squares one way, one the other).
bool isKnightJump(Square from, Square to) {
  final df = (to.file - from.file).abs();
  final dr = (to.rank - from.rank).abs();
  return (df == 1 && dr == 2) || (df == 2 && dr == 1);
}

/// Centre of [square] in square units (0â€“8), for a board seen from
/// [orientation]: (0, 0) is the top-left corner.
Offset squareCentre(Square square, Side orientation) {
  final f = square.file.value;
  final r = square.rank.value;
  return orientation == Side.white
      ? Offset(f + 0.5, 7 - r + 0.5)
      : Offset(7 - f + 0.5, r + 0.5);
}

/// The points an arrow passes through, in square units: straight moves have
/// two; knight jumps bend into an L that runs along the long (two-square)
/// leg first, then turns for the last square.
List<Offset> arrowPoints(Square from, Square to, Side orientation) {
  final start = squareCentre(from, orientation);
  final end = squareCentre(to, orientation);
  if (!isKnightJump(from, to)) return [start, end];
  final longOnRanks = (to.rank - from.rank).abs() == 2;
  final corner = longOnRanks
      ? squareCentre(Square.fromCoords(from.file, to.rank), orientation)
      : squareCentre(Square.fromCoords(to.file, from.rank), orientation);
  return [start, corner, end];
}

/// Draws [arrows] over a square board. Put it on top of the board in a
/// Stack; it ignores touches.
class ArrowOverlay extends StatelessWidget {
  const ArrowOverlay({
    super.key,
    required this.arrows,
    required this.orientation,
  });

  final List<BoardArrow> arrows;
  final Side orientation;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(
      size: Size.infinite,
      painter: _ArrowPainter(arrows, orientation),
    ),
  );
}

class _ArrowPainter extends CustomPainter {
  _ArrowPainter(this.arrows, this.orientation);

  final List<BoardArrow> arrows;
  final Side orientation;

  @override
  void paint(Canvas canvas, Size size) {
    final sq = size.shortestSide / 8;
    for (final a in arrows) {
      final pts = [
        for (final p in arrowPoints(a.from, a.to, orientation)) p * sq,
      ];
      final width = sq * 0.2;
      final headLength = sq * 0.45;
      final headWidth = sq * 0.5;

      // The tip stops a little short of the target square's centre.
      final last = pts[pts.length - 2];
      final target = pts.last;
      final dir = (target - last) / (target - last).distance;
      final tip = target - dir * (sq * 0.1);
      final shaftEnd = tip - dir * (headLength * 0.9);

      final shaft = ui.Path()..moveTo(pts.first.dx, pts.first.dy);
      for (final p in pts.sublist(1, pts.length - 1)) {
        shaft.lineTo(p.dx, p.dy);
      }
      shaft.lineTo(shaftEnd.dx, shaftEnd.dy);
      canvas.drawPath(
        shaft,
        Paint()
          ..color = a.color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.butt,
      );

      final normal = Offset(-dir.dy, dir.dx);
      final base = tip - dir * headLength;
      final head = ui.Path()
        ..moveTo(tip.dx, tip.dy)
        ..lineTo(
          (base + normal * (headWidth / 2)).dx,
          (base + normal * (headWidth / 2)).dy,
        )
        ..lineTo(
          (base - normal * (headWidth / 2)).dx,
          (base - normal * (headWidth / 2)).dy,
        )
        ..close();
      canvas.drawPath(head, Paint()..color = a.color);
    }
  }

  @override
  bool shouldRepaint(_ArrowPainter old) =>
      old.orientation != orientation || !listEquals(old.arrows, arrows);
}
