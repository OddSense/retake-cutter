package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.ffmpeg.avutil.AVPixFmtDescriptor;
import org.bytedeco.javacpp.BytePointer;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.function.DoubleConsumer;

import static org.bytedeco.ffmpeg.global.avutil.*;

/** Reads frames of a recording as {@link Look}s. */
final class Looker implements AutoCloseable {
    record Grid(int across, int down) {
    }

    static final Grid FINE = new Grid(160, 100), COARSE = new Grid(40, 25);

    private final Recording recording;
    private final Media media;
    /** The last frame from before the stretch that's being read. */
    private final AVFrame before = av_frame_alloc();
    private Pixels plain;
    private byte[] band = new byte[0];
    private int[] sums = new int[0];

    /** Stretches that are read before they're needed, a few side by side. */
    private final Map<Stretch, Future<List<Look>>> ahead = new HashMap<>();
    private final ExecutorService readers = Executors.newFixedThreadPool(3, work -> {
        Thread thread = new Thread(work, "Reading ahead");
        thread.setDaemon(true);
        return thread;
    });

    record Stretch(double from, double to) {
    }

    Looker(Recording recording) throws CutterException {
        this.recording = recording;
        media = new Media(recording.path);
        media.select(recording.video);
        media.decode();
    }

    /** Starts reading stretches that will be asked for next. */
    void prepare(List<Stretch> stretches) {
        for (Stretch stretch : stretches) {
            ahead.computeIfAbsent(stretch, s -> readers.submit(() -> {
                try (Looker other = new Looker(recording)) {
                    return other.read(s.from, s.to);
                }
            }));
        }
    }

    List<Look> looks(double from, double to) throws CutterException {
        Future<List<Look>> read = ahead.remove(new Stretch(from, to));
        if (read == null) return read(from, to);
        try {
            return read.get();
        } catch (ExecutionException e) {
            if (e.getCause() instanceof CutterException known) throw known;
            return read(from, to);
        } catch (InterruptedException e) {
            throw CutterException.failed("It was stopped.");
        }
    }

    private List<Look> read(double from, double to) throws CutterException {
        return looks(from, to, FINE, part -> {
        });
    }

    /** Every frame that was on screen between the two times, so also the one that was already up at {@code from}. */
    List<Look> looks(double from, double to, Grid grid, DoubleConsumer progress) throws CutterException {
        from = Math.max(from, recording.start);
        to = Math.min(to, recording.end);
        List<Look> looks = new ArrayList<>();
        if (to <= from) return looks;
        media.open(from, recording.start);
        double held = Double.NaN;
        AVFrame frame;
        while ((frame = media.frame()) != null) {
            double time = media.time(frame);
            if (time <= from) {
                // Which one is the last from before the stretch only shows with the next.
                held = time;
                av_frame_unref(before);
                av_frame_ref(before, frame);
                continue;
            }
            if (looks.isEmpty() && !Double.isNaN(held)) looks.add(new Look(held, shrink(before, grid)));
            if (time >= to) break;
            looks.add(new Look(time, shrink(frame, grid)));
            if (looks.size() % 200 == 0) progress.accept((time - from) / (to - from));
        }
        if (looks.isEmpty() && !Double.isNaN(held)) looks.add(new Look(held, shrink(before, grid)));
        av_frame_unref(before);
        looks.sort((a, b) -> Double.compare(a.time, b.time));
        if (!looks.isEmpty()) looks.getFirst().first = true;
        return looks;
    }

    private char[] shrink(AVFrame frame, Grid grid) throws CutterException {
        AVPixFmtDescriptor kind = av_pix_fmt_desc_get(frame.format());
        // Brightness on its own, a byte for each pixel: that can be read as it is.
        boolean simple = (kind.flags() & (AV_PIX_FMT_FLAG_RGB | AV_PIX_FMT_FLAG_PAL)) == 0 && kind.comp(0).depth() == 8 && kind.comp(0).step() == 1
                && frame.linesize(0) > 0;
        boolean full = Pixels.isFull(frame);
        if (!simple) {
            if (plain == null) plain = new Pixels(AV_PIX_FMT_YUV420P, recording.width, recording.height, AVCOL_RANGE_MPEG);
            frame = plain.turn(frame);
            full = false;
        }
        int w = frame.width(), h = frame.height(), stride = frame.linesize(0);
        int gw = Math.min(grid.across, w), gh = Math.min(grid.down, h);
        char[] cells = new char[gw * gh];
        if (sums.length < w) sums = new int[w];
        int[] sums = this.sums;
        // On large recordings every other row says enough.
        int step = h / gh >= 12 ? 2 : 1;
        BytePointer pixels = frame.data(0);
        for (int gy = 0; gy < gh; gy++) {
            int y0 = gy * h / gh, y1 = (gy + 1) * h / gh, size = (y1 - y0 - 1) * stride + w;
            if (band.length < size) band = new byte[size];
            byte[] band = this.band;
            pixels.position((long) y0 * stride).get(band, 0, size);
            java.util.Arrays.fill(sums, 0, w, 0);
            int rows = 0;
            for (int y = y0; y < y1; y += step) {
                int row = (y - y0) * stride;
                for (int x = 0; x < w; x++) sums[x] += band[row + x] & 0xFF;
                rows++;
            }
            for (int gx = 0; gx < gw; gx++) {
                int x0 = gx * w / gw, x1 = (gx + 1) * w / gw;
                long sum = 0;
                for (int x = x0; x < x1; x++) sum += sums[x];
                // Full range recordings have a little more contrast, which would count as more movement.
                if (full) sum = sum * 219 / 255;
                cells[gy * gw + gx] = (char) (sum * Look.SCALE / ((long) rows * (x1 - x0)));
            }
        }
        return cells;
    }

    @Override
    public void close() {
        // Whatever is still waiting isn't needed anymore, and whatever is being read has to end before the file is let go.
        ahead.values().forEach(read -> read.cancel(false));
        readers.close();
        if (plain != null) plain.close();
        av_frame_free(before);
        media.close();
    }
}
