#ifndef ZYNC_MACOS_H
#define ZYNC_MACOS_H

#include <stddef.h>
#include <stdint.h>

/* Capture callback fields are tightly packed BGRA pixels valid only for the
 * duration of the callback. The callback runs on ScreenCaptureKit's queue. */
typedef void (*zync_capture_frame_cb)(
    const uint8_t *bgra,
    uint32_t width,
    uint32_t height,
    uint32_t stride,
    int64_t pts_us,
    void *ctx);

int zync_macos_screen_capture_preflight(void);
int zync_macos_screen_capture_request(void);
int zync_macos_screen_capture_screenshot(
    uint8_t **pixels,
    uint32_t *width,
    uint32_t *height,
    char *err,
    size_t errcap);
void zync_macos_free(void *ptr);

void zync_macos_display_info(
    double *width_pts,
    double *height_pts,
    double *origin_x,
    double *origin_y,
    uint32_t *width_px,
    uint32_t *height_px);

int zync_macos_capture_start(
    uint32_t width,
    uint32_t height,
    uint32_t fps,
    zync_capture_frame_cb cb,
    void *ctx,
    void **out_handle,
    char *err,
    size_t errcap);
int zync_macos_capture_set_active(void *handle, int active, char *err, size_t errcap);
void zync_macos_capture_stop(void *handle);

int zync_macos_accessibility_trusted(int prompt);
int zync_macos_pointer_move_norm(double nx, double ny);
int zync_macos_pointer_button(int button, int down);
int zync_macos_pointer_scroll(int axis, int steps);
int zync_macos_key_event(uint16_t keycode, int down, uint32_t modifiers);
void zync_macos_pointer_location(double *x, double *y);

int zync_macos_clipboard_read(
    char **out,
    size_t *length,
    size_t max_bytes,
    char *err,
    size_t errcap);
int zync_macos_clipboard_write(
    const char *data,
    size_t length,
    char *err,
    size_t errcap);

int zync_macos_verify_password(
    const char *user,
    const char *password,
    char *err,
    size_t errcap);

typedef void (*zync_tray_quit_cb)(void *ctx);
int zync_macos_tray_run(
    const char *url,
    zync_tray_quit_cb on_quit,
    void *ctx);
void zync_macos_tray_stop(void);

typedef struct zync_vt_encoder zync_vt_encoder;

int zync_vt_open(
    uint32_t width,
    uint32_t height,
    uint32_t fps,
    uint32_t bitrate_kbps,
    zync_vt_encoder **out,
    char *err,
    size_t errcap);
void zync_vt_close(zync_vt_encoder *enc);
int zync_vt_description(
    zync_vt_encoder *enc,
    uint8_t *out,
    size_t capacity,
    size_t *length,
    char *err,
    size_t errcap);
typedef void (*zync_vt_output_cb)(
    int status,
    const uint8_t *data,
    size_t length,
    int keyframe,
    int64_t pts_us,
    void *ctx);

int zync_vt_set_callback(
    zync_vt_encoder *enc,
    zync_vt_output_cb cb,
    void *ctx);
int zync_vt_encode_async(
    zync_vt_encoder *enc,
    const uint8_t *bgra,
    uint32_t stride,
    int64_t pts_us,
    int force_keyframe,
    char *err,
    size_t errcap);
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
    size_t errcap);

#endif
