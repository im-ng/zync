/* Hardware H.264 encoding through FFmpeg's encoder API. Intel and AMD GPUs
 * use VA-API; NVIDIA uses NVENC. The CPU x264 path stays in zync_x264.c as the
 * fallback. Input pixels are BGRx/BGRA; libswscale converts them to NV12 and
 * FFmpeg uploads NV12 to a hardware frame. */
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavutil/error.h>
#include <libavutil/hwcontext.h>
#include <libavutil/imgutils.h>
#include <libavutil/opt.h>
#include <libswscale/swscale.h>

#include "zync_hw.h"

#define ZYNC_HW_SW_FRAMES 2
#define ZYNC_HW_HW_FRAMES 4
#define ZYNC_HW_DESCRIPTION_MAX 512
#define ZYNC_HW_CONV_THREADS 4

struct zync_hw;

struct zync_hw_worker {
    struct zync_hw *enc;
    unsigned index;
    pthread_t thread;
};

struct zync_hw {
    AVCodecContext *ctx;
    AVBufferRef *device;
    AVBufferRef *frames;
    struct SwsContext *sws[ZYNC_HW_CONV_THREADS];
    AVFrame *sw_frames[ZYNC_HW_SW_FRAMES];
    AVFrame *hw_frames[ZYNC_HW_HW_FRAMES];
    AVPacket *packet;
    unsigned sw_index;
    unsigned hw_index;
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    int backend;
    int64_t frame_index;
    uint8_t description[ZYNC_HW_DESCRIPTION_MAX];
    size_t description_length;

    pthread_mutex_t conv_mutex;
    pthread_cond_t conv_start;
    pthread_cond_t conv_done;
    struct zync_hw_worker workers[ZYNC_HW_CONV_THREADS];
    bool conv_initialized;
    unsigned conv_started;
    bool conv_stop;
    unsigned conv_epoch;
    unsigned conv_finished;
    const uint8_t *conv_pixels;
    int conv_stride;
    AVFrame *conv_target;
    int conv_height;
};

static char last_error[512] = "";

static void set_error(const char *format, ...) {
    va_list args;
    va_start(args, format);
    vsnprintf(last_error, sizeof(last_error), format, args);
    va_end(args);
}

const char *zync_hw_last_error(void) {
    return last_error;
}

const char *zync_hw_backend_name(const struct zync_hw *enc) {
    if (enc == NULL) return "none";
    if (enc->backend == ZYNC_HW_VAAPI) return "vaapi";
    if (enc->backend == ZYNC_HW_NVENC) return "nvenc";
    return "unknown";
}

static void stop_conversion_workers(struct zync_hw *enc) {
    if (enc->conv_started > 0) {
        pthread_mutex_lock(&enc->conv_mutex);
        enc->conv_stop = true;
        pthread_cond_broadcast(&enc->conv_start);
        pthread_mutex_unlock(&enc->conv_mutex);
        for (unsigned i = 0; i < enc->conv_started; i++) {
            pthread_join(enc->workers[i].thread, NULL);
        }
        enc->conv_started = 0;
    }
    if (enc->conv_initialized) {
        pthread_mutex_destroy(&enc->conv_mutex);
        pthread_cond_destroy(&enc->conv_start);
        pthread_cond_destroy(&enc->conv_done);
        enc->conv_initialized = false;
    }
}

static void cleanup(struct zync_hw *enc) {
    if (enc == NULL) return;
    stop_conversion_workers(enc);
    for (unsigned i = 0; i < ZYNC_HW_SW_FRAMES; i++) {
        if (enc->sw_frames[i] != NULL) av_frame_free(&enc->sw_frames[i]);
    }
    for (unsigned i = 0; i < ZYNC_HW_HW_FRAMES; i++) {
        if (enc->hw_frames[i] != NULL) av_frame_free(&enc->hw_frames[i]);
    }
    if (enc->packet != NULL) av_packet_free(&enc->packet);
    for (unsigned i = 0; i < ZYNC_HW_CONV_THREADS; i++) {
        if (enc->sws[i] != NULL) sws_freeContext(enc->sws[i]);
    }
    if (enc->ctx != NULL) avcodec_free_context(&enc->ctx);
    if (enc->frames != NULL) av_buffer_unref(&enc->frames);
    if (enc->device != NULL) av_buffer_unref(&enc->device);
}

