import 'dart:io' as io;
import 'dart:ui' as ui;

import 'package:dartchess/dartchess.dart';
import 'package:evilchess/features/review/widgets/board_arrows.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Square sq(String name) => Square.parse(name)!;

void main() {
  group('arrowPoints', () {
    test('a knight jump bends into an L along the long leg first', () {
      // g1 → f3: two up, one left. Bend on g3.
      expect(arrowPoints(sq('g1'), sq('f3'), Side.white), [
        squareCentre(sq('g1'), Side.white),
        squareCentre(sq('g3'), Side.white),
        squareCentre(sq('f3'), Side.white),
      ]);
      // b1 → d2: two right, one up. Bend on d1.
      expect(
        arrowPoints(sq('b1'), sq('d2'), Side.white)[1],
        squareCentre(sq('d1'), Side.white),
      );
    });

    test('other moves are straight', () {
      expect(arrowPoints(sq('e2'), sq('e4'), Side.white), hasLength(2));
      expect(arrowPoints(sq('c1'), sq('h6'), Side.white), hasLength(2));
      expect(
        arrowPoints(sq('a1'), sq('c2'), Side.white),
        hasLength(3),
        reason: 'shape, not piece, decides: a1→c2 is a knight jump',
      );
    });

    test('works from Black\'s side', () {
      final pts = arrowPoints(sq('g8'), sq('f6'), Side.black);
      // Seen from Black, g8 is near the bottom-left.
      expect(pts.first, const Offset(1.5, 7.5));
      expect(pts[1], squareCentre(sq('g6'), Side.black));
      expect(pts.last, const Offset(2.5, 5.5));
    });

    test('square centres', () {
      expect(squareCentre(sq('a1'), Side.white), const Offset(0.5, 7.5));
      expect(squareCentre(sq('h8'), Side.white), const Offset(7.5, 0.5));
      expect(squareCentre(sq('a1'), Side.black), const Offset(7.5, 0.5));
    });

    test('isKnightJump', () {
      expect(isKnightJump(sq('g1'), sq('f3')), isTrue);
      expect(isKnightJump(sq('g1'), sq('e2')), isTrue);
      expect(isKnightJump(sq('g1'), sq('g3')), isFalse);
      expect(isKnightJump(sq('e4'), sq('f5')), isFalse);
    });

    test('BoardArrow.fromUci', () {
      expect(
        BoardArrow.fromUci('g1f3', const Color(0xFF00FF00)),
        BoardArrow(
          from: sq('g1'),
          to: sq('f3'),
          color: const Color(0xFF00FF00),
        ),
      );
      expect(BoardArrow.fromUci('nonsense', const Color(0xFF000000)), isNull);
    });
  });

  testWidgets('the knight arrow is drawn as an L', (tester) async {
    const size = 400.0;
    final key = GlobalKey();
    await tester.pumpWidget(
      Center(
        child: RepaintBoundary(
          key: key,
          child: SizedBox.square(
            dimension: size,
            child: ColoredBox(
              color: const Color(0xFFFFFFFF),
              child: ArrowOverlay(
                arrows: [
                  BoardArrow(
                    from: sq('g1'),
                    to: sq('f3'),
                    color: const Color(0xFF16A34A),
                  ),
                ],
                orientation: Side.white,
              ),
            ),
          ),
        ),
      ),
    );
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    // Rendering to an image needs real async time in widget tests.
    final (image, bytes, png) = (await tester.runAsync(() async {
      final image = await boundary.toImage();
      return (
        image,
        (await image.toByteData())!,
        (await image.toByteData(format: ui.ImageByteFormat.png))!,
      );
    }))!;

    // Save a picture for a human look.
    final out = io.Platform.environment['ARROW_PREVIEW'];
    if (out != null) {
      io.File(out).writeAsBytesSync(png.buffer.asUint8List());
    }

    // [nudge] moves the sample point, in squares (the line starts exactly
    // at g1's centre, so sample just above it).
    Color at(String square, [Offset nudge = Offset.zero]) {
      final c = (squareCentre(sq(square), Side.white) + nudge) * (size / 8);
      final i = (c.dy.round() * image.width + c.dx.round()) * 4;
      return Color.fromARGB(
        bytes.getUint8(i + 3),
        bytes.getUint8(i),
        bytes.getUint8(i + 1),
        bytes.getUint8(i + 2),
      );
    }

    const green = Color(0xFF16A34A);
    const white = Color(0xFFFFFFFF);
    expect(at('g1', const Offset(0, -0.25)), green, reason: 'starts on g1');
    expect(at('g2'), green, reason: 'runs straight up the g-file');
    expect(at('g3'), green, reason: 'bends on g3');
    expect(at('f2'), white, reason: 'not a diagonal shortcut');
    expect(at('g1', const Offset(0, 0.25)), white, reason: 'nothing below g1');
  });
}
