const std = @import("std");
const http = @import("http.zig");
const tls = @import("tls.zig");
const timeout = @import("timeout.zig");

/// One thread per browser. Everything mutable here is owned by that thread;
/// the shared session store protects itself with a mutex.
pub const Transport = union(enum) {
    plain: std.Io.net.Stream,
    tls: *tls.Connection,

    /// Wake a connection thread blocked on a read or write so it can exit.
    pub fn shutdown(self: *const Transport, io: std.Io) void {
        switch (self.*) {
            .plain => |stream| stream.shutdown(io, .both) catch |err| {
                std.debug.print("zync: connection shutdown failed: {s}\n", .{@errorName(err)});
            },
            .tls => |connection| connection.stream.shutdown(io, .both) catch |err| {
                std.debug.print("zync: TLS connection shutdown failed: {s}\n", .{@errorName(err)});
            },
        }
    }
};

pub fn serve(
    allocator: std.mem.Allocator,
    io: std.Io,
    sessions: *@import("../auth/session.zig").Store,
    user: []const u8,
    peer: []const u8,
    encoded: ?*@import("../video/frame.zig").EncodedSlot,
    slot: ?*@import("../video/frame.zig").Slot,
    injectors: *@import("../input/inject.zig").Registry,
    lives: *@import("../video/frame.zig").LiveRegistry,
    width: u32,
    height: u32,
    fps: u32,
    description: []const u8,
    gate_credential_path: ?[]const u8,
    login_mode: http.LoginMode,
    transport: Transport,
) void {
    defer allocator.free(peer);
    switch (transport) {
        .plain => |stream| {
            defer stream.close(io);
            // The WebSocket reader buffer also holds incoming frames, so it
            // needs to be large enough for a message plus the HTTP head.
            var receive_buffer: [64 * 1024]u8 = undefined;
            var send_buffer: [16 * 1024]u8 = undefined;
            var reader = timeout.reader(io, stream, &receive_buffer, timeout.idle_timeout);
            var writer = timeout.writer(io, stream, &send_buffer, timeout.idle_timeout);
            handle(
                allocator,
                io,
                sessions,
                user,
                peer,
                encoded,
                slot,
                injectors,
                lives,
                width,
                height,
                fps,
                description,
                gate_credential_path,
                login_mode,
                &reader.interface,
                &writer.interface,
            );
        },
        .tls => |connection| {
            defer connection.deinit();
            handle(
                allocator,
                io,
                sessions,
                user,
                peer,
                encoded,
                slot,
                injectors,
                lives,
                width,
                height,
                fps,
                description,
                gate_credential_path,
                login_mode,
                &connection.reader,
                &connection.writer,
            );
        },
    }
}

fn handle(
    allocator: std.mem.Allocator,
    io: std.Io,
    sessions: *@import("../auth/session.zig").Store,
    user: []const u8,
    peer: []const u8,
    encoded: ?*@import("../video/frame.zig").EncodedSlot,
    slot: ?*@import("../video/frame.zig").Slot,
    injectors: *@import("../input/inject.zig").Registry,
    lives: *@import("../video/frame.zig").LiveRegistry,
    width: u32,
    height: u32,
    fps: u32,
    description: []const u8,
    gate_credential_path: ?[]const u8,
    login_mode: http.LoginMode,
    reader: *std.Io.Reader,
    writer: *std.Io.Writer,
) void {
    var server = std.http.Server.init(reader, writer);
    var context = http.Context{
        .allocator = allocator,
        .io = io,
        .sessions = sessions,
        .user = user,
        .peer = peer,
        .encoded = encoded,
        .slot = slot,
        .injectors = injectors,
        .lives = lives,
        .width = width,
        .height = height,
        .fps = fps,
        .description = description,
        .gate_credential_path = gate_credential_path,
        .login_mode = login_mode,
    };

    while (true) {
        var request = server.receiveHead() catch return;
        const take_over = http.route(&context, &request) catch return;
        if (take_over) {
            return;
        }
    }
}
