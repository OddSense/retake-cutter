package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avcodec.AVCodec;
import org.bytedeco.ffmpeg.avcodec.AVCodecContext;
import org.bytedeco.ffmpeg.avcodec.AVPacket;
import org.bytedeco.ffmpeg.avformat.AVFormatContext;
import org.bytedeco.ffmpeg.avformat.AVStream;
import org.bytedeco.ffmpeg.avutil.AVDictionary;
import org.bytedeco.ffmpeg.avutil.AVDictionaryEntry;
import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.javacpp.BytePointer;

import java.nio.charset.StandardCharsets;
import java.nio.file.Path;

import static org.bytedeco.ffmpeg.global.avcodec.*;
import static org.bytedeco.ffmpeg.global.avformat.*;
import static org.bytedeco.ffmpeg.global.avutil.*;

/**
 * An opened recording with one of its tracks being read. FFmpeg is what makes this the same on every system, and lets it
 * read whatever the recorder made.
 */
final class Media implements AutoCloseable {
    static {
        av_log_set_level(Boolean.getBoolean("retake.log") ? AV_LOG_VERBOSE : AV_LOG_QUIET);
    }

    final AVFormatContext file;
    /** Where the recording's clock starts. Some kinds of files don't start at zero. */
    final double origin;
    AVStream track;
    AVCodecContext decoder;
    private double tick;
    private final AVPacket packet = av_packet_alloc();
    private final AVFrame frame = av_frame_alloc();
    private boolean draining, waiting;

    Media(Path path) throws CutterException {
        file = new AVFormatContext(null);
        if (avformat_open_input(file, name(path), null, null) < 0) throw CutterException.unreadable();
        if (avformat_find_stream_info(file, (AVDictionary) null) < 0) {
            close();
            throw CutterException.unreadable();
        }
        origin = file.start_time() == AV_NOPTS_VALUE ? 0 : file.start_time() / (double) AV_TIME_BASE;
    }

    /** FFmpeg wants names in UTF-8 on every system, and "file:" keeps it from taking part of a name for a web address. */
    static BytePointer name(Path path) {
        return new BytePointer(("file:" + path.toAbsolutePath() + "\0").getBytes(StandardCharsets.UTF_8));
    }

    /** Picks the track to read. The others get skipped. */
    void select(int index) {
        track = file.streams(index);
        tick = av_q2d(track.time_base());
        for (int i = 0; i < file.nb_streams(); i++) file.streams(i).discard(i == index ? AVDISCARD_DEFAULT : AVDISCARD_ALL);
    }

    void decode() throws CutterException {
        AVCodec codec = avcodec_find_decoder(track.codecpar().codec_id());
        if (codec == null) throw CutterException.unreadable();
        decoder = avcodec_alloc_context3(codec);
        avcodec_parameters_to_context(decoder, track.codecpar());
        decoder.pkt_timebase(track.time_base());
        decoder.thread_count(0);
        if (avcodec_open2(decoder, codec, (AVDictionary) null) < 0) throw CutterException.unreadable();
    }

    double seconds(long time) {
        return time * tick - origin;
    }

    /** Goes to the last place at or before {@code time} from where the track can be read. */
    void seek(double time) {
        long at = Math.round((time + origin) / tick);
        if (av_seek_frame(file, track.index(), at, AVSEEK_FLAG_BACKWARD) < 0) {
            // Nothing before it, or a file without a table of contents. The start always works.
            if (av_seek_frame(file, track.index(), Math.round(origin / tick), AVSEEK_FLAG_BACKWARD) < 0) av_seek_frame(file, -1, 0, AVSEEK_FLAG_BYTE);
        }
        if (decoder != null) avcodec_flush_buffers(decoder);
        draining = false;
        waiting = false;
    }

    /** Goes to where the next frame is the one that's up at {@code time}, or one from before it. */
    void open(double time, double start) {
        // Some files put frames after a starting point that belong before it. So if that one was too late, start earlier.
        for (double back = 0; ; back = back == 0 ? 1 : back * 4) {
            seek(time - back);
            waiting = frame() != null;
            if (waiting && time(frame) <= time + 1e-6) return;
            if (time - back <= start) break;
        }
        // In some files (.ts) a jump to the start lands behind the first full picture. Reading from the first byte never does.
        if (av_seek_frame(file, -1, 0, AVSEEK_FLAG_BYTE) < 0) seek(start);
        if (decoder != null) avcodec_flush_buffers(decoder);
        draining = false;
        waiting = false;
        waiting = frame() != null;
    }

    /** The track's next packet, or null at the end. Good until the next call. */
    AVPacket packet() {
        while (true) {
            av_packet_unref(packet);
            if (av_read_frame(file, packet) < 0) return null;
            if (packet.stream_index() == track.index()) return packet;
        }
    }

    static long time(AVPacket packet) {
        return packet.pts() == AV_NOPTS_VALUE ? packet.dts() : packet.pts();
    }

    /** The track's next frame or bit of sound, or null at the end. Good until the next call. */
    AVFrame frame() {
        if (waiting) {
            waiting = false;
            return frame;
        }
        while (true) {
            int got = avcodec_receive_frame(decoder, frame);
            if (got >= 0) {
                if (frame.best_effort_timestamp() == AV_NOPTS_VALUE) continue;
                return frame;
            }
            if (got != AVERROR_EAGAIN() || draining) return null;
            AVPacket next = packet();
            draining = next == null;
            // A damaged bit doesn't have to end everything. The frames after it are usually fine.
            avcodec_send_packet(decoder, next);
        }
    }

    double time(AVFrame frame) {
        return seconds(frame.best_effort_timestamp());
    }

    /** What FFmpeg or the system says went wrong. */
    static String error(int result) {
        byte[] text = new byte[256];
        av_strerror(result, text, text.length);
        String all = new String(text, StandardCharsets.UTF_8);
        return all.substring(0, Math.max(0, all.indexOf('\0')));
    }

    static String tag(AVDictionary tags, String name) {
        AVDictionaryEntry entry = av_dict_get(tags, name, null, AV_DICT_IGNORE_SUFFIX);
        return entry == null || entry.isNull() ? null : entry.value().getString(StandardCharsets.UTF_8);
    }

    @Override
    public void close() {
        av_frame_free(frame);
        av_packet_free(packet);
        if (decoder != null) avcodec_free_context(decoder);
        avformat_close_input(file);
    }
}
