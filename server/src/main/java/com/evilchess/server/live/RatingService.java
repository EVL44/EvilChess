package com.evilchess.server.live;

import com.evilchess.server.puzzles.Glicko2;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

/** Glicko-2 ratings for online games, one per speed. */
@Service
public class RatingService {

    public record Rating(double rating, double rd, double vol, int games) {
        public int rounded() {
            return (int) Math.round(rating);
        }

        /** Shown with a "?" until the deviation is small enough. */
        public boolean provisional() {
            return rd > 110;
        }
    }

    private static final Rating DEFAULT = new Rating(1500, 350, 0.06, 0);

    private final JdbcClient jdbc;
    private final Glicko2 glicko = new Glicko2(0.75, 45, 350);

    public RatingService(JdbcClient jdbc) {
        this.jdbc = jdbc;
    }

    public Rating get(UUID userId, Perf perf) {
        return jdbc.sql("SELECT rating, rd, vol, games FROM user_ratings WHERE user_id = ? AND perf = ?")
                .params(userId, perf.key()).query(Rating.class).optional().orElse(DEFAULT);
    }

    public Map<String, Rating> all(UUID userId) {
        Map<String, Rating> out = new LinkedHashMap<>();
        for (Perf p : Perf.values()) out.put(p.key(), get(userId, p));
        return out;
    }

    /**
     * Rates one finished game. [whiteScore] is 1, 0.5 or 0. Returns the
     * rounded rating changes for White and Black.
     */
    @Transactional
    public int[] rate(UUID white, UUID black, Perf perf, double whiteScore) {
        Rating w = get(white, perf);
        Rating b = get(black, perf);
        Glicko2.Rating w2 = glicko.update(new Glicko2.Rating(w.rating(), w.rd(), w.vol()),
                List.of(new Glicko2.Result(b.rating(), b.rd(), whiteScore)));
        Glicko2.Rating b2 = glicko.update(new Glicko2.Rating(b.rating(), b.rd(), b.vol()),
                List.of(new Glicko2.Result(w.rating(), w.rd(), 1 - whiteScore)));
        save(white, perf, w2, w.games() + 1);
        save(black, perf, b2, b.games() + 1);
        return new int[] {
            (int) Math.round(w2.rating()) - w.rounded(),
            (int) Math.round(b2.rating()) - b.rounded(),
        };
    }

    private void save(UUID user, Perf perf, Glicko2.Rating r, int games) {
        jdbc.sql("""
                INSERT INTO user_ratings (user_id, perf, rating, rd, vol, games) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT (user_id, perf) DO UPDATE SET
                    rating = EXCLUDED.rating, rd = EXCLUDED.rd, vol = EXCLUDED.vol, games = EXCLUDED.games
                """).params(user, perf.key(), r.rating(), r.rd(), r.volatility(), games).update();
    }
}
