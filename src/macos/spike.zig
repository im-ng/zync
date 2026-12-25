//! macOS streaming spike. This executable intentionally stays separate from
//! the Linux server so the native paths can be proven without disturbing the
//! existing backend: ScreenCaptureKit capture, VideoToolbox H.264 into the
//! browser WebCodecs handshake, CGEvent input, and OpenDirectory auth.

const std = @import("std");
const macos = @import("macos.zig");
const keymap = @import("keymap.zig");
const Slot = @import("../video/frame.zig").Slot;
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const Live = @import("../video/frame.zig").Live;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;
const ws = @import("../net/ws.zig");
const timeout = @import("../net/timeout.zig");

const viewer_page = @embedFile("../web/viewer.html");
const app_js = @embedFile("../web/app.js");
const style_css = @embedFile("../web/style.css");
const logo_png = @embedFile("../web/zync.png");

var shutdown_requested = std.atomic.Value(bool).init(false);
var active_connections = std.atomic.Value(u32).init(0);
const max_connections: u32 = 16;

fn onSignal(_: std.posix.SIG) callconv(.c) void {
    shutdown_requested.store(true, .release);
}

fn installSignalHandlers() void {
    var action = std.posix.Sigaction{
        .handler = .{ .handler = onSignal },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.INT, &action, null);
    std.posix.sigaction(std.posix.SIG.TERM, &action, null);
    std.posix.sigaction(std.posix.SIG.HUP, &action, null);
}

fn printOut(io: std.Io, comptime fmt: []const u8, args: anytype) !void {
    var buffer: [2048]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, fmt, args);
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

fn writeStderr(comptime fmt: []const u8, args: anytype) void {
    std.debug.print(fmt, args);
}

fn readStdinLine(io: std.Io, buffer: []u8) ![]const u8 {
    const count = try std.Io.File.stdin().readStreaming(io, &.{buffer});
    return std.mem.trimEnd(u8, buffer[0..count], "\r\n");
}

fn parseFloatArg(text: []const u8) f64 {
    return std.fmt.parseFloat(f64, text) catch {
        writeStderr("zync-spike: invalid number: {s}\n", .{text});
        std.process.exit(2);
    };
}

fn parseIntArg(comptime T: type, text: []const u8) T {
    return std.fmt.parseInt(T, text, 10) catch {
        writeStderr("zync-spike: invalid integer: {s}\n", .{text});
        std.process.exit(2);
    };
}

fn flagValue(args: []const []const u8, index: *usize, flag: []const u8) []const u8 {
    if (index.* + 1 >= args.len) {
        writeStderr("zync-spike: {s} needs a value\n", .{flag});
        std.process.exit(2);
    }
    index.* += 1;
    return args[index.*];
}

fn runAuth(allocator: std.mem.Allocator, io: std.Io, args: []const []const u8, env: ?*const std.process.Environ.Map) !void {
    var user: []const u8 = "";
    if (args.len > 2) {
        user = args[2];
    } else if (env) |map| {
        if (map.get("USER")) |value| {
            user = value;
        }
    }
    if (user.len == 0) {
        writeStderr("zync-spike: auth needs a user name or USER in the environment\n", .{});
        std.process.exit(2);
    }

    var password_buffer: [4096]u8 = undefined;
    const password = try readStdinLine(io, &password_buffer);
    if (password.len == 0) {
        writeStderr("zync-spike: empty password\n", .{});
        std.process.exit(2);
    }
    var err = macos.ErrorBuffer{};
    const result = macos.verifyPassword(allocator, user, password, &err) catch |error_value| {
        @memset(password_buffer[0..password.len], 0);
        return error_value;
    };
    @memset(password_buffer[0..password.len], 0);
    switch (result) {
        .ok => {
            try printOut(io, "ok\n", .{});
        },
        .denied => {
            writeStderr("zync-spike: denied ({s})\n", .{err.text()});
            std.process.exit(1);
        },
        .failed => {
            writeStderr("zync-spike: auth failed: {s}\n", .{err.text()});
            std.process.exit(2);
        },
    }
}

fn writePpm(allocator: std.mem.Allocator, io: std.Io, path: []const u8, shot: *macos.Screenshot) !void {
    const width: usize = shot.width;
    const height: usize = shot.height;
    var rgb = try allocator.alloc(u8, width * height * 3);
    defer allocator.free(rgb);
    for (0..height) |y| {
        for (0..width) |x| {
            const source = (y * width + x) * 4;
            const target = (y * width + x) * 3;
            rgb[target + 0] = shot.pixels[source + 2];
            rgb[target + 1] = shot.pixels[source + 1];
            rgb[target + 2] = shot.pixels[source + 0];
        }
    }
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var header_buffer: [128]u8 = undefined;
    const header = try std.fmt.bufPrint(&header_buffer, "P6\n{d} {d}\n255\n", .{ width, height });
    try std.Io.File.writeStreamingAll(file, io, header);
    try std.Io.File.writeStreamingAll(file, io, rgb);
}

