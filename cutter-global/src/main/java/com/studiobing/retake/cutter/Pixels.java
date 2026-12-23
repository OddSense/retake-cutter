package com.studiobing.retake.cutter;

import org.bytedeco.ffmpeg.avutil.AVFrame;
import org.bytedeco.ffmpeg.avutil.AVPixFmtDescriptor;
import org.bytedeco.ffmpeg.swscale.SwsContext;

import static org.bytedeco.ffmpeg.global.avutil.*;
import static org.bytedeco.ffmpeg.global.swscale.*;

/** Turns frames into another kind of pixels. Most recordings never need it. */
final class Pixels implements AutoCloseable {
    private final int format, width, height, range;
    private final SwsContext scaler = sws_alloc_context();
    private final AVFrame result = av_frame_alloc();

    /** @param range the range of brightness to turn it into, or -1 to leave it as it is */
    Pixels(int format, int width, int height, int range) {
        this.format = format;
        this.width = width;
        this.height = height;
        this.range = range;
        scaler.flags(SWS_BICUBIC | SWS_ACCURATE_RND | SWS_FULL_CHR_H_INT);
        scaler.threads(0);
    }

    static boolean isRgb(int format) {
        AVPixFmtDescriptor kind = av_pix_fmt_desc_get(format);
        return kind != null && !kind.isNull() && (kind.flags() & AV_PIX_FMT_FLAG_RGB) != 0;
    }

    /** The old names for full range pixels say the same thing as the range does. */
    static boolean isFull(AVFrame frame) {
        int f = frame.format();
        return frame.color_range() == AVCOL_RANGE_JPEG || f == AV_PIX_FMT_YUVJ420P || f == AV_PIX_FMT_YUVJ422P || f == AV_PIX_FMT_YUVJ444P;
    }

    /** Good until the next call. */
    AVFrame turn(AVFrame frame) throws CutterException {
        av_frame_unref(result);
        result.format(format);
        result.width(width);
        result.height(height);
        boolean rgb = isRgb(frame.format());
        result.colorspace(rgb ? AVCOL_SPC_BT709 : frame.colorspace());
        result.color_primaries(frame.color_primaries());
        result.color_trc(frame.color_trc());
        result.color_range(range >= 0 ? range : !rgb && isFull(frame) ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG);
        if (sws_scale_frame(scaler, result, frame) < 0) throw CutterException.failed("The recording has an unknown kind of picture.");
        return result;
    }

    @Override
    public void close() {
        av_frame_free(result);
        sws_free_context(scaler);
    }
}
