package com.studiobing.retake.cutter;

import java.io.IOException;
import java.nio.file.DirectoryStream;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collection;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Set;

/** Finds the notes the mod left behind, in whichever game folder they are. */
final class GameFolders {
    private static final Path HOME = Path.of(System.getProperty("user.home"));

    /** Launchers that keep a folder of games, and what those are called below the place each system has for such things. */
    private static final String[] MANY = {"ModrinthApp/profiles", "com.modrinth.theseus/profiles", "PrismLauncher/instances", "PolyMC/instances",
            "multimc/instances", "MultiMC/instances", "ATLauncher/instances", "gdlauncher_carbon/data/instances", "gdlauncher_next/instances",
            ".technic/modpacks", "technic/modpacks", ".feather/user-mods"};

    /** @param chosen game folders the person picked by hand */
    static Collection<Path> notes(Collection<Path> chosen) {
        List<Path> games = new ArrayList<>();
        for (Path folder : chosen) {
            games.add(folder);
            // Picking the folder around the games, or one inside a game, is just as good.
            games.addAll(inside(folder));
            for (Path up = folder.getParent(); up != null; up = up.getParent()) games.add(up);
        }
        for (Path base : bases()) {
            games.add(base.resolve(".minecraft"));
            games.add(base.resolve("minecraft"));
            for (String launcher : MANY) games.addAll(inside(base.resolve(launcher)));
        }
        for (Path base : List.of(HOME, HOME.resolve("Documents"))) games.addAll(inside(base.resolve("curseforge/minecraft/Instances")));
        Set<Path> found = new LinkedHashSet<>();
        for (Path game : games) {
            for (String part : new String[]{"", "minecraft", ".minecraft", "instance"}) {
                Path notes = game.resolve(part).resolve("retake").resolve("takes");
                if (Files.isDirectory(notes)) found.add(notes.normalize());
            }
        }
        return found;
    }

    /** Where programs keep their things. */
    private static List<Path> bases() {
        List<Path> homes = new ArrayList<>(List.of(HOME)), bases = new ArrayList<>();
        add(homes, System.getenv("HOME"));
        add(bases, System.getenv("APPDATA"));
        add(bases, System.getenv("LOCALAPPDATA"));
        add(bases, System.getenv("XDG_DATA_HOME"));
        for (Path home : homes) {
            bases.addAll(List.of(home, home.resolve("Library/Application Support"), home.resolve(".local/share")));
            // Launchers installed as a Flatpak or Snap each have a home of their own.
            for (Path app : inside(home.resolve(".var/app"))) bases.addAll(List.of(app, app.resolve("data")));
            for (Path app : inside(home.resolve("snap"))) bases.addAll(List.of(app.resolve("common"), app.resolve("current")));
        }
        return bases;
    }

    private static void add(List<Path> bases, String path) {
        try {
            if (path != null && !path.isBlank()) bases.add(Path.of(path));
        } catch (InvalidPathException e) {
            // Somebody's settings are broken, but the others may still be right.
        }
    }

    private static List<Path> inside(Path folder) {
        List<Path> all = new ArrayList<>();
        if (!Files.isDirectory(folder)) return all;
        try (DirectoryStream<Path> entries = Files.newDirectoryStream(folder, Files::isDirectory)) {
            entries.forEach(all::add);
        } catch (IOException e) {
            // Not allowed in there.
        }
        return all;
    }

    private GameFolders() {
    }
}
