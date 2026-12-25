#import <CoreGraphics/CoreGraphics.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

#include <stdlib.h>
#include <stdio.h>
#include <string.h>

#include "zync_macos.h"

static void set_error(char *err, size_t errcap, NSError *error,
    const char *fallback) {
    if (err == NULL || errcap == 0) return;
    const char *message = fallback;
    if (error != nil && error.localizedDescription != nil) {
        message = error.localizedDescription.UTF8String;
    }
    snprintf(err, errcap, "%s", message != NULL ? message : "unknown error");
}

int zync_macos_screen_capture_preflight(void) {
    return CGPreflightScreenCaptureAccess() ? 1 : 0;
}

int zync_macos_screen_capture_request(void) {
    return CGRequestScreenCaptureAccess() ? 1 : 0;
}

static int copy_pixel_buffer(CVPixelBufferRef buffer,
    uint8_t **pixels, uint32_t *out_width, uint32_t *out_height,
    char *err, size_t errcap) {
    if (buffer == NULL) {
        if (err != NULL && errcap > 0) snprintf(err, errcap, "no pixel buffer");
        return -1;
    }
    OSType format = CVPixelBufferGetPixelFormatType(buffer);
    if (format != kCVPixelFormatType_32BGRA) {
        if (err != NULL && errcap > 0) {
            snprintf(err, errcap, "unexpected pixel format 0x%x", (unsigned)format);
        }
        return -1;
    }
    size_t width = CVPixelBufferGetWidth(buffer);
    size_t height = CVPixelBufferGetHeight(buffer);
    size_t stride = CVPixelBufferGetBytesPerRow(buffer);
    if (width == 0 || height == 0 || stride < width * 4) {
        if (err != NULL && errcap > 0) snprintf(err, errcap, "invalid frame size");
        return -1;
    }
    if (CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        if (err != NULL && errcap > 0) snprintf(err, errcap, "could not lock pixel buffer");
        return -1;
    }
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    if (base == NULL) {
        CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
        if (err != NULL && errcap > 0) snprintf(err, errcap, "missing pixel buffer base");
        return -1;
    }
    size_t packed_stride = width * 4;
    uint8_t *copy = malloc(packed_stride * height);
    if (copy == NULL) {
        CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
        if (err != NULL && errcap > 0) snprintf(err, errcap, "out of memory");
        return -1;
    }
    for (size_t y = 0; y < height; y++) {
        memcpy(copy + y * packed_stride, base + y * stride, packed_stride);
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    *pixels = copy;
    *out_width = (uint32_t)width;
    *out_height = (uint32_t)height;
    return 0;
}

static SCDisplay *pick_main_display(SCShareableContent *content) {
    CGDirectDisplayID main_id = CGMainDisplayID();
    for (SCDisplay *display in content.displays) {
        if (display.displayID == main_id) return display;
    }
    return content.displays.firstObject;
}

static SCShareableContent *fetch_shareable_content(char *err, size_t errcap) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block SCShareableContent *result = nil;
    __block NSError *failure = nil;
    [SCShareableContent getShareableContentWithCompletionHandler:^(
        SCShareableContent *content, NSError *error) {
        result = content;
        failure = error;
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
        if (err != NULL && errcap > 0) snprintf(err, errcap, "timed out waiting for shareable content");
        return nil;
    }
    if (result == nil || result.displays.count == 0) {
        set_error(err, errcap, failure, "no displays are available for capture");
        return nil;
    }
    return result;
}

int zync_macos_screen_capture_screenshot(
    uint8_t **pixels,
    uint32_t *width,
    uint32_t *height,
    char *err,
    size_t errcap) {
    if (pixels == NULL || width == NULL || height == NULL) return -1;
    *pixels = NULL;
    *width = 0;
    *height = 0;

    @autoreleasepool {
        SCShareableContent *content = fetch_shareable_content(err, errcap);
        if (content == nil) return -1;
        SCDisplay *display = pick_main_display(content);
        if (display == nil) {
            if (err != NULL && errcap > 0) snprintf(err, errcap, "no display selected");
            return -1;
        }
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
        SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
        CGDirectDisplayID display_id = display.displayID;
        config.width = CGDisplayPixelsWide(display_id);
        config.height = CGDisplayPixelsHigh(display_id);
        config.pixelFormat = kCVPixelFormatType_32BGRA;
        config.showsCursor = YES;
        config.scalesToFit = YES;
        config.capturesAudio = NO;

        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block CMSampleBufferRef sample = NULL;
        __block NSError *failure = nil;
        [SCScreenshotManager captureSampleBufferWithFilter:filter
            configuration:config
            completionHandler:^(CMSampleBufferRef buffer, NSError *error) {
                if (buffer != NULL) {
                    sample = (CMSampleBufferRef)CFRetain(buffer);
                }
                failure = error;
                dispatch_semaphore_signal(done);
            }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
            if (err != NULL && errcap > 0) snprintf(err, errcap, "timed out waiting for screenshot");
            return -1;
        }
        if (sample == NULL) {
            set_error(err, errcap, failure, "screenshot failed");
            return -1;
        }
        CVImageBufferRef image = CMSampleBufferGetImageBuffer(sample);
        int rc = copy_pixel_buffer(image, pixels, width, height, err, errcap);
        CFRelease(sample);
        return rc;
    }
}

void zync_macos_free(void *ptr) {
    free(ptr);
}

@interface ZyncCaptureStream : NSObject <SCStreamOutput, SCStreamDelegate>
@property (nonatomic, strong) SCStream *stream;
@property (nonatomic, assign) zync_capture_frame_cb callback;
@property (nonatomic, assign) void *context;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, assign) BOOL active;
@end

