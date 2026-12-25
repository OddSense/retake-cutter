package com.studiobing.retake.cutter;

import com.sun.jna.Function;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.concurrent.TimeUnit;

/** The few things every system does its own way. None of them is worth stopping for if it doesn't work. */
final class Desk {
    static final boolean MAC = System.getProperty("os.name").startsWith("Mac"), WINDOWS = System.getProperty("os.name").startsWith("Windows");

    private static final int CONTINUOUS = 0x80000000, SYSTEM_REQUIRED = 1;

    /** Whether the system is set to dark. */
    static boolean isDark() {
        if (MAC) return ask("defaults", "read", "-g", "AppleInterfaceStyle").contains("Dark");
        if (WINDOWS) return ask("reg", "query", "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", "/v", "AppsUseLightTheme").contains("0x0");
        return ask("gsettings", "get", "org.gnome.desktop.interface", "color-scheme").contains("dark")
                || ask("gsettings", "get", "org.gnome.desktop.interface", "gtk-theme").toLowerCase().contains("dark");
    }

    /** With whatever the system opens files like this one with. */
    static void open(Path file) {
        if (MAC) start("open", file.toString());
        else if (WINDOWS) start("rundll32", "url.dll,FileProtocolHandler", file.toString());
        else start("xdg-open", file.toString());
    }

    /** Opens the folder with the file selected. */
    static void show(Path file) {
        if (MAC) start("open", "-R", file.toString());
        else if (WINDOWS) start("explorer.exe", "/select,", file.toString());
        else {
            String address = file.toUri().toString().replace(",", "%2C");
            // Not every file manager knows this one, but every one can open a folder.
            if (run("dbus-send", "--session", "--print-reply", "--dest=org.freedesktop.FileManager1", "/org/freedesktop/FileManager1",
                    "org.freedesktop.FileManager1.ShowItems", "array:string:" + address, "string:") != 0) start("xdg-open", file.getParent().toString());
        }
    }

    /** A long recording takes minutes, and the computer shouldn't doze off during that. Close it on the thread that opened it. */
    static AutoCloseable stayAwake() {
        String own = String.valueOf(ProcessHandle.current().pid());
        if (WINDOWS) {
            try {
                Function set = Function.getFunction("kernel32", "SetThreadExecutionState");
                set.invokeInt(new Object[]{CONTINUOUS | SYSTEM_REQUIRED});
                return () -> set.invokeInt(new Object[]{CONTINUOUS});
            } catch (Throwable e) {
                return () -> {
                };
            }
        }
        // Both end by themselves if this app is gone.
        Process helper = MAC ? start("caffeinate", "-i", "-w", own)
                : start("systemd-inhibit", "--what=idle:sleep", "--who=Retake Cutter", "--why=Making a video", "tail", "--pid=" + own, "-f", "/dev/null");
        return () -> {
            if (helper != null) helper.destroy();
        };
    }

    private static Process start(String... command) {
        try {
            return new ProcessBuilder(command).redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.DISCARD).start();
        } catch (IOException e) {
            return null;
        }
    }

    private static int run(String... command) {
        Process process = start(command);
        try {
            return process != null && process.waitFor(3, TimeUnit.SECONDS) ? process.exitValue() : -1;
        } catch (InterruptedException e) {
            return -1;
        }
    }

    /** What a program answers, or nothing if there's no such program. */
    private static String ask(String... command) {
        Path answer = null;
        try {
            // Into a file, as reading straight from a program that hangs would hang this one too.
            answer = Files.createTempFile("retake-cutter", ".txt");
            Process process = new ProcessBuilder(List.of(command)).redirectErrorStream(true).redirectOutput(answer.toFile()).start();
            if (!process.waitFor(2, TimeUnit.SECONDS)) process.destroyForcibly();
            return new String(Files.readAllBytes(answer), StandardCharsets.ISO_8859_1);
        } catch (IOException | InterruptedException e) {
            return "";
        } finally {
            try {
                if (answer != null) Files.deleteIfExists(answer);
            } catch (IOException e) {
                // It's in the system's folder for things like this, which gets cleaned up anyway.
            }
        }
    }

    private Desk() {
    }
}