fn runCapture(io: std.Io, args: []const []const u8) !void {
    var status_only = false;
    var prompt = false;
    var out_path: ?[]const u8 = null;
    var index: usize = 2;
    while (index < args.len) : (index += 1) {
        const arg = args[index];
        if (std.mem.eql(u8, arg, "--status")) {
            status_only = true;
        } else if (std.mem.eql(u8, arg, "--prompt")) {
            prompt = true;
        } else if (std.mem.eql(u8, arg, "--out")) {
            out_path = flagValue(args, &index, arg);
        } else {
            writeStderr("zync-spike: unknown capture flag: {s}\n", .{arg});
            std.process.exit(2);
        }
    }

    var screen = macos.screenCapturePreflight();
    if (!screen and prompt) {
        screen = macos.screenCaptureRequest();
    }
    const display = macos.displayInfo();
    const accessibility = macos.accessibilityTrusted(false);
    if (status_only or out_path == null) {
        try printOut(io, "screen capture permission: {s}\n", .{if (screen) "granted" else "not granted"});
        try printOut(io, "accessibility permission: {s}\n", .{if (accessibility) "granted" else "not granted"});
        try printOut(io, "main display: {d}x{d} px, {d:.1}x{d:.1} pt at ({d:.1}, {d:.1})\n", .{
            display.width_px,  display.height_px,
            display.width_pts, display.height_pts,
            display.origin_x,  display.origin_y,
        });
        return;
    }
    if (!screen) {
        writeStderr(
            "zync-spike: screen recording permission is not granted. Run with --prompt or enable this terminal/app in System Settings > Privacy & Security > Screen Recording, then restart it.\n",
            .{},
        );
        std.process.exit(2);
    }
    const path = out_path.?;
    var err = macos.ErrorBuffer{};
    var shot = macos.screenshot(&err) orelse {
        writeStderr("zync-spike: screenshot failed: {s}\n", .{err.text()});
        std.process.exit(2);
    };
    defer shot.deinit();
    try writePpm(std.heap.c_allocator, io, path, &shot);
    try printOut(io, "captured {d}x{d} to {s}\n", .{ shot.width, shot.height, path });
}

fn parseModifiers(text: []const u8) u32 {
    var mask: u32 = 0;
    var tokens = std.mem.tokenizeScalar(u8, text, ',');
    while (tokens.next()) |token| {
        if (std.ascii.eqlIgnoreCase(token, "shift")) {
            mask |= keymap.Modifier.shift;
        } else if (std.ascii.eqlIgnoreCase(token, "ctrl") or std.ascii.eqlIgnoreCase(token, "control")) {
            mask |= keymap.Modifier.control;
        } else if (std.ascii.eqlIgnoreCase(token, "alt") or std.ascii.eqlIgnoreCase(token, "option")) {
            mask |= keymap.Modifier.option;
        } else if (std.ascii.eqlIgnoreCase(token, "meta") or std.ascii.eqlIgnoreCase(token, "cmd")) {
            mask |= keymap.Modifier.command;
        } else {
            writeStderr("zync-spike: unknown modifier: {s}\n", .{token});
            std.process.exit(2);
        }
    }
    return mask;
}

fn requireAccessibility(prompt: bool) bool {
    const trusted = macos.accessibilityTrusted(prompt);
    if (!trusted) {
        writeStderr(
            "zync-spike: accessibility permission is not granted. Run with --prompt or enable this terminal/app in System Settings > Privacy & Security > Accessibility, then restart it.\n",
            .{},
        );
    }
    return trusted;
}

