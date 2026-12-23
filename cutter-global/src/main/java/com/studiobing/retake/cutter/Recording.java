package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avcodec.AVCodecParameters;
import org.bytedeco.ffmpeg.avcodec.AVPacket;
import org.bytedeco.ffmpeg.avformat.AVStream;
import org.bytedeco.ffmpeg.avutil.AVPixFmtDescriptor;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

import static org.bytedeco.ffmpeg.global.avformat.*;
import static org.bytedeco.ffmpeg.global.avcodec.*;
import static org.bytedeco.ffmpeg.global.avutil.*;

/** What the app knows about a recording. */
final class Recording {
    /** Frames per second, as a fraction. */
    record Speed(int frames, int seconds) {
        double frame() {
            return (double) seconds / frames;
        }

        private double off(double gap) {
            return Math.abs(frame() / gap - 1);
        }
    }

    private static final Speed[] SPEEDS = {new Speed(24000, 1001), new Speed(24, 1), new Speed(25, 1), new Speed(30000, 1001), new Speed(30, 1),
            new Speed(48, 1), new Speed(50, 1), new Speed(60000, 1001), new Speed(60, 1), new Speed(72, 1), new Speed(75, 1), new Speed(90, 1),
            new Speed(100, 1), new Speed(120000, 1001), new Speed(120, 1), new Speed(144, 1), new Speed(165, 1), new Speed(240, 1)};

    final Path path;
    final int video;
    final List<Integer> sounds = new ArrayList<>();
    final int width, height;
    /** Of everything in the file, per second. */
    final double bitRate;
    /** More than 8 bits per color. */
    final boolean deep;
    /** Where the picture starts and ends, in seconds. */
    final double start, end;
    final Speed speed;
    /** How long one frame lasts, in seconds. */
    final double frame;
    /** The dates written inside the file. */
    final List<String> dates = new ArrayList<>();

    Recording(Path path) throws CutterException {
        this.path = path;
        try (Media media = new Media(path)) {
            int picture = -1;
            for (int i = 0; i < media.file.nb_streams(); i++) {
                AVStream track = media.file.streams(i);
                AVCodecParameters kind = track.codecpar();
                boolean cover = (track.disposition() & AV_DISPOSITION_ATTACHED_PIC) != 0;
                if (kind.codec_type() == AVMEDIA_TYPE_VIDEO && !cover && picture < 0) picture = i;
                if (kind.codec_type() == AVMEDIA_TYPE_AUDIO && kind.sample_rate() > 0) sounds.add(i);
                note(Media.tag(track.metadata(), "creation_time"));
            }
            for (String name : new String[]{"com.apple.quicktime.creationdate", "creation_time", "date"}) note(Media.tag(media.file.metadata(), name));
            if (picture < 0) throw CutterException.unreadable();
            video = picture;
            media.select(video);
            AVCodecParameters kind = media.track.codecpar();
            width = kind.width();
            height = kind.height();
            bitRate = Math.max(kind.bit_rate(), media.file.bit_rate());
            AVPixFmtDescriptor pixels = av_pix_fmt_desc_get(kind.format());
            deep = pixels != null && !pixels.isNull() && pixels.comp(0).depth() > 8;
            if (width < 16 || height < 16) throw CutterException.unreadable();

            List<Double> times = new ArrayList<>();
            double first = Double.POSITIVE_INFINITY;
            while (times.size() < 3000) {
                AVPacket packet = media.packet();
                if (packet == null) break;
                if (Media.time(packet) == AV_NOPTS_VALUE || (packet.flags() & AV_PKT_FLAG_DISCARD) != 0) continue;
                times.add(media.seconds(Media.time(packet)));
                first = Math.min(first, times.getLast());
            }
            speed = measure(times);
            frame = speed.frame();
            start = first;
            end = end(media, Collections.max(times));
        }
    }

    private void note(String date) {
        if (date != null) dates.add(date);
    }

    /** The end written in the file can be a guess, or missing if the recorder crashed. The last frames know better. */
    private double end(Media media, double seen) {
        double end = seen;
        media.seek(1e7);
        AVPacket packet;
        while ((packet = media.packet()) != null) {
            if (Media.time(packet) == AV_NOPTS_VALUE || (packet.flags() & AV_PKT_FLAG_DISCARD) != 0) continue;
            double time = media.seconds(Media.time(packet)), last = media.seconds(Media.time(packet) + packet.duration());
            // Without skipped frames a frame lasts one frame. A longer one was up until the recording stopped.
            end = Math.max(end, Math.max(last, time + frame));
        }
        return end;
    }

    /**
     * Screen recorders skip frames while nothing moves, so the average speed says little. But every gap between two frames
     * is a whole number of frames long.
     */
    static Speed measure(List<Double> times) throws CutterException {
        Collections.sort(times);
        List<Double> gaps = new ArrayList<>();
        for (int i = 1; i < times.size(); i++) if (times.get(i) - times.get(i - 1) > 0.002) gaps.add(times.get(i) - times.get(i - 1));
        if (gaps.isEmpty()) throw CutterException.unreadable();
        Collections.sort(gaps);
        // Starts out with the shortest gaps, and takes in longer and longer ones: a single gap can't tell 60 from 59.94, but
        // many frames in a row can. Gaps of many seconds stay out, as nobody knows how many frames would have gone in there.
        double frame = gaps.get(gaps.size() * 15 / 100);
        for (double reach : new double[]{1.5, 2.5, 5, 20, 200}) {
            double sum = 0, count = 0;
            for (double gap : gaps) {
                if (gap >= frame * reach) break;
                sum += gap;
                count += Math.max(1, Math.round(gap / frame));
            }
            frame = sum / count;
        }
        double misfit = 0;
        int close = 0;
        for (double gap : gaps) {
            if (gap >= frame * 5) break;
            double part = gap / frame - Math.round(gap / frame);
            misfit += part * part;
            close++;
        }
        // Some recorders keep no beat at all. Then the most common gap comes closest.
        if (Math.sqrt(misfit / close) > 0.24) frame = gaps.get(gaps.size() / 2);
        // Whole speeds win a near tie: a recorder that says 60 rarely means 59.94.
        Speed best = null;
        for (Speed speed : SPEEDS) if (speed.seconds == 1 && (best == null || speed.off(frame) < best.off(frame))) best = speed;
        for (Speed speed : SPEEDS) if (speed.seconds != 1 && speed.off(frame) < 0.0004) return speed;
        return best;
    }
}
