package com.studiobing.retake.cutter;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;
import java.util.function.DoubleConsumer;
import java.util.stream.IntStream;

import com.studiobing.retake.cutter.Looker.Stretch;

/** Matches the mod's notes with a recording. */
final class Finder {
    private static final double NEVER = Double.POSITIVE_INFINITY;

    private final Recording recording;
    private final Looker looker;
    private final double frame;
    /** How fast the game was running, in the recording's own time. */
    Pace pace = new Pace();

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

    /**
     * The video file says roughly when it was made, but not to the frame. So this looks for the rewinds themselves: the
     * picture jumps at each one, and what comes up is a picture from earlier in the video, exactly as long before as the
     * notes say. Returns the shared clock's time at the video's zero.
     */
    double findStart(List<Moment> moments, List<Turn> turns, DoubleConsumer progress) throws CutterException {
        double length = recording.end;
        // The date is mostly right to within a second, so a short look around each rewind is enough. That only counts if
        // nearly all of them fit without a doubt. If not, it takes a longer look.
        for (double slack : new double[]{1.2, 4}) {
            for (double guess : Dates.guesses(recording)) {
                List<Moment> here = moments.stream().map(m -> m.moved(-guess)).toList();
                List<Moment> rewinds = here.stream().filter(m -> m.isRewind() && m.shown() > 0 && m.shown() < length).toList();
                if (rewinds.isEmpty()) continue;
                List<Stretch> windows = new ArrayList<>();
                List<Pair> pairs = new ArrayList<>();
                for (Moment rewind : spread(rewinds, 6)) {
                    Moment save = Takes.last(here, m -> m.isSaveOf(rewind));
                    if (save != null && save.time() <= 0) save = null;
                    pairs.add(new Pair(rewind, save));
                    windows.add(new Stretch(rewind.shown() - slack, rewind.time() + slack));
                    if (save != null) windows.add(new Stretch(save.time() - slack, save.time() + slack));
                }
                List<Stretch> merged = merge(windows);
                looker.prepare(merged);
                List<Look> looks = new ArrayList<>();
                for (int n = 0; n < merged.size(); n++) {
                    looks.addAll(looker.looks(merged.get(n).from(), merged.get(n).to()));
                    progress.accept(0.5 * (n + 1) / merged.size());
                }
                double offset = bestOffset(pairs, looks, slack - 0.2, slack < 4);
                if (!Double.isNaN(offset)) return guess - offset;
            }
        }
        // No rewinds, only slow motion.
        for (double guess : Dates.guesses(recording)) {
            double offset = offset(turns.stream().map(turn -> turn.moved(-guess)).toList());
            if (!Double.isNaN(offset)) return guess - offset;
        }
        // The file's dates are no help, for example after sending it to another computer. Look through all of it.
        if (moments.stream().noneMatch(Moment::isRewind)) throw CutterException.noRewinds();
        List<Look> looks = looker.looks(recording.start, recording.end, Looker.COARSE, part -> progress.accept(0.5 + 0.5 * part));
        double start = searchEverything(moments, looks, frame, length);
        if (Double.isNaN(start)) throw CutterException.noRewinds();
        return start;
    }

    /** How far the picture moved from one frame to the next, in cells. */
    private record Move(double from, double to, double x, double y) {
    }

