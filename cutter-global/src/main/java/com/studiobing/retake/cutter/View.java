package com.studiobing.retake.cutter;

import javax.swing.*;
import javax.swing.border.EmptyBorder;
import java.awt.*;
import java.awt.datatransfer.DataFlavor;
import java.awt.datatransfer.Transferable;
import java.awt.dnd.DnDConstants;
import java.awt.dnd.DropTarget;
import java.awt.dnd.DropTargetAdapter;
import java.awt.dnd.DropTargetDragEvent;
import java.awt.dnd.DropTargetDropEvent;
import java.awt.dnd.DropTargetEvent;
import java.io.File;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;

/** What's inside the window. It only shows things, and says what was clicked or dropped. */
final class View extends JPanel {
    /** Everything the person can do. */
    interface Actions {
        void choose();

        void chooseGame();

        void open(Path file);

        void play(Path video);

        void show(Path video);

        /** Saves the transcript. Returns where, or null if that didn't work. */
        Path save(Cutter.Result result);

        void read(Path transcript);

        void copy(String details);
    }

    private static final int WIDTH = 440, HEIGHT = 380, EDGE = 16, TEXT = 340;

    private final Actions actions;
    private boolean outlined, over, busy;
    private JLabel step;
    private JProgressBar bar;

    View(Actions actions) {
        super(new GridBagLayout());
        this.actions = actions;
        setPreferredSize(new Dimension(WIDTH, HEIGHT));
        setBorder(new EmptyBorder(EDGE + 12, EDGE + 12, EDGE + 12, EDGE + 12));
        if (!GraphicsEnvironment.isHeadless()) new DropTarget(this, DnDConstants.ACTION_COPY_OR_MOVE, new Drops());
        idle();
    }

    boolean isBusy() {
        return busy;
    }

    void idle() {
        page(title("Drop a recording here"), gap(16), button("Choose…", actions::choose));
        outlined = true;
    }

    void working(String what, double part) {
        if (!busy) {
            step = title(what);
            bar = new JProgressBar(0, 1000);
            bar.setPreferredSize(new Dimension(260, bar.getPreferredSize().height));
            bar.setMaximumSize(bar.getPreferredSize());
            page(step, gap(16), bar);
            busy = true;
        }
        step.setText(what);
        bar.setValue((int) Math.round(part * 1000));
    }

    void failed(String why, CutterException.Kind kind) {
        JButton another = button("Choose Another…", actions::choose);
        if (kind == CutterException.Kind.NO_NOTES) page(text(why), gap(16), row(button("Choose Game Folder…", actions::chooseGame), another));
        else page(text(why), gap(16), another);
    }

    /** Something nobody expected. The details are for whoever has to fix it. */
    void broken(String why, String details) {
        page(text("Something went wrong. " + why), gap(16), row(button("Copy Details", () -> actions.copy(details)), button("Choose Another…", actions::choose)));
    }

    void done(Cutter.Result result) {
        List<Component> parts = new ArrayList<>(List.of(title("Clean run ready"), gap(4), quiet(clock(result.length()) + " kept from " + clock(result.recorded()))));
        if (result.startsLate()) {
            JLabel late = text("Starts partway in, at a save from before the recording");
            late.setForeground(warning());
            parts.addAll(List.of(gap(8), late));
        }
        if (!result.cuts().isEmpty()) parts.addAll(List.of(gap(14), cuts(result.cuts())));
        JButton play = button("Play", () -> actions.play(result.file()));
        JButton another = button("Choose Another…", actions::choose);
        another.putClientProperty("JButton.buttonType", "borderless");
        another.setForeground(UIManager.getColor("Component.linkColor"));
        parts.addAll(List.of(gap(16), row(button(Desk.MAC ? "Show in Finder" : "Show in Folder", () -> actions.show(result.file())), transcript(result), play), gap(6), another));
        page(parts.toArray(Component[]::new));
        if (getRootPane() != null) getRootPane().setDefaultButton(play);
    }

    /** Saves it, and opens it from then on. */
    private JButton transcript(Cutter.Result result) {
        JButton button = new JButton("Open Transcript");
        Dimension opens = button.getPreferredSize();
        button.setText("Save Transcript");
        Dimension saves = button.getPreferredSize();
        button.setPreferredSize(new Dimension(Math.max(opens.width, saves.width), saves.height));
        Path[] saved = {null};
        button.addActionListener(e -> {
            if (saved[0] != null && Files.exists(saved[0])) {
                actions.read(saved[0]);
                return;
            }
            saved[0] = actions.save(result);
            button.setText(saved[0] == null ? "Save Transcript" : "Open Transcript");
        });
        return button;
    }

