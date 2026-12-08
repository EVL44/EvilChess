# evilchess

Free chess analysis, training and play. Everything that other sites charge for — full game
review, personal reports, unlimited puzzles — is free here. An optional **Pro** tier adds
extras on top.

| Folder | What | Licence |
|---|---|---|
| [`app/`](app) | Flutter client (Android, iOS, web, Windows, macOS, Linux) | GPL-3.0-or-later |
| [`server/`](server) | Spring Boot 4.1 / Java 21 backend | Proprietary |
| [`infra/`](infra) | Docker Compose: Postgres 17, Redis 7, server | — |
| [`docs/`](docs) | Architecture decision records | — |

Why the split licence: see [docs/adr/0001-licensing.md](docs/adr/0001-licensing.md).

## Status

| Phase | Scope | State |
|---|---|---|
| 0 | Monorepo, CI, design system, EN/FR/AR + RTL, app shell | ✅ done |
| 1 | Offline analysis MVP (PGN + Lichess/Chess.com import, Stockfish, review screen) | ✅ done |
| 2 | Reports + puzzles from my mistakes | ✅ done |
| 3 | Bots: 8 personalities, hints, takebacks, rematch, post-game review | ✅ done |
| 4 | Accounts, sync, server-side imports, rated puzzles, Puzzle Rush, daily puzzle | ✅ done (Google/Apple need keys) |
| 5 | Online play: pairing, clocks, premoves, challenges, friends, chat, spectating, ratings | ✅ done |
| 6 | Pro | next |

## Prerequisites

| Tool | Version | Needed for |
|---|---|---|
| Flutter | 3.50 stable (Dart 3.14) | the app |
| JDK | 21 | server, Android builds |
| Docker Desktop | any recent | Postgres/Redis, server integration tests |
| Android SDK | API 36 | Android builds |
| Visual Studio 2022 + "Desktop development with C++" | — | Windows desktop builds |
| Xcode (macOS only) | latest | iOS / macOS builds |

### Windows notes
- **Developer Mode** must be on (Settings → System → For developers). Flutter plugins need
  symlinks.
- The Android SDK path must not contain spaces. If yours is under a user folder with spaces,
  create a junction and point Flutter at it:
  ```
  mklink /J C:\Android\Sdk "%LOCALAPPDATA%\Android\Sdk"
  flutter config --android-sdk C:\Android\Sdk
  ```
- If Gradle fails with `Unable to establish loopback connection`, your `%TEMP%` path is too
  long or unusual for Java's Unix-domain sockets. Use a short temp dir for that shell:
  `set TEMP=C:\tmp` and `set TMP=C:\tmp`.

## Run the app

```
cd app
flutter pub get
flutter run -d chrome --wasm # web (WebAssembly only — see below)
flutter run -d windows       # Windows desktop
flutter run                  # connected Android/iOS device or emulator
```

**Web is WebAssembly-only.** The chess core (dartchess) uses 64-bit integer bitboards that
can't compile to plain JavaScript. Always pass `--wasm` (`flutter build web --release --wasm`).
Flutter still emits a JavaScript fallback for browsers without WasmGC; that fallback only shows
an "update your browser" page (`lib/bootstrap/bootstrap_js_fallback.dart`). Supported: Chrome/Edge
119+, Firefox 120+, Safari 18.2+.

Localizations are generated from `app/lib/l10n/*.arb` on `pub get` / build
(`flutter gen-l10n` to regenerate manually).

### The chess engine (Stockfish 19, GPL-3.0)

| Platform | Engine | Setup |
|---|---|---|
| Android, iOS | compiled into the app (`multistockfish`) | none |
| Web | WebAssembly build in `app/web/engine/` (stockfish.js lite, single-threaded) | none |
| Windows, Linux | official binary, bundled next to the executable | run `bash tool/fetch_stockfish.sh` once before building |
| macOS | official binary | not bundled yet: `brew install stockfish` (found on PATH) |

All of them sit behind one interface (`lib/core/engine/`): a `UciTransport` per platform and a
shared `UciEngine`. Analysis results are cached per position in the local database.

### Bots

