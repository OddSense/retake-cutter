package com.studiobing.retake.cutter;

import com.google.gson.GsonBuilder;

import java.io.PrintStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** Starts the window, or does the job without one: {@code --cut recording.mkv [--notes folder] [--output file] [--plan] [--transcript]}. */
public final class Main {
    public static void main(String[] arguments) {
        List<String> given = List.of(arguments);
        if (given.contains("--cut")) System.exit(cut(given));
        else Window.launch(arguments.length > 0 && !arguments[0].startsWith("-") ? Path.of(arguments[0]).toAbsolutePath() : null);
    }

    private static String value(List<String> given, String name) {
        int at = given.indexOf(name);
        return at < 0 || at + 1 >= given.size() ? null : given.get(at + 1);
    }

    private static int cut(List<String> given) {
        PrintStream out = new PrintStream(System.out, true, StandardCharsets.UTF_8);
        String notes = value(given, "--notes"), output = value(given, "--output");
        Cutter cutter = new Cutter(notes == null ? GameFolders.notes(List.of()) : List.of(Path.of(notes)), output == null ? null : Path.of(output), given.contains("--plan"));
        try {
            long began = System.nanoTime();
            Cutter.Result result = cutter.run(Path.of(value(given, "--cut")), (step, part) -> {
            });
            Map<String, Object> summary = new LinkedHashMap<>();
            List<Map<String, Object>> cuts = new ArrayList<>(), keeps = new ArrayList<>();
            for (Cutter.Cut cut : result.cuts()) {
                cuts.add(Map.of("time", cut.time(), "clean", cut.seam().looksClean(), "jump", cut.seam().jump(), "movement", cut.seam().movement()));
            }
            for (Keep keep : result.keeps()) keeps.add(Map.of("from", keep.from, "to", keep.to, "speed", keep.speed, "place", keep.place));
            summary.put("cuts", cuts);
            summary.put("file", result.file().toString());
            summary.put("keeps", keeps);
            summary.put("length", result.length());
            summary.put("recorded", result.recorded());
            summary.put("start", result.start());
            summary.put("startsLate", result.startsLate());
            if (given.contains("--transcript")) summary.put("transcript", Transcript.save(result).toString());
            summary.put("took", (System.nanoTime() - began) / 1e9);
            out.println(new GsonBuilder().disableHtmlEscaping().create().toJson(summary));
            return 0;
        } catch (CutterException e) {
            out.println("error: " + e.getMessage());
        } catch (Exception e) {
            out.println("error: " + e);
            e.printStackTrace();
        }
        return 1;
    }

    private Main() {
    }
}
