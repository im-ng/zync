/* PipeWire's C API relies on macros and inline functions, so all of it is
 * confined to this file. Zig sees only the two plain functions in the header. */
#include <errno.h>
#include <fcntl.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include <spa/param/video/format-utils.h>
#include <spa/param/buffers.h>
#include <spa/param/props.h>

#include <pipewire/pipewire.h>

/* GNOME hands out DmaBuf buffers in the compositor's native layout (Intel
 * Y-tiled on this machine, modifier 0x0100000000000002). This Mesa build's
 * glEGLImageTargetTexture2D is a silent no-op for dmabuf imports, so the
 * frames are mmapped and de-tiled on the CPU instead. The swizzle below is
 * the classic Intel Y-tile (128-byte by 32-row tiles) and was verified
 * pixel-exact against gbm_bo_map at 1920x1080. */

#include "zync_pw.h"

/* DRM_FORMAT_MOD_INTEL(2) = Y-tiled, the only layout GNOME's portal
 * negotiates on this machine. */
#define ZYNC_INTEL_Y_TILED 0x0100000000000002ULL
#define ZYNC_MAX_MAPS 16
/* Two portal buffers cover producer/consumer handoff because on_process
 * copies the frame and immediately requeues the buffer. Every additional
 * 1080p Dmabuf mapping costs about 8 MiB for the stream lifetime. */
#define ZYNC_PW_BUFFERS 2

struct zync_mapping {
    int fd;
    off_t offset;
    unsigned char *addr;
    size_t len;
};

struct zync_pw {
    struct zync_mapping maps[ZYNC_MAX_MAPS];
    size_t map_count;
    struct pw_thread_loop *loop;
    struct pw_context *context;
    struct pw_core *core;
    struct pw_stream *stream;
    struct spa_hook listener;
    zync_pw_frame_fn on_frame;
    zync_pw_state_fn on_state;
    void *user;
    /* Filled by the param-changed event, which is the only place the
     * negotiated format is available in PipeWire 1.4. */
    uint32_t format;
    uint32_t width;
    uint32_t height;
    uint32_t requested_width;
    uint32_t requested_height;
    uint64_t modifier;
    /* Scratch buffer for de-tiled frames, grown on demand. */
    unsigned char *linear;
    size_t linear_size;
    bool diag_enabled;
};

static void emit_state(struct zync_pw *pw, const char *state, const char *error) {
    if (pw->on_state != NULL) {
        pw->on_state(pw->user, state, error == NULL ? "" : error);
    }
}

static void on_state_changed(void *data, enum pw_stream_state old,
    enum pw_stream_state state, const char *error) {
    (void)old;
    struct zync_pw *pw = data;
    emit_state(pw, pw_stream_state_as_string(state), error);
}

static void on_param_changed(void *data, uint32_t id, const struct spa_pod *param) {
    struct zync_pw *pw = data;
    if (param == NULL || id != SPA_PARAM_Format) {
        return;
    }
    struct spa_video_info info;
    memset(&info, 0, sizeof(info));
    /* The portal and GNOME negotiate the format; never assume BGRx. */
    if (spa_format_video_parse(param, &info) >= 0) {
        const uint32_t format = (uint32_t)info.info.raw.format;
        const uint32_t width = info.info.raw.size.width;
        const uint32_t height = info.info.raw.size.height;
        const uint64_t modifier = info.info.raw.modifier;
        const bool changed = pw->format != format || pw->width != width ||
            pw->height != height || pw->modifier != modifier;
        pw->format = format;
        pw->width = width;
        pw->height = height;
        pw->modifier = modifier;
        if (changed) {
            fprintf(stderr,
                "zync: negotiated format=%u size=%ux%u requested=%ux%u "
                "modifier=%llu frame=%u/%u max=%u/%u\n",
                (unsigned)pw->format, (unsigned)pw->width, pw->height,
                pw->requested_width, pw->requested_height,
                (unsigned long long)pw->modifier,
                (unsigned)info.info.raw.framerate.num,
                (unsigned)info.info.raw.framerate.denom,
                (unsigned)info.info.raw.max_framerate.num,
                (unsigned)info.info.raw.max_framerate.denom);
            if (pw->width != pw->requested_width ||
                pw->height != pw->requested_height)
            {
                fprintf(stderr,
                    "zync: warning: capture size %ux%u differs from requested %ux%u\n",
                    pw->width, pw->height,
                    pw->requested_width, pw->requested_height);
            }
        }
    }
}

