package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avcodec.AVCodec;
import org.bytedeco.ffmpeg.avcodec.AVCodecContext;
import org.bytedeco.ffmpeg.avcodec.AVCodecParameters;
import org.bytedeco.ffmpeg.avcodec.AVPacket;
import org.bytedeco.ffmpeg.avcodec.AVPacketSideData;
import org.bytedeco.ffmpeg.avformat.AVFormatContext;
import org.bytedeco.ffmpeg.avformat.AVIOContext;
import org.bytedeco.ffmpeg.avformat.AVStream;
import org.bytedeco.ffmpeg.avutil.AVDictionary;
import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.ffmpeg.avutil.AVRational;
import org.bytedeco.javacpp.BytePointer;
import org.bytedeco.javacpp.FloatPointer;

import java.nio.file.Path;
import java.util.ArrayList;
import java.util.List;
import java.util.function.DoubleConsumer;

import static org.bytedeco.ffmpeg.global.avcodec.*;
import static org.bytedeco.ffmpeg.global.avformat.*;
import static org.bytedeco.ffmpeg.global.avutil.*;

/**
 * Writes the kept pieces as one video: every frame straight from the recording, on an even beat, with the sound of the
 * same stretches underneath. The frames are copied (see {@link Splicer}) if the recording allows it, and otherwise all of
 * them are compressed anew.
 *
 * <p>Ordinary recordings become H.264, as that plays everywhere without installing anything. Only what H.264 can't hold,
 * more than 8 bits per color, becomes HEVC.
 */
final class Joiner {
    /** @param start where it starts in the new video, and {@code frames} how many it lasts */
    record Part(Keep keep, int start, int frames) {
    }

    /**
     * A piece of sound: where it starts in the recording and in the new video, and how long it is there. In seconds.
     *
     * @param speed how fast the game was running for it, 1 being the usual
     * @param cut   whether it comes after a cut. If not, only the speed changes, and the sound goes on where it was
     */
    record Sounding(double from, double length, double at, double speed, boolean cut) {
    }

    private final Recording recording;
    private final List<Part> parts = new ArrayList<>();
    private final int total;

    Joiner(Recording recording, List<Keep> keeps) {
        this.recording = recording;
        List<Keep> kept = keeps.stream().filter(keep -> keep.length() / recording.frame > 0.5).toList();
        // Each piece starts where the game's clock says, to the nearest frame, and the one before it lasts until then.
        // Rounding every place on its own keeps what's lost by it from adding up.
        int[] starts = new int[kept.size() + 1];
        for (int n = 0; n < kept.size(); n++) starts[n] = Math.max((int) Math.round(kept.get(n).place / recording.frame), n == 0 ? 0 : starts[n - 1] + 1);
        if (!kept.isEmpty()) starts[kept.size()] = starts[kept.size() - 1] + Math.max(1, (int) Math.round(kept.getLast().length() / recording.frame));
        for (int n = 0; n < kept.size(); n++) parts.add(new Part(kept.get(n), starts[n], starts[n + 1] - starts[n]));
        total = starts[kept.size()];
    }

    /** The sound follows the same clock, but it isn't tied to whole frames. */
    private List<Sounding> sounds() {
        double[] at = new double[parts.size() + 1];
        for (int n = 0; n < parts.size(); n++) {
            Keep keep = parts.get(n).keep;
            at[n] = Math.max(n == 0 ? 0 : at[n - 1], keep.place + (keep.soundFrom - keep.from) * keep.speed);
        }
        at[parts.size()] = Math.max(length(), at[Math.max(0, parts.size() - 1)]);
        List<Sounding> sounds = new ArrayList<>();
        for (int n = 0; n < parts.size(); n++) {
            Keep keep = parts.get(n).keep;
            sounds.add(new Sounding(keep.soundFrom, at[n + 1] - at[n], at[n], keep.speed, keep.seam != null));
        }
        return sounds;
    }

    double length() {
        return total * recording.frame;
    }

    /** Where every cut is in the new video. */
    List<Cutter.Cut> cuts() {
        return parts.stream().filter(part -> part.keep.seam != null).map(part -> new Cutter.Cut(part.start * recording.frame, part.keep.seam)).toList();
    }

    List<Cutter.Placed> placed() {
        return parts.stream().map(part -> new Cutter.Placed(part.keep, part.start * recording.frame)).toList();
    }

