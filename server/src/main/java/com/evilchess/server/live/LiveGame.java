package com.evilchess.server.live;

import com.github.bhlangonijr.chesslib.Board;
import com.github.bhlangonijr.chesslib.Piece;
import com.github.bhlangonijr.chesslib.PieceType;
import com.github.bhlangonijr.chesslib.Side;
import com.github.bhlangonijr.chesslib.Square;
import com.github.bhlangonijr.chesslib.move.Move;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/**
 * One online game, authoritative on the server: legal moves (chesslib),
 * both clocks, draw and rematch offers, and how the game ended.
 *
 * <p>Clocks: each side's clock starts after that side's first move has been
 * played (as on Lichess). After that, the time between our sending the
 * opponent's move and receiving this move is charged, minus a lag allowance
 * measured by the server, and the increment is added. A side that has not
 * made its first move within {@code firstMoveMs} aborts the game.
 *
 * <p>Not thread-safe by itself: {@link GameHub} calls it under the game's
 * lock ({@code synchronized (game)}).
 */
public class LiveGame {

    public enum Status { STARTED, ENDED, ABORTED }

    /** A player. */
    public record Player(UUID id, String name, int rating, boolean provisional) {}

    /** Why it ended. */
    public static final String MATE = "checkmate", RESIGN = "resign", TIMEOUT = "timeout",
            STALEMATE = "stalemate", INSUFFICIENT = "insufficient", REPETITION = "repetition",
            FIFTY = "fiftyMoves", AGREEMENT = "agreement", ABANDONED = "abandoned", ABORTED = "aborted";

    public final String id;
    public final Player white;
    public final Player black;
    public final TimeControl tc;
    public final boolean rated;
    public final long createdAt;

    private final long firstMoveMs;
    private final Board board = new Board();
    private final List<String> moves = new ArrayList<>();
    private long whiteMs;
    private long blackMs;
    /** When the side to move was given the move (server clock). */
    private long turnStartedAt;
    private Status status = Status.STARTED;
    private String result;
    private String termination;
    private Side drawOffer;
    private Side rematchOffer;
    private String rematchGameId;
    private int[] ratingDiff;
    /** When a player's last connection dropped (absent = connected). */
    private final Map<Side, Long> goneSince = new LinkedHashMap<>();

    public LiveGame(String id, Player white, Player black, TimeControl tc, boolean rated,
            long now, long firstMoveMs) {
        this.id = id;
        this.white = white;
        this.black = black;
        this.tc = tc;
        this.rated = rated;
        this.createdAt = now;
        this.firstMoveMs = firstMoveMs;
        this.whiteMs = tc.initialMs();
        this.blackMs = tc.initialMs();
        this.turnStartedAt = now;
    }

    /** For tests: start from [fen] instead of the initial position. */
    LiveGame(String id, Player white, Player black, TimeControl tc, boolean rated,
            long now, long firstMoveMs, String fen) {
        this(id, white, black, tc, rated, now, firstMoveMs);
        board.loadFromFen(fen);
    }

    // ------------------------------------------------------------ queries

    public Status status() { return status; }
    public boolean isOver() { return status != Status.STARTED; }
    public String result() { return result; }
    public String termination() { return termination; }
    public List<String> moves() { return List.copyOf(moves); }
    public int plies() { return moves.size(); }
    public String rematchGameId() { return rematchGameId; }
    public int[] ratingDiff() { return ratingDiff; }

    public Side turn() { return board.getSideToMove(); }

    /** The colour [userId] plays, or null for a spectator. */
    public Side sideOf(UUID userId) {
        if (white.id().equals(userId)) return Side.WHITE;
        if (black.id().equals(userId)) return Side.BLACK;
        return null;
    }

    public Player player(Side side) { return side == Side.WHITE ? white : black; }

    /** Whether [side]'s clock has started (its first move is behind it). */
    private boolean clockRunning(Side side) {
        int ownMoves = side == Side.WHITE ? (plies() + 1) / 2 : plies() / 2;
        return ownMoves >= 1;
    }

    /** Remaining time for [side] at [now]. */
    public long remaining(Side side, long now) {
        long base = side == Side.WHITE ? whiteMs : blackMs;
        if (status == Status.STARTED && turn() == side && clockRunning(side)) {
            return Math.max(0, base - (now - turnStartedAt));
        }
        return Math.max(0, base);
    }

    // ------------------------------------------------------------ actions

    /** Outcome of a move attempt. */
    public enum MoveResult { OK, NOT_YOUR_TURN, ILLEGAL, STALE, OVER }