fn runInput(io: std.Io, args: []const []const u8) !void {
    if (args.len < 3) {
        writeStderr("zync-spike: usage: input status [--prompt] | where | move X Y | click [left|middle|right] | scroll N | key CODE [tap|down|up] [--mods LIST]\n", .{});
        std.process.exit(2);
    }
    const action = args[2];
    if (std.mem.eql(u8, action, "status")) {
        var prompt = false;
        for (args[3..]) |arg| {
            if (std.mem.eql(u8, arg, "--prompt")) {
                prompt = true;
            } else {
                writeStderr("zync-spike: unknown input status flag: {s}\n", .{arg});
                std.process.exit(2);
            }
        }
        const trusted = macos.accessibilityTrusted(prompt);
        try printOut(io, "accessibility permission: {s}\n", .{if (trusted) "granted" else "not granted"});
        const display = macos.displayInfo();
        try printOut(io, "main display: {d}x{d} px, {d:.1}x{d:.1} pt at ({d:.1}, {d:.1})\n", .{
            display.width_px,  display.height_px,
            display.width_pts, display.height_pts,
            display.origin_x,  display.origin_y,
        });
        return;
    }
    if (std.mem.eql(u8, action, "where")) {
        const point = macos.pointerLocation();
        const display = macos.displayInfo();
        const nx = if (display.width_pts > 0) (point.x - display.origin_x) / display.width_pts else 0;
        const ny = if (display.height_pts > 0) (point.y - display.origin_y) / display.height_pts else 0;
        try printOut(io, "pointer: ({d:.1}, {d:.1}) pt -> ({d:.3}, {d:.3}) normalized\n", .{ point.x, point.y, nx, ny });
        return;
    }
    if (!requireAccessibility(false)) {
        std.process.exit(2);
    }
    if (std.mem.eql(u8, action, "move")) {
        if (args.len < 5) {
            writeStderr("zync-spike: input move needs X Y\n", .{});
            std.process.exit(2);
        }
        const nx = parseFloatArg(args[3]);
        const ny = parseFloatArg(args[4]);
        if (!macos.pointerMove(nx, ny)) {
            writeStderr("zync-spike: pointer move failed\n", .{});
            std.process.exit(1);
        }
        try printOut(io, "moved pointer to ({d:.3}, {d:.3})\n", .{ nx, ny });
        return;
    }
    if (std.mem.eql(u8, action, "click")) {
        var button: c_int = 0;
        if (args.len > 3) {
            if (std.mem.eql(u8, args[3], "left")) {
                button = 0;
            } else if (std.mem.eql(u8, args[3], "middle")) {
                button = 1;
            } else if (std.mem.eql(u8, args[3], "right")) {
                button = 2;
            } else {
                writeStderr("zync-spike: unknown button: {s}\n", .{args[3]});
                std.process.exit(2);
            }
        }
        if (!macos.pointerButton(button, true) or !macos.pointerButton(button, false)) {
            writeStderr("zync-spike: pointer button failed\n", .{});
            std.process.exit(1);
        }
        try printOut(io, "clicked button {d}\n", .{button});
        return;
    }
    if (std.mem.eql(u8, action, "scroll")) {
        if (args.len < 4) {
            writeStderr("zync-spike: input scroll needs N\n", .{});
            std.process.exit(2);
        }
        const steps = parseIntArg(c_int, args[3]);
        if (!macos.pointerScroll(0, steps)) {
            writeStderr("zync-spike: pointer scroll failed\n", .{});
            std.process.exit(1);
        }
        try printOut(io, "scrolled {d} step(s)\n", .{steps});
        return;
    }
    if (std.mem.eql(u8, action, "key")) {
        if (args.len < 4) {
            writeStderr("zync-spike: input key needs a W3C key code\n", .{});
            std.process.exit(2);
        }
        const key_code = keymap.keycode(args[3]) orelse {
            writeStderr("zync-spike: unmapped key code: {s}\n", .{args[3]});
            std.process.exit(2);
        };
        var mode: []const u8 = "tap";
        var modifiers: u32 = 0;
        var index: usize = 4;
        while (index < args.len) : (index += 1) {
            const arg = args[index];
            if (std.mem.eql(u8, arg, "--mods")) {
                modifiers = parseModifiers(flagValue(args, &index, arg));
            } else if (std.mem.eql(u8, arg, "tap") or
                std.mem.eql(u8, arg, "down") or
                std.mem.eql(u8, arg, "up"))
            {
                mode = arg;
            } else {
                writeStderr("zync-spike: unknown key option: {s}\n", .{arg});
                std.process.exit(2);
            }
        }
        if (std.mem.eql(u8, mode, "tap") or std.mem.eql(u8, mode, "down")) {
            if (!macos.keyEvent(key_code, true, modifiers)) {
                writeStderr("zync-spike: key down failed\n", .{});
                std.process.exit(1);
            }
        }
        if (std.mem.eql(u8, mode, "tap") or std.mem.eql(u8, mode, "up")) {
            if (!macos.keyEvent(key_code, false, modifiers)) {
                writeStderr("zync-spike: key up failed\n", .{});
                std.process.exit(1);
            }
        }
        try printOut(io, "sent {s} ({s}, keycode 0x{x})\n", .{ args[3], mode, key_code });
        return;
    }
    writeStderr("zync-spike: unknown input action: {s}\n", .{action});
    std.process.exit(2);
}

