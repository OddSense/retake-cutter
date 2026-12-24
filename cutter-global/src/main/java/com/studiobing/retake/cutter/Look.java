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

    /** How many cells the picture moved to the right and down until {@code next}. */
    double[] shift(Look next) {
        int w = Looker.FINE.across(), h = Looker.FINE.down();
        if (cells.length != w * h || next.cells.length != w * h) return new double[2];
        double[][] one = sums(cells, w, h), two = sums(next.cells, w, h);
        return new double[]{moved(one[0], two[0], 20), moved(one[1], two[1], 14)};
    }

    /** The average of every column and of every row, without the hand and the hotbar at the bottom. */
    private static double[][] sums(char[] cells, int w, int h) {
        double[] across = new double[w], down = new double[h * 7 / 10];
        for (int y = 0; y < down.length; y++) {
            for (int x = 0; x < w; x++) {
                across[x] += cells[y * w + x];
                down[y] += cells[y * w + x];
            }
        }
        for (int x = 0; x < w; x++) across[x] /= down.length * SCALE;
        for (int y = 0; y < down.length; y++) down[y] /= w * SCALE;
        return new double[][]{across, down};
    }

    private static double moved(double[] one, double[] two, int reach) {
        double[] off = new double[reach * 2 + 1];
        int best = 0;
        for (int n = 0; n < off.length; n++) {
            int by = n - reach, from = Math.max(0, -by), to = Math.min(one.length, one.length - by);
            double sum = 0;
            for (int i = from; i < to; i++) sum += (one[i] - two[i + by]) * (one[i] - two[i + by]);
            off[n] = sum / (to - from);
            if (off[n] < off[best]) best = n;
        }
        if (best == 0 || best == off.length - 1) return best - reach;
        // Between two cells, where a curve through the best one and its neighbors is lowest.
        double bend = off[best - 1] - 2 * off[best] + off[best + 1];
        return best - reach + (bend > 0 ? (off[best - 1] - off[best + 1]) / (2 * bend) : 0);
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
