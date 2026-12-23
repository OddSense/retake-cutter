package com.studiobing.retake.cutter;

/**
 * A stretch with the saves menu on screen. The game stands still for all of it.
 *
 * @param from The game drew the menu for the first time.
 * @param to   The game drew its first picture without it, or infinity if the menu was never closed.
 */
record Menu(double from, double to) {
    Menu moved(double by) {
        return new Menu(from + by, to + by);
    }
}
