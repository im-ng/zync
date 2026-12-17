/* OpenH264 software H.264 encoding. This is the default CPU H.264 path
 * (`--video h264 --gpu cpu`); direct VA-API/NVENC hardware stays in
 * zync_vaapi.c and zync_nvenc.c. OpenH264's public API is C++, so this wrapper
 * is C++ and exports a plain C interface for Zig. */
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <wels/codec_api.h>

#include "zync_openh264.h"

#define ZYNC_OPENH264_DESCRIPTION_MAX 512
#define ZYNC_OPENH264_THREADS 4
#define ZYNC_OPENH264_SLICES 4

struct zync_openh264 {
    ISVCEncoder *encoder;
    SSourcePicture picture;
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    int initialized;
    uint8_t description[ZYNC_OPENH264_DESCRIPTION_MAX];
    size_t description_length;
};

extern "C" {

static char last_error[512] = "";

static void set_error(const char *format, ...) {
    va_list args;
    va_start(args, format);
    vsnprintf(last_error, sizeof(last_error), format, args);
    va_end(args);
}

const char *zync_openh264_last_error(void) {
    return last_error;
}

/* Find the next Annex B NAL unit payload, without its start code. */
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

static bool layer_bytes(const SLayerBSInfo *layer, size_t *total) {
    if (layer->pBsBuf == NULL || layer->iNalCount <= 0) return false;
    size_t size = 0;
    for (int n = 0; n < layer->iNalCount; n++) {
        if (layer->pNalLengthInByte[n] <= 0) continue;
        size += (size_t)layer->pNalLengthInByte[n];
    }
    *total = size;
    return size > 0;
}

static int build_description(struct zync_openh264 *enc,
    const SFrameBSInfo *info) {
    const uint8_t *sps = NULL;
    const uint8_t *pps = NULL;
    size_t sps_length = 0;
    size_t pps_length = 0;
    for (int l = 0; l < info->iLayerNum; l++) {
        const SLayerBSInfo *layer = &info->sLayerInfo[l];
        size_t size = 0;
        if (!layer_bytes(layer, &size)) continue;
        size_t cursor = 0;
        const uint8_t *nal = NULL;
        size_t nal_length = 0;
        while (next_nal(layer->pBsBuf, size, &cursor, &nal, &nal_length)) {
            const unsigned type = nal[0] & 0x1f;
            if (type == 7 && sps == NULL) {
                sps = nal;
                sps_length = nal_length;
            } else if (type == 8 && pps == NULL) {
                pps = nal;
                pps_length = nal_length;
            }
        }
    }
    if (sps == NULL || pps == NULL || sps_length < 4 || pps_length < 4 ||
        sps_length > 0xffff || pps_length > 0xffff ||
        11 + sps_length + pps_length > sizeof(enc->description)) {
        set_error("OpenH264 did not provide SPS/PPS parameter sets");
        return -1;
    }
    uint8_t *out = enc->description;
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
    enc->description_length = p;
    return 0;
}

int zync_openh264_open(struct zync_openh264 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps) {
    if (out != NULL) *out = NULL;
    last_error[0] = '\0';
    if (width == 0 || height == 0 || fps == 0 || bitrate_kbps == 0) {
        set_error("invalid OpenH264 encoder dimensions or rate");
        return -1;
    }
    struct zync_openh264 *enc =
        (struct zync_openh264 *)calloc(1, sizeof(*enc));
    if (enc == NULL) {
        set_error("out of memory");
        return -1;
    }
    if (WelsCreateSVCEncoder(&enc->encoder) != 0 || enc->encoder == NULL) {
        set_error("could not create OpenH264 encoder");
        free(enc);
        return -1;
    }

    SEncParamExt param;
    memset(&param, 0, sizeof(param));
    if (enc->encoder->GetDefaultParams(&param) != 0) {
        set_error("could not read OpenH264 default parameters");
        WelsDestroySVCEncoder(enc->encoder);
        free(enc);
        return -1;
    }
    const int target_bitrate = (int)(bitrate_kbps * 1000);
    /* OpenH264 2.6's SCREEN_CONTENT_REAL_TIME path uses noticeably more
     * memory and CPU for high-motion 1080p while the camera real-time path
     * stays in the same constrained-baseline profile with lower footprint. */
    param.iUsageType = CAMERA_VIDEO_REAL_TIME;
    param.iPicWidth = (int)width;
    param.iPicHeight = (int)height;
    param.iTargetBitrate = target_bitrate;
    param.iRCMode = RC_BITRATE_MODE;
    param.fMaxFrameRate = (float)fps;
    param.iTemporalLayerNum = 1;
    param.iSpatialLayerNum = 1;
    param.sSpatialLayers[0].iVideoWidth = (int)width;
    param.sSpatialLayers[0].iVideoHeight = (int)height;
    param.sSpatialLayers[0].fFrameRate = (float)fps;
    param.sSpatialLayers[0].iSpatialBitrate = target_bitrate;
    param.sSpatialLayers[0].iMaxSpatialBitrate = target_bitrate;
    param.sSpatialLayers[0].uiProfileIdc = PRO_UNKNOWN;
    param.sSpatialLayers[0].uiLevelIdc = LEVEL_UNKNOWN;
    param.sSpatialLayers[0].sSliceArgument.uiSliceMode =
        SM_FIXEDSLCNUM_SLICE;
    param.sSpatialLayers[0].sSliceArgument.uiSliceNum =
        ZYNC_OPENH264_SLICES;
    param.iComplexityMode = LOW_COMPLEXITY;
    param.uiIntraPeriod = fps * 4;
    param.iNumRefFrame = 1;
    param.eSpsPpsIdStrategy = CONSTANT_ID;
    param.bPrefixNalAddingCtrl = false;
    param.bEnableSSEI = false;
    param.bSimulcastAVC = false;
    param.iPaddingFlag = 0;
    param.iEntropyCodingModeFlag = 0;
    param.bEnableFrameSkip = false;
    param.iMaxBitrate = target_bitrate;
    param.uiMaxNalSize = 0;
    param.bEnableLongTermReference = false;
    param.iMultipleThreadIdc = ZYNC_OPENH264_THREADS;
    param.bUseLoadBalancing = false;
    param.bEnableDenoise = false;
    param.bEnableBackgroundDetection = false;
    param.bEnableAdaptiveQuant = false;
    param.bEnableSceneChangeDetect = true;

    int trace_level = WELS_LOG_QUIET;
    enc->encoder->SetOption(ENCODER_OPTION_TRACE_LEVEL, &trace_level);
    if (enc->encoder->InitializeExt(&param) != 0) {
        set_error("could not initialize OpenH264 encoder");
        WelsDestroySVCEncoder(enc->encoder);
        free(enc);
        return -1;
    }
    enc->initialized = 1;
    enc->width = width;
    enc->height = height;
    enc->fps = fps;

    int format = videoFormatI420;
    enc->encoder->SetOption(ENCODER_OPTION_DATAFORMAT, &format);

    SFrameBSInfo info;
    memset(&info, 0, sizeof(info));
    if (enc->encoder->EncodeParameterSets(&info) != 0 ||
        build_description(enc, &info) != 0) {
        if (last_error[0] == '\0') {
            set_error("could not read OpenH264 parameter sets");
        }
        enc->encoder->Uninitialize();
        WelsDestroySVCEncoder(enc->encoder);
        free(enc);
        return -1;
    }

    memset(&enc->picture, 0, sizeof(enc->picture));
    enc->picture.iColorFormat = videoFormatI420;
    enc->picture.iPicWidth = (int)width;
    enc->picture.iPicHeight = (int)height;
    *out = enc;
    return 0;
}

void zync_openh264_close(struct zync_openh264 *enc) {
    if (enc == NULL) return;
    if (enc->encoder != NULL) {
        if (enc->initialized) {
            enc->encoder->Uninitialize();
        }
        WelsDestroySVCEncoder(enc->encoder);
        enc->encoder = NULL;
    }
    free(enc);
}

int zync_openh264_description(const struct zync_openh264 *enc,
    uint8_t *out, size_t capacity, size_t *out_length) {
    if (out_length != NULL) *out_length = 0;
    if (enc == NULL || out == NULL || out_length == NULL ||
        enc->description_length == 0 ||
        enc->description_length > capacity) {
        return -1;
    }
    memcpy(out, enc->description, enc->description_length);
    *out_length = enc->description_length;
    return 0;
}

int zync_openh264_encode(struct zync_openh264 *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe) {
    if (out_length != NULL) *out_length = 0;
    if (keyframe != NULL) *keyframe = 0;
    if (enc == NULL || enc->encoder == NULL || y == NULL || u == NULL ||
        v == NULL || out == NULL || out_length == NULL || keyframe == NULL) {
        return -1;
    }
    if (force_keyframe) {
        if (enc->encoder->ForceIntraFrame(true) != 0) {
            set_error("could not force an OpenH264 IDR frame");
            return -1;
        }
    }

    enc->picture.pData[0] = (unsigned char *)y;
    enc->picture.pData[1] = (unsigned char *)u;
    enc->picture.pData[2] = (unsigned char *)v;
    enc->picture.pData[3] = NULL;
    enc->picture.iStride[0] = y_stride;
    enc->picture.iStride[1] = u_stride;
    enc->picture.iStride[2] = v_stride;
    enc->picture.iStride[3] = 0;
    enc->picture.uiTimeStamp = pts_us / 1000;

    SFrameBSInfo info;
    memset(&info, 0, sizeof(info));
    if (enc->encoder->EncodeFrame(&enc->picture, &info) != 0) {
        set_error("could not encode OpenH264 frame");
        return -1;
    }
    if (info.eFrameType == videoFrameTypeSkip) {
        return 0;
    }

    size_t position = 0;
    int saw_idr = 0;
    for (int l = 0; l < info.iLayerNum; l++) {
        const SLayerBSInfo *layer = &info.sLayerInfo[l];
        if (layer->pBsBuf == NULL) continue;
        int offset = 0;
        for (int n = 0; n < layer->iNalCount; n++) {
            int length = layer->pNalLengthInByte[n];
            if (length <= 0) continue;
            const uint8_t *nal = layer->pBsBuf + offset;
            offset += length;
            size_t start_code = 0;
            if (length >= 4 && nal[0] == 0 && nal[1] == 0 &&
                nal[2] == 0 && nal[3] == 1) {
                start_code = 4;
            } else if (length >= 3 && nal[0] == 0 && nal[1] == 0 &&
                       nal[2] == 1) {
                start_code = 3;
            }
            const uint8_t *payload = nal + start_code;
            const size_t payload_length = (size_t)length - start_code;
            if (payload_length == 0) continue;
            const unsigned type = payload[0] & 0x1f;
            if (type != 1 && type != 5) continue;
            if (type == 5) saw_idr = 1;
            if (position + 4 + payload_length > out_capacity) {
                set_error("OpenH264 encoded frame is larger than the output buffer");
                return -1;
            }
            out[position + 0] = (uint8_t)(payload_length >> 24);
            out[position + 1] = (uint8_t)(payload_length >> 16);
            out[position + 2] = (uint8_t)(payload_length >> 8);
            out[position + 3] = (uint8_t)(payload_length);
            memcpy(out + position + 4, payload, payload_length);
            position += 4 + payload_length;
        }
    }
    if (position == 0) {
        return 0;
    }
    *out_length = position;
    *keyframe = saw_idr;
    return 1;
}

} /* extern "C" */
