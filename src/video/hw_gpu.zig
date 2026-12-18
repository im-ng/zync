const std = @import("std");
const build_options = @import("build_options");
const vaapi = if (build_options.vaapi) @import("hw_vaapi.zig") else @import("hw_vaapi_stub.zig");

pub const Backend = enum(c_int) {
    auto = 0,
    vaapi = 1,
    nvenc = 2,
};

pub const Error = error{ HwUnavailable, HwEncodeFailed, OutputTooLarge };

const Kind = enum {
    none,
    vaapi,
    nvenc,
};

extern fn zync_nvenc_open(
    out: *?*anyopaque,
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
) c_int;
extern fn zync_nvenc_close(handle: *anyopaque) void;
extern fn zync_nvenc_last_error() [*:0]const u8;
extern fn zync_nvenc_description(
    handle: *const anyopaque,
    out: [*]u8,
    capacity: usize,
    length: *usize,
) c_int;
extern fn zync_nvenc_encode(
    handle: *anyopaque,
    pixels: [*]const u8,
    stride: u32,
    pts_us: i64,
    force_keyframe: c_int,
    out: [*]u8,
    out_capacity: usize,
    out_length: *usize,
    keyframe: *c_int,
) c_int;

var last_error: [512]u8 = undefined;
var last_error_length: usize = 0;

fn setErrorSlice(message: []const u8) void {
    const length = @min(message.len, last_error.len);
    @memcpy(last_error[0..length], message[0..length]);
    last_error_length = length;
}

pub fn lastError() []const u8 {
    return last_error[0..last_error_length];
}

fn openVaapi(
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
) ?Encoder {
    if (vaapi.open(width, height, fps, bitrate_kbps)) |handle| {
        return .{ .handle = handle, .kind = .vaapi };
    }
    setErrorSlice(vaapi.lastError());
    return null;
}

fn openNvenc(
    width: u32,
    height: u32,
    fps: u32,
    bitrate_kbps: u32,
) ?Encoder {
    var handle: ?*anyopaque = null;
    if (zync_nvenc_open(&handle, width, height, fps, bitrate_kbps) == 0 and handle != null) {
        return .{ .handle = handle, .kind = .nvenc };
    }
    setErrorSlice(std.mem.span(zync_nvenc_last_error()));
    return null;
}

pub const Encoder = struct {
    handle: ?*anyopaque = null,
    kind: Kind = .none,

    pub fn init(
        backend: Backend,
        width: u32,
        height: u32,
        fps: u32,
        bitrate_kbps: u32,
    ) !Encoder {
        last_error_length = 0;
        switch (backend) {
            .auto => {
                if (openVaapi(width, height, fps, bitrate_kbps)) |encoder| return encoder;
                if (openNvenc(width, height, fps, bitrate_kbps)) |encoder| return encoder;
            },
            .vaapi => {
                if (openVaapi(width, height, fps, bitrate_kbps)) |encoder| return encoder;
            },
            .nvenc => {
                if (openNvenc(width, height, fps, bitrate_kbps)) |encoder| return encoder;
            },
        }
        return error.HwUnavailable;
    }

    pub fn deinit(self: *Encoder) void {
        if (self.handle) |handle| {
            switch (self.kind) {
                .vaapi => vaapi.close(handle),
                .nvenc => zync_nvenc_close(handle),
                .none => {},
            }
            self.handle = null;
        }
        self.kind = .none;
    }

    pub fn backendName(self: *const Encoder) []const u8 {
        return switch (self.kind) {
            .vaapi => "vaapi",
            .nvenc => "nvenc",
            .none => "none",
        };
    }

    pub fn decoderDescription(self: *Encoder, allocator: std.mem.Allocator) ![]u8 {
        const handle = self.handle orelse return error.HwEncodeFailed;
        var buffer: [512]u8 = undefined;
        var length: usize = 0;
        const result = switch (self.kind) {
            .vaapi => vaapi.description(handle, buffer[0..], &length),
            .nvenc => zync_nvenc_description(handle, &buffer, buffer.len, &length),
            .none => return error.HwEncodeFailed,
        };
        if (result != 0) {
            setErrorSlice("could not build hardware H.264 description");
            return error.HwEncodeFailed;
        }
        return allocator.dupe(u8, buffer[0..length]);
    }

    pub fn encodeInto(
        self: *Encoder,
        pixels: []const u8,
        stride: u32,
        pts_us: i64,
        force_keyframe: bool,
        out: []u8,
        keyframe: *bool,
    ) !?usize {
        const handle = self.handle orelse return error.HwEncodeFailed;
        var length: usize = 0;
        var key: c_int = 0;
        const result = switch (self.kind) {
            .vaapi => vaapi.encode(
                handle,
                pixels,
                stride,
                pts_us,
                force_keyframe,
                out,
                &length,
                &key,
            ),
            .nvenc => zync_nvenc_encode(
                handle,
                pixels.ptr,
                stride,
                pts_us,
                if (force_keyframe) 1 else 0,
                out.ptr,
                out.len,
                &length,
                &key,
            ),
            .none => return error.HwEncodeFailed,
        };
        if (result < 0) {
            const message = switch (self.kind) {
                .vaapi => vaapi.lastError(),
                .nvenc => std.mem.span(zync_nvenc_last_error()),
                .none => "",
            };
            setErrorSlice(message);
            if (std.mem.indexOf(u8, message, "larger than") != null) {
                return error.OutputTooLarge;
            }
            return error.HwEncodeFailed;
        }
        if (result == 0) return null;
        keyframe.* = key != 0;
        return length;
    }
};
