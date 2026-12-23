package com.studiobing.retake.cutter;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.function.DoubleConsumer;
import java.util.stream.IntStream;

/** Matches the mod's notes with a recording. */
final class Finder {
    private static final double NEVER = Double.POSITIVE_INFINITY;

    private final Recording recording;
    private final Looker looker;
    private final double frame;

    Finder(Recording recording, Looker looker) {
        this.recording = recording;
        this.looker = looker;
        frame = recording.frame;
    }

    /** From one place in a list up to another, without the last. */
    private record Range(int from, int to) {
        boolean isEmpty() {
            return to <= from;
        }

        IntStream all() {
            return IntStream.range(from, to);
        }
    }

    // ================================================================ when did the recording start?

    private record Pair(Moment rewind, Moment save) {
    }

    private record Window(double from, double to) {
    }

    /**
     * The video file says roughly when it was made, but not to the frame. So this looks for the rewinds themselves: the
     * picture jumps at each one, and what comes up is a picture from earlier in the video, exactly as long before as the
     * notes say. Returns the shared clock's time at the video's zero.
     */
    double findStart(List<Moment> moments, DoubleConsumer progress) throws CutterException {
        double length = recording.end, slack = 4;
        for (double guess : Dates.guesses(recording)) {
            List<Moment> here = moments.stream().map(m -> m.moved(-guess)).toList();
            List<Moment> rewinds = here.stream().filter(m -> m.isRewind() && m.shown() > 0 && m.shown() < length).toList();
            if (rewinds.isEmpty()) continue;
            List<Window> windows = new ArrayList<>();
            List<Pair> pairs = new ArrayList<>();
            for (Moment rewind : spread(rewinds, 6)) {
                Moment save = Takes.last(here, m -> m.isSaveOf(rewind));
                if (save != null && save.time() <= 0) save = null;
                pairs.add(new Pair(rewind, save));
                windows.add(new Window(rewind.shown() - slack, rewind.time() + slack));
                if (save != null) windows.add(new Window(save.time() - slack, save.time() + slack));
            }
            List<Window> merged = merge(windows);
            List<Look> looks = new ArrayList<>();
            for (int n = 0; n < merged.size(); n++) {
                looks.addAll(looker.looks(merged.get(n).from, merged.get(n).to));
                progress.accept(0.5 * (n + 1) / merged.size());
            }
            double offset = bestOffset(pairs, looks, slack - 0.2);
            if (!Double.isNaN(offset)) return guess - offset;
        }
        // The file's dates are no help, for example after sending it to another computer. Look through all of it.
        List<Look> looks = looker.looks(recording.start, recording.end, Looker.COARSE, part -> progress.accept(0.5 + 0.5 * part));
        double start = searchEverything(moments, looks, frame, length);
        if (Double.isNaN(start)) throw CutterException.noRewinds();
        return start;
    }

    private static <T> List<T> spread(List<T> all, int count) {
        if (all.size() <= count) return all;
        List<T> some = new ArrayList<>();
        for (int i = 0; i < count; i++) some.add(all.get(i * (all.size() - 1) / (count - 1)));
        return some;
    }

    private static List<Window> merge(List<Window> windows) {
        windows.sort(Comparator.comparingDouble(Window::from));
        List<Window> merged = new ArrayList<>();
        for (Window window : windows) {
            Window last = merged.isEmpty() ? null : merged.getLast();
            if (last != null && window.from <= last.to + 0.5) merged.set(merged.size() - 1, new Window(last.from, Math.max(last.to, window.to)));
            else merged.add(window);
        }
        return merged;
    }

    /** How much each frame differs from the one before it. Frames from different windows aren't neighbors. */
    private static double[] jumps(List<Look> looks) {
        double[] jumps = new double[looks.size()];
        for (int i = 1; i < jumps.length; i++) if (!looks.get(i).first) jumps[i] = looks.get(i).difference(looks.get(i - 1));
        return jumps;
    }

