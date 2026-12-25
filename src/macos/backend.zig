const std = @import("std");
const api = @import("../desktop/backend_api.zig");
const macos = @import("macos.zig");
const Injector = @import("input.zig").Injector;
const Slot = @import("../video/frame.zig").Slot;
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const Live = @import("../video/frame.zig").Live;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;
const InjectorRegistry = @import("../input/inject.zig").Registry;
const timeout = @import("../net/timeout.zig");

/// macOS desktop backend: ScreenCaptureKit feeds the shared Slot, a dedicated
/// worker encodes frames through asynchronous VideoToolbox callbacks into the
/// shared EncodedSlot, and CGEvent injects browser input.
pub const Manager = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    config: @import("../config.zig").Config = .{},
    home: []const u8 = "",
    slot: ?*Slot = null,
    encoded: ?*EncodedSlot = null,
    injectors: ?*InjectorRegistry = null,
    lives: ?*LiveRegistry = null,
    init_thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    state_mutex: std.Io.Mutex = .init,
    info_state: api.Info = .{},
    description: []u8 = &.{},
    live: Live = undefined,
    encoder: ?macos.VtEncoder = null,
    worker: ?EncoderWorker = null,
    worker_thread: ?std.Thread = null,
    force_keyframe: std.atomic.Value(bool) = .init(true),
    capture_handle: ?*anyopaque = null,
    capture_context: CaptureContext = undefined,
    capture_mutex: std.Io.Mutex = .init,
    capture_active: bool = false,
    injector: ?Injector = null,
    injector_thread: ?std.Thread = null,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) Manager {
        return .{ .allocator = allocator, .io = io };
    }

    pub fn start(self: *Manager, options: api.StartOptions) !void {
        self.config = options.config;
        self.home = options.home;
        self.slot = options.slot;
        self.encoded = options.encoded;
        self.injectors = options.injectors;
        self.lives = options.lives;
        self.stop.store(false, .release);
        self.state_mutex.lockUncancelable(self.io);
        self.info_state = .{ .fps = options.config.fps };
        self.state_mutex.unlock(self.io);
        self.init_thread = std.Thread.spawn(.{}, initTask, .{self}) catch |err| {
            std.debug.print("zync: macOS backend thread failed: {s}\n", .{@errorName(err)});
            return err;
        };
    }

    pub fn info(self: *Manager) api.Info {
        self.state_mutex.lockUncancelable(self.io);
        defer self.state_mutex.unlock(self.io);
        return self.info_state;
    }

    pub fn deinit(self: *Manager) void {
        self.stop.store(true, .release);
        if (self.init_thread) |thread| {
            thread.join();
            self.init_thread = null;
        }
        self.cleanupResources();
    }

    fn initTask(self: *Manager) void {
        self.initCapture() catch |err| {
            if (err != error.Cancelled) {
                std.debug.print("zync: macOS capture unavailable: {s}\n", .{@errorName(err)});
            }
            self.cleanupResources();
        };
    }

    fn initCapture(self: *Manager) !void {
        if (self.stop.load(.acquire)) {
            return error.Cancelled;
        }
        if (!macos.screenCapturePreflight()) {
            std.debug.print(
                "zync: screen recording permission is not granted; serving test picture (enable Zync in System Settings > Privacy & Security > Screen Recording and restart)\n",
                .{},
            );
            return;
        }
        const output_size = captureSize(self.config);
        const width = output_size.width;
        const height = output_size.height;
        const fps = self.config.fps;
        const bitrate = self.config.max_bitrate;
        const allocator = self.allocator;
        errdefer self.cleanupResources();

        var err = macos.ErrorBuffer{};
        const encoder_local = macos.VtEncoder.open(width, height, fps, bitrate, &err) orelse {
            std.debug.print("zync: VideoToolbox open failed: {s}\n", .{err.text()});
            return error.VideoToolboxUnavailable;
        };
        self.encoder = encoder_local;

        // Prime one keyframe before advertising live video: VideoToolbox only
        // exposes SPS/PPS (the WebCodecs avcC description) with the first
        // encoded output.
        const black = try allocator.alloc(u8, @as(usize, width) * @as(usize, height) * 4);
        defer allocator.free(black);
        @memset(black, 0);
        const prime_buffer = try allocator.alloc(u8, self.encoded.?.frame_capacity);
        defer allocator.free(prime_buffer);
        var prime_key = false;
        const prime_length = self.encoder.?.encode(
            black,
            width * 4,
            0,
            true,
            prime_buffer,
            &prime_key,
            &err,
        ) orelse {
            std.debug.print("zync: VideoToolbox prime failed: {s}\n", .{err.text()});
            return error.VideoToolboxEncodeFailed;
        };
        if (prime_length == 0) {
            return error.VideoToolboxEncodeFailed;
        }
        var description_buffer: [512]u8 = undefined;
        const description_length = self.encoder.?.description(&description_buffer, &err) orelse {
            std.debug.print("zync: VideoToolbox description failed: {s}\n", .{err.text()});
            return error.DescriptionUnavailable;
        };
        if (description_length == 0) {
            return error.DescriptionUnavailable;
        }
        if (self.stop.load(.acquire)) {
            return error.Cancelled;
        }

        self.worker = .{
            .io = self.io,
            .slot = self.slot.?,
            .encoded = self.encoded.?,
            .encoder = &self.encoder.?,
            .fps = fps,
            .force_keyframe = &self.force_keyframe,
            .stop = &self.stop,
        };
        if (!self.encoder.?.setCallback(EncoderWorker.onOutput, &self.worker.?)) {
            return error.CallbackRegistrationFailed;
        }
        self.worker_thread = try std.Thread.spawn(.{}, EncoderWorker.run, .{&self.worker.?});

        self.injector = Injector.init(self.allocator, self.io);
        self.injector_thread = try std.Thread.spawn(.{}, Injector.run, .{&self.injector.?});
        self.injectors.?.set(&self.injector.?);

        self.capture_context = .{
            .slot = self.slot.?,
            .width = width,
            .height = height,
        };
        self.capture_handle = macos.captureStart(
            width,
            height,
            fps,
            onCaptureFrame,
            &self.capture_context,
            &err,
        ) orelse {
            std.debug.print("zync: ScreenCaptureKit start failed: {s}\n", .{err.text()});
            return error.CaptureUnavailable;
        };
        self.capture_active = true;

        self.description = try allocator.dupe(u8, description_buffer[0..description_length]);
        self.live = .{
            .encoded = self.encoded.?,
            .description = self.description,
            .width = width,
            .height = height,
            .fps = fps,
            .frame_capacity = self.encoded.?.frame_capacity,
            .force_keyframe = &self.force_keyframe,
        };

        self.slot.?.setActiveHook(self, onViewerActive);
        self.setCaptureActive(self.slot.?.viewerCount() > 0);
        self.lives.?.set(&self.live);
        self.state_mutex.lockUncancelable(self.io);
        self.info_state = .{
            .width = width,
            .height = height,
            .fps = fps,
            .description = self.description,
        };
        self.state_mutex.unlock(self.io);
        std.debug.print(
            "zync: macOS capture ready: {d}x{d}@{d} H.264 (VideoToolbox, avcC {d} bytes)\n",
            .{ width, height, fps, description_length },
        );
    }

    fn cleanupResources(self: *Manager) void {
        if (self.lives) |lives| {
            lives.set(null);
        }
        if (self.injectors) |injectors| {
            injectors.set(null);
        }

        self.capture_mutex.lockUncancelable(self.io);
        const handle = self.capture_handle;
        self.capture_handle = null;
        self.capture_active = false;
        self.capture_mutex.unlock(self.io);
        if (handle) |value| {
            macos.captureStop(value);
        }

        self.stop.store(true, .release);
        if (self.worker) |*worker| {
            worker.wake();
        }
        if (self.worker_thread) |thread| {
            thread.join();
            self.worker_thread = null;
        }
        if (self.encoder) |*encoder| {
            encoder.deinit();
            self.encoder = null;
        }
        self.worker = null;

        if (self.injector) |*injector| {
            if (self.injector_thread) |thread| {
                injector.deinit();
                thread.join();
                self.injector_thread = null;
            }
            self.injector = null;
        }
        if (self.description.len > 0) {
            self.allocator.free(self.description);
            self.description = &.{};
        }
        self.state_mutex.lockUncancelable(self.io);
        self.info_state = .{ .fps = self.config.fps };
        self.state_mutex.unlock(self.io);
        self.slot = null;
        self.encoded = null;
        self.injectors = null;
        self.lives = null;
    }

    fn setCaptureActive(self: *Manager, active: bool) void {
        self.capture_mutex.lockUncancelable(self.io);
        defer self.capture_mutex.unlock(self.io);
        const handle = self.capture_handle orelse return;
        if (self.capture_active == active) {
            return;
        }
        var err = macos.ErrorBuffer{};
        if (macos.captureSetActive(handle, active, &err)) {
            self.capture_active = active;
        } else {
            std.debug.print("zync: macOS capture {s} failed: {s}\n", .{
                if (active) "resume" else "pause",
                err.text(),
            });
        }
    }
};

