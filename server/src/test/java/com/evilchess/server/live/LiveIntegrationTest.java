package com.evilchess.server.live;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.evilchess.server.IntegrationTest;
import com.jayway.jsonpath.JsonPath;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.LinkedBlockingDeque;
import java.util.concurrent.TimeUnit;
import java.util.function.Predicate;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.HttpMethod;
import org.springframework.test.context.TestPropertySource;
import tools.jackson.databind.json.JsonMapper;

/**
 * Real WebSocket clients against the running server (Postgres + Redis via
 * Testcontainers): matchmaking, a full game with a reconnect, challenges,
 * draws, abandonment, spectators, chat, friends and reports.
 */
@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT)
@TestPropertySource(properties = {
    "evilchess.live.disconnect-ms=1500",
    "evilchess.live.first-move-ms=30000",
})
class LiveIntegrationTest extends IntegrationTest {

    @LocalServerPort
    int port;

    @Autowired
    JsonMapper json;

    /** A test client: one WebSocket and everything it received. */
    final class Client implements WebSocket.Listener {
        final String token;
        final LinkedBlockingDeque<Map<String, Object>> inbox = new LinkedBlockingDeque<>();
        final StringBuilder partial = new StringBuilder();
        WebSocket ws;

        Client(String token) throws Exception {
            this.token = token;
            connect();
        }

        void connect() throws Exception {
            inbox.clear();
            ws = HttpClient.newHttpClient().newWebSocketBuilder()
                    .buildAsync(URI.create("ws://localhost:" + port + "/api/v1/ws?token=" + token), this)
                    .get(5, TimeUnit.SECONDS);
            await(m -> "hello".equals(m.get("t")));
        }

        void close() throws Exception {
            ws.sendClose(WebSocket.NORMAL_CLOSURE, "bye").get(5, TimeUnit.SECONDS);
        }

        @Override
        @SuppressWarnings("unchecked")
        public CompletionStage<?> onText(WebSocket webSocket, CharSequence data, boolean last) {
            partial.append(data);
            if (last) {
                Map<String, Object> msg = json.readValue(partial.toString(), Map.class);
                partial.setLength(0);
                if ("ping".equals(msg.get("t"))) {
                    send(Map.of("t", "pong", "at", msg.get("at")));
                } else {
                    inbox.add(msg);
                }
            }
            webSocket.request(1);
            return null;
        }

        void send(Map<String, Object> msg) {
            ws.sendText(json.writeValueAsString(msg), true).join();
        }

        /** Waits for (and consumes messages up to) the first match. */
        Map<String, Object> await(Predicate<Map<String, Object>> p) throws InterruptedException {
            long until = System.currentTimeMillis() + 10_000;
            while (System.currentTimeMillis() < until) {
                Map<String, Object> m = inbox.poll(100, TimeUnit.MILLISECONDS);
                if (m != null && p.test(m)) return m;
            }
            throw new AssertionError("timed out; inbox=" + inbox);
        }

        @SuppressWarnings("unchecked")
        Map<String, Object> awaitState(Predicate<Map<String, Object>> p) throws InterruptedException {
            return (Map<String, Object>) await(m -> "state".equals(m.get("t"))
                    && p.test((Map<String, Object>) m.get("game"))).get("game");
        }

        void move(String gameId, String uci, int ply) {
            send(Map.of("t", "move", "gameId", gameId, "uci", uci, "ply", ply));
        }
    }

    record Player(String token, String id) {}

    Player register() throws Exception {
        Res r = newUserTokens();
        String token = r.json("$.accessToken");
        String id = get("/api/v1/me", token).json("$.id");
        return new Player(token, id);
    }

    @SuppressWarnings("unchecked")
    static List<String> moves(Map<String, Object> game) {
        return (List<String>) game.get("moves");
    }

    @SuppressWarnings("unchecked")
    static String id(Map<String, Object> game, String side) {
        return (String) ((Map<String, Object>) game.get(side)).get("id");
    }