    private JComponent cuts(List<Cutter.Cut> cuts) {
        JPanel list = new JPanel(new GridBagLayout());
        list.setBorder(new EmptyBorder(0, 12, 0, 12));
        GridBagConstraints at = new GridBagConstraints();
        at.insets = new Insets(6, 0, 6, 0);
        for (int n = 0; n < cuts.size(); n++) {
            Cutter.Cut cut = cuts.get(n);
            boolean clean = cut.seam().looksClean();
            at.gridy = n * 2;
            at.gridwidth = 1;
            at.fill = GridBagConstraints.NONE;
            at.gridx = 0;
            at.weightx = 1;
            at.anchor = GridBagConstraints.WEST;
            JLabel name = new JLabel("Cut " + (n + 1) + (clean ? "" : "*"));
            if (!clean) name.setForeground(warning());
            list.add(name, at);
            at.gridx = 1;
            at.weightx = 0;
            at.anchor = GridBagConstraints.EAST;
            list.add(new JLabel(clock(cut.time())), at);
            if (n + 1 == cuts.size()) break;
            at.gridy = n * 2 + 1;
            at.gridx = 0;
            at.gridwidth = 2;
            at.fill = GridBagConstraints.HORIZONTAL;
            Insets rows = at.insets;
            at.insets = new Insets(0, 0, 0, 0);
            list.add(new JSeparator(), at);
            at.insets = rows;
        }
        JScrollPane scroll = new JScrollPane(list, ScrollPaneConstants.VERTICAL_SCROLLBAR_AS_NEEDED, ScrollPaneConstants.HORIZONTAL_SCROLLBAR_NEVER);
        scroll.setBorder(null);
        scroll.getVerticalScrollBar().setUnitIncrement(12);
        scroll.setPreferredSize(new Dimension(TEXT + 30, Math.min(150, list.getPreferredSize().height)));
        // On a full page it may shrink this far. Without a limit it would lose all its height at once.
        scroll.setMinimumSize(new Dimension(TEXT + 30, Math.min(118, list.getPreferredSize().height)));
        JPanel all = new JPanel(new BorderLayout(0, 8));
        all.add(scroll);
        // Below the list and not in it, so it's there without scrolling.
        if (cuts.stream().anyMatch(cut -> !cut.seam().looksClean())) {
            JLabel note = new JLabel("*May be imperfect");
            note.setForeground(warning());
            note.setBorder(new EmptyBorder(0, 12, 0, 12));
            all.add(note, BorderLayout.SOUTH);
        }
        all.setMaximumSize(all.getPreferredSize());
        return all;
    }

    /** Replaces everything with these, one below the other. */
    private void page(Component... parts) {
        removeAll();
        outlined = false;
        busy = false;
        JPanel column = new JPanel();
        column.setOpaque(false);
        column.setLayout(new BoxLayout(column, BoxLayout.Y_AXIS));
        for (Component part : parts) {
            ((JComponent) part).setAlignmentX(CENTER_ALIGNMENT);
            column.add(part);
        }
        add(column);
        revalidate();
        repaint();
    }

    private static JComponent gap(int height) {
        return (JComponent) Box.createVerticalStrut(height);
    }

    private static JComponent row(JButton... buttons) {
        JPanel row = new JPanel(new FlowLayout(FlowLayout.CENTER, 8, 0));
        row.setOpaque(false);
        for (JButton button : buttons) row.add(button);
        row.setMaximumSize(row.getPreferredSize());
        return row;
    }

    private static JButton button(String name, Runnable action) {
        JButton button = new JButton(name);
        button.addActionListener(e -> action.run());
        return button;
    }

    private static JLabel title(String text) {
        JLabel label = new JLabel(text, SwingConstants.CENTER);
        label.putClientProperty("FlatLaf.styleClass", "h2");
        return label;
    }

    private static JLabel quiet(String text) {
        JLabel label = new JLabel(text, SwingConstants.CENTER);
        label.setForeground(UIManager.getColor("Label.disabledForeground"));
        return label;
    }

