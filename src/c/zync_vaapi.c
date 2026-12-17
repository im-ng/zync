/* Direct VA-API H.264 encoding (Intel/AMD GPUs) without FFmpeg.
 * Uses libva/libva-drm under the MIT license; H.264 output is constrained
 * baseline with packed SPS/PPS, CQP quality matching the former VA-API path. */
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <va/va.h>
#include <va/va_drm.h>
#include <va/va_enc_h264.h>

#include "zync_vaapi.h"

#define ZYNC_VAAPI_THREADS 4
#define ZYNC_VAAPI_RECON_SURFACES 3
#define ZYNC_VAAPI_DESCRIPTION_MAX 512
#define ZYNC_VAAPI_PACKED_MAX 512
#define ZYNC_VAAPI_QP 22

struct zync_vaapi;

struct vaapi_worker {
    struct zync_vaapi *enc;
    unsigned index;
    pthread_t thread;
};

struct zync_vaapi {
    int drm_fd;
    VADisplay display;
    VAConfigID config;
    VAContextID context;
    VASurfaceID input_surface;
    VASurfaceID recon_surfaces[ZYNC_VAAPI_RECON_SURFACES];
    VAImage image;
    int image_created;
    unsigned recon_index;
    uint32_t width;
    uint32_t height;
    uint32_t aligned_width;
    uint32_t aligned_height;
    uint32_t width_mbs;
    uint32_t height_mbs;
    uint32_t fps;
    uint32_t bitrate_kbps;
    uint32_t frame_num;
    uint16_t idr_pic_id;
    int have_reference;
    VAPictureH264 reference;
    uint32_t reference_frame_idx;
    int32_t reference_poc;
    uint8_t sps[128];
    size_t sps_length;
    uint8_t pps[128];
    size_t pps_length;
    uint8_t packed_sequence[ZYNC_VAAPI_PACKED_MAX];
    size_t packed_sequence_length;
    uint8_t description[ZYNC_VAAPI_DESCRIPTION_MAX];
    size_t description_length;

    pthread_mutex_t conv_mutex;
    pthread_cond_t conv_start;
    pthread_cond_t conv_done;
    struct vaapi_worker workers[ZYNC_VAAPI_THREADS];
    bool conv_initialized;
    unsigned conv_started;
    bool conv_stop;
    unsigned conv_epoch;
    unsigned conv_finished;
    const uint8_t *conv_pixels;
    int conv_stride;
    uint8_t *conv_y;
    uint8_t *conv_uv;
    int conv_y_pitch;
    int conv_uv_pitch;
};

static char last_error[512] = "";

static void set_error(const char *format, ...) {
    va_list args;
    va_start(args, format);
    vsnprintf(last_error, sizeof(last_error), format, args);
    va_end(args);
}

const char *zync_vaapi_last_error(void) {
    return last_error;
}

const char *zync_vaapi_name(void) {
    return "vaapi";
}

/* ---------- bitstream writer for the H.264 SPS/PPS ---------- */

struct bit_writer {
    uint8_t *data;
    size_t capacity;
    size_t bit_pos;
    bool overflow;
};

static void bw_init(struct bit_writer *bw, uint8_t *data, size_t capacity) {
    memset(data, 0, capacity);
    bw->data = data;
    bw->capacity = capacity;
    bw->bit_pos = 0;
    bw->overflow = false;
}

static void bw_put_bit(struct bit_writer *bw, unsigned bit) {
    const size_t byte = bw->bit_pos >> 3;
    if (byte >= bw->capacity) {
        bw->overflow = true;
        bw->bit_pos++;
        return;
    }
    if (bit != 0) {
        bw->data[byte] |= (uint8_t)(1u << (7 - (bw->bit_pos & 7)));
    }
    bw->bit_pos++;
}

static void bw_put_bits(struct bit_writer *bw, uint32_t value, unsigned count) {
    for (unsigned i = 0; i < count; i++) {
        unsigned shift = count - 1 - i;
        bw_put_bit(bw, (value >> shift) & 1u);
    }
}

static void bw_put_ue(struct bit_writer *bw, uint32_t value) {
    const uint32_t code_num = value + 1;
    unsigned bits = 0;
    for (uint32_t v = code_num; v > 0; v >>= 1) bits++;
    for (unsigned i = 1; i < bits; i++) bw_put_bit(bw, 0);
    bw_put_bits(bw, code_num, bits);
}

static void bw_put_se(struct bit_writer *bw, int32_t value) {
    uint32_t mapped;
    if (value <= 0) {
        mapped = (uint32_t)(-2 * value);
    } else {
        mapped = (uint32_t)(2 * value - 1);
    }
    bw_put_ue(bw, mapped);
}

/* Insert emulation-prevention bytes after the NAL header. `rbsp` starts with
 * the NAL header byte and has `rbsp_length` bytes ending with trailing bits. */