    void write(Path to, boolean mov, DoubleConsumer progress) throws CutterException {
        if (total == 0) throw CutterException.failed("There's nothing left to keep.");
        try {
            copy(to, mov, progress);
        } catch (CutterException e) {
            if (Boolean.getBoolean("retake.log")) System.err.println("Not copied: " + e.getMessage());
            compress(to, mov, progress);
        }
        progress.accept(1);
    }

    private void copy(Path to, boolean mov, DoubleConsumer progress) throws CutterException {
        try (Splicer splicer = new Splicer(recording, parts, total); Output output = new Output(to, mov)) {
            output.begin(splicer);
            splicer.write(new Splicer.Sink() {
                @Override
                public void write(AVPacket packet, long shown, long stored, long lasts) throws CutterException {
                    output.copied(packet, shown, stored, lasts);
                }

                @Override
                public void reached(int frame) throws CutterException {
                    output.soundUntil(frame * recording.frame);
                    progress.accept((double) frame / total);
                }
            });
            output.end();
        }
    }

    private void compress(Path to, boolean mov, DoubleConsumer progress) throws CutterException {
        try (Output output = new Output(to, mov); PictureStream pictures = new PictureStream(recording)) {
            pictures.start(parts.getFirst());
            output.begin(pictures.next());
            int n = 0;
            for (Part part : parts) {
                pictures.start(part);
                for (int i = 0; i < part.frames; i++) {
                    output.picture(pictures.next(), n++);
                    output.soundUntil(n * recording.frame);
                    if (n % 30 == 0) progress.accept((double) n / total);
                }
            }
            output.end();
        }
    }

    /** The file that's being written. */
    private final class Output implements AutoCloseable {
        private final AVFormatContext file = new AVFormatContext(null);
        private final AVPacket packet = av_packet_alloc();
        private final List<Sound> sounds = new ArrayList<>();
        private final Path path;
        private AVCodecContext video;
        private AVStream track;
        private Pixels converter;

        private final class Sound {
            private final SoundStream stream;
            private final AVCodecContext encoder;
            private final AVStream track;
            private final AVFrame frame = av_frame_alloc();
            private long written;
            private boolean ended;

            Sound(int from) throws CutterException {
                stream = new SoundStream(recording, from);
                AVCodec kind = avcodec_find_encoder(AV_CODEC_ID_AAC);
                encoder = avcodec_alloc_context3(kind);
                encoder.sample_rate(stream.rate);
                encoder.sample_fmt(AV_SAMPLE_FMT_FLTP);
                av_channel_layout_default(encoder.ch_layout(), stream.channels);
                encoder.bit_rate((stream.rate < 40000 ? 64_000L : 160_000L) * stream.channels);
                encoder.time_base(av_make_q(1, stream.rate));
                encoder.flags(encoder.flags() | AV_CODEC_FLAG_GLOBAL_HEADER);
                check(avcodec_open2(encoder, kind, (AVDictionary) null), "The sound can't be written.");
                track = avformat_new_stream(file, null);
                track.time_base(encoder.time_base());
                avcodec_parameters_from_context(track.codecpar(), encoder);
                sounds().forEach(stream::add);
            }

            void until(double time) throws CutterException {
                while (!ended && (double) written / stream.rate < time) {
                    float[][] samples = stream.next(encoder.frame_size());
                    ended = samples == null;
                    if (samples != null) {
                        av_frame_unref(frame);
                        frame.format(AV_SAMPLE_FMT_FLTP);
                        frame.sample_rate(stream.rate);
                        frame.nb_samples(samples[0].length);
                        av_channel_layout_default(frame.ch_layout(), stream.channels);
                        check(av_frame_get_buffer(frame, 0), "Out of memory.");
                        for (int c = 0; c < samples.length; c++) new FloatPointer(frame.data(c)).put(samples[c]);
                        frame.pts(written);
                        written += samples[0].length;
                    }
                    encode(encoder, ended ? null : frame, track);
                }
            }

            void close() {
                av_frame_free(frame);
                avcodec_free_context(encoder);
                stream.close();
            }
        }

        Output(Path path, boolean mov) throws CutterException {
            this.path = path;
            check(avformat_alloc_output_context2(file, null, new BytePointer(mov ? "mov" : "mp4"), Media.name(path)), "Out of memory.");
        }

