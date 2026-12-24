package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avcodec.AVCodec;
import org.bytedeco.ffmpeg.avcodec.AVCodecContext;
import org.bytedeco.ffmpeg.avcodec.AVCodecParameters;
import org.bytedeco.ffmpeg.avcodec.AVPacket;
import org.bytedeco.ffmpeg.avutil.AVDictionary;
import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.javacpp.BytePointer;

import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;

import static org.bytedeco.ffmpeg.global.avcodec.*;
import static org.bytedeco.ffmpeg.global.avutil.*;

/**
 * Puts the new video together out of the recording's own compressed frames, so almost nothing gets compressed again.
 *
 * <p>A compressed frame only says what changed since the ones before it, so a copy can only start at a full picture, and
 * recorders put one in every second or few. What's between a cut and the next full picture is compressed anew, and
 * everything else is copied as it is: many times faster, and without losing any quality.
 *
 * <p>Both kinds of frames come with a description of how to read them (their "setup"). A video can hold more than one if
 * each has a number of its own, so the new frames get a number that the recording doesn't use.
 */
final class Splicer implements AutoCloseable {
    /** Times are counted finer than whole frames, because the order frames are stored in needs times in between. */
    static final int PARTS = 20;

    /** Where the finished frames go. Their times are in {@link #PARTS}. */
    interface Sink {
        void write(AVPacket packet, long shown, long stored, long lasts) throws CutterException;

        /** Everything up to this frame of the new video is written. */
        void reached(int frame) throws CutterException;
    }

    /** This recording can't be copied after all, so all of it has to be compressed anew. */
    private static CutterException cantCopy(String why) {
        return CutterException.failed(why);
    }

    /** One compressed frame. */
    private static final class Stored {
        final AVPacket packet;
        final double time;
        final boolean full, hidden;
        /** Which frame of the new video it becomes, or -1. */
        int slot = -1;

        Stored(AVPacket packet, double time, boolean full, boolean hidden) {
            this.packet = packet;
            this.time = time;
            this.full = full;
            this.hidden = hidden;
        }
    }

    private final Recording recording;
    private final List<Joiner.Part> parts;
    private final int total;
    private final Media source;
    private final AVCodecParameters kind;
    private final byte[] setup;
    private final int number;
    private byte[] ours;
    /** Only opened if something has to be compressed anew. */
    private Media pictures;

    /** Where in the kept pieces the frames that come next belong. */
    private int part, lastSlot = -1;
    private boolean begun;

    Splicer(Recording recording, List<Joiner.Part> parts, int total) throws CutterException {
        this.recording = recording;
        this.parts = parts;
        this.total = total;
        source = new Media(recording.path);
        boolean fine = false;
        try {
            source.select(recording.video);
            kind = source.track.codecpar();
            if (kind.codec_id() != AV_CODEC_ID_H264 || kind.format() != AV_PIX_FMT_YUV420P && kind.format() != AV_PIX_FMT_YUVJ420P) throw cantCopy("Not H.264");
            if ((kind.width() | kind.height()) % 2 != 0 || kind.extradata_size() < 8) throw cantCopy("No setup");
            setup = new byte[kind.extradata_size()];
            kind.extradata().get(setup);
            List<byte[]> sets = sets(setup);
            if (sets == null || sets.size() > 20) throw cantCopy("Unknown setup");
            int free = 1;
            for (byte[] set : sets) if ((set[0] & 31) == 7) free = Math.max(free, number(set) + 1);
            if (free > 31) throw cantCopy("No number left");
            number = free;
            AVCodecContext trial = encoder();
            ours = setup(trial);
            avcodec_free_context(trial);
            if (sets(ours) == null) throw cantCopy("Unknown setup of our own");
            fine = true;
        } finally {
            if (!fine) source.close();
        }
    }

    /** What the new video's track is like: the recording's, with both setups. */
    void describe(AVCodecParameters to) {
        avcodec_parameters_copy(to, kind);
        byte[] both = both(setup, ours);
        av_free(to.extradata());
        BytePointer data = new BytePointer(av_mallocz(both.length + AV_INPUT_BUFFER_PADDING_SIZE));
        data.put(both);
        to.extradata(data);
        to.extradata_size(both.length);
        to.codec_tag(0);
    }

    // ================================================================ reading

    private List<Stored> waiting;
    private AVPacket upcoming;
    private long held;

