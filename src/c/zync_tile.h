#ifndef ZYNC_TILE_H
#define ZYNC_TILE_H

#include <stddef.h>
#include <stdint.h>

struct zync_tile_encoder;

int zync_tile_open(struct zync_tile_encoder **out,
    uint32_t width, uint32_t height, uint32_t quality);
void zync_tile_close(struct zync_tile_encoder *enc);
const char *zync_tile_last_error(void);

/* Encode changed tiles into one packet:
 *   u32 tile_count (big-endian)
 *   for each tile:
 *     u16 x, u16 y, u16 width, u16 height, u32 jpeg_length,
 *     then jpeg_length bytes of JPEG.
 * Returns 1 for a packet, 0 when nothing changed, or a negative value on
 * error. */
int zync_tile_encode(struct zync_tile_encoder *enc,
    const uint8_t *pixels, uint32_t stride, uint32_t width, uint32_t height,
    int force_full, uint8_t *out, size_t out_capacity, size_t *out_length);

#endif