@implementation ZyncCaptureStream

- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen || sampleBuffer == NULL) return;
    if (self.callback == NULL) return;

    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sampleBuffer);
    if (format != NULL) {
        FourCharCode media_type = CMFormatDescriptionGetMediaType(format);
        if (media_type != kCMMediaType_Video) return;
    }

    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (attachments != NULL && CFArrayGetCount(attachments) > 0) {
        CFDictionaryRef dirty = (CFDictionaryRef)CFArrayGetValueAtIndex(attachments, 0);
        CFNumberRef status_ref = (CFNumberRef)CFDictionaryGetValue(dirty, (__bridge CFStringRef)SCStreamFrameInfoStatus);
        if (status_ref != NULL) {
            NSInteger status = 0;
            if (CFNumberGetValue(status_ref, kCFNumberNSIntegerType, &status)) {
                if (status != SCFrameStatusComplete && status != SCFrameStatusStarted) {
                    return;
                }
            }
        }
    }

    CVImageBufferRef image = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (image == NULL) return;
    OSType pixel_format = CVPixelBufferGetPixelFormatType(image);
    if (pixel_format != kCVPixelFormatType_32BGRA) return;
    size_t frame_width = CVPixelBufferGetWidth(image);
    size_t frame_height = CVPixelBufferGetHeight(image);
    size_t stride = CVPixelBufferGetBytesPerRow(image);
    if (frame_width == 0 || frame_height == 0 || stride < frame_width * 4) return;
    if (CVPixelBufferLockBaseAddress(image, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return;
    const uint8_t *base = CVPixelBufferGetBaseAddress(image);
    if (base != NULL) {
        CMTime pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer);
        int64_t pts_us = 0;
        if (CMTimeGetSeconds(pts) > 0) {
            CMTime converted = CMTimeConvertScale(pts, 1000000, kCMTimeRoundingMethod_RoundHalfAwayFromZero);
            pts_us = converted.value;
        }
        self.callback(base, (uint32_t)frame_width, (uint32_t)frame_height,
            (uint32_t)stride, pts_us, self.context);
    }
    CVPixelBufferUnlockBaseAddress(image, kCVPixelBufferLock_ReadOnly);
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    if (error != nil) {
        fprintf(stderr, "zync-spike: capture stream stopped: %s\n",
            error.localizedDescription.UTF8String);
    }
}

@end