    /** From one full picture up to the next. */
    private List<Stored> raw() throws CutterException {
        List<Stored> group = new ArrayList<>();
        while (true) {
            AVPacket packet = upcoming;
            upcoming = null;
            if (packet == null) {
                AVPacket next = source.packet();
                if (next == null) return group.isEmpty() ? null : group;
                packet = av_packet_clone(next);
            }
            boolean full = (packet.flags() & AV_PKT_FLAG_KEY) != 0 && isFull(packet);
            if (full && !group.isEmpty()) {
                upcoming = packet;
                return group;
            }
            if (!full && group.isEmpty() || Media.time(packet) == AV_NOPTS_VALUE) {
                av_packet_free(packet);
                continue;
            }
            held += packet.size();
            // Nobody records like this, but then all of it would have to fit into memory.
            if (held > 1_500_000_000L) throw cantCopy("Too few full pictures");
            group.add(new Stored(packet, source.seconds(Media.time(packet)), full, (packet.flags() & AV_PKT_FLAG_DISCARD) != 0));
        }
    }

    /** Frames that need nothing from outside, or null at the end. */
    private List<Stored> group() throws CutterException {
        List<Stored> group = waiting != null ? waiting : raw();
        waiting = null;
        if (group == null) return null;
        while (true) {
            waiting = raw();
            if (waiting == null) return group;
            // With some recorders, frames stored after a full picture still belong before it. Copying can't start there.
            double start = waiting.getFirst().time;
            boolean apart = group.stream().allMatch(s -> s.time < start) && waiting.stream().allMatch(s -> s.time >= start);
            if (apart) return group;
            group.addAll(waiting);
            waiting = null;
        }
    }

    private void free(List<Stored> group) {
        if (group == null) return;
        for (Stored stored : group) {
            held -= stored.packet.size();
            av_packet_free(stored.packet);
        }
    }

    private void seek(double time) throws CutterException {
        for (double back = 0; ; back = back == 0 ? 1 : back * 4) {
            free(waiting);
            waiting = null;
            if (upcoming != null) av_packet_free(upcoming);
            upcoming = null;
            source.seek(time - back);
            waiting = raw();
            if (waiting != null && waiting.getFirst().time <= time + 1e-6 || time - back <= recording.start) return;
        }
    }

    /** Whether nothing after this frame needs anything from before it. Some files call other frames full, too. */
    private static boolean isFull(AVPacket packet) {
        BytePointer data = packet.data();
        for (long at = 0; at + 5 <= packet.size(); ) {
            long size = (data.get(at) & 0xFFL) << 24 | (data.get(at + 1) & 0xFF) << 16 | (data.get(at + 2) & 0xFF) << 8 | data.get(at + 3) & 0xFF;
            int type = data.get(at + 4) & 31;
            if (type >= 1 && type <= 5) return type == 5;
            at += 4 + size;
        }
        return false;
    }

    // ================================================================ the whole video

    void write(Sink sink) throws CutterException {
        this.sink = sink;
        double end = Double.NEGATIVE_INFINITY;
        boolean first = true;
        while (part < parts.size()) {
            double needed = parts.get(part).keep().firstFrame;
            if (first || !begun && needed > end + 1.5) {
                seek(needed);
                first = false;
            }
            List<Stored> group = group();
            if (group == null) break;
            try {
                List<Stored> shown = new ArrayList<>(group);
                shown.sort(Comparator.comparingDouble(s -> s.time));
                end = shown.getLast().time;
                List<Stored> seen = shown.stream().filter(s -> !s.hidden).toList();
                for (int n = 0; n < seen.size(); n++) seen.get(n).slot = slot(seen.get(n).time, n + 1 < seen.size() ? seen.get(n + 1).time : upNext());
                int copied = copyable(group, shown);
                if (copied > 0) {
                    finishAnew();
                    List<Stored> copies = group.subList(0, copied);
                    emit(copies.stream().map(s -> s.packet).toList(), copies.stream().mapToInt(s -> s.slot).toArray());
                }
                anew(shown.stream().skip(copied).filter(s -> s.slot >= 0).toList());
                sink.reached(slots);
            } finally {
                // The last ones are still waiting to be written.
                List<Stored> done = new ArrayList<>(group);
                held -= done.stream().mapToLong(s -> s.packet.size()).sum();
                for (Stored stored : done) if (lastBatch == null || !lastBatch.packets.contains(stored.packet)) av_packet_free(stored.packet);
            }
        }
        finishAnew();
        flush(total);
        if (firstSlot != 0) throw cantCopy("The first frame is missing");
    }