fn fillSyntheticFrame(buffer: []u8, width: u32, height: u32, frame: u64) void {
    const w: usize = width;
    const h: usize = height;
    for (0..h) |y| {
        for (0..w) |x| {
            const offset = (y * w + x) * 4;
            const fx: u32 = @truncate(frame);
            buffer[offset + 0] = @truncate(x + fx * 4);
            buffer[offset + 1] = @truncate(y * 2 + fx * 2);
            buffer[offset + 2] = @truncate((x ^ y) + fx * 3);
            buffer[offset + 3] = 255;
        }
    }
    const box_size: usize = @max(@as(usize, 24), @min(w, h) / 4);
    const span_x = @max(@as(usize, 1), w - box_size);
    const span_y = @max(@as(usize, 1), h - box_size);
    const start_x = (@as(usize, @truncate(frame * 3)) % span_x);
    const start_y = (@as(usize, @truncate(frame * 2)) % span_y);
    for (start_y..start_y + box_size) |y| {
        for (start_x..start_x + box_size) |x| {
            const offset = (y * w + x) * 4;
            buffer[offset + 0] = 255;
            buffer[offset + 1] = 255;
            buffer[offset + 2] = 255;
        }
    }
}

fn runEncode(io: std.Io, args: []const []const u8) !void {
    var width: u32 = 640;
    var height: u32 = 360;
    var fps: u32 = 30;
    var bitrate: u32 = 4000;
    var frame_count: u32 = 10;
    var out_path: ?[]const u8 = null;
    var index: usize = 2;
    while (index < args.len) : (index += 1) {
        const arg = args[index];
        if (std.mem.eql(u8, arg, "--width")) {
            width = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--height")) {
            height = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--fps")) {
            fps = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--bitrate")) {
            bitrate = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--frames")) {
            frame_count = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--out")) {
            out_path = flagValue(args, &index, arg);
        } else {
            writeStderr("zync-spike: unknown encode flag: {s}\n", .{arg});
            std.process.exit(2);
        }
    }
    const allocator = std.heap.c_allocator;
    var err = macos.ErrorBuffer{};
    var encoder = macos.VtEncoder.open(width, height, fps, bitrate, &err) orelse {
        writeStderr("zync-spike: VideoToolbox open failed: {s}\n", .{err.text()});
        std.process.exit(2);
    };
    defer encoder.deinit();

    const frame_buffer = try allocator.alloc(u8, @as(usize, width) * height * 4);
    defer allocator.free(frame_buffer);
    var out_buffer = try allocator.alloc(u8, 4 * 1024 * 1024);
    defer allocator.free(out_buffer);
    var description: [512]u8 = undefined;
    var description_length: usize = 0;
    var total_bytes: usize = 0;
    var keyframes: u32 = 0;
    var keyframe_bytes: usize = 0;
    var output_file: ?std.Io.File = null;
    defer if (output_file) |file| file.close(io);
    if (out_path) |path| {
        output_file = try std.Io.Dir.cwd().createFile(io, path, .{});
    }

    var frame: u32 = 0;
    while (frame < frame_count) : (frame += 1) {
        fillSyntheticFrame(frame_buffer, width, height, frame);
        var is_key = false;
        const pts_us: i64 = @intCast(@as(u64, frame) * 1_000_000 / fps);
        const encoded = encoder.encode(
            frame_buffer,
            width * 4,
            pts_us,
            frame == 0,
            out_buffer,
            &is_key,
            &err,
        ) orelse {
            writeStderr("zync-spike: VideoToolbox encode failed at frame {d}: {s}\n", .{ frame, err.text() });
            std.process.exit(2);
        };
        if (encoded == 0) continue;
        total_bytes += encoded;
        if (is_key) {
            keyframes += 1;
            keyframe_bytes += encoded;
        }
        if (description_length == 0) {
            description_length = encoder.description(&description, &err) orelse 0;
        }
        if (output_file) |file| {
            var length_bytes: [4]u8 = undefined;
            std.mem.writeInt(u32, &length_bytes, @intCast(encoded), .big);
            try std.Io.File.writeStreamingAll(file, io, &length_bytes);
            try std.Io.File.writeStreamingAll(file, io, out_buffer[0..encoded]);
        }
    }
    try printOut(io, "VideoToolbox encoded {d} frame(s): keyframes={d} keyframe_bytes={d} total_bytes={d} description={d} bytes\n", .{
        frame_count, keyframes, keyframe_bytes, total_bytes, description_length,
    });
    if (description_length > 0) {
        var hex: [256]u8 = undefined;
        const digits = "0123456789abcdef";
        const shown: usize = if (description_length > 24) 24 else description_length;
        var i: usize = 0;
        while (i < shown) : (i += 1) {
            hex[i * 2] = digits[description[i] >> 4];
            hex[i * 2 + 1] = digits[description[i] & 0x0f];
        }
        var hex_length = shown * 2;
        if (description_length > shown) {
            hex[hex_length] = '.';
            hex[hex_length + 1] = '.';
            hex[hex_length + 2] = '.';
            hex_length += 3;
        }
        try printOut(io, "avcC prefix: {s}\n", .{hex[0..hex_length]});
    }
    if (out_path) |path| {
        try printOut(io, "wrote length-prefixed AVCC frames to {s}\n", .{path});
    }
}