    @Test
    void matchmakingFullGameWithReconnectRatingsAndSync() throws Exception {
        Player p1 = register();
        Player p2 = register();
        Client c1 = new Client(p1.token());
        Client c2 = new Client(p2.token());

        c1.send(Map.of("t", "seek", "tc", "3+2", "rated", true));
        c1.await(m -> "seeking".equals(m.get("t")));
        c2.send(Map.of("t", "seek", "tc", "3+2", "rated", true));
        String gameId = (String) c1.await(m -> "gameStart".equals(m.get("t"))).get("gameId");
        assertThat(c2.await(m -> "gameStart".equals(m.get("t"))).get("gameId")).isEqualTo(gameId);

        c1.send(Map.of("t", "join", "gameId", gameId));
        c2.send(Map.of("t", "join", "gameId", gameId));
        Map<String, Object> state = c1.awaitState(g -> true);
        boolean p1White = id(state, "white").equals(p1.id());
        Client white = p1White ? c1 : c2;
        Client black = p1White ? c2 : c1;
        Player whiteP = p1White ? p1 : p2;
        Player blackP = p1White ? p2 : p1;

        white.move(gameId, "e2e4", 0);
        black.awaitState(g -> moves(g).size() == 1);
        black.move(gameId, "e7e5", 1);
        white.awaitState(g -> moves(g).size() == 2);

        // Black's connection drops: White is told, the game goes on.
        black.close();
        white.awaitState(g -> ((Map<?, ?>) g.get("gone")).containsKey("black"));
        white.move(gameId, "f1c4", 2);

        // Black reconnects, rejoins and gets the whole game back.
        black.connect();
        black.send(Map.of("t", "join", "gameId", gameId));
        Map<String, Object> resumed = black.awaitState(g -> true);
        assertThat(moves(resumed)).containsExactly("e2e4", "e7e5", "f1c4");
        assertThat((Map<?, ?>) resumed.get("gone")).isEmpty();
        // A move re-sent from before the drop is ignored, not replayed.
        black.move(gameId, "e7e5", 1);

        black.move(gameId, "b8c6", 3);
        white.awaitState(g -> moves(g).size() == 4);
        white.move(gameId, "d1h5", 4);
        black.awaitState(g -> moves(g).size() == 5);
        black.move(gameId, "g8f6", 5);
        white.awaitState(g -> moves(g).size() == 6);
        white.move(gameId, "h5f7", 6); // mate

        Map<String, Object> end = black.awaitState(g -> "ended".equals(g.get("status")));
        assertThat(end.get("result")).isEqualTo("1-0");
        assertThat(end.get("termination")).isEqualTo("checkmate");
        Map<?, ?> diff = (Map<?, ?>) end.get("ratingDiff");
        assertThat((Integer) diff.get("white")).isPositive();
        assertThat((Integer) diff.get("black")).isNegative();

        // Ratings, history, and the game in both players' sync.
        Res ratings = get("/api/v1/me/ratings", whiteP.token());
        assertThat((Integer) ratings.json("$.blitz.rating")).isGreaterThan(1500);
        assertThat((Integer) ratings.json("$.blitz.games")).isEqualTo(1);
        assertThat((List<?>) get("/api/v1/me/games", blackP.token()).json("$")).hasSize(1);
        for (Player p : List.of(whiteP, blackP)) {
            Res sync = post("/api/v1/sync", "{\"since\":0,\"changes\":[]}", p.token());
            List<String> payloads = sync.json("$.changes[?(@.kind == 'online')].payload");
            assertThat(payloads).hasSize(1);
            assertThat((List<String>) JsonPath.read(payloads.get(0), "$.moves")).hasSize(7);
            assertThat((String) JsonPath.read(payloads.get(0), "$.userSide"))
                    .isEqualTo(p == whiteP ? "white" : "black");
        }
        assertThat((String) get("/api/v1/live/games/" + gameId, null).json("$.status")).isEqualTo("ended");

        // Rematch: both ask, a new game starts with colours swapped.
        white.send(Map.of("t", "rematch", "gameId", gameId, "action", "offer"));
        black.send(Map.of("t", "rematch", "gameId", gameId, "action", "offer"));
        String next = (String) white.await(m -> "gameStart".equals(m.get("t"))).get("gameId");
        white.send(Map.of("t", "join", "gameId", next));
        assertThat(id(white.awaitState(g -> next.equals(g.get("id"))), "black")).isEqualTo(whiteP.id());
    }