/* De-tile one frame from raw mmapped DmaBuf memory into pw->linear.
 *
 * GNOME hands us Intel Y-tiled buffers: 128-byte wide, 32-row tall tiles.
 * Within a tile, a pixel's bytes sit in 16-byte vertical runs, so the byte
 * offset of (x,y) is:
 *   tile      = (x/32) + (y/32) * (stride/128)
 *   offset    = tile*4096 + ((x%32)/4)*512 + (y%32)*16 + (x%4)*4
 * This was verified pixel-exact against gbm_bo_map at 1920x1080 on this
 * driver (all 2,073,600 pixels matched).
 *
 * src is the mmap of the whole dmabuf. Returns NULL when the output buffer
 * cannot be allocated.
 */
static const unsigned char *zync_untile_y(struct zync_pw *pw,
    const unsigned char *src, size_t src_size, uint32_t stride) {
    const size_t needed = (size_t)pw->width * pw->height * 4;
    if (needed != pw->linear_size) {
        free(pw->linear);
        pw->linear = malloc(needed);
        pw->linear_size = pw->linear == NULL ? 0 : needed;
    }
    if (pw->linear == NULL) {
        return NULL;
    }
    const uint32_t width = pw->width;
    const uint32_t height = pw->height;
    const uint32_t tiles_per_row = stride / 128;
    const uint32_t tile_rows = (height + 31) / 32;
    /* The tiled buffer is taller than the visible image: the last tile row
     * is padded to 32 rows. Reading past the mapped dmabuf would fault, so
     * refuse to detile unless the mapping covers the whole tiled area. */
    const size_t tiled_needed = (size_t)tiles_per_row * tile_rows * 4096;
    if (src_size < tiled_needed) {
        return NULL;
    }
    for (uint32_t y = 0; y < height; y++) {
        const uint32_t tile_row_base = (y >> 5) * tiles_per_row * 4096;
        const uint32_t in_y = (y & 31) << 4;
        unsigned char *dst = pw->linear + (size_t)y * width * 4;
        for (uint32_t x = 0; x < width; x++) {
            const uint32_t offset = tile_row_base
                + (x >> 5) * 4096
                + (((x & 31) >> 2) << 9)
                + in_y
                + ((x & 3) << 2);
            memcpy(dst + x * 4, src + offset, 4);
        }
    }
    return pw->linear;
}

static unsigned char *mapping_for(struct zync_pw *pw, int fd,
    off_t offset, uint32_t fallback_size, size_t *len_out, bool *cached_out) {
    for (size_t i = 0; i < pw->map_count; i++) {
        if (pw->maps[i].fd == fd && pw->maps[i].offset == offset) {
            *len_out = pw->maps[i].len;
            *cached_out = true;
            return pw->maps[i].addr;
        }
    }
    /* `maxsize` is the visible buffer size, which is smaller than the tiled
     * allocation (the last tile row is padded). Ask the dmabuf for its real
     * length so the detiler can read it all. */
    const off_t buf_size = lseek(fd, 0, SEEK_END);
    const size_t map_len = buf_size > 0 ? (size_t)buf_size : (size_t)fallback_size;
    if (map_len == 0) {
        return NULL;
    }
    void *raw = mmap(NULL, map_len, PROT_READ, MAP_SHARED, fd, offset);
    if (raw == MAP_FAILED) {
        return NULL;
    }
    *len_out = map_len;
    *cached_out = false;
    if (pw->map_count < ZYNC_MAX_MAPS) {
        pw->maps[pw->map_count++] = (struct zync_mapping){
            .fd = fd, .offset = offset, .addr = raw, .len = map_len,
        };
        *cached_out = true;
    }
    return raw;
}

