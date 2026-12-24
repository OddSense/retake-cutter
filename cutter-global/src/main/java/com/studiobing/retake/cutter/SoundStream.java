package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avutil.AVChannelLayout;
import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.ffmpeg.swresample.SwrContext;
import org.bytedeco.javacpp.FloatPointer;
import org.bytedeco.javacpp.PointerPointer;

import java.util.ArrayList;
import java.util.List;

import static org.bytedeco.ffmpeg.global.avutil.*;
import static org.bytedeco.ffmpeg.global.swresample.*;

/**
 * The sound of the new video: the same stretches as the picture, with the joins blended over a hundredth of a second.
 * Cutting a sound wave dead makes a click even when both sides are the same sound.
 */
final class SoundStream implements AutoCloseable {
    private static final double BLEND = 0.010, SOFT_BLEND = 0.003;
    /** Some files round their times. Bits of sound closer together than this really belong right behind each other. */
    private static final double SLACK = 0.015;

    private record Part(double from, int samples, double speed, boolean cut) {
    }

    final int rate, channels;
    private final Media media;
    private final List<Part> parts = new ArrayList<>();
    private int part = -1, done;
    /** What the last piece would have gone on with. */
    private float[][] tail;
    /** Only for slow motion. */
    private Faster faster;

    private final SwrContext converter = new SwrContext(null);
    private final AVChannelLayout wanted = new AVChannelLayout();
    private int fromRate, fromFormat, fromChannels;
    /** The sample to hand out next, and the first one waiting. Counted from the start of the recording. */
    private long position, waitingFrom;
    private float[][] waiting;

    SoundStream(Recording recording, int track) throws CutterException {
        media = new Media(recording.path);
        media.select(track);
        media.decode();
        int own = media.track.codecpar().sample_rate();
        rate = own == 44100 || own == 32000 || own == 24000 || own == 22050 || own == 16000 ? own : 48000;
        // Every player understands stereo. Game sound is never more than that.
        channels = Math.min(Math.max(1, media.track.codecpar().ch_layout().nb_channels()), 2);
        av_channel_layout_default(wanted, channels);
    }

    void add(Joiner.Sounding piece) {
        // Rounded from the start of the video, so the sound can't slowly run away from the picture.
        int samples = (int) (Math.round((piece.at() + piece.length()) * rate) - Math.round(piece.at() * rate));
        parts.add(new Part(piece.from(), samples, piece.speed(), piece.cut()));
    }

    /** The next samples for each channel, or null at the end. Fewer than {@code count} only for the last ones. */
    float[][] next(int count) throws CutterException {
        float[][] result = new float[channels][count];
        int filled = 0;
        while (filled < count) {
            if (part < 0 || done >= parts.get(part).samples) {
                boolean soft = part + 1 < parts.size() && !parts.get(part + 1).cut;
                tail = part < 0 ? new float[channels][0] : fetch((int) ((soft ? SOFT_BLEND : BLEND) * rate));
                if (part + 1 >= parts.size()) break;
                part++;
                done = 0;
                go(parts.get(part));
                continue;
            }
            int take = Math.min(count - filled, parts.get(part).samples - done);
            float[][] samples = fetch(take);
            int blending = tail[0].length;
            for (int c = 0; c < channels; c++) {
                for (int i = done; i < Math.min(blending, done + take); i++) {
                    float fresh = (i + 0.5f) / blending;
                    samples[c][i - done] = samples[c][i - done] * fresh + tail[c][i] * (1 - fresh);
                }
                System.arraycopy(samples[c], 0, result[c], filled, take);
            }
            done += take;
            filled += take;
        }
        if (filled == 0) return null;
        if (filled < count) for (int c = 0; c < channels; c++) result[c] = java.util.Arrays.copyOf(result[c], filled);
        return result;
    }

    private void go(Part part) {
        double from = part.from * rate;
        faster = null;
        position = Math.round(from);
        if (part.speed != 1) {
            position = (long) Math.floor(from) - Faster.reach(part.speed);
            faster = new Faster(this::read, part.speed, from - position, channels);
        }
        waiting = null;
        // A little early, because compressed sound needs a run-up to decode right.
        media.seek(Math.max(0, (double) position / rate - 0.25));
        fromRate = 0;
    }

    private float[][] fetch(int count) throws CutterException {
        return faster == null ? read(count) : faster.read(count);
    }

    /** Silent where the recording has no sound. */
    private float[][] read(int count) throws CutterException {
        float[][] result = new float[channels][count];
        int filled = 0;
        while (filled < count) {
            if (waiting == null && !refill()) break;
            int have = waiting[0].length;
            long from = position + filled - waitingFrom;
            if (from < 0) {
                filled += (int) Math.min(-from, count - filled);
            } else if (from >= have) {
                if (!refill()) break;
            } else {
                int take = (int) Math.min(have - from, count - filled);
                for (int c = 0; c < channels; c++) System.arraycopy(waiting[c], (int) from, result[c], filled, take);
                filled += take;
            }
        }
        position += count;
        return result;
    }

    private boolean refill() throws CutterException {
        boolean follows = waiting != null;
        long expected = follows ? waitingFrom + waiting[0].length : 0;
        AVFrame frame;
        while ((frame = media.frame()) != null) {
            int samples = frame.nb_samples();
            if (samples <= 0) continue;
            if (frame.sample_rate() != fromRate || frame.format() != fromFormat || frame.ch_layout().nb_channels() != fromChannels) prepare(frame);
            long late = swr_get_delay(converter, rate);
            int room = swr_get_out_samples(converter, samples);
            try (FloatPointer space = new FloatPointer((long) room * channels); PointerPointer<FloatPointer> planes = new PointerPointer<>(channels)) {
                for (int c = 0; c < channels; c++) planes.put(c, space.getPointer((long) c * room));
                int got = swr_convert(converter, planes, room, frame.extended_data(), samples);
                if (got < 0) throw CutterException.failed("The sound can't be read.");
                if (got == 0) continue;
                float[][] fresh = new float[channels][got];
                for (int c = 0; c < channels; c++) space.position((long) c * room).get(fresh[c]);
                space.position(0);
                long from = Math.round(media.time(frame) * rate) - late;
                waitingFrom = follows && Math.abs(from - expected) < SLACK * rate ? expected : from;
                waiting = fresh;
                return true;
            }
        }
        waiting = null;
        return false;
    }

    private void prepare(AVFrame frame) throws CutterException {
        fromRate = frame.sample_rate();
        fromFormat = frame.format();
        fromChannels = frame.ch_layout().nb_channels();
        AVChannelLayout layout = frame.ch_layout();
        if (layout.order() == AV_CHANNEL_ORDER_UNSPEC) av_channel_layout_default(layout, fromChannels);
        swr_free(converter);
        if (swr_alloc_set_opts2(converter, wanted, AV_SAMPLE_FMT_FLTP, rate, layout, fromFormat, fromRate, 0, null) < 0 || swr_init(converter) < 0) {
            throw CutterException.failed("The sound can't be read.");
        }
    }

    @Override
    public void close() {
        swr_free(converter);
        media.close();
    }
}
