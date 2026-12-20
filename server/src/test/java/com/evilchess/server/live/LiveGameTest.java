package com.evilchess.server.live;

import static org.assertj.core.api.Assertions.assertThat;

import com.evilchess.server.live.LiveGame.MoveResult;
import com.github.bhlangonijr.chesslib.Side;
import java.util.UUID;
import org.junit.jupiter.api.Test;

class LiveGameTest {

    static final long T0 = 1_000_000;
    static final LiveGame.Player W = new LiveGame.Player(UUID.randomUUID(), "white", 1500, true);
    static final LiveGame.Player B = new LiveGame.Player(UUID.randomUUID(), "black", 1500, true);

    static LiveGame game(String tc) {
        return new LiveGame("g1", W, B, TimeControl.parse(tc), true, T0, 30_000);
    }

    /** Plays [ucis] alternately, [gapMs] apart, starting at [start]; returns the time after. */
    static long play(LiveGame g, long start, long gapMs, String... ucis) {
        long t = start;
        for (String uci : ucis) {
            t += gapMs;
            assertThat(g.play(g.turn(), uci, g.plies(), t, 0)).as(uci).isEqualTo(MoveResult.OK);
        }
        return t;
    }

    @Test
    void legalMovesTurnsAndStaleRetries() {
        LiveGame g = game("3+2");
        assertThat(g.play(Side.BLACK, "e7e5", 0, T0, 0)).isEqualTo(MoveResult.NOT_YOUR_TURN);
        assertThat(g.play(Side.WHITE, "e2e5", 0, T0, 0)).isEqualTo(MoveResult.ILLEGAL);
        assertThat(g.play(Side.WHITE, "junk", 0, T0, 0)).isEqualTo(MoveResult.ILLEGAL);
        assertThat(g.play(Side.WHITE, "e2e4", 0, T0, 0)).isEqualTo(MoveResult.OK);
        // The same move re-sent after a reconnect is ignored, not replayed.
        assertThat(g.play(Side.WHITE, "e2e4", 0, T0, 0)).isEqualTo(MoveResult.STALE);
        assertThat(g.moves()).containsExactly("e2e4");
    }

    @Test
    void foolsMateEndsTheGame() {
        LiveGame g = game("3+2");
        play(g, T0, 1000, "f2f3", "e7e5", "g2g4", "d8h4");
        assertThat(g.status()).isEqualTo(LiveGame.Status.ENDED);
        assertThat(g.result()).isEqualTo("0-1");
        assertThat(g.termination()).isEqualTo(LiveGame.MATE);
        assertThat(g.play(Side.WHITE, "a2a3", 4, T0 + 9000, 0)).isEqualTo(MoveResult.OVER);
    }

    @Test
    void clocksStartAfterEachSidesFirstMoveAndGetTheIncrement() {
        LiveGame g = game("3+2");
        long t = play(g, T0, 10_000, "e2e4", "e7e5"); // first moves are free
        assertThat(g.remaining(Side.WHITE, t)).isEqualTo(180_000);
        assertThat(g.remaining(Side.BLACK, t)).isEqualTo(180_000);

        t += 4_000;
        assertThat(g.play(Side.WHITE, "g1f3", 2, t, 0)).isEqualTo(MoveResult.OK);
        assertThat(g.remaining(Side.WHITE, t)).isEqualTo(180_000 - 4_000 + 2_000);
        // Black's clock is now running.
        assertThat(g.remaining(Side.BLACK, t + 1_500)).isEqualTo(178_500);
    }

    @Test
    void lagCompensationIsSubtracted() {
        LiveGame g = game("3+0");
        long t = play(g, T0, 1000, "e2e4", "e7e5");
        assertThat(g.play(Side.WHITE, "g1f3", 2, t + 1_000, 300)).isEqualTo(MoveResult.OK);
        assertThat(g.remaining(Side.WHITE, t + 1_000)).isEqualTo(180_000 - 700);
    }

    @Test
    void runningOutOfTimeLoses() {
        LiveGame g = game("0.5+0");
        long t = play(g, T0, 1000, "e2e4", "e7e5", "g1f3");
        assertThat(g.tick(t + 29_000, 60_000)).isFalse();
        assertThat(g.tick(t + 30_001, 60_000)).isTrue();
        assertThat(g.result()).isEqualTo("1-0");
        assertThat(g.termination()).isEqualTo(LiveGame.TIMEOUT);
        assertThat(g.remaining(Side.BLACK, t + 31_000)).isZero();
    }

    @Test
    void aMoveSentTooLateIsALossOnTime() {
        LiveGame g = game("0.5+0");
        long t = play(g, T0, 1000, "e2e4", "e7e5");
        assertThat(g.play(Side.WHITE, "g1f3", 2, t + 31_000, 0)).isEqualTo(MoveResult.OVER);
        assertThat(g.result()).isEqualTo("0-1");
    }

    static LiveGame fromFen(String fen) {
        return new LiveGame("f", W, B, TimeControl.parse("3+0"), true, T0, 30_000, fen);
    }

    @Test
    void whoCanStillMate() {
        LiveGame kn = fromFen("4k3/8/8/8/8/8/8/4KN2 w - - 0 1");
        assertThat(kn.canMate(Side.WHITE)).as("king + knight").isFalse();
        assertThat(kn.canMate(Side.BLACK)).as("bare king").isFalse();
        assertThat(fromFen("4k3/8/8/8/8/8/8/3RK3 w - - 0 1").canMate(Side.WHITE)).isTrue();
        assertThat(fromFen("4k3/8/8/8/8/8/4P3/4K3 w - - 0 1").canMate(Side.WHITE)).isTrue();
        assertThat(fromFen("4k3/8/8/8/8/8/8/2BBK3 w - - 0 1").canMate(Side.WHITE)).isTrue();
    }