static void on_process(void *data) {
    struct zync_pw *pw = data;
    struct pw_buffer *buffer;

    while ((buffer = pw_stream_dequeue_buffer(pw->stream)) != NULL) {
        struct spa_buffer *spa = buffer->buffer;
        if (spa != NULL && spa->n_datas > 0 && spa->datas[0].chunk != NULL) {
            void *pixels = spa->datas[0].data;
            unsigned char *raw = NULL;
            size_t map_len = 0;
            bool raw_cached = false;
            uint32_t stride = spa->datas[0].chunk->stride;
            if ((spa->datas[0].chunk->flags & SPA_CHUNK_FLAG_CORRUPTED) != 0) {
                pw_stream_queue_buffer(pw->stream, buffer);
                continue;
            }
            /* DmaBuf buffers arrive unmapped. Keep each buffer mapped for the
             * stream's lifetime instead of mmap/munmap on every frame. */
            if (pixels == NULL && spa->datas[0].fd >= 0) {
                raw = mapping_for(pw, spa->datas[0].fd,
                    spa->datas[0].mapoffset, spa->datas[0].maxsize,
                    &map_len, &raw_cached);
                if (raw != NULL) {
                    if (pw->modifier == ZYNC_INTEL_Y_TILED) {
                        const unsigned char *detiled = zync_untile_y(pw, raw,
                            map_len, spa->datas[0].chunk->stride);
                        if (detiled != NULL) {
                            pixels = (void *)detiled;
                            stride = pw->width * 4;
                        }
                    } else {
                        pixels = raw;
                    }
                }
            }
            if (pixels != NULL) {
                struct timespec before, after;
                if (pw->diag_enabled) {
                    clock_gettime(CLOCK_MONOTONIC, &before);
                }
                pw->on_frame(pw->user, pixels,
                    stride, pw->width, pw->height,
                    pw->format, (int64_t)buffer->time);
                if (pw->diag_enabled) {
                    clock_gettime(CLOCK_MONOTONIC, &after);
                    static uint64_t diag_frames = 0;
                    static uint64_t diag_sum_ns = 0;
                    static uint64_t diag_max_ns = 0;
                    static struct timespec diag_start;
                    if (diag_frames == 0) diag_start = after;
                    uint64_t ns = (uint64_t)(after.tv_sec - before.tv_sec) * 1000000000ull +
                        (uint64_t)(after.tv_nsec - before.tv_nsec);
                    diag_frames++;
                    diag_sum_ns += ns;
                    if (ns > diag_max_ns) diag_max_ns = ns;
                    uint64_t elapsed = (uint64_t)(after.tv_sec - diag_start.tv_sec) * 1000000000ull +
                        (uint64_t)(after.tv_nsec - diag_start.tv_nsec);
                    if (elapsed >= 1000000000ull) {
                        fprintf(stderr, "zync-diag: cap_cb frames=%llu avg_us=%llu max_us=%llu\n",
                            (unsigned long long)diag_frames,
                            (unsigned long long)(diag_sum_ns / diag_frames / 1000),
                            (unsigned long long)(diag_max_ns / 1000));
                        diag_frames = 0;
                        diag_sum_ns = 0;
                        diag_max_ns = 0;
                    }
                }
            }
            if (raw != NULL && !raw_cached) {
                munmap(raw, map_len);
            }
        }
        pw_stream_queue_buffer(pw->stream, buffer);
    }
}

static const struct pw_stream_events stream_events = {
    PW_VERSION_STREAM_EVENTS,
    .state_changed = on_state_changed,
    .param_changed = on_param_changed,
    .process = on_process,
};