static int slice_start(int height, unsigned index) {
    int value = (height * (int)index) / ZYNC_HW_CONV_THREADS;
    return value & ~1;
}

static int slice_end(int height, unsigned index) {
    if (index + 1 == ZYNC_HW_CONV_THREADS) return height & ~1;
    int value = (height * (int)(index + 1)) / ZYNC_HW_CONV_THREADS;
    return value & ~1;
}

static void *conversion_worker(void *argument) {
    struct zync_hw_worker *worker = argument;
    struct zync_hw *enc = worker->enc;
    const unsigned index = worker->index;
    unsigned seen_epoch = 0;
    pthread_mutex_lock(&enc->conv_mutex);
    for (;;) {
        while (!enc->conv_stop && enc->conv_epoch == seen_epoch) {
            pthread_cond_wait(&enc->conv_start, &enc->conv_mutex);
        }
        if (enc->conv_stop) break;
        seen_epoch = enc->conv_epoch;
        const uint8_t *pixels = enc->conv_pixels;
        const int stride = enc->conv_stride;
        AVFrame *target = enc->conv_target;
        const int height = enc->conv_height;
        pthread_mutex_unlock(&enc->conv_mutex);

        const int start = slice_start(height, index);
        const int end = slice_end(height, index);
        if (end > start) {
            const uint8_t *src[4] = { pixels + (size_t)start * (size_t)stride, NULL, NULL, NULL };
            int src_stride[4] = { stride, 0, 0, 0 };
            uint8_t *dst[4] = {
                target->data[0] + (size_t)start * (size_t)target->linesize[0],
                target->data[1] + (size_t)(start / 2) * (size_t)target->linesize[1],
                NULL,
                NULL,
            };
            int dst_linesize[4] = {
                target->linesize[0],
                target->linesize[1],
                0,
                0,
            };
            sws_scale(enc->sws[index], src, src_stride, 0, end - start,
                dst, dst_linesize);
        }

        pthread_mutex_lock(&enc->conv_mutex);
        enc->conv_finished++;
        if (enc->conv_finished == ZYNC_HW_CONV_THREADS) {
            pthread_cond_signal(&enc->conv_done);
        }
    }
    pthread_mutex_unlock(&enc->conv_mutex);
    return NULL;
}

static int start_conversion_workers(struct zync_hw *enc) {
    if (pthread_mutex_init(&enc->conv_mutex, NULL) != 0) return -1;
    if (pthread_cond_init(&enc->conv_start, NULL) != 0) {
        pthread_mutex_destroy(&enc->conv_mutex);
        return -1;
    }
    if (pthread_cond_init(&enc->conv_done, NULL) != 0) {
        pthread_cond_destroy(&enc->conv_start);
        pthread_mutex_destroy(&enc->conv_mutex);
        return -1;
    }
    enc->conv_initialized = true;
    for (unsigned i = 0; i < ZYNC_HW_CONV_THREADS; i++) {
        enc->workers[i].enc = enc;
        enc->workers[i].index = i;
        if (pthread_create(&enc->workers[i].thread, NULL, conversion_worker,
                &enc->workers[i]) != 0) {
            set_error("could not start color conversion worker");
            return -1;
        }
        enc->conv_started++;
    }
    return 0;
}

void zync_hw_close(struct zync_hw *enc) {
    if (enc != NULL) cleanup(enc);
    free(enc);
}

/* Find the next Annex B NAL unit. Trailing zero bytes at the end of a NAL
 * belong to the following start code when it is four bytes long. */