    /**
     * Finds the camera's noted turns in the picture, which moves the other way whenever the camera does. Returns how much
     * later everything is in the recording than {@code all} say, or NaN if nothing fits.
     */
    private double offset(List<Turn> all) throws CutterException {
        double reach = 4;
        // Only where the camera moved, and no more than it takes.
        List<Turn> turns = spread(all.stream().filter(turn -> turn.first() > -reach && turn.last() < recording.end + reach && turn.moved() > 2).toList(), 16);
        if (turns.isEmpty()) return Double.NaN;
        List<Stretch> windows = new ArrayList<>();
        for (Turn turn : turns) windows.add(new Stretch(turn.first() - reach, turn.last() + reach));
        windows = merge(windows);
        looker.prepare(windows);
        List<Move> moves = new ArrayList<>();
        for (Stretch window : windows) {
            List<Look> looks = looker.looks(window.from(), window.to());
            for (int i = 1; i < looks.size(); i++) {
                Look one = looks.get(i - 1), two = looks.get(i);
                if (two.time - one.time >= frame * 1.5) continue;
                double[] shift = one.shift(two);
                moves.add(new Move(one.time, two.time, shift[0], shift[1]));
            }
        }
        double step = frame / 4;
        int most = (int) (reach / step), best = 0;
        double[] fits = IntStream.rangeClosed(0, most * 2).parallel().mapToDouble(n -> fit((n - most) * step, turns, moves)).toArray();
        for (int n = 0; n < fits.length; n++) if (fits[n] > fits[best]) best = n;
        if (fits[best] <= 0.5) return Double.NaN;
        double other = 0, least = fits[best];
        for (int n = 0; n < fits.length; n++) {
            if (Math.abs(n - best) * step > 0.4) other = Math.max(other, fits[n]);
            if (Math.abs(n - best) < 8) least = Math.min(least, fits[n]);
        }
        if (other >= fits[best] * 0.85) return Double.NaN;
        // Anywhere within one of the game's frames fits just as well. What's noted is when it was made, and that's at the
        // end of it.
        least = fits[best] - (fits[best] - least) * 0.02;
        int from = best, to = best;
        for (int n = Math.max(0, best - 7); n <= Math.min(fits.length - 1, best + 7); n++) {
            if (fits[n] < least) continue;
            from = Math.min(from, n);
            to = Math.max(to, n);
        }
        double[] gaps = turns.stream().flatMapToDouble(turn -> IntStream.range(1, turn.times().length).mapToDouble(n -> turn.times()[n] - turn.times()[n - 1])).sorted().toArray();
        return ((from + to) / 2.0 - most) * step + Math.min(frame, gaps[gaps.length / 2]) / 2;
    }

    /**
     * How well what's seen fits what's noted. Every move counts at most as much as it was noted, so a flash or a sudden
     * jump can't drown out the rest.
     */
    private static double fit(double offset, List<Turn> turns, List<Move> moves) {
        List<double[]> pairs = new ArrayList<>();
        for (Turn turn : turns) {
            // The first one that's noted.
            int from = 0, past = moves.size();
            while (from < past) {
                int middle = (from + past) >>> 1;
                if (moves.get(middle).from - offset >= turn.first()) past = middle; else from = middle + 1;
            }
            for (Move move : moves.subList(from, moves.size())) {
                if (move.to - offset > turn.last()) break;
                int one = turn.at(move.from - offset), two = turn.at(move.to - offset);
                if (one < 0 || two < 0) continue;
                double x = turn.yaws()[one] - turn.yaws()[two], y = turn.pitches()[one] - turn.pitches()[two];
                // Too far to be found again in the next picture.
                if (Math.abs(x) > 8 || Math.abs(y) > 6) continue;
                pairs.add(new double[]{move.x, move.y, x, y});
            }
        }
        // How far the picture moves for one degree depends on the field of view.
        double[] scales = pairs.stream().filter(p -> Math.hypot(p[2], p[3]) > 0.2).mapToDouble(p -> (p[0] * p[2] + p[1] * p[3]) / (p[2] * p[2] + p[3] * p[3])).sorted().toArray();
        if (scales.length < 12 || scales[scales.length / 2] <= 0.2) return 0;
        double scale = scales[scales.length / 2], sum = 0, most = 0;
        for (double[] p : pairs) {
            double x = p[2] * scale, y = p[3] * scale, weight = Math.min(4, Math.hypot(x, y));
            sum += weight * 2 * (p[0] * x + p[1] * y) / (p[0] * p[0] + p[1] * p[1] + x * x + y * y + 0.02);
            most += weight;
        }
        return sum / most;
    }