    private double bestOffset(List<Pair> pairs, List<Look> looks, double within) {
        double[] jumps = jumps(looks);
        double best = 0, found = Double.NaN;
        for (Pair pair : pairs) {
            double shown = pair.rewind.shown();
            int[] biggest = IntStream.range(0, jumps.length).filter(i -> Math.abs(looks.get(i).time - shown) <= within && jumps[i] > 0.5).boxed()
                    .sorted((a, b) -> Double.compare(jumps[b], jumps[a])).limit(15).mapToInt(i -> i).toArray();
            for (int i : biggest) {
                double offset = looks.get(i).time - shown, score = score(offset, pairs, looks, jumps, frame, false);
                if (score > best) {
                    best = score;
                    found = offset;
                }
            }
        }
        return Double.isNaN(found) ? found : center(found, pairs, looks, jumps, frame);
    }

    /** With no dates at all: tries every rewind in the notes against the biggest jumps in the video. */
    static double searchEverything(List<Moment> moments, List<Look> looks, double frame, double length) {
        double[] jumps = jumps(looks);
        int[] biggest = IntStream.range(0, jumps.length).filter(i -> jumps[i] > 1).boxed()
                .sorted((a, b) -> Double.compare(jumps[b], jumps[a])).limit(150).mapToInt(i -> i).toArray();
        List<Moment> rewinds = moments.stream().filter(Moment::isRewind).toList();
        double best = 0, found = Double.NaN;
        for (Moment first : rewinds) {
            for (int i : biggest) {
                double start = first.shown() - looks.get(i).time;
                List<Moment> inside = new ArrayList<>();
                for (Moment rewind : rewinds) if (rewind.shown() >= start && rewind.shown() <= start + length) inside.add(rewind);
                if (inside.isEmpty()) continue;
                List<Pair> pairs = new ArrayList<>();
                for (Moment rewind : spread(inside, 12)) {
                    Moment save = Takes.last(moments, m -> m.isSaveOf(rewind));
                    pairs.add(new Pair(rewind.moved(-start), save != null && save.time() > start ? save.moved(-start) : null));
                }
                double score = score(0, pairs, looks, jumps, frame, true);
                if (score > best) {
                    best = score;
                    found = start - center(0, pairs, looks, jumps, frame);
                }
            }
        }
        return found;
    }

    /**
     * A rewind can happen anywhere between two frames, so a single one is up to a frame off. The middle of all of them is
     * closer.
     */
    private static double center(double offset, List<Pair> pairs, List<Look> looks, double[] jumps, double frame) {
        double[] found = pairs.stream().mapToDouble(pair -> {
            double shown = pair.rewind.shown();
            int jump = comesUp(looks, jumps, near(looks, shown + offset, frame * 2.6), shown + offset, frame);
            return jump < 0 || jumps[jump] <= 0.8 ? Double.NaN : looks.get(jump).time - shown;
        }).filter(d -> !Double.isNaN(d)).sorted().toArray();
        return found.length == 0 ? offset : (found[found.length / 2] + found[(found.length - 1) / 2]) / 2;
    }

    /** How well the notes fit with this offset, or 0 if they don't. */
    private static double score(double offset, List<Pair> pairs, List<Look> looks, double[] jumps, double frame, boolean strict) {
        double total = 0;
        int matched = 0, checked = 0, certain = 0, unseen = 0;
        for (Pair pair : pairs) {
            Moment rewind = pair.rewind;
            double shown = rewind.shown() + offset;
            int jump = comesUp(looks, jumps, near(looks, shown, frame * 2.6), shown, frame);
            if (jump < 0 || pair.save == null) continue;
            // In a fast scene the first new picture can be a frame past the saved one, so a few on each side get a chance.
            Range saved = near(looks, pair.save.time() + offset + frame * 1.5, frame * 5);
            Range fresh = new Range(jump, Math.max(jump + 1, Look.after(looks, looks.get(jump).time + frame * 3.5)));
            if (saved.isEmpty()) continue;
            double closest = saved.all().mapToDouble(i -> fresh.all().mapToDouble(j -> looks.get(i).difference(looks.get(j))).min().orElse(NEVER)).min().orElse(NEVER);
            checked++;
            // The new picture has to be much closer to the saved moment than to the frame it replaced. And around it, the
            // game stands still: on the old picture while rewinding, and on the new one while the key is held. Without
            // that, anything sudden that happens the same way in both takes would fit too.
            double steps = 0;
            int count = 0;
            for (int i = Look.after(looks, rewind.pressed() + offset + frame * 1.6); i < jumps.length; i++) {
                if (looks.get(i).time >= rewind.time() + offset - frame * 1.6) break;
                if (Math.abs(looks.get(i).time - rewind.shown() - offset) <= frame * 1.6) continue;
                steps += jumps[i];
                count++;
            }
            double restless = count == 0 ? 0 : steps / count, big = jumps[jump];
            total += Math.max(0, 1 - closest / Math.max(big, 0.01)) * Math.min(1, big / 2) / (1 + restless * 4);
            // Rewinding while nothing had moved looks like nothing at all, and says nothing either way.
            if (big <= 0.8 && closest <= 0.8) unseen++;
            if (big > 0.8 && closest < big * 0.5 && restless < big * 0.3) matched++;
            if (big > 2 && closest < big * 0.2 && restless < big * 0.05) certain++;
        }
        // With no date to go by there are thousands of ways to line things up, and one lucky match means nothing.
        if (strict && (certain < 3 || certain * 5 < checked * 4 || total < checked * 0.75)) return 0;
        return matched > 0 && matched * 3 >= (checked - unseen) * 2 ? total / checked + matched : 0;
    }

