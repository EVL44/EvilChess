package com.evilchess.server.live;

import java.util.Locale;

/** Game speed; each has its own rating. */
public enum Perf {
    BULLET, BLITZ, RAPID, CLASSICAL;

    public String key() {
        return name().toLowerCase(Locale.ROOT);
    }
}