    @Test
    void challengeLinkStartsAGame() throws Exception {
        Player a = register();
        Player b = register();
        Client ca = new Client(a.token());

        Res created = post("/api/v1/challenges", "{\"tc\":\"5+0\",\"color\":\"white\",\"rated\":false}", a.token());
        assertThat(created.status()).isEqualTo(201);
        String id = created.json("$.id");
        Res seen = get("/api/v1/challenges/" + id, null);
        assertThat((String) seen.json("$.tc")).isEqualTo("5+0");
        assertThat((String) seen.json("$.status")).isEqualTo("open");

        assertThat(post("/api/v1/challenges/" + id + "/accept", null, a.token()).status()).isEqualTo(400);
        Res accepted = post("/api/v1/challenges/" + id + "/accept", null, b.token());
        String gameId = accepted.json("$.gameId");
        assertThat(ca.await(m -> "gameStart".equals(m.get("t"))).get("gameId")).isEqualTo(gameId);
        assertThat(post("/api/v1/challenges/" + id + "/accept", null, register().token()).status())
                .isEqualTo(409);

        ca.send(Map.of("t", "join", "gameId", gameId));
        Map<String, Object> g = ca.awaitState(s -> true);
        assertThat(id(g, "white")).isEqualTo(a.id());
        assertThat(g.get("rated")).isEqualTo(false);
    }

    @Test
    void drawsAbortAndResign() throws Exception {
        Player a = register();
        Player b = register();
        Client ca = new Client(a.token());
        Client cb = new Client(b.token());
        String gameId = startGame(a, b, ca, cb);

        // Abort before both have moved.
        ca.send(Map.of("t", "abort", "gameId", gameId));
        assertThat(cb.awaitState(g -> "aborted".equals(g.get("status"))).get("result")).isNull();

        String g2 = startGame(a, b, ca, cb);
        ca.move(g2, "e2e4", 0);
        cb.awaitState(g -> moves(g).size() == 1);
        cb.move(g2, "e7e5", 1);
        ca.awaitState(g -> moves(g).size() == 2);
        ca.send(Map.of("t", "draw", "gameId", g2, "action", "offer"));
        cb.awaitState(g -> "white".equals(g.get("drawOffer")));
        cb.send(Map.of("t", "draw", "gameId", g2, "action", "accept"));
        Map<String, Object> drawn = ca.awaitState(g -> "ended".equals(g.get("status")));
        assertThat(drawn.get("result")).isEqualTo("1/2-1/2");
        assertThat(drawn.get("termination")).isEqualTo("agreement");

        String g3 = startGame(a, b, ca, cb);
        ca.move(g3, "d2d4", 0);
        cb.awaitState(g -> moves(g).size() == 1);
        cb.move(g3, "d7d5", 1);
        ca.awaitState(g -> moves(g).size() == 2);
        cb.send(Map.of("t", "resign", "gameId", g3));
        assertThat(ca.awaitState(g -> "ended".equals(g.get("status"))).get("result")).isEqualTo("1-0");
    }

    @Test
    void aPlayerWhoLeavesLosesAfterTheTimeout() throws Exception {
        Player a = register();
        Player b = register();
        Client ca = new Client(a.token());
        Client cb = new Client(b.token());
        String gameId = startGame(a, b, ca, cb);
        ca.move(gameId, "e2e4", 0);
        cb.awaitState(g -> moves(g).size() == 1);
        cb.move(gameId, "e7e5", 1);
        ca.awaitState(g -> moves(g).size() == 2);

        cb.close(); // and never comes back (timeout is 1.5 s in this test)
        Map<String, Object> end = ca.awaitState(g -> "ended".equals(g.get("status")));
        assertThat(end.get("result")).isEqualTo("1-0");
        assertThat(end.get("termination")).isEqualTo("abandoned");
    }

    @Test
    void spectatorsWatchButOnlyPlayersChat() throws Exception {
        Player a = register();
        Player b = register();
        Player c = register();
        Client ca = new Client(a.token());
        Client cb = new Client(b.token());
        String gameId = startGame(a, b, ca, cb);

        List<String> live = get("/api/v1/live/games", null).json("$[*].id");
        assertThat(live).contains(gameId);

        Client watcher = new Client(c.token());
        watcher.send(Map.of("t", "join", "gameId", gameId));
        watcher.awaitState(g -> true);
        ca.move(gameId, "e2e4", 0);
        assertThat(moves(watcher.awaitState(g -> moves(g).size() == 1))).containsExactly("e2e4");
        // A spectator can't move for anyone.
        watcher.move(gameId, "e7e5", 1);

        ca.send(Map.of("t", "chat", "gameId", gameId, "text", "  good luck!\u0007 "));
        Map<String, Object> msg = cb.await(m -> "chat".equals(m.get("t")));
        assertThat(msg.get("text")).isEqualTo("good luck!");
        watcher.send(Map.of("t", "chat", "gameId", gameId, "text", "hi"));
        Thread.sleep(300);
        assertThat(watcher.inbox).noneMatch(m -> "chat".equals(m.get("t")));
        assertThat(cb.inbox).noneMatch(m -> "chat".equals(m.get("t")) && "hi".equals(m.get("text")));
    }