static bool next_nal(const uint8_t *data, size_t size, size_t *cursor,
    const uint8_t **payload, size_t *payload_length) {
    size_t i = *cursor;
    while (i + 2 < size) {
        if (data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1) {
            const size_t start = i + 3;
            size_t end = start;
            while (end + 2 < size &&
                   !(data[end] == 0 && data[end + 1] == 0 && data[end + 2] == 1)) {
                end++;
            }
            if (end + 2 >= size) {
                end = size;
            }
            while (end > start && data[end - 1] == 0) {
                end--;
            }
            *payload = data + start;
            *payload_length = end - start;
            *cursor = start;
            return *payload_length > 0;
        }
        i++;
    }
    *cursor = size;
    return false;
}

static int nals_to_avcc(const uint8_t *data, size_t size,
    uint8_t *out, size_t capacity, size_t *out_length, bool *saw_idr) {
    size_t cursor = 0;
    size_t position = 0;
    const uint8_t *nal = NULL;
    size_t nal_length = 0;
    *saw_idr = false;
    while (next_nal(data, size, &cursor, &nal, &nal_length)) {
        const unsigned type = nal[0] & 0x1f;
        if (type != 1 && type != 5) {
            continue;
        }
        if (type == 5) *saw_idr = true;
        if (position + 4 + nal_length > capacity) {
            return -1;
        }
        out[position + 0] = (uint8_t)(nal_length >> 24);
        out[position + 1] = (uint8_t)(nal_length >> 16);
        out[position + 2] = (uint8_t)(nal_length >> 8);
        out[position + 3] = (uint8_t)(nal_length);
        memcpy(out + position + 4, nal, nal_length);
        position += 4 + nal_length;
    }
    *out_length = position;
    return position > 0 ? 0 : -1;
}

static int build_description(const uint8_t *extradata, int extradata_size,
    uint8_t *out, size_t capacity, size_t *out_length) {
    if (extradata == NULL || extradata_size <= 0) {
        return -1;
    }
    const uint8_t *sps = NULL;
    const uint8_t *pps = NULL;
    size_t sps_length = 0;
    size_t pps_length = 0;
    size_t cursor = 0;
    const uint8_t *nal = NULL;
    size_t nal_length = 0;
    while (next_nal(extradata, (size_t)extradata_size, &cursor, &nal, &nal_length)) {
        const unsigned type = nal[0] & 0x1f;
        if (type == 7 && sps == NULL) {
            sps = nal;
            sps_length = nal_length;
        } else if (type == 8 && pps == NULL) {
            pps = nal;
            pps_length = nal_length;
        }
    }
    if (sps == NULL || pps == NULL || sps_length < 4 || pps_length < 4 ||
        sps_length > 0xffff || pps_length > 0xffff ||
        11 + sps_length + pps_length > capacity) {
        return -1;
    }
    size_t p = 0;
    out[p++] = 1; /* configurationVersion */
    out[p++] = sps[1];
    out[p++] = sps[2];
    out[p++] = sps[3];
    out[p++] = 0xff; /* lengthSizeMinusOne = 4 */
    out[p++] = 0xe1; /* one SPS */
    out[p++] = (uint8_t)(sps_length >> 8);
    out[p++] = (uint8_t)(sps_length);
    memcpy(out + p, sps, sps_length);
    p += sps_length;
    out[p++] = 1; /* one PPS */
    out[p++] = (uint8_t)(pps_length >> 8);
    out[p++] = (uint8_t)(pps_length);
    memcpy(out + p, pps, pps_length);
    p += pps_length;
    *out_length = p;
    return 0;
}

