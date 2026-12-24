package com.studiobing.retake.cutter;

/**
 * A stretch with the saves menu on screen. The game stands still for all of it.
 *
 * @param from  The game drew the menu for the first time.
 * @param to    The game drew its first picture without it, or infinity if the menu was never closed.
 * @param still How long the game's clock really stood still for it, or NaN if it's from before Retake 0.40.0.
 */
record Menu(double from, double to, double still) {
    Menu moved(double by) {
        return new Menu(from + by, to + by, still);
    }

    Menu stillFor(double seconds) {
        return new Menu(from, to, seconds);
    }
}
