package com.evilchess.server.live;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Service;
import tools.jackson.databind.json.JsonMapper;

/**
 * Quick pairing. Seeks wait in a Redis hash; twice a second the matcher
 * pairs players with the same time control and rated flag whose ratings are
 * close enough. The acceptable gap widens the longer both have waited:
 * 100 points, +50 per second, up to 700. Unrated seeks pair with anyone.
 */
@Service
public class Matchmaker implements org.springframework.context.SmartLifecycle {

    private static final Logger log = LoggerFactory.getLogger(Matchmaker.class);
    static final String KEY = "evilchess:seeks";

    record Seek(String userId, String tc, boolean rated, int rating, long since) {}

    private final StringRedisTemplate redis;
    private final GameHub hub;
    private final RatingService ratings;
    private final JsonMapper json;
    private ScheduledExecutorService timer;

    public Matchmaker(StringRedisTemplate redis, GameHub hub, RatingService ratings, JsonMapper json) {
        this.redis = redis;
        this.hub = hub;
        this.ratings = ratings;
        this.json = json;
    }

    private volatile boolean running;

    /**
     * Started and stopped with the application context (also when a test
     * framework pauses a cached context), in the last phase: it stops before
     * the Redis connection it uses.
     */
    @Override
    public void start() {
        redis.delete(KEY); // seeks don't survive a restart: their sockets are gone
        timer = Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "matchmaker");
            t.setDaemon(true);
            return t;
        });
        timer.scheduleAtFixedRate(() -> {
            try {
                match(System.currentTimeMillis());
            } catch (Exception e) {
                if (running) log.warn("Matchmaking failed", e); // else: shutting down
            }
        }, 500, 500, TimeUnit.MILLISECONDS);
        running = true;
    }

    @Override
    public void stop() {
        running = false;
        if (timer != null) timer.shutdownNow();
    }

    @Override
    public boolean isRunning() {
        return running;
    }

    @Override
    public int getPhase() {
        return Integer.MAX_VALUE;
    }

    public void seek(UUID userId, String tcText, boolean rated) {
        TimeControl tc = TimeControl.parse(tcText);
        int rating = ratings.get(userId, tc.perf()).rounded();
        Seek s = new Seek(userId.toString(), tc.label(), rated, rating, System.currentTimeMillis());
        redis.opsForHash().put(KEY, s.userId(), json.writeValueAsString(s));
        hub.sendToUser(userId, Map.of("t", "seeking", "tc", tc.label(), "rated", rated));
    }

    public void cancel(UUID userId) {
        if (redis.opsForHash().delete(KEY, userId.toString()) > 0) {
            hub.sendToUser(userId, Map.of("t", "seekCanceled"));
        }
    }

    /** Rating gap allowed after waiting [ms]. */
    static int range(long waitedMs) {
        return (int) Math.min(700, 100 + 50 * (waitedMs / 1000));
    }

    static boolean compatible(Seek a, Seek b, long now) {
        if (a.userId().equals(b.userId()) || !a.tc().equals(b.tc()) || a.rated() != b.rated()) return false;
        if (!a.rated()) return true;
        int allowed = Math.min(range(now - a.since()), range(now - b.since()));
        return Math.abs(a.rating() - b.rating()) <= allowed;
    }

    void match(long now) {
        List<Seek> seeks = new ArrayList<>();
        for (Object v : redis.opsForHash().values(KEY)) {
            seeks.add(json.readValue(String.valueOf(v), Seek.class));
        }
        seeks.sort(Comparator.comparingLong(Seek::since)); // longest waiting first
        List<String> paired = new ArrayList<>();
        for (int i = 0; i < seeks.size(); i++) {
            Seek a = seeks.get(i);
            if (paired.contains(a.userId())) continue;
            for (int j = i + 1; j < seeks.size(); j++) {
                Seek b = seeks.get(j);
                if (paired.contains(b.userId()) || !compatible(a, b, now)) continue;
                // Take both seeks out; if either is gone (cancelled), skip.
                Long removed = redis.opsForHash().delete(KEY, a.userId(), b.userId());
                if (removed == null || removed < 2) break;
                paired.add(a.userId());
                paired.add(b.userId());
                boolean aWhite = ThreadLocalRandom.current().nextBoolean();
                UUID ua = UUID.fromString(a.userId());
                UUID ub = UUID.fromString(b.userId());
                hub.create(aWhite ? ua : ub, aWhite ? ub : ua, TimeControl.parse(a.tc()), a.rated());
                break;
            }
        }
    }

    /** For tests. */
    public void matchNow() {
        match(System.currentTimeMillis());
    }
}