static void set_options(struct zync_hw *enc, int backend, uint32_t bitrate_kbps) {
    if (backend == ZYNC_HW_VAAPI) {
        /* iHD's low-power encoder advertises constant-QP only on this
         * generation. Setting async_depth=1 avoids a one-frame output delay. */
        av_opt_set_int(enc->ctx->priv_data, "async_depth", 1, 0);
        av_opt_set(enc->ctx->priv_data, "rc_mode", "CQP", 0);
        av_opt_set_int(enc->ctx->priv_data, "qp", 22, 0);
    } else {
        /* NVENC low-latency preset; ignored if the local FFmpeg uses different
         * option names. */
        av_opt_set(enc->ctx->priv_data, "preset", "llhp", 0);
        av_opt_set(enc->ctx->priv_data, "tune", "ll", 0);
        av_opt_set_int(enc->ctx->priv_data, "zerolatency", 1, 0);
        av_opt_set_int(enc->ctx->priv_data, "delay", 0, 0);
        av_opt_set(enc->ctx->priv_data, "rc", "vbr", 0);
        enc->ctx->bit_rate = (int64_t)bitrate_kbps * 1000;
    }
}

static int open_backend(struct zync_hw *enc, int backend,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    const char *codec_name = backend == ZYNC_HW_VAAPI ? "h264_vaapi" : "h264_nvenc";
    const AVCodec *codec = avcodec_find_encoder_by_name(codec_name);
    if (codec == NULL) {
        set_error("%s encoder is not available in libavcodec", codec_name);
        return -1;
    }
    enc->ctx = avcodec_alloc_context3(codec);
    if (enc->ctx == NULL) {
        set_error("could not allocate encoder context");
        return -1;
    }
    enc->ctx->width = (int)width;
    enc->ctx->height = (int)height;
    enc->ctx->time_base = (AVRational){ 1, (int)fps };
    enc->ctx->framerate = (AVRational){ (int)fps, 1 };
    enc->ctx->bit_rate = (int64_t)bitrate_kbps * 1000;
    enc->ctx->gop_size = (int)fps * 4;
    enc->ctx->max_b_frames = 0;
    enc->ctx->flags |= AV_CODEC_FLAG_GLOBAL_HEADER;

    if (backend == ZYNC_HW_VAAPI) {
        const char *device_name = "/dev/dri/renderD128";
        int ret = av_hwdevice_ctx_create(&enc->device, AV_HWDEVICE_TYPE_VAAPI,
            device_name, NULL, 0);
        if (ret < 0) {
            char detail[128];
            av_strerror(ret, detail, sizeof(detail));
            set_error("could not open VAAPI device %s: %s", device_name, detail);
            return -1;
        }
        enc->frames = av_hwframe_ctx_alloc(enc->device);
        if (enc->frames == NULL) {
            set_error("could not allocate VAAPI frame context");
            return -1;
        }
        AVHWFramesContext *frames = (AVHWFramesContext *)enc->frames->data;
        frames->format = AV_PIX_FMT_VAAPI;
        frames->sw_format = AV_PIX_FMT_NV12;
        frames->width = (int)width;
        frames->height = (int)height;
        int ret_frames = av_hwframe_ctx_init(enc->frames);
        if (ret_frames < 0) {
            char detail[128];
            av_strerror(ret_frames, detail, sizeof(detail));
            set_error("could not initialize VAAPI frames: %s", detail);
            return -1;
        }
        enc->ctx->pix_fmt = AV_PIX_FMT_VAAPI;
        enc->ctx->sw_pix_fmt = AV_PIX_FMT_NV12;
        enc->ctx->hw_device_ctx = av_buffer_ref(enc->device);
        enc->ctx->hw_frames_ctx = av_buffer_ref(enc->frames);
    } else {
        enc->ctx->pix_fmt = AV_PIX_FMT_NV12;
        enc->ctx->bit_rate = (int64_t)bitrate_kbps * 1000;
    }

    set_options(enc, backend, bitrate_kbps);
    int ret = avcodec_open2(enc->ctx, codec, NULL);
    if (ret < 0) {
        char detail[128];
        av_strerror(ret, detail, sizeof(detail));
        set_error("could not open %s: %s", codec_name, detail);
        return -1;
    }
    if (build_description(enc->ctx->extradata, enc->ctx->extradata_size,
            enc->description, sizeof(enc->description),
            &enc->description_length) != 0) {
        set_error("%s did not provide SPS/PPS extradata", codec_name);
        return -1;
    }

    for (unsigned i = 0; i < ZYNC_HW_CONV_THREADS; i++) {
        const int start = slice_start((int)height, i);
        const int end = slice_end((int)height, i);
        const int slice_height = end - start;
        if (slice_height <= 0) continue;
        enc->sws[i] = sws_getContext((int)width, slice_height, AV_PIX_FMT_BGR0,
            (int)width, slice_height, AV_PIX_FMT_NV12, SWS_FAST_BILINEAR,
            NULL, NULL, NULL);
        if (enc->sws[i] == NULL) {
            set_error("could not create swscale context");
            return -1;
        }
    }
    if (start_conversion_workers(enc) != 0) {
        return -1;
    }
    for (unsigned i = 0; i < ZYNC_HW_SW_FRAMES; i++) {
        enc->sw_frames[i] = av_frame_alloc();
        if (enc->sw_frames[i] == NULL) return -1;
        enc->sw_frames[i]->format = AV_PIX_FMT_NV12;
        enc->sw_frames[i]->width = (int)width;
        enc->sw_frames[i]->height = (int)height;
        if (av_frame_get_buffer(enc->sw_frames[i], 32) < 0) {
            set_error("could not allocate NV12 frame");
            return -1;
        }
    }
    if (backend == ZYNC_HW_VAAPI) {
        for (unsigned i = 0; i < ZYNC_HW_HW_FRAMES; i++) {
            enc->hw_frames[i] = av_frame_alloc();
            if (enc->hw_frames[i] == NULL) return -1;
        }
    }
    enc->packet = av_packet_alloc();
    if (enc->packet == NULL) return -1;
    enc->backend = backend;
    return 0;
}

