package com.evilchess.server.live;

import com.evilchess.server.users.UserRepository;
import com.github.bhlangonijr.chesslib.Side;
import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import java.io.IOException;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import tools.jackson.databind.json.JsonMapper;

/**
 * Runs every live game on this server: who is connected, who watches what,
 * the clock ticker, and turning client messages into game actions.
 *
 * <p>Games live in memory on one server instance (the move list is saved
 * when a game ends). Running several instances needs sticky routing by game
 * id; see ADR 0005.
 */
@Service
public class GameHub {

    private static final Logger log = LoggerFactory.getLogger(GameHub.class);
    private static final String ALPHABET = "abcdefghijkmnpqrstuvwxyz23456789";

    /** One WebSocket connection of a signed-in user. */
    public static final class Conn {
        final WebSocketSession session;
        public final UUID userId;
        volatile long rttMs = 100;
        volatile long lastChatAt;

        public Conn(WebSocketSession session, UUID userId) {
            this.session = session;
            this.userId = userId;
        }
    }

    private final RatingService ratings;
    private final UserRepository users;
    private final GameStore store;
    private final FairPlay fairPlay;
    private final JsonMapper json;
    private final long firstMoveMs;
    private final long disconnectMs;
    private final SecureRandom random = new SecureRandom();

    private final Map<String, LiveGame> games = new ConcurrentHashMap<>();
    /** When a finished game may be forgotten (kept a while for rematches). */
    private final Map<String, Long> expiry = new ConcurrentHashMap<>();
    private final Map<String, Set<Conn>> watchers = new ConcurrentHashMap<>();
    private final Map<UUID, Set<Conn>> byUser = new ConcurrentHashMap<>();
    private ScheduledExecutorService ticker;

    public GameHub(RatingService ratings, UserRepository users, GameStore store, FairPlay fairPlay,
            JsonMapper json,
            @Value("${evilchess.live.first-move-ms:30000}") long firstMoveMs,
            @Value("${evilchess.live.disconnect-ms:60000}") long disconnectMs) {
        this.ratings = ratings;
        this.users = users;
        this.store = store;
        this.fairPlay = fairPlay;
        this.json = json;
        this.firstMoveMs = firstMoveMs;
        this.disconnectMs = disconnectMs;
    }

    @PostConstruct
    void start() {
        int leftovers = store.abortLeftovers();
        if (leftovers > 0) log.info("Aborted {} games left over from the last run", leftovers);
        ticker = Executors.newSingleThreadScheduledExecutor(r -> {
            Thread t = new Thread(r, "game-ticker");
            t.setDaemon(true);
            return t;
        });
        ticker.scheduleAtFixedRate(this::tickSafely, 100, 100, TimeUnit.MILLISECONDS);
        ticker.scheduleAtFixedRate(this::pingAll, 5, 5, TimeUnit.SECONDS);
    }

    /**
     * Stop as soon as shutdown begins, before Redis and the database are
     * closed under us.
     */
    @org.springframework.context.event.EventListener(org.springframework.context.event.ContextClosedEvent.class)
    @PreDestroy
    void stop() {
        ticker.shutdownNow();
    }

    // ------------------------------------------------------------- games

    public String newId() {
        StringBuilder sb = new StringBuilder(8);
        for (int i = 0; i < 8; i++) sb.append(ALPHABET.charAt(random.nextInt(ALPHABET.length())));
        return sb.toString();
    }

    private LiveGame.Player player(UUID userId, Perf perf) {
        UserRepository.User u = users.byId(userId).orElseThrow();
        RatingService.Rating r = ratings.get(userId, perf);
        return new LiveGame.Player(userId, u.displayName(), r.rounded(), r.provisional());
    }

    /** Starts a game and tells both players. */
    public LiveGame create(UUID whiteId, UUID blackId, TimeControl tc, boolean rated) {
        LiveGame g = new LiveGame(newId(), player(whiteId, tc.perf()), player(blackId, tc.perf()),
                tc, rated, System.currentTimeMillis(), firstMoveMs);
        store.insert(g);
        games.put(g.id, g);
        Map<String, Object> start = Map.of("t", "gameStart", "gameId", g.id);
        sendToUser(whiteId, start);
        sendToUser(blackId, start);
        return g;
    }

