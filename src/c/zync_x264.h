#ifndef ZYNC_X264_H
#define ZYNC_X264_H

#include <stdint.h>

struct zync_encoder;

struct zync_x264_nal {
    uint8_t *data;
    int len;
    int type;
};

int zync_x264_open(struct zync_encoder **out, int width, int height,
    int fps, int bitrate_kbps);
int zync_x264_headers(struct zync_encoder *enc,
    struct zync_x264_nal **nals, int *count);
void zync_x264_force_keyframe(struct zync_encoder *enc);
int zync_x264_encode(struct zync_encoder *enc,
    const uint8_t *y, int y_stride,
    const uint8_t *u, int u_stride,
    const uint8_t *v, int v_stride,
    int64_t pts, struct zync_x264_nal **nals, int *count, int *keyframe);
void zync_x264_close(struct zync_encoder *enc);

#endif
