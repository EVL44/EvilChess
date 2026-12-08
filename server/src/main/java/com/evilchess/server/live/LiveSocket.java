package com.evilchess.server.live;

import java.util.Map;
import java.util.UUID;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.server.ServerHttpRequest;
import org.springframework.http.server.ServerHttpResponse;
import org.springframework.http.server.ServletServerHttpRequest;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.oauth2.jwt.JwtException;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHandler;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.config.annotation.EnableWebSocket;
import org.springframework.web.socket.config.annotation.WebSocketConfigurer;
import org.springframework.web.socket.config.annotation.WebSocketHandlerRegistry;
import org.springframework.web.socket.handler.ConcurrentWebSocketSessionDecorator;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import org.springframework.web.socket.server.HandshakeInterceptor;
import tools.jackson.databind.json.JsonMapper;

/**
 * The live-game WebSocket at {@code /api/v1/ws?token=<access token>}: a
 * small JSON protocol (see ADR 0005). Browsers cannot set headers on a
 * WebSocket, so the access token travels as a query parameter.
 */
@Configuration
@EnableWebSocket
public class LiveSocket extends TextWebSocketHandler implements WebSocketConfigurer {

    private static final String USER = "userId";
    private static final String CONN = "conn";

    private final GameHub hub;
    private final Matchmaker matchmaker;
    private final JwtDecoder jwt;
    private final JsonMapper json;

    public LiveSocket(GameHub hub, Matchmaker matchmaker, JwtDecoder jwt, JsonMapper json) {
        this.hub = hub;
        this.matchmaker = matchmaker;
        this.jwt = jwt;
        this.json = json;
    }

    @Override
    public void registerWebSocketHandlers(WebSocketHandlerRegistry registry) {
        registry.addHandler(this, "/api/v1/ws")
                .addInterceptors(new TokenHandshake())
                .setAllowedOriginPatterns("*");
    }

    /** Accepts the upgrade only with a valid access token. */
    private final class TokenHandshake implements HandshakeInterceptor {
        @Override
        public boolean beforeHandshake(ServerHttpRequest request, ServerHttpResponse response,
                WebSocketHandler handler, Map<String, Object> attributes) {
            if (!(request instanceof ServletServerHttpRequest servlet)) return false;
            String token = servlet.getServletRequest().getParameter("token");
            if (token == null) return false;
            try {
                attributes.put(USER, UUID.fromString(jwt.decode(token).getSubject()));
                return true;
            } catch (JwtException | IllegalArgumentException e) {
                return false;
            }
        }

        @Override
        public void afterHandshake(ServerHttpRequest request, ServerHttpResponse response,
                WebSocketHandler handler, Exception exception) {}
    }

    @Override
    public void afterConnectionEstablished(WebSocketSession session) {
        session.setTextMessageSizeLimit(4096);
        WebSocketSession safe = new ConcurrentWebSocketSessionDecorator(session, 5_000, 256 * 1024);
        GameHub.Conn conn = new GameHub.Conn(safe, (UUID) session.getAttributes().get(USER));
        session.getAttributes().put(CONN, conn);
        hub.connected(conn);
    }

    @Override
    @SuppressWarnings("unchecked")
    protected void handleTextMessage(WebSocketSession session, TextMessage message) {
        GameHub.Conn conn = (GameHub.Conn) session.getAttributes().get(CONN);
        Map<String, Object> msg;
        try {
            msg = json.readValue(message.getPayload(), Map.class);
        } catch (RuntimeException e) {
            hub.send(conn, Map.of("t", "error", "code", "bad_json"));
            return;
        }
        try {
            switch (String.valueOf(msg.get("t"))) {
                case "seek" -> matchmaker.seek(conn.userId, String.valueOf(msg.get("tc")),
                        Boolean.TRUE.equals(msg.get("rated")));
                case "cancelSeek" -> matchmaker.cancel(conn.userId);
                default -> hub.onMessage(conn, msg);
            }
        } catch (com.evilchess.server.common.ApiException e) {
            hub.send(conn, Map.of("t", "error", "code", e.code(), "message", e.getMessage()));
        }
    }

    @Override
    public void afterConnectionClosed(WebSocketSession session, CloseStatus status) {
        GameHub.Conn conn = (GameHub.Conn) session.getAttributes().get(CONN);
        if (conn == null) return;
        hub.disconnected(conn);
        if (!hub.isOnline(conn.userId)) matchmaker.cancel(conn.userId);
    }
}