int zync_hw_open(struct zync_hw **out, int backend,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    *out = NULL;
    last_error[0] = '\0';
    int attempts[2];
    int count = 0;
    if (backend == ZYNC_HW_AUTO) {
        attempts[count++] = ZYNC_HW_VAAPI;
        attempts[count++] = ZYNC_HW_NVENC;
    } else if (backend == ZYNC_HW_VAAPI || backend == ZYNC_HW_NVENC) {
        attempts[count++] = backend;
    } else {
        set_error("unknown hardware backend");
        return -1;
    }
    for (int i = 0; i < count; i++) {
        struct zync_hw *enc = calloc(1, sizeof(*enc));
        if (enc == NULL) {
            set_error("out of memory");
            return -1;
        }
        enc->width = width;
        enc->height = height;
        enc->fps = fps;
        if (open_backend(enc, attempts[i], width, height, fps, bitrate_kbps) == 0) {
            *out = enc;
            return 0;
        }
        char detail[512];
        snprintf(detail, sizeof(detail), "%s", last_error);
        cleanup(enc);
        free(enc);
        set_error("%s", detail);
        if (backend != ZYNC_HW_AUTO) {
            return -1;
        }
    }
    return -1;
}

int zync_hw_description(const struct zync_hw *enc,
    uint8_t *out, size_t capacity, size_t *length) {
    if (enc == NULL || enc->description_length == 0 ||
        enc->description_length > capacity) {
        return -1;
    }
    memcpy(out, enc->description, enc->description_length);
    *length = enc->description_length;
    return 0;
}

