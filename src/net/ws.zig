const std = @import("std");
const test_picture = @import("../video/test_picture.zig");
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const Slot = @import("../video/frame.zig").Slot;
const live_raw = @import("../video/live_raw.zig");
const InjectorRegistry = @import("../input/inject.zig").Registry;
const Live = @import("../video/frame.zig").Live;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;
const keymap = @import("../input/keymap.zig");
const clipboard = @import("../clipboard.zig");
const diag = @import("../diag.zig");
const timeout = @import("../net/timeout.zig");

/// A browser connection: one JSON control stream, plus binary frames from
/// either the live EncodedSlot stream or the built-in test picture. Each
/// connection owns its sender thread; the WebSocket writer is guarded by a mutex.
pub const Session = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    websocket: *std.http.Server.WebSocket,
    mutex: std.Io.Mutex = .init,
    stop: std.atomic.Value(bool) = .init(false),
    picture: test_picture.State = .{},
    encoded: ?*EncodedSlot = null,
    slot: ?*Slot = null,
    injectors: ?*InjectorRegistry = null,
    lives: ?*LiveRegistry = null,
    width: u32 = test_picture.width,
    height: u32 = test_picture.height,
    fps: u32 = 30,
    description: []const u8 = "",

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        websocket: *std.http.Server.WebSocket,
    ) Session {
        return .{ .allocator = allocator, .io = io, .websocket = websocket };
    }

    fn send(self: *Session, data: []const u8, opcode: std.http.Server.WebSocket.Opcode) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.websocket.writeMessage(data, opcode);
    }

    fn sendFrame(self: *Session, header: *const [24]u8, payload: []const u8) !void {
        var parts = [_][]const u8{ header, payload };
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        try self.websocket.writeMessageVec(&parts, .binary);
    }

    /// Send frames until the socket closes. The real desktop is streamed as
    /// H.264 or VP9 (decoded by WebCodecs); the zlib raw format and the
    /// built-in test picture remain as fallbacks before the encoder is ready.
    pub fn sendPictures(self: *Session) void {
        if (self.slot) |slot| slot.addViewer();
        defer if (self.slot) |slot| slot.removeViewer();
        // The raw/test fallback is paced at 20 fps; encoded video waits on the
        // EncodedSlot condition and wakes as soon as a frame is published.
        const raw_interval = std.Io.Duration.fromNanoseconds(std.time.ns_per_s / 20);
        const diag_enabled = diag.on();
        var next_at = std.Io.Timestamp.now(self.io, .awake);
        var next_ping = next_at;
        var seen_raw: u64 = 0;
        var have_raw = false;
        // The initial hello already advertised the live video when capture
        // was ready at connect time; otherwise send a second hello when it
        // comes up.
        var announced_video = self.description.len > 0 or blk: {
            if (self.lives) |lives| {
                if (lives.get()) |live| {
                    break :blk live.tiles or live.vp9 or live.vp8 or live.description.len > 0;
                }
            }
            break :blk false;
        };
        // Inter-coded frames chain together, so a viewer must start on an
        // IDR. Tile updates are self-contained, but a new viewer still needs
        // one full refresh before delta tiles.
        var needs_keyframe = true;
        var keyframe_requested = false;
        var next_sequence: u64 = 0;
        // Allocated once when the H.264 stream becomes live, then reused for
        // every frame. The sender never allocates per frame.
        var enc_buf: []u8 = &.{};
        defer {
            if (enc_buf.len > 0) {
                self.allocator.free(enc_buf);
            }
        }
        var diag_frames: i64 = 0;
        var diag_bytes: i64 = 0;
        var diag_max_frame: i64 = 0;
        var diag_send_sum: i64 = 0;
        var diag_send_max: i64 = 0;
        var diag_gaps: i64 = 0;
        var diag_start: i96 = if (diag_enabled)
            std.Io.Timestamp.now(self.io, .awake).nanoseconds
        else
            0;

        while (!self.stop.load(.acquire)) {
            const now = std.Io.Timestamp.now(self.io, .awake);
            const live_config: ?*const Live = if (self.lives) |registry| registry.get() else null;
            const video_ready = live_config != null and
                (live_config.?.tiles or live_config.?.vp9 or live_config.?.vp8 or
                    live_config.?.description.len > 0);
            var paced = false;
            var wait_encoded: ?*EncodedSlot = null;
            var wait_sequence: u64 = 0;
            if (video_ready) {
                const config = live_config.?;
                if (enc_buf.len == 0) {
                    enc_buf = self.allocator.alloc(u8, config.frame_capacity) catch break;
                }
                if (!announced_video) {
                    if (config.tiles) {
                        self.sendHelloFields(
                            "tiles",
                            config.width,
                            config.height,
                            config.fps,
                            "",
                        ) catch break;
                    } else if (config.vp9) {
                        self.sendHelloFields(
                            "vp9",
                            config.width,
                            config.height,
                            config.fps,
                            "",
                        ) catch break;
                    } else if (config.vp8) {
                        self.sendHelloFields(
                            "vp8",
                            config.width,
                            config.height,
                            config.fps,
                            "",
                        ) catch break;
                    } else {
                        self.sendHelloFields(
                            "h264",
                            config.width,
                            config.height,
                            config.fps,
                            config.description,
                        ) catch break;
                    }
                    announced_video = true;
                }
                if (needs_keyframe) {
                    if (next_sequence == 0) {
                        next_sequence = config.encoded.latestSequence() + 1;
                    }
                    if (!keyframe_requested) {
                        config.force_keyframe.store(true, .release);
                        keyframe_requested = true;
                    }
                }
                switch (config.encoded.takeAt(enc_buf, next_sequence)) {
                    .frame => |frame| {
                        next_sequence = frame.sequence + 1;
                        if (needs_keyframe and !frame.keyframe) {
                            // The forced IDR has not been encoded yet.
                        } else {
                            if (frame.keyframe) {
                                needs_keyframe = false;
                                keyframe_requested = false;
                            }
                            var header: [24]u8 = undefined;
                            frameHeader(
                                &header,
                                if (config.tiles) 2 else if (config.vp9) 3 else if (config.vp8) 4 else 0,
                                config.width,
                                config.height,
                                @intCast(now.toMicroseconds()),
                                std.time.us_per_s / @max(config.fps, 1),
                                frame.keyframe,
                            );
                            const send_start = if (diag_enabled)
                                std.Io.Timestamp.now(self.io, .awake)
                            else
                                std.Io.Timestamp.zero;
                            self.sendFrame(&header, enc_buf[0..frame.length]) catch break;
                            if (diag_enabled) {
                                const send_done = std.Io.Timestamp.now(self.io, .awake);
                                const send_ns = send_done.nanoseconds - send_start.nanoseconds;
                                const send_us: i64 = @intCast(@divFloor(send_ns, 1000));
                                diag_frames += 1;
                                const length_i64: i64 = @intCast(frame.length);
                                diag_bytes += length_i64;
                                if (length_i64 > diag_max_frame) {
                                    diag_max_frame = length_i64;
                                }
                                diag_send_sum += send_us;
                                if (send_us > diag_send_max) {
                                    diag_send_max = send_us;
                                }
                            }
                        }
                    },
                    .empty => {},
                    .gap => {
                        // The sender fell more than `capacity` frames behind.
                        // Drop the backlog and restart on a fresh IDR.
                        needs_keyframe = true;
                        keyframe_requested = false;
                        next_sequence = config.encoded.latestSequence() + 1;
                        if (diag_enabled) {
                            diag_gaps += 1;
                        }
                    },
                    .too_large => {
                        needs_keyframe = true;
                        keyframe_requested = false;
                        next_sequence = config.encoded.latestSequence() + 1;
                    },
                }
                wait_encoded = config.encoded;
                wait_sequence = next_sequence;
            } else if (self.slot) |slot| {
                if (live_raw.next(self.allocator, slot, &seen_raw) catch null) |raw| {
                    defer self.allocator.free(raw.data);
                    var header: [24]u8 = undefined;
                    frameHeader(
                        &header,
                        1,
                        raw.width,
                        raw.height,
                        @intCast(now.toMicroseconds()),
                        std.time.us_per_s / self.fps,
                        true,
                    );
                    self.sendFrame(&header, raw.data) catch break;
                    have_raw = true;
                } else if (!have_raw) {
                    const payload = test_picture.next(self.allocator, &self.picture) catch break;
                    defer self.allocator.free(payload);
                    var header: [24]u8 = undefined;
                    frameHeader(
                        &header,
                        1,
                        test_picture.width,
                        test_picture.height,
                        @intCast(now.toMicroseconds()),
                        std.time.us_per_s / 30,
                        true,
                    );
                    self.sendFrame(&header, payload) catch break;
                }
                paced = true;
            } else {
                const payload = test_picture.next(self.allocator, &self.picture) catch break;
                defer self.allocator.free(payload);
                var header: [24]u8 = undefined;
                frameHeader(
                    &header,
                    1,
                    test_picture.width,
                    test_picture.height,
                    @intCast(now.toMicroseconds()),
                    std.time.us_per_s / 30,
                    true,
                );
                self.sendFrame(&header, payload) catch break;
                paced = true;
            }

            if (diag_enabled and now.nanoseconds - diag_start >= std.time.ns_per_s) {
                if (diag_frames > 0) {
                    const fmt =
                        "zync-diag: send fps={d} bytes_avg={d} bytes_max={d} " ++
                        "send_avg={d}us send_max={d}us gaps={d}\n";
                    std.debug.print(fmt, .{
                        diag_frames,
                        @divFloor(diag_bytes, diag_frames),
                        diag_max_frame,
                        @divFloor(diag_send_sum, diag_frames),
                        diag_send_max,
                        diag_gaps,
                    });
                }
                diag_frames = 0;
                diag_bytes = 0;
                diag_max_frame = 0;
                diag_send_sum = 0;
                diag_send_max = 0;
                diag_gaps = 0;
                diag_start = now.nanoseconds;
            }

            if (now.nanoseconds >= next_ping.nanoseconds) {
                var text: [96]u8 = undefined;
                const ping = std.fmt.bufPrint(&text, "{{\"type\":\"ping\",\"t\":{d}}}", .{
                    now.toMicroseconds(),
                }) catch "";
                if (ping.len > 0) {
                    self.send(ping, .text) catch break;
                }
                next_ping = std.Io.Timestamp.addDuration(next_ping, std.Io.Duration.fromSeconds(1));
            }

            if (paced) {
                next_at = std.Io.Timestamp.addDuration(next_at, raw_interval);
                if (next_at.nanoseconds > now.nanoseconds) {
                    const wait = std.Io.Timestamp.durationTo(now, next_at);
                    std.Io.sleep(self.io, wait, .awake) catch break;
                }
            } else if (wait_encoded) |encoded_slot| {
                // Wait for the next encoded frame, with a short bound so
                // shutdown and the one-second ping are still noticed.
                encoded_slot.waitForSequence(
                    wait_sequence,
                    timeout.durationTimeout(std.Io.Duration.fromMilliseconds(100)),
                );
            } else {
                std.Io.sleep(self.io, std.Io.Duration.fromMilliseconds(2), .awake) catch break;
            }
        }
    }

    fn sendHelloFields(
        self: *Session,
        video: []const u8,
        width: u32,
        height: u32,
        fps: u32,
        description: []const u8,
    ) !void {
        var text: [1024]u8 = undefined;
        var encoded: [512]u8 = undefined;
        const desc = if (description.len > 0) blk: {
            const written = std.base64.standard.Encoder.encode(&encoded, description);
            break :blk written;
        } else "";
        var codec_buffer: [16]u8 = undefined;
        const codec: []const u8 = if (std.mem.eql(u8, video, "vp9"))
            "vp09.00.51.08"
        else if (std.mem.eql(u8, video, "vp8"))
            "vp8"
        else if (description.len > 6) blk: {
            const hex = "0123456789ABCDEF";
            const bytes = [_]u8{
                description[1], description[2], description[3],
            };
            break :blk std.fmt.bufPrint(&codec_buffer, "avc1.{c}{c}{c}{c}{c}{c}", .{
                hex[bytes[0] >> 4], hex[bytes[0] & 15],
                hex[bytes[1] >> 4], hex[bytes[1] & 15],
                hex[bytes[2] >> 4], hex[bytes[2] & 15],
            }) catch "avc1.640028";
        } else "raw";
        const fmt = "{{\"type\":\"hello\",\"v\":1,\"video\":\"{s}\"," ++
            "\"width\":{d},\"height\":{d},\"fps\":{d}," ++
            "\"codec\":\"{s}\",\"description\":\"{s}\"}}";
        const message = try std.fmt.bufPrint(&text, fmt, .{
            video, width, height, fps, codec, desc,
        });
        try self.send(message, .text);
    }

    pub fn sendHello(self: *Session) !void {
        if (self.lives) |lives| {
            if (lives.get()) |live| {
                if (live.tiles) {
                    return self.sendHelloFields("tiles", live.width, live.height, live.fps, "");
                }
                if (live.vp9) {
                    return self.sendHelloFields("vp9", live.width, live.height, live.fps, "");
                }
                if (live.vp8) {
                    return self.sendHelloFields("vp8", live.width, live.height, live.fps, "");
                }
                if (live.description.len > 0) {
                    return self.sendHelloFields(
                        "h264",
                        live.width,
                        live.height,
                        live.fps,
                        live.description,
                    );
                }
            }
        }
        const video: []const u8 = if (self.description.len > 0) "h264" else "raw";
        try self.sendHelloFields(video, self.width, self.height, self.fps, self.description);
    }

    /// Read browser messages until the socket closes.
    pub fn receive(self: *Session) void {
        while (true) {
            const message = self.websocket.readSmallMessage() catch return;
            if (message.opcode == .connection_close) {
                return;
            }
            if (message.opcode == .ping) {
                self.send(message.data, .pong) catch return;
                continue;
            }
            if (message.opcode == .text) {
                self.handleText(message.data);
            }
        }
    }

    fn handleText(self: *Session, data: []const u8) void {
        const parsed = std.json.parseFromSlice(
            std.json.Value,
            self.allocator,
            data,
            .{},
        ) catch return;
        defer parsed.deinit();
        if (parsed.value != .object) {
            return;
        }
        const object = parsed.value.object;
        const kind = object.get("type") orelse return;
        if (kind != .string) {
            return;
        }
        if (std.mem.eql(u8, kind.string, "keyframe")) {
            if (self.lives) |lives| {
                if (lives.get()) |live| {
                    live.force_keyframe.store(true, .release);
                }
            }
            return;
        }
        if (std.mem.eql(u8, kind.string, "clipboard")) {
            self.handleClipboard(object);
            return;
        }
        const registry = self.injectors orelse return;
        const injector = registry.get() orelse return;
        if (std.mem.eql(u8, kind.string, "key")) {
            const code = object.get("code") orelse return;
            const down = object.get("down") orelse return;
            if (code != .string or down != .bool) {
                return;
            }
            const keycode = keymap.keycode(code.string) orelse return;
            injector.enqueue(.{ .key = .{ .code = keycode, .down = down.bool } }) catch return;
        } else if (std.mem.eql(u8, kind.string, "move")) {
            const x = object.get("x") orelse return;
            const y = object.get("y") orelse return;
            if (x != .float and x != .integer) return;
            if (y != .float and y != .integer) return;
            const x_value: f64 = if (x == .float) x.float else @floatFromInt(x.integer);
            const y_value: f64 = if (y == .float) y.float else @floatFromInt(y.integer);
            injector.enqueue(.{ .move = .{ .x = x_value, .y = y_value } }) catch return;
        } else if (std.mem.eql(u8, kind.string, "button")) {
            const button = object.get("button") orelse return;
            const down = object.get("down") orelse return;
            if (button != .integer or down != .bool) return;
            injector.enqueue(.{ .button = .{
                .button = @intCast(button.integer),
                .down = down.bool,
            } }) catch return;
        } else if (std.mem.eql(u8, kind.string, "wheel")) {
            const axis = object.get("axis") orelse return;
            const steps = object.get("steps") orelse return;
            if (axis != .integer or steps != .integer) return;
            injector.enqueue(.{ .wheel = .{
                .axis = @intCast(axis.integer),
                .steps = @intCast(steps.integer),
            } }) catch return;
        }
    }

    fn handleClipboard(self: *Session, object: std.json.ObjectMap) void {
        const action = object.get("action") orelse return;
        if (action != .string) return;
        if (std.mem.eql(u8, action.string, "get")) {
            const text = clipboard.read(self.allocator, self.io) catch |err| {
                std.debug.print("zync: clipboard read failed: {s}\n", .{@errorName(err)});
                self.sendClipboardValue(null, clipboardErrorMessage(err));
                return;
            };
            self.sendClipboardValue(text, null);
            if (text) |value| self.allocator.free(value);
        } else if (std.mem.eql(u8, action.string, "set")) {
            if (object.get("mime")) |mime| {
                if (mime != .string or !clipboardMimeAllowed(mime.string)) {
                    self.sendClipboardSetResult(false, "Only text/plain clipboard sync is supported.");
                    return;
                }
            }
            const data = object.get("data") orelse {
                self.sendClipboardSetResult(false, "Missing clipboard text.");
                return;
            };
            if (data != .string) {
                self.sendClipboardSetResult(false, "Clipboard text must be a string.");
                return;
            }
            if (data.string.len > clipboard.max_text_bytes) {
                self.sendClipboardSetResult(false, "Clipboard text is too large (32 KiB limit).");
                return;
            }
            clipboard.write(self.io, data.string) catch |err| {
                std.debug.print("zync: clipboard write failed: {s}\n", .{@errorName(err)});
                self.sendClipboardSetResult(false, clipboardErrorMessage(err));
                return;
            };
            self.sendClipboardSetResult(true, null);
        }
    }

    fn sendClipboardValue(
        self: *Session,
        text: ?[]const u8,
        message: ?[]const u8,
    ) void {
        const payload = std.json.Stringify.valueAlloc(self.allocator, .{
            .type = "clipboard",
            .action = "value",
            .mime = "text/plain",
            .data = text,
            .message = message,
        }, .{}) catch return;
        defer self.allocator.free(payload);
        self.send(payload, .text) catch return;
    }

    fn sendClipboardSetResult(
        self: *Session,
        ok: bool,
        message: ?[]const u8,
    ) void {
        const payload = std.json.Stringify.valueAlloc(self.allocator, .{
            .type = "clipboard",
            .action = "set",
            .ok = ok,
            .message = message,
        }, .{}) catch return;
        defer self.allocator.free(payload);
        self.send(payload, .text) catch return;
    }
};

