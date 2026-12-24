package com.studiobing.retake.cutter;

import java.time.ZoneId;
import java.time.ZonedDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Random;

/** Everything that can be checked with nothing but numbers. Takes a few seconds: {@code ./gradlew checks} */
public final class Check {
    private static int wrong;

    public static void main(String[] arguments) throws CutterException {
        runs();
        speeds();
        names();
        slowMotion();
        System.out.println(wrong == 0 ? "All right" : wrong + " WRONG");
        System.exit(wrong == 0 ? 0 : 1);
    }

    private static void expect(boolean right, String what) {
        if (right) return;
        wrong++;
        if (wrong < 20) System.out.println("WRONG: " + what);
    }

    /**
     * Plays thousands of random sessions: every second gets a number, a save copies the list so far, a rewind puts it back.
     * What's in the list at the end is the clean run, and {@link Takes#cleanRun} has to find the same one.
     */
    private static void runs() {
        Random dice = new Random(1);
        int deepest = 0;
        record Saved(String name, List<Integer> list) {
        }
        for (int session = 0; session < 200_000; session++) {
            List<Integer> list = new ArrayList<>();
            List<Moment> moments = new ArrayList<>();
            List<Saved> saves = new ArrayList<>();
            int clock = 0;
            for (int n = 1 + dice.nextInt(40); n > 0; n--) {
                int what = dice.nextInt(5);
                if (what < 2) {
                    for (int i = 1 + dice.nextInt(5); i > 0; i--) list.add(clock++);
                } else if (what == 2) {
                    String name = "s" + saves.size();
                    // Between two numbers, right after the last one.
                    moments.add(new Moment(false, name, 0, clock - 0.4, 0, 0, 0, 0));
                    saves.add(new Saved(name, new ArrayList<>(list)));
                    list.add(clock++);
                } else if (!saves.isEmpty()) {
                    Saved save = dice.nextBoolean() ? saves.getLast() : saves.get(dice.nextInt(saves.size()));
                    clock += 1 + dice.nextInt(3);
                    moments.add(new Moment(true, save.name, 0, clock - 0.6, 0, 0, 0, 0));
                    list = new ArrayList<>(save.list);
                    list.add(clock++);
                }
            }
            List<Piece> pieces = Takes.cleanRun(moments, clock);
            deepest = Math.max(deepest, pieces.size());
            List<Integer> found = new ArrayList<>();
            double last = -1;
            boolean ordered = true;
            for (Piece piece : pieces) {
                double from = piece.from() == null ? -1 : piece.from().time(), to = piece.to() == null ? clock : piece.to().time();
                // Pieces have to come in order too, or the video would jump around.
                ordered &= from >= last;
                last = to;
                for (int i = Math.max(0, (int) Math.ceil(from)); i < to; i++) found.add(i);
            }
            expect(ordered && found.equals(list), "session " + session);
        }
        System.out.println("200000 sessions, up to " + (deepest - 1) + " cuts in one");
    }

    /** Recorders skip frames and are a little early or late. The speed has to come out right anyway. */
    private static void speeds() throws CutterException {
        Random dice = new Random(2);
        int count = 0;
        for (int[] speed : new int[][]{{24, 1}, {25, 1}, {30000, 1001}, {30, 1}, {50, 1}, {60000, 1001}, {60, 1}, {120, 1}, {144, 1}}) {
            for (double skipped : new double[]{0, 0.3, 0.6, 0.75}) {
                // MKV files round to a thousandth of a second, on top of the recorder not being on the beat.
                for (double late : new double[]{0, 0.0008}) {
                    double frame = (double) speed[1] / speed[0];
                    List<Double> times = new ArrayList<>();
                    for (int n = 0; times.size() < 1200; n++) {
                        if (dice.nextDouble() < skipped) continue;
                        double time = n * frame + late * (dice.nextDouble() * 2 - 1);
                        times.add(late == 0 ? time : Math.round(time * 1000) / 1000.0);
                    }
                    Recording.Speed found = Recording.measure(times);
                    expect(found.frames() == speed[0] && found.seconds() == speed[1], speed[0] + "/" + speed[1] + " with " + skipped + " skipped came out as " + found);
                    count++;
                }
            }
        }
        System.out.println(count + " speeds");
    }