static bool escape_nal(const uint8_t *rbsp, size_t rbsp_length,
    uint8_t *out, size_t capacity, size_t *out_length) {
    if (rbsp_length == 0 || capacity < 2) return false;
    size_t p = 0;
    out[p++] = rbsp[0];
    unsigned zeros = 0;
    for (size_t i = 1; i < rbsp_length; i++) {
        const uint8_t byte = rbsp[i];
        if (zeros == 2 && byte <= 3) {
            if (p >= capacity) return false;
            out[p++] = 3;
            zeros = 0;
        }
        if (p >= capacity) return false;
        out[p++] = byte;
        if (byte == 0) {
            zeros++;
        } else {
            zeros = 0;
        }
    }
    *out_length = p;
    return true;
}

static uint8_t choose_level_idc(uint32_t width_mbs, uint32_t height_mbs,
    uint32_t fps) {
    const uint64_t mbs = (uint64_t)width_mbs * height_mbs;
    const uint64_t mbps = mbs * fps;
    if (mbs <= 3600 && mbps <= 108000) return 31;
    if (mbs <= 5120 && mbps <= 216000) return 32;
    if (mbs <= 8192 && mbps <= 245760) return 40;
    if (mbs <= 8704 && mbps <= 522240) return 42;
    if (mbs <= 22080 && mbps <= 589824) return 50;
    if (mbs <= 36864 && mbps <= 983040) return 51;
    return 52;
}

static bool build_sequence_headers(struct zync_vaapi *enc, uint32_t level_idc) {
    struct bit_writer bw;
    uint8_t raw[128];
    /* SPS NAL header: nal_ref_idc=3, nal_unit_type=7. */
    raw[0] = 0x67;
    bw_init(&bw, raw + 1, sizeof(raw) - 1);
    bw_put_bits(&bw, 66, 8); /* profile_idc: baseline/constrained baseline */
    bw_put_bits(&bw, 1, 1); /* constraint_set0_flag */
    bw_put_bits(&bw, 1, 1); /* constraint_set1_flag */
    bw_put_bits(&bw, 0, 6);
    bw_put_bits(&bw, level_idc, 8);
    bw_put_ue(&bw, 0); /* seq_parameter_set_id */
    bw_put_ue(&bw, 0); /* log2_max_frame_num_minus4 */
    bw_put_ue(&bw, 2); /* pic_order_cnt_type */
    bw_put_ue(&bw, 1); /* max_num_ref_frames */
    bw_put_bit(&bw, 0); /* gaps_in_frame_num_value_allowed_flag */
    bw_put_ue(&bw, enc->width_mbs - 1);
    bw_put_ue(&bw, enc->height_mbs - 1);
    bw_put_bit(&bw, 1); /* frame_mbs_only_flag */
    bw_put_bit(&bw, 1); /* direct_8x8_inference_flag */
    const uint32_t crop_x = (enc->width_mbs * 16 - enc->width) / 2;
    const uint32_t crop_y = (enc->height_mbs * 16 - enc->height) / 2;
    const bool crop = crop_x != 0 || crop_y != 0;
    bw_put_bit(&bw, crop ? 1 : 0);
    if (crop) {
        bw_put_ue(&bw, 0); /* left */
        bw_put_ue(&bw, crop_x); /* right */
        bw_put_ue(&bw, 0); /* top */
        bw_put_ue(&bw, crop_y); /* bottom */
    }
    bw_put_bit(&bw, 0); /* vui_parameters_present_flag */
    bw_put_bit(&bw, 1); /* rbsp_stop_one_bit */
    while ((bw.bit_pos & 7) != 0) bw_put_bit(&bw, 0);
    if (bw.overflow) {
        set_error("VA-API SPS generation overflow");
        return false;
    }
    const size_t raw_sps_length = 1 + ((bw.bit_pos + 7) / 8);
    if (!escape_nal(raw, raw_sps_length, enc->sps, sizeof(enc->sps),
            &enc->sps_length)) {
        set_error("VA-API SPS generation failed");
        return false;
    }

    /* PPS NAL header: nal_ref_idc=3, nal_unit_type=8. */
    raw[0] = 0x68;
    bw_init(&bw, raw + 1, sizeof(raw) - 1);
    bw_put_ue(&bw, 0); /* pic_parameter_set_id */
    bw_put_ue(&bw, 0); /* seq_parameter_set_id */
    bw_put_bit(&bw, 0); /* entropy_coding_mode_flag: CAVLC */
    bw_put_bit(&bw, 0); /* bottom_field_pic_order_in_frame_present_flag */
    bw_put_ue(&bw, 0); /* num_slice_groups_minus1 */
    bw_put_ue(&bw, 0); /* num_ref_idx_l0_default_active_minus1 */
    bw_put_ue(&bw, 0); /* num_ref_idx_l1_default_active_minus1 */
    bw_put_bit(&bw, 0); /* weighted_pred_flag */
    bw_put_bits(&bw, 0, 2); /* weighted_bipred_idc */
    bw_put_se(&bw, 0); /* pic_init_qp_minus26 */
    bw_put_se(&bw, 0); /* pic_init_qs_minus26 */
    bw_put_se(&bw, 0); /* chroma_qp_index_offset */
    bw_put_bit(&bw, 1); /* deblocking_filter_control_present_flag */
    bw_put_bit(&bw, 0); /* constrained_intra_pred_flag */
    bw_put_bit(&bw, 0); /* redundant_pic_cnt_present_flag */
    bw_put_bit(&bw, 1); /* rbsp_stop_one_bit */
    while ((bw.bit_pos & 7) != 0) bw_put_bit(&bw, 0);
    if (bw.overflow) {
        set_error("VA-API PPS generation overflow");
        return false;
    }
    const size_t raw_pps_length = 1 + ((bw.bit_pos + 7) / 8);
    if (!escape_nal(raw, raw_pps_length, enc->pps, sizeof(enc->pps),
            &enc->pps_length)) {
        set_error("VA-API PPS generation failed");
        return false;
    }

    /* Packed sequence header contains start-code-prefixed SPS and PPS. */
    size_t p = 0;
    if (4 + enc->sps_length + 4 + enc->pps_length > sizeof(enc->packed_sequence)) {
        set_error("VA-API packed parameter sets are too large");
        return false;
    }
    enc->packed_sequence[p++] = 0;
    enc->packed_sequence[p++] = 0;
    enc->packed_sequence[p++] = 0;
    enc->packed_sequence[p++] = 1;
    memcpy(enc->packed_sequence + p, enc->sps, enc->sps_length);
    p += enc->sps_length;
    enc->packed_sequence[p++] = 0;
    enc->packed_sequence[p++] = 0;
    enc->packed_sequence[p++] = 0;
    enc->packed_sequence[p++] = 1;
    memcpy(enc->packed_sequence + p, enc->pps, enc->pps_length);
    p += enc->pps_length;
    enc->packed_sequence_length = p;

    if (11 + enc->sps_length + enc->pps_length > sizeof(enc->description)) {
        set_error("VA-API decoder description is too large");
        return false;
    }
    p = 0;
    enc->description[p++] = 1;
    enc->description[p++] = enc->sps[1];
    enc->description[p++] = enc->sps[2];
    enc->description[p++] = enc->sps[3];
    enc->description[p++] = 0xff;
    enc->description[p++] = 0xe1;
    enc->description[p++] = (uint8_t)(enc->sps_length >> 8);
    enc->description[p++] = (uint8_t)enc->sps_length;
    memcpy(enc->description + p, enc->sps, enc->sps_length);
    p += enc->sps_length;
    enc->description[p++] = 1;
    enc->description[p++] = (uint8_t)(enc->pps_length >> 8);
    enc->description[p++] = (uint8_t)enc->pps_length;
    memcpy(enc->description + p, enc->pps, enc->pps_length);
    p += enc->pps_length;
    enc->description_length = p;
    return true;
}

