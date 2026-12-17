/* Direct NVENC H.264 encoding (NVIDIA GPUs) without FFmpeg.
 * Loads the NVIDIA driver interfaces dynamically: libnvidia-encode.so.1 for
 * NVENC and libcuda.so.1 for the CUDA context NVENC requires. The MIT-licensed
 * nvEncodeAPI.h header is vendored here; no NVIDIA library is linked at build
 * time and no GPL runtime library is involved. */
#include <dlfcn.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "nvEncodeAPI.h"
#include "zync_nvenc.h"

#define ZYNC_NVENC_BUFFERS 4
#define ZYNC_NVENC_THREADS 4
#define ZYNC_NVENC_DESCRIPTION_MAX 512

/* Minimal CUDA driver API declarations used only to create/select a context. */
typedef int CUresult;
typedef int CUdevice;
typedef void *CUcontext;
typedef CUresult (*cuInit_fn)(unsigned int);
typedef CUresult (*cuDeviceGetCount_fn)(int *);
typedef CUresult (*cuDeviceGet_fn)(CUdevice *, int);
typedef CUresult (*cuCtxCreate_fn)(CUcontext *, unsigned int, CUdevice);
typedef CUresult (*cuCtxSetCurrent_fn)(CUcontext);
typedef CUresult (*cuCtxDestroy_fn)(CUcontext);

struct cuda_api {
    void *library;
    cuInit_fn cuInit;
    cuDeviceGetCount_fn cuDeviceGetCount;
    cuDeviceGet_fn cuDeviceGet;
    cuCtxCreate_fn cuCtxCreate;
    cuCtxSetCurrent_fn cuCtxSetCurrent;
    cuCtxDestroy_fn cuCtxDestroy;
};

struct nvenc_api {
    void *library;
    NV_ENCODE_API_FUNCTION_LIST list;
};

struct zync_nvenc;

struct nvenc_worker {
    struct zync_nvenc *enc;
    unsigned index;
    pthread_t thread;
};

struct zync_nvenc {
    struct nvenc_api nvenc;
    struct cuda_api cuda;
    CUcontext cu_context;
    void *encoder;
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    uint32_t bitrate_kbps;
    uint64_t frame_index;
    NV_ENC_INPUT_PTR input_buffers[ZYNC_NVENC_BUFFERS];
    NV_ENC_OUTPUT_PTR bitstream_buffers[ZYNC_NVENC_BUFFERS];
    unsigned buffer_index;
    int have_spspps;
    uint8_t description[ZYNC_NVENC_DESCRIPTION_MAX];
    size_t description_length;

