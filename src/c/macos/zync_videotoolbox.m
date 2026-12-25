#include <CoreFoundation/CoreFoundation.h>
#include <CoreMedia/CoreMedia.h>
#include <CoreVideo/CoreVideo.h>
#include <VideoToolbox/VideoToolbox.h>

#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "zync_macos.h"

#define ZYNC_VT_DESCRIPTION_MAX 512

struct encode_request {
    uint8_t *out;
    size_t out_capacity;
    size_t out_length;
    int keyframe;
    int produced;
    int done;
    int failed;
    char error[256];
};

struct zync_vt_encoder {
    VTCompressionSessionRef session;
    uint32_t width;
    uint32_t height;
    uint32_t fps;
    uint32_t bitrate_kbps;
    pthread_mutex_t mutex;
    pthread_cond_t cond;
    struct encode_request *request;
    zync_vt_output_cb async_cb;
    void *async_ctx;
    uint8_t description[ZYNC_VT_DESCRIPTION_MAX];
    size_t description_length;
    int have_description;
    char last_error[512];
};

static void set_error(char *err, size_t errcap, const char *message) {
    if (err == NULL || errcap == 0) return;
    snprintf(err, errcap, "%s", message != NULL ? message : "unknown error");
}

static void set_vt_error(struct zync_vt_encoder *enc, const char *what, OSStatus status,
    char *err, size_t errcap) {
    char message[512];
    snprintf(message, sizeof(message), "%s (OSStatus %d)", what, (int)status);
    if (enc != NULL) {
        snprintf(enc->last_error, sizeof(enc->last_error), "%s", message);
    }
    set_error(err, errcap, message);
}

static int build_avcc_description(CMSampleBufferRef sample,
    uint8_t *description, size_t capacity, size_t *length) {
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
    if (format == NULL) return -1;
    const uint8_t *sps = NULL;
    const uint8_t *pps = NULL;
    size_t sps_size = 0;
    size_t pps_size = 0;
    size_t parameter_set_count = 0;
    int nal_header_length = 0;
    OSStatus status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format, 0, &sps, &sps_size, &parameter_set_count, &nal_header_length);
    if (status != noErr || sps == NULL || sps_size < 4 || nal_header_length != 4) {
        return -1;
    }
    status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
        format, 1, &pps, &pps_size, &parameter_set_count, NULL);
    if (status != noErr || pps == NULL || pps_size < 4) return -1;
    if (sps_size > 0xffff || pps_size > 0xffff) return -1;
    size_t needed = 11 + sps_size + pps_size;
    if (needed > capacity) return -1;

    uint8_t *out = description;
    size_t p = 0;
    out[p++] = 1;
    out[p++] = sps[1];
    out[p++] = sps[2];
    out[p++] = sps[3];
    out[p++] = 0xff;
    out[p++] = 0xe1;
    out[p++] = (uint8_t)(sps_size >> 8);
    out[p++] = (uint8_t)(sps_size & 0xff);
    memcpy(out + p, sps, sps_size);
    p += sps_size;
    out[p++] = 1;
    out[p++] = (uint8_t)(pps_size >> 8);
    out[p++] = (uint8_t)(pps_size & 0xff);
    memcpy(out + p, pps, pps_size);
    p += pps_size;
    *length = p;
    return 0;
}

static int64_t sample_pts_us(CMSampleBufferRef sample) {
    CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
    if (CMTIME_IS_INVALID(pts)) return 0;
    CMTime converted = CMTimeConvertScale(
        pts, 1000000, kCMTimeRoundingMethod_RoundHalfAwayFromZero);
    return (int64_t)converted.value;
}

