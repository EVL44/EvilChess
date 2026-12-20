package com.evilchess.server.live;

import com.evilchess.server.common.ApiException;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** A clock setting such as {@code 3+2} (minutes + seconds per move). */
public record TimeControl(int initialMs, int incrementMs) {

    private static final Pattern FORMAT = Pattern.compile("^(\\d{1,3}(?:\\.\\d)?)\\+(\\d{1,2})$");

    /** The time controls offered for quick pairing. */
    public static final List<String> POOLS =
            List.of("1+0", "2+1", "3+0", "3+2", "5+0", "5+3", "10+0", "10+5", "15+10", "30+0", "30+20");

    /** Parses {@code minutes+incrementSeconds}, e.g. {@code 3+2} or {@code 0.5+0}. */
    public static TimeControl parse(String text) {
        Matcher m = FORMAT.matcher(text == null ? "" : text.trim());
        if (!m.matches()) throw ApiException.badRequest("invalid_time_control", "Use minutes+seconds, e.g. 3+2");
        double minutes = Double.parseDouble(m.group(1));
        int inc = Integer.parseInt(m.group(2));
        if (minutes < 0.5 || minutes > 180 || inc > 60) {
            throw ApiException.badRequest("invalid_time_control", "Time control out of range");
        }
        return new TimeControl((int) Math.round(minutes * 60_000), inc * 1000);
    }

    /** Lichess categories, by estimated game length (base + 40 × increment). */
    public Perf perf() {
        double estimate = initialMs / 1000.0 + 40 * incrementMs / 1000.0;
        if (estimate < 180) return Perf.BULLET;
        if (estimate < 480) return Perf.BLITZ;
        if (estimate < 1500) return Perf.RAPID;
        return Perf.CLASSICAL;
    }

    /** Back to {@code 3+2} form. */
    public String label() {
        double minutes = initialMs / 60_000.0;
        String m = minutes == Math.floor(minutes) ? String.valueOf((int) minutes) : String.valueOf(minutes);
        return m + "+" + incrementMs / 1000;
    }
}