    pthread_mutex_t conv_mutex;
    pthread_cond_t conv_start;
    pthread_cond_t conv_done;
    struct nvenc_worker workers[ZYNC_NVENC_THREADS];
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

const char *zync_nvenc_last_error(void) {
    return last_error;
}

const char *zync_nvenc_name(void) {
    return "nvenc";
}

static const char *nv_status_string(struct zync_nvenc *enc, NVENCSTATUS status) {
    if (enc != NULL && enc->encoder != NULL &&
        enc->nvenc.list.nvEncGetLastErrorString != NULL) {
        const char *message =
            enc->nvenc.list.nvEncGetLastErrorString(enc->encoder);
        if (message != NULL && message[0] != '\0') return message;
    }
    switch (status) {
        case NV_ENC_SUCCESS: return "success";
        case NV_ENC_ERR_NO_ENCODE_DEVICE: return "no encode device";
        case NV_ENC_ERR_UNSUPPORTED_DEVICE: return "unsupported device";
        case NV_ENC_ERR_INVALID_ENCODERDEVICE: return "invalid encoder device";
        case NV_ENC_ERR_INVALID_DEVICE: return "invalid device";
        case NV_ENC_ERR_DEVICE_NOT_EXIST: return "device does not exist";
        case NV_ENC_ERR_INVALID_PTR: return "invalid pointer";
        case NV_ENC_ERR_INVALID_PARAM: return "invalid parameter";
        case NV_ENC_ERR_INVALID_VERSION: return "invalid API version";
        case NV_ENC_ERR_OUT_OF_MEMORY: return "out of memory";
        case NV_ENC_ERR_ENCODER_NOT_INITIALIZED: return "encoder not initialized";
        case NV_ENC_ERR_UNSUPPORTED_PARAM: return "unsupported parameter";
        case NV_ENC_ERR_NEED_MORE_INPUT: return "need more input";
        default: return "NVENC error";
    }
}

static void set_nv_error(struct zync_nvenc *enc, const char *what,
    NVENCSTATUS status) {
    set_error("%s: %s (%d)", what, nv_status_string(enc, status),
        (int)status);
}

static bool load_cuda_symbol(void *library, const char *primary,
    const char *fallback, void **out) {
    *out = dlsym(library, primary);
    if (*out == NULL && fallback != NULL) *out = dlsym(library, fallback);
    return *out != NULL;
}

static int load_cuda(struct cuda_api *api) {
    memset(api, 0, sizeof(*api));
    api->library = dlopen("libcuda.so.1", RTLD_NOW | RTLD_LOCAL);
    if (api->library == NULL) {
        set_error("could not load libcuda.so.1 (NVIDIA driver) for NVENC");
        return -1;
    }
    if (!load_cuda_symbol(api->library, "cuInit", NULL,
            (void **)&api->cuInit) ||
        !load_cuda_symbol(api->library, "cuDeviceGetCount", NULL,
            (void **)&api->cuDeviceGetCount) ||
        !load_cuda_symbol(api->library, "cuDeviceGet", NULL,
            (void **)&api->cuDeviceGet) ||
        !load_cuda_symbol(api->library, "cuCtxCreate_v2", "cuCtxCreate",
            (void **)&api->cuCtxCreate) ||
        !load_cuda_symbol(api->library, "cuCtxSetCurrent", NULL,
            (void **)&api->cuCtxSetCurrent) ||
        !load_cuda_symbol(api->library, "cuCtxDestroy_v2", "cuCtxDestroy",
            (void **)&api->cuCtxDestroy)) {
        set_error("libcuda.so.1 is missing required CUDA symbols");
        dlclose(api->library);
        api->library = NULL;
        return -1;
    }
    return 0;
}

static int load_nvenc(struct nvenc_api *api) {
    memset(api, 0, sizeof(*api));
    api->library = dlopen("libnvidia-encode.so.1", RTLD_NOW | RTLD_LOCAL);
    if (api->library == NULL) {
        set_error("could not load libnvidia-encode.so.1 (NVIDIA driver)");
        return -1;
    }
    typedef NVENCSTATUS (*create_instance_fn)(NV_ENCODE_API_FUNCTION_LIST *);
    typedef NVENCSTATUS (*max_version_fn)(uint32_t *);
    create_instance_fn create =
        (create_instance_fn)dlsym(api->library, "NvEncodeAPICreateInstance");
    if (create == NULL) {
        set_error("libnvidia-encode.so.1 has no NvEncodeAPICreateInstance");
        dlclose(api->library);
        api->library = NULL;
        return -1;
    }
    max_version_fn max_version = (max_version_fn)dlsym(
        api->library, "NvEncodeAPIGetMaxSupportedVersion");
    if (max_version != NULL) {
        uint32_t max = 0;
        NVENCSTATUS status = max_version(&max);
        const uint32_t required =
            ((uint32_t)NVENCAPI_MAJOR_VERSION << 4) | NVENCAPI_MINOR_VERSION;
        if (status != NV_ENC_SUCCESS || max < required) {
            set_error("NVIDIA driver NVENC API %u.%u is older than required %u.%u",
                max >> 4, max & 0xf, NVENCAPI_MAJOR_VERSION,
                NVENCAPI_MINOR_VERSION);
            dlclose(api->library);
            api->library = NULL;
            return -1;
        }
    }
    api->list.version = NV_ENCODE_API_FUNCTION_LIST_VER;
    NVENCSTATUS status = create(&api->list);
    if (status != NV_ENC_SUCCESS) {
        set_error("NvEncodeAPICreateInstance failed: %d", (int)status);
        dlclose(api->library);
        api->library = NULL;
        return -1;
    }
    return 0;
}

static int cuda_set_current(struct zync_nvenc *enc) {
    if (enc->cu_context == NULL || enc->cuda.cuCtxSetCurrent == NULL) return -1;
    CUresult result = enc->cuda.cuCtxSetCurrent(enc->cu_context);
    if (result != 0) {
        set_error("cuCtxSetCurrent failed: %d", (int)result);
        return -1;
    }
    return 0;
}

static int open_cuda_context(struct zync_nvenc *enc) {
    if (enc->cuda.cuInit(0) != 0) {
        set_error("cuInit failed (is an NVIDIA GPU present?)");
        return -1;
    }
    int count = 0;
    if (enc->cuda.cuDeviceGetCount(&count) != 0 || count <= 0) {
        set_error("no CUDA-capable NVIDIA GPU found");
        return -1;
    }
    int device_index = 0;
    const char *device_env = getenv("ZYNC_NVENC_DEVICE");
    if (device_env != NULL && device_env[0] != '\0') {
        device_index = atoi(device_env);
    }
    if (device_index < 0 || device_index >= count) {
        set_error("NVIDIA GPU index %d out of range (%d found)",
            device_index, count);
        return -1;
    }
    CUdevice device = 0;
    if (enc->cuda.cuDeviceGet(&device, device_index) != 0) {
        set_error("cuDeviceGet failed");
        return -1;
    }
    CUresult result = enc->cuda.cuCtxCreate(&enc->cu_context, 0, device);
    if (result != 0 || enc->cu_context == NULL) {
        set_error("cuCtxCreate failed: %d", (int)result);
        return -1;
    }
    return cuda_set_current(enc);
}

/* ---------- BGRA -> NV12 conversion workers ---------- */

static inline uint8_t clamp_u8(int value) {
    if (value < 0) return 0;
    if (value > 255) return 255;
    return (uint8_t)value;
}

static void convert_slice(struct zync_nvenc *enc, unsigned index) {
    const int width = (int)enc->width;
    const int height = (int)enc->height;
    const int start = (((int)height * (int)index) / ZYNC_NVENC_THREADS) & ~1;
    int end = (index + 1 == ZYNC_NVENC_THREADS)
        ? (height & ~1)
        : ((((int)height * (int)(index + 1)) / ZYNC_NVENC_THREADS) & ~1);
    if (end < start) end = start;
    const uint8_t *pixels = enc->conv_pixels;
    const int stride = enc->conv_stride;
    for (int y = start; y < end; y += 2) {
        uint8_t *y0 = enc->conv_y + (size_t)y * (size_t)enc->conv_y_pitch;
        uint8_t *y1 = enc->conv_y + (size_t)(y + 1) * (size_t)enc->conv_y_pitch;
        uint8_t *uv = enc->conv_uv + (size_t)(y / 2) * (size_t)enc->conv_uv_pitch;
        for (int x = 0; x < width; x += 2) {
            uint32_t r_sum = 0, g_sum = 0, b_sum = 0;
            for (int dy = 0; dy < 2; dy++) {
                const int sy = y + dy;
                uint8_t *ydst = dy == 0 ? y0 : y1;
                for (int dx = 0; dx < 2; dx++) {
                    const int sx = x + dx;
                    int r = 0, g = 0, b = 0;
                    if (sx < width && sy < enc->height) {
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
            if (x < width) uv[x] = clamp_u8(u);
            if (x + 1 < width) uv[x + 1] = clamp_u8(v);
        }
    }
}

static void *conversion_worker(void *argument) {
    struct nvenc_worker *worker = argument;
    struct zync_nvenc *enc = worker->enc;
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
        if (enc->conv_finished == ZYNC_NVENC_THREADS) {
            pthread_cond_signal(&enc->conv_done);
        }
    }
    pthread_mutex_unlock(&enc->conv_mutex);
    return NULL;
}

static int start_conversion_workers(struct zync_nvenc *enc) {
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
    for (unsigned i = 0; i < ZYNC_NVENC_THREADS; i++) {
        enc->workers[i].enc = enc;
        enc->workers[i].index = i;
        if (pthread_create(&enc->workers[i].thread, NULL, conversion_worker,
                &enc->workers[i]) != 0) {
            set_error("could not start NVENC conversion worker");
            return -1;
        }
        enc->conv_started++;
    }
    return 0;
}

static void stop_conversion_workers(struct zync_nvenc *enc) {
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

/* ---------- NAL/description helpers ---------- */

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

static int build_description(struct zync_nvenc *enc, const uint8_t *data,
    size_t size) {
    const uint8_t *sps = NULL;
    const uint8_t *pps = NULL;
    size_t sps_length = 0;
    size_t pps_length = 0;
    size_t cursor = 0;
    const uint8_t *nal = NULL;
    size_t nal_length = 0;
    while (next_nal(data, size, &cursor, &nal, &nal_length)) {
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
        11 + sps_length + pps_length > sizeof(enc->description)) {
        set_error("NVENC did not provide SPS/PPS sequence headers");
        return -1;
    }
    uint8_t *out = enc->description;
    size_t p = 0;
    out[p++] = 1;
    out[p++] = sps[1];
    out[p++] = sps[2];
    out[p++] = sps[3];
    out[p++] = 0xff;
    out[p++] = 0xe1;
    out[p++] = (uint8_t)(sps_length >> 8);
    out[p++] = (uint8_t)sps_length;
    memcpy(out + p, sps, sps_length);
    p += sps_length;
    out[p++] = 1;
    out[p++] = (uint8_t)(pps_length >> 8);
    out[p++] = (uint8_t)pps_length;
    memcpy(out + p, pps, pps_length);
    p += pps_length;
    enc->description_length = p;
    enc->have_spspps = 1;
    return 0;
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
            set_error("NVENC encoded frame is larger than the output buffer");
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

/* ---------- lifecycle ---------- */

static void cleanup(struct zync_nvenc *enc) {
    stop_conversion_workers(enc);
    if (enc->encoder != NULL && enc->nvenc.list.nvEncDestroyEncoder != NULL) {
        cuda_set_current(enc);
        if (enc->nvenc.list.nvEncEncodePicture != NULL) {
            NV_ENC_PIC_PARAMS eos;
            memset(&eos, 0, sizeof(eos));
            eos.version = NV_ENC_PIC_PARAMS_VER;
            eos.encodePicFlags = NV_ENC_PIC_FLAG_EOS;
            enc->nvenc.list.nvEncEncodePicture(enc->encoder, &eos);
        }
        for (unsigned i = 0; i < ZYNC_NVENC_BUFFERS; i++) {
            if (enc->input_buffers[i] != NULL &&
                enc->nvenc.list.nvEncDestroyInputBuffer != NULL) {
                enc->nvenc.list.nvEncDestroyInputBuffer(enc->encoder,
                    enc->input_buffers[i]);
                enc->input_buffers[i] = NULL;
            }
            if (enc->bitstream_buffers[i] != NULL &&
                enc->nvenc.list.nvEncDestroyBitstreamBuffer != NULL) {
                enc->nvenc.list.nvEncDestroyBitstreamBuffer(enc->encoder,
                    enc->bitstream_buffers[i]);
                enc->bitstream_buffers[i] = NULL;
            }
        }
        enc->nvenc.list.nvEncDestroyEncoder(enc->encoder);
        enc->encoder = NULL;
    }
    if (enc->cu_context != NULL && enc->cuda.cuCtxDestroy != NULL) {
        if (enc->cuda.cuCtxSetCurrent != NULL) {
            enc->cuda.cuCtxSetCurrent(enc->cu_context);
        }
        enc->cuda.cuCtxDestroy(enc->cu_context);
        enc->cu_context = NULL;
    }
    if (enc->cuda.library != NULL) {
        dlclose(enc->cuda.library);
        enc->cuda.library = NULL;
    }
    if (enc->nvenc.library != NULL) {
        dlclose(enc->nvenc.library);
        enc->nvenc.library = NULL;
    }
}

static int configure_encoder(struct zync_nvenc *enc) {
    NV_ENC_PRESET_CONFIG preset;
    memset(&preset, 0, sizeof(preset));
    preset.version = NV_ENC_PRESET_CONFIG_VER;
    preset.presetCfg.version = NV_ENC_CONFIG_VER;
    NVENCSTATUS status;
    if (enc->nvenc.list.nvEncGetEncodePresetConfigEx != NULL) {
        status = enc->nvenc.list.nvEncGetEncodePresetConfigEx(
            enc->encoder, NV_ENC_CODEC_H264_GUID, NV_ENC_PRESET_P4_GUID,
            NV_ENC_TUNING_INFO_LOW_LATENCY, &preset);
    } else if (enc->nvenc.list.nvEncGetEncodePresetConfig != NULL) {
        status = enc->nvenc.list.nvEncGetEncodePresetConfig(
            enc->encoder, NV_ENC_CODEC_H264_GUID, NV_ENC_PRESET_P4_GUID,
            &preset);
    } else {
        set_error("NVENC function list has no preset configuration API");
        return -1;
    }
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NVENC preset configuration failed", status);
        return -1;
    }
    NV_ENC_CONFIG config = preset.presetCfg;
    config.version = NV_ENC_CONFIG_VER;
    config.gopLength = enc->fps * 4;
    config.frameIntervalP = 1;
    config.frameFieldMode = NV_ENC_PARAMS_FRAME_FIELD_MODE_FRAME;
    config.profileGUID = NV_ENC_H264_PROFILE_HIGH_GUID;
    config.encodeCodecConfig.h264Config.idrPeriod = enc->fps * 4;
    config.encodeCodecConfig.h264Config.disableSPSPPS = 1;
    config.encodeCodecConfig.h264Config.repeatSPSPPS = 0;
    config.encodeCodecConfig.h264Config.outputAUD = 0;
    config.encodeCodecConfig.h264Config.outputBufferingPeriodSEI = 0;
    config.encodeCodecConfig.h264Config.outputPictureTimingSEI = 0;
    config.encodeCodecConfig.h264Config.maxNumRefFrames = 1;
    config.encodeCodecConfig.h264Config.sliceMode = 0;
    config.encodeCodecConfig.h264Config.sliceModeData = 0;
    config.rcParams.rateControlMode = NV_ENC_PARAMS_RC_VBR;
    config.rcParams.averageBitRate = enc->bitrate_kbps * 1000;
    config.rcParams.maxBitRate = enc->bitrate_kbps * 1000;
    config.rcParams.vbvBufferSize = enc->bitrate_kbps * 1000;
    config.rcParams.vbvInitialDelay = enc->bitrate_kbps * 500;
    config.rcParams.zeroReorderDelay = 1;
    config.rcParams.enableLookahead = 0;
    config.rcParams.multiPass = NV_ENC_MULTI_PASS_DISABLED;

    NV_ENC_INITIALIZE_PARAMS init;
    memset(&init, 0, sizeof(init));
    init.version = NV_ENC_INITIALIZE_PARAMS_VER;
    init.encodeGUID = NV_ENC_CODEC_H264_GUID;
    init.presetGUID = NV_ENC_PRESET_P4_GUID;
    init.encodeWidth = enc->width;
    init.encodeHeight = enc->height;
    init.darWidth = enc->width;
    init.darHeight = enc->height;
    init.frameRateNum = enc->fps;
    init.frameRateDen = 1;
    init.enableEncodeAsync = 0;
    init.enablePTD = 1;
    init.tuningInfo = NV_ENC_TUNING_INFO_LOW_LATENCY;
    init.encodeConfig = &config;
    init.maxEncodeWidth = enc->width;
    init.maxEncodeHeight = enc->height;
    init.bufferFormat = NV_ENC_BUFFER_FORMAT_NV12;
    status = enc->nvenc.list.nvEncInitializeEncoder(enc->encoder, &init);
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncInitializeEncoder failed", status);
        return -1;
    }
    return 0;
}

static int get_sequence_headers(struct zync_nvenc *enc) {
    uint8_t header[NV_MAX_SEQ_HDR_LEN];
    uint32_t size = 0;
    NV_ENC_SEQUENCE_PARAM_PAYLOAD payload;
    memset(&payload, 0, sizeof(payload));
    payload.version = NV_ENC_SEQUENCE_PARAM_PAYLOAD_VER;
    payload.inBufferSize = sizeof(header);
    payload.spsppsBuffer = header;
    payload.outSPSPPSPayloadSize = &size;
    NVENCSTATUS status = enc->nvenc.list.nvEncGetSequenceParams(
        enc->encoder, &payload);
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncGetSequenceParams failed", status);
        return -1;
    }
    if (size == 0 || size > sizeof(header)) {
        set_error("NVENC returned invalid sequence header size %u", size);
        return -1;
    }
    return build_description(enc, header, size);
}

int zync_nvenc_open(struct zync_nvenc **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    if (out != NULL) *out = NULL;
    last_error[0] = '\0';
    if (width == 0 || height == 0 || fps == 0 || bitrate_kbps == 0) {
        set_error("invalid NVENC encoder dimensions or rate");
        return -1;
    }
    struct zync_nvenc *enc = (struct zync_nvenc *)calloc(1, sizeof(*enc));
    if (enc == NULL) {
        set_error("out of memory");
        return -1;
    }
    enc->width = width;
    enc->height = height;
    enc->fps = fps;
    enc->bitrate_kbps = bitrate_kbps;
    if (load_cuda(&enc->cuda) != 0 || load_nvenc(&enc->nvenc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    if (open_cuda_context(enc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS session;
    memset(&session, 0, sizeof(session));
    session.version = NV_ENC_OPEN_ENCODE_SESSION_EX_PARAMS_VER;
    session.deviceType = NV_ENC_DEVICE_TYPE_CUDA;
    session.device = enc->cu_context;
    session.apiVersion = NVENCAPI_VERSION;
    NVENCSTATUS status = enc->nvenc.list.nvEncOpenEncodeSessionEx(
        &session, &enc->encoder);
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncOpenEncodeSessionEx failed", status);
        cleanup(enc);
        free(enc);
        return -1;
    }
    if (configure_encoder(enc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    if (get_sequence_headers(enc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    for (unsigned i = 0; i < ZYNC_NVENC_BUFFERS; i++) {
        NV_ENC_CREATE_INPUT_BUFFER input;
        memset(&input, 0, sizeof(input));
        input.version = NV_ENC_CREATE_INPUT_BUFFER_VER;
        input.width = width;
        input.height = height;
        input.bufferFmt = NV_ENC_BUFFER_FORMAT_NV12;
        status = enc->nvenc.list.nvEncCreateInputBuffer(enc->encoder, &input);
        if (status != NV_ENC_SUCCESS) {
            set_nv_error(enc, "NvEncCreateInputBuffer failed", status);
            cleanup(enc);
            free(enc);
            return -1;
        }
        enc->input_buffers[i] = input.inputBuffer;
        NV_ENC_CREATE_BITSTREAM_BUFFER output;
        memset(&output, 0, sizeof(output));
        output.version = NV_ENC_CREATE_BITSTREAM_BUFFER_VER;
        status = enc->nvenc.list.nvEncCreateBitstreamBuffer(enc->encoder,
            &output);
        if (status != NV_ENC_SUCCESS) {
            set_nv_error(enc, "NvEncCreateBitstreamBuffer failed", status);
            cleanup(enc);
            free(enc);
            return -1;
        }
        enc->bitstream_buffers[i] = output.bitstreamBuffer;
    }
    if (start_conversion_workers(enc) != 0) {
        cleanup(enc);
        free(enc);
        return -1;
    }
    /* Release the CUDA context from the caller's thread; the encoder thread
     * binds it before each NVENC call. */
    if (enc->cuda.cuCtxSetCurrent != NULL) {
        enc->cuda.cuCtxSetCurrent(NULL);
    }
    *out = enc;
    return 0;
}

void zync_nvenc_close(struct zync_nvenc *enc) {
    if (enc == NULL) return;
    cleanup(enc);
    free(enc);
}

int zync_nvenc_description(const struct zync_nvenc *enc,
    uint8_t *out, size_t capacity, size_t *out_length) {
    if (out_length != NULL) *out_length = 0;
    if (enc == NULL || out == NULL || out_length == NULL ||
        !enc->have_spspps || enc->description_length == 0 ||
        enc->description_length > capacity) {
        return -1;
    }
    memcpy(out, enc->description, enc->description_length);
    *out_length = enc->description_length;
    return 0;
}

int zync_nvenc_encode(struct zync_nvenc *enc,
    const uint8_t *pixels, uint32_t stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    if (enc == NULL || enc->encoder == NULL || pixels == NULL || out == NULL ||
        out_length == NULL || keyframe == NULL) {
        return -1;
    }
    if (cuda_set_current(enc) != 0) return -1;
    const unsigned index = enc->buffer_index % ZYNC_NVENC_BUFFERS;
    NV_ENC_INPUT_PTR input_buffer = enc->input_buffers[index];
    NV_ENC_OUTPUT_PTR output_buffer = enc->bitstream_buffers[index];

    NV_ENC_LOCK_INPUT_BUFFER lock_input;
    memset(&lock_input, 0, sizeof(lock_input));
    lock_input.version = NV_ENC_LOCK_INPUT_BUFFER_VER;
    lock_input.inputBuffer = input_buffer;
    NVENCSTATUS status = enc->nvenc.list.nvEncLockInputBuffer(
        enc->encoder, &lock_input);
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncLockInputBuffer failed", status);
        return -1;
    }
    if (lock_input.bufferDataPtr == NULL || lock_input.pitch < enc->width) {
        enc->nvenc.list.nvEncUnlockInputBuffer(enc->encoder, input_buffer);
        set_error("NVENC returned an invalid input buffer mapping");
        return -1;
    }
    uint8_t *y_plane = (uint8_t *)lock_input.bufferDataPtr;
    uint8_t *uv_plane = y_plane + (size_t)lock_input.pitch * enc->height;
    pthread_mutex_lock(&enc->conv_mutex);
    enc->conv_pixels = pixels;
    enc->conv_stride = (int)stride;
    enc->conv_y = y_plane;
    enc->conv_uv = uv_plane;
    enc->conv_y_pitch = (int)lock_input.pitch;
    enc->conv_uv_pitch = (int)lock_input.pitch;
    enc->conv_finished = 0;
    enc->conv_epoch++;
    pthread_cond_broadcast(&enc->conv_start);
    while (enc->conv_finished < ZYNC_NVENC_THREADS) {
        pthread_cond_wait(&enc->conv_done, &enc->conv_mutex);
    }
    pthread_mutex_unlock(&enc->conv_mutex);
    status = enc->nvenc.list.nvEncUnlockInputBuffer(enc->encoder, input_buffer);
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncUnlockInputBuffer failed", status);
        return -1;
    }

    NV_ENC_PIC_PARAMS pic;
    memset(&pic, 0, sizeof(pic));
    pic.version = NV_ENC_PIC_PARAMS_VER;
    pic.inputWidth = enc->width;
    pic.inputHeight = enc->height;
    pic.inputPitch = lock_input.pitch;
    pic.inputBuffer = input_buffer;
    pic.outputBitstream = output_buffer;
    pic.bufferFmt = NV_ENC_BUFFER_FORMAT_NV12;
    pic.pictureStruct = NV_ENC_PIC_STRUCT_FRAME;
    pic.encodePicFlags = force_keyframe ? NV_ENC_PIC_FLAG_FORCEIDR : 0;
    pic.inputTimeStamp = (uint64_t)pts_us;
    pic.inputDuration = 1000000u / enc->fps;
    pic.frameIdx = (uint32_t)enc->frame_index++;
    status = enc->nvenc.list.nvEncEncodePicture(enc->encoder, &pic);
    if (status == NV_ENC_ERR_NEED_MORE_INPUT) {
        set_error("NVENC buffered input unexpectedly; increase latency buffers");
        return -1;
    }
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncEncodePicture failed", status);
        return -1;
    }

    NV_ENC_LOCK_BITSTREAM lock_output;
    memset(&lock_output, 0, sizeof(lock_output));
    lock_output.version = NV_ENC_LOCK_BITSTREAM_VER;
    lock_output.outputBitstream = output_buffer;
    lock_output.doNotWait = 0;
    status = enc->nvenc.list.nvEncLockBitstream(enc->encoder, &lock_output);
    if (status != NV_ENC_SUCCESS) {
        set_nv_error(enc, "NvEncLockBitstream failed", status);
        return -1;
    }
    if (lock_output.hwEncodeStatus != NV_ENC_SUCCESS) {
        set_error("NVENC reported encode status %u", lock_output.hwEncodeStatus);
        enc->nvenc.list.nvEncUnlockBitstream(enc->encoder, output_buffer);
        return -1;
    }
    bool saw_idr = false;
    const int result = nals_to_avcc(
        (const uint8_t *)lock_output.bitstreamBufferPtr,
        lock_output.bitstreamSizeInBytes, out, out_capacity, out_length,
        &saw_idr);
    enc->nvenc.list.nvEncUnlockBitstream(enc->encoder, output_buffer);
    if (result != 0) {
        if (last_error[0] == '\0') {
            set_error("NVENC encoded packet had no usable slices");
        }
        return -1;
    }
    *keyframe = (lock_output.pictureType == NV_ENC_PIC_TYPE_IDR ||
        lock_output.pictureType == NV_ENC_PIC_TYPE_I || saw_idr) ? 1 : 0;
    enc->buffer_index++;
    return 1;
}

int zync_nvenc_flush(struct zync_nvenc *enc,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    (void)enc;
    (void)out;
    (void)out_capacity;
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    return 0;
}