    /** Text that takes as many lines as it needs. */
    private static JLabel text(String text) {
        JLabel label = new JLabel("", SwingConstants.CENTER);
        String safe = text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;");
        label.setText("<html><div style='text-align:center'>" + safe + "</div></html>");
        // Text with line breaks only knows its height once it has been told how wide it may get.
        View.fit(label);
        return label;
    }

    private static void fit(JLabel label) {
        javax.swing.text.View inside = (javax.swing.text.View) label.getClientProperty(javax.swing.plaf.basic.BasicHTML.propertyKey);
        if (inside == null) return;
        int width = Math.min(TEXT, label.getPreferredSize().width);
        inside.setSize(width, 0);
        label.setPreferredSize(new Dimension(width, (int) Math.ceil(inside.getPreferredSpan(javax.swing.text.View.Y_AXIS))));
        label.setMaximumSize(label.getPreferredSize());
    }

    private static Color warning() {
        return UIManager.getLookAndFeelDefaults().getBoolean("laf.dark") ? new Color(0xFF9F0A) : new Color(0xC96A00);
    }

    static String clock(double time) {
        int s = (int) time;
        return s >= 3600 ? String.format("%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String.format("%d:%02d", s / 60, s % 60);
    }

    @Override
    protected void paintComponent(Graphics g) {
        super.paintComponent(g);
        if (!outlined && !over) return;
        Graphics2D g2 = (Graphics2D) g.create();
        g2.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
        g2.setRenderingHint(RenderingHints.KEY_STROKE_CONTROL, RenderingHints.VALUE_STROKE_PURE);
        g2.setColor(over ? UIManager.getColor("Component.focusColor") : UIManager.getColor("Component.borderColor"));
        g2.setStroke(outlined ? new BasicStroke(2, BasicStroke.CAP_BUTT, BasicStroke.JOIN_ROUND, 1, new float[]{7, 6}, 0) : new BasicStroke(2));
        g2.drawRoundRect(EDGE, EDGE, getWidth() - EDGE * 2, getHeight() - EDGE * 2, 28, 28);
        g2.dispose();
    }

    private final class Drops extends DropTargetAdapter {
        private void hover(boolean now) {
            if (over == now) return;
            over = now;
            repaint();
        }

        private void consider(DropTargetDragEvent event) {
            boolean fits = !busy && (event.isDataFlavorSupported(DataFlavor.javaFileListFlavor) || addresses(event.getCurrentDataFlavors()) != null);
            if (fits) event.acceptDrag(DnDConstants.ACTION_COPY);
            else event.rejectDrag();
            hover(fits);
        }

        @Override
        public void dragEnter(DropTargetDragEvent event) {
            consider(event);
        }

        @Override
        public void dragOver(DropTargetDragEvent event) {
            consider(event);
        }

        @Override
        public void dragExit(DropTargetEvent event) {
            hover(false);
        }

        @Override
        public void drop(DropTargetDropEvent event) {
            hover(false);
            if (busy) {
                event.rejectDrop();
                return;
            }
            event.acceptDrop(DnDConstants.ACTION_COPY);
            Path file = first(event.getTransferable());
            event.dropComplete(file != null);
            if (file != null) SwingUtilities.invokeLater(() -> actions.open(file));
        }

        /** Some Linux file managers only hand over a list of addresses. */
        private DataFlavor addresses(DataFlavor... flavors) {
            for (DataFlavor flavor : flavors) {
                if (flavor.isMimeTypeEqual("text/uri-list") && flavor.getRepresentationClass() == String.class) return flavor;
            }
            return null;
        }

        private Path first(Transferable dropped) {
            try {
                if (dropped.isDataFlavorSupported(DataFlavor.javaFileListFlavor)) {
                    List<?> files = (List<?>) dropped.getTransferData(DataFlavor.javaFileListFlavor);
                    if (!files.isEmpty()) return ((File) files.getFirst()).toPath();
                }
                DataFlavor flavor = addresses(dropped.getTransferDataFlavors());
                if (flavor == null) return null;
                for (String line : ((String) dropped.getTransferData(flavor)).split("\\R")) {
                    if (line.startsWith("file:")) return Path.of(URI.create(line.trim()));
                }
            } catch (Exception e) {
                // Whatever it was, it wasn't a file.
            }
            return null;
        }
    }
}