static int zync_pw_start_common(int fd, int direct, const char *target_serial,
    uint32_t node_id, uint32_t width, uint32_t height, uint32_t max_fps,
    zync_pw_frame_fn on_frame, zync_pw_state_fn on_state,
    void *user, struct zync_pw **out, int diag_enabled) {
    *out = NULL;
    /* PipeWire's main loop and type system must be initialised once before
     * any context, thread loop or stream is created. */
    pw_init(NULL, NULL);
    struct zync_pw *pw = calloc(1, sizeof(*pw));
    if (pw == NULL) {
        if (fd >= 0) {
            close(fd);
        }
        return -ENOMEM;
    }
    pw->on_frame = on_frame;
    pw->on_state = on_state;
    pw->user = user;
    pw->requested_width = width;
    pw->requested_height = height;
    pw->diag_enabled = diag_enabled != 0;

    pw->loop = pw_thread_loop_new("zync-capture", NULL);
    if (pw->loop == NULL) {
        if (fd >= 0) {
            close(fd);
        }
        zync_pw_stop(pw);
        return -ENOMEM;
    }
    struct pw_loop *loop = pw_thread_loop_get_loop(pw->loop);
    pw->context = pw_context_new(loop, NULL, 0);
    if (pw->context == NULL) {
        if (fd >= 0) {
            close(fd);
        }
        zync_pw_stop(pw);
        return -ENOMEM;
    }
    if (direct) {
        pw->core = pw_context_connect(pw->context, NULL, 0);
    } else {
        /* PipeWire owns the descriptor from here on: it closes it on error. */
        pw->core = pw_context_connect_fd(pw->context, fd, NULL, 0);
    }
    if (pw->core == NULL) {
        int err = -errno;
        zync_pw_stop(pw);
        return err;
    }

    struct pw_properties *props = pw_properties_new(
        PW_KEY_MEDIA_TYPE, "Video",
        PW_KEY_MEDIA_CATEGORY, "Capture",
        PW_KEY_MEDIA_ROLE, "Screen",
        PW_KEY_NODE_NAME, "zync", NULL);
    if (props == NULL) {
        zync_pw_stop(pw);
        return -ENOMEM;
    }
    if (target_serial != NULL) {
        pw_properties_set(props, PW_KEY_TARGET_OBJECT, target_serial);
    }
    if (max_fps > 0) {
        char rate[32];
        snprintf(rate, sizeof(rate), "%u/1", max_fps);
        pw_properties_set(props, PW_KEY_NODE_RATE, rate);
    }

    pw->stream = pw_stream_new_simple(loop, "zync-capture", props,
        &stream_events, pw);
    if (pw->stream == NULL) {
        zync_pw_stop(pw);
        return -ENOMEM;
    }
    /* Offer BGRx/BGRA. The portal path also offers the modifiers GNOME's
     * screencast can produce so the de-tiler knows the buffer layout. Direct
     * GDM remote sessions have no seat ACL on /dev/dri/renderD128 (headless
     * remote user sessions have no seat at all), so Mutter cannot allocate
     * DmaBuf buffers there and fails with "Invalid buffer data". Omit the
     * modifier in direct mode so Mutter falls back to MemFd buffers. */
    uint8_t pod_buffer[1024];
    struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(pod_buffer, sizeof(pod_buffer));
    struct spa_rectangle size = SPA_RECTANGLE(width, height);
    // Match Mutter's advertised range: a zero default framerate and a bounded
    // maximum. A fixed non-zero framerate does not intersect the virtual
    // screen-cast producer's format and PipeWire reports no more input formats.
    struct spa_fraction zero_rate = SPA_FRACTION(0, 1);
    struct spa_fraction min_rate = SPA_FRACTION(1, 1);
    struct spa_fraction rate = SPA_FRACTION(max_fps > 0 ? max_fps : 60, 1);
    const struct spa_pod *params[1];
    if (direct) {
        params[0] = spa_pod_builder_add_object(&builder,
            SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
            SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
            SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
            SPA_FORMAT_VIDEO_format, SPA_POD_CHOICE_ENUM_Id(2,
                SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRA),
            SPA_FORMAT_VIDEO_size, SPA_POD_Rectangle(&size),
            SPA_FORMAT_VIDEO_framerate, SPA_POD_Fraction(&zero_rate),
            SPA_FORMAT_VIDEO_maxFramerate,
                SPA_POD_CHOICE_RANGE_Fraction(&rate, &min_rate, &rate));
    } else {
        params[0] = spa_pod_builder_add_object(&builder,
            SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat,
            SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video),
            SPA_FORMAT_mediaSubtype, SPA_POD_Id(SPA_MEDIA_SUBTYPE_raw),
            SPA_FORMAT_VIDEO_format, SPA_POD_CHOICE_ENUM_Id(2,
                SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_BGRA),
            SPA_FORMAT_VIDEO_size, SPA_POD_Rectangle(&size),
            SPA_FORMAT_VIDEO_framerate, SPA_POD_Fraction(&zero_rate),
            SPA_FORMAT_VIDEO_maxFramerate,
                SPA_POD_CHOICE_RANGE_Fraction(&rate, &min_rate, &rate),
            SPA_FORMAT_VIDEO_modifier, SPA_POD_CHOICE_ENUM_Long(2,
                0, (int64_t)ZYNC_INTEL_Y_TILED));
    }

    // No PW_STREAM_FLAG_MAP_BUFFERS: a tiled buffer must be mapped at full
    // dmabuf length, which PipeWire's own mapping does not guarantee.
    int result = pw_stream_connect(pw->stream, PW_DIRECTION_INPUT,
        node_id, PW_STREAM_FLAG_AUTOCONNECT, params, 1);
    if (result < 0) {
        zync_pw_stop(pw);
        return result;
    }

    /* Ask for a steady supply of mapped buffers and keep the stream active;
     * without this GNOME sends the first buffers and then pauses the stream. */
    uint8_t buffer_pod[256];
    struct spa_pod_builder buffer_builder = SPA_POD_BUILDER_INIT(buffer_pod, sizeof(buffer_pod));
    int frame_stride = (int)width * 4;
    int frame_size = frame_stride * (int)height;
    const struct spa_pod *buffer_params[1];
    buffer_params[0] = spa_pod_builder_add_object(&buffer_builder,
        SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,
        SPA_PARAM_BUFFERS_buffers, SPA_POD_Int(ZYNC_PW_BUFFERS),
        SPA_PARAM_BUFFERS_blocks, SPA_POD_Int(1),
        SPA_PARAM_BUFFERS_size, SPA_POD_Int(frame_size),
        SPA_PARAM_BUFFERS_stride, SPA_POD_Int(frame_stride));
    pw_stream_update_params(pw->stream, buffer_params, 1);
    pw_stream_set_active(pw->stream, true);

    result = pw_thread_loop_start(pw->loop);
    if (result < 0) {
        zync_pw_stop(pw);
        return result;
    }

    *out = pw;
    return 0;
}