fn onViewerActive(user: *anyopaque, active: bool) void {
    const manager: *Manager = @ptrCast(@alignCast(user));
    manager.setCaptureActive(active);
}

const Size = struct {
    width: u32,
    height: u32,
};

/// Fit the configured output box to the main display's aspect ratio without
/// upscaling past native pixels. ScreenCaptureKit preserves aspect ratio, so
/// matching the display avoids letterbox bars and keeps normalized pointer
/// coordinates aligned with the captured picture.
fn captureSize(config: @import("../config.zig").Config) Size {
    const display = macos.displayInfo();
    if (display.width_px == 0 or display.height_px == 0) {
        return .{ .width = config.width, .height = config.height };
    }
    const display_width: f64 = @floatFromInt(display.width_px);
    const display_height: f64 = @floatFromInt(display.height_px);
    const requested_width: f64 = @floatFromInt(config.width);
    const requested_height: f64 = @floatFromInt(config.height);
    var scale = @min(requested_width / display_width, requested_height / display_height);
    if (scale > 1.0) {
        scale = 1.0;
    }
    var width: u32 = @intFromFloat(@round(display_width * scale));
    var height: u32 = @intFromFloat(@round(display_height * scale));
    width = @max(2, width & ~@as(u32, 1));
    height = @max(2, height & ~@as(u32, 1));
    return .{ .width = width, .height = height };
}

