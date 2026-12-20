import 'package:chessground/chessground.dart';
import 'package:dartchess/dartchess.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/board_themes.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/force_ltr.dart';
import 'board_arrows.dart';

/// The board used on the review screen. Shows a position with the last move,
/// optional arrows and a classification glyph on the moved piece. When
/// [interactive] is true (Retry mode) the side to move can play a move.
class ReviewBoard extends StatefulWidget {
  const ReviewBoard({
    super.key,
    required this.fen,
    required this.orientation,
    this.lastMoveUci,
    this.arrows = const [],
    this.annotations = const {},
    this.interactive = false,
    this.onMove,
    this.semanticLabel,
    this.theme = BoardTheme.grape,
    this.revision = 0,
    this.player,
  });

  final String fen;
  final Side orientation;
  final String? lastMoveUci;

  /// Arrows drawn over the board (knight jumps bend into an L).
  final List<BoardArrow> arrows;
  final Map<Square, Annotation> annotations;
  final bool interactive;
  final void Function(NormalMove move)? onMove;
  final String? semanticLabel;
  final BoardTheme theme;

  /// Bump to redraw the position even when [fen] is unchanged (e.g. to undo
  /// a rejected move the player dragged on the board).
  final int revision;

  /// In a live game: the colour I play. The board then stays mine while the
  /// opponent thinks, so I can queue a premove; it is played as soon as it
  /// becomes my turn (if still legal).
  final Side? player;

  @override
  State<ReviewBoard> createState() => _ReviewBoardState();
}

class _ReviewBoardState extends State<ReviewBoard> {
  late final ChessboardController _controller = ChessboardController(
    game: _gameData(),
  );

  GameData _gameData() {
    final pos = Chess.fromSetup(Setup.parseFen(widget.fen));
    final last = widget.lastMoveUci == null
        ? null
        : Move.parse(widget.lastMoveUci!);
    return GameData(
      fen: widget.fen,
      playerSide: !widget.interactive
          ? PlayerSide.none
          : (widget.player ?? pos.turn) == Side.white
          ? PlayerSide.white
          : PlayerSide.black,
      sideToMove: pos.turn,
      validMoves: widget.interactive ? makeLegalMoves(pos) : const {},
      lastMove: last,
      kingSquareInCheck: pos.isCheck ? pos.board.kingOf(pos.turn) : null,
    );
  }

  @override
  void didUpdateWidget(ReviewBoard old) {
    super.didUpdateWidget(old);
    if (old.fen != widget.fen ||
        old.interactive != widget.interactive ||
        old.lastMoveUci != widget.lastMoveUci ||
        old.revision != widget.revision) {
      _controller.updatePosition(_gameData());
      _playPremove();
    }
  }

  void _playPremove() {
    final pre = _controller.premove;
    if (pre is! NormalMove) return;
    if (!widget.interactive || widget.player == null) {
      _controller.premove = null;
      return;
    }
    final pos = Chess.fromSetup(Setup.parseFen(widget.fen));
    if (pos.turn != widget.player) return;
    _controller.premove = null;
    var move = pre;
    final piece = pos.board.pieceAt(move.from);
    if (piece?.role == Role.pawn &&
        move.promotion == null &&
        (move.to.rank == Rank.first || move.to.rank == Rank.eighth)) {
      move = move.withPromotion(Role.queen);
    }
    if (!pos.isLegal(move)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onMove?.call(move);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: widget.semanticLabel,
      child: ForceLtr(
        child: AspectRatio(
          aspectRatio: 1,
          child: LayoutBuilder(
            builder: (context, c) => Stack(
              children: [
                Chessboard(
                  size: c.maxWidth,
                  controller: _controller,
                  orientation: widget.orientation,
                  annotations: widget.annotations,
                  settings: ChessboardSettings(
                    colorScheme: widget.theme.colorScheme,
                    borderRadius: BorderRadius.circular(EcRadii.md),
                    enablePremoves: widget.player != null,
                    animationDuration: const Duration(milliseconds: 180),
                  ),
                  onMove: (move, {viaDragAndDrop}) {
                    if (move is NormalMove) widget.onMove?.call(move);
                  },
                ),
                if (widget.arrows.isNotEmpty)
                  Positioned.fill(
                    child: ArrowOverlay(
                      arrows: widget.arrows,
                      orientation: widget.orientation,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
