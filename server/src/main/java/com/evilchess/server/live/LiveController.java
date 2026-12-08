package com.evilchess.server.live;

import com.evilchess.server.common.ApiException;
import com.evilchess.server.users.MeController;
import com.evilchess.server.users.UserRepository;
import io.swagger.v3.oas.annotations.Operation;
import jakarta.validation.Valid;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.Size;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.UUID;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.security.core.annotation.AuthenticationPrincipal;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.web.bind.annotation.DeleteMapping;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.ResponseStatus;
import org.springframework.web.bind.annotation.RestController;

/** Online play over REST: live games, ratings, challenges, friends, reports. */
@RestController
@RequestMapping("/api/v1")
public class LiveController {

    public record ChallengeRequest(@NotBlank String tc, String color, boolean rated, UUID toUserId) {}

    public record ReportRequest(
            UUID userId, String gameId, @NotBlank String reason, @Size(max = 500) String note) {}

    private static final Set<String> REASONS = Set.of("cheat", "abuse", "stalling", "boost", "other");

    private final GameHub hub;
    private final GameStore store;
    private final RatingService ratings;
    private final UserRepository users;
    private final FairPlay fairPlay;
    private final JdbcClient jdbc;

    public LiveController(GameHub hub, GameStore store, RatingService ratings, UserRepository users,
            FairPlay fairPlay, JdbcClient jdbc) {
        this.hub = hub;
        this.store = store;
        this.ratings = ratings;
        this.users = users;
        this.fairPlay = fairPlay;
        this.jdbc = jdbc;
    }

    // ------------------------------------------------------------- games

    @GetMapping("/live/games")
    @Operation(summary = "Games being played now, to watch")
    public List<Map<String, Object>> live() {
        return hub.liveGames(30);
    }

    @GetMapping("/live/games/{id}")
    @Operation(summary = "One game: live state, or the saved result")
    public Map<String, Object> game(@PathVariable String id) {
        var live = hub.game(id);
        if (live.isPresent()) {
            LiveGame g = live.get();
            synchronized (g) {
                return g.snapshot(System.currentTimeMillis(), hub::isOnline);
            }
        }
        GameStore.GameRow r = store.get(id)
                .orElseThrow(() -> ApiException.notFound("unknown_game", "No such game"));
        return historyJson(r);
    }

    @GetMapping("/me/ratings")
    @Operation(summary = "Your rating for each speed")
    public Map<String, Map<String, Object>> myRatings(@AuthenticationPrincipal Jwt jwt) {
        return ratingsJson(MeController.userId(jwt));
    }

    @GetMapping("/me/games")
    @Operation(summary = "Your recent online games")
    public List<Map<String, Object>> myGames(@AuthenticationPrincipal Jwt jwt) {
        return store.history(MeController.userId(jwt), 50).stream().map(this::historyJson).toList();
    }

    @GetMapping("/users/{id}")
    @Operation(summary = "A player's public profile")
    public Map<String, Object> user(@PathVariable UUID id) {
        UserRepository.User u = users.byId(id)
                .orElseThrow(() -> ApiException.notFound("unknown_user", "No such player"));
        Map<String, Object> out = new LinkedHashMap<>();
        out.put("id", u.id());
        out.put("displayName", u.displayName());
        out.put("ratings", ratingsJson(id));
        out.put("online", hub.isOnline(id));
        out.put("playing", hub.playing(id).orElse(null));
        return out;
    }

    private Map<String, Map<String, Object>> ratingsJson(UUID userId) {
        Map<String, Map<String, Object>> out = new LinkedHashMap<>();
        ratings.all(userId).forEach((perf, r) -> out.put(perf,
                Map.of("rating", r.rounded(), "provisional", r.provisional(), "games", r.games())));
        return out;
    }