/* ---------- BGRA -> NV12 conversion workers ---------- */

static inline uint8_t clamp_u8(int value) {
    if (value < 0) return 0;
    if (value > 255) return 255;
    return (uint8_t)value;
}

static void convert_slice(struct zync_vaapi *enc, unsigned index) {
    const int rows = (int)enc->aligned_height;
    const int width = (int)enc->width;
    const int height = (int)enc->height;
    const int aligned_width = (int)enc->aligned_width;
    const int start = (((int)rows * (int)index) / ZYNC_VAAPI_THREADS) & ~1;
    int end = (index + 1 == ZYNC_VAAPI_THREADS)
        ? (rows & ~1)
        : ((((int)rows * (int)(index + 1)) / ZYNC_VAAPI_THREADS) & ~1);
    if (end < start) end = start;
    const uint8_t *pixels = enc->conv_pixels;
    const int stride = enc->conv_stride;
    for (int y = start; y < end; y += 2) {
        uint8_t *y0 = enc->conv_y + (size_t)y * (size_t)enc->conv_y_pitch;
        uint8_t *y1 = enc->conv_y + (size_t)(y + 1) * (size_t)enc->conv_y_pitch;
        uint8_t *uv = enc->conv_uv + (size_t)(y / 2) * (size_t)enc->conv_uv_pitch;
        for (int x = 0; x < aligned_width; x += 2) {
            uint32_t r_sum = 0, g_sum = 0, b_sum = 0;
            for (int dy = 0; dy < 2; dy++) {
                const int sy = y + dy;
                uint8_t *ydst = dy == 0 ? y0 : y1;
                for (int dx = 0; dx < 2; dx++) {
                    const int sx = x + dx;
                    int r = 0, g = 0, b = 0;
                    if (sx < width && sy < height) {
                        const uint8_t *p = pixels + (size_t)sy * (size_t)stride +
                            (size_t)sx * 4;
                        b = p[0];
                        g = p[1];
                        r = p[2];
                    }
                    const int yv = (77 * r + 150 * g + 29 * b + 128) >> 8;
                    ydst[sx] = (uint8_t)yv;
                    r_sum += (uint32_t)r;
                    g_sum += (uint32_t)g;
                    b_sum += (uint32_t)b;
                }
            }
            const int r = (int)(r_sum / 4);
            const int g = (int)(g_sum / 4);
            const int b = (int)(b_sum / 4);
            const int u = (((-43 * r - 85 * g + 128 * b + 128) >> 8) + 128);
            const int v = (((128 * r - 107 * g - 21 * b + 128) >> 8) + 128);
            uv[x] = clamp_u8(u);
            uv[x + 1] = clamp_u8(v);
        }
    }
}