    /** When the first picture after this group comes up. */
    private double upNext() {
        if (waiting == null) return Double.POSITIVE_INFINITY;
        return waiting.stream().filter(s -> !s.hidden).mapToDouble(s -> s.time).min().orElse(Double.POSITIVE_INFINITY);
    }

    /**
     * Which frame of the new video the next frame of the recording becomes, or -1 if it's not in there.
     *
     * @param next when the one after it comes up
     */
    private int slot(double time, double next) {
        double frame = recording.frame;
        while (part < parts.size()) {
            Joiner.Part here = parts.get(part);
            Keep keep = here.keep();
            if (!begun && time <= keep.firstFrame - frame / 8) return -1;
            // Only the speed changes there, and the picture from before is still up.
            boolean stays = part > 0 && keep.seam == null && keep.firstFrame < keep.from - frame / 2;
            double end = keep.to - frame * 0.48;
            if (keep.speed != 1 && time < end) {
                // Whichever picture is nearest to the moment that each frame of the new video stands for. Most are nearest
                // to none.
                int slot = begun || stays ? nearest(here, time) : here.start();
                begun = true;
                if (next < end) return slot < Math.min(here.start() + here.frames(), nearest(here, next)) ? slot : -1;
                if (slot < here.start() + here.frames()) return slot;
                // Too late for this piece, but the next one may start out with it.
                Joiner.Part after = part + 1 < parts.size() ? parts.get(part + 1) : null;
                return after != null && after.keep().seam == null && next > after.keep().from + frame / 2 ? after.start() : -1;
            }
            // The recorder's times wobble by a few milliseconds. On an even beat, every frame gets its own turn.
            int slot = Math.max(lastSlot + 1, (int) Math.round((time - keep.from) / frame - 0.02));
            if (keep.speed == 1 && slot < here.frames() && time < end) {
                lastSlot = slot;
                // The first one may have come up before the piece starts, but it's there from its first moment on.
                if (!begun && !stays) slot = 0;
                begun = true;
                return here.start() + slot;
            }
            part++;
            begun = false;
            lastSlot = -1;
        }
        return -1;
    }

    /** The first frame of the new video that this picture could be nearest to. */
    private int nearest(Joiner.Part part, double time) {
        double frame = recording.frame, place = part.keep().place + (time - frame / 2 - part.keep().from) * part.keep().speed;
        return Math.max(part.start(), (int) Math.ceil(place / frame - 1e-6));
    }

    /** How many frames of a group can be copied: as far as everything stored up to there is also shown by then. */
    private static int copyable(List<Stored> group, List<Stored> shown) {
        if (!group.getFirst().full) return 0;
        int count = 0, reach = -1;
        for (int i = 0; i < group.size() && group.get(i).slot >= 0; i++) {
            reach = Math.max(reach, shown.indexOf(group.get(i)));
            if (reach == i) count = i + 1;
        }
        return count > 8 ? count : 0;
    }

    // ================================================================ writing

    private record Batch(List<AVPacket> packets, int[] slots, long[] stored) {
    }

    private Sink sink;
    private Batch lastBatch;
    private long before = -1;
    private int firstSlot = -1, slots;

    /** Hands frames on, in the order they're stored. How long the last of them stays up only shows with the next ones. */
    private void emit(List<AVPacket> packets, int[] slots) throws CutterException {
        if (packets.isEmpty()) return;
        int least = Arrays.stream(slots).min().orElseThrow();
        flush(least);
        if (firstSlot < 0) firstSlot = least;
        this.slots = Arrays.stream(slots).max().orElseThrow() + 1;
        // A frame has to be stored before it's shown, and before every frame after it. So each one is stored at the time
        // the earliest frame from there on is shown, and those that share one are spread out in front of it.
        long[] due = Arrays.stream(slots).mapToLong(slot -> (long) slot * PARTS).toArray(), stored = new long[due.length];
        for (int i = due.length - 2; i >= 0; i--) due[i] = Math.min(due[i], due[i + 1]);
        for (int i = 0; i < due.length; ) {
            int end = i;
            while (end + 1 < due.length && due[end + 1] == due[i]) end++;
            for (int n = i; n <= end; n++) {
                int left = end - n;
                stored[n] = left == 0 ? due[i] : Math.max(before + 1, due[i] - left * Math.max(1, Math.min(PARTS / 2, (due[i] - before) / (end - i + 1))));
                before = stored[n];
            }
            i = end + 1;
        }
        lastBatch = new Batch(packets, slots, stored);
    }