    private static Range near(List<Look> looks, double time, double reach) {
        int from = Look.before(looks, time - reach);
        return new Range(from, Math.max(from, Look.after(looks, time + reach)));
    }

    /**
     * Where the saved picture comes up: a jump right after the old picture stood still. In a fast scene every frame is a
     * jump, but only this one comes out of a standstill. Returns -1 if there are no frames there.
     */
    private static int comesUp(List<Look> looks, double[] jumps, Range around, double time, double frame) {
        if (around.isEmpty()) return -1;
        int biggest = around.from;
        for (int i = around.from; i < around.to; i++) if (jumps[i] > jumps[biggest]) biggest = i;
        int closest = -1;
        for (int i = Math.max(1, around.from); i < around.to; i++) {
            if (jumps[i] <= jumps[biggest] * 0.3) continue;
            if (looks.get(i).time - looks.get(i - 1).time <= frame * 1.8 && jumps[i - 1] >= jumps[i] * 0.2) continue;
            if (closest < 0 || Math.abs(looks.get(i).time - time) < Math.abs(looks.get(closest).time - time)) closest = i;
        }
        return closest < 0 ? biggest : closest;
    }

    // ================================================================ exactly which frames?

    /** Finds the exact frames that {@code pieces} start and end on. Those are in video time. */
    List<Keep> exact(List<Piece> pieces, DoubleConsumer progress) throws CutterException {
        List<Keep> keeps = new ArrayList<>();
        keeps.add(new Keep(recording.start, recording.end, recording.start));
        for (int n = 0; n < pieces.size(); n++) {
            if (pieces.get(n).from() != null) cut(keeps, pieces.get(n).from(), n > 0 ? pieces.get(n - 1).to() : null);
            progress.accept((n + 1.0) / pieces.size());
        }
        // Stopping the recording right after a rewind leaves nothing behind it.
        while (keeps.size() > 1 && keeps.getLast().to - keeps.getLast().from < frame * 1.5) keeps.removeLast();
        return keeps;
    }