static void *conversion_worker(void *argument) {
    struct vaapi_worker *worker = argument;
    struct zync_vaapi *enc = worker->enc;
    const unsigned index = worker->index;
    unsigned seen_epoch = 0;
    pthread_mutex_lock(&enc->conv_mutex);
    for (;;) {
        while (!enc->conv_stop && enc->conv_epoch == seen_epoch) {
            pthread_cond_wait(&enc->conv_start, &enc->conv_mutex);
        }
        if (enc->conv_stop) break;
        seen_epoch = enc->conv_epoch;
        pthread_mutex_unlock(&enc->conv_mutex);
        convert_slice(enc, index);
        pthread_mutex_lock(&enc->conv_mutex);
        enc->conv_finished++;
        if (enc->conv_finished == ZYNC_VAAPI_THREADS) {
            pthread_cond_signal(&enc->conv_done);
        }
    }
    pthread_mutex_unlock(&enc->conv_mutex);
    return NULL;
}

static int start_conversion_workers(struct zync_vaapi *enc) {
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
    for (unsigned i = 0; i < ZYNC_VAAPI_THREADS; i++) {
        enc->workers[i].enc = enc;
        enc->workers[i].index = i;
        if (pthread_create(&enc->workers[i].thread, NULL, conversion_worker,
                &enc->workers[i]) != 0) {
            set_error("could not start VA-API conversion worker");
            return -1;
        }
        enc->conv_started++;
    }
    return 0;
}

static void stop_conversion_workers(struct zync_vaapi *enc) {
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

/* ---------- VA-API lifecycle ---------- */

static void cleanup(struct zync_vaapi *enc) {
    if (enc == NULL) return;
    stop_conversion_workers(enc);
    if (enc->display != NULL) {
        if (enc->image_created) {
            vaDestroyImage(enc->display, enc->image.image_id);
            enc->image_created = 0;
        }
        if (enc->context != VA_INVALID_ID) {
            vaDestroyContext(enc->display, enc->context);
            enc->context = VA_INVALID_ID;
        }
        if (enc->config != VA_INVALID_ID) {
            vaDestroyConfig(enc->display, enc->config);
            enc->config = VA_INVALID_ID;
        }
        if (enc->input_surface != VA_INVALID_SURFACE) {
            vaDestroySurfaces(enc->display, &enc->input_surface, 1);
            enc->input_surface = VA_INVALID_SURFACE;
        }
        int recon_count = 0;
        for (int i = 0; i < ZYNC_VAAPI_RECON_SURFACES; i++) {
            if (enc->recon_surfaces[i] != VA_INVALID_SURFACE) recon_count++;
        }
        if (recon_count > 0) {
            vaDestroySurfaces(enc->display, enc->recon_surfaces, recon_count);
            for (int i = 0; i < ZYNC_VAAPI_RECON_SURFACES; i++) {
                enc->recon_surfaces[i] = VA_INVALID_SURFACE;
            }
        }
        vaTerminate(enc->display);
        enc->display = NULL;
    }
    if (enc->drm_fd >= 0) {
        close(enc->drm_fd);
        enc->drm_fd = -1;
    }
}

static int find_profile_entrypoint(VADisplay display, VAProfile *profile_out,
    VAEntrypoint *entrypoint_out) {
    const VAProfile profiles[] = {
        VAProfileH264ConstrainedBaseline,
        VAProfileH264Main,
        VAProfileH264High,
    };
    const VAEntrypoint entrypoints[] = {
        VAEntrypointEncSlice,
        VAEntrypointEncSliceLP,
    };
    for (size_t p = 0; p < sizeof(profiles) / sizeof(profiles[0]); p++) {
        VAEntrypoint list[16];
        int count = 0;
        if (vaQueryConfigEntrypoints(display, profiles[p], list, &count) !=
            VA_STATUS_SUCCESS) {
            continue;
        }
        for (size_t e = 0; e < sizeof(entrypoints) / sizeof(entrypoints[0]); e++) {
            for (int i = 0; i < count; i++) {
                if (list[i] == entrypoints[e]) {
                    *profile_out = profiles[p];
                    *entrypoint_out = entrypoints[e];
                    return 0;
                }
            }
        }
    }
    return -1;
}

static int open_display(struct zync_vaapi *enc) {
    const char *device = getenv("ZYNC_VAAPI_DEVICE");
    int fd = -1;
    if (device != NULL && device[0] != '\0') {
        fd = open(device, O_RDWR);
        if (fd < 0) {
            set_error("could not open VA-API device %s: %s", device,
                strerror(errno));
            return -1;
        }
    } else {
        for (int i = 128; i <= 131; i++) {
            char path[64];
            snprintf(path, sizeof(path), "/dev/dri/renderD%d", i);
            fd = open(path, O_RDWR);
            if (fd >= 0) break;
        }
        if (fd < 0) {
            set_error("could not open a VA-API DRM render node (/dev/dri/renderD128)");
            return -1;
        }
    }
    enc->drm_fd = fd;
    enc->display = vaGetDisplayDRM(fd);
    if (enc->display == NULL) {
        set_error("vaGetDisplayDRM failed");
        return -1;
    }
    int major = 0, minor = 0;
    VAStatus status = vaInitialize(enc->display, &major, &minor);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaInitialize failed: %s", vaErrorStr(status));
        enc->display = NULL;
        return -1;
    }
    return 0;
}

