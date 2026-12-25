package com.studiobing.retake.cutter;

import com.formdev.flatlaf.FlatDarkLaf;
import com.formdev.flatlaf.FlatLaf;
import com.formdev.flatlaf.FlatLightLaf;
import com.formdev.flatlaf.util.SystemFileChooser;

import javax.swing.*;
import java.awt.*;
import java.awt.datatransfer.StringSelection;
import java.awt.desktop.QuitStrategy;
import java.awt.event.WindowAdapter;
import java.awt.event.WindowEvent;
import java.io.File;
import java.io.IOException;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.net.URL;
import java.nio.file.Files;
import java.nio.file.InvalidPathException;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.prefs.Preferences;

/** The app's window, and the one job it does at a time. */
final class Window implements View.Actions {
    private static final String[] VIDEOS = {"mp4", "mov", "mkv", "m4v", "webm", "avi", "flv", "ts", "wmv"};
    private static final int REMEMBERED = 5;

    private final JFrame frame = new JFrame("Retake Cutter");
    private final View view = new View(this);
    private final Preferences memory = Preferences.userRoot().node("com/studiobing/retake/cutter");
    private Cutter job;
    private Path recording;

    static void launch(Path file) {
        if (Desk.MAC) {
            System.setProperty("apple.awt.application.name", "Retake Cutter");
            System.setProperty("apple.awt.application.appearance", "system");
        }
        boolean dark = Desk.isDark();
        SwingUtilities.invokeLater(() -> {
            FlatLaf.setup(dark ? new FlatDarkLaf() : new FlatLightLaf());
            Window window = new Window();
            if (file != null) window.open(file);
        });
    }

    private Window() {
        List<Image> icons = new ArrayList<>();
        for (int size : new int[]{16, 32, 48, 64, 128, 256}) {
            URL icon = Window.class.getResource("icon_" + size + ".png");
            if (icon != null) icons.add(new ImageIcon(icon).getImage());
        }
        frame.setIconImages(icons);
        frame.setContentPane(view);
        frame.setResizable(false);
        frame.pack();
        frame.setLocationRelativeTo(null);
        frame.setDefaultCloseOperation(WindowConstants.DO_NOTHING_ON_CLOSE);
        frame.addWindowListener(new WindowAdapter() {
            @Override
            public void windowClosing(WindowEvent event) {
                close();
            }
        });
        if (Desktop.isDesktopSupported()) {
            Desktop desktop = Desktop.getDesktop();
            // On a Mac, files dropped on the app's icon come in this way, and Cmd-Q goes past the window.
            if (desktop.isSupported(Desktop.Action.APP_OPEN_FILE)) desktop.setOpenFileHandler(e -> SwingUtilities.invokeLater(() -> open(e.getFiles().getFirst().toPath())));
            if (desktop.isSupported(Desktop.Action.APP_QUIT_STRATEGY)) desktop.setQuitStrategy(QuitStrategy.CLOSE_ALL_WINDOWS);
        }
        frame.setVisible(true);
    }

    private void close() {
        if (job != null) {
            Object[] options = {"Keep Going", "Stop"};
            int answer = JOptionPane.showOptionDialog(frame, "Stop making the video?", "Retake Cutter", JOptionPane.DEFAULT_OPTION, JOptionPane.PLAIN_MESSAGE,
                    null, options, options[0]);
            if (answer != 1) return;
        }
        frame.setVisible(false);
        if (job == null) System.exit(0);
        // The job cleans up after itself first, and then that closes the app.
        job.stop();
    }

    @Override
    public void choose() {
        SystemFileChooser chooser = new SystemFileChooser(memory.get("folder", null));
        chooser.setFileFilter(new SystemFileChooser.FileNameExtensionFilter("Videos", VIDEOS));
        if (chooser.showOpenDialog(frame) != SystemFileChooser.APPROVE_OPTION) return;
        File file = chooser.getSelectedFile();
        memory.put("folder", file.getParent());
        open(file.toPath());
    }