    /** Ends the last of {@code keeps} at the save, and adds one that starts after the rewind. */
    private void cut(List<Keep> keeps, Moment rewind, Moment save) throws CutterException {
        List<Look> after = looker.looks(rewind.shown() - 0.35, rewind.time() + 0.6);
        if (after.isEmpty()) throw CutterException.failed("The recording has a gap at a rewind.");
        int count = after.size();

        // The frame where the saved picture comes up.
        Range around = near(after, rewind.shown(), 0.12);
        double[] jumps = jumps(after);
        int up = Math.max(0, comesUp(after, jumps, around, rewind.shown(), frame));
        if (around.isEmpty() || jumps[up] < 0.5) {
            // Nothing visibly changed, so the clock has to do.
            up = Math.min(count - 1, Math.max(0, Look.before(after, rewind.shown() - frame / 2) - (around.isEmpty() ? 1 : 0)));
        }
        // While the key was held, the same picture stays up. The last of those frames is the sharpest.
        int lastHeld = Look.after(after, rewind.time() - frame * 1.5) - 1;
        if (lastHeld < 0) lastHeld = up;
        boolean held = rewind.time() - rewind.shown() > frame * 2.5;
        Look still = after.get(held ? Math.max(up, lastHeld) : up);

        // The same moment, the first time around.
        Match match = save == null ? null : match(save, after, up, still, held);
        if (match != null) keeps.getLast().to = match.end;
        // Whether the first new picture is already past the saved one, so that it has to stay.
        boolean alreadyPast = match != null && match.alreadyPast;

        // The first frame that moves again.
        int start = Math.min(count - 1, Look.after(after, rewind.time()));
        double stillness = stillness(jumps, start, 0, 12);
        int first = up;
        if (held) {
            first = Math.max(up, lastHeld);
            // Movement may start very gently. A small step that's followed by another small one isn't noise, but one right
            // before a big step is: the held picture getting its last bit of sharpness.
            double[] noise = Arrays.copyOfRange(jumps, Math.max(up + 1, lastHeld - 12), Math.max(Math.max(up + 1, lastHeld - 12), Math.max(up + 1, lastHeld)));
            Arrays.sort(noise);
            double gentle = Math.max(0.04, noise.length == 0 ? 0 : noise[noise.length / 2] * 3);
            int starts = -1;
            for (int i = up + 1; i < count && starts < 0; i++) {
                if (Math.abs(after.get(i).time - rewind.time()) > frame * 1.6 || jumps[i] <= gentle) continue;
                if (jumps[i] > 0.25 || i + 1 >= count || jumps[i + 1] > gentle && jumps[i + 1] < jumps[i] * 5) starts = i;
            }
            if (starts >= 0) first = starts;
            else while (first < count && after.get(first).difference(still) <= stillness) first++;
            boolean clear = first < count && after.get(first).time <= rewind.time() + frame * 4 && moving(jumps, start, 0, 12);
            if (!clear) first = Math.min(first, Look.before(after, rewind.time() - frame / 4));
        } else if (!alreadyPast) {
            // Without holding the key, the first new picture is either the saved one again or already the next. The same
            // moment filmed twice differs a little, but by much less than one frame of movement.
            if (match != null) {
                double[] steps = jumps(match.looks);
                int i = match.last;
                double step = Math.min(steps[i], i + 1 < steps.length ? steps[i + 1] : steps[i]);
                if (match.looks.get(i).difference(after.get(up)) <= Math.max(stillness, step * 0.4)) first++;
            } else {
                first++;
            }
        }
        Keep keep;
        if (first < count && after.get(first).time <= rewind.time() + frame * 4) {
            keep = new Keep(after.get(first).time, recording.end, after.get(first).time);
        } else {
            // Nothing moved for a while after it, so the recorder had nothing to add. Its last frame is still up. And never
            // earlier than the new picture itself, or the thrown away take would flash up for a frame.
            int last = Math.max(up, first - 1);
            keep = new Keep(Math.max(rewind.time(), after.get(up).time), recording.end, after.get(last).time);
        }

        if (match == null) {
            keeps.set(keeps.size() - 1, keep);
            return;
        }
        int next = Math.min(first, count - 1);
        List<Look> before = match.looks;
        double movement = match.last > 0 ? before.get(match.last).difference(before.get(match.last - 1)) : 0;
        for (int i = next; i < Math.min(next + 3, count - 1); i++) movement = Math.max(movement, after.get(i + 1).difference(after.get(i)));
        for (int i = Math.max(1, match.last - 2); i < Math.max(1, match.last); i++) movement = Math.max(movement, before.get(i).difference(before.get(i - 1)));
        keep.seam = new Keep.Seam(before.get(match.last).difference(after.get(next)), movement);
        keeps.add(keep);
    }

    /** The saved moment, the first time around: {@code last} of {@code looks} is the last frame to keep of it. */
    private record Match(List<Look> looks, int last, double end, boolean alreadyPast) {
    }