Eight bots from ~400 to ~2700 (`lib/features/bots/domain/bot.dart`). They all use Stockfish:
lower search depth, sampling among the top moves with a "temperature", an occasional random
move for the weakest, opening-book moves for variety, and a style bonus. Why not Maia yet:
[docs/adr/0004-bots-stockfish-sampling.md](docs/adr/0004-bots-stockfish-sampling.md).
Finished bot games are saved to your library with your colour set, so they count in your
report and their mistakes become puzzles.

### Accounts and sync

- Email + password today; the server already verifies Google and Apple ID tokens once their
  client IDs are configured, and the app's buttons are in place for when the platform SDKs
  are set up.
- Access tokens last 15 minutes; refresh tokens 60 days, rotated on every use (reusing an old
  one ends every session — theft protection). Tokens are kept in the platform keychain.
- Sync is last-write-wins per item (games with their analysis, deletions, mistake-puzzle
  progress, settings). The first sync after signing in uploads everything the guest had.
- Signed in, Lichess / Chess.com imports run on the server and reach every device by sync.

### How reports know which player you are

Reports and "From my mistakes" puzzles only use **your** moves. A game counts once the app knows
your colour: either the game came from a linked Lichess / Chess.com account, or you chose
*I played White / Black* in the game's review menu.

### Online play

Needs an account and the backend running.

- **Quick pairing** — pick a time control (1+0 up to 30+20) on the Play tab, rated or casual.
  The server pairs you with someone close in rating; the allowed gap widens the longer you wait.
- **Challenge a friend** — makes a link (and QR code) to send; the game starts when they open it.
  Or paste a link someone sent you into the Play tab. Friends you've added show who's online,
  and you can challenge them directly — they get a pop-up.
- **During a game** — clocks are kept by the server (your lag is compensated up to 0.4 s),
  premoves (move while the opponent thinks), draw offers, resign, abort in the first move,
  chat (mutable), report a player. If your connection drops, the app reconnects and rejoins;
  an opponent who leaves for 60 s loses.
- **After** — rating change (Glicko-2, one rating per speed: bullet/blitz/rapid/classical, shown
  on Profile), rematch, and the game is in your library ready for review. It syncs to your
  other devices too.
- **Watch** — live games and friends' games can be watched from the Play tab.

The protocol (JSON over a WebSocket at `/api/v1/ws`) is described in
[docs/adr/0005-live-play-protocol.md](docs/adr/0005-live-play-protocol.md). Challenge links point
at `https://evilchess.app` unless you build with `--dart-define=EVILCHESS_WEB_URL=...`.

To try it alone: run the backend, then open the app twice (e.g. Windows + web, or two browser
windows), sign in with two accounts, and pick the same time control in both.

### Database upgrades

The local database is versioned (`schemaVersion` in `lib/core/db/app_database.dart`). When the
analysis rules change, bump `kAnalysisVersion` in `game_repository.dart`: stored analyses are
re-derived from the saved engine results the next time the report or puzzles open — no
re-analysis needed.

### Code generation

The Drift database code (`lib/core/db/app_database.g.dart`) is committed. After changing
tables run `dart run build_runner build --delete-conflicting-outputs`.
The opening book (`assets/openings/book.tsv`) is built from Lichess's CC0 tables with
`dart run tool/build_opening_book.dart <folder with a.tsv … e.tsv>`.

### App checks (same as CI)

```
cd app
dart format --output=none --set-exit-if-changed lib test
flutter analyze --fatal-infos --fatal-warnings
flutter test
```

## Run the backend (needed for accounts, sync, online puzzles and online play)

Everything in Phases 0–3 works without a server. Accounts, sync, rated puzzles, Puzzle Rush,
the daily puzzle and playing people online need it.

```
docker compose -f infra/docker-compose.yml up -d --build
```

> **Windows + an installed PostgreSQL:** if PostgreSQL is already running on port 5432, start
> the Docker one on another port (`$env:EVILCHESS_DB_PORT = "5433"` before `docker compose`),
> and when running the server with Gradle set `DB_URL=jdbc:postgresql://localhost:5433/evilchess`.

### Load the Lichess puzzle database (once, ~270 MB)

