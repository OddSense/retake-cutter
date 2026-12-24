package com.studiobing.retake.cutter;

import java.util.Arrays;

/**
 * Slow motion's sound at its usual speed. The game played it slower and that much deeper, so playing it faster again gives
 * back exactly what it would have been. Every new sample lies somewhere between the recorded ones, and is put together from
 * all of those around it (a "windowed sinc"), without what's too high to be heard at this speed.
 */
final class Faster {
    interface Source {
        float[][] read(int count) throws CutterException;
    }

    /** How many samples of the new video each one takes into account, to either side. */
    private static final int WIDTH = 16, STEPS = 512;
    private static final double KEEPS = 0.94;
    /** The weight of a sample by how far away it is. */
    private static final float[] WEIGHTS = new float[WIDTH * STEPS + 2];

    static {
        for (int n = 0; n < WEIGHTS.length; n++) {
            double x = (double) n / STEPS, y = x * KEEPS * Math.PI, w = Math.PI * Math.min(1, x / WIDTH);
            WEIGHTS[n] = (float) ((n == 0 ? 1 : Math.sin(y) / y) * (0.42 + 0.5 * Math.cos(w) + 0.08 * Math.cos(2 * w)));
        }
    }

    static int reach(double speed) {
        return (int) Math.ceil(WIDTH / speed) + 1;
    }

    private final Source source;
    private final double speed, first;
    private final int channels;
    private long done;
    /** Recorded samples, and the number of the first one that's still there. */
    private float[][] near;
    private int nearFrom;

    /** @param first where the first new sample lies, counted from where the source starts */
    Faster(Source source, double speed, double first, int channels) {
        this.source = source;
        this.speed = speed;
        this.first = first;
        this.channels = channels;
        near = new float[channels][0];
    }

    float[][] read(int count) throws CutterException {
        float[][] result = new float[channels][count];
        if (count == 0) return result;
        double reach = WIDTH / speed;
        int start = (int) Math.ceil(place(0) - reach), end = (int) Math.floor(place(count - 1) + reach) + 1;
        int gone = Math.min(near[0].length, Math.max(0, start - nearFrom)), kept = near[0].length - gone;
        nearFrom += gone;
        int missing = Math.max(0, end - nearFrom - kept);
        float[][] fresh = source.read(missing);
        for (int c = 0; c < channels; c++) {
            float[] all = Arrays.copyOfRange(near[c], gone, gone + kept + missing);
            System.arraycopy(fresh[c], 0, all, kept, missing);
            near[c] = all;
        }
        for (int n = 0; n < count; n++) {
            double place = place(n);
            int from = (int) Math.ceil(place - reach), to = (int) Math.floor(place + reach);
            float sum = 0;
            for (int i = from; i <= to; i++) {
                float far = (float) (Math.abs(i - place) * speed) * STEPS;
                int cell = (int) far;
                float part = far - cell, weight = WEIGHTS[cell] * (1 - part) + WEIGHTS[cell + 1] * part;
                sum += weight;
                for (int c = 0; c < channels; c++) result[c][n] += near[c][i - nearFrom] * weight;
            }
            for (int c = 0; c < channels; c++) result[c][n] /= sum;
        }
        done += count;
        return result;
    }

    private double place(int n) {
        return first + (done + n) / speed;
    }
}
