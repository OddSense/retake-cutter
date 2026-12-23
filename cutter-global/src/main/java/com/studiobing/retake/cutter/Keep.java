package com.studiobing.retake.cutter;

/** A piece of the recording to keep, exact to the frame. Seconds, counted like the recording's own frames. */
final class Keep {
    double from, to;
    /** The frame on screen at {@code from} can be older than that if the recorder skipped frames while nothing moved. */
    double firstFrame;
    /** How the cut in front of this piece looks, or null for the first piece. */
    Seam seam;

    Keep(double from, double to, double firstFrame) {
        this.from = from;
        this.to = to;
        this.firstFrame = firstFrame;
    }

    Keep copy() {
        Keep copy = new Keep(from, to, firstFrame);
        copy.seam = seam;
        return copy;
    }

    /**
     * @param jump     Difference between the last frame before the cut and the first one after it.
     * @param movement Difference between neighboring frames on either side of it, so what normal movement looks like here.
     */
    record Seam(double jump, double movement) {
        boolean looksClean() {
            return jump <= Math.max(movement * 2.5, 0) + 1;
        }
    }
}
