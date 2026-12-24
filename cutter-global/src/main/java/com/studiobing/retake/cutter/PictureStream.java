package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avutil.AVFrame;

import static org.bytedeco.ffmpeg.global.avutil.*;

/** Hands out the frames of one kept piece after another, one for every beat. */
final class PictureStream implements AutoCloseable {
    private final Recording recording;
    private final Media media;
    private AVFrame current = av_frame_alloc(), upcoming = av_frame_alloc();
    private boolean hasCurrent, hasUpcoming;
    private double upcomingTime;
    private Keep keep;
    private int start, n;

    PictureStream(Recording recording) throws CutterException {
        this.recording = recording;
        media = new Media(recording.path);
        media.select(recording.video);
        media.decode();
    }

    void start(Joiner.Part part) {
        keep = part.keep();
        start = part.start();
        n = 0;
        hasCurrent = false;
        media.open(Math.max(recording.start, Math.min(keep.from, keep.firstFrame)), recording.start);
        read();
    }

    AVFrame next() throws CutterException {
        // Half a frame of room, so a recorder that's a little early or late never makes one repeat or go missing. The last
        // one may have to stay up for longer, but what comes after it in the recording never shows.
        double moment = keep.speed == 1 ? keep.from + n * recording.frame : keep.moment((start + n) * recording.frame);
        double time = Math.min(moment + recording.frame / 2, keep.to - recording.frame * 0.48);
        n++;
        while (hasUpcoming && (upcomingTime <= time || !hasCurrent)) {
            AVFrame old = current;
            current = upcoming;
            upcoming = old;
            hasCurrent = true;
            read();
        }
        if (!hasCurrent) throw CutterException.failed("The recording has a gap.");
        return current;
    }

    private void read() {
        av_frame_unref(upcoming);
        hasUpcoming = false;
        AVFrame frame;
        while ((frame = media.frame()) != null) {
            double time = media.time(frame);
            // Reading starts with whatever was up before, and at a cut that belongs to the thrown away take.
            if (time <= keep.firstFrame - recording.frame / 8) continue;
            av_frame_ref(upcoming, frame);
            upcomingTime = time;
            hasUpcoming = true;
            return;
        }
    }

    @Override
    public void close() {
        av_frame_free(current);
        av_frame_free(upcoming);
        media.close();
    }
}