int zync_macos_capture_start(
    uint32_t width,
    uint32_t height,
    uint32_t fps,
    zync_capture_frame_cb cb,
    void *ctx,
    void **out_handle,
    char *err,
    size_t errcap) {
    if (out_handle == NULL || cb == NULL) return -1;
    *out_handle = NULL;

    @autoreleasepool {
        SCShareableContent *content = fetch_shareable_content(err, errcap);
        if (content == nil) return -1;
        SCDisplay *display = pick_main_display(content);
        if (display == nil) {
            if (err != NULL && errcap > 0) snprintf(err, errcap, "no display selected");
            return -1;
        }
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:display excludingWindows:@[]];
        SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
        CGDirectDisplayID display_id = display.displayID;
        uint32_t pixel_width = width > 0 ? width : (uint32_t)CGDisplayPixelsWide(display_id);
        uint32_t pixel_height = height > 0 ? height : (uint32_t)CGDisplayPixelsHigh(display_id);
        config.width = pixel_width;
        config.height = pixel_height;
        config.pixelFormat = kCVPixelFormatType_32BGRA;
        config.showsCursor = YES;
        config.scalesToFit = YES;
        if (@available(macOS 14.0, *)) {
            /* The backend fits the output box to the display aspect ratio;
             * fill the frame exactly so normalized pointer coordinates match
             * the captured picture without rounding letterbox bars. */
            config.preservesAspectRatio = NO;
        }
        config.capturesAudio = NO;
        config.queueDepth = 3;
        if (fps > 0) {
            config.minimumFrameInterval = CMTimeMake(1, (int32_t)fps);
        }

        ZyncCaptureStream *capture = [[ZyncCaptureStream alloc] init];
        capture.callback = cb;
        capture.context = ctx;
        capture.queue = dispatch_queue_create("zync.spike.capture", DISPATCH_QUEUE_SERIAL);
        capture.stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:capture];
        NSError *failure = nil;
        if (![capture.stream addStreamOutput:capture
                                        type:SCStreamOutputTypeScreen
                          sampleHandlerQueue:capture.queue
                                         error:&failure]) {
            set_error(err, errcap, failure, "could not add capture output");
            return -1;
        }

        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSError *start_error = nil;
        [capture.stream startCaptureWithCompletionHandler:^(NSError *error) {
            start_error = error;
            dispatch_semaphore_signal(done);
        }];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
            if (err != NULL && errcap > 0) snprintf(err, errcap, "timed out starting capture");
            return -1;
        }
        if (start_error != nil) {
            set_error(err, errcap, start_error, "capture start failed");
            return -1;
        }
        capture.active = YES;
        *out_handle = (__bridge_retained void *)capture;
        return 0;
    }
}

int zync_macos_capture_set_active(void *handle, int active, char *err, size_t errcap) {
    if (handle == NULL) {
        if (err != NULL && errcap > 0) snprintf(err, errcap, "capture handle is missing");
        return -1;
    }
    ZyncCaptureStream *capture = (__bridge ZyncCaptureStream *)handle;
    @autoreleasepool {
        BOOL want = active ? YES : NO;
        if (capture.active == want) return 0;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSError *failure = nil;
        if (want) {
            [capture.stream startCaptureWithCompletionHandler:^(NSError *error) {
                failure = error;
                dispatch_semaphore_signal(done);
            }];
        } else {
            [capture.stream stopCaptureWithCompletionHandler:^(NSError *error) {
                failure = error;
                dispatch_semaphore_signal(done);
            }];
        }
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC)) != 0) {
            if (err != NULL && errcap > 0) {
                snprintf(err, errcap, "%s capture timed out", want ? "starting" : "stopping");
            }
            return -1;
        }
        if (failure != nil) {
            set_error(err, errcap, failure, want ? "capture resume failed" : "capture pause failed");
            return -1;
        }
        capture.active = want;
        return 0;
    }
}

void zync_macos_capture_stop(void *handle) {
    if (handle == NULL) return;
    ZyncCaptureStream *capture = (__bridge_transfer ZyncCaptureStream *)handle;
    @autoreleasepool {
        capture.callback = NULL;
        if (capture.active) {
            dispatch_semaphore_t done = dispatch_semaphore_create(0);
            [capture.stream stopCaptureWithCompletionHandler:^(NSError *error) {
                (void)error;
                dispatch_semaphore_signal(done);
            }];
            dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
            capture.active = NO;
        }
        NSError *failure = nil;
        [capture.stream removeStreamOutput:capture type:SCStreamOutputTypeScreen error:&failure];
        capture.stream = nil;
    }
}
