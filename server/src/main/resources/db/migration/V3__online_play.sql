-- Phase 5: online play.

-- One Glicko-2 rating per user per speed (bullet, blitz, rapid, classical).
CREATE TABLE user_ratings (
    user_id  UUID             NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    perf     VARCHAR(12)      NOT NULL,
    rating   DOUBLE PRECISION NOT NULL DEFAULT 1500,
    rd       DOUBLE PRECISION NOT NULL DEFAULT 350,
    vol      DOUBLE PRECISION NOT NULL DEFAULT 0.06,
    games    INT              NOT NULL DEFAULT 0,
    PRIMARY KEY (user_id, perf)
);

-- Finished (and running) online games. Moves are UCI, space-separated.
CREATE TABLE online_games (
    id                 VARCHAR(12)  PRIMARY KEY,
    white_id           UUID         NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    black_id           UUID         NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    white_name         VARCHAR(40)  NOT NULL,
    black_name         VARCHAR(40)  NOT NULL,
    white_rating       INT          NOT NULL,
    black_rating       INT          NOT NULL,
    initial_ms         INT          NOT NULL,
    increment_ms       INT          NOT NULL,
    perf               VARCHAR(12)  NOT NULL,
    rated              BOOLEAN      NOT NULL,
    moves              TEXT         NOT NULL DEFAULT '',
    status             VARCHAR(12)  NOT NULL,
    result             VARCHAR(7),
    termination        VARCHAR(24),
    white_rating_diff  INT,
    black_rating_diff  INT,
    created_at         TIMESTAMPTZ  NOT NULL DEFAULT now(),
    ended_at           TIMESTAMPTZ
);
CREATE INDEX online_games_white ON online_games (white_id, created_at DESC);
CREATE INDEX online_games_black ON online_games (black_id, created_at DESC);

-- Open challenges ("play me" links, or a challenge sent to one friend).
CREATE TABLE challenges (
    id             VARCHAR(12) PRIMARY KEY,
    challenger_id  UUID        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    dest_user_id   UUID        REFERENCES users (id) ON DELETE CASCADE,
    initial_ms     INT         NOT NULL,
    increment_ms   INT         NOT NULL,
    color          VARCHAR(6)  NOT NULL,
    rated          BOOLEAN     NOT NULL,
    status         VARCHAR(10) NOT NULL DEFAULT 'open',
    game_id        VARCHAR(12),
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- One-way "friends" (follows), like Lichess.
CREATE TABLE follows (
    user_id     UUID        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    friend_id   UUID        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (user_id, friend_id)
);

CREATE TABLE reports (
    id           BIGSERIAL   PRIMARY KEY,
    reporter_id  UUID        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    reported_id  UUID        NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    game_id      VARCHAR(12),
    reason       VARCHAR(20) NOT NULL,
    note         VARCHAR(500),
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX reports_reported ON reports (reported_id, created_at DESC);

-- Accounts flagged for a human to review. Nothing here bans anyone.
CREATE TABLE fairplay_flags (
    user_id     UUID         NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    kind        VARCHAR(20)  NOT NULL,
    detail      TEXT         NOT NULL,
    updated_at  TIMESTAMPTZ  NOT NULL DEFAULT now(),
    reviewed    BOOLEAN      NOT NULL DEFAULT FALSE,
    PRIMARY KEY (user_id, kind)
);
