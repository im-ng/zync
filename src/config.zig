const std = @import("std");

pub const GpuMode = enum {
    auto,
    vaapi,
    nvenc,
    cpu,
};

pub const VideoMode = enum {
    h264,
    vp9,
    vp8,
    tiles,
};

/// Settings that decide where zync listens and how the video is produced.
/// Flags win over environment variables; both win over these defaults.
pub const Config = struct {
    listen: []const u8 = "0.0.0.0",
    port: u16 = 7731,
    cert: []const u8 = "~/.config/zync/zync.pem",
    key: []const u8 = "~/.config/zync/zync-key.pem",
    max_bitrate: u32 = 12000,
    fps: u8 = 60,
    video: VideoMode = .h264,
    gpu: GpuMode = .cpu,
    width: u32 = 1920,
    height: u32 = 1080,
    insecure_http: bool = false,
    debug: bool = false,

    pub const ValidateError = error{
        InvalidPort,
        InvalidBitrate,
        InvalidFps,
        InvalidSize,
        InsecureHttpNeedsLoopback,
    };

    /// Catch bad settings at startup instead of failing after the first viewer
    /// connects. Plain HTTP is limited to loopback because the login password
    /// would otherwise cross the LAN unencrypted.
    pub fn validate(self: Config) ValidateError!void {
        if (self.port == 0) {
            return error.InvalidPort;
        }
        if (self.max_bitrate < 500 or self.max_bitrate > 100_000) {
            return error.InvalidBitrate;
        }
        if (self.fps == 0 or self.fps > 144) {
            return error.InvalidFps;
        }
        if (self.width == 0 or self.height == 0 or self.width > 8192 or self.height > 8192) {
            return error.InvalidSize;
        }
        if (self.insecure_http and !isLoopback(self.listen)) {
            return error.InsecureHttpNeedsLoopback;
        }
    }

    fn isLoopback(address: []const u8) bool {
        return std.mem.eql(u8, address, "127.0.0.1") or
            std.mem.eql(u8, address, "::1") or
            std.ascii.eqlIgnoreCase(address, "localhost");
    }
};

test "default port is 7731" {
    try std.testing.expectEqual(7731, (Config{}).port);
}

test "defaults validate" {
    try (Config{}).validate();
    try std.testing.expectEqual(VideoMode.h264, (Config{}).video);
    try std.testing.expectEqual(GpuMode.cpu, (Config{}).gpu);
}

test "insecure http is limited to loopback" {
    var config = Config{ .insecure_http = true };
    try std.testing.expectError(error.InsecureHttpNeedsLoopback, config.validate());
    config.listen = "127.0.0.1";
    try config.validate();
}

test "out of range settings are rejected" {
    try std.testing.expectError(error.InvalidPort, (Config{ .port = 0 }).validate());
    try std.testing.expectError(error.InvalidFps, (Config{ .fps = 0 }).validate());
    try std.testing.expectError(
        error.InvalidBitrate,
        (Config{ .max_bitrate = 100 }).validate(),
    );
}