    private static <T> List<T> spread(List<T> all, int count) {
        if (all.size() <= count) return all;
        List<T> some = new ArrayList<>();
        for (int i = 0; i < count; i++) some.add(all.get(i * (all.size() - 1) / (count - 1)));
        return some;
    }

    private static List<Stretch> merge(List<Stretch> windows) {
        windows.sort(Comparator.comparingDouble(Stretch::from));
        List<Stretch> merged = new ArrayList<>();
        for (Stretch window : windows) {
            Stretch last = merged.isEmpty() ? null : merged.getLast();
            if (last != null && window.from() <= last.to() + 0.5) merged.set(merged.size() - 1, new Stretch(last.from(), Math.max(last.to(), window.to())));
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

    private double bestOffset(List<Pair> pairs, List<Look> looks, double within, boolean strict) {
        double[] jumps = jumps(looks);
        List<Double> tries = new ArrayList<>();
        for (Pair pair : pairs) {
            double shown = pair.rewind.shown(), pressed = pair.rewind.pressed();
            int[] biggest = IntStream.range(0, jumps.length).filter(i -> Math.abs(looks.get(i).time - shown) <= within && jumps[i] > 0.5).boxed()
                    .sorted((a, b) -> Double.compare(jumps[b], jumps[a])).limit(15).mapToInt(i -> i).toArray();
            for (int i : biggest) tries.add(looks.get(i).time - shown);
            // Or the picture came up while the recorder couldn't keep up, and only when it froze is certain.
            for (int i : biggest) if (looks.get(i).time - looks.get(i - 1).time > shown - pressed + frame * 3) tries.add(looks.get(i - 1).time + frame / 2 - pressed);
        }
        double best = 0, found = Double.NaN;
        for (double offset : tries) {
            double score = score(offset, pairs, looks, jumps, frame, strict);
            if (score > best) {
                best = score;
                found = offset;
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
        List<Double> sure = new ArrayList<>(), late = new ArrayList<>();
        for (Pair pair : pairs) {
            Arrival arrival = arrival(looks, jumps, pair.rewind, offset, frame);
            if (arrival == null) continue;
            if (!arrival.late) sure.add(looks.get(arrival.at).time - pair.rewind.shown());
            else late.add(looks.get(arrival.at - 1).time + frame / 2 - pair.rewind.pressed());
        }
        double[] found = (sure.isEmpty() ? late : sure).stream().mapToDouble(d -> d).sorted().toArray();
        return found.length == 0 ? offset : (found[found.length / 2] + found[(found.length - 1) / 2]) / 2;
    }

    /** The first new picture of a rewind, and whether it's late because the recorder couldn't keep up. */
    private record Arrival(int at, boolean late) {
    }

    private static Arrival arrival(List<Look> looks, double[] jumps, Moment rewind, double offset, double frame) {
        double shown = rewind.shown() + offset;
        Range around = near(looks, shown, frame * 2.6);
        int jump = comesUp(looks, jumps, around, shown, frame), next = around.to;
        if (jump >= 0 && jumps[jump] > 0.8) return new Arrival(jump, false);
        if (next <= 0 || next >= looks.size() || looks.get(next).first || jumps[next] <= 0.8 || looks.get(next).time >= shown + 0.6) return null;
        double froze = looks.get(next - 1).time;
        if (froze >= shown - frame * 0.6 || Math.abs(froze + frame / 2 - rewind.pressed() - offset) > frame * 1.6) return null;
        return new Arrival(next, true);
    }

    /**
     * Whether the old picture froze long before the key was pressed, although a lot was moving. That happens with a menu
     * open, but otherwise it's a sign of a wrong match, so it only decides between two that fit equally well.
     */
    private static boolean frozeEarly(List<Look> looks, double[] jumps, Moment rewind, double offset, double frame, int jump) {
        int last = jump - 1;
        while (last > 0 && jumps[last] <= stillness(movement(jumps, last - 1, 7, 0))) last--;
        return last > 8 && looks.get(last).time < rewind.pressed() + offset - frame * 3 && movement(jumps, last, 8, 0) > 0.5;
    }

    /** How well the notes fit with this offset, or 0 if they don't. */
    private static double score(double offset, List<Pair> pairs, List<Look> looks, double[] jumps, double frame, boolean strict) {
        double total = 0;
        int matched = 0, checked = 0, certain = 0, unseen = 0, late = 0;
        for (Pair pair : pairs) {
            Moment rewind = pair.rewind;
            double shown = rewind.shown() + offset;
            Arrival arrival = arrival(looks, jumps, rewind, offset, frame);
            if (arrival != null && arrival.late) {
                // By now the picture has moved on from the saved one. But the old one froze right when the key was pressed,
                // and that says as much if something was moving.
                if (pair.save != null && movement(jumps, arrival.at - 1, 8, 0) > 0.5) late++;
                continue;
            }
            int jump = arrival != null ? arrival.at : comesUp(looks, jumps, near(looks, shown, frame * 2.6), shown, frame);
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
            boolean early = arrival != null && frozeEarly(looks, jumps, rewind, offset, frame, jump);
            total += Math.max(0, 1 - closest / Math.max(big, 0.01)) * Math.min(1, big / 2) / (1 + restless * 4) * (early ? 0.5 : 1);
            // Rewinding while nothing had moved looks like nothing at all, and says nothing either way.
            if (big <= 0.8 && closest <= 0.8) unseen++;
            if (big > 0.8 && closest < big * 0.5 && restless < big * 0.3) matched++;
            if (!early && big > 2 && closest < big * 0.2 && restless < big * 0.05) certain++;
        }
        // With no date to go by there are thousands of ways to line things up, and one lucky match means nothing.
        if (strict && (certain < 3 || certain * 5 < checked * 4 || total < checked * 0.75)) return 0;
        matched += late;
        return matched > 0 && matched * 3 >= (checked + late - unseen) * 2 ? (total + 0.5 * late) / (checked + late) + matched : 0;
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
        List<Stretch> needed = new ArrayList<>();
        for (int n = 0; n < pieces.size(); n++) {
            if (pieces.get(n).from() == null) continue;
            needed.add(arriving(pieces.get(n).from()));
            if (n > 0 && pieces.get(n - 1).to() != null) needed.add(leaving(pieces.get(n - 1).to()));
        }
        looker.prepare(needed);
        for (int n = 0; n < pieces.size(); n++) {
            if (pieces.get(n).from() != null) cut(keeps, pieces.get(n).from(), n > 0 ? pieces.get(n - 1).to() : null);
            progress.accept((n + 1.0) / pieces.size());
        }
        // Stopping the recording right after a rewind leaves nothing behind it.
        while (keeps.size() > 1 && keeps.getLast().to - keeps.getLast().from < frame * 1.5) keeps.removeLast();
        return keeps;
    }

    /** What's looked at around a rewind. */
    private static Stretch arriving(Moment rewind) {
        return new Stretch(rewind.shown() - 0.35, rewind.time() + 1);
    }

    /** What's looked at around a save. */
    private static Stretch leaving(Moment save) {
        return new Stretch(save.time() - 0.6, save.time() + 0.4);
    }

    /** Ends the last of {@code keeps} at the save, and adds one that starts after the rewind. */
    private void cut(List<Keep> keeps, Moment rewind, Moment save) throws CutterException {
        List<Look> after = looker.looks(arriving(rewind).from(), arriving(rewind).to());
        if (after.isEmpty()) throw CutterException.failed("The recording has a gap at a rewind.");
        int count = after.size();

        // The frame where the saved picture comes up.
        // The old one stands still from the key press on, so whatever came up before that isn't it.
        double early = Math.min(Math.max(rewind.shown() - frame * 2.6, rewind.pressed() + frame * 1.5), rewind.shown() - frame * 0.6);
        Range around = new Range(Look.before(after, early), Look.after(after, rewind.shown() + 0.12));
        double[] jumps = jumps(after);
        int up = Math.max(0, comesUp(after, jumps, around, rewind.shown(), frame));
        if (around.isEmpty() || jumps[up] < 0.5) {
            // Nothing visibly changed, so the clock has to do.
            up = Math.min(count - 1, Math.max(0, Look.before(after, rewind.shown() - frame / 2) - (around.isEmpty() ? 1 : 0)));
            // Unless the recorder has no frames for a while because it couldn't keep up. Then the frame still up is from the
            // thrown away take, and the next one there is comes first.
            if (around.isEmpty() && up + 1 < count && after.get(up).time < rewind.shown() - frame / 2 && jumps[up + 1] >= 0.5) up++;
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
        final Keep keep;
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
        double jump = before.get(match.last).difference(after.get(next));
        // The recorder couldn't keep up and missed the first pictures of the new take. The game went on all the same, so
        // something has to fill that time. Both takes start out from the same moment, so mostly the thrown away one gets
        // closer to what comes next than a picture that just stays up.
        double since = held ? rewind.clock() - frame * 0.4 : rewind.shown() + frame * 0.25;
        int newest = up;
        double[] earlier = IntStream.range(0, count).filter(i -> after.get(i).time > since + (i < newest ? frame * 1.25 : 0) && after.get(i).time < keep.from - frame / 2)
                .mapToDouble(i -> after.get(i).time).toArray();
        double late = (earlier.length > 0 ? earlier[0] : keep.from) - rewind.time();
        if (late > frame * 3) {
            keep.soundFrom = rewind.time() + frame * 2.5;
            // Its own pause comes out later, like any other.
            double on = save.goesOn();
            double until = pace.time(pace.game(rewind.time(), rewind.time() + late), on);
            Look last = null;
            for (Look look : looker.looks(on, until)) if (look.time < until - frame * 0.5) last = look;
            if (last != null && last.time > before.get(match.last).time + frame / 2 && last.difference(after.get(next)) < jump) {
                keeps.getLast().to = until;
                jump = last.difference(after.get(next));
            }
        }
        keep.earlier = earlier;
        keep.seam = new Keep.Seam(jump, movement);
        keeps.add(keep);
    }

    /** The saved moment, the first time around: {@code last} of {@code looks} is the last frame to keep of it. */
    private record Match(List<Look> looks, int last, double end, boolean alreadyPast) {
    }

    private Match match(Moment save, List<Look> after, int up, Look still, boolean held) throws CutterException {
        List<Look> before = looker.looks(leaving(save).from(), leaving(save).to());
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
        if (before.get(last).time > save.resumed() - frame / 2) {
            // The game was already going on again there, so that's a picture of the old take.
            last = runStart(before, steps, Math.max(0, Look.after(before, save.resumed() - frame / 2) - 1), save, still, held);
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

    // ================================================================ saves nobody went back to

    /**
     * Copying the game takes a few frames, and the picture stands still for that long. The game's clock does too, so
     * without those frames, nothing is left to see.
     */
    List<Keep> withoutPauses(List<Keep> keeps, List<Moment> moments) throws CutterException {
        List<Moment> pauses = moments.stream().filter(m -> m.isSave() && keeps.stream().anyMatch(keep -> pausesIn(keep, m))).toList();
        looker.prepare(pauses.stream().map(this::pausing).toList());
        List<Keep> rest = new ArrayList<>();
        for (Keep keep : keeps) {
            Keep now = keep;
            for (Moment save : pauses) {
                if (!pausesIn(now, save)) continue;
                double gone = save.resumed() - save.time();
                List<Look> looks = looker.looks(pausing(save).from(), pausing(save).to());
                double[] steps = jumps(looks);
                int[] fresh = IntStream.range(1, Math.max(1, steps.length)).filter(i -> steps[i] > stillness(steps, i)).toArray();
                // The two pictures that the pause is between: next to each other, but further apart than usual.
                double most = 0, last = 0, next = 0;
                for (int i = 1; i < fresh.length; i++) {
                    double one = looks.get(fresh[i - 1]).time, two = looks.get(fresh[i]).time;
                    double shared = Math.min(two, save.resumed() + frame) - Math.max(one, save.time() - frame);
                    if (shared <= most) continue;
                    most = shared;
                    last = one;
                    next = two;
                }
                Keep part = now.copy();
                rest.add(part);
                if (most > 0 && next - last > frame * 1.5 && next - last < gone + frame * 4 && last > now.from && next < now.to) {
                    part.to = last + frame;
                    now = new Keep(next, now.to, next);
                } else {
                    // Nothing moves, so any of the frames will do.
                    int shown = Look.before(looks, save.resumed() - frame / 2);
                    double from = shown < looks.size() ? looks.get(shown).time : save.resumed();
                    part.to = from - (gone > frame * 1.5 ? gone : 0);
                    int up = Look.after(looks, from) - 1;
                    now = new Keep(from, now.to, up < 0 ? from : looks.get(up).time);
                }
            }
            rest.add(now);
        }
        for (int n = 1; n < rest.size(); n++) if (rest.get(n).seam == null) rest.get(n).seam = seam(rest.get(n - 1), rest.get(n));
        return rest;
    }

    private boolean pausesIn(Keep keep, Moment save) {
        return save.time() > keep.from + frame * 2 && save.resumed() < keep.to - frame * 3;
    }

    private Stretch pausing(Moment save) {
        return new Stretch(save.time() - frame * 10, save.resumed() + frame * 10);
    }

    // ================================================================ the game's clock

    /** Something that took time in the recording, but none in the game. */
    private record Lost(double at, double time) {
    }

    /**
     * Gives every piece its place in the new video, going by the game's clock instead of by counting frames. The two
     * differ by a few milliseconds at every cut, and by more where the recorder missed something. That would add up, and
     * the shaking hunger bar shows how long the game has really been running for.
     */
    List<Keep> placed(List<Keep> keeps, List<Piece> pieces, List<Moment> moments, List<Menu> menus) throws CutterException {
        if (keeps.isEmpty()) return keeps;
        List<Lost> lost = new ArrayList<>();
        for (int n = 0; n < pieces.size(); n++) {
            Moment rewind = pieces.get(n).from(), end = pieces.get(n).to(), save = n > 0 ? pieces.get(n - 1).to() : null;
            if (rewind != null && save != null) {
                // Two steps, because what fills in for missing pictures comes from after the save.
                double on = save.goesOn();
                lost.add(new Lost(on, pace.game(save.time(), on)));
                lost.add(new Lost(rewind.time(), pace.game(on, rewind.clock())));
            }
            double from = rewind == null ? Double.NEGATIVE_INFINITY : rewind.time(), to = end == null ? Double.POSITIVE_INFINITY : end.time();
            for (Moment moment : moments) {
                if (moment.isSave() && moment.time() > from && moment.time() < to) lost.add(new Lost(moment.goesOn(), pace.game(moment.time(), moment.goesOn())));
            }
            for (Menu menu : menus) {
                if (menu.from() < from || menu.to() > to) continue;
                double still = menu.still();
                if (Double.isNaN(still)) {
                    // Older notes don't say how long it was, and then the pictures are the better clue.
                    still = menu.to() - menu.from();
                    for (int k = 1; k < keeps.size(); k++) {
                        if (keeps.get(k).from <= menu.to() - frame * 4 || keeps.get(k - 1).to >= menu.to() + frame * 4) continue;
                        double seen = keeps.get(k).from - keeps.get(k - 1).to;
                        if (seen > 0 && Math.abs(seen - still) < 1) still = seen;
                        break;
                    }
                }
                lost.add(new Lost(menu.to(), still));
            }
        }
        double start = keeps.getFirst().from, before = gone(lost, keeps.getFirst());
        List<Keep> placed = new ArrayList<>();
        long end = 0;
        for (Keep old : keeps) {
            Keep keep = old.copy();
            double gone = gone(lost, old) - before;
            // With time left to fill, a picture that seemed to be one too many isn't.
            if (!placed.isEmpty()) {
                for (double time : old.earlier) {
                    if (Math.round((pace.game(start, time) - gone) / frame) < end) continue;
                    keep.startAt(time);
                    if (old.soundFrom != old.from) keep.soundFrom = old.soundFrom;
                    break;
                }
            }
            keep.place = pace.game(start, keep.from) - gone;
            end = Math.round(keep.place / frame) + Math.round(pace.game(keep.from, keep.to) / frame);
            atOneSpeed(keep, placed);
        }
        return placed;
    }

    /** Splits a piece wherever the game got slower or faster. */
    private void atOneSpeed(Keep keep, List<Keep> parts) throws CutterException {
        Keep now = keep;
        now.speed = pace.speed(now.from);
        for (Pace.Change change : pace.changes) {
            if (change.at() <= now.from || change.at() >= now.to || change.speed() == now.speed) continue;
            // The first frame that comes after it.
            double at = now.from + Math.ceil((change.at() - now.from) / frame - 0.02) * frame;
            if (at >= now.to - frame / 2) break;
            Keep next = new Keep(at, now.to, at);
            // The picture up at that moment can be older, if the recorder had nothing new.
            List<Look> up = looker.looks(at + frame * 0.3, at + frame * 0.35);
            if (!up.isEmpty()) next.firstFrame = Math.min(at, up.getFirst().time);
            next.place = now.place + pace.game(now.from, at);
            next.speed = change.speed();
            // The sound isn't tied to whole frames.
            next.soundFrom = change.at();
            now.to = at;
            if (at > now.from) {
                parts.add(now);
            } else {
                next.seam = now.seam;
                next.soundFrom = now.soundFrom;
            }
            now = next;
        }
        parts.add(now);
    }

    /** What was lost in front of {@code keep}. */
    private double gone(List<Lost> lost, Keep keep) {
        double sum = 0;
        for (Lost one : lost) if (one.at <= keep.from + frame * 3) sum += one.time;
        return sum;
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
            if (last != null && menu.from() < last.to() + least * 2) menus.set(menus.size() - 1, new Menu(last.from(), Math.max(last.to(), menu.to()), Double.NaN));
            else menus.add(menu);
        }
        List<Keep> rest = new ArrayList<>();
        for (int n = 0; n < keeps.size(); n++) {
            Keep now = keeps.get(n).copy();
            boolean closed = true;
            for (int m = 0; m < menus.size(); m++) {
                Menu menu = menus.get(m);
                // With the menu still open at the end, even a single picture of it is too much.
                if (menu.from() >= now.to - (menu.to() > now.to ? least / 5 : least) || menu.to() <= now.from + least) continue;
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
                now.startAt(Math.min(Math.max(edges.from, now.from), now.to));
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
            if (biggest > best) up = Arrays.stream(ups).filter(i -> opening(opening, opens, i, menu, NEVER) > biggest * 0.3
                    || opening.get(i).time > menu.from() + frame / 2 && opens[i] > biggest * 0.3).findFirst().orElse(-1);
        } else if (after && downs.length > 0) {
            // Nothing in a fast scene looks like the menu did, so it's whatever comes after the last picture that does.
            Look shown = closing.get(downs[0] - 1);
            double[] away = closing.subList(downs[0], closing.size()).stream().mapToDouble(look -> look.difference(shown)).sorted().toArray();
            double far = away[away.length / 2];
            if (far > best) for (int j : downs) if (closing.get(j).difference(shown) > far / 2 && closing.get(j - 1).difference(shown) <= far / 2) down = j;
            if (down >= 0 && closing.get(down).time < menu.to() - frame) {
                // Scrolling right before closing it looks like that too, but it still isn't gone then.
                int early = down;
                for (int j : downs) if (j > early && closing.get(j).time < menu.to() + frame * 2.5 && closes[j] > far / 2 && closes[j - 1] < closes[j] * 0.2) down = j;
            }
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
