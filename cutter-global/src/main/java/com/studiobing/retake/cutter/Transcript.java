package com.studiobing.retake.cutter;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/**
 * The new video in words: which part of the recording every clip is, and what was sped up. The Mac app writes exactly the
 * same.
 */
final class Transcript {
    /** Next to the video, and never over a file that's already there. */
    static Path save(Cutter.Result result) throws IOException {
        String full = name(result.file()), name = full.lastIndexOf('.') > 0 ? full.substring(0, full.lastIndexOf('.')) : full;
        Path file = result.file().resolveSibling(name + " Transcript.txt");
        for (int n = 2; Files.exists(file); n++) file = result.file().resolveSibling(name + " Transcript " + n + ".txt");
        // Older versions of Notepad only know the line breaks of their own system.
        Files.writeString(file, of(result).replace("\n", System.lineSeparator()), StandardOpenOption.CREATE_NEW);
        return file;
    }

    private static String name(Path file) {
        return file.getFileName().toString();
    }

    /** @param at in the new video, until {@code until}. {@code from} and {@code to} are in the recording */
    private record Stretch(double at, double until, double from, double to, double speed, String cut) {
    }

    private record Clip(Stretch whole, List<Stretch> fast) {
    }

    static String of(Cutter.Result result) {
        List<Clip> clips = new ArrayList<>();
        int cuts = 0, fast = 0;
        for (int n = 0; n < result.parts().size(); n++) {
            Keep keep = result.parts().get(n).keep();
            double at = result.parts().get(n).at(), until = n + 1 < result.parts().size() ? result.parts().get(n + 1).at() : result.length();
            // Where only the speed changes, the clip goes on.
            if (clips.isEmpty() || keep.seam != null) {
                String cut = keep.seam == null ? "" : "Cut " + ++cuts + ": " + (keep.seam.looksClean() ? "Clean" : "Worth a look");
                clips.add(new Clip(new Stretch(at, until, keep.from, keep.to, 1, cut), new ArrayList<>()));
            } else {
                Clip last = clips.removeLast();
                clips.add(new Clip(new Stretch(last.whole.at, until, last.whole.from, keep.to, 1, last.whole.cut), last.fast));
            }
            if (keep.speed == 1) continue;
            clips.getLast().fast.add(new Stretch(at, until, keep.from, keep.to, keep.speed, ""));
            fast++;
        }

        List<String[]> rows = new ArrayList<>();
        rows.add(new String[]{"", "Video", "Recording", ""});
        for (int n = 0; n < clips.size(); n++) {
            rows.add(row("Clip " + (n + 1), clips.get(n).whole));
            for (Stretch part : clips.get(n).fast) rows.add(row("  Sped up " + times(part.speed), part));
        }
        StringBuilder text = new StringBuilder("Retake Cutter Transcript\n\n");
        text.append("Video      ").append(name(result.file())).append('\n');
        text.append("Recording  ").append(name(result.recording())).append('\n');
        text.append("Length     ").append(clock(result.length())).append(" kept from ").append(clock(result.recorded())).append('\n');
        text.append("Clips      ").append(clips.size()).append('\n');
        text.append("Sped Up    ").append(fast == 0 ? "None" : fast == 1 ? "1 section" : fast + " sections").append("\n\n");
        if (result.startsLate()) text.append("Starts partway in, at a save from before the recording\n\n");
        int[] widths = new int[3];
        for (String[] row : rows) for (int i = 0; i < 3; i++) widths[i] = Math.max(widths[i], row[i].length() + 3);
        for (String[] row : rows) {
            StringBuilder line = new StringBuilder();
            for (int i = 0; i < 3; i++) line.append(row[i]).repeat(' ', widths[i] - row[i].length());
            text.append(line.append(row[3]).toString().stripTrailing()).append('\n');
        }
        return text.toString();
    }

    private static String[] row(String name, Stretch part) {
        return new String[]{name, clock(part.at) + " to " + clock(part.until), clock(part.from) + " to " + clock(part.to), part.cut};
    }

    /** How many times faster it plays than it was recorded, like 2x or 6.67x. */
    static String times(double speed) {
        long n = hundredths(1 / speed), rest = n % 100;
        return n / 100 + (rest == 0 ? "" : rest % 10 == 0 ? "." + rest / 10 : String.format(Locale.ROOT, ".%02d", rest)) + "x";
    }

    static String clock(double time) {
        long n = hundredths(Math.max(time, 0)), s = n / 100;
        return (s >= 3600 ? String.format(Locale.ROOT, "%d:%02d", s / 3600, s / 60 % 60) : String.valueOf(s / 60)) + String.format(Locale.ROOT, ":%02d.%02d", s % 60, n % 100);
    }

    /** A bit more than half counts as half, or the tiniest rounding error would make the two versions differ. */
    private static long hundredths(double value) {
        return (long) Math.floor(value * 100 + 0.500001);
    }

    private Transcript() {
    }
}
