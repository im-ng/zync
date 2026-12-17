/* Hardware H.264 backend dispatcher. VA-API and NVENC are implemented
 * directly in zync_vaapi.c and zync_nvenc.c without FFmpeg. */
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "zync_hw.h"
#include "zync_nvenc.h"
#include "zync_vaapi.h"

struct zync_hw {
    int backend;
    union {
        struct zync_vaapi *vaapi;
        struct zync_nvenc *nvenc;
    } impl;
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

int zync_hw_open(struct zync_hw **out, int backend,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    if (out != NULL) *out = NULL;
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
        struct zync_hw *enc = (struct zync_hw *)calloc(1, sizeof(*enc));
        if (enc == NULL) {
            set_error("out of memory");
            return -1;
        }
        enc->backend = attempts[i];
        if (attempts[i] == ZYNC_HW_VAAPI) {
            if (zync_vaapi_open(&enc->impl.vaapi, width, height, fps,
                    bitrate_kbps) == 0 && enc->impl.vaapi != NULL) {
                *out = enc;
                return 0;
            }
            set_error("%s", zync_vaapi_last_error());
        } else {
            if (zync_nvenc_open(&enc->impl.nvenc, width, height, fps,
                    bitrate_kbps) == 0 && enc->impl.nvenc != NULL) {
                *out = enc;
                return 0;
            }
            set_error("%s", zync_nvenc_last_error());
        }
        free(enc);
        if (backend != ZYNC_HW_AUTO) return -1;
    }
    return -1;
}

void zync_hw_close(struct zync_hw *enc) {
    if (enc == NULL) return;
    if (enc->backend == ZYNC_HW_VAAPI) {
        zync_vaapi_close(enc->impl.vaapi);
    } else if (enc->backend == ZYNC_HW_NVENC) {
        zync_nvenc_close(enc->impl.nvenc);
    }
    free(enc);
}

int zync_hw_description(const struct zync_hw *enc,
    uint8_t *out, size_t capacity, size_t *length) {
    if (enc == NULL) return -1;
    if (enc->backend == ZYNC_HW_VAAPI) {
        return zync_vaapi_description(enc->impl.vaapi, out, capacity, length);
    }
    if (enc->backend == ZYNC_HW_NVENC) {
        return zync_nvenc_description(enc->impl.nvenc, out, capacity, length);
    }
    return -1;
}

int zync_hw_encode(struct zync_hw *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    if (enc == NULL) return -1;
    if (enc->backend == ZYNC_HW_VAAPI) {
        return zync_vaapi_encode(enc->impl.vaapi, pixels, stride, pts_us,
            force_keyframe, out, out_capacity, out_length, keyframe);
    }
    if (enc->backend == ZYNC_HW_NVENC) {
        return zync_nvenc_encode(enc->impl.nvenc, pixels, stride, pts_us,
            force_keyframe, out, out_capacity, out_length, keyframe);
    }
    return -1;
}

int zync_hw_flush(struct zync_hw *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    if (enc == NULL) return -1;
    if (enc->backend == ZYNC_HW_VAAPI) {
        return zync_vaapi_flush(enc->impl.vaapi, out, out_capacity,
            out_length, keyframe);
    }
    if (enc->backend == ZYNC_HW_NVENC) {
        return zync_nvenc_flush(enc->impl.nvenc, out, out_capacity,
            out_length, keyframe);
    }
    return -1;
}
