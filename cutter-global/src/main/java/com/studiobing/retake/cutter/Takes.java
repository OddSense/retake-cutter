package com.studiobing.retake.cutter;

import com.google.gson.Gson;
import com.google.gson.JsonParseException;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.Comparator;
import java.util.List;
import java.util.function.Predicate;

/** Everything the mod noted while playing. */
final class Takes {
    final List<Moment> moments = new ArrayList<>();
    final List<Menu> menus = new ArrayList<>();

    /** One line of the mod's notes. What it doesn't have stays null. */
    private static final class Line {
        String what, save;
        Integer number;
        Long wall, nanos, shown, pressed, resumed;
        Boolean open;
    }

    /** @param folders the folders the mod writes its notes to, one for each game */
    static Takes load(Collection<Path> folders) {
        Takes all = new Takes();
        for (Path folder : folders) {
            try (DirectoryStream<Path> files = Files.newDirectoryStream(folder, "*.jsonl")) {
                for (Path file : files) all.read(file);
            } catch (IOException e) {
                // One folder that can't be read shouldn't hide the others.
            }
        }
        all.moments.sort(Comparator.comparingDouble(Moment::time));
        all.menus.sort(Comparator.comparingDouble(Menu::from));
        // The game was closed with the menu open. Whatever is noted next comes from another time playing.
        for (int n = 0; n < all.menus.size(); n++) {
            double from = all.menus.get(n).from(), to = all.menus.get(n).to();
            if (to != Double.POSITIVE_INFINITY) continue;
            for (Moment moment : all.moments) if (moment.time() > from) to = Math.min(to, moment.time());
            if (n + 1 < all.menus.size()) to = Math.min(to, all.menus.get(n + 1).from());
            all.menus.set(n, new Menu(from, to));
        }
        return all;
    }

    /**
     * The steady clock places the moments, and the wall clock only says where that clock started. The steady one may stand
     * still while the computer sleeps, so its start is looked up again whenever the two drift apart.
     */
    private void read(Path file) {
        List<Line> lines = new ArrayList<>();
        try {
            Gson gson = new Gson();
            // Not readAllLines: the game may be halfway through writing the last one, which mustn't lose all the others.
            for (String text : new String(Files.readAllBytes(file), StandardCharsets.UTF_8).split("\n")) {
                try {
                    Line line = gson.fromJson(text, Line.class);
                    if (line != null && line.what != null && line.wall != null && line.nanos != null) lines.add(line);
                } catch (JsonParseException e) {
                    // Half a line, from when the game crashed.
                }
            }
        } catch (IOException e) {
            return;
        }
        lines.sort(Comparator.comparingLong(line -> line.nanos));
        double start = Double.NaN, opened = Double.NaN;
        for (Line line : lines) {
            double steady = line.nanos / 1e9, here = line.wall / 1e6 - steady;
            if (Double.isNaN(start) || Math.abs(here - start) > 0.25) start = here;
            double time = steady + start;
            if (line.what.equals("menu")) {
                if (Boolean.TRUE.equals(line.open)) {
                    if (Double.isNaN(opened)) opened = time;
                } else if (!Double.isNaN(opened)) {
                    menus.add(new Menu(opened, time));
                    opened = Double.NaN;
                }
            }
            boolean rewind = line.what.equals("rewind");
            if (!rewind && !line.what.equals("save") || line.save == null || line.number == null) continue;
            moments.add(new Moment(rewind, line.save, line.number, time, (line.shown == null ? line.nanos : line.shown) / 1e9 + start,
                    (line.pressed == null ? line.nanos : line.pressed) / 1e9 + start, line.resumed == null ? Double.POSITIVE_INFINITY : line.resumed / 1e9 + start));
        }
        if (!Double.isNaN(opened)) menus.add(new Menu(opened, Double.POSITIVE_INFINITY));
    }

    /**
     * Follows the final run backward from the end of the recording. What's on screen at the end came after the last rewind;
     * before that came whatever led up to the save it went to; and so on. Everything else was thrown away in the game too.
     * Times count from the start of the recording.
     */
    static List<Piece> cleanRun(List<Moment> moments, double length) {
        List<Moment> inside = moments.stream().filter(m -> m.time() >= 0 && m.time() <= length).toList();
        List<Piece> pieces = new ArrayList<>();
        Moment end = null;
        while (true) {
            double limit = end == null ? Double.POSITIVE_INFINITY : end.time();
            Moment rewind = last(inside, m -> m.isRewind() && m.time() < limit);
            pieces.add(new Piece(rewind, end));
            if (rewind == null) break;
            end = last(inside, m -> m.isSaveOf(rewind));
            // A save from before the recording: the run can't go back any further.
            if (end == null) break;
        }
        return pieces.reversed();
    }

    static Moment last(List<Moment> all, Predicate<Moment> which) {
        for (int n = all.size() - 1; n >= 0; n--) if (which.test(all.get(n))) return all.get(n);
        return null;
    }
}