const SyntheticSource = struct {
    io: std.Io,
    slot: *Slot,
    width: u32,
    height: u32,
    fps: u32,
    stop: *std.atomic.Value(bool),
    pixels: []u8,
    failed: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn run(self: *SyntheticSource) void {
        var frame: u64 = 0;
        const interval = std.Io.Duration.fromNanoseconds(
            @intCast(std.time.ns_per_s / @max(self.fps, 1)),
        );
        while (!self.stop.load(.acquire)) {
            fillSyntheticFrame(self.pixels, self.width, self.height, frame);
            const pts_ns: i64 = @intCast(frame * std.time.ns_per_s / self.fps);
            self.slot.publish(
                self.pixels,
                self.width * 4,
                self.width,
                self.height,
                0,
                pts_ns,
            ) catch |err| {
                self.failed.store(true, .release);
                writeStderr("zync-spike: synthetic publish failed: {s}\n", .{@errorName(err)});
                return;
            };
            frame += 1;
            std.Io.sleep(self.io, interval, .awake) catch return;
        }
    }
};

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
    width: u32,
    height: u32,
    fps: u32,
    force_keyframe: *std.atomic.Value(bool),
    stop: *std.atomic.Value(bool),
    error_flag: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),

    fn run(self: *EncoderWorker) void {
        const allocator = std.heap.c_allocator;
        const out_buffer = allocator.alloc(u8, self.encoded.frame_capacity) catch return;
        defer allocator.free(out_buffer);
        var err = macos.ErrorBuffer{};
        var seen: u64 = 0;
        var frame_index: u64 = 0;
        var encoded_count: u64 = 0;
        var last_report = std.Io.Timestamp.now(self.io, .awake);
        var report_frames: u64 = 0;
        while (!self.stop.load(.acquire)) {
            const frame = self.slot.acquire(&seen) orelse {
                self.slot.waitForFrame(
                    seen,
                    timeout.durationTimeout(std.Io.Duration.fromMilliseconds(50)),
                );
                continue;
            };
            defer self.slot.release();
            const force = self.force_keyframe.swap(false, .acq_rel);
            const pts_us: i64 = @intCast(frame_index * 1_000_000 / @max(self.fps, 1));
            var is_key = false;
            const encoded = self.encoder.encode(
                frame.pixels,
                frame.stride,
                pts_us,
                force,
                out_buffer,
                &is_key,
                &err,
            ) orelse {
                if (!self.stop.load(.acquire)) {
                    writeStderr("zync-spike: encode failed: {s}\n", .{err.text()});
                    self.error_flag.store(true, .release);
                }
                continue;
            };
            if (encoded > 0) {
                self.encoded.publish(out_buffer[0..encoded], is_key) catch |error_value| {
                    writeStderr("zync-spike: publish failed: {s}\n", .{@errorName(error_value)});
                };
                frame_index += 1;
                encoded_count += 1;
                report_frames += 1;
                const now = std.Io.Timestamp.now(self.io, .awake);
                if (now.nanoseconds - last_report.nanoseconds >= std.time.ns_per_s) {
                    var line: [160]u8 = undefined;
                    const text = std.fmt.bufPrint(&line, "zync-spike: encoded {d} frame(s), {d} total\n", .{ report_frames, encoded_count }) catch "";
                    if (text.len > 0) {
                        std.Io.File.stderr().writeStreamingAll(self.io, text) catch return;
                    }
                    report_frames = 0;
                    last_report = now;
                }
            }
        }
    }
};