static void compression_callback(
    void *output_ref_con,
    void *source_frame_ref_con,
    OSStatus status,
    VTEncodeInfoFlags info_flags,
    CMSampleBufferRef sample) {
    (void)source_frame_ref_con;
    (void)info_flags;
    struct zync_vt_encoder *enc = output_ref_con;
    if (enc == NULL) return;

    uint8_t *copy = NULL;
    size_t total_length = 0;
    int keyframe = 0;
    int64_t pts_us = 0;
    int copy_failed = 0;
    if (status == noErr && sample != NULL) {
        pthread_mutex_lock(&enc->mutex);
        if (!enc->have_description) {
            size_t length = 0;
            if (build_avcc_description(sample, enc->description,
                    sizeof(enc->description), &length) == 0) {
                enc->description_length = length;
                enc->have_description = 1;
            }
        }
        pthread_mutex_unlock(&enc->mutex);

        keyframe = 1;
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, false);
        if (attachments != NULL && CFArrayGetCount(attachments) > 0) {
            CFDictionaryRef dict = (CFDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
            CFBooleanRef not_sync = (CFBooleanRef)CFDictionaryGetValue(
                dict, kCMSampleAttachmentKey_NotSync);
            if (not_sync != NULL && CFBooleanGetValue(not_sync)) {
                keyframe = 0;
            }
        }

        pts_us = sample_pts_us(sample);
        CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
        total_length = CMSampleBufferGetTotalSampleSize(sample);
        if (block == NULL || total_length == 0) {
            copy_failed = 1;
        } else {
            copy = malloc(total_length);
            if (copy == NULL ||
                CMBlockBufferCopyDataBytes(block, 0, total_length, copy) != noErr) {
                free(copy);
                copy = NULL;
                copy_failed = 1;
            }
        }
    }

    pthread_mutex_lock(&enc->mutex);
    struct encode_request *request = enc->request;
    zync_vt_output_cb async_cb = request == NULL ? enc->async_cb : NULL;
    void *async_ctx = enc->async_ctx;
    if (request != NULL) {
        if (status != noErr) {
            request->failed = 1;
            snprintf(request->error, sizeof(request->error),
                "VideoToolbox encode failed (OSStatus %d)", (int)status);
            request->done = 1;
            pthread_cond_broadcast(&enc->cond);
        } else if (sample == NULL) {
            request->done = 1;
            pthread_cond_broadcast(&enc->cond);
        } else if (copy_failed || copy == NULL) {
            request->failed = 1;
            snprintf(request->error, sizeof(request->error),
                "could not copy video sample data");
            request->done = 1;
            pthread_cond_broadcast(&enc->cond);
        } else if (total_length > request->out_capacity) {
            request->failed = 1;
            snprintf(request->error, sizeof(request->error),
                "encoded frame (%zu bytes) exceeds output capacity (%zu bytes)",
                total_length, request->out_capacity);
            request->done = 1;
            pthread_cond_broadcast(&enc->cond);
        } else {
            memcpy(request->out, copy, total_length);
            request->out_length = total_length;
            request->keyframe = keyframe;
            request->produced = 1;
            request->done = 1;
            pthread_cond_broadcast(&enc->cond);
        }
    }
    pthread_mutex_unlock(&enc->mutex);

    if (async_cb != NULL) {
        if (status != noErr) {
            async_cb((int)status, NULL, 0, 0, pts_us, async_ctx);
        } else if (sample == NULL) {
            async_cb(0, NULL, 0, 0, pts_us, async_ctx);
        } else if (copy_failed || copy == NULL) {
            async_cb(-1, NULL, 0, 0, pts_us, async_ctx);
        } else {
            async_cb(0, copy, total_length, keyframe, pts_us, async_ctx);
        }
    }
    free(copy);
}