    @Test
    void flagAgainstABareKingIsADraw() {
        // White (king + rook) vs a bare king: if White flags, Black can't win.
        LiveGame g = fromFen("4k3/8/8/8/8/8/8/R3K3 w - - 0 1");
        long t = play(g, T0, 1000, "a1a2", "e8d8"); // both clocks now running
        assertThat(g.tick(t + 180_001, 60_000)).isTrue();
        assertThat(g.result()).isEqualTo("1/2-1/2");
        assertThat(g.termination()).isEqualTo(LiveGame.TIMEOUT);
    }

    @Test
    void missingTheFirstMoveAbortsUnrated() {
        LiveGame g = game("3+2");
        assertThat(g.tick(T0 + 29_000, 60_000)).isFalse();
        assertThat(g.tick(T0 + 30_001, 60_000)).isTrue();
        assertThat(g.status()).isEqualTo(LiveGame.Status.ABORTED);
        assertThat(g.result()).isNull();
    }

    @Test
    void abortOnlyBeforeBothHaveMoved() {
        LiveGame g = game("3+2");
        play(g, T0, 1000, "e2e4");
        assertThat(g.abort(Side.BLACK)).isTrue();
        assertThat(g.status()).isEqualTo(LiveGame.Status.ABORTED);

        LiveGame h = game("3+2");
        play(h, T0, 1000, "e2e4", "e7e5");
        assertThat(h.abort(Side.WHITE)).isFalse();
        assertThat(h.resign(Side.WHITE)).isTrue();
        assertThat(h.result()).isEqualTo("0-1");
        assertThat(h.termination()).isEqualTo(LiveGame.RESIGN);
    }

    @Test
    void drawOffersAcceptDeclineAndAMoveDeclines() {
        LiveGame g = game("3+2");
        long t = play(g, T0, 1000, "e2e4", "e7e5"); // White to move
        assertThat(g.draw(Side.WHITE, "offer")).isTrue();
        assertThat(g.draw(Side.WHITE, "accept")).isFalse(); // not your own offer
        assertThat(g.draw(Side.BLACK, "decline")).isTrue();

        assertThat(g.draw(Side.WHITE, "offer")).isTrue();
        t = play(g, t, 1000, "g1f3"); // the offerer may move; the offer stands
        t = play(g, t, 1000, "g8f6"); // Black answers with a move: declined
        assertThat(g.draw(Side.BLACK, "accept")).isFalse();

        assertThat(g.draw(Side.BLACK, "offer")).isTrue();
        assertThat(g.draw(Side.WHITE, "accept")).isTrue();
        assertThat(g.result()).isEqualTo("1/2-1/2");
        assertThat(g.termination()).isEqualTo(LiveGame.AGREEMENT);
    }

    @Test
    void threefoldRepetitionIsADraw() {
        LiveGame g = game("3+2");
        play(g, T0, 1000, "g1f3", "g8f6", "f3g1", "f6g8", "g1f3", "g8f6", "f3g1", "f6g8");
        assertThat(g.result()).isEqualTo("1/2-1/2");
        assertThat(g.termination()).isEqualTo(LiveGame.REPETITION);
    }

    @Test
    void castlingAndPromotionInUci() {
        LiveGame g = game("10+0");
        play(g, T0, 100, "e2e4", "e7e5", "g1f3", "b8c6", "f1c4", "g8f6", "e1g1");
        assertThat(g.moves()).endsWith("e1g1");

        LiveGame p = game("10+0");
        play(p, T0, 100, "h2h4", "g7g5", "h4g5", "h7h6", "g5h6", "f8g7", "h6g7", "b8c6", "g7h8q");
        assertThat(p.moves()).endsWith("g7h8q");
    }

    @Test
    void abandonmentAfterTheDisconnectTimeout() {
        LiveGame g = game("10+0");
        long t = play(g, T0, 1000, "e2e4", "e7e5");
        g.playerGone(Side.BLACK, t);
        assertThat(g.goneFor(Side.BLACK, t + 5_000)).isEqualTo(5_000);
        g.playerBack(Side.BLACK); // reconnected in time
        assertThat(g.tick(t + 70_000, 60_000)).isFalse();

        g.playerGone(Side.BLACK, t + 70_000);
        assertThat(g.tick(t + 130_001, 60_000)).isTrue();
        assertThat(g.result()).isEqualTo("1-0");
        assertThat(g.termination()).isEqualTo(LiveGame.ABANDONED);
    }

    @Test
    void rematchNeedsBothPlayers() {
        LiveGame g = game("3+2");
        play(g, T0, 1000, "e2e4", "e7e5");
        g.resign(Side.WHITE);
        assertThat(g.rematch(Side.WHITE, "offer")).isFalse();
        assertThat(g.rematch(Side.BLACK, "offer")).isTrue();
        g.setRematch("next1");
        assertThat(g.rematchGameId()).isEqualTo("next1");
    }

    @Test
    void timeControls() {
        assertThat(TimeControl.parse("1+0").perf()).isEqualTo(Perf.BULLET);
        assertThat(TimeControl.parse("3+2").perf()).isEqualTo(Perf.BLITZ);
        assertThat(TimeControl.parse("10+5").perf()).isEqualTo(Perf.RAPID);
        assertThat(TimeControl.parse("30+20").perf()).isEqualTo(Perf.CLASSICAL);
        assertThat(TimeControl.parse("0.5+0").label()).isEqualTo("0.5+0");
        assertThat(TimeControl.parse("3+2").label()).isEqualTo("3+2");
    }
}
