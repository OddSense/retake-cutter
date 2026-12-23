package com.studiobing.retake.cutter;

/**
 * A stretch of the recording that belongs to the clean run.
 *
 * @param from The rewind it starts after, or null for the start of the recording.
 * @param to   The save it ends at, or null for the end of the recording.
 */
record Piece(Moment from, Moment to) {
}
