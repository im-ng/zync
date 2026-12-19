#ifndef ZYNC_PW_H
#define ZYNC_PW_H

#include <stdint.h>

/* Called on the PipeWire thread for each captured frame. The pixels are only
 * valid for the duration of the call. */
typedef void (*zync_pw_frame_fn)(void *user, const void *pixels, uint32_t stride,
    uint32_t width, uint32_t height, uint32_t format, int64_t pts_ns);

/* Called when the stream state changes. Both strings are only valid for the
 * duration of the call. */
typedef void (*zync_pw_state_fn)(void *user, const char *state, const char *error);

struct zync_pw;

/* Connect through the portal's file descriptor and start capturing. A zero
 * return means the background thread is running. */
int zync_pw_start(int fd, const char *target_serial, uint32_t node_id,
    uint32_t width, uint32_t height, uint32_t max_fps,
    zync_pw_frame_fn on_frame, zync_pw_state_fn on_state,
    void *user, struct zync_pw **out, int diag_enabled);

/* Connect to the session's default PipeWire daemon directly. Used by the
 * greeter spike where Mutter exposes a PipeWire node without a portal fd. */
int zync_pw_start_default(const char *target_serial, uint32_t node_id,
    uint32_t width, uint32_t height, uint32_t max_fps,
    zync_pw_frame_fn on_frame, zync_pw_state_fn on_state,
    void *user, struct zync_pw **out, int diag_enabled);

/* Pause or resume frame delivery without tearing down the portal stream. */
void zync_pw_set_active(struct zync_pw *pw, int active);

/* Stop capturing and release every PipeWire object. */
void zync_pw_stop(struct zync_pw *pw);

#endif