    /** For launchers this app doesn't know, or notes from another computer. */
    @Override
    public void chooseGame() {
        SystemFileChooser chooser = new SystemFileChooser();
        chooser.setDialogTitle("Choose Game Folder");
        chooser.setFileSelectionMode(SystemFileChooser.DIRECTORIES_ONLY);
        if (chooser.showOpenDialog(frame) != SystemFileChooser.APPROVE_OPTION) return;
        List<String> games = new ArrayList<>(List.of(chooser.getSelectedFile().toString()));
        for (Path known : games()) if (!games.contains(known.toString()) && games.size() < REMEMBERED) games.add(known.toString());
        for (int n = 0; n < games.size(); n++) memory.put("game" + n, games.get(n));
        if (recording != null) open(recording);
    }

    private List<Path> games() {
        List<Path> games = new ArrayList<>();
        for (int n = 0; n < REMEMBERED; n++) {
            String game = memory.get("game" + n, null);
            try {
                if (game != null) games.add(Path.of(game));
            } catch (InvalidPathException e) {
                // Left over from something else.
            }
        }
        return games;
    }

    @Override
    public void open(Path file) {
        if (job != null || !Files.isRegularFile(file)) return;
        recording = file;
        List<Path> games = games();
        Cutter cutter = new Cutter(GameFolders.notes(games), null, false);
        job = cutter;
        view.working("Finding the rewinds", 0);
        Thread worker = new Thread(() -> {
            Runnable ending;
            try (AutoCloseable awake = Desk.stayAwake()) {
                Cutter.Result result = cutter.run(file, this::show);
                ending = result == null ? null : () -> view.done(result);
            } catch (CutterException e) {
                ending = () -> view.failed(e.getMessage(), e.kind);
            } catch (Throwable e) {
                StringWriter details = new StringWriter();
                e.printStackTrace(new PrintWriter(details));
                String about = "Retake Cutter " + Window.class.getPackage().getImplementationVersion() + ", " + System.getProperty("os.name") + " "
                        + System.getProperty("os.version") + " " + System.getProperty("os.arch") + "\n" + details;
                ending = () -> view.broken(e instanceof IOException ? e.getMessage() : "", about);
            }
            Runnable end = ending;
            SwingUtilities.invokeLater(() -> {
                job = null;
                if (end == null || !frame.isVisible()) System.exit(0);
                end.run();
                attention();
            });
        }, "cutter");
        worker.start();
    }

    private void show(Cutter.Step step, double part) {
        SwingUtilities.invokeLater(() -> {
            if (job == null) return;
            switch (step) {
                case SEARCHING -> view.working("Finding the rewinds", part * 0.15);
                case MATCHING -> view.working("Matching the cuts", 0.15 + part * 0.1);
                case WRITING -> view.working("Making the video", 0.25 + part * 0.75);
            }
        });
    }

    private void attention() {
        if (frame.isActive() || !Taskbar.isTaskbarSupported()) return;
        Taskbar bar = Taskbar.getTaskbar();
        if (bar.isSupported(Taskbar.Feature.USER_ATTENTION_WINDOW)) bar.requestWindowUserAttention(frame);
        else if (bar.isSupported(Taskbar.Feature.USER_ATTENTION)) bar.requestUserAttention(true, false);
    }

    @Override
    public void play(Path video) {
        Desk.open(video);
    }

    @Override
    public Path save(Cutter.Result result) {
        try {
            return Transcript.save(result);
        } catch (IOException e) {
            JOptionPane.showMessageDialog(frame, "Transcript couldn't be saved", "Retake Cutter", JOptionPane.PLAIN_MESSAGE);
            return null;
        }
    }

    @Override
    public void read(Path transcript) {
        Desk.open(transcript);
    }

    @Override
    public void show(Path video) {
        Desk.show(video);
    }

    @Override
    public void copy(String details) {
        Toolkit.getDefaultToolkit().getSystemClipboard().setContents(new StringSelection(details), null);
    }
}