    public Optional<LiveGame> game(String id) {
        return Optional.ofNullable(games.get(id));
    }

    /** Running games, highest-rated first (for "watch"). */
    public List<Map<String, Object>> liveGames(int limit) {
        long now = System.currentTimeMillis();
        List<LiveGame> running = new ArrayList<>(games.values().stream()
                .filter(g -> !g.isOver()).toList());
        running.sort(Comparator.comparingInt((LiveGame g) -> g.white.rating() + g.black.rating()).reversed());
        List<Map<String, Object>> out = new ArrayList<>();
        for (LiveGame g : running.subList(0, Math.min(limit, running.size()))) {
            synchronized (g) {
                Map<String, Object> s = g.snapshot(now, this::isOnline);
                s.remove("moves");
                s.put("plies", g.plies());
                out.add(s);
            }
        }
        return out;
    }

    public boolean isOnline(UUID userId) {
        Set<Conn> conns = byUser.get(userId);
        return conns != null && !conns.isEmpty();
    }

    /** The running game [userId] is playing, if any. */
    public Optional<String> playing(UUID userId) {
        return games.values().stream()
                .filter(g -> !g.isOver() && g.sideOf(userId) != null)
                .map(g -> g.id).findFirst();
    }

    // -------------------------------------------------------- connections

    public void connected(Conn conn) {
        byUser.computeIfAbsent(conn.userId, k -> ConcurrentHashMap.newKeySet()).add(conn);
        send(conn, Map.of("t", "hello", "serverTime", System.currentTimeMillis()));
    }

    public void disconnected(Conn conn) {
        Set<Conn> mine = byUser.get(conn.userId);
        if (mine != null) {
            mine.remove(conn);
            if (mine.isEmpty()) byUser.remove(conn.userId);
        }
        long now = System.currentTimeMillis();
        for (Map.Entry<String, Set<Conn>> w : watchers.entrySet()) {
            if (!w.getValue().remove(conn)) continue;
            LiveGame g = games.get(w.getKey());
            if (g == null) continue;
            synchronized (g) {
                Side side = g.sideOf(conn.userId);
                if (side != null && !g.isOver() && !watching(conn.userId, g.id)) {
                    g.playerGone(side, now);
                    broadcastState(g);
                }
            }
        }
    }

    private boolean watching(UUID userId, String gameId) {
        Set<Conn> w = watchers.get(gameId);
        return w != null && w.stream().anyMatch(c -> c.userId.equals(userId));
    }

    /** Handles one message from a client. */
    public void onMessage(Conn conn, Map<String, Object> msg) {
        String type = String.valueOf(msg.get("t"));
        if (type.equals("pong")) {
            Object at = msg.get("at");
            if (at instanceof Number n) {
                long rtt = Math.max(0, System.currentTimeMillis() - n.longValue());
                conn.rttMs = (conn.rttMs * 3 + rtt) / 4; // smoothed
            }
            return;
        }
        String gameId = msg.get("gameId") instanceof String s ? s : null;
        LiveGame g = gameId == null ? null : games.get(gameId);
        if (g == null) {
            send(conn, Map.of("t", "error", "code", "unknown_game", "gameId", String.valueOf(gameId)));
            return;
        }
        long now = System.currentTimeMillis();
        synchronized (g) {
            Side side = g.sideOf(conn.userId);
            switch (type) {
                case "join" -> {
                    watchers.computeIfAbsent(g.id, k -> ConcurrentHashMap.newKeySet()).add(conn);
                    if (side != null) g.playerBack(side);
                    broadcastState(g);
                }
                case "move" -> {
                    if (side == null) return;
                    int ply = msg.get("ply") instanceof Number n ? n.intValue() : -1;
                    long lagComp = Math.min(conn.rttMs / 2, 400);
                    LiveGame.MoveResult r = g.play(side, String.valueOf(msg.get("uci")), ply, now, lagComp);
                    if (r == LiveGame.MoveResult.OK || g.isOver()) {
                        afterChange(g);
                    } else if (r != LiveGame.MoveResult.STALE) {
                        send(conn, Map.of("t", "error", "code", r.name().toLowerCase(), "gameId", g.id));
                        sendState(conn, g); // let the client resync its board
                    }
                }
                case "resign" -> {
                    if (side != null && g.resign(side)) afterChange(g);
                }
                case "abort" -> {
                    if (side != null && g.abort(side)) afterChange(g);
                }
                case "draw" -> {
                    if (side != null && g.draw(side, String.valueOf(msg.get("action")))) afterChange(g);
                }
                case "rematch" -> {
                    if (side == null) return;
                    if (g.rematch(side, String.valueOf(msg.get("action")))) {
                        LiveGame next = create(g.black.id(), g.white.id(), g.tc, g.rated);
                        g.setRematch(next.id);
                    }
                    broadcastState(g);
                }
                case "chat" -> chat(conn, g, side, String.valueOf(msg.get("text")));
                default -> send(conn, Map.of("t", "error", "code", "unknown_message"));
            }
        }
    }