    /**
     * Plays [uci] for [side]. [expectedPly] (the number of moves the client
     * has seen) makes retries after a reconnect harmless.
     */
    public MoveResult play(Side side, String uci, int expectedPly, long now, long lagCompMs) {
        if (isOver()) return MoveResult.OVER;
        if (expectedPly != plies()) return MoveResult.STALE;
        if (turn() != side) return MoveResult.NOT_YOUR_TURN;
        Move move = parse(uci, side);
        if (move == null || !board.legalMoves().contains(move)) return MoveResult.ILLEGAL;

        if (clockRunning(side)) {
            long spent = Math.max(0, now - turnStartedAt - lagCompMs);
            long left = (side == Side.WHITE ? whiteMs : blackMs) - spent;
            if (left <= 0) {
                setClock(side, 0);
                flag(side);
                return MoveResult.OVER;
            }
            setClock(side, left + tc.incrementMs());
        }
        board.doMove(move);
        moves.add(uci);
        turnStartedAt = now;
        if (drawOffer != null && drawOffer != side) drawOffer = null; // a move declines it
        checkBoardEnd(side);
        return MoveResult.OK;
    }

    private static Move parse(String uci, Side side) {
        if (uci == null || !uci.matches("^[a-h][1-8][a-h][1-8][qrbn]?$")) return null;
        try {
            Square from = Square.valueOf(uci.substring(0, 2).toUpperCase());
            Square to = Square.valueOf(uci.substring(2, 4).toUpperCase());
            if (uci.length() == 5) {
                PieceType type = switch (uci.charAt(4)) {
                    case 'q' -> PieceType.QUEEN;
                    case 'r' -> PieceType.ROOK;
                    case 'b' -> PieceType.BISHOP;
                    default -> PieceType.KNIGHT;
                };
                return new Move(from, to, Piece.make(side, type));
            }
            return new Move(from, to);
        } catch (IllegalArgumentException e) {
            return null;
        }
    }

    private void checkBoardEnd(Side mover) {
        if (board.isMated()) {
            end(mover == Side.WHITE ? "1-0" : "0-1", MATE);
        } else if (board.isStaleMate()) {
            end("1/2-1/2", STALEMATE);
        } else if (board.isInsufficientMaterial()) {
            end("1/2-1/2", INSUFFICIENT);
        } else if (board.isRepetition(3)) {
            end("1/2-1/2", REPETITION);
        } else if (board.getHalfMoveCounter() >= 100) {
            end("1/2-1/2", FIFTY);
        }
    }

    public boolean resign(Side side) {
        if (isOver()) return false;
        if (plies() < 2) {
            end(null, ABORTED);
        } else {
            end(side == Side.WHITE ? "0-1" : "1-0", RESIGN);
        }
        return true;
    }

    /** Before both players have moved, either may abort (no result, unrated). */
    public boolean abort(Side side) {
        if (isOver() || plies() >= 2) return false;
        end(null, ABORTED);
        return true;
    }

    /** Offer, accept or decline a draw. Returns true if anything changed. */
    public boolean draw(Side side, String action) {
        if (isOver() || plies() < 2) return false;
        switch (action) {
            case "offer" -> {
                if (drawOffer == side.flip()) {
                    end("1/2-1/2", AGREEMENT);
                } else {
                    drawOffer = side;
                }
                return true;
            }
            case "accept" -> {
                if (drawOffer != side.flip()) return false;
                end("1/2-1/2", AGREEMENT);
                return true;
            }
            case "decline" -> {
                if (drawOffer != side.flip()) return false;
                drawOffer = null;
                return true;
            }
            default -> {
                return false;
            }
        }
    }

    /**
     * Offer or accept a rematch after the game. Returns true when both
     * players want one (the caller then creates it and calls
     * {@link #setRematch}).
     */
    public boolean rematch(Side side, String action) {
        if (!isOver() || rematchGameId != null) return false;
        if (action.equals("decline")) {
            rematchOffer = null;
            return false;
        }
        if (rematchOffer == side.flip()) return true;
        rematchOffer = side;
        return false;
    }

    public void setRematch(String gameId) {
        rematchGameId = gameId;
        rematchOffer = null;
    }

    public void setRatingDiff(int[] diff) {
        ratingDiff = diff;
    }

    public void playerGone(Side side, long now) {
        goneSince.putIfAbsent(side, now);
    }

    public void playerBack(Side side) {
        goneSince.remove(side);
    }