fn clipboardMimeAllowed(mime: []const u8) bool {
    return std.mem.eql(u8, mime, "text/plain") or
        std.mem.startsWith(u8, mime, "text/plain;");
}

fn clipboardErrorMessage(err: clipboard.Error) []const u8 {
    return switch (err) {
        error.TooLarge => "Clipboard text is too large (32 KiB limit).",
        error.Unavailable => "Clipboard unavailable: install wl-clipboard (wl-paste and wl-copy) on the Linux host.",
        error.OutOfMemory => "Clipboard operation ran out of memory.",
        error.ClipboardFailed => "Clipboard operation failed.",
    };
}

test "clipboard MIME accepts text/plain variants" {
    try std.testing.expect(clipboardMimeAllowed("text/plain"));
    try std.testing.expect(clipboardMimeAllowed("text/plain;charset=utf-8"));
    try std.testing.expect(!clipboardMimeAllowed("image/png"));
    try std.testing.expect(!clipboardMimeAllowed("text/html"));
}

/// 24-byte big-endian frame header from the wire protocol.
pub fn frameHeader(
    buffer: *[24]u8,
    format: u16,
    width: u32,
    height: u32,
    pts_us: u64,
    duration_us: u32,
    keyframe: bool,
) void {
    @memset(buffer, 0);
    buffer[0] = 1;
    // Bit 0 of the flag byte tells the browser whether this chunk starts a new
    // decode chain. Raw frames are always independent, so they set it too.
    buffer[1] = if (keyframe) 1 else 0;
    std.mem.writeInt(u16, buffer[2..4], format, .big);
    std.mem.writeInt(u32, buffer[4..8], width, .big);
    std.mem.writeInt(u32, buffer[8..12], height, .big);
    std.mem.writeInt(u64, buffer[12..20], pts_us, .big);
    std.mem.writeInt(u32, buffer[20..24], duration_us, .big);
}