static int create_surfaces(VADisplay display, uint32_t width, uint32_t height,
    VASurfaceID *surfaces, unsigned count, const char *what) {
    VASurfaceAttrib attrib;
    memset(&attrib, 0, sizeof(attrib));
    attrib.type = VASurfaceAttribPixelFormat;
    attrib.flags = VA_SURFACE_ATTRIB_SETTABLE;
    attrib.value.type = VAGenericValueTypeInteger;
    attrib.value.value.i = VA_FOURCC_NV12;
    VAStatus status = vaCreateSurfaces(display, VA_RT_FORMAT_YUV420,
        width, height, surfaces, count, &attrib, 1);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaCreateSurfaces (%s) failed: %s", what, vaErrorStr(status));
        return -1;
    }
    return 0;
}

int zync_vaapi_open(struct zync_vaapi **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    if (out != NULL) *out = NULL;
    last_error[0] = '\0';
    if (width == 0 || height == 0 || fps == 0 || bitrate_kbps == 0) {
        set_error("invalid VA-API encoder dimensions or rate");
        return -1;
    }
    struct zync_vaapi *enc = (struct zync_vaapi *)calloc(1, sizeof(*enc));
    if (enc == NULL) {
        set_error("out of memory");
        return -1;
    }
    enc->drm_fd = -1;
    enc->config = VA_INVALID_ID;
    enc->context = VA_INVALID_ID;
    enc->input_surface = VA_INVALID_SURFACE;
    for (int i = 0; i < ZYNC_VAAPI_RECON_SURFACES; i++) {
        enc->recon_surfaces[i] = VA_INVALID_SURFACE;
    }
    enc->width = width;
    enc->height = height;
    enc->width_mbs = (width + 15) / 16;
    enc->height_mbs = (height + 15) / 16;
    enc->aligned_width = enc->width_mbs * 16;
    enc->aligned_height = enc->height_mbs * 16;
    enc->fps = fps;
    enc->bitrate_kbps = bitrate_kbps;

    if (open_display(enc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    VAProfile profile;
    VAEntrypoint entrypoint;
    if (find_profile_entrypoint(enc->display, &profile, &entrypoint) != 0) {
        set_error("no VA-API H.264 encoder entrypoint found");
        cleanup(enc);
        free(enc);
        return -1;
    }
    const uint32_t level_idc = choose_level_idc(enc->width_mbs,
        enc->height_mbs, fps);
    if (!build_sequence_headers(enc, level_idc)) {
        cleanup(enc);
        free(enc);
        return -1;
    }

    VAConfigAttrib attribs[3];
    memset(attribs, 0, sizeof(attribs));
    attribs[0].type = VAConfigAttribRTFormat;
    attribs[0].value = VA_RT_FORMAT_YUV420;
    attribs[1].type = VAConfigAttribRateControl;
    attribs[1].value = VA_RC_CQP;
    attribs[2].type = VAConfigAttribEncPackedHeaders;
    attribs[2].value = VA_ENC_PACKED_HEADER_SEQUENCE;
    VAStatus status = vaCreateConfig(enc->display, profile, entrypoint,
        attribs, 3, &enc->config);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaCreateConfig failed: %s", vaErrorStr(status));
        cleanup(enc);
        free(enc);
        return -1;
    }
    if (create_surfaces(enc->display, enc->aligned_width, enc->aligned_height,
            &enc->input_surface, 1, "input") != 0 ||
        create_surfaces(enc->display, enc->aligned_width, enc->aligned_height,
            enc->recon_surfaces, ZYNC_VAAPI_RECON_SURFACES, "recon") != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    status = vaCreateContext(enc->display, enc->config,
        enc->aligned_width, enc->aligned_height, VA_PROGRESSIVE,
        enc->recon_surfaces, ZYNC_VAAPI_RECON_SURFACES, &enc->context);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaCreateContext failed: %s", vaErrorStr(status));
        cleanup(enc);
        free(enc);
        return -1;
    }
    VAImageFormat format;
    memset(&format, 0, sizeof(format));
    format.fourcc = VA_FOURCC_NV12;
    format.byte_order = VA_LSB_FIRST;
    format.bits_per_pixel = 12;
    status = vaCreateImage(enc->display, &format,
        (int)enc->aligned_width, (int)enc->aligned_height, &enc->image);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaCreateImage failed: %s", vaErrorStr(status));
        cleanup(enc);
        free(enc);
        return -1;
    }
    enc->image_created = 1;
    if (start_conversion_workers(enc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    *out = enc;
    return 0;
}

void zync_vaapi_close(struct zync_vaapi *enc) {
    if (enc == NULL) return;
    cleanup(enc);
    free(enc);
}

int zync_vaapi_description(const struct zync_vaapi *enc,
    uint8_t *out, size_t capacity, size_t *out_length) {
    if (out_length != NULL) *out_length = 0;
    if (enc == NULL || out == NULL || out_length == NULL ||
        enc->description_length == 0 || enc->description_length > capacity) {
        return -1;
    }
    memcpy(out, enc->description, enc->description_length);
    *out_length = enc->description_length;
    return 0;
}

/* ---------- NAL helpers ---------- */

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
            if (end + 2 >= size) end = size;
            while (end > start && data[end - 1] == 0) end--;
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
        if (type != 1 && type != 5) continue;
        if (type == 5) *saw_idr = true;
        if (position + 4 + nal_length > capacity) {
            set_error("VA-API encoded frame is larger than the output buffer");
            return -1;
        }
        out[position + 0] = (uint8_t)(nal_length >> 24);
        out[position + 1] = (uint8_t)(nal_length >> 16);
        out[position + 2] = (uint8_t)(nal_length >> 8);
        out[position + 3] = (uint8_t)nal_length;
        memcpy(out + position + 4, nal, nal_length);
        position += 4 + nal_length;
    }
    *out_length = position;
    return position > 0 ? 0 : -1;
}

