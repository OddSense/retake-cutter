package com.studiobing.retake.cutter;

/** Something that ends the job, with a message for the person using the app. */
final class CutterException extends Exception {
    enum Kind { UNREADABLE, NO_NOTES, NO_REWINDS, FAILED }

    final Kind kind;

    private CutterException(Kind kind, String message) {
        super(message);
        this.kind = kind;
    }

    static CutterException unreadable() {
        return new CutterException(Kind.UNREADABLE, "Not a video this app can read");
    }

    static CutterException noNotes() {
        return new CutterException(Kind.NO_NOTES, "No saves or rewinds found. Retake 0.34.0 or newer has to be running while recording.");
    }

    static CutterException noRewinds() {
        return new CutterException(Kind.NO_REWINDS, "No rewinds or slow motion found in this recording");
    }

    static CutterException failed(String why) {
        return new CutterException(Kind.FAILED, "Couldn't make the video. " + why);
    }
}