int zync_hw_encode(struct zync_hw *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)pts_us;
    *out_length = 0;
    *keyframe = 0;
    if (enc == NULL) return -1;
    AVFrame *sw = enc->sw_frames[enc->sw_index];
    enc->sw_index = (enc->sw_index + 1) % ZYNC_HW_SW_FRAMES;
    if (av_frame_make_writable(sw) < 0) {
        set_error("could not make NV12 frame writable");
        return -1;
    }
    pthread_mutex_lock(&enc->conv_mutex);
    enc->conv_pixels = pixels;
    enc->conv_stride = (int)stride;
    enc->conv_target = sw;
    enc->conv_height = (int)enc->height;
    enc->conv_finished = 0;
    enc->conv_epoch++;
    pthread_cond_broadcast(&enc->conv_start);
    while (enc->conv_finished < ZYNC_HW_CONV_THREADS) {
        pthread_cond_wait(&enc->conv_done, &enc->conv_mutex);
    }
    pthread_mutex_unlock(&enc->conv_mutex);
    sw->pts = enc->frame_index++;
    sw->pict_type = force_keyframe ? AV_PICTURE_TYPE_I : AV_PICTURE_TYPE_NONE;
    if (force_keyframe) {
        sw->flags |= AV_FRAME_FLAG_KEY;
    } else {
        sw->flags &= ~AV_FRAME_FLAG_KEY;
    }

    AVFrame *send_frame = sw;
    if (enc->backend == ZYNC_HW_VAAPI) {
        AVFrame *hw = enc->hw_frames[enc->hw_index];
        enc->hw_index = (enc->hw_index + 1) % ZYNC_HW_HW_FRAMES;
        av_frame_unref(hw);
        hw->format = AV_PIX_FMT_VAAPI;
        hw->width = (int)enc->width;
        hw->height = (int)enc->height;
        hw->hw_frames_ctx = av_buffer_ref(enc->frames);
        if (av_hwframe_get_buffer(enc->frames, hw, 0) < 0) {
            set_error("could not allocate a VAAPI surface");
            return -1;
        }
        if (av_hwframe_transfer_data(hw, sw, 0) < 0) {
            set_error("could not upload frame to the GPU");
            return -1;
        }
        hw->pts = sw->pts;
        hw->pict_type = sw->pict_type;
        hw->flags = (sw->flags & AV_FRAME_FLAG_KEY) |
            (hw->flags & ~AV_FRAME_FLAG_KEY);
        send_frame = hw;
    }

    int ret = avcodec_send_frame(enc->ctx, send_frame);
    if (ret < 0) {
        char detail[128];
        av_strerror(ret, detail, sizeof(detail));
        set_error("could not send frame to encoder: %s", detail);
        return -1;
    }
    if (enc->backend == ZYNC_HW_VAAPI) {
        av_frame_unref(send_frame);
    }
    ret = avcodec_receive_packet(enc->ctx, enc->packet);
    if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) {
        return 0;
    }
    if (ret < 0) {
        char detail[128];
        av_strerror(ret, detail, sizeof(detail));
        set_error("could not receive encoded packet: %s", detail);
        return -1;
    }
    bool saw_idr = false;
    if (nals_to_avcc(enc->packet->data, (size_t)enc->packet->size,
            out, out_capacity, out_length, &saw_idr) != 0) {
        av_packet_unref(enc->packet);
        set_error("encoded packet had no usable slices");
        return -1;
    }
    *keyframe = (enc->packet->flags & AV_PKT_FLAG_KEY) != 0 || saw_idr;
    av_packet_unref(enc->packet);
    return 1;
}

int zync_hw_flush(struct zync_hw *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    *out_length = 0;
    *keyframe = 0;
    if (enc == NULL) return -1;
    int ret = avcodec_send_frame(enc->ctx, NULL);
    if (ret < 0 && ret != AVERROR_EOF) return -1;
    for (int tries = 0; tries < 2; tries++) {
        ret = avcodec_receive_packet(enc->ctx, enc->packet);
        if (ret == AVERROR(EAGAIN) || ret == AVERROR_EOF) return 0;
        if (ret < 0) return -1;
        bool saw_idr = false;
        if (nals_to_avcc(enc->packet->data, (size_t)enc->packet->size,
                out, out_capacity, out_length, &saw_idr) != 0) {
            av_packet_unref(enc->packet);
            return -1;
        }
        *keyframe = (enc->packet->flags & AV_PKT_FLAG_KEY) != 0 || saw_idr;
        av_packet_unref(enc->packet);
        return 1;
    }
    return 0;
}
