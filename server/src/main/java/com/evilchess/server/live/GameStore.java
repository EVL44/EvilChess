package com.evilchess.server.live;

import com.evilchess.server.sync.SyncService;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Component;
import tools.jackson.databind.json.JsonMapper;

/** Saves online games and delivers finished ones to both players by sync. */
@Component
public class GameStore {

    /** A row of the game history. */
    public record GameRow(
            String id, UUID whiteId, UUID blackId, String whiteName, String blackName,
            int whiteRating, int blackRating, int initialMs, int incrementMs, String perf,
            boolean rated, String moves, String status, String result, String termination,
            Integer whiteRatingDiff, Integer blackRatingDiff, Instant createdAt, Instant endedAt) {}

    private final JdbcClient jdbc;
    private final SyncService sync;
    private final JsonMapper json;

    public GameStore(JdbcClient jdbc, SyncService sync, JsonMapper json) {
        this.jdbc = jdbc;
        this.sync = sync;
        this.json = json;
    }

    public void insert(LiveGame g) {
        jdbc.sql("""
                INSERT INTO online_games (id, white_id, black_id, white_name, black_name, white_rating,
                    black_rating, initial_ms, increment_ms, perf, rated, status)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'started')
                """).params(g.id, g.white.id(), g.black.id(), g.white.name(), g.black.name(),
                        g.white.rating(), g.black.rating(), g.tc.initialMs(), g.tc.incrementMs(),
                        g.tc.perf().key(), g.rated)
                .update();
    }

    /** Stores the final state, and (unless aborted) puts the game in both players' sync. */
    public void finish(LiveGame g) {
        int[] diff = g.ratingDiff();
        jdbc.sql("""
                UPDATE online_games SET moves = ?, status = ?, result = ?, termination = ?,
                    white_rating_diff = ?, black_rating_diff = ?, ended_at = now()
                WHERE id = ?
                """).params(String.join(" ", g.moves()), g.status().name().toLowerCase(), g.result(),
                        g.termination(), diff == null ? null : diff[0], diff == null ? null : diff[1], g.id)
                .update();
        if (g.status() != LiveGame.Status.ENDED) return;
        Instant now = Instant.now();
        for (String side : List.of("white", "black")) {
            Map<String, Object> payload = new LinkedHashMap<>();
            payload.put("gameId", g.id);
            payload.put("moves", g.moves());
            payload.put("white", g.white.name());
            payload.put("black", g.black.name());
            payload.put("whiteRating", g.white.rating());
            payload.put("blackRating", g.black.rating());
            payload.put("result", g.result());
            payload.put("termination", g.termination());
            payload.put("tc", g.tc.label());
            payload.put("perf", g.tc.perf().key());
            payload.put("rated", g.rated);
            payload.put("playedAt", g.createdAt);
            payload.put("userSide", side);
            UUID user = side.equals("white") ? g.white.id() : g.black.id();
            sync.put(user, new SyncService.Change("online", "evilchess:" + g.id,
                    json.writeValueAsString(payload), false, now));
        }
    }

    public java.util.Optional<GameRow> get(String id) {
        return jdbc.sql("SELECT * FROM online_games WHERE id = ?").param(id).query(GameRow.class).optional();
    }

    /** A user's recent games, newest first. */
    public List<GameRow> history(UUID userId, int limit) {
        return jdbc.sql("""
                SELECT * FROM online_games WHERE (white_id = ? OR black_id = ?) AND status <> 'started'
                ORDER BY created_at DESC LIMIT ?
                """).params(userId, userId, limit).query(GameRow.class).list();
    }

    /** Games left "started" by a previous server run: nobody can finish them. */
    public int abortLeftovers() {
        return jdbc.sql("""
                UPDATE online_games SET status = 'aborted', termination = 'aborted', ended_at = now()
                WHERE status = 'started'
                """).update();
    }

    public static Timestamp ts(Instant i) {
        return Timestamp.from(i);
    }
}
