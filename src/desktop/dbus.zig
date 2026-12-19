const std = @import("std");
const codec = @import("dbus_codec.zig");

/// A synchronous D-Bus client for the session bus. Calls are serialised: one
/// method call is outstanding at a time, and signals that arrive while waiting
/// are copied into a queue so the portal layer can consume them later.
pub const Error = error{
    MissingBusAddress,
    UnsupportedBusAddress,
    AuthenticationFailed,
    MessageTooLarge,
    ControlTruncated,
    DbusError,
    NoReply,
    ConnectionClosed,
    Cancelled,
} || codec.Error || std.mem.Allocator.Error;

const MAX_MESSAGE_SIZE = 64 * 1024;
const MAX_FDS = 16;
const control_capacity = std.Io.net.cmsg.space(MAX_FDS * @sizeOf(i32)) * 2;

pub const Call = struct {
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    body_signature: []const u8 = "",
    body: []const codec.Value = &.{},
};

const Pending = struct {
    bytes: []u8,
    fds: []u32,
};

pub const Connection = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    stream: std.Io.net.Stream,
    serial: u32 = 1,
    unique_name: []const u8 = "",
    last_error: []const u8 = "",
    cancelled: std.atomic.Value(bool) = .init(false),

    read_buf: [MAX_MESSAGE_SIZE]u8 = undefined,
    read_start: usize = 0,
    read_end: usize = 0,
    control_buf: [control_capacity]u8 align(std.Io.net.cmsg_align) = undefined,
    fds: [MAX_FDS]u32 = undefined,
    fd_len: usize = 0,
    write_buf: [MAX_MESSAGE_SIZE]u8 = undefined,
    pending: std.ArrayList(Pending) = .empty,
    /// Pending messages decoded by `nextMessage` stay alive until shutdown.
    held: std.ArrayList(Pending) = .empty,
    /// Decoded messages use a scratch arena that resets before the next read.
    decode_arena: std.heap.ArenaAllocator,

    /// Connect to the address in `DBUS_SESSION_BUS_ADDRESS`. The address is
    /// passed in so callers can supply the graphical session's environment
    /// even when zync was started from a tty.
    pub fn connect(allocator: std.mem.Allocator, io: std.Io, address: ?[]const u8) !Connection {
        const raw = address orelse return error.MissingBusAddress;
        const path = parseUnixPath(raw) orelse return error.UnsupportedBusAddress;
        var unix_address = try std.Io.net.UnixAddress.init(path);
        const stream = try std.Io.net.UnixAddress.connect(&unix_address, io);
        var self = Connection{
            .allocator = allocator,
            .io = io,
            .stream = stream,
            .decode_arena = std.heap.ArenaAllocator.init(allocator),
        };
        errdefer self.deinit();
        try self.authenticate();
        try self.hello();
        return self;
    }

    /// Wake a thread blocked in a D-Bus read. The caller must join that thread
    /// before calling `deinit`; this only shuts down the socket, not the state.
    pub fn cancel(self: *Connection) void {
        if (self.cancelled.swap(true, .acq_rel)) {
            return;
        }
        self.stream.shutdown(self.io, .both) catch |err| {
            std.debug.print("zync: D-Bus wait cancel failed: {s}\n", .{@errorName(err)});
        };
    }

    pub fn isCancelled(self: *const Connection) bool {
        return self.cancelled.load(.acquire);
    }

    fn checkCancelled(self: *const Connection) !void {
        if (self.isCancelled()) {
            return error.Cancelled;
        }
    }

    pub fn deinit(self: *Connection) void {
        for (self.pending.items) |item| {
            self.allocator.free(item.bytes);
            self.allocator.free(item.fds);
        }
        self.pending.deinit(self.allocator);
        for (self.held.items) |item| {
            self.allocator.free(item.bytes);
            self.allocator.free(item.fds);
        }
        self.held.deinit(self.allocator);
        if (self.unique_name.len > 0) {
            self.allocator.free(self.unique_name);
        }
        if (self.last_error.len > 0) {
            self.allocator.free(self.last_error);
        }
        self.decode_arena.deinit();
        self.stream.close(self.io);
    }

    fn parseUnixPath(address: []const u8) ?[]const u8 {
        const prefix = "unix:";
        if (!std.mem.startsWith(u8, address, prefix)) {
            return null;
        }
        var parts = std.mem.splitScalar(u8, address[prefix.len..], ',');
        while (parts.next()) |part| {
            if (!std.mem.startsWith(u8, part, "path=")) {
                continue;
            }
            const path = part["path=".len..];
            if (path.len > 0) {
                return path;
            }
        }
        return null;
    }

    fn authenticate(self: *Connection) !void {
        // The EXTERNAL argument is the hex encoding of the *decimal string*
        // of the uid, and the handshake starts with a NUL byte so the bus can
        // advance past unsupported auth mechanisms. Both are required by the
        // D-Bus spec and by dbus-daemon.
        var decimal: [16]u8 = undefined;
        const uid_text = try std.fmt.bufPrint(&decimal, "{d}", .{std.os.linux.getuid()});
        var hex: [32]u8 = undefined;
        const charset = "0123456789abcdef";
        for (uid_text, 0..) |byte, i| {
            hex[i * 2] = charset[byte >> 4];
            hex[i * 2 + 1] = charset[byte & 15];
        }
        var command: [64]u8 = undefined;
        const auth = try std.fmt.bufPrint(
            &command,
            "\x00AUTH EXTERNAL {s}\r\n",
            .{hex[0 .. uid_text.len * 2]},
        );
        try self.writeRaw(auth);

        var line_buf: [256]u8 = undefined;
        const reply = try self.readLine(&line_buf);
        if (!std.mem.startsWith(u8, reply, "OK")) {
            return error.AuthenticationFailed;
        }
        try self.writeRaw("NEGOTIATE_UNIX_FD\r\n");
        const negotiated = try self.readLine(&line_buf);
        if (!std.mem.eql(u8, negotiated, "AGREE_UNIX_FD")) {
            return error.AuthenticationFailed;
        }
        try self.writeRaw("BEGIN\r\n");
    }

    fn hello(self: *Connection) !void {
        const reply = try self.call(.{
            .destination = "org.freedesktop.DBus",
            .path = "/org/freedesktop/DBus",
            .interface = "org.freedesktop.DBus",
            .member = "Hello",
        });
        if (reply.body.len != 1 or reply.body[0] != .string) {
            return error.DbusError;
        }
        self.unique_name = try self.allocator.dupe(u8, reply.body[0].string);
    }

    /// Request a well-known name on the bus. Returns the org.freedesktop.DBus
    /// RequestName result code (1 = primary owner, 4 = already owner).
    pub fn requestName(self: *Connection, name: []const u8, flags: u32) !u32 {
        const reply = try self.call(.{
            .destination = "org.freedesktop.DBus",
            .path = "/org/freedesktop/DBus",
            .interface = "org.freedesktop.DBus",
            .member = "RequestName",
            .body_signature = "su",
            .body = &.{ .{ .string = name }, .{ .uint32 = flags } },
        });
        if (reply.body.len != 1 or reply.body[0] != .uint32) {
            return error.DbusError;
        }
        return reply.body[0].uint32;
    }

    /// Read the next message for a service connection, draining messages that
    /// arrived while a method call was outstanding. Decoded messages stay
    /// valid until the connection closes.
    pub fn nextMessage(self: *Connection) !codec.Message {
        try self.checkCancelled();
        if (self.pending.items.len > 0) {
            const item = self.pending.orderedRemove(0);
            try self.held.append(self.allocator, item);
            _ = self.decode_arena.reset(.retain_capacity);
            return codec.decodeMessage(self.decode_arena.allocator(), item.bytes, item.fds);
        }
        return self.readMessage();
    }

    fn replyFields(
        request: codec.Message,
        buffer: *[3]codec.HeaderField,
    ) []const codec.HeaderField {
        var count: usize = 0;
        buffer[count] = .{
            .code = .reply_serial,
            .signature = "u",
            .value = .{ .uint32 = request.serial },
        };
        count += 1;
        if (request.field(.sender)) |sender_value| {
            if (sender_value == .string) {
                buffer[count] = .{
                    .code = .destination,
                    .signature = "s",
                    .value = .{ .string = sender_value.string },
                };
                count += 1;
            }
        }
        return buffer[0..count];
    }

    pub fn sendReply(
        self: *Connection,
        request: codec.Message,
        body_signature: []const u8,
        body: []const codec.Value,
    ) !void {
        self.serial += 1;
        var fields_buffer: [3]codec.HeaderField = undefined;
        try self.send(.{
            .type = .method_return,
            .serial = self.serial,
            .fields = replyFields(request, &fields_buffer),
            .body_signature = body_signature,
            .body = body,
        });
    }

    pub fn sendErrorReply(
        self: *Connection,
        request: codec.Message,
        error_name: []const u8,
        detail: []const u8,
    ) !void {
        self.serial += 1;
        var fields_buffer: [3]codec.HeaderField = undefined;
        const fields_len = replyFields(request, &fields_buffer).len;
        fields_buffer[fields_len] = .{
            .code = .error_name,
            .signature = "s",
            .value = .{ .string = error_name },
        };
        try self.send(.{
            .type = .error_reply,
            .serial = self.serial,
            .fields = fields_buffer[0 .. fields_len + 1],
            .body_signature = "s",
            .body = &.{.{ .string = detail }},
        });
    }

    pub fn addMatch(self: *Connection, rule: []const u8) !void {
        _ = try self.call(.{
            .destination = "org.freedesktop.DBus",
            .path = "/org/freedesktop/DBus",
            .interface = "org.freedesktop.DBus",
            .member = "AddMatch",
            .body_signature = "s",
            .body = &.{.{ .string = rule }},
        });
    }

    /// Send a method call that expects no reply. Input events use this so a
    /// slow or absent reply never stalls the browser connection thread.
    pub fn notify(self: *Connection, options: Call) !void {
        self.serial += 1;
        try self.send(.{
            .type = .method_call,
            .flags = 8, // NO_REPLY_EXPECTED
            .serial = self.serial,
            .fields = &.{
                .{ .code = .path, .signature = "o", .value = .{ .object_path = options.path } },
                .{
                    .code = .interface,
                    .signature = "s",
                    .value = .{ .string = options.interface },
                },
                .{ .code = .member, .signature = "s", .value = .{ .string = options.member } },
                .{
                    .code = .destination,
                    .signature = "s",
                    .value = .{ .string = options.destination },
                },
            },
            .body_signature = options.body_signature,
            .body = options.body,
        });
    }

    pub fn call(self: *Connection, options: Call) !codec.Message {
        try self.checkCancelled();
        self.serial += 1;
        const serial = self.serial;
        self.send(.{
            .type = .method_call,
            .serial = serial,
            // libdbus and dbus-daemon expect the canonical field order.
            .fields = &.{
                .{ .code = .path, .signature = "o", .value = .{ .object_path = options.path } },
                .{
                    .code = .interface,
                    .signature = "s",
                    .value = .{ .string = options.interface },
                },
                .{ .code = .member, .signature = "s", .value = .{ .string = options.member } },
                .{
                    .code = .destination,
                    .signature = "s",
                    .value = .{ .string = options.destination },
                },
            },
            .body_signature = options.body_signature,
            .body = options.body,
        }) catch |err| {
            if (self.isCancelled()) {
                return error.Cancelled;
            }
            return err;
        };

        while (true) {
            try self.checkCancelled();
            const message = self.readMessage() catch |err| {
                if (self.isCancelled()) {
                    return error.Cancelled;
                }
                return err;
            };
            const reply_serial = if (message.field(.reply_serial)) |value| value.uint32 else 0;
            if (reply_serial != serial) {
                try self.queue(message);
                continue;
            }
            if (message.type == .method_return) {
                return message;
            }
            if (message.type == .error_reply) {
                const text = errorText(message);
                if (self.last_error.len > 0) {
                    self.allocator.free(self.last_error);
                    self.last_error = "";
                }
                self.last_error = try self.allocator.dupe(u8, text);
                return error.DbusError;
            }
            return error.NoReply;
        }
    }

    fn errorText(message: codec.Message) []const u8 {
        if (message.field(.error_name)) |value| {
            return value.string;
        }
        if (message.body.len > 0 and message.body[0] == .string) {
            return message.body[0].string;
        }
        return "unknown D-Bus error";
    }

    /// Return the next signal matching all three names. Signals for other
    /// interfaces or paths are kept for a later call to this function.
    pub fn waitForSignal(
        self: *Connection,
        interface: []const u8,
        member: []const u8,
        path: []const u8,
    ) !codec.Message {
        while (true) {
            try self.checkCancelled();
            for (self.pending.items, 0..) |item, index| {
                _ = self.decode_arena.reset(.retain_capacity);
                const candidate = try codec.decodeMessage(self.decode_arena.allocator(), item.bytes, item.fds);
                if (matches(candidate, interface, member, path)) {
                    self.allocator.free(item.bytes);
                    self.allocator.free(item.fds);
                    _ = self.pending.orderedRemove(index);
                    return candidate;
                }
            }
            const message = self.readMessage() catch |err| {
                if (self.isCancelled()) {
                    return error.Cancelled;
                }
                return err;
            };
            if (matches(message, interface, member, path)) {
                return message;
            }
            try self.queue(message);
        }
    }

    fn matches(
        message: codec.Message,
        interface: []const u8,
        member: []const u8,
        path: []const u8,
    ) bool {
        if (message.type != .signal) {
            return false;
        }
        const actual_interface = if (message.field(.interface)) |value| value.string else "";
        const actual_member = if (message.field(.member)) |value| value.string else "";
        const actual_path = if (message.field(.path)) |value| value.object_path else "";
        return std.mem.eql(u8, actual_interface, interface) and
            std.mem.eql(u8, actual_member, member) and
            std.mem.eql(u8, actual_path, path);
    }

    fn queue(self: *Connection, message: codec.Message) !void {
        const bytes = try self.allocator.dupe(u8, message.raw);
        errdefer self.allocator.free(bytes);
        const fds = try self.allocator.dupe(u32, message.fds);
        errdefer self.allocator.free(fds);
        try self.pending.append(self.allocator, .{ .bytes = bytes, .fds = fds });
    }

    fn send(self: *Connection, message: codec.Message) !void {
        const bytes = try codec.encodeMessage(self.allocator, message);
        defer self.allocator.free(bytes);
        var writer = self.stream.writer(self.io, &self.write_buf);
        try writer.interface.writeAll(bytes);
        try writer.interface.flush();
    }

    fn writeRaw(self: *Connection, text: []const u8) !void {
        var writer = self.stream.writer(self.io, &self.write_buf);
        try writer.interface.writeAll(text);
        try writer.interface.flush();
    }

    fn readLine(self: *Connection, buffer: []u8) ![]const u8 {
        var length: usize = 0;
        while (length < buffer.len) : (length += 1) {
            var byte: [1]u8 = undefined;
            var slices = [1][]u8{&byte};
            const result = self.stream.readWithControl(self.io, &slices, &.{}) catch |err| {
                if (self.isCancelled()) {
                    return error.Cancelled;
                }
                return err;
            };
            if (self.isCancelled()) {
                return error.Cancelled;
            }
            const count = result.data_len;
            if (count == 0) {
                return error.AuthenticationFailed;
            }
            if (byte[0] == '\n') {
                if (length > 0 and buffer[length - 1] == '\r') {
                    length -= 1;
                }
                return buffer[0..length];
            }
            buffer[length] = byte[0];
        }
        return error.AuthenticationFailed;
    }

    fn available(self: *const Connection) []const u8 {
        return self.read_buf[self.read_start..self.read_end];
    }

    fn ensure(self: *Connection, length: usize) !void {
        while (self.read_end - self.read_start < length) {
            try self.fill();
        }
    }

    fn fill(self: *Connection) !void {
        try self.checkCancelled();
        if (self.read_start > 0) {
            const remaining = self.read_end - self.read_start;
            std.mem.copyForwards(u8, self.read_buf[0..remaining], self.available());
            self.read_start = 0;
            self.read_end = remaining;
        }
        if (self.read_end == self.read_buf.len) {
            return error.MessageTooLarge;
        }
        var data = [1][]u8{self.read_buf[self.read_end..]};
        const result = self.stream.readWithControl(self.io, &data, &self.control_buf) catch |err| {
            if (self.isCancelled()) {
                return error.Cancelled;
            }
            return err;
        };
        if (self.isCancelled()) {
            return error.Cancelled;
        }
        if (result.data_len == 0) {
            return error.ConnectionClosed;
        }
        self.read_end += result.data_len;
        if (result.control_truncated) {
            return error.ControlTruncated;
        }
        try self.collectFds(self.control_buf[0..result.control_len]);
    }

    fn collectFds(self: *Connection, control: []align(std.Io.net.cmsg_align) u8) !void {
        var iterator = std.Io.net.cmsg.Iterator{ .control = control };
        while (iterator.next()) |message| {
            if (message.header.level != std.posix.SOL.SOCKET or
                message.header.type != std.posix.SCM.RIGHTS)
            {
                continue;
            }
            const data = message.data;
            var pos: usize = 0;
            while (pos + @sizeOf(i32) <= data.len) : (pos += @sizeOf(i32)) {
                if (self.fd_len >= self.fds.len) {
                    return error.ControlTruncated;
                }
                const fd = std.mem.readInt(i32, data[pos..][0..@sizeOf(i32)], .native);
                self.fds[self.fd_len] = @bitCast(fd);
                self.fd_len += 1;
            }
        }
    }

    fn readMessage(self: *Connection) !codec.Message {
        try self.checkCancelled();
        try self.ensure(16);
        // libdbus pads replies to an eight-byte boundary; our own requests
        // are not padded. Skip any trailing zero bytes before the next header.
        while (self.available()[0] != 'l') {
            self.read_start += 1;
            try self.ensure(16);
        }
        const header = self.available();
        if (header[0] != 'l') {
            return error.InvalidMessage;
        }
        const fields_len = std.mem.readInt(u32, header[12..16], .little);
        const fields_end = 16 + fields_len;
        if (fields_end > MAX_MESSAGE_SIZE) {
            return error.MessageTooLarge;
        }
        try self.ensure(fields_end);

        // Decode the header once to learn the body alignment, then wait for
        // the whole message before handing any slice to the caller.
        var header_arena = std.heap.ArenaAllocator.init(self.allocator);
        defer header_arena.deinit();
        var reader = codec.Reader{
            .bytes = self.available()[0..fields_end],
            .pos = 16,
            .allocator = header_arena.allocator(),
        };
        try reader.pad(8);
        var body_signature: []const u8 = "";
        while (reader.pos < fields_end) {
            try reader.pad(8);
            _ = try reader.readByte();
            const variant = try reader.readVariant(0);
            if (variant.variant.signature.len == 1 and variant.variant.signature[0] == 'g') {
                body_signature = variant.variant.value.signature;
            }
        }
        const body_start = std.mem.alignForward(
            usize,
            fields_end,
            codec.bodyAlignment(body_signature),
        );
        const body_len = std.mem.readInt(u32, header[4..8], .little);
        const total = body_start + body_len;
        if (total > MAX_MESSAGE_SIZE) {
            return error.MessageTooLarge;
        }
        try self.ensure(total);

        const bytes = self.read_buf[self.read_start .. self.read_start + total];
        _ = self.decode_arena.reset(.retain_capacity);
        const message = try codec.decodeMessage(
            self.decode_arena.allocator(),
            bytes,
            self.fds[0..self.fd_len],
        );
        self.read_start += total;
        self.fd_len = 0;
        return message;
    }
};

