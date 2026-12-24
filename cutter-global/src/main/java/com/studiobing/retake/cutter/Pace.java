package com.studiobing.retake.cutter;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;

/** How fast the game was running. In slow motion a recording is longer than what happened in it. */
final class Pace {
    /** From {@code at} on, until the next one. The speed is 1 at the usual 20 ticks a second. */
    record Change(double at, double speed) {
    }

    final List<Change> changes = new ArrayList<>();

    void sort() {
        changes.sort(Comparator.comparingDouble(Change::at));
    }

    Pace moved(double by) {
        Pace moved = new Pace();
        for (Change change : changes) moved.changes.add(new Change(change.at + by, change.speed));
        return moved;
    }

    double speed(double time) {
        double speed = 1;
        for (Change change : changes) if (change.at <= time) speed = change.speed;
        return speed;
    }

    /** How much time passed in the game from one moment to another. */
    double game(double from, double to) {
        if (from > to) return -game(to, from);
        double sum = 0, now = from, speed = speed(from);
        for (Change change : changes) {
            if (change.at <= from || change.at >= to) continue;
            sum += (change.at - now) * speed;
            now = change.at;
            speed = change.speed;
        }
        return sum + (to - now) * speed;
    }

    /** When that much time had passed in the game since {@code from}. */
    double time(double game, double from) {
        double left = game, now = from, speed = speed(from);
        for (Change change : changes) {
            if (change.at <= from) continue;
            if ((change.at - now) * speed >= left) break;
            left -= (change.at - now) * speed;
            now = change.at;
            speed = change.speed;
        }
        return now + left / speed;
    }
}
