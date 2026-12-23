package com.studiobing.retake.cutter;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.attribute.BasicFileAttributes;
import java.time.DateTimeException;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Works out when a recording may have started. */
final class Dates {
    /**
     * Recorders name files like "2026-12-22 16-15-38.mkv", "Minecraft 2026.12.22 - 16.15.38.02.DVR.mp4",
     * "Screencast_20261222_161538.webm" or "Screen Recording 2026-12-22 at 4.15.38 PM.mov".
     */
    private static final Pattern YEAR_FIRST = Pattern.compile(
            "(?<!\\d)(20\\d\\d)[-._]?(\\d\\d)[-._]?(\\d\\d)\\D{0,6}?(\\d{1,2})[.:\\-_]?(\\d\\d)[.:\\-_]?(\\d\\d)(?:\\s*([AaPp])[Mm](?![A-Za-z]))?");
    /** And some like "Screencast from 22-12-2026 16:15:38.webm". */
    private static final Pattern DAY_FIRST = Pattern.compile("(?<!\\d)(\\d\\d)[-._](\\d\\d)[-._](20\\d\\d)\\D{1,6}(\\d\\d)[.:\\-_](\\d\\d)[.:\\-_](\\d\\d)");

    /** In seconds, the most trusted first. */
    static List<Double> guesses(Recording recording) {
        List<Double> times = new ArrayList<>();
        for (String date : recording.dates) times.add(inside(date));
        times.add(inName(recording.path.getFileName().toString(), ZoneId.systemDefault()));
        try {
            BasicFileAttributes file = Files.readAttributes(recording.path, BasicFileAttributes.class);
            times.add(file.creationTime().toMillis() / 1000.0);
            times.add(file.lastModifiedTime().toMillis() / 1000.0);
        } catch (IOException e) {
            // Then the others have to do.
        }
        List<Double> starts = new ArrayList<>();
        for (double time : times) {
            if (!(time > 1_600_000_000)) continue;
            // Some programs write down when they started, others when they finished.
            for (double start : new double[]{time, time - recording.end}) {
                if (starts.stream().noneMatch(other -> Math.abs(other - start) < 1.5)) starts.add(start);
            }
        }
        return starts;
    }

    /** A date written inside the file, or NaN if it can't be told. */
    private static double inside(String text) {
        try {
            return seconds(Instant.parse(text));
        } catch (DateTimeException e) {
            try {
                return seconds(OffsetDateTime.parse(text, DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss[.SSS][XXX][XX][X]")).toInstant());
            } catch (DateTimeException f) {
                return Double.NaN;
            }
        }
    }

    private static double seconds(Instant time) {
        return time.getEpochSecond() + time.getNano() / 1e9;
    }

    static double inName(String name, ZoneId zone) {
        String clean = name.replace('\u202F', ' ');
        Matcher found = YEAR_FIRST.matcher(clean);
        int[] order = {1, 2, 3};
        if (!found.find()) {
            found = DAY_FIRST.matcher(clean);
            if (!found.find()) return Double.NaN;
            order = new int[]{3, 2, 1};
        }
        int hour = Integer.parseInt(found.group(4));
        String half = order[0] == 1 ? found.group(7) : null;
        if (half != null) hour = hour % 12 + (half.equalsIgnoreCase("p") ? 12 : 0);
        try {
            return seconds(LocalDateTime.of(Integer.parseInt(found.group(order[0])), Integer.parseInt(found.group(order[1])), Integer.parseInt(found.group(order[2])),
                    hour, Integer.parseInt(found.group(5)), Integer.parseInt(found.group(6))).atZone(zone).toInstant());
        } catch (DateTimeException e) {
            return Double.NaN;
        }
    }

    private Dates() {
    }
}