test "a unix session bus address yields its path" {
    try std.testing.expectEqualStrings(
        "/run/user/1000/bus",
        Connection.parseUnixPath("unix:path=/run/user/1000/bus").?,
    );
    try std.testing.expectEqualStrings(
        "/tmp/dbus-abc",
        Connection.parseUnixPath("unix:path=/tmp/dbus-abc,guid=deadbeef").?,
    );
    try std.testing.expectEqual(null, Connection.parseUnixPath("tcp:host=localhost,port=1234"));
}

test "cancel wakes a blocked D-Bus read" {
    const io = std.testing.io;
    const bind_address = try std.Io.net.IpAddress.resolve(io, "127.0.0.1", 0);
    var listener = try bind_address.listen(io, .{});
    defer listener.deinit(io);
    const target = try std.Io.net.IpAddress.resolve(
        io,
        "127.0.0.1",
        listener.socket.address.getPort(),
    );
    const peer = try target.connect(io, .{ .mode = .stream });
    defer peer.close(io);
    const server = try listener.accept(io);
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var connection = Connection{
        .allocator = arena.allocator(),
        .io = io,
        .stream = server,
        .decode_arena = std.heap.ArenaAllocator.init(arena.allocator()),
    };
    defer connection.deinit();

    const Waiter = struct {
        connection: *Connection,
        err: ?anyerror = null,

        fn run(self: *@This()) void {
            _ = self.connection.nextMessage() catch |err| {
                self.err = err;
                return;
            };
        }
    };
    var waiter = Waiter{ .connection = &connection };
    const thread = try std.Thread.spawn(.{}, Waiter.run, .{&waiter});
    connection.cancel();
    thread.join();
    try std.testing.expectEqual(error.Cancelled, waiter.err.?);
}
