const std = @import("std");
const codec = @import("dbus_codec.zig");
const dbus = @import("dbus.zig");

const desktop_path = "/org/freedesktop/portal/desktop";
const desktop_bus = "org.freedesktop.portal.Desktop";
const properties_interface = "org.freedesktop.DBus.Properties";
const request_interface = "org.freedesktop.portal.Request";
const session_interface = "org.freedesktop.portal.Session";
const remote_interface = "org.freedesktop.portal.RemoteDesktop";
const screencast_interface = "org.freedesktop.portal.ScreenCast";

pub const Error = error{
    RequestDenied,
    RequestFailed,
    MissingStream,
    MissingNodeId,
} || dbus.Error;

pub const Stream = struct {
    path: []const u8,
    node_id: u32,
    width: u32 = 0,
    height: u32 = 0,
    pipewire_serial: ?u32 = null,
};

/// One RemoteDesktop session, used for both screen capture and input. The
/// portal asks for permission on the GNOME screen the first time; a stored
/// restore token avoids the dialog on later starts.
pub const Portal = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    conn: *dbus.Connection,
    home: []const u8,

    remote_version: u32 = 0,
    screencast_version: u32 = 0,
    session_path: []const u8 = "",
    /// Saved portal token. Passing it back with persist_mode lets GNOME skip
    /// the approval dialog on later starts.
    restore_token: ?[]u8 = null,
    used_restore_token: bool = false,
    streams: []Stream = &.{},
    pipewire_fd: ?i32 = null,
    closed: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        conn: *dbus.Connection,
        home: []const u8,
    ) !Portal {
        var self = Portal{ .allocator = allocator, .io = io, .conn = conn, .home = home };
        try conn.addMatch("interface='org.freedesktop.portal.Request',member='Response'");
        try conn.addMatch("interface='org.freedesktop.portal.Session',member='Closed'");
        self.remote_version = try self.property(remote_interface, "version");
        self.screencast_version = try self.property(screencast_interface, "version");
        self.loadRestoreToken();
        return self;
    }

    pub fn deinit(self: *Portal) void {
        for (self.streams) |stream| {
            self.allocator.free(stream.path);
        }
        if (self.streams.len > 0) {
            self.allocator.free(self.streams);
        }
        if (self.session_path.len > 0) {
            self.allocator.free(self.session_path);
        }
        if (self.restore_token) |token| {
            self.allocator.free(token);
        }
        // PipeWire takes ownership of the descriptor in connect_fd, so zync
        // must not close it here.
    }

    fn tokenPath(self: *Portal) ![]u8 {
        return std.fs.path.join(self.allocator, &.{ self.home, ".config/zync/restore-token" });
    }

    fn loadRestoreToken(self: *Portal) void {
        const path = self.tokenPath() catch return;
        defer self.allocator.free(path);
        const contents = std.Io.Dir.cwd().readFileAlloc(
            self.io,
            path,
            self.allocator,
            .limited(4096),
        ) catch return;
        defer self.allocator.free(contents);
        const trimmed = std.mem.trim(u8, contents, " \t\r\n");
        if (trimmed.len == 0) {
            return;
        }
        self.restore_token = self.allocator.dupe(u8, trimmed) catch null;
    }

    fn saveRestoreToken(self: *Portal, token: []const u8) void {
        if (token.len == 0) {
            return;
        }
        const dir_path = std.fs.path.join(
            self.allocator,
            &.{ self.home, ".config/zync" },
        ) catch return;
        defer self.allocator.free(dir_path);
        std.Io.Dir.cwd().createDirPath(self.io, dir_path) catch |err| {
            std.debug.print("zync: could not create token directory: {s}\n", .{@errorName(err)});
            return;
        };
        const path = self.tokenPath() catch return;
        defer self.allocator.free(path);
        const file = std.Io.Dir.cwd().createFile(self.io, path, .{}) catch |err| {
            std.debug.print("zync: could not save restore token: {s}\n", .{@errorName(err)});
            return;
        };
        defer file.close(self.io);
        std.Io.File.writeStreamingAll(file, self.io, token) catch |err| {
            std.debug.print("zync: could not write restore token: {s}\n", .{@errorName(err)});
            return;
        };
        std.debug.print("zync: saved restore token ({d} bytes)\n", .{token.len});
    }

    fn resetSession(self: *Portal) void {
        if (self.session_path.len > 0) {
            self.conn.notify(.{
                .destination = desktop_bus,
                .path = self.session_path,
                .interface = session_interface,
                .member = "Close",
            }) catch |err| {
                std.debug.print("zync: could not close portal session: {s}\n", .{@errorName(err)});
            };
            self.allocator.free(self.session_path);
            self.session_path = "";
        }
        for (self.streams) |stream| {
            self.allocator.free(stream.path);
        }
        if (self.streams.len > 0) {
            self.allocator.free(self.streams);
            self.streams = &.{};
        }
    }

    fn property(self: *Portal, interface: []const u8, name: []const u8) !u32 {
        const reply = try self.conn.call(.{
            .destination = desktop_bus,
            .path = desktop_path,
            .interface = properties_interface,
            .member = "Get",
            .body_signature = "ss",
            .body = &.{
                .{ .string = interface },
                .{ .string = name },
            },
        });
        if (reply.body.len != 1 or reply.body[0] != .variant) {
            return error.RequestFailed;
        }
        return reply.body[0].variant.value.uint32;
    }

    /// Create the session, select keyboard and pointer, then start it. Try
    /// the saved restore token first; if the portal rejects it, fall back to
    /// a fresh session so startup still works.
    pub fn startSession(self: *Portal) !void {
        if (self.restore_token) |token| {
            self.startSessionWithToken(token) catch |err| {
                if (err == error.RequestDenied or err == error.Cancelled) {
                    return err;
                }
                std.debug.print(
                    "zync: saved restore token was not accepted ({s}, {s}); " ++
                        "asking for approval again\n",
                    .{ @errorName(err), self.conn.last_error },
                );
                self.resetSession();
                self.used_restore_token = false;
                try self.startSessionWithToken(null);
                return;
            };
            self.used_restore_token = true;
            return;
        }
        try self.startSessionWithToken(null);
    }

    fn startSessionWithToken(self: *Portal, restore_token: ?[]const u8) !void {
        var request_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer request_arena.deinit();
        const scratch = request_arena.allocator();

        // The GNOME portal requires a client-chosen session handle token.
        // Portal tokens must be plain alphanumeric strings, so use random
        // hex instead of the bus name (which contains a colon and a dot).
        var seed_bytes: [8]u8 = undefined;
        if (std.os.linux.getrandom(&seed_bytes, seed_bytes.len, 0) != seed_bytes.len) {
            return error.NoRandom;
        }
        var prng = std.Random.DefaultPrng.init(std.mem.readInt(u64, &seed_bytes, .little));
        var random: [12]u8 = undefined;
        prng.random().bytes(&random);
        const handle_token = try scratch.alloc(u8, random.len * 2);
        const alphabet = "abcdefghijklmnop";
        for (random, 0..) |byte, i| {
            handle_token[i * 2] = alphabet[byte >> 4];
            handle_token[i * 2 + 1] = alphabet[byte & 15];
        }
        const token_variant = try codec.makeVariant(
            scratch,
            "s",
            .{ .string = handle_token },
        );
        const created = try self.conn.call(.{
            .destination = desktop_bus,
            .path = desktop_path,
            .interface = remote_interface,
            .member = "CreateSession",
            .body_signature = "a{sv}",
            .body = &.{.{ .array = .{
                .element_signature = "{sv}",
                .items = &.{try dictEntry(scratch, "session_handle_token", token_variant)},
            } }},
        });
        if (created.body.len != 1 or created.body[0] != .object_path) {
            return error.RequestFailed;
        }
        // CreateSession returns a request handle. The real session handle
        // arrives in the Response signal's `session_handle` field.
        const created_response = try self.awaitResponse(created.body);
        const handle = dictValue(created_response, "session_handle") orelse
            return error.RequestFailed;
        // GNOME returns the session handle as a string, other portals as an
        // object path; both are the same D-Bus wire type.
        const path: []const u8 = switch (handle) {
            .object_path => |p| p,
            .string => |p| p,
            else => return error.RequestFailed,
        };
        self.session_path = try self.allocator.dupe(u8, path);

        {
            var options = std.ArrayList(codec.Value).empty;
            defer options.deinit(scratch);
            const types = try codec.makeVariant(scratch, "u", .{ .uint32 = 3 });
            try options.append(scratch, try dictEntry(scratch, "types", types));
            const persist = try codec.makeVariant(scratch, "u", .{ .uint32 = 2 });
            try options.append(
                scratch,
                try dictEntry(scratch, "persist_mode", persist),
            );
            if (restore_token) |token| {
                const saved = try codec.makeVariant(scratch, "s", .{ .string = token });
                try options.append(
                    scratch,
                    try dictEntry(scratch, "restore_token", saved),
                );
            }

            const selected = try self.conn.call(.{
                .destination = desktop_bus,
                .path = desktop_path,
                .interface = remote_interface,
                .member = "SelectDevices",
                .body_signature = "oa{sv}",
                .body = &.{
                    .{ .object_path = self.session_path },
                    .{ .array = .{ .element_signature = "{sv}", .items = options.items } },
                },
            });
            _ = try self.awaitResponse(selected.body);

            // A RemoteDesktop session only carries screen-capture streams
            // when ScreenCast sources are selected on the same session too.
            var cast_options = std.ArrayList(codec.Value).empty;
            defer cast_options.deinit(scratch);
            const monitor = try codec.makeVariant(scratch, "u", .{ .uint32 = 1 });
            try cast_options.append(
                scratch,
                try dictEntry(scratch, "types", monitor),
            );
            const cursor = try codec.makeVariant(scratch, "u", .{ .uint32 = 2 });
            try cast_options.append(
                scratch,
                try dictEntry(scratch, "cursor_mode", cursor),
            );
            const cast_selected = try self.conn.call(.{
                .destination = desktop_bus,
                .path = desktop_path,
                .interface = screencast_interface,
                .member = "SelectSources",
                .body_signature = "oa{sv}",
                .body = &.{
                    .{ .object_path = self.session_path },
                    .{ .array = .{ .element_signature = "{sv}", .items = cast_options.items } },
                },
            });
            _ = try self.awaitResponse(cast_selected.body);
        }

        const started = try self.conn.call(.{
            .destination = desktop_bus,
            .path = desktop_path,
            .interface = remote_interface,
            .member = "Start",
            .body_signature = "osa{sv}",
            .body = &.{
                .{ .object_path = self.session_path },
                .{ .string = "" },
                .{ .array = .{ .element_signature = "{sv}", .items = &.{} } },
            },
        });
        const response = try self.awaitResponse(started.body);
        if (dictValue(response, "restore_token")) |value| {
            if (value == .string and value.string.len > 0) {
                self.saveRestoreToken(value.string);
                if (self.restore_token) |old| {
                    self.allocator.free(old);
                }
                self.restore_token = self.allocator.dupe(u8, value.string) catch null;
            }
        }
        try self.readStreams(response);
    }

    /// Ask ScreenCast for the PipeWire file descriptor that belongs to this
    /// session. The descriptor arrives as an SCM_RIGHTS control message.
    pub fn openPipeWireRemote(self: *Portal) !i32 {
        const reply = try self.conn.call(.{
            .destination = desktop_bus,
            .path = desktop_path,
            .interface = screencast_interface,
            .member = "OpenPipeWireRemote",
            .body_signature = "oa{sv}",
            .body = &.{
                .{ .object_path = self.session_path },
                .{ .array = .{ .element_signature = "{sv}", .items = &.{} } },
            },
        });
        if (reply.body.len != 1 or reply.body[0] != .unix_fd) {
            return error.RequestFailed;
        }
        const fd: i32 = @bitCast(reply.body[0].unix_fd);
        self.pipewire_fd = fd;
        return fd;
    }

    pub fn waitClosed(self: *Portal) !void {
        const message = try self.conn.waitForSignal(session_interface, "Closed", self.session_path);
        if (message.type == .signal) {
            self.closed = true;
        }
    }

    /// Send Session.Close without failing when the connection was cancelled
    /// during startup. Failure paths use this before the bus is destroyed.
    pub fn closeSession(self: *Portal) void {
        closeSessionOn(self.conn, self.session_path);
    }

    fn awaitResponse(self: *Portal, body: []const codec.Value) !codec.Value {
        if (body.len != 1 or body[0] != .object_path) {
            return error.RequestFailed;
        }
        // The path points into the socket buffer, which the next read
        // overwrites. Copy it before waiting for the Response signal.
        const request_path = try self.allocator.dupe(u8, body[0].object_path);
        defer self.allocator.free(request_path);
        const message = try self.conn.waitForSignal(request_interface, "Response", request_path);
        if (message.body.len == 0 or message.body[0] != .uint32) {
            return error.RequestFailed;
        }
        switch (message.body[0].uint32) {
            0 => {},
            1 => return error.RequestDenied,
            else => return error.RequestFailed,
        }
        if (message.body.len < 2) {
            return error.RequestFailed;
        }
        return message.body[1];
    }

    fn readStreams(self: *Portal, response: codec.Value) !void {
        const streams_value = dictValue(response, "streams") orelse return error.MissingStream;
        if (streams_value != .array) {
            return error.MissingStream;
        }
        var result = std.ArrayList(Stream).empty;
        errdefer result.deinit(self.allocator);
        for (streams_value.array.items) |item| {
            if (item != .structure or item.structure.len != 2) {
                return error.MissingStream;
            }
            const properties = item.structure[1];
            // GNOME sends (u a{sv}) with the PipeWire node id as a uint32;
            // older portals sent (o a{sv}) with an object path instead.
            const node_id: u32 = switch (item.structure[0]) {
                .uint32 => |value| value,
                .object_path => |path| blk: {
                    const last = std.fs.path.basename(path);
                    break :blk std.fmt.parseInt(u32, last, 10) catch return error.MissingNodeId;
                },
                else => return error.MissingNodeId,
            };
            // Keep plain numbers: the variants point into the socket buffer,
            // which the next D-Bus read overwrites.
            var stream = Stream{
                .path = try std.fmt.allocPrint(self.allocator, "{d}", .{node_id}),
                .node_id = node_id,
            };
            _ = dictValue(properties, "node_id");
            if (dictValue(properties, "size")) |size| {
                if (size == .structure and size.structure.len == 2) {
                    if (size.structure[0] == .int32) {
                        stream.width = @intCast(size.structure[0].int32);
                    }
                    if (size.structure[1] == .int32) {
                        stream.height = @intCast(size.structure[1].int32);
                    }
                }
            }
            if (dictValue(properties, "pipewire-serial")) |serial| {
                if (serial == .uint32) {
                    stream.pipewire_serial = serial.uint32;
                }
            }
            try result.append(self.allocator, stream);
        }
        self.streams = try result.toOwnedSlice(self.allocator);
    }
};