const CaptureContext = struct {
    slot: *Slot,
    width: u32,
    height: u32,
};

fn onCaptureFrame(
    bgra: [*]const u8,
    width: u32,
    height: u32,
    stride: u32,
    pts_us: i64,
    ctx: ?*anyopaque,
) callconv(.c) void {
    if (ctx == null) return;
    const capture_ctx: *CaptureContext = @ptrCast(@alignCast(ctx.?));
    if (width != capture_ctx.width or height != capture_ctx.height) return;
    const needed = @as(usize, stride) * @as(usize, height);
    capture_ctx.slot.publish(
        bgra[0..needed],
        stride,
        width,
        height,
        0,
        pts_us * 1000,
    ) catch return;
}

const EncoderWorker = struct {
    io: std.Io,
    slot: *Slot,
    encoded: *EncodedSlot,
    encoder: *macos.VtEncoder,
    fps: u32,
    force_keyframe: *std.atomic.Value(bool),
    stop: *std.atomic.Value(bool),
    pending: std.atomic.Value(u32) = .init(0),
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    error_flag: std.atomic.Value(bool) = .init(false),

    fn onOutput(
        status: c_int,
        data: ?[*]const u8,
        length: usize,
        keyframe: c_int,
        pts_us: i64,
        ctx: ?*anyopaque,
    ) callconv(.c) void {
        _ = pts_us;
        if (ctx == null) return;
        const self: *EncoderWorker = @ptrCast(@alignCast(ctx.?));
        if (status != 0) {
            self.error_flag.store(true, .release);
        } else if (data) |pointer| {
            if (length > 0) {
                self.encoded.publish(pointer[0..length], keyframe != 0) catch {
                    self.error_flag.store(true, .release);
                };
            }
        }
        _ = self.pending.fetchSub(1, .acq_rel);
        self.mutex.lockUncancelable(self.io);
        self.changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }

    fn wake(self: *EncoderWorker) void {
        self.mutex.lockUncancelable(self.io);
        self.changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }

    fn waitPendingBelow(self: *EncoderWorker, limit: u32) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (self.pending.load(.acquire) >= limit and !self.stop.load(.acquire)) {
            self.changed.waitTimeout(
                self.io,
                &self.mutex,
                timeout.durationTimeout(std.Io.Duration.fromMilliseconds(50)),
            ) catch |err| switch (err) {
                error.Timeout => {},
                error.Canceled => {},
            };
        }
        return !self.stop.load(.acquire);
    }

    fn run(self: *EncoderWorker) void {
        var seen: u64 = 0;
        // The priming keyframe used PTS 0, so captured frames start at 1.
        var frame_index: u64 = 1;
        const fps = @max(@as(u64, self.fps), 1);
        const interval_ns: i96 = @max(
            1,
            @divFloor(@as(i96, std.time.ns_per_s), @as(i96, self.fps)),
        );
        var last_encode_start: i96 = 0;
        var last_error_report: i96 = 0;
        while (!self.stop.load(.acquire)) {
            if (self.error_flag.swap(false, .acq_rel)) {
                const now_report = std.Io.Timestamp.now(self.io, .awake).nanoseconds;
                if (now_report - last_error_report >= std.time.ns_per_s) {
                    std.debug.print("zync: macOS VideoToolbox encode failed\n", .{});
                    last_error_report = now_report;
                }
            }
            if (self.slot.viewerCount() == 0) {
                self.slot.waitForFrame(
                    seen,
                    timeout.durationTimeout(std.Io.Duration.fromMilliseconds(50)),
                );
                continue;
            }
            if (!self.waitPendingBelow(3)) {
                break;
            }
            const now = std.Io.Timestamp.now(self.io, .awake);
            if (last_encode_start != 0 and now.nanoseconds - last_encode_start < interval_ns) {
                const wait = interval_ns - (now.nanoseconds - last_encode_start);
                std.Io.sleep(self.io, std.Io.Duration.fromNanoseconds(@intCast(wait)), .awake) catch break;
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
            const force = self.force_keyframe.swap(false, .acq_rel);
            const pts_us: i64 = @intCast(frame_index * 1_000_000 / fps);
            var err = macos.ErrorBuffer{};
            _ = self.pending.fetchAdd(1, .acq_rel);
            if (!self.encoder.encodeAsync(frame.pixels, frame.stride, pts_us, force, &err)) {
                _ = self.pending.fetchSub(1, .acq_rel);
                if (!self.stop.load(.acquire)) {
                    const now_report = std.Io.Timestamp.now(self.io, .awake).nanoseconds;
                    if (now_report - last_error_report >= std.time.ns_per_s) {
                        std.debug.print("zync: macOS VideoToolbox submit failed: {s}\n", .{err.text()});
                        last_error_report = now_report;
                    }
                }
                std.Io.sleep(self.io, std.Io.Duration.fromMilliseconds(10), .awake) catch break;
                continue;
            }
            frame_index += 1;
            last_encode_start = now.nanoseconds;
        }
    }
};