    @Test
    void friendsPresenceAndDirectChallenges() throws Exception {
        Player a = register();
        Player b = register();
        Client cb = new Client(b.token());

        assertThat(call(HttpMethod.POST, "/api/v1/friends/" + b.id(), null, a.token()).status()).isEqualTo(204);
        Res friends = get("/api/v1/friends", a.token());
        assertThat((String) friends.json("$[0].id")).isEqualTo(b.id());
        assertThat((Boolean) friends.json("$[0].online")).isTrue();
        assertThat(get("/api/v1/users/" + b.id(), null).status()).isEqualTo(200);

        post("/api/v1/challenges", "{\"tc\":\"10+0\",\"rated\":true,\"toUserId\":\"" + b.id() + "\"}", a.token());
        Map<String, Object> incoming = cb.await(m -> "challenge".equals(m.get("t")));
        assertThat(((Map<?, ?>) incoming.get("challenge")).get("tc")).isEqualTo("10+0");
        // Someone else can't take a challenge meant for b.
        String cid = (String) ((Map<?, ?>) incoming.get("challenge")).get("id");
        assertThat(post("/api/v1/challenges/" + cid + "/accept", null, register().token()).status()).isEqualTo(404);

        cb.close();
        Thread.sleep(200);
        assertThat((Boolean) get("/api/v1/friends", a.token()).json("$[0].online")).isFalse();
    }

    @Test
    void reportsFlagForHumanReview() throws Exception {
        Player suspect = register();
        for (int i = 0; i < 3; i++) {
            Player r = register();
            assertThat(post("/api/v1/reports",
                    "{\"userId\":\"" + suspect.id() + "\",\"reason\":\"cheat\"}", r.token()).status())
                    .isEqualTo(201);
        }
        assertThat(jdbc.sql("SELECT COUNT(*) FROM fairplay_flags WHERE user_id = ?::uuid AND kind = 'reports'")
                .param(suspect.id()).query(Integer.class).single()).isEqualTo(1);
        assertThat(post("/api/v1/reports", "{\"userId\":\"" + suspect.id() + "\",\"reason\":\"rude\"}",
                register().token()).status()).isEqualTo(400);
    }

    @Test
    void theSocketNeedsAValidToken() {
        assertThatThrownBy(() -> HttpClient.newHttpClient().newWebSocketBuilder()
                .buildAsync(URI.create("ws://localhost:" + port + "/api/v1/ws?token=nope"),
                        new WebSocket.Listener() {})
                .get(5, TimeUnit.SECONDS)).hasCauseInstanceOf(java.net.http.WebSocketHandshakeException.class);
    }

    /** A gets White via a challenge; both join. Returns the game id. */
    String startGame(Player a, Player b, Client ca, Client cb) throws Exception {
        String id = post("/api/v1/challenges", "{\"tc\":\"3+2\",\"color\":\"white\",\"rated\":false}", a.token())
                .json("$.id");
        String gameId = post("/api/v1/challenges/" + id + "/accept", null, b.token()).json("$.gameId");
        ca.await(m -> "gameStart".equals(m.get("t")) && gameId.equals(m.get("gameId")));
        cb.await(m -> "gameStart".equals(m.get("t")) && gameId.equals(m.get("gameId")));
        ca.send(Map.of("t", "join", "gameId", gameId));
        cb.send(Map.of("t", "join", "gameId", gameId));
        ca.awaitState(g -> gameId.equals(g.get("id")));
        cb.awaitState(g -> gameId.equals(g.get("id")));
        return gameId;
    }

    static Duration seconds(int s) {
        return Duration.ofSeconds(s);
    }
}
