package com.studiobing.retake.cutter;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.List;
import java.util.Locale;

/** The new video in words: where every cut is, and what was sped up. The Mac app writes exactly the same. */
final class Transcript {
    /** Next to the video, and never over a file that's already there. */
    static Path save(Cutter.Result result) throws IOException {
        String full = result.file().getFileName().toString(), name = full.lastIndexOf('.') > 0 ? full.substring(0, full.lastIndexOf('.')) : full;
        Path file = result.file().resolveSibling(name + " Transcript.txt");
        for (int n = 2; Files.exists(file); n++) file = result.file().resolveSibling(name + " Transcript " + n + ".txt");
        // Older versions of Notepad only know the line breaks of their own system.
        Files.writeString(file, of(result).replace("\n", System.lineSeparator()), StandardOpenOption.CREATE_NEW);
        return file;
    }

    /** All times are in the new video. What's sped up goes under the cut it comes after. */
    static String of(Cutter.Result result) {
        StringBuilder text = new StringBuilder();
        List<Cutter.Placed> parts = result.parts();
        int cuts = 0;
        double from = -1;
        for (int n = 0; n < parts.size(); n++) {
            Cutter.Placed part = parts.get(n), next = n + 1 < parts.size() ? parts.get(n + 1) : null;
            if (part.keep().seam != null) text.append("Cut ").append(++cuts).append(" - ").append(clock(part.at())).append('\n');
            if (part.keep().speed == 1) continue;
            if (from < 0) from = part.at();
            // Only how fast it is changes there, so it's still the same section.
            if (next != null && next.keep().seam == null && next.keep().speed != 1) continue;
            text.append(cuts == 0 ? "" : "     ").append("Sped-up - ").append(clock(from)).append(" - ").append(clock(next == null ? result.length() : next.at())).append('\n');
            from = -1;
        }
        return text.isEmpty() ? "No cuts\n" : text.toString();
    }

    /** The time a video player shows there. A picture exactly on a second can be stored as a hair less. */
    private static String clock(double time) {
        long s = (long) (Math.max(time, 0) + 0.002);
        return s >= 3600 ? String.format(Locale.ROOT, "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String.format(Locale.ROOT, "%d:%02d", s / 60, s % 60);
    }

    private Transcript() {
    }
}
