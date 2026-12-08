# ADR 0005 — Live play: JSON over plain WebSockets, games in memory

- Status: proposed (2026-12-08) — needs product-owner confirmation

## Context
The brief suggests "STOMP/WebSocket" for live games, presence and matchmaking.

## Decision
- One WebSocket per client at `/api/v1/ws?token=<access token>` carrying small JSON
  messages (`{"t": "move", "gameId": …, "uci": "e2e4", "ply": 0}`), not STOMP.
  A game is a one-to-one room plus a few spectators; STOMP's broker, destinations and
  subscription bookkeeping add moving parts without buying anything here, and make
  reconnecting harder to reason about.
- Browsers can't set headers on a WebSocket, so the access token is a query parameter
  (checked during the handshake; the connection lives at most as long as the server keeps it).
- The server is authoritative: every move is checked with chesslib, both clocks run on the
  server, and every change is broadcast as a full game snapshot (a few hundred bytes), so a
  client that missed messages is corrected by the next one. Moves carry the ply number they
  were made at, so a move re-sent after a reconnect is ignored instead of played twice.
- Lag: the server pings every 5 s and keeps a smoothed round-trip time per connection; up to
  half of it (max 400 ms) is not charged to the mover's clock.
- Running games live in memory on one server instance; the move list is saved when a game
  ends. Matchmaking seeks wait in Redis.

## Messages
Client → server: `seek`, `cancelSeek`, `join`, `move`, `resign`, `abort`,
`draw` (offer/accept/decline), `rematch` (offer/decline), `chat`, `pong`.
Server → client: `hello`, `seeking`, `seekCanceled`, `gameStart`, `state`, `chat`,
`challenge`, `error`, `ping`.

## Consequences
- More than one server instance needs sticky routing by game id (or moving game state to
  Redis). Out of scope until there is real traffic.
- A server restart ends running games (they are marked aborted on start-up).
- Switching to STOMP later would only change the transport layer (`LiveSocket`), not the
  game logic (`LiveGame`, `GameHub`).