        /** The first frame says what kind of picture it is. */
        void begin(AVFrame first) throws CutterException {
            // Macs compress video in hardware, and there this library's own way of doing it is very slow. Everywhere else its
            // own way is fast, looks better for the size, and doesn't depend on what graphics card there is.
            List<String> ways = new ArrayList<>();
            if (recording.deep) ways.addAll(Desk.MAC ? List.of("hevc_videotoolbox", "libx265") : List.of("libx265"));
            ways.addAll(Desk.MAC ? List.of("h264_videotoolbox", "libx264") : List.of("libx264"));
            for (String way : ways) if (video == null) video = encoder(way, first);
            if (video == null) throw CutterException.failed("This kind of picture can't be written.");
            if (first.format() != video.pix_fmt() || first.width() != video.width() || first.height() != video.height()) converter();
            AVRational beat = video.time_base();
            track = avformat_new_stream(file, null);
            track.time_base(beat);
            track.avg_frame_rate(video.framerate());
            avcodec_parameters_from_context(track.codecpar(), video);
            keepSideData();
            open();
        }

        /** For copying: the track is the recording's own. */
        void begin(Splicer splicer) throws CutterException {
            track = avformat_new_stream(file, null);
            splicer.describe(track.codecpar());
            track.time_base(av_make_q(recording.speed.seconds(), recording.speed.frames() * Splicer.PARTS));
            track.avg_frame_rate(av_make_q(recording.speed.frames(), recording.speed.seconds()));
            open();
        }

        private void open() throws CutterException {
            for (int from : recording.sounds) sounds.add(new Sound(from));
            AVIOContext io = new AVIOContext(null);
            check(avio_open(io, Media.name(path), AVIO_FLAG_WRITE), "It can't be saved in this folder.");
            file.pb(io);
            check(avformat_write_header(file, (AVDictionary) null), "It can't be saved.");
        }

        /** Returns null if that way of compressing doesn't work on this computer. */
        private AVCodecContext encoder(String way, AVFrame first) {
            AVCodec kind = avcodec_find_encoder_by_name(way);
            if (kind == null || kind.isNull()) return null;
            boolean hevc = kind.id() == AV_CODEC_ID_HEVC, hardware = way.endsWith("_videotoolbox"), rgb = Pixels.isRgb(first.format());
            AVCodecContext video = avcodec_alloc_context3(kind);
            video.width(recording.width & ~1);
            video.height(recording.height & ~1);
            video.pix_fmt(!hevc ? AV_PIX_FMT_YUV420P : hardware ? AV_PIX_FMT_P010LE : AV_PIX_FMT_YUV420P10LE);
            video.time_base(av_make_q(recording.speed.seconds(), recording.speed.frames()));
            video.framerate(av_make_q(recording.speed.frames(), recording.speed.seconds()));
            video.sample_aspect_ratio(first.sample_aspect_ratio());
            video.gop_size((int) Math.round(2 / recording.frame));
            video.color_range(!rgb && Pixels.isFull(first) ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG);
            video.colorspace(rgb ? AVCOL_SPC_BT709 : first.colorspace());
            video.color_primaries(first.color_primaries());
            video.color_trc(first.color_trc());
            video.chroma_sample_location(first.chroma_location());
            video.thread_count(0);
            video.flags(video.flags() | AV_CODEC_FLAG_GLOBAL_HEADER);
            if (hevc) video.codec_tag('h' | 'v' << 8 | 'c' << 16 | '1' << 24);
            // It gets compressed a second time, so it gets more room than the recording had.
            if (hardware) {
                video.bit_rate((long) Math.min(Math.max(recording.bitRate * 1.5, recording.width * recording.height / recording.frame * 0.2), 400e6));
                // Its frames that look ahead come out with times that no file can hold.
                video.max_b_frames(0);
                av_opt_set(video.priv_data(), "profile", hevc ? "main10" : "high", 0);
                av_opt_set(video.priv_data(), "allow_sw", "1", 0);
            } else {
                av_opt_set(video.priv_data(), "crf", hevc ? "17" : "16", 0);
                av_opt_set(video.priv_data(), "preset", hevc ? "veryfast" : "faster", 0);
                if (hevc) av_opt_set(video.priv_data(), "x265-params", "log-level=none", 0);
            }
            if (avcodec_open2(video, kind, (AVDictionary) null) >= 0) return video;
            avcodec_free_context(video);
            return null;
        }