const StreamContext = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    encoded: *EncodedSlot,
    lives: *LiveRegistry,
    width: u32,
    height: u32,
    fps: u32,
    description: []const u8,
};

const static_html_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "text/html; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
};
const static_js_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "text/javascript; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
};
const static_css_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "text/css; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
};
const static_png_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "image/png" },
    .{ .name = "Cache-Control", .value = "no-store" },
};

fn targetPath(target: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, target, "?#") orelse target.len;
    return target[0..end];
}

fn handleWebSocket(context: *const StreamContext, request: *std.http.Server.Request) !void {
    const upgrade = request.upgradeRequested();
    const key = switch (upgrade) {
        .websocket => |value| value orelse {
            try request.respond("Bad request", .{ .status = .bad_request });
            return;
        },
        else => {
            try request.respond("Bad request", .{ .status = .bad_request });
            return;
        },
    };
    var socket = try request.respondWebSocket(.{ .key = key });
    try socket.flush();
    var session = ws.Session.init(context.allocator, context.io, &socket);
    session.lives = context.lives;
    session.encoded = context.encoded;
    session.width = context.width;
    session.height = context.height;
    session.fps = context.fps;
    session.description = context.description;
    try session.sendHello();
    const sender = std.Thread.spawn(.{}, ws.Session.sendPictures, .{&session}) catch return error.ThreadSpawnFailed;
    session.receive();
    session.stop.store(true, .release);
    sender.join();
}

fn serveConnection(context: *const StreamContext, stream: std.Io.net.Stream) void {
    defer stream.close(context.io);
    var receive_buffer: [64 * 1024]u8 = undefined;
    var send_buffer: [16 * 1024]u8 = undefined;
    var reader = timeout.reader(context.io, stream, &receive_buffer, timeout.idle_timeout);
    var writer = timeout.writer(context.io, stream, &send_buffer, timeout.idle_timeout);
    var server = std.http.Server.init(&reader.interface, &writer.interface);
    while (true) {
        var request = server.receiveHead() catch return;
        const path = targetPath(request.head.target);
        if (std.mem.eql(u8, path, "/ws")) {
            handleWebSocket(context, &request) catch |err| {
                writeStderr("zync-spike: websocket failed: {s}\n", .{@errorName(err)});
                return;
            };
            return;
        }
        if (request.head.method != .GET) {
            request.respond("Method not allowed", .{ .status = .method_not_allowed }) catch return;
            continue;
        }
        if (std.mem.eql(u8, path, "/") or std.mem.eql(u8, path, "/viewer")) {
            request.respond(viewer_page, .{ .extra_headers = &static_html_header }) catch return;
        } else if (std.mem.eql(u8, path, "/app.js")) {
            request.respond(app_js, .{ .extra_headers = &static_js_header }) catch return;
        } else if (std.mem.eql(u8, path, "/style.css")) {
            request.respond(style_css, .{ .extra_headers = &static_css_header }) catch return;
        } else if (std.mem.eql(u8, path, "/zync.png")) {
            request.respond(logo_png, .{ .extra_headers = &static_png_header }) catch return;
        } else {
            request.respond("Not found", .{ .status = .not_found }) catch return;
        }
    }
}

const ConnectionTask = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    context: *const StreamContext,
    stream: std.Io.net.Stream,

    fn run(self: *ConnectionTask) void {
        defer {
            _ = active_connections.fetchSub(1, .acq_rel);
            self.allocator.destroy(self);
        }
        serveConnection(self.context, self.stream);
    }
};

