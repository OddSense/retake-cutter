package com.studiobing.retake.cutter;

/** A piece of the recording to keep, exact to the frame. Seconds, counted like the recording's own frames. */
final class Keep {
    double from, to;
    /** The frame on screen at {@code from} can be older than that if the recorder skipped frames while nothing moved. */
    double firstFrame;
    /** Where it belongs in the new video, going by the game's own clock. See {@link Finder#placed}. */
    double place;
    /** Where its sound takes over. That's never missing, even if the first pictures are. */
    double soundFrom;
    /** Pictures of the new take in front of {@code from}, that looked like the saved one all over again. */
    double[] earlier = {};
    /** How the cut in front of this piece looks, or null for the first piece. */
    Seam seam;
    /** How fast the game was running, 1 being the usual. */
    double speed = 1;

    Keep(double from, double to, double firstFrame) {
        this.from = from;
        this.to = to;
        this.firstFrame = firstFrame;
        soundFrom = from;
    }

    void startAt(double time) {
        from = time;
        firstFrame = time;
        soundFrom = time;
        earlier = new double[0];
    }

    /** How long it is in the new video. */
    double length() {
        return (to - from) * speed;
    }

    /** Which moment of the recording belongs to one of the new video. */
    double moment(double time) {
        return Math.min(Math.max(from, from + (time - place) / speed), to);
    }

    Keep copy() {
        Keep copy = new Keep(from, to, firstFrame);
        copy.seam = seam;
        copy.place = place;
        copy.soundFrom = soundFrom;
        copy.earlier = earlier;
        copy.speed = speed;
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
