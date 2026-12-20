package com.evilchess.server.live;

import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Component;

/**
 * Flags accounts for a human to review. Nothing here bans or restricts
 * anyone (as the brief asks for v1). Review with SQL:
 * {@code SELECT * FROM fairplay_flags WHERE NOT reviewed}.
 *
 * <p>Current signals:
 * <ul>
 *   <li>{@code upset_wins}: at least 5 wins in the last 20 rated games
 *       against opponents rated 300+ higher.</li>
 *   <li>{@code reports}: reported by 3+ different players in 30 days.</li>
 * </ul>
 * Engine-match rate and accuracy outliers need server-side analysis, which
 * arrives with cloud analysis (Phase 6).
 */
@Component
public class FairPlay {

    private final JdbcClient jdbc;

    public FairPlay(JdbcClient jdbc) {
        this.jdbc = jdbc;
    }

    public void afterGame(UUID userId) {
        int upsets = jdbc.sql("""
                SELECT COUNT(*) FROM (
                  SELECT * FROM online_games
                  WHERE (white_id = :u OR black_id = :u) AND rated AND status = 'ended'
                  ORDER BY created_at DESC LIMIT 20
                ) g
                WHERE (g.white_id = :u AND g.result = '1-0' AND g.black_rating - g.white_rating >= 300)
                   OR (g.black_id = :u AND g.result = '0-1' AND g.white_rating - g.black_rating >= 300)
                """).param("u", userId).query(Integer.class).single();
        if (upsets >= 5) flag(userId, "upset_wins", upsets + " wins vs 300+ higher in last 20 rated games");
    }

    public void afterReport(UUID reportedId) {
        int reporters = jdbc.sql("""
                SELECT COUNT(DISTINCT reporter_id) FROM reports
                WHERE reported_id = ? AND created_at > now() - interval '30 days'
                """).param(reportedId).query(Integer.class).single();
        if (reporters >= 3) flag(reportedId, "reports", reporters + " players reported this account in 30 days");
    }

    private void flag(UUID userId, String kind, String detail) {
        jdbc.sql("""
                INSERT INTO fairplay_flags (user_id, kind, detail) VALUES (?, ?, ?)
                ON CONFLICT (user_id, kind) DO UPDATE SET detail = EXCLUDED.detail, updated_at = now()
                """).params(userId, kind, detail).update();
    }
}
