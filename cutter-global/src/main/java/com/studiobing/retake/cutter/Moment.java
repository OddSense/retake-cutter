package com.studiobing.retake.cutter;

/**
 * One save or rewind that the mod noted while playing. Times are in seconds, on one shared clock.
 *
 * @param save    Saves have no other name that stays unique across worlds, so this is when the save was made.
 * @param time    The moment itself: the picture that was saved, or the game carrying on after a rewind.
 * @param shown   Rewinds only: when the saved picture came up. Earlier than {@code time} if the key was held.
 * @param pressed Rewinds only: when the key was pressed. The old picture stands still from here until {@code shown}.
 * @param resumed Saves only: when the game went on. Its own clock stood still in between. Infinite if it's from before
 *                Retake 0.39.0, where the clock went on, and for a short one since 0.40.0, where the game catches up on it
 *                by itself.
 * @param clock   Rewinds only: when the game's clock said the same as at the save. Everything between the save and this
 *                never happened, down to the millisecond.
 */
record Moment(boolean isRewind, String save, int number, double time, double shown, double pressed, double resumed, double clock) {
    Moment moved(double by) {
        return new Moment(isRewind, save, number, time + by, shown + by, pressed + by, resumed + by, clock + by);
    }

    boolean isSave() {
        return !isRewind;
    }

    /** Saves only: when the game went on, which was right away unless its clock stood still. */
    double goesOn() {
        return resumed == Double.POSITIVE_INFINITY ? time : resumed;
    }

    /** Whether this is the save that {@code rewind} went back to. */
    boolean isSaveOf(Moment rewind) {
        return !isRewind && save.equals(rewind.save) && time < rewind.time;
    }
}