    private static void names() {
        ZoneId zone = ZoneId.of("America/Denver");
        String[][] all = {
                {"2026-12-22 16-15-38.mkv", "2026-12-22T16:15:38"}, {"Screen Recording 2026-12-22 at 4.15.38\u202FPM.mov", "2026-12-22T16:15:38"},
                {"Screen Recording 2026-12-22 at 12.05.09 AM.mov", "2026-12-22T00:05:09"}, {"Replay 2026-01-02_03-04-05.mp4", "2026-01-02T03:04:05"},
                {"Minecraft 1.21.11 - Singleplayer 2026-12-22 16-15-38.mp4", "2026-12-22T16:15:38"}, {"Minecraft 2026.12.22 - 16.15.38.02.DVR.mp4", "2026-12-22T16:15:38"},
                {"Screencast_20261222_161538.webm", "2026-12-22T16:15:38"}, {"Screencast from 22-12-2026 16:15:38.webm", "2026-12-22T16:15:38"},
                {"MedalTVMinecraft20261222161538.mp4", "2026-12-22T16:15:38"}, {"2026-12-22 16-15-38 Stampede.mp4", "2026-12-22T16:15:38"},
                {"simplescreenrecorder-2026-12-22_16.15.38.mkv", "2026-12-22T16:15:38"}, {"clip.mov", null}, {"Minecraft 1.21.11.mp4", null}, {"20261399_999999.mp4", null}};
        for (String[] one : all) {
            double found = Dates.inName(one[0], zone);
            double wanted = one[1] == null ? Double.NaN : ZonedDateTime.parse(one[1] + "[America/Denver]", java.time.format.DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss'['VV']'")).toEpochSecond();
            expect(Double.isNaN(wanted) ? Double.isNaN(found) : found == wanted, one[0] + " is " + found + ", not " + wanted);
        }
        System.out.println(all.length + " names");
    }

    private Check() {
    }

    /** Counts the game's clock in tiny steps, and {@link Pace} has to come to the same, in both directions. */
    private static void slowMotion() {
        Random dice = new Random(4);
        int checked = 0;
        for (int n = 0; n < 2000; n++) {
            Pace pace = new Pace();
            for (int i = dice.nextInt(8); i > 0; i--) pace.changes.add(new Pace.Change(dice.nextInt(1000) / 100.0, (1 + dice.nextInt(20)) / 20.0));
            pace.sort();
            double from = dice.nextInt(1000) / 100.0, to = from + dice.nextInt(800) / 100.0, sum = 0;
            for (int i = (int) Math.round(from * 100); i < Math.round(to * 100); i++) sum += 0.01 * pace.speed(i / 100.0 + 0.005);
            expect(Math.abs(pace.game(from, to) - sum) < 1e-6, "game time " + pace.changes + " " + from + " " + to);
            expect(Math.abs(pace.time(pace.game(from, to), from) - to) < 1e-6, "and back " + pace.changes + " " + from + " " + to);
            expect(Math.abs(pace.game(to, from) + sum) < 1e-6, "backward");
            checked++;
        }
        // Sound that was played slower has to come out as it was: a tone of 440 Hz, at every speed there is.
        for (int rate = 1; rate <= 10; rate++) {
            double speed = rate / 20.0;
            int[] next = {0};
            Faster faster = new Faster(count -> {
                float[][] samples = new float[2][count];
                for (int i = 0; i < count; i++) samples[0][i] = samples[1][i] = (float) Math.sin((next[0] + i) * speed * 440 * 2 * Math.PI / 48000);
                next[0] += count;
                return samples;
            }, speed, Faster.reach(speed) + 0.3, 2);
            double worst = 0;
            int done = 0;
            for (int part = 0; part < 6; part++) {
                float[][] got;
                try {
                    got = faster.read(700 + part * 111);
                } catch (CutterException e) {
                    throw new AssertionError(e);
                }
                for (int i = 0; i < got[0].length; i++, done++) {
                    double right = Math.sin(((Faster.reach(speed) + 0.3) * speed + done) * 440 * 2 * Math.PI / 48000);
                    worst = Math.max(worst, Math.max(Math.abs(got[0][i] - right), Math.abs(got[1][i] - right)));
                }
            }
            expect(worst < 0.002, "sound at " + rate + " ticks a second, off by " + worst);
        }
        System.out.println(checked + " kinds of slow motion");
    }
}