Download `lichess_db_puzzle.csv.zst` from https://database.lichess.org/#puzzles (CC0) into a
`data/` folder at the repository root (it is git-ignored), then start the server once with:

```
$env:EVILCHESS_PUZZLES_IMPORT = "/data/lichess_db_puzzle.csv.zst"   # Docker
docker compose -f infra/docker-compose.yml up -d server
```

(with Gradle: `--evilchess.puzzles.import=../data/lichess_db_puzzle.csv.zst`). Already
imported puzzles are skipped, so re-running with a newer export only adds the new ones.

### Server settings

| Variable | Default | What |
|---|---|---|
| `EVILCHESS_JWT_SECRET` | a dev-only value | Signing key for access tokens. **Set a long random value anywhere real.** |
| `EVILCHESS_GOOGLE_CLIENT_IDS` | empty (off) | Google OAuth client IDs, comma-separated |
| `EVILCHESS_APPLE_CLIENT_IDS` | empty (off) | Apple Services/Bundle IDs, comma-separated |
| `DB_URL`, `DB_USER`, `DB_PASSWORD` | local Docker | PostgreSQL |
| `REDIS_HOST`, `REDIS_PORT` | local Docker | Redis (matchmaking queue) |
| `EVILCHESS_LIVE_FIRST_MOVE_MS` | 30000 | Time to play the first move before the game is aborted |
| `EVILCHESS_LIVE_DISCONNECT_MS` | 60000 | How long a player may be gone before they lose |

### Point the app at a server

The app uses `http://localhost:8080` (the Android emulator: `http://10.0.2.2:8080`). For
anything else build with `--dart-define=API_URL=https://your-server`.

## Run the backend (details)

```
docker compose -f infra/docker-compose.yml up -d --build   # db + redis + server on :8080
```

or run only the dependencies and start the server from your IDE / Gradle:

```
docker compose -f infra/docker-compose.yml up -d db redis
cd server
./gradlew bootRun
```

Useful URLs: `http://localhost:8080/api/v1/meta`, `http://localhost:8080/actuator/health`,
OpenAPI UI at `http://localhost:8080/api/docs/ui`.

### Server tests

```
cd server
./gradlew unitTest   # fast, no Docker
./gradlew test       # everything, including Testcontainers integration tests (needs Docker)
```

## CI

GitHub Actions (`.github/workflows`):
- **app.yml** — format check, analyzer (infos are fatal), tests; then builds web (Wasm), Android
  (debug APK), Windows, Linux, iOS (simulator) and macOS.
- **server.yml** — all Gradle tests including Testcontainers.

## Repository layout (app)

```
app/lib/
  app.dart, main.dart
  core/         theme, router, settings, shared widgets, db (Drift), engine (UCI + per-platform transports)
  features/     one folder per feature:
                games (PGN + Lichess/Chess.com import, library), analysis (win%, accuracy,
                classification, motifs, opening book, runner, batch), review (review screen),
                reports (personal report + weekly focus), puzzles (trainer from own mistakes),
                bots (personalities, move picker, game controller), play (Play tab),
                online (WebSocket client, live game screen, lobby, challenges, friends),
                home, analyze, puzzles, play, profile, settings, shell, design_system
  l10n/         ARB files (en, fr, ar) + generated localizations
```

Arabic mirrors the whole layout, **except** the chessboard, coordinates and algebraic
notation — wrap those in `ForceLtr`.

## Third-party credits
- Board & rules: [chessground](https://pub.dev/packages/chessground) and
  [dartchess](https://pub.dev/packages/dartchess) by lichess.org (GPL-3.0).
- Pieces: cburnett set (via chessground), CC BY-SA 3.0, by Colin M.L. Burnett.
- Fonts: Nunito and Cairo, SIL Open Font License 1.1.
- Engine: [Stockfish](https://stockfishchess.org) (GPL-3.0); web build from
  [stockfish.js](https://github.com/nmrugg/stockfish.js); mobile via
  [multistockfish](https://pub.dev/packages/multistockfish).
- Opening names: [lichess-org/chess-openings](https://github.com/lichess-org/chess-openings) (CC0).
