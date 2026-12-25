package com.studiobing.retake.cutter;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.Collection;
import java.util.List;
import java.util.Locale;
import java.util.function.DoubleConsumer;

/** The whole job, start to finish. */
final class Cutter {
    enum Step { SEARCHING, MATCHING, WRITING }

    interface Progress {
        void show(Step step, double part);
    }

    /** @param time where it is in the new video, in seconds */
    record Cut(double time, Keep.Seam seam) {
    }

    /** @param at where it starts in the new video, in seconds */
    record Placed(Keep keep, double at) {
    }

    /**
     * @param startsLate the run goes back to a save from before the recording, so it starts partway in
     * @param parts      what really made it into the video
     * @param start      the shared clock's time at the recording's zero
     */
    record Result(Path recording, Path file, double length, double recorded, List<Cut> cuts, boolean startsLate, List<Keep> keeps, List<Placed> parts, double start) {
    }

    /** Thrown out of the middle of the work when the window gets closed. */
    private static final class Stopped extends RuntimeException {
        Stopped() {
            super(null, null, false, false);
        }
    }

    private final Collection<Path> folders;
    private final Path output;
    private final boolean planOnly;
    private volatile boolean stopped;

    /**
     * @param folders  where the mod's notes are
     * @param output   where to put the video, or null for next to the recording
     * @param planOnly only find the cuts, for testing
     */
    Cutter(Collection<Path> folders, Path output, boolean planOnly) {
        this.folders = folders;
        this.output = output;
        this.planOnly = planOnly;
    }

    void stop() {
        stopped = true;
    }

    /** Returns null if it was stopped. */
    Result run(Path file, Progress progress) throws CutterException, IOException {
        try {
            return work(file.toAbsolutePath(), progress);
        } catch (Stopped e) {
            return null;
        }
    }

    private Result work(Path file, Progress shown) throws CutterException, IOException {
        Progress progress = (step, part) -> {
            if (stopped) throw new Stopped();
            shown.show(step, part);
        };
        progress.show(Step.SEARCHING, 0);
        Takes notes = Takes.load(folders);
        // The video comes first: telling somebody about missing notes is no help if they picked the wrong file.
        Recording recording = new Recording(file);
        if (notes.moments.stream().noneMatch(Moment::isRewind) && notes.turns.isEmpty()) throw CutterException.noNotes();
        List<Piece> pieces;
        List<Keep> keeps;
        double start;
        try (Looker looker = new Looker(recording)) {
            Finder finder = new Finder(recording, looker);
            start = finder.findStart(notes.moments, notes.turns, part(progress, Step.SEARCHING, 0, 1));
            double back = -start;
            finder.pace = notes.pace.moved(back);
            pieces = Takes.cleanRun(notes.moments.stream().map(m -> m.moved(back)).toList(), recording.end);
            keeps = finder.exact(pieces, part(progress, Step.MATCHING, 0, 0.7));
            List<Moment> moments = notes.moments.stream().map(m -> m.moved(back)).toList();
            List<Menu> menus = notes.menus.stream().map(m -> m.moved(back)).toList();
            keeps = finder.withoutMenus(finder.withoutPauses(keeps, moments), menus, part(progress, Step.MATCHING, 0.7, 0.3));
            keeps = finder.placed(keeps, pieces, moments, menus);
        }

        progress.show(Step.WRITING, 0);
        Joiner joiner = new Joiner(recording, keeps);
        Path result = output != null ? output.toAbsolutePath() : freeName(file);
        if (!planOnly) {
            // Under another name until it's done, so a video next to the recording is always a finished one.
            Path draft = result.resolveSibling(result.getFileName() + ".part");
            try {
                joiner.write(draft, name(result).endsWith(".mov"), part(progress, Step.WRITING, 0, 1));
                if (output == null) {
                    result = freeName(file);
                    Files.move(draft, result);
                } else {
                    Files.move(draft, result, StandardCopyOption.REPLACE_EXISTING);
                }
            } finally {
                Files.deleteIfExists(draft);
            }
        }

        return new Result(file, result, joiner.length(), recording.end - recording.start, joiner.cuts(), pieces.getFirst().from() != null, keeps, joiner.placed(), start);
    }

    private static DoubleConsumer part(Progress progress, Step step, double from, double size) {
        return part -> progress.show(step, from + part * size);
    }

    private static String name(Path file) {
        return file.getFileName().toString().toLowerCase(Locale.ROOT);
    }

    /** Next to the recording, and never over a file that's already there. */
    static Path freeName(Path file) {
        String full = file.getFileName().toString(), type = name(file).endsWith(".mov") ? "mov" : "mp4";
        String name = full.lastIndexOf('.') > 0 ? full.substring(0, full.lastIndexOf('.')) : full;
        for (int n = 1; ; n++) {
            Path free = file.resolveSibling(name + " (clean" + (n == 1 ? "" : " " + n) + ")." + type);
            if (!Files.exists(free)) return free;
        }
    }
}