test "macOS backend captures and encodes a keyframe into the shared ring" {
    if (!macos.screenCapturePreflight()) {
        return error.SkipZigTest;
    }
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    var slot = Slot.init(allocator, io);
    defer slot.deinit();
    var encoded = try EncodedSlot.init(allocator, io, 1500);
    defer encoded.deinit();
    var injectors = InjectorRegistry{};
    var lives = LiveRegistry{};
    var shutdown = std.atomic.Value(bool).init(false);
    var manager = Manager.init(allocator, io);
    defer manager.deinit();
    try manager.start(.{
        .allocator = allocator,
        .io = io,
        .slot = &slot,
        .encoded = &encoded,
        .injectors = &injectors,
        .lives = &lives,
        .dbus_address = null,
        .home = "",
        .config = .{
            .width = 320,
            .height = 180,
            .fps = 10,
            .max_bitrate = 1500,
        },
        .backend = .portal,
        .watch_handoff = false,
        .shutdown = &shutdown,
    });
    slot.addViewer();
    defer slot.removeViewer();

    const deadline = std.Io.Timestamp.now(io, .awake).nanoseconds + 5 * std.time.ns_per_s;
    while (lives.get() == null and std.Io.Timestamp.now(io, .awake).nanoseconds < deadline) {
        std.Io.sleep(io, std.Io.Duration.fromMilliseconds(20), .awake) catch break;
    }
    const live = lives.get() orelse return error.TestUnexpectedResult;
    try std.testing.expect(live.width > 0);
    try std.testing.expect(live.height > 0);
    try std.testing.expect(live.width <= 320);
    try std.testing.expect(live.height <= 180);
    try std.testing.expect(live.width % 2 == 0);
    try std.testing.expect(live.height % 2 == 0);
    try std.testing.expect(live.description.len > 0);

    const buffer = try allocator.alloc(u8, encoded.frame_capacity);
    defer allocator.free(buffer);
    var got_frame = false;
    while (std.Io.Timestamp.now(io, .awake).nanoseconds < deadline) {
        const result = encoded.takeAt(buffer, 1);
        switch (result) {
            .frame => |frame| {
                try std.testing.expect(frame.keyframe);
                try std.testing.expect(frame.length > 0);
                got_frame = true;
                break;
            },
            .empty => {
                encoded.waitForSequence(
                    1,
                    timeout.durationTimeout(std.Io.Duration.fromMilliseconds(100)),
                );
            },
            .gap, .too_large => return error.TestUnexpectedResult,
        }
    }
    try std.testing.expect(got_frame);
}