    private Match match(Moment save, List<Look> after, int up, Look still, boolean held) throws CutterException {
        List<Look> before = looker.looks(save.time() - 0.6, save.time() + 0.4);
        if (before.isEmpty()) throw CutterException.failed("The recording has a gap at a save.");
        double[] steps = jumps(before);
        Look shown = after.get(up);
        // While standing still every frame fits, and then the clock decides.
        int nearest = Math.max(0, Look.after(before, save.time() - frame / 2) - 1), last = -1;
        double least = NEVER;
        for (int i = 0; i < before.size(); i++) {
            double away = Math.abs(before.get(i).time - save.time());
            if (away > 0.25) continue;
            double misfit = before.get(i).difference(still) + 0.012 * away / frame;
            if (misfit < least) {
                least = misfit;
                last = i;
            }
        }
        if (last < 0) last = nearest;
        boolean alreadyPast = false;
        int pause = held ? -1 : pause(before, steps, save.time());
        if (held) {
            last = runStart(before, steps, last, save, still, true);
        } else if (pause >= 0) {
            // Saving holds the picture for a few frames, and that shows wherever something moves. Without holding the key,
            // the new picture may already be past the saved one, so it can't tell as well.
            last = pause;
            double gap = before.get(pause).difference(shown);
            alreadyPast = gap > stillness(steps, pause) && (up + 1 >= after.size() || gap > before.get(pause).difference(after.get(up + 1)) * 0.4);
        } else if (before.get(last).difference(shown) > Math.max(0.5, movement(steps, last, 8, 8) * 0.6)) {
            // Nothing looks like it, so it comes down to the clock.
            last = runStart(before, steps, nearest, save, still, false);
            alreadyPast = true;
        } else {
            last = runStart(before, steps, last, save, still, false);
            // Closer to what comes later in the new take than to its first picture: that's a step too far.
            double later = NEVER;
            for (int i = up + 1; i < Math.min(up + 4, after.size()); i++) later = Math.min(later, before.get(last).difference(after.get(i)));
            if (last > 0 && later < before.get(last).difference(shown) * 0.6 && moving(steps, last, 8, 8)) {
                last = runStart(before, steps, last - 1, save, still, false);
                alreadyPast = true;
            }
        }
        boolean sharp = last > 0 && moving(steps, last, 8, 8);
        double time = before.get(last).time;
        // One frame of the pause is enough, as the rest would look like a stutter.
        if (save.time() - time <= frame * (sharp ? 4 : 1.5)) return new Match(before, last, time + frame, alreadyPast);
        // It was really standing still for a while before the save, and that belongs in the video.
        last = Math.max(last, Look.after(before, save.time() - frame / 2) - 1);
        return new Match(before, last, Math.max(before.get(last).time + frame, save.time() - frame / 2), alreadyPast);
    }

    /** The first of the frames that show the same picture as frame {@code i}. */
    private int runStart(List<Look> before, double[] steps, int i, Moment save, Look still, boolean held) {
        while (i > 0) {
            boolean same = steps[i] <= stillness(steps, i);
            // A held picture gets sharper over a few frames, which isn't movement: it comes no closer to the saved one.
            boolean sharpens = held && before.get(i - 1).time > save.time() - frame * 3
                    && before.get(i - 1).difference(still) - before.get(i).difference(still) <= stillness(steps, i);
            if (!same && !sharpens) break;
            i--;
        }
        return i;
    }

    // ================================================================ the saves menu

    /**
     * Takes the saves menu out of what's kept. The world stands still while it's open, so the picture right after it
     * carries on from the one right before it.
     */
    List<Keep> withoutMenus(List<Keep> keeps, List<Menu> all, DoubleConsumer progress) throws CutterException {
        double least = frame * 1.5;
        // Closed and opened again right away: whatever was there in between is too short to be worth two cuts.
        List<Menu> menus = new ArrayList<>();
        for (Menu menu : all) {
            Menu last = menus.isEmpty() ? null : menus.getLast();
            if (last != null && menu.from() < last.to() + least * 2) menus.set(menus.size() - 1, new Menu(last.from(), Math.max(last.to(), menu.to())));
            else menus.add(menu);
        }
        List<Keep> rest = new ArrayList<>();
        for (int n = 0; n < keeps.size(); n++) {
            Keep now = keeps.get(n).copy();
            boolean closed = true;
            for (int m = 0; m < menus.size(); m++) {
                Menu menu = menus.get(m);
                if (menu.from() >= now.to - least || menu.to() <= now.from + least) continue;
                boolean before = menu.from() > now.from + least, after = menu.to() < now.to - least;
                double next = m + 1 < menus.size() ? menus.get(m + 1).from() : NEVER;
                Edges edges = edges(menu, before, after, now.from, Math.min(now.to, next));
                if (before) {
                    Keep part = now.copy();
                    part.to = Math.min(Math.max(edges.to, part.from), part.to);
                    rest.add(part);
                }
                closed = after;
                if (!after) break;
                now.from = Math.min(Math.max(edges.from, now.from), now.to);
                now.firstFrame = edges.firstFrame;
                now.seam = null;
            }
            if (closed) rest.add(now);
            progress.accept((n + 1.0) / keeps.size());
        }
        rest.removeIf(keep -> keep.to - keep.from < least);
        if (!rest.isEmpty()) rest.getFirst().seam = null;
        for (int n = 1; n < rest.size(); n++) {
            double end = rest.get(n - 1).to;
            if (rest.get(n).seam == null || keeps.stream().noneMatch(keep -> keep.to == end)) rest.get(n).seam = seam(rest.get(n - 1), rest.get(n));
        }
        return rest;
    }