    /**
     * Time-based endings: a flag, a missed first move, or a player who has
     * been disconnected for too long. Returns true if the game just ended.
     */
    public boolean tick(long now, long disconnectMs) {
        if (isOver()) return false;
        Side toMove = turn();
        if (!clockRunning(toMove)) {
            if (now - turnStartedAt > firstMoveMs) {
                end(null, ABORTED);
                return true;
            }
        } else if (remaining(toMove, now) <= 0) {
            setClock(toMove, 0);
            flag(toMove);
            return true;
        }
        for (Map.Entry<Side, Long> gone : goneSince.entrySet()) {
            if (now - gone.getValue() > disconnectMs) {
                if (plies() < 2) {
                    end(null, ABORTED);
                } else {
                    end(gone.getKey() == Side.WHITE ? "0-1" : "1-0", ABANDONED);
                }
                return true;
            }
        }
        return false;
    }

    /** How long (ms) [side] has been disconnected, or -1. */
    public long goneFor(Side side, long now) {
        Long since = goneSince.get(side);
        return since == null ? -1 : now - since;
    }

    private void flag(Side side) {
        // Running out of time is only a loss if the opponent could still mate.
        Side opponent = side.flip();
        if (canMate(opponent)) {
            end(side == Side.WHITE ? "0-1" : "1-0", TIMEOUT);
        } else {
            end("1/2-1/2", TIMEOUT);
        }
    }

    /** False only for a bare king or a king with a single minor piece. */
    boolean canMate(Side side) {
        int minors = 0;
        for (Square sq : Square.values()) {
            if (sq == Square.NONE) continue;
            Piece p = board.getPiece(sq);
            if (p == Piece.NONE || p.getPieceSide() != side) continue;
            PieceType t = p.getPieceType();
            if (t == PieceType.KING) continue;
            if (t == PieceType.KNIGHT || t == PieceType.BISHOP) {
                minors++;
            } else {
                return true; // pawn, rook or queen
            }
        }
        return minors >= 2;
    }

    private void end(String result, String termination) {
        this.result = result;
        this.termination = termination;
        this.status = termination.equals(ABORTED) ? Status.ABORTED : Status.ENDED;
        this.drawOffer = null;
        this.goneSince.clear();
    }

    private void setClock(Side side, long ms) {
        if (side == Side.WHITE) whiteMs = ms; else blackMs = ms;
    }

    /** White's score: 1, 0.5 or 0 (only for an ENDED game). */
    public double whiteScore() {
        return switch (result) {
            case "1-0" -> 1.0;
            case "0-1" -> 0.0;
            default -> 0.5;
        };
    }

    // ----------------------------------------------------------- snapshot

    /** Everything a client needs to draw the game. */
    public Map<String, Object> snapshot(long now, java.util.function.Predicate<UUID> online) {
        Map<String, Object> s = new LinkedHashMap<>();
        s.put("id", id);
        s.put("white", playerJson(white, online));
        s.put("black", playerJson(black, online));
        s.put("tc", tc.label());
        s.put("perf", tc.perf().key());
        s.put("rated", rated);
        s.put("moves", moves);
        s.put("status", status.name().toLowerCase());
        s.put("result", result);
        s.put("termination", termination);
        Map<String, Object> clock = new LinkedHashMap<>();
        clock.put("white", remaining(Side.WHITE, now));
        clock.put("black", remaining(Side.BLACK, now));
        clock.put("running", status == Status.STARTED && clockRunning(turn()));
        clock.put("serverTime", now);
        s.put("clock", clock);
        if (status == Status.STARTED && !clockRunning(turn())) {
            s.put("firstMoveMs", Math.max(0, firstMoveMs - (now - turnStartedAt)));
        }
        s.put("drawOffer", drawOffer == null ? null : drawOffer.name().toLowerCase());
        s.put("rematchOffer", rematchOffer == null ? null : rematchOffer.name().toLowerCase());
        s.put("rematchGameId", rematchGameId);
        if (ratingDiff != null) s.put("ratingDiff", Map.of("white", ratingDiff[0], "black", ratingDiff[1]));
        Map<String, Long> gone = new LinkedHashMap<>();
        goneSince.forEach((side, since) -> gone.put(side.name().toLowerCase(), now - since));
        s.put("gone", gone);
        return s;
    }

    private static Map<String, Object> playerJson(Player p, java.util.function.Predicate<UUID> online) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", p.id().toString());
        m.put("name", p.name());
        m.put("rating", p.rating());
        m.put("provisional", p.provisional());
        m.put("online", online.test(p.id()));
        return m;
    }

    /** For tests: the board position. */
    String fen() {
        return board.getFen();
    }

}