static int append_buffer(VADisplay display, VAContextID context,
    VABufferID *list, int *count, int max_count, VABufferType type,
    size_t size, const void *data) {
    if (*count >= max_count) {
        set_error("too many VA-API parameter buffers");
        return -1;
    }
    VABufferID buffer;
    VAStatus status = vaCreateBuffer(display, context, type,
        (unsigned)size, 1, (void *)data, &buffer);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaCreateBuffer type %d failed: %s", (int)type,
            vaErrorStr(status));
        return -1;
    }
    list[(*count)++] = buffer;
    return 0;
}

static int upload_image(struct zync_vaapi *enc, const uint8_t *pixels,
    uint32_t stride) {
    void *mapped = NULL;
    VAStatus status = vaMapBuffer(enc->display, enc->image.buf, &mapped);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaMapBuffer image failed: %s", vaErrorStr(status));
        return -1;
    }
    uint8_t *base = (uint8_t *)mapped;
    uint8_t *y_plane = base + enc->image.offsets[0];
    uint8_t *uv_plane = base + enc->image.offsets[1];
    pthread_mutex_lock(&enc->conv_mutex);
    enc->conv_pixels = pixels;
    enc->conv_stride = (int)stride;
    enc->conv_y = y_plane;
    enc->conv_uv = uv_plane;
    enc->conv_y_pitch = (int)enc->image.pitches[0];
    enc->conv_uv_pitch = (int)enc->image.pitches[1];
    enc->conv_finished = 0;
    enc->conv_epoch++;
    pthread_cond_broadcast(&enc->conv_start);
    while (enc->conv_finished < ZYNC_VAAPI_THREADS) {
        pthread_cond_wait(&enc->conv_done, &enc->conv_mutex);
    }
    pthread_mutex_unlock(&enc->conv_mutex);
    status = vaUnmapBuffer(enc->display, enc->image.buf);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaUnmapBuffer image failed: %s", vaErrorStr(status));
        return -1;
    }
    status = vaPutImage(enc->display, enc->input_surface, enc->image.image_id,
        0, 0, enc->aligned_width, enc->aligned_height,
        0, 0, enc->aligned_width, enc->aligned_height);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaPutImage failed: %s", vaErrorStr(status));
        return -1;
    }
    return 0;
}