test "frame header uses big-endian fields" {
    var header: [24]u8 = undefined;
    frameHeader(&header, 1, 320, 240, 0x0102030405060708, 33333, true);
    try std.testing.expectEqual(1, header[0]);
    try std.testing.expectEqual(1, header[1]);
    try std.testing.expectEqual(1, std.mem.readInt(u16, header[2..4], .big));
    try std.testing.expectEqual(320, std.mem.readInt(u32, header[4..8], .big));
    try std.testing.expectEqual(240, std.mem.readInt(u32, header[8..12], .big));
    try std.testing.expectEqual(
        @as(u64, 0x0102030405060708),
        std.mem.readInt(u64, header[12..20], .big),
    );
    try std.testing.expectEqual(33333, std.mem.readInt(u32, header[20..24], .big));
}

test "delta frames clear the keyframe flag" {
    var header: [24]u8 = undefined;
    frameHeader(&header, 0, 1920, 1080, 0, 0, false);
    try std.testing.expectEqual(0, header[1] & 1);
}

test "the encoded slot serves frames in order and reports a gap" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var slot = try EncodedSlot.init(allocator, std.testing.io, 500);
    defer slot.deinit();
    try slot.publish("a", true);
    try slot.publish("bb", false);
    var out: [64]u8 = undefined;

    const first = slot.takeAt(&out, 1).frame;
    try std.testing.expectEqual(1, first.length);
    try std.testing.expectEqual(1, first.sequence);
    try std.testing.expect(first.keyframe);

    const second = slot.takeAt(&out, 2).frame;
    try std.testing.expectEqual(2, second.length);
    try std.testing.expectEqual(2, second.sequence);
    try std.testing.expect(!second.keyframe);

    try std.testing.expect(slot.takeAt(&out, 3) == .empty);

    var sequence: u64 = 3;
    while (sequence <= EncodedSlot.capacity + 2) : (sequence += 1) {
        try slot.publish("x", false);
    }
    const gap = slot.takeAt(&out, 1);
    try std.testing.expect(gap == .gap);
}