    /** @param to where the piece before the menu ends, and {@code from} where the one after it starts */
    private record Edges(double to, double from, double firstFrame) {
    }

    /**
     * The last picture before the menu came up, and the first one after it was gone. {@code before} and {@code after} say
     * which of the two there are, and nothing outside of {@code from} and {@code to} counts.
     */
    private Edges edges(Menu menu, boolean before, boolean after, double from, double to) throws CutterException {
        // The first time, the menu takes a moment to load, and until it's there the old picture stays up.
        double reach = Math.min(0.6, Math.max(frame * 2, (Math.min(menu.to(), recording.end) - Math.max(menu.from(), from)) * 0.75));
        List<Look> opening = before ? looker.looks(Math.max(from, menu.from() - 0.35), Math.min(menu.from() + reach, recording.end)) : List.of();
        List<Look> closing = after ? looker.looks(Math.max(from, menu.to() - Math.min(0.35, reach)), Math.min(to, menu.to() + 0.6)) : List.of();
        double[] opens = jumps(opening), closes = jumps(closing);
        // The first picture with the menu, and the first one without it.
        int[] ups = IntStream.range(1, Math.max(1, opening.size())).filter(i -> opening.get(i).time > menu.from() - frame * 3.5).toArray();
        int[] downs = IntStream.range(1, Math.max(1, closing.size())).filter(i -> closing.get(i).time > menu.to() - frame * 3.5
                && closing.get(i).time < menu.to() + 0.4).toArray();
        double best = 0.5;
        int up = -1, down = -1;
        if (before && after) {
            // Both are big jumps, and what's on either side of the menu is the same moment.
            for (int i : ups) {
                for (int j : downs) {
                    if (opening.get(i).time >= closing.get(j).time - frame / 2) continue;
                    double score = opening(opening, opens, i, menu, closing.get(j).time) + closing(closing, closes, j, menu, opening.get(i).time)
                            - 1.2 * opening.get(i - 1).difference(closing.get(j));
                    if (score > best) {
                        best = score;
                        up = i;
                        down = j;
                    }
                }
            }
        } else if (before && ups.length > 0) {
            // The run ends here, so losing a frame is fine, but the menu must never show.
            double biggest = Arrays.stream(ups).mapToDouble(i -> opening(opening, opens, i, menu, NEVER)).max().orElse(0);
            if (biggest > best) up = Arrays.stream(ups).filter(i -> opening(opening, opens, i, menu, NEVER) > biggest * 0.3).findFirst().orElse(-1);
        } else if (after && downs.length > 0) {
            // Nothing in a fast scene looks like the menu did, so it's whatever comes after the last picture that does.
            Look shown = closing.get(downs[0] - 1);
            double[] away = closing.subList(downs[0], closing.size()).stream().mapToDouble(look -> look.difference(shown)).sorted().toArray();
            double far = away[away.length / 2];
            if (far > best) for (int j : downs) if (closing.get(j).difference(shown) > far / 2 && closing.get(j - 1).difference(shown) <= far / 2) down = j;
        }

        // If it can't be told, the clock has to do. Better a frame too few than a glimpse of the menu.
        double end = menu.from() - frame / 4, start = menu.to() + frame, firstFrame = start;
        if (up >= 0) {
            int last = up - 1;
            // The old picture staying up while the menu loads would look like a stutter.
            double usual = stillness(movement(opens, Math.max(0, Look.after(opening, menu.from() - frame / 2) - 1), 8, 0));
            while (last > 0 && opening.get(last).time > menu.from() - frame / 2 && opens[last] <= usual) last--;
            // If nothing moved for a while before that, the recorder may not have added a frame since.
            double time = opening.get(last).time;
            end = Math.min(opening.get(last + 1).time, Math.max(time + frame, time < menu.from() - frame * 2.5 ? menu.from() : 0));
        }
        if (down >= 0) {
            start = closing.get(down).time;
            firstFrame = start;
        } else if (after) {
            int shown = Look.after(closing, start) - 1;
            if (shown >= 0) firstFrame = closing.get(shown).time;
        }
        return new Edges(end, start, firstFrame);
    }

