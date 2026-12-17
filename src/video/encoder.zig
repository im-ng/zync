const std = @import("std");
const Slot = @import("frame.zig").Slot;
const EncodedSlot = @import("frame.zig").EncodedSlot;
const Plane = @import("convert.zig").Plane;
const convert = @import("convert.zig");
const codec = @import("codec.zig");
const diag = @import("../diag.zig");
const timeout = @import("../net/timeout.zig");

/// Encoder thread. It encodes the newest captured frame and publishes the
/// result into the fixed EncodedSlot ring for browser senders.
pub const Loop = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    slot: *Slot,
    encoded: *EncodedSlot,
    encoder: *codec.Encoder,
    stop: std.atomic.Value(bool) = .init(false),
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,

    pub fn run(self: *Loop) void {
        const encoder = self.encoder;
        const diag_enabled = diag.on();

        var plane = Plane{ .y = &.{}, .u = &.{}, .v = &.{}, .width = 0, .height = 0 };
        defer {
            if (plane.y.len > 0) {
                plane.deinit(self.allocator);
            }
        }
        var out_buf: []u8 = &.{};
        defer {
            if (out_buf.len > 0) {
                self.allocator.free(out_buf);
            }
        }

        var seen: u64 = 0;
        const interval_ns: i96 = @max(
            1,
            @divFloor(@as(i96, std.time.ns_per_s), @as(i96, self.fps)),
        );
        var last_encode_start: i96 = 0;
        var diag_frames: i64 = 0;
        var diag_work_sum: i64 = 0;
        var diag_work_max: i64 = 0;
        var diag_interval_sum: i96 = 0;
        var diag_interval_max: i96 = 0;
        var diag_bytes_sum: i64 = 0;
        var diag_bytes_max: i64 = 0;
        var diag_keys: i64 = 0;
        var diag_last_publish: i96 = 0;
        var diag_last_seen: u64 = 0;
        var diag_start: i96 = if (diag_enabled)
            std.Io.Timestamp.now(self.io, .awake).nanoseconds
        else
            0;
        while (!self.stop.load(.acquire)) {
            // Only encode while at least one browser is connected. Idle
            // service memory and CPU stay low; capture is paused by the Slot's
            // viewer hook as well.
            if (self.slot.viewerCount() == 0) {
                if (plane.y.len > 0) {
                    plane.deinit(self.allocator);
                    plane = .{ .y = &.{}, .u = &.{}, .v = &.{}, .width = 0, .height = 0 };
                }
                if (out_buf.len > 0) {
                    self.allocator.free(out_buf);
                    out_buf = &.{};
                }
                self.slot.clearBuffers();
                seen = 0;
                self.encoder.release();
                self.slot.waitForFrame(
                    seen,
                    timeout.durationTimeout(std.Io.Duration.fromMilliseconds(50)),
                );
                continue;
            }
            if (self.encoder.isSuspended()) {
                self.encoder.restart() catch {
                    std.Io.sleep(
                        self.io,
                        std.Io.Duration.fromMilliseconds(100),
                        .awake,
                    ) catch break;
                    continue;
                };
            }
            const direct_frame = self.encoder.isGpu() or self.encoder.isTile();
            if (!direct_frame and plane.y.len == 0) {
                plane = Plane.init(self.allocator, self.width, self.height) catch return;
            }
            if (out_buf.len == 0) {
                out_buf = self.allocator.alloc(u8, self.encoded.frame_capacity) catch return;
            }
            const now = std.Io.Timestamp.now(self.io, .awake);
            // Encode every captured frame, but do not exceed the target rate.
            // Waiting for an absolute deadline and resetting it when no frame
            // was ready made the cadence irregular; this cap lets slow or
            // variable capture drive the exact frame times.
            if (last_encode_start != 0 and now.nanoseconds - last_encode_start < interval_ns) {
                const wait = interval_ns - (now.nanoseconds - last_encode_start);
                std.Io.sleep(self.io, std.Io.Duration.fromNanoseconds(wait), .awake) catch break;
                continue;
            }
            const frame = self.slot.acquire(&seen) orelse {
                self.slot.waitForFrame(
                    seen,
                    timeout.durationTimeout(std.Io.Duration.fromMilliseconds(50)),
                );
                continue;
            };
            defer self.slot.release();
            const frame_start = now.nanoseconds;
            const copy_done = std.Io.Timestamp.now(self.io, .awake);
            const work_start = copy_done.nanoseconds;
            const pts_us: i64 = @intCast(copy_done.toMicroseconds());
            var keyframe = false;
            const encoded = if (direct_frame)
                encoder.encodeFrame(
                    frame.pixels,
                    frame.stride,
                    pts_us,
                    out_buf,
                    &keyframe,
                ) catch |err| {
                    std.debug.print("zync: encode failed: {s}\n", .{@errorName(err)});
                    break;
                }
            else blk: {
                convert.strip(frame.pixels, frame.stride, false, &plane, 0, self.height);
                break :blk encoder.encodePlane(&plane, pts_us, out_buf, &keyframe) catch |err| {
                    std.debug.print("zync: encode failed: {s}\n", .{@errorName(err)});
                    break;
                };
            };
            if (encoded) |length| {
                self.encoded.publish(out_buf[0..length], keyframe) catch |err| {
                    std.debug.print("zync: publish failed: {s}\n", .{@errorName(err)});
                    break;
                };
                if (diag_enabled) {
                    const length_i64: i64 = @intCast(length);
                    diag_bytes_sum += length_i64;
                    if (length_i64 > diag_bytes_max) {
                        diag_bytes_max = length_i64;
                    }
                    if (keyframe) {
                        diag_keys += 1;
                    }
                }
            }
            last_encode_start = frame_start;
            if (diag_enabled) {
                const encode_done = std.Io.Timestamp.now(self.io, .awake);
                const work_us: i64 = @intCast(
                    @divFloor(encode_done.nanoseconds - work_start, 1000),
                );
                diag_frames += 1;
                diag_work_sum += work_us;
                if (work_us > diag_work_max) {
                    diag_work_max = work_us;
                }
                if (diag_last_publish != 0) {
                    const gap = encode_done.nanoseconds - diag_last_publish;
                    diag_interval_sum += gap;
                    if (gap > diag_interval_max) {
                        diag_interval_max = gap;
                    }
                }
                diag_last_publish = encode_done.nanoseconds;
                if (encode_done.nanoseconds - diag_start >= std.time.ns_per_s) {
                    const frames: i64 = @max(diag_frames, 1);
                    const intervals: i96 = @max(diag_frames - 1, 1);
                    const gap_avg_ns = @divFloor(diag_interval_sum, intervals);
                    const gap_avg: i64 = @intCast(@divFloor(gap_avg_ns, 1000));
                    const gap_max: i64 = @intCast(@divFloor(diag_interval_max, 1000));
                    const fmt =
                        "zync-diag: enc fps={d} cap_fps={d} work_avg={d}us " ++
                        "work_max={d}us gap_avg={d}us gap_max={d}us bytes_avg={d} " ++
                        "bytes_max={d} keys={d}\n";
                    std.debug.print(fmt, .{
                        diag_frames,
                        seen - diag_last_seen,
                        @divFloor(diag_work_sum, frames),
                        diag_work_max,
                        gap_avg,
                        gap_max,
                        @divFloor(diag_bytes_sum, frames),
                        diag_bytes_max,
                        diag_keys,
                    });
                    diag_frames = 0;
                    diag_work_sum = 0;
                    diag_work_max = 0;
                    diag_interval_sum = 0;
                    diag_interval_max = 0;
                    diag_bytes_sum = 0;
                    diag_bytes_max = 0;
                    diag_keys = 0;
                    diag_last_publish = 0;
                    diag_last_seen = seen;
                    diag_start = encode_done.nanoseconds;
                }
            }
        }
    }
};
