package com.studiobing.retake.cutter;

import java.util.List;

/**
 * A frame shrunk to a small grid of brightness, which is all that's needed to tell how much two frames differ.
 * Every cell is the average of hundreds of pixels, so the noise from video compression mostly cancels out.
 */
final class Look {
    /** Cells are stored this much larger than they are, to keep a bit of what's behind the decimal point. */
    static final int SCALE = 128;

    final double time;
    final char[] cells;
    /** The first one read in a stretch, so the one listed before it wasn't really the frame before it. */
    boolean first;

    Look(double time, char[] cells) {
        this.time = time;
        this.cells = cells;
    }

    /** How far apart two frames are, on average, out of 255. */
    double difference(Look other) {
        char[] a = cells, b = other.cells;
        int count = Math.min(a.length, b.length), sum = 0;
        for (int i = 0; i < count; i++) sum += Math.abs(a[i] - b[i]);
        return (double) sum / Math.max(1, a.length) / SCALE;
    }

    /** How many of them come before {@code time}, so the place of the first one at or after it. */
    static int before(List<Look> looks, double time) {
        int low = 0, high = looks.size();
        while (low < high) {
            int middle = (low + high) >>> 1;
            if (looks.get(middle).time >= time) high = middle; else low = middle + 1;
        }
        return low;
    }

    /** The place of the first one after {@code time}. */
    static int after(List<Look> looks, double time) {
        return before(looks, Math.nextUp(time));
    }
}
