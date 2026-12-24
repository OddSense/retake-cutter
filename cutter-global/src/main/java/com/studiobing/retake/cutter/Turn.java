package com.studiobing.retake.cutter;

import java.util.Arrays;

/** Which way the camera pointed, frame by frame, for a few seconds. In degrees. */
record Turn(double[] times, double[] yaws, double[] pitches) {
    Turn moved(double by) {
        return new Turn(Arrays.stream(times).map(time -> time + by).toArray(), yaws, pitches);
    }

    /** How many degrees it turned in all. */
    double moved() {
        double sum = 0;
        for (int n = 1; n < times.length; n++) sum += Math.abs(yaws[n] - yaws[n - 1]) + Math.abs(pitches[n] - pitches[n - 1]);
        return sum;
    }

    double first() {
        return times[0];
    }

    double last() {
        return times[times.length - 1];
    }

    /** The last frame up to a moment, or -1 if the camera isn't noted there. */
    int at(double time) {
        int next = Arrays.binarySearch(times, Math.nextUp(time));
        if (next < 0) next = -next - 1;
        return next > 0 && next < times.length && times[next] - times[next - 1] < 0.1 ? next - 1 : -1;
    }
}