        private Pixels converter() {
            if (converter == null) converter = new Pixels(video.pix_fmt(), video.width(), video.height(), video.color_range());
            return converter;
        }

        /** Which way is up, and how bright the brightest spots of an HDR recording are meant to be. */
        private void keepSideData() throws CutterException {
            try (Media source = new Media(recording.path)) {
                AVCodecParameters from = source.file.streams(recording.video).codecpar(), to = track.codecpar();
                for (int i = 0; i < from.nb_coded_side_data(); i++) {
                    AVPacketSideData one = from.coded_side_data().getPointer(i);
                    if (one.type() != AV_PKT_DATA_DISPLAYMATRIX && one.type() != AV_PKT_DATA_MASTERING_DISPLAY_METADATA && one.type() != AV_PKT_DATA_CONTENT_LIGHT_LEVEL) continue;
                    AVPacketSideData list = to.coded_side_data();
                    org.bytedeco.javacpp.IntPointer count = new org.bytedeco.javacpp.IntPointer(1).put(to.nb_coded_side_data());
                    AVPacketSideData made = av_packet_side_data_new(list == null ? new AVPacketSideData(null) : list, count, one.type(), one.size(), 0);
                    if (made == null || made.isNull()) continue;
                    byte[] data = new byte[(int) one.size()];
                    one.data().get(data);
                    made.data().put(data);
                    to.nb_coded_side_data(count.get());
                }
            }
        }

        void picture(AVFrame frame, int n) throws CutterException {
            // A recording can change its kind of picture halfway, for example when the game window was resized.
            if (converter != null || frame.format() != video.pix_fmt() || frame.width() != video.width() || frame.height() != video.height()) {
                frame = converter().turn(frame);
            }
            frame.pts(n);
            frame.duration(1);
            // Otherwise it's told to compress every frame the way the recorder did.
            frame.pict_type(AV_PICTURE_TYPE_NONE);
            frame.flags(frame.flags() & ~(AVFrame.AV_FRAME_FLAG_KEY | AVFrame.AV_FRAME_FLAG_INTERLACED));
            encode(video, frame, track);
        }

        void copied(AVPacket from, long shown, long stored, long lasts) throws CutterException {
            check(av_packet_ref(packet, from), "Out of memory.");
            packet.pts(shown);
            packet.dts(stored);
            packet.duration(lasts);
            av_packet_rescale_ts(packet, av_make_q(recording.speed.seconds(), recording.speed.frames() * Splicer.PARTS), track.time_base());
            packet.stream_index(track.index());
            packet.pos(-1);
            check(av_interleaved_write_frame(file, packet), "It can't be saved.");
        }

        void soundUntil(double time) throws CutterException {
            for (Sound sound : sounds) sound.until(time);
        }

        void end() throws CutterException {
            if (video != null) encode(video, null, track);
            soundUntil(Double.POSITIVE_INFINITY);
            check(av_write_trailer(file), "It can't be saved.");
            AVIOContext io = file.pb();
            file.pb(new AVIOContext(null));
            check(avio_closep(io), "It can't be saved.");
        }

        private void encode(AVCodecContext encoder, AVFrame frame, AVStream track) throws CutterException {
            check(avcodec_send_frame(encoder, frame), "This picture or sound can't be written.");
            while (true) {
                int got = avcodec_receive_packet(encoder, packet);
                if (got == AVERROR_EAGAIN() || got == AVERROR_EOF()) return;
                check(got, "This picture or sound can't be written.");
                if (packet.duration() == 0 && encoder == video) packet.duration(1);
                av_packet_rescale_ts(packet, encoder.time_base(), track.time_base());
                packet.stream_index(track.index());
                check(av_interleaved_write_frame(file, packet), "It can't be saved.");
            }
        }

        private static void check(int result, String why) throws CutterException {
            if (result < 0) throw CutterException.failed(why + " (" + Media.error(result) + ")");
        }

        @Override
        public void close() {
            sounds.forEach(Sound::close);
            if (converter != null) converter.close();
            if (video != null) avcodec_free_context(video);
            av_packet_free(packet);
            if (file.pb() != null && !file.pb().isNull()) avio_closep(file.pb());
            avformat_free_context(file);
        }
    }
}