    private void flush(int next) throws CutterException {
        Batch batch = lastBatch;
        if (batch == null) return;
        lastBatch = null;
        int[] order = Arrays.stream(batch.slots).sorted().toArray();
        try {
            for (int i = 0; i < batch.slots.length; i++) {
                int at = Arrays.binarySearch(order, batch.slots[i]);
                int until = at + 1 < order.length ? order[at + 1] : next;
                sink.write(batch.packets.get(i), (long) batch.slots[i] * PARTS, batch.stored[i], (long) (until - batch.slots[i]) * PARTS);
            }
        } finally {
            batch.packets.forEach(org.bytedeco.ffmpeg.global.avcodec::av_packet_free);
        }
    }

    // ================================================================ compressing

    private AVCodecContext encoder;
    private final List<AVPacket> made = new ArrayList<>();
    private final List<Integer> madeSlots = new ArrayList<>();

    private AVCodecContext encoder() throws CutterException {
        AVCodec x264 = avcodec_find_encoder_by_name("libx264");
        if (x264 == null || x264.isNull()) throw cantCopy("No encoder");
        AVCodecContext video = avcodec_alloc_context3(x264);
        video.width(kind.width());
        video.height(kind.height());
        video.pix_fmt(kind.format());
        video.time_base(av_make_q(recording.speed.seconds(), recording.speed.frames()));
        video.framerate(av_make_q(recording.speed.frames(), recording.speed.seconds()));
        video.sample_aspect_ratio(kind.sample_aspect_ratio());
        video.color_range(kind.color_range());
        video.colorspace(kind.color_space());
        video.color_primaries(kind.color_primaries());
        video.color_trc(kind.color_trc());
        video.chroma_sample_location(kind.chroma_location());
        video.gop_size((int) Math.round(2 / recording.frame));
        video.thread_count(0);
        video.flags(video.flags() | AV_CODEC_FLAG_GLOBAL_HEADER);
        av_opt_set(video.priv_data(), "crf", "15", 0);
        av_opt_set(video.priv_data(), "preset", "faster", 0);
        av_opt_set(video.priv_data(), "x264-params", "annexb=0:sps-id=" + number, 0);
        if (avcodec_open2(video, x264, (AVDictionary) null) >= 0) return video;
        avcodec_free_context(video);
        throw cantCopy("The encoder doesn't work");
    }

    private void anew(List<Stored> frames) throws CutterException {
        if (frames.isEmpty()) return;
        if (pictures == null) {
            pictures = new Media(recording.path);
            pictures.select(recording.video);
            pictures.decode();
        }
        if (encoder == null) {
            encoder = encoder();
            if (!Arrays.equals(setup(encoder), ours)) throw cantCopy("The setup changed");
        }
        pictures.open(frames.getFirst().time, recording.start);
        int n = 0;
        AVFrame frame;
        while (n < frames.size() && (frame = pictures.frame()) != null) {
            double time = pictures.time(frame), due = frames.get(n).time;
            if (time < due - 1e-5) continue;
            if (time > due + 1e-5) break;
            if (frame.format() != kind.format() || frame.width() != kind.width() || frame.height() != kind.height()) throw cantCopy("The picture changes size");
            frame.pts(frames.get(n).slot);
            frame.duration(1);
            // Otherwise it's told to compress every frame the way the recorder did.
            frame.pict_type(AV_PICTURE_TYPE_NONE);
            frame.flags(frame.flags() & ~(AVFrame.AV_FRAME_FLAG_KEY | AVFrame.AV_FRAME_FLAG_INTERLACED));
            encode(frame);
            n++;
        }
        if (n < frames.size()) throw cantCopy("Part of the recording can't be read");
    }