fn runStream(allocator: std.mem.Allocator, io: std.Io, args: []const []const u8) !void {
    var source_name: []const u8 = "synthetic";
    var port: u16 = 7788;
    var width: u32 = 640;
    var height: u32 = 360;
    var fps: u32 = 30;
    var bitrate: u32 = 4000;
    var index: usize = 2;
    while (index < args.len) : (index += 1) {
        const arg = args[index];
        if (std.mem.eql(u8, arg, "--source")) {
            source_name = flagValue(args, &index, arg);
        } else if (std.mem.eql(u8, arg, "--port")) {
            port = parseIntArg(u16, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--width")) {
            width = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--height")) {
            height = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--fps")) {
            fps = parseIntArg(u32, flagValue(args, &index, arg));
        } else if (std.mem.eql(u8, arg, "--bitrate")) {
            bitrate = parseIntArg(u32, flagValue(args, &index, arg));
        } else {
            writeStderr("zync-spike: unknown stream flag: {s}\n", .{arg});
            std.process.exit(2);
        }
    }
    const use_capture = std.mem.eql(u8, source_name, "capture");
    const use_synthetic = std.mem.eql(u8, source_name, "synthetic");
    if (!use_capture and !use_synthetic) {
        writeStderr("zync-spike: --source must be synthetic or capture\n", .{});
        std.process.exit(2);
    }
    if (use_capture and !macos.screenCapturePreflight()) {
        writeStderr(
            "zync-spike: screen recording permission is not granted. Enable this terminal/app in System Settings > Privacy & Security > Screen Recording, restart it, or use --source synthetic.\n",
            .{},
        );
        std.process.exit(2);
    }

    var err = macos.ErrorBuffer{};
    var encoder = macos.VtEncoder.open(width, height, fps, bitrate, &err) orelse {
        writeStderr("zync-spike: VideoToolbox open failed: {s}\n", .{err.text()});
        return error.VideoToolboxUnavailable;
    };
    defer encoder.deinit();

    var slot = Slot.init(allocator, io);
    defer slot.deinit();
    var encoded = try EncodedSlot.init(allocator, io, bitrate);
    defer encoded.deinit();
    var force_keyframe = std.atomic.Value(bool).init(true);
    var stop_source = std.atomic.Value(bool).init(false);
    var stop_encoder = std.atomic.Value(bool).init(false);
    shutdown_requested.store(false, .release);

    var synthetic_source: ?SyntheticSource = null;
    var synthetic_thread: ?std.Thread = null;
    defer if (synthetic_thread) |thread| {
        if (synthetic_source) |*source| {
            source.stop.store(true, .release);
        }
        thread.join();
        allocator.free(synthetic_source.?.pixels);
    };
    if (use_synthetic) {
        synthetic_source = .{
            .io = io,
            .slot = &slot,
            .width = width,
            .height = height,
            .fps = fps,
            .stop = &stop_source,
            .pixels = try allocator.alloc(u8, @as(usize, width) * height * 4),
        };
        synthetic_thread = try std.Thread.spawn(.{}, SyntheticSource.run, .{&synthetic_source.?});
    }

    var capture_handle: ?*anyopaque = null;
    var capture_context = CaptureContext{ .slot = &slot, .width = width, .height = height };
    defer if (capture_handle) |handle| macos.captureStop(handle);
    if (use_capture) {
        capture_handle = macos.captureStart(
            width,
            height,
            fps,
            onCaptureFrame,
            &capture_context,
            &err,
        ) orelse {
            writeStderr("zync-spike: ScreenCaptureKit start failed: {s}\n", .{err.text()});
            return error.CaptureUnavailable;
        };
    }

    var worker = EncoderWorker{
        .io = io,
        .slot = &slot,
        .encoded = &encoded,
        .encoder = &encoder,
        .width = width,
        .height = height,
        .fps = fps,
        .force_keyframe = &force_keyframe,
        .stop = &stop_encoder,
    };
    var worker_thread = try std.Thread.spawn(.{}, EncoderWorker.run, .{&worker});
    defer {
        stop_encoder.store(true, .release);
        worker_thread.join();
    }

    var description_buffer: [512]u8 = undefined;
    var description_length: usize = 0;
    var attempts: usize = 0;
    while (attempts < 250 and description_length == 0) : (attempts += 1) {
        description_length = encoder.description(&description_buffer, &err) orelse {
            writeStderr("zync-spike: VideoToolbox description failed: {s}\n", .{err.text()});
            break;
        };
        if (description_length == 0) {
            std.Io.sleep(io, std.Io.Duration.fromMilliseconds(20), .awake) catch break;
        }
    }
    if (description_length == 0) {
        writeStderr("zync-spike: no encoded keyframe arrived; VideoToolbox did not produce a description\n", .{});
        return error.NoEncodedFrame;
    }
    const description = try allocator.dupe(u8, description_buffer[0..description_length]);
    defer allocator.free(description);

    var live = Live{
        .encoded = &encoded,
        .description = description,
        .width = width,
        .height = height,
        .fps = fps,
        .frame_capacity = encoded.frame_capacity,
        .force_keyframe = &force_keyframe,
    };
    var lives = LiveRegistry{};
    lives.set(&live);
    defer lives.set(null);

    const context = StreamContext{
        .allocator = allocator,
        .io = io,
        .encoded = &encoded,
        .lives = &lives,
        .width = width,
        .height = height,
        .fps = fps,
        .description = description,
    };

    installSignalHandlers();
    const address = try std.Io.net.IpAddress.resolve(io, "127.0.0.1", port);
    var listener = try address.listen(io, .{ .reuse_address = true });
    defer listener.deinit(io);

    try printOut(io, "zync-spike: streaming {s} {d}x{d}@{d} H.264 (VideoToolbox, avcC {d} bytes)\n", .{
        source_name, width, height, fps, description_length,
    });
    try printOut(io, "zync-spike: open http://127.0.0.1:{d}/ in a browser (loopback HTTP, no TLS/login)\n", .{port});

    while (!shutdown_requested.load(.acquire)) {
        var poll_fds = [_]std.posix.pollfd{.{
            .fd = listener.socket.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        const ready = std.posix.poll(&poll_fds, 100) catch |poll_error| {
            writeStderr("zync-spike: listener poll failed: {s}\n", .{@errorName(poll_error)});
            std.Io.sleep(io, std.Io.Duration.fromMilliseconds(50), .awake) catch break;
            continue;
        };
        if (ready == 0) {
            if (worker.error_flag.load(.acquire)) {
                return error.EncoderFailed;
            }
            continue;
        }
        const stream = listener.accept(io) catch |accept_error| {
            if (shutdown_requested.load(.acquire)) break;
            writeStderr("zync-spike: accept failed: {s}\n", .{@errorName(accept_error)});
            continue;
        };
        if (active_connections.load(.acquire) >= max_connections) {
            stream.close(io);
            continue;
        }
        _ = active_connections.fetchAdd(1, .acq_rel);
        const task = allocator.create(ConnectionTask) catch {
            _ = active_connections.fetchSub(1, .acq_rel);
            stream.close(io);
            continue;
        };
        task.* = .{
            .allocator = allocator,
            .io = io,
            .context = &context,
            .stream = stream,
        };
        const thread = std.Thread.spawn(.{}, ConnectionTask.run, .{task}) catch |spawn_error| {
            writeStderr("zync-spike: connection thread failed: {s}\n", .{@errorName(spawn_error)});
            _ = active_connections.fetchSub(1, .acq_rel);
            stream.close(io);
            allocator.destroy(task);
            continue;
        };
        thread.detach();
    }
}

fn usage(io: std.Io) !void {
    try std.Io.File.stdout().writeStreamingAll(io,
        \\zync-spike — macOS native streaming spike
        \\
        \\Usage:
        \\  zync-spike auth [USER]                      Verify local password (stdin) via OpenDirectory
        \\  zync-spike capture --status [--prompt]      Show screen recording / accessibility permission
        \\  zync-spike capture --out FILE [--prompt]    Capture one ScreenCaptureKit frame as PPM
        \\  zync-spike input status [--prompt]          Show accessibility permission / display geometry
        \\  zync-spike input where                      Show current pointer location
        \\  zync-spike input move X Y                   Move pointer to normalized display coordinates
        \\  zync-spike input click [left|middle|right]  Click current pointer position
        \\  zync-spike input scroll N                   Scroll N lines
        \\  zync-spike input key CODE [tap|down|up] [--mods shift,ctrl,alt,meta]
        \\  zync-spike encode [--out FILE]              Synthetic BGRA -> VideoToolbox H.264 smoke test
        \\  zync-spike stream [--source synthetic|capture] [--port 7788]
        \\                    [--width 640] [--height 360] [--fps 30] [--bitrate 4000]
        \\
    );
}

fn run(init: std.process.Init) !void {
    const allocator = std.heap.c_allocator;
    const io = init.io;
    var args = std.ArrayList([]const u8).empty;
    defer args.deinit(allocator);
    var iterator = std.process.Args.Iterator.init(init.minimal.args);
    while (iterator.next()) |arg| {
        try args.append(allocator, arg);
    }
    if (args.items.len < 2 or std.mem.eql(u8, args.items[1], "help") or std.mem.eql(u8, args.items[1], "--help")) {
        try usage(io);
        return;
    }
    const command = args.items[1];
    if (std.mem.eql(u8, command, "auth")) {
        try runAuth(allocator, io, args.items, init.environ_map);
    } else if (std.mem.eql(u8, command, "capture")) {
        try runCapture(io, args.items);
    } else if (std.mem.eql(u8, command, "input")) {
        try runInput(io, args.items);
    } else if (std.mem.eql(u8, command, "encode")) {
        try runEncode(io, args.items);
    } else if (std.mem.eql(u8, command, "stream")) {
        try runStream(allocator, io, args.items);
    } else {
        writeStderr("zync-spike: unknown command: {s}\n", .{command});
        std.process.exit(2);
    }
}

pub fn runMain(init: std.process.Init) !void {
    run(init) catch |err| {
        writeStderr("zync-spike: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}
