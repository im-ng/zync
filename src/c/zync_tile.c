/* Screen updates encoded as changed JPEG tiles. This mirrors the SPICE/VNC
 * style of sending only dirty rectangles: every update is self-contained, so
 * dropped frames cannot corrupt later pictures. */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <turbojpeg.h>

#include "zync_tile.h"

#define ZYNC_TILE_SIZE 256

struct zync_tile_encoder {
    tjhandle tjpeg;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    uint32_t quality;
    unsigned char *previous;
    size_t previous_size;
    bool previous_valid;
    unsigned char *jpeg_buffer;
    unsigned long jpeg_size;
};

static char last_error[256] = "";

static void set_error(const char *message) {
    snprintf(last_error, sizeof(last_error), "%s", message);
}

const char *zync_tile_last_error(void) {
    return last_error;
}

int zync_tile_open(struct zync_tile_encoder **out,
    uint32_t width, uint32_t height, uint32_t quality) {
    *out = NULL;
    last_error[0] = '\0';
    struct zync_tile_encoder *enc = calloc(1, sizeof(*enc));
    if (enc == NULL) {
        set_error("out of memory");
        return -1;
    }
    enc->tjpeg = tjInitCompress();
    if (enc->tjpeg == NULL) {
        set_error(tjGetErrorStr());
        free(enc);
        return -1;
    }
    enc->width = width;
    enc->height = height;
    enc->stride = width * 4;
    enc->quality = quality == 0 ? 75 : quality;
    enc->previous = calloc(1, (size_t)enc->stride * enc->height);
    if (enc->previous == NULL) {
        tjDestroy(enc->tjpeg);
        free(enc);
        set_error("out of memory");
        return -1;
    }
    enc->previous_size = (size_t)enc->stride * enc->height;
    *out = enc;
    return 0;
}

void zync_tile_close(struct zync_tile_encoder *enc) {
    if (enc == NULL) return;
    if (enc->tjpeg != NULL) tjDestroy(enc->tjpeg);
    if (enc->jpeg_buffer != NULL) tjFree(enc->jpeg_buffer);
    free(enc->previous);
    free(enc);
}

static bool tile_changed(const struct zync_tile_encoder *enc,
    const uint8_t *pixels, uint32_t stride, uint32_t x, uint32_t y,
    uint32_t tile_width, uint32_t tile_height) {
    for (uint32_t row = 0; row < tile_height; row++) {
        const uint8_t *current =
            pixels + (size_t)(y + row) * stride + (size_t)x * 4;
        const uint8_t *previous =
            enc->previous + (size_t)(y + row) * enc->stride + (size_t)x * 4;
        if (memcmp(current, previous, (size_t)tile_width * 4) != 0) {
            return true;
        }
    }
    return false;
}

static void save_tile(struct zync_tile_encoder *enc, const uint8_t *pixels,
    uint32_t stride, uint32_t x, uint32_t y, uint32_t tile_width,
    uint32_t tile_height) {
    for (uint32_t row = 0; row < tile_height; row++) {
        const uint8_t *current =
            pixels + (size_t)(y + row) * stride + (size_t)x * 4;
        uint8_t *previous =
            enc->previous + (size_t)(y + row) * enc->stride + (size_t)x * 4;
        memcpy(previous, current, (size_t)tile_width * 4);
    }
}

static void write_u16(uint8_t *out, size_t *position, uint16_t value) {
    out[*position + 0] = (uint8_t)(value >> 8);
    out[*position + 1] = (uint8_t)(value);
    *position += 2;
}

static void write_u32(uint8_t *out, size_t *position, uint32_t value) {
    out[*position + 0] = (uint8_t)(value >> 24);
    out[*position + 1] = (uint8_t)(value >> 16);
    out[*position + 2] = (uint8_t)(value >> 8);
    out[*position + 3] = (uint8_t)(value);
    *position += 4;
}

int zync_tile_encode(struct zync_tile_encoder *enc,
    const uint8_t *pixels, uint32_t stride, uint32_t width, uint32_t height,
    int force_full, uint8_t *out, size_t out_capacity, size_t *out_length) {
    *out_length = 0;
    if (enc == NULL || width != enc->width || height != enc->height || stride != enc->stride) {
        set_error("frame size changed");
        return -1;
    }
    if (out_capacity < 4) {
        set_error("output buffer too small");
        return -1;
    }
    if (!enc->previous_valid) force_full = 1;
    size_t position = 4;
    uint32_t count = 0;
    for (uint32_t y = 0; y < height; y += ZYNC_TILE_SIZE) {
        const uint32_t tile_height =
            y + ZYNC_TILE_SIZE <= height ? ZYNC_TILE_SIZE : height - y;
        for (uint32_t x = 0; x < width; x += ZYNC_TILE_SIZE) {
            const uint32_t tile_width =
                x + ZYNC_TILE_SIZE <= width ? ZYNC_TILE_SIZE : width - x;
            if (!force_full && !tile_changed(enc, pixels, stride, x, y,
                    tile_width, tile_height)) {
                continue;
            }
            if (tjCompress2(enc->tjpeg,
                    pixels + (size_t)y * stride + (size_t)x * 4,
                    (int)tile_width, (int)stride, (int)tile_height,
                    TJPF_BGRX, &enc->jpeg_buffer, &enc->jpeg_size,
                    TJSAMP_420, (int)enc->quality, TJFLAG_FASTDCT) < 0) {
                set_error(tjGetErrorStr());
                enc->previous_valid = false;
                return -1;
            }
            if (position + 12 + enc->jpeg_size > out_capacity) {
                set_error("tile packet does not fit in the frame buffer");
                enc->previous_valid = false;
                return -1;
            }
            write_u16(out, &position, (uint16_t)x);
            write_u16(out, &position, (uint16_t)y);
            write_u16(out, &position, (uint16_t)tile_width);
            write_u16(out, &position, (uint16_t)tile_height);
            write_u32(out, &position, (uint32_t)enc->jpeg_size);
            memcpy(out + position, enc->jpeg_buffer, enc->jpeg_size);
            position += enc->jpeg_size;
            save_tile(enc, pixels, stride, x, y, tile_width, tile_height);
            count++;
        }
    }
    if (count == 0) {
        return 0;
    }
    out[0] = (uint8_t)(count >> 24);
    out[1] = (uint8_t)(count >> 16);
    out[2] = (uint8_t)(count >> 8);
    out[3] = (uint8_t)(count);
    enc->previous_valid = true;
    *out_length = position;
    return 1;
}