int zync_pw_start(int fd, const char *target_serial, uint32_t node_id,
    uint32_t width, uint32_t height, uint32_t max_fps,
    zync_pw_frame_fn on_frame, zync_pw_state_fn on_state,
    void *user, struct zync_pw **out, int diag_enabled) {
    return zync_pw_start_common(fd, 0, target_serial, node_id, width, height,
        max_fps, on_frame, on_state, user, out, diag_enabled);
}

int zync_pw_start_default(const char *target_serial, uint32_t node_id,
    uint32_t width, uint32_t height, uint32_t max_fps,
    zync_pw_frame_fn on_frame, zync_pw_state_fn on_state,
    void *user, struct zync_pw **out, int diag_enabled) {
    return zync_pw_start_common(-1, 1, target_serial, node_id, width, height,
        max_fps, on_frame, on_state, user, out, diag_enabled);
}

void zync_pw_set_active(struct zync_pw *pw, int active) {
    if (pw == NULL || pw->loop == NULL || pw->stream == NULL) {
        return;
    }
    pw_thread_loop_lock(pw->loop);
    pw_stream_set_active(pw->stream, active != 0);
    if (!active) {
        /* No viewer is connected. Drop the cached dmabuf mappings and the
         * de-tile scratch buffer; they are recreated on the next viewer with
         * no work while idle. */
        for (size_t i = 0; i < pw->map_count; i++) {
            munmap(pw->maps[i].addr, pw->maps[i].len);
        }
        pw->map_count = 0;
        free(pw->linear);
        pw->linear = NULL;
        pw->linear_size = 0;
    }
    pw_thread_loop_unlock(pw->loop);
}

void zync_pw_stop(struct zync_pw *pw) {
    if (pw == NULL) {
        return;
    }
    if (pw->loop != NULL && pw->stream != NULL) {
        pw_thread_loop_stop(pw->loop);
    }
    if (pw->stream != NULL) {
        pw_stream_destroy(pw->stream);
    }
    if (pw->core != NULL) {
        pw_core_disconnect(pw->core);
    }
    if (pw->context != NULL) {
        pw_context_destroy(pw->context);
    }
    if (pw->loop != NULL) {
        pw_thread_loop_destroy(pw->loop);
    }
    for (size_t i = 0; i < pw->map_count; i++) {
        munmap(pw->maps[i].addr, pw->maps[i].len);
    }
    free(pw->linear);
    free(pw);
}