    /**
     * How much frame {@code i} looks like the menu coming up. The menu itself stands still, which tells it from a scene so
     * fast that every frame is a big jump. And with nothing else to go by, the clock decides.
     */
    private double opening(List<Look> looks, double[] steps, int i, Menu menu, double end) {
        double score = steps[i] - 0.01 * Math.abs(looks.get(i).time - menu.from()) / frame, limit = Math.min(looks.get(i).time + frame * 3.5, end - frame / 2);
        for (int j = i + 1; j < steps.length && looks.get(j).time < limit; j++) score -= steps[j];
        return score;
    }

    /** The same for the menu going away. */
    private double closing(List<Look> looks, double[] steps, int i, Menu menu, double start) {
        double score = steps[i] - 0.01 * Math.abs(looks.get(i).time - menu.to()) / frame, limit = Math.max(looks.get(i).time - frame * 3.5, start + frame / 2);
        for (int j = i - 1; j >= 0 && looks.get(j).time > limit; j--) score -= steps[j];
        return score;
    }

    /** How a cut between two pieces looks. */
    private Keep.Seam seam(Keep one, Keep two) throws CutterException {
        List<Look> before = looker.looks(Math.max(one.from, one.to - frame * 3.5), one.to - frame * 0.4);
        List<Look> after = looker.looks(two.firstFrame + frame * 0.1, Math.min(two.to, two.from + frame * 3.5));
        if (before.isEmpty() || after.isEmpty()) return new Keep.Seam(0, 0);
        double movement = 0;
        for (double step : jumps(before)) movement = Math.max(movement, step);
        for (double step : jumps(after)) movement = Math.max(movement, step);
        return new Keep.Seam(before.getLast().difference(after.getFirst()), movement);
    }

    // ================================================================ still or moving?

    /** Where the picture stood still for a save, if it can be told: the first frame of a short pause in a moving scene. */
    private int pause(List<Look> looks, double[] steps, double time) {
        double longest = 0;
        int best = -1;
        for (int i = 1; i < steps.length; i++) {
            if (looks.get(i).time <= time - frame * 2.3 || looks.get(i).time >= time + frame * 0.8) continue;
            if (!moving(steps, i, 8, 8) || steps[i] <= stillness(steps, i)) continue;
            int end = i + 1;
            while (end < steps.length && steps[end] <= stillness(steps, end)) end++;
            if (end >= steps.length) continue;
            double length = looks.get(end).time - looks.get(i).time;
            if (length > frame * 1.6 && length < frame * 7 && length > longest) {
                longest = length;
                best = i;
            }
        }
        return best;
    }

    /** How much the picture usually changes from one frame to the next around here. */
    private static double movement(double[] steps, int i, int back, int ahead) {
        int from = Math.min(Math.max(0, i - back), steps.length), to = Math.max(from, Math.min(steps.length, i + ahead + 1));
        if (to == from) return 0;
        double[] around = Arrays.copyOfRange(steps, from, to);
        Arrays.sort(around);
        return around[around.length * 3 / 4];
    }

    /**
     * Two frames closer than this show the same picture, and the rest is compression noise. There's more noise where
     * there's more movement, and in a slow scene a real step is tiny.
     */
    private static double stillness(double[] steps, int i) {
        return stillness(steps, i, 8, 8);
    }

    private static double stillness(double[] steps, int i, int back, int ahead) {
        // Somebody who's barely moving may be about to run, so the calmer side counts.
        return stillness(back == 0 ? movement(steps, i, 0, ahead) : Math.min(movement(steps, i - 1, back - 1, 0), movement(steps, i + 1, 0, ahead - 1)));
    }

    private static double stillness(double movement) {
        return Math.min(Math.max(0.5, movement * 0.1), Math.max(0.04, movement * 0.3));
    }

    /** Whether enough moves here to tell a pause from the scene itself. */
    private static boolean moving(double[] steps, int i, int back, int ahead) {
        return movement(steps, i, back, ahead) > 0.15;
    }
}