    private Map<String, Object> historyJson(GameStore.GameRow r) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", r.id());
        m.put("white", Map.of("id", r.whiteId().toString(), "name", r.whiteName(), "rating", r.whiteRating()));
        m.put("black", Map.of("id", r.blackId().toString(), "name", r.blackName(), "rating", r.blackRating()));
        m.put("tc", new TimeControl(r.initialMs(), r.incrementMs()).label());
        m.put("perf", r.perf());
        m.put("rated", r.rated());
        m.put("moves", r.moves().isBlank() ? List.of() : List.of(r.moves().split(" ")));
        m.put("status", r.status());
        m.put("result", r.result());
        m.put("termination", r.termination());
        if (r.whiteRatingDiff() != null) {
            m.put("ratingDiff", Map.of("white", r.whiteRatingDiff(), "black", r.blackRatingDiff()));
        }
        m.put("createdAt", r.createdAt());
        return m;
    }

    // -------------------------------------------------------- challenges

    @PostMapping("/challenges")
    @ResponseStatus(HttpStatus.CREATED)
    @Operation(summary = "Create a challenge link, or challenge one player")
    public Map<String, Object> challenge(@AuthenticationPrincipal Jwt jwt, @Valid @RequestBody ChallengeRequest req) {
        UUID me = MeController.userId(jwt);
        TimeControl tc = TimeControl.parse(req.tc());
        String color = req.color() == null ? "random" : req.color();
        if (!Set.of("white", "black", "random").contains(color)) {
            throw ApiException.badRequest("invalid_color", "color must be white, black or random");
        }
        if (req.toUserId() != null) {
            if (req.toUserId().equals(me)) throw ApiException.badRequest("self_challenge", "You can't challenge yourself");
            users.byId(req.toUserId()).orElseThrow(() -> ApiException.notFound("unknown_user", "No such player"));
        }
        String id = hub.newId();
        jdbc.sql("""
                INSERT INTO challenges (id, challenger_id, dest_user_id, initial_ms, increment_ms, color, rated)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """).params(id, me, req.toUserId(), tc.initialMs(), tc.incrementMs(), color, req.rated()).update();
        Map<String, Object> c = challengeJson(id);
        if (req.toUserId() != null) hub.sendToUser(req.toUserId(), Map.of("t", "challenge", "challenge", c));
        return c;
    }

    @GetMapping("/challenges/{id}")
    @Operation(summary = "Look at a challenge (to accept it)")
    public Map<String, Object> getChallenge(@PathVariable String id) {
        return challengeJson(id);
    }

    @PostMapping("/challenges/{id}/accept")
    @Operation(summary = "Accept a challenge: the game starts")
    public Map<String, Object> accept(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        UUID me = MeController.userId(jwt);
        record C(UUID challengerId, UUID destUserId, int initialMs, int incrementMs, String color,
                boolean rated, String status) {}
        C c = jdbc.sql("""
                SELECT challenger_id, dest_user_id, initial_ms, increment_ms, color, rated, status
                FROM challenges WHERE id = ? AND created_at > now() - interval '1 day'
                """).param(id).query(C.class).optional()
                .orElseThrow(() -> ApiException.notFound("unknown_challenge", "This challenge has expired"));
        if (!c.status().equals("open")) throw ApiException.conflict("challenge_taken", "This challenge was already taken");
        if (c.challengerId().equals(me)) throw ApiException.badRequest("self_challenge", "You can't accept your own challenge");
        if (c.destUserId() != null && !c.destUserId().equals(me)) {
            throw ApiException.notFound("unknown_challenge", "This challenge is for someone else");
        }
        // Only one acceptor wins the race.
        int taken = jdbc.sql("UPDATE challenges SET status = 'accepted' WHERE id = ? AND status = 'open'")
                .param(id).update();
        if (taken == 0) throw ApiException.conflict("challenge_taken", "This challenge was already taken");
        boolean challengerWhite = switch (c.color()) {
            case "white" -> true;
            case "black" -> false;
            default -> java.util.concurrent.ThreadLocalRandom.current().nextBoolean();
        };
        LiveGame g = hub.create(challengerWhite ? c.challengerId() : me, challengerWhite ? me : c.challengerId(),
                new TimeControl(c.initialMs(), c.incrementMs()), c.rated());
        jdbc.sql("UPDATE challenges SET game_id = ? WHERE id = ?").params(g.id, id).update();
        return Map.of("gameId", g.id);
    }

    @DeleteMapping("/challenges/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary = "Cancel your challenge")
    public void cancelChallenge(@AuthenticationPrincipal Jwt jwt, @PathVariable String id) {
        jdbc.sql("UPDATE challenges SET status = 'canceled' WHERE id = ? AND challenger_id = ? AND status = 'open'")
                .params(id, MeController.userId(jwt)).update();
    }

    private Map<String, Object> challengeJson(String id) {
        record C(String id, UUID challengerId, UUID destUserId, int initialMs, int incrementMs,
                String color, boolean rated, String status, String gameId) {}
        C c = jdbc.sql("""
                SELECT id, challenger_id, dest_user_id, initial_ms, increment_ms, color, rated, status, game_id
                FROM challenges WHERE id = ?
                """).param(id).query(C.class).optional()
                .orElseThrow(() -> ApiException.notFound("unknown_challenge", "No such challenge"));
        TimeControl tc = new TimeControl(c.initialMs(), c.incrementMs());
        UserRepository.User u = users.byId(c.challengerId()).orElseThrow();
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("id", c.id());
        m.put("challenger", Map.of("id", u.id().toString(), "name", u.displayName(),
                "rating", ratings.get(u.id(), tc.perf()).rounded()));
        m.put("toUserId", c.destUserId() == null ? null : c.destUserId().toString());
        m.put("tc", tc.label());
        m.put("perf", tc.perf().key());
        m.put("color", c.color());
        m.put("rated", c.rated());
        m.put("status", c.status());
        m.put("gameId", c.gameId());
        return m;
    }

    // ----------------------------------------------------------- friends

    @GetMapping("/friends")
    @Operation(summary = "Your friends, with who is online and playing")
    public List<Map<String, Object>> friends(@AuthenticationPrincipal Jwt jwt) {
        record F(UUID id, String displayName) {}
        List<F> list = jdbc.sql("""
                SELECT u.id, u.display_name FROM follows f JOIN users u ON u.id = f.friend_id
                WHERE f.user_id = ? ORDER BY lower(u.display_name)
                """).param(MeController.userId(jwt)).query(F.class).list();
        List<Map<String, Object>> out = new ArrayList<>();
        for (F f : list) {
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("id", f.id().toString());
            m.put("displayName", f.displayName());
            m.put("online", hub.isOnline(f.id()));
            m.put("playing", hub.playing(f.id()).orElse(null));
            out.add(m);
        }
        out.sort((a, b) -> Boolean.compare((boolean) b.get("online"), (boolean) a.get("online")));
        return out;
    }

    @PostMapping("/friends/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary = "Add a friend")
    public void addFriend(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        UUID me = MeController.userId(jwt);
        if (me.equals(id)) throw ApiException.badRequest("self_friend", "That's you");
        users.byId(id).orElseThrow(() -> ApiException.notFound("unknown_user", "No such player"));
        jdbc.sql("INSERT INTO follows (user_id, friend_id) VALUES (?, ?) ON CONFLICT DO NOTHING")
                .params(me, id).update();
    }

    @DeleteMapping("/friends/{id}")
    @ResponseStatus(HttpStatus.NO_CONTENT)
    @Operation(summary = "Remove a friend")
    public void removeFriend(@AuthenticationPrincipal Jwt jwt, @PathVariable UUID id) {
        jdbc.sql("DELETE FROM follows WHERE user_id = ? AND friend_id = ?")
                .params(MeController.userId(jwt), id).update();
    }

    // ----------------------------------------------------------- reports

    @PostMapping("/reports")
    @ResponseStatus(HttpStatus.CREATED)
    @Operation(summary = "Report a player (reviewed by a person; nothing is automatic)")
    public void report(@AuthenticationPrincipal Jwt jwt, @Valid @RequestBody ReportRequest req) {
        UUID me = MeController.userId(jwt);
        if (req.userId() == null || req.userId().equals(me)) {
            throw ApiException.badRequest("invalid_report", "Choose who to report");
        }
        if (!REASONS.contains(req.reason())) throw ApiException.badRequest("invalid_reason", "Unknown reason");
        users.byId(req.userId()).orElseThrow(() -> ApiException.notFound("unknown_user", "No such player"));
        jdbc.sql("INSERT INTO reports (reporter_id, reported_id, game_id, reason, note) VALUES (?, ?, ?, ?, ?)")
                .params(me, req.userId(), req.gameId(), req.reason(), req.note()).update();
        fairPlay.afterReport(req.userId());
    }
}