    private void encode(AVFrame frame) throws CutterException {
        if (avcodec_send_frame(encoder, frame) < 0) throw cantCopy("The video can't be compressed");
        while (true) {
            AVPacket packet = av_packet_alloc();
            int got = avcodec_receive_packet(encoder, packet);
            if (got >= 0) {
                made.add(packet);
                madeSlots.add((int) packet.pts());
                continue;
            }
            av_packet_free(packet);
            if (got == AVERROR_EAGAIN() || got == AVERROR_EOF()) return;
            throw cantCopy("The video can't be compressed");
        }
    }

    /** Before anything is copied again, everything compressed so far has to be complete. */
    private void finishAnew() throws CutterException {
        if (encoder == null) return;
        encode(null);
        avcodec_free_context(encoder);
        encoder = null;
        List<AVPacket> packets = List.copyOf(made);
        int[] slots = madeSlots.stream().mapToInt(slot -> slot).toArray();
        made.clear();
        madeSlots.clear();
        emit(packets, slots);
    }

    // ================================================================ setups

    private static byte[] setup(AVCodecContext encoder) {
        byte[] setup = new byte[encoder.extradata_size()];
        if (setup.length > 0) encoder.extradata().get(setup);
        return setup;
    }

    /** The parts of a setup, or null if it's not of the kind that's in video files. */
    private static List<byte[]> sets(byte[] setup) {
        // Frame sizes have to be written with four bytes each, like ours.
        if (setup.length < 7 || setup[0] != 1 || (setup[4] & 3) != 3) return null;
        int profile = setup[1] & 0xFF;
        if (profile != 66 && profile != 77 && profile != 88 && profile != 100) return null;
        List<byte[]> sets = new ArrayList<>();
        int at = 5;
        for (int round = 0; round < 2; round++) {
            if (at >= setup.length) return null;
            int count = round == 0 ? setup[at] & 31 : setup[at] & 0xFF;
            at++;
            for (int i = 0; i < count; i++) {
                if (at + 2 > setup.length) return null;
                int size = (setup[at] & 0xFF) << 8 | setup[at + 1] & 0xFF;
                at += 2;
                if (size < 4 || at + size > setup.length) return null;
                sets.add(Arrays.copyOfRange(setup, at, at + size));
                at += size;
            }
        }
        return sets;
    }

    /** The number a set of the first kind goes by: how many zero bits there are says how long it is. */
    private static int number(byte[] set) {
        int at = 32, zeros = 0;
        while (at < set.length * 8 && bit(set, at) == 0 && zeros < 16) {
            at++;
            zeros++;
        }
        int value = 0;
        for (int i = 0; i <= zeros && at + i < set.length * 8; i++) value = value << 1 | bit(set, at + i);
        return value - 1;
    }

    private static int bit(byte[] data, int at) {
        return data[at / 8] >> 7 - at % 8 & 1;
    }

    private static byte[] both(byte[] one, byte[] two) {
        List<byte[]> first = new ArrayList<>(), second = new ArrayList<>();
        for (byte[] setup : new byte[][]{one, two}) for (byte[] set : sets(setup)) ((set[0] & 31) == 7 ? first : second).add(set);
        // What a player has to be able to handle is the higher of the two.
        int profile = Math.max(one[1] & 0xFF, two[1] & 0xFF), level = Math.max(one[3] & 0xFF, two[3] & 0xFF);
        java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
        out.write(1);
        out.write(profile);
        out.write(profile == (one[1] & 0xFF) ? one[2] : two[2]);
        out.write(level);
        out.write(0xFF);
        out.write(0xE0 | first.size());
        for (byte[] set : first) write(out, set);
        out.write(second.size());
        for (byte[] set : second) write(out, set);
        // Ordinary colors, eight bits each.
        if (profile == 100) for (int b : new int[]{0xFD, 0xF8, 0xF8, 0}) out.write(b);
        return out.toByteArray();
    }

    private static void write(java.io.ByteArrayOutputStream out, byte[] set) {
        out.write(set.length >> 8);
        out.write(set.length);
        out.writeBytes(set);
    }

    @Override
    public void close() {
        free(waiting);
        if (upcoming != null) av_packet_free(upcoming);
        if (lastBatch != null) lastBatch.packets.forEach(org.bytedeco.ffmpeg.global.avcodec::av_packet_free);
        made.forEach(org.bytedeco.ffmpeg.global.avcodec::av_packet_free);
        if (encoder != null) avcodec_free_context(encoder);
        if (pictures != null) pictures.close();
        source.close();
    }
}
