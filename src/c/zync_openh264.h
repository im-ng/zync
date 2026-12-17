#ifndef ZYNC_OPENH264_H
#define ZYNC_OPENH264_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct zync_openh264;

int zync_openh264_open(struct zync_openh264 **out,
    uint32_t width, uint32_t height, uint32_t fps, uint32_t bitrate_kbps);
void zync_openh264_close(struct zync_openh264 *enc);
const char *zync_openh264_last_error(void);

/* Copy the avcC decoder description built from the encoder's SPS/PPS. */
int zync_openh264_description(const struct zync_openh264 *enc,
    uint8_t *out, size_t capacity, size_t *out_length);

/* Returns 1 with one H.264 frame in `out` as length-prefixed NAL units,
 * 0 when the encoder produced no packet (for example a skipped frame), or a
 * negative value on error. */
int zync_openh264_encode(struct zync_openh264 *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts_us, int force_keyframe,
    uint8_t *out, size_t out_capacity, size_t *out_length, int *keyframe);

#ifdef __cplusplus
}
#endif

#endif