static int encode_frame(struct zync_vaapi *enc, const uint8_t *pixels,
    uint32_t stride, int force_keyframe, uint8_t *out, size_t out_capacity,
    size_t *out_length, int *keyframe) {
    if (upload_image(enc, pixels, stride) != 0) return -1;

    const bool idr = !enc->have_reference || force_keyframe != 0;
    if (idr) {
        enc->frame_num = 0;
    }
    const uint32_t frame_num = enc->frame_num;
    const VASurfaceID recon =
        enc->recon_surfaces[enc->recon_index % ZYNC_VAAPI_RECON_SURFACES];
    enc->recon_index++;

    VABufferID coded_buf = VA_INVALID_ID;
    VAStatus status = vaCreateBuffer(enc->display, enc->context,
        VAEncCodedBufferType,
        3u * enc->aligned_width * enc->aligned_height + (1u << 16),
        1, NULL, &coded_buf);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaCreateBuffer coded output failed: %s", vaErrorStr(status));
        return -1;
    }
    VABufferID buffers[8];
    int buffer_count = 0;
    int result = -1;

    if (idr) {
        VAEncSequenceParameterBufferH264 vseq;
        memset(&vseq, 0, sizeof(vseq));
        vseq.seq_parameter_set_id = 0;
        vseq.level_idc = choose_level_idc(enc->width_mbs, enc->height_mbs,
            enc->fps);
        vseq.intra_period = enc->fps * 4;
        vseq.intra_idr_period = enc->fps * 4;
        vseq.ip_period = 1;
        vseq.bits_per_second = enc->bitrate_kbps * 1000;
        vseq.max_num_ref_frames = 1;
        vseq.picture_width_in_mbs = (uint16_t)enc->width_mbs;
        vseq.picture_height_in_mbs = (uint16_t)enc->height_mbs;
        vseq.seq_fields.bits.chroma_format_idc = 1;
        vseq.seq_fields.bits.frame_mbs_only_flag = 1;
        vseq.seq_fields.bits.mb_adaptive_frame_field_flag = 0;
        vseq.seq_fields.bits.seq_scaling_matrix_present_flag = 0;
        vseq.seq_fields.bits.direct_8x8_inference_flag = 1;
        vseq.seq_fields.bits.log2_max_frame_num_minus4 = 0;
        vseq.seq_fields.bits.pic_order_cnt_type = 2;
        vseq.seq_fields.bits.log2_max_pic_order_cnt_lsb_minus4 = 0;
        vseq.seq_fields.bits.delta_pic_order_always_zero_flag = 0;
        vseq.bit_depth_luma_minus8 = 0;
        vseq.bit_depth_chroma_minus8 = 0;
        const uint32_t crop_x = (enc->width_mbs * 16 - enc->width) / 2;
        const uint32_t crop_y = (enc->height_mbs * 16 - enc->height) / 2;
        vseq.frame_cropping_flag = (crop_x != 0 || crop_y != 0) ? 1 : 0;
        vseq.frame_crop_left_offset = 0;
        vseq.frame_crop_right_offset = crop_x;
        vseq.frame_crop_top_offset = 0;
        vseq.frame_crop_bottom_offset = crop_y;
        vseq.vui_parameters_present_flag = 0;
        if (append_buffer(enc->display, enc->context, buffers, &buffer_count,
                8, VAEncSequenceParameterBufferType, sizeof(vseq), &vseq) != 0) {
            goto done;
        }
        VAEncPackedHeaderParameterBuffer packed;
        memset(&packed, 0, sizeof(packed));
        packed.type = VAEncPackedHeaderSequence;
        packed.bit_length = (uint32_t)(enc->packed_sequence_length * 8);
        packed.has_emulation_bytes = 1;
        if (append_buffer(enc->display, enc->context, buffers, &buffer_count,
                8, VAEncPackedHeaderParameterBufferType,
                sizeof(packed), &packed) != 0 ||
            append_buffer(enc->display, enc->context, buffers, &buffer_count,
                8, VAEncPackedHeaderDataBufferType,
                enc->packed_sequence_length, enc->packed_sequence) != 0) {
            goto done;
        }
    }

    VAEncPictureParameterBufferH264 vpic;
    memset(&vpic, 0, sizeof(vpic));
    vpic.CurrPic.picture_id = recon;
    vpic.CurrPic.frame_idx = frame_num;
    vpic.CurrPic.flags = 0;
    vpic.CurrPic.TopFieldOrderCnt = (int32_t)(frame_num * 2);
    vpic.CurrPic.BottomFieldOrderCnt = (int32_t)(frame_num * 2);
    for (int i = 0; i < 16; i++) {
        vpic.ReferenceFrames[i].picture_id = VA_INVALID_ID;
        vpic.ReferenceFrames[i].flags = VA_PICTURE_H264_INVALID;
    }
    if (!idr && enc->have_reference) {
        vpic.ReferenceFrames[0] = enc->reference;
    }
    vpic.coded_buf = coded_buf;
    vpic.pic_parameter_set_id = 0;
    vpic.seq_parameter_set_id = 0;
    vpic.frame_num = (uint16_t)frame_num;
    vpic.pic_init_qp = 26;
    vpic.num_ref_idx_l0_active_minus1 = 0;
    vpic.num_ref_idx_l1_active_minus1 = 0;
    vpic.chroma_qp_index_offset = 0;
    vpic.second_chroma_qp_index_offset = 0;
    vpic.pic_fields.bits.idr_pic_flag = idr ? 1 : 0;
    vpic.pic_fields.bits.reference_pic_flag = 1;
    vpic.pic_fields.bits.entropy_coding_mode_flag = 0;
    vpic.pic_fields.bits.weighted_pred_flag = 0;
    vpic.pic_fields.bits.weighted_bipred_idc = 0;
    vpic.pic_fields.bits.constrained_intra_pred_flag = 0;
    vpic.pic_fields.bits.transform_8x8_mode_flag = 0;
    vpic.pic_fields.bits.deblocking_filter_control_present_flag = 1;
    vpic.pic_fields.bits.redundant_pic_cnt_present_flag = 0;
    vpic.pic_fields.bits.pic_order_present_flag = 0;
    vpic.pic_fields.bits.pic_scaling_matrix_present_flag = 0;
    if (append_buffer(enc->display, enc->context, buffers, &buffer_count,
            8, VAEncPictureParameterBufferType, sizeof(vpic), &vpic) != 0) {
        goto done;
    }

    VAEncSliceParameterBufferH264 vslice;
    memset(&vslice, 0, sizeof(vslice));
    vslice.macroblock_address = 0;
    vslice.num_macroblocks = enc->width_mbs * enc->height_mbs;
    vslice.macroblock_info = VA_INVALID_ID;
    vslice.slice_type = idr ? 2 : 0;
    vslice.pic_parameter_set_id = 0;
    vslice.idr_pic_id = idr ? enc->idr_pic_id : 0;
    vslice.pic_order_cnt_lsb = 0;
    vslice.direct_spatial_mv_pred_flag = 1;
    vslice.num_ref_idx_active_override_flag = 0;
    vslice.num_ref_idx_l0_active_minus1 = 0;
    vslice.num_ref_idx_l1_active_minus1 = 0;
    for (int i = 0; i < 32; i++) {
        vslice.RefPicList0[i].picture_id = VA_INVALID_ID;
        vslice.RefPicList0[i].flags = VA_PICTURE_H264_INVALID;
        vslice.RefPicList1[i].picture_id = VA_INVALID_ID;
        vslice.RefPicList1[i].flags = VA_PICTURE_H264_INVALID;
    }
    if (!idr && enc->have_reference) {
        vslice.RefPicList0[0] = enc->reference;
    }
    vslice.slice_qp_delta = (int8_t)(ZYNC_VAAPI_QP - 26);
    vslice.disable_deblocking_filter_idc = 0;
    vslice.slice_alpha_c0_offset_div2 = 0;
    vslice.slice_beta_offset_div2 = 0;
    if (append_buffer(enc->display, enc->context, buffers, &buffer_count,
            8, VAEncSliceParameterBufferType, sizeof(vslice), &vslice) != 0) {
        goto done;
    }

    status = vaBeginPicture(enc->display, enc->context, enc->input_surface);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaBeginPicture failed: %s", vaErrorStr(status));
        goto done;
    }
    status = vaRenderPicture(enc->display, enc->context, buffers, buffer_count);
    if (status != VA_STATUS_SUCCESS) {
        vaEndPicture(enc->display, enc->context);
        set_error("vaRenderPicture failed: %s", vaErrorStr(status));
        goto done;
    }
    status = vaEndPicture(enc->display, enc->context);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaEndPicture failed: %s", vaErrorStr(status));
        goto done;
    }
    status = vaSyncSurface(enc->display, enc->input_surface);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaSyncSurface failed: %s", vaErrorStr(status));
        goto done;
    }

    VACodedBufferSegment *segment = NULL;
    status = vaMapBuffer(enc->display, coded_buf, (void **)&segment);
    if (status != VA_STATUS_SUCCESS) {
        set_error("vaMapBuffer coded output failed: %s", vaErrorStr(status));
        goto done;
    }
    if (segment == NULL) {
        vaUnmapBuffer(enc->display, coded_buf);
        set_error("VA-API returned an empty coded buffer");
        goto done;
    }
    size_t raw_size = 0;
    for (VACodedBufferSegment *s = segment; s != NULL; s = (VACodedBufferSegment *)s->next) {
        raw_size += s->size;
    }
    uint8_t *raw = (uint8_t *)malloc(raw_size > 0 ? raw_size : 1);
    if (raw == NULL) {
        vaUnmapBuffer(enc->display, coded_buf);
        set_error("out of memory");
        goto done;
    }
    size_t raw_pos = 0;
    for (VACodedBufferSegment *s = segment; s != NULL; s = (VACodedBufferSegment *)s->next) {
        if (s->size > 0 && s->buf != NULL) {
            memcpy(raw + raw_pos, s->buf, s->size);
            raw_pos += s->size;
        }
    }
    vaUnmapBuffer(enc->display, coded_buf);

    bool saw_idr = false;
    if (nals_to_avcc(raw, raw_pos, out, out_capacity, out_length,
            &saw_idr) != 0) {
        free(raw);
        if (last_error[0] == '\0') {
            set_error("VA-API encoded packet had no usable slices");
        }
        goto done;
    }
    free(raw);
    *keyframe = (idr || saw_idr) ? 1 : 0;

    if (idr) {
        enc->idr_pic_id++;
        enc->frame_num = 1;
    } else {
        enc->frame_num = (frame_num + 1) & 0x0f;
    }
    enc->reference.picture_id = recon;
    enc->reference.frame_idx = frame_num;
    enc->reference.flags = VA_PICTURE_H264_SHORT_TERM_REFERENCE;
    enc->reference.TopFieldOrderCnt = (int32_t)(frame_num * 2);
    enc->reference.BottomFieldOrderCnt = (int32_t)(frame_num * 2);
    enc->have_reference = 1;
    result = 1;

done:
    for (int i = 0; i < buffer_count; i++) {
        vaDestroyBuffer(enc->display, buffers[i]);
    }
    if (coded_buf != VA_INVALID_ID) {
        vaDestroyBuffer(enc->display, coded_buf);
    }
    return result;
}

int zync_vaapi_encode(struct zync_vaapi *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)pts_us;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    if (enc == NULL || pixels == NULL || out == NULL ||
        out_length == NULL || keyframe == NULL) {
        return -1;
    }
    if (enc->display == NULL) return -1;
    return encode_frame(enc, pixels, stride, force_keyframe, out,
        out_capacity, out_length, keyframe);
}

int zync_vaapi_flush(struct zync_vaapi *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)enc;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    return 0;
}