int zync_vt_open(
    uint32_t width,
    uint32_t height,
    uint32_t fps,
    uint32_t bitrate_kbps,
    zync_vt_encoder **out,
    char *err,
    size_t errcap) {
    if (out == NULL || width == 0 || height == 0 || fps == 0 || bitrate_kbps == 0) {
        set_error(err, errcap, "invalid encoder parameters");
        return -1;
    }
    *out = NULL;
    struct zync_vt_encoder *enc = calloc(1, sizeof(*enc));
    if (enc == NULL) {
        set_error(err, errcap, "out of memory");
        return -1;
    }
    enc->width = width;
    enc->height = height;
    enc->fps = fps;
    enc->bitrate_kbps = bitrate_kbps;
    pthread_mutex_init(&enc->mutex, NULL);
    pthread_cond_init(&enc->cond, NULL);

    NSDictionary *source_attributes = @{
        (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA),
        (__bridge NSString *)kCVPixelBufferWidthKey : @(width),
        (__bridge NSString *)kCVPixelBufferHeightKey : @(height),
        (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    OSStatus status = VTCompressionSessionCreate(
        kCFAllocatorDefault,
        (int32_t)width,
        (int32_t)height,
        kCMVideoCodecType_H264,
        NULL,
        (__bridge CFDictionaryRef)source_attributes,
        NULL,
        compression_callback,
        enc,
        &enc->session);
    if (status != noErr || enc->session == NULL) {
        set_vt_error(enc, "VTCompressionSessionCreate failed", status, err, errcap);
        zync_vt_close(enc);
        return -1;
    }

    NSDictionary *properties = @{
        (__bridge NSString *)kVTCompressionPropertyKey_RealTime : @YES,
        (__bridge NSString *)kVTCompressionPropertyKey_AllowFrameReordering : @NO,
        (__bridge NSString *)kVTCompressionPropertyKey_ProfileLevel :
            (__bridge NSString *)kVTProfileLevel_H264_Main_AutoLevel,
        (__bridge NSString *)kVTCompressionPropertyKey_AverageBitRate : @(bitrate_kbps * 1000u),
        (__bridge NSString *)kVTCompressionPropertyKey_ExpectedFrameRate : @(fps),
        (__bridge NSString *)kVTCompressionPropertyKey_MaxKeyFrameInterval : @(fps * 2),
        (__bridge NSString *)kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration : @(2),
    };
    CFDictionaryRef property_ref = (__bridge CFDictionaryRef)properties;
    status = VTSessionSetProperties(enc->session, property_ref);
    if (status != noErr) {
        set_vt_error(enc, "VTSessionSetProperties failed", status, err, errcap);
        zync_vt_close(enc);
        return -1;
    }

    status = VTCompressionSessionPrepareToEncodeFrames(enc->session);
    if (status != noErr) {
        set_vt_error(enc, "VTCompressionSessionPrepareToEncodeFrames failed", status, err, errcap);
        zync_vt_close(enc);
        return -1;
    }
    *out = enc;
    return 0;
}

int zync_vt_set_callback(
    zync_vt_encoder *enc,
    zync_vt_output_cb cb,
    void *ctx) {
    if (enc == NULL) return -1;
    pthread_mutex_lock(&enc->mutex);
    enc->async_cb = cb;
    enc->async_ctx = ctx;
    pthread_mutex_unlock(&enc->mutex);
    return 0;
}

void zync_vt_close(zync_vt_encoder *enc) {
    if (enc == NULL) return;
    if (enc->session != NULL) {
        VTCompressionSessionCompleteFrames(enc->session, kCMTimeInvalid);
        VTCompressionSessionInvalidate(enc->session);
        CFRelease(enc->session);
        enc->session = NULL;
    }
    pthread_mutex_destroy(&enc->mutex);
    pthread_cond_destroy(&enc->cond);
    free(enc);
}

int zync_vt_description(
    zync_vt_encoder *enc,
    uint8_t *out,
    size_t capacity,
    size_t *length,
    char *err,
    size_t errcap) {
    if (enc == NULL || out == NULL || length == NULL) {
        set_error(err, errcap, "invalid description arguments");
        return -1;
    }
    pthread_mutex_lock(&enc->mutex);
    if (!enc->have_description || enc->description_length == 0 ||
        enc->description_length > capacity) {
        pthread_mutex_unlock(&enc->mutex);
        return 0;
    }
    memcpy(out, enc->description, enc->description_length);
    *length = enc->description_length;
    pthread_mutex_unlock(&enc->mutex);
    return 1;
}

static int create_pixel_buffer(
    struct zync_vt_encoder *enc,
    const uint8_t *bgra,
    uint32_t stride,
    CVPixelBufferRef *out_buffer) {
    NSDictionary *attributes = @{
        (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey : @{},
    };
    CVPixelBufferRef buffer = NULL;
    CVReturn result = CVPixelBufferCreate(
        kCFAllocatorDefault,
        enc->width,
        enc->height,
        kCVPixelFormatType_32BGRA,
        (__bridge CFDictionaryRef)attributes,
        &buffer);
    if (result != kCVReturnSuccess || buffer == NULL) return -1;
    if (CVPixelBufferLockBaseAddress(buffer, 0) != kCVReturnSuccess) {
        CFRelease(buffer);
        return -1;
    }
    uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t dst_stride = CVPixelBufferGetBytesPerRow(buffer);
    if (base == NULL) {
        CVPixelBufferUnlockBaseAddress(buffer, 0);
        CFRelease(buffer);
        return -1;
    }
    for (uint32_t y = 0; y < enc->height; y++) {
        memcpy(base + (size_t)y * dst_stride,
            bgra + (size_t)y * stride,
            (size_t)enc->width * 4);
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    *out_buffer = buffer;
    return 0;
}

int zync_vt_encode(
    zync_vt_encoder *enc,
    const uint8_t *bgra,
    uint32_t stride,
    int64_t pts_us,
    int force_keyframe,
    uint8_t *out,
    size_t out_capacity,
    size_t *out_length,
    int *keyframe,
    char *err,
    size_t errcap) {
    if (enc == NULL || bgra == NULL || out == NULL || out_length == NULL || keyframe == NULL) {
        set_error(err, errcap, "invalid encode arguments");
        return -1;
    }
    if (stride < enc->width * 4) {
        set_error(err, errcap, "input stride is smaller than the frame width");
        return -1;
    }
    *out_length = 0;
    *keyframe = 0;

    CVPixelBufferRef pixel_buffer = NULL;
    if (create_pixel_buffer(enc, bgra, stride, &pixel_buffer) != 0) {
        set_error(err, errcap, "could not allocate BGRA pixel buffer");
        return -1;
    }

    struct encode_request request;
    memset(&request, 0, sizeof(request));
    request.out = out;
    request.out_capacity = out_capacity;

    pthread_mutex_lock(&enc->mutex);
    enc->request = &request;
    pthread_mutex_unlock(&enc->mutex);

    CMTime pts = CMTimeMake(pts_us, 1000000);
    CMTime duration = CMTimeMake(1, (int32_t)enc->fps);
    NSDictionary *frame_properties = nil;
    if (force_keyframe) {
        frame_properties = @{
            (__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame : @YES,
        };
    }
    OSStatus status = VTCompressionSessionEncodeFrame(
        enc->session,
        pixel_buffer,
        pts,
        duration,
        (__bridge CFDictionaryRef)frame_properties,
        NULL,
        NULL);
    CFRelease(pixel_buffer);
    if (status != noErr) {
        pthread_mutex_lock(&enc->mutex);
        enc->request = NULL;
        pthread_mutex_unlock(&enc->mutex);
        set_vt_error(enc, "VTCompressionSessionEncodeFrame failed", status, err, errcap);
        return -1;
    }

    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 2;
    pthread_mutex_lock(&enc->mutex);
    while (!request.done) {
        int wait_result = pthread_cond_timedwait(&enc->cond, &enc->mutex, &deadline);
        if (wait_result == ETIMEDOUT) {
            break;
        }
    }
    enc->request = NULL;
    int failed = request.failed;
    int produced = request.produced;
    size_t length = request.out_length;
    int is_key = request.keyframe;
    char request_error[256];
    memcpy(request_error, request.error, sizeof(request_error));
    pthread_mutex_unlock(&enc->mutex);

    if (failed) {
        set_error(err, errcap, request_error);
        return -1;
    }
    if (!produced) {
        if (err != NULL && errcap > 0) snprintf(err, errcap, "encoder produced no frame before timeout");
        return -1;
    }
    *out_length = length;
    *keyframe = is_key;
    return 1;
}

int zync_vt_encode_async(
    zync_vt_encoder *enc,
    const uint8_t *bgra,
    uint32_t stride,
    int64_t pts_us,
    int force_keyframe,
    char *err,
    size_t errcap) {
    if (enc == NULL || bgra == NULL) {
        set_error(err, errcap, "invalid async encode arguments");
        return -1;
    }
    if (stride < enc->width * 4) {
        set_error(err, errcap, "input stride is smaller than the frame width");
        return -1;
    }
    CVPixelBufferRef pixel_buffer = NULL;
    if (create_pixel_buffer(enc, bgra, stride, &pixel_buffer) != 0) {
        set_error(err, errcap, "could not allocate BGRA pixel buffer");
        return -1;
    }
    CMTime pts = CMTimeMake(pts_us, 1000000);
    CMTime duration = CMTimeMake(1, (int32_t)enc->fps);
    NSDictionary *frame_properties = nil;
    if (force_keyframe) {
        frame_properties = @{
            (__bridge NSString *)kVTEncodeFrameOptionKey_ForceKeyFrame : @YES,
        };
    }
    OSStatus status = VTCompressionSessionEncodeFrame(
        enc->session,
        pixel_buffer,
        pts,
        duration,
        (__bridge CFDictionaryRef)frame_properties,
        NULL,
        NULL);
    CFRelease(pixel_buffer);
    if (status != noErr) {
        set_vt_error(enc, "VTCompressionSessionEncodeFrame failed", status, err, errcap);
        return -1;
    }
    return 0;
}