    private void chat(Conn conn, LiveGame g, Side side, String raw) {
        if (side == null) return; // spectators can't chat
        long now = System.currentTimeMillis();
        if (now - conn.lastChatAt < 700) return;
        conn.lastChatAt = now;
        String text = raw.replaceAll("\\p{Cntrl}", " ").strip();
        if (text.isEmpty()) return;
        if (text.length() > 140) text = text.substring(0, 140);
        Map<String, Object> msg = new LinkedHashMap<>();
        msg.put("t", "chat");
        msg.put("gameId", g.id);
        msg.put("from", g.player(side).name());
        msg.put("userId", conn.userId.toString());
        msg.put("text", text);
        msg.put("at", now);
        for (Conn c : watchers.getOrDefault(g.id, Set.of())) {
            if (g.sideOf(c.userId) != null) send(c, msg);
        }
    }

    // -------------------------------------------------------------- ticks

    private void tickSafely() {
        try {
            tick(System.currentTimeMillis());
        } catch (Exception e) {
            log.warn("Game tick failed", e);
        }
    }

    void tick(long now) {
        for (LiveGame g : games.values()) {
            synchronized (g) {
                if (g.tick(now, disconnectMs)) afterChange(g);
            }
        }
        expiry.forEach((id, until) -> {
            if (now > until) {
                expiry.remove(id);
                games.remove(id);
                watchers.remove(id);
            }
        });
    }

    private void pingAll() {
        long now = System.currentTimeMillis();
        byUser.values().forEach(conns -> conns.forEach(c -> send(c, Map.of("t", "ping", "at", now))));
    }

    /** After a move or an ending: rate, save, and tell everyone. */
    private void afterChange(LiveGame g) {
        if (g.isOver() && !expiry.containsKey(g.id)) {
            if (g.status() == LiveGame.Status.ENDED && g.rated) {
                g.setRatingDiff(ratings.rate(g.white.id(), g.black.id(), g.tc.perf(), g.whiteScore()));
            }
            store.finish(g);
            if (g.status() == LiveGame.Status.ENDED && g.rated) {
                fairPlay.afterGame(g.white.id());
                fairPlay.afterGame(g.black.id());
            }
            expiry.put(g.id, System.currentTimeMillis() + 10 * 60_000);
        }
        broadcastState(g);
    }

    // ------------------------------------------------------------ sending

    private void broadcastState(LiveGame g) {
        Map<String, Object> state = Map.of("t", "state", "game",
                g.snapshot(System.currentTimeMillis(), this::isOnline));
        for (Conn c : watchers.getOrDefault(g.id, Set.of())) send(c, state);
    }

    private void sendState(Conn conn, LiveGame g) {
        send(conn, Map.of("t", "state", "game", g.snapshot(System.currentTimeMillis(), this::isOnline)));
    }

    public void sendToUser(UUID userId, Map<String, Object> msg) {
        for (Conn c : byUser.getOrDefault(userId, Set.of())) send(c, msg);
    }

    public void send(Conn conn, Map<String, Object> msg) {
        try {
            if (conn.session.isOpen()) conn.session.sendMessage(new TextMessage(json.writeValueAsString(msg)));
        } catch (IOException | IllegalStateException e) {
            log.debug("Send to {} failed: {}", conn.userId, e.toString());
        }
    }

    /** For tests: run the ticker once at [now]. */
    public void tickForTest(long now) {
        tick(now);
    }
}
