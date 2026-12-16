const std = @import("std");

/// A client gets this long to finish the TLS handshake.
pub const handshake_timeout = std.Io.Duration.fromSeconds(10);
/// Established HTTP and WebSocket connections close after this much silence.
/// The browser answers the server's one-second ping, so live WebSockets stay
/// active while dead sockets are eventually collected.
pub const idle_timeout = std.Io.Duration.fromSeconds(30);

pub fn deadlineAfter(io: std.Io, duration: std.Io.Duration) i96 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds + duration.nanoseconds;
}

fn timeoutFromDeadline(deadline_ns: i96) std.Io.Timeout {
    return .{ .deadline = .{
        .raw = .{ .nanoseconds = deadline_ns },
        .clock = .awake,
    } };
}

pub fn durationTimeout(duration: std.Io.Duration) std.Io.Timeout {
    return .{ .duration = .{
        .raw = duration,
        .clock = .awake,
    } };
}

pub fn readWithDeadline(
    io: std.Io,
    stream: std.Io.net.Stream,
    data: [][]u8,
    control: []u8,
    deadline_ns: i96,
) !std.Io.net.Stream.ReadResult {
    if (std.Io.Timestamp.now(io, .awake).nanoseconds >= deadline_ns) {
        return error.Timeout;
    }
    const result = try io.operateTimeout(.{ .net_read = .{
        .socket_handle = stream.socket.handle,
        .data = data,
        .control = control,
    } }, timeoutFromDeadline(deadline_ns));
    return try result.net_read;
}

pub fn writeAllWithDeadline(
    io: std.Io,
    stream: std.Io.net.Stream,
    bytes: []const u8,
    deadline_ns: i96,
) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        if (std.Io.Timestamp.now(io, .awake).nanoseconds >= deadline_ns) {
            return error.Timeout;
        }
        const parts = [1][]const u8{bytes[written..]};
        const result = try io.operateTimeout(.{ .net_write = .{
            .socket_handle = stream.socket.handle,
            .data = &parts,
            .splat = 1,
        } }, timeoutFromDeadline(deadline_ns));
        const count = try result.net_write;
        if (count == 0) {
            return error.ConnectionClosed;
        }
        written += count;
    }
}

pub const Reader = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    interface: std.Io.Reader = undefined,
    timeout: std.Io.Duration,
    err: ?anyerror = null,

    fn streamFn(
        io_reader: *std.Io.Reader,
        io_writer: *std.Io.Writer,
        limit: std.Io.Limit,
    ) std.Io.Reader.StreamError!usize {
        const self: *Reader = @alignCast(@fieldParentPtr("interface", io_reader));
        const destination = limit.slice(try io_writer.writableSliceGreedy(1));
        if (destination.len == 0) {
            return 0;
        }
        var data = [1][]u8{destination};
        const deadline = deadlineAfter(self.io, self.timeout);
        const result = readWithDeadline(self.io, self.stream, &data, &.{}, deadline) catch |err| {
            self.err = err;
            return error.ReadFailed;
        };
        if (result.data_len == 0) {
            return error.EndOfStream;
        }
        io_writer.advance(result.data_len);
        return result.data_len;
    }
};

const reader_vtable = std.Io.Reader.VTable{ .stream = Reader.streamFn };

pub fn reader(
    io: std.Io,
    stream: std.Io.net.Stream,
    buffer: []u8,
    timeout: std.Io.Duration,
) Reader {
    return .{
        .io = io,
        .stream = stream,
        .timeout = timeout,
        .interface = .{
            .vtable = &reader_vtable,
            .buffer = buffer,
            .seek = 0,
            .end = 0,
        },
    };
}

pub const Writer = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    interface: std.Io.Writer = undefined,
    timeout: std.Io.Duration,
    err: ?anyerror = null,

    fn drain(
        io_writer: *std.Io.Writer,
        data: []const []const u8,
        splat: usize,
    ) std.Io.Writer.Error!usize {
        const self: *Writer = @alignCast(@fieldParentPtr("interface", io_writer));
        var total: usize = 0;
        if (io_writer.end > 0) {
            const deadline = deadlineAfter(self.io, self.timeout);
            writeAllWithDeadline(
                self.io,
                self.stream,
                io_writer.buffer[0..io_writer.end],
                deadline,
            ) catch |err| {
                self.err = err;
                return error.WriteFailed;
            };
            total += io_writer.end;
        }
        if (data.len == 0) {
            return io_writer.consume(total);
        }
        for (data[0 .. data.len - 1]) |bytes| {
            const deadline = deadlineAfter(self.io, self.timeout);
            writeAllWithDeadline(self.io, self.stream, bytes, deadline) catch |err| {
                self.err = err;
                return error.WriteFailed;
            };
            total += bytes.len;
        }
        const last = data[data.len - 1];
        for (0..splat) |_| {
            const deadline = deadlineAfter(self.io, self.timeout);
            writeAllWithDeadline(self.io, self.stream, last, deadline) catch |err| {
                self.err = err;
                return error.WriteFailed;
            };
            total += last.len;
        }
        return io_writer.consume(total);
    }
};

const writer_vtable = std.Io.Writer.VTable{ .drain = Writer.drain };

pub fn writer(
    io: std.Io,
    stream: std.Io.net.Stream,
    buffer: []u8,
    timeout: std.Io.Duration,
) Writer {
    return .{
        .io = io,
        .stream = stream,
        .timeout = timeout,
        .interface = .{
            .vtable = &writer_vtable,
            .buffer = buffer,
            .end = 0,
        },
    };
}

test "stream deadline reads data and times out on silence" {
    const io = std.testing.io;
    const bind_address = try std.Io.net.IpAddress.resolve(io, "127.0.0.1", 0);
    var listener = try bind_address.listen(io, .{});
    defer listener.deinit(io);
    const target = try std.Io.net.IpAddress.resolve(
        io,
        "127.0.0.1",
        listener.socket.address.getPort(),
    );
    const sender = try target.connect(io, .{ .mode = .stream });
    defer sender.close(io);
    const receiver = try listener.accept(io);
    defer receiver.close(io);

    const long_deadline = deadlineAfter(io, std.Io.Duration.fromSeconds(1));
    try writeAllWithDeadline(io, sender, "hello", long_deadline);
    var buffer: [8]u8 = undefined;
    var slices = [1][]u8{buffer[0..]};
    const read_result = try readWithDeadline(io, receiver, &slices, &.{}, long_deadline);
    try std.testing.expectEqualStrings("hello", buffer[0..read_result.data_len]);

    const short_deadline = deadlineAfter(io, std.Io.Duration.fromMilliseconds(10));
    try std.testing.expectError(
        error.Timeout,
        readWithDeadline(io, receiver, &slices, &.{}, short_deadline),
    );
}