pub fn closeSessionOn(conn: *dbus.Connection, session_path: []const u8) void {
    if (session_path.len == 0 or conn.isCancelled()) {
        return;
    }
    conn.notify(.{
        .destination = desktop_bus,
        .path = session_path,
        .interface = session_interface,
        .member = "Close",
    }) catch |err| {
        std.debug.print("zync: could not close portal session: {s}\n", .{@errorName(err)});
    };
}

fn dictEntry(allocator: std.mem.Allocator, key: []const u8, value: codec.Value) !codec.Value {
    const entry = try allocator.create(codec.DictEntry);
    entry.* = .{ .key = .{ .string = key }, .value = value };
    return .{ .dict = entry[0..1] };
}

fn dictValue(value: codec.Value, key: []const u8) ?codec.Value {
    if (value != .array) {
        return null;
    }
    for (value.array.items) |item| {
        if (item != .dict) {
            continue;
        }
        for (item.dict) |entry| {
            if (entry.key == .string and std.mem.eql(u8, entry.key.string, key)) {
                // Portal option dictionaries are a{sv}: every value is a
                // variant, and callers want the value inside it.
                return if (entry.value == .variant) entry.value.variant.value.* else entry.value;
            }
        }
    }
    return null;
}

test "find a value in a portal options dictionary" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const node = try codec.makeVariant(allocator, "u", .{ .uint32 = 42 });
    const options = codec.Value{ .array = .{
        .element_signature = "{sv}",
        .items = &.{try dictEntry(allocator, "node_id", node)},
    } };
    try std.testing.expectEqual(42, dictValue(options, "node_id").?.uint32);
    try std.testing.expectEqual(null, dictValue(options, "missing"));
}
