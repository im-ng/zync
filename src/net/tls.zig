const std = @import("std");
const timeout = @import("timeout.zig");

/// OpenSSL server TLS. The C API is declared here instead of through
/// translate-c: zync only needs a small, stable subset of it. Each connection
/// gets its own SSL object; the context is shared by the listener.
const SSL_METHOD = opaque {};
pub const SSL_CTX = opaque {};
const SSL = opaque {};
const BIO = opaque {};
const BIO_METHOD = opaque {};
const X509 = opaque {};
const ASN1_TIME = opaque {};

extern fn TLS_server_method() ?*const SSL_METHOD;
extern fn SSL_CTX_new(method: *const SSL_METHOD) ?*SSL_CTX;
extern fn SSL_CTX_free(ctx: *SSL_CTX) void;
extern fn SSL_CTX_use_certificate_file(ctx: *SSL_CTX, file: [*:0]const u8, format: c_int) c_int;
extern fn SSL_CTX_use_PrivateKey_file(ctx: *SSL_CTX, file: [*:0]const u8, format: c_int) c_int;
extern fn SSL_CTX_check_private_key(ctx: *SSL_CTX) c_int;
extern fn SSL_CTX_set_alpn_protos(ctx: *SSL_CTX, protos: [*]const u8, length: c_int) c_int;
extern fn SSL_CTX_get0_certificate(ctx: *const SSL_CTX) ?*X509;
extern fn SSL_new(ctx: *SSL_CTX) ?*SSL;
extern fn SSL_free(ssl: *SSL) void;
extern fn SSL_set_bio(ssl: *SSL, read_bio: *BIO, write_bio: *BIO) void;
extern fn SSL_set_accept_state(ssl: *SSL) void;
extern fn SSL_do_handshake(ssl: *SSL) c_int;
extern fn SSL_read(ssl: *SSL, buffer: [*]u8, count: c_int) c_int;
extern fn SSL_write(ssl: *SSL, buffer: [*]const u8, count: c_int) c_int;
extern fn SSL_get_error(ssl: *SSL, result: c_int) c_int;

extern fn BIO_s_mem() *const BIO_METHOD;
extern fn BIO_new(method: *const BIO_METHOD) ?*BIO;
extern fn BIO_free(bio: *BIO) void;
extern fn BIO_read(bio: *BIO, buffer: [*]u8, count: c_int) c_int;
extern fn BIO_write(bio: *BIO, buffer: [*]const u8, count: c_int) c_int;
extern fn X509_get0_notAfter(cert: *const X509) ?*const ASN1_TIME;
extern fn ASN1_TIME_set(time: ?*ASN1_TIME, when: c_long) ?*ASN1_TIME;
extern fn ASN1_STRING_free(time: *ASN1_TIME) void;
extern fn ASN1_TIME_diff(
    days: *c_int,
    seconds: *c_int,
    from: *const ASN1_TIME,
    to: *const ASN1_TIME,
) c_int;

const file_type_pem: c_int = 1; // SSL_FILETYPE_PEM
const ssl_error_none: c_int = 0;
const ssl_error_want_read: c_int = 2;
const ssl_error_want_write: c_int = 3;
const ssl_error_zero_return: c_int = 6;
const max_chunk = 16 * 1024;

pub const Error = error{
    NoCertificate,
    NoPrivateKey,
    CertificateMismatch,
    HandshakeFailed,
    ConnectionClosed,
    OutOfMemory,
};

/// Load a PEM certificate and key once at startup. A bad or unreadable file
/// must stop zync before it binds the port.
pub fn createContext(
    allocator: std.mem.Allocator,
    io: std.Io,
    cert_path: []const u8,
    key_path: []const u8,
) !*SSL_CTX {
    const cert_z = try allocator.dupeSentinel(u8, cert_path, 0);
    defer allocator.free(cert_z);
    const key_z = try allocator.dupeSentinel(u8, key_path, 0);
    defer allocator.free(key_z);

    const method = TLS_server_method() orelse return error.NoCertificate;
    const context = SSL_CTX_new(method) orelse return error.OutOfMemory;
    errdefer SSL_CTX_free(context);

    if (SSL_CTX_use_certificate_file(context, cert_z, file_type_pem) != 1) {
        return error.NoCertificate;
    }
    if (SSL_CTX_use_PrivateKey_file(context, key_z, file_type_pem) != 1) {
        return error.NoPrivateKey;
    }
    if (SSL_CTX_check_private_key(context) != 1) {
        return error.CertificateMismatch;
    }
    // Browsers expect http/1.1 in ALPN for a WebSocket upgrade over TLS.
    _ = SSL_CTX_set_alpn_protos(context, "\x08http/1.1", 9);
    try checkExpiry(io, context);
    return context;
}

pub fn destroyContext(context: *SSL_CTX) void {
    SSL_CTX_free(context);
}

fn checkExpiry(io: std.Io, context: *SSL_CTX) !void {
    const certificate = SSL_CTX_get0_certificate(context) orelse return error.NoCertificate;
    const not_after = X509_get0_notAfter(certificate) orelse return error.NoCertificate;
    const now_seconds: c_long = @intCast(std.Io.Timestamp.now(io, .real).toSeconds());
    const now = ASN1_TIME_set(null, now_seconds) orelse return error.NoCertificate;
    defer ASN1_STRING_free(now);

    var days: c_int = 0;
    var seconds: c_int = 0;
    if (ASN1_TIME_diff(&days, &seconds, now, not_after) == 0) {
        return error.NoCertificate;
    }
    if (days < 14) {
        std.debug.print("zync: warning: the certificate expires in {d} day(s)\n", .{days});
    }
}

pub const Connection = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    stream: std.Io.net.Stream,
    ssl: *SSL,
    read_bio: *BIO,
    write_bio: *BIO,
    handshake_done: bool = false,
    handshake_deadline_ns: i96 = 0,
    /// OpenSSL SSL objects are not thread-safe. The reader thread calls
    /// SSL_read while the sender thread calls SSL_write, so every SSL or BIO
    /// access, and every socket write, happens under this mutex. Socket reads
    /// stay outside it so a quiet browser cannot stall the frame stream.
    ssl_mutex: std.Io.Mutex = .init,
    /// Staging for ciphertext between the (blocking, unlocked) socket read
    /// and the (locked) copy into the OpenSSL read BIO.
    staging: [max_chunk]u8 = undefined,
    tls_read_buffer: [64 * 1024]u8 = undefined,
    tls_write_buffer: [16 * 1024]u8 = undefined,
    reader: std.Io.Reader = undefined,
    writer: std.Io.Writer = undefined,
    reader_vtable: std.Io.Reader.VTable = undefined,
    writer_vtable: std.Io.Writer.VTable = undefined,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        context: *SSL_CTX,
        stream: std.Io.net.Stream,
    ) !*Connection {
        const connection = try allocator.create(Connection);
        errdefer allocator.destroy(connection);
        const ssl = SSL_new(context) orelse return error.OutOfMemory;
        const read_bio = BIO_new(BIO_s_mem()) orelse {
            SSL_free(ssl);
            return error.OutOfMemory;
        };
        const write_bio = BIO_new(BIO_s_mem()) orelse {
            BIO_free(read_bio);
            SSL_free(ssl);
            return error.OutOfMemory;
        };
        SSL_set_bio(ssl, read_bio, write_bio); // OpenSSL owns both BIOs now.
        SSL_set_accept_state(ssl);

        connection.* = .{
            .allocator = allocator,
            .io = io,
            .stream = stream,
            .ssl = ssl,
            .read_bio = read_bio,
            .write_bio = write_bio,
        };
        connection.handshake_deadline_ns = timeout.deadlineAfter(io, timeout.handshake_timeout);
        connection.reader_vtable = .{ .stream = readerStream };
        connection.writer_vtable = .{
            .drain = writerDrain,
            .sendFile = std.Io.Writer.unimplementedSendFile,
        };
        connection.reader = .{
            .vtable = &connection.reader_vtable,
            .buffer = &connection.tls_read_buffer,
            .seek = 0,
            .end = 0,
        };
        connection.writer = .{
            .vtable = &connection.writer_vtable,
            .buffer = &connection.tls_write_buffer,
            .end = 0,
        };
        return connection;
    }

    pub fn deinit(self: *Connection) void {
        SSL_free(self.ssl); // frees the BIOs too
        self.stream.close(self.io);
        self.allocator.destroy(self);
    }

    /// Send pending ciphertext. The caller must hold `ssl_mutex`, because
    /// OpenSSL writes to the write BIO from inside SSL_read and SSL_write.
    fn pumpLocked(self: *Connection) !void {
        while (true) {
            var buffer: [max_chunk]u8 = undefined;
            const count = BIO_read(self.write_bio, &buffer, @intCast(buffer.len));
            if (count <= 0) {
                return;
            }
            const deadline = if (self.handshake_done)
                timeout.deadlineAfter(self.io, timeout.idle_timeout)
            else
                self.handshake_deadline_ns;
            try timeout.writeAllWithDeadline(
                self.io,
                self.stream,
                buffer[0..@intCast(count)],
                deadline,
            );
        }
    }

    /// Wait for ciphertext from the browser. This blocks on the socket and
    /// therefore runs without the mutex, so the sender thread keeps working.
    fn receiveCiphertext(self: *Connection) !usize {
        var slices = [1][]u8{&self.staging};
        const deadline = if (self.handshake_done)
            timeout.deadlineAfter(self.io, timeout.idle_timeout)
        else
            self.handshake_deadline_ns;
        const result = try timeout.readWithDeadline(
            self.io,
            self.stream,
            &slices,
            &.{},
            deadline,
        );
        return result.data_len;
    }

    /// Hand the staged ciphertext to OpenSSL. The caller must hold the mutex.
    fn feedLocked(self: *Connection, length: usize) !void {
        const written = BIO_write(self.read_bio, &self.staging, @intCast(length));
        if (written != @as(c_int, @intCast(length))) {
            return error.OutOfMemory;
        }
    }

    fn ensureHandshake(self: *Connection) !void {
        if (self.handshake_done) {
            return;
        }
        while (true) {
            self.ssl_mutex.lockUncancelable(self.io);
            const result = SSL_do_handshake(self.ssl);
            // Every handshake step can produce output (ServerHello,
            // ChangeCipherSpec, session tickets); send it before waiting.
            self.pumpLocked() catch |err| {
                self.ssl_mutex.unlock(self.io);
                return err;
            };
            const error_code = SSL_get_error(self.ssl, result);
            self.ssl_mutex.unlock(self.io);
            if (result == 1) {
                self.handshake_done = true;
                return;
            }
            switch (error_code) {
                ssl_error_want_read => {
                    const length = self.receiveCiphertext() catch return error.ConnectionClosed;
                    if (length == 0) {
                        return error.ConnectionClosed;
                    }
                    self.ssl_mutex.lockUncancelable(self.io);
                    defer self.ssl_mutex.unlock(self.io);
                    try self.feedLocked(length);
                },
                ssl_error_want_write => {},
                else => return error.HandshakeFailed,
            }
        }
    }

    fn writePlain(self: *Connection, bytes: []const u8) !void {
        var position: usize = 0;
        while (position < bytes.len) {
            const count = @min(bytes.len - position, max_chunk);
            self.ssl_mutex.lockUncancelable(self.io);
            const result = SSL_write(self.ssl, bytes.ptr + position, @intCast(count));
            self.pumpLocked() catch |err| {
                self.ssl_mutex.unlock(self.io);
                return err;
            };
            const error_code = SSL_get_error(self.ssl, result);
            self.ssl_mutex.unlock(self.io);
            if (result > 0) {
                position += @intCast(result);
                continue;
            }
            switch (error_code) {
                ssl_error_want_write => {},
                ssl_error_want_read => {
                    const length = self.receiveCiphertext() catch return error.ConnectionClosed;
                    if (length == 0) {
                        return error.ConnectionClosed;
                    }
                    self.ssl_mutex.lockUncancelable(self.io);
                    defer self.ssl_mutex.unlock(self.io);
                    try self.feedLocked(length);
                },
                else => return error.HandshakeFailed,
            }
        }
    }

    fn readerStream(
        io_reader: *std.Io.Reader,
        writer: *std.Io.Writer,
        limit: std.Io.Limit,
    ) std.Io.Reader.StreamError!usize {
        const self: *Connection = @alignCast(@fieldParentPtr("reader", io_reader));
        self.ensureHandshake() catch return error.ReadFailed;
        const destination = limit.slice(try writer.writableSliceGreedy(1));
        if (destination.len == 0) {
            return 0;
        }
        while (true) {
            self.ssl_mutex.lockUncancelable(self.io);
            const count = SSL_read(
                self.ssl,
                destination.ptr,
                @intCast(@min(destination.len, max_chunk)),
            );
            // SSL_read itself can produce output, such as a TLS 1.3 KeyUpdate
            // reply, so pump under the same lock.
            self.pumpLocked() catch {
                self.ssl_mutex.unlock(self.io);
                return error.ReadFailed;
            };
            const error_code = SSL_get_error(self.ssl, count);
            self.ssl_mutex.unlock(self.io);
            if (count > 0) {
                writer.advance(@intCast(count));
                return @intCast(count);
            }
            switch (error_code) {
                ssl_error_want_read => {
                    const length = self.receiveCiphertext() catch return error.ReadFailed;
                    if (length == 0) {
                        return error.EndOfStream;
                    }
                    self.ssl_mutex.lockUncancelable(self.io);
                    defer self.ssl_mutex.unlock(self.io);
                    self.feedLocked(length) catch return error.ReadFailed;
                },
                ssl_error_want_write => {},
                ssl_error_zero_return => return error.EndOfStream,
                else => return error.ReadFailed,
            }
        }
    }

    fn writerDrain(
        io_writer: *std.Io.Writer,
        data: []const []const u8,
        splat: usize,
    ) std.Io.Writer.Error!usize {
        const self: *Connection = @alignCast(@fieldParentPtr("writer", io_writer));
        self.ensureHandshake() catch return error.WriteFailed;
        var total: usize = 0;
        if (io_writer.end > 0) {
            self.writePlain(io_writer.buffer[0..io_writer.end]) catch return error.WriteFailed;
            total += io_writer.end;
        }
        if (data.len == 0) {
            return io_writer.consume(total);
        }
        for (data[0 .. data.len - 1]) |bytes| {
            self.writePlain(bytes) catch return error.WriteFailed;
            total += bytes.len;
        }
        const last = data[data.len - 1];
        // The contract is that the last element is written `splat` times in
        // total — `writeVec` passes 1, so the payload must appear exactly
        // once. Writing it `splat + 1` times duplicated every video frame.
        for (0..splat) |_| {
            self.writePlain(last) catch return error.WriteFailed;
            total += last.len;
        }
        return io_writer.consume(total);
    }
};

test "a bad certificate path fails before binding" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = createContext(
        arena.allocator(),
        std.testing.io,
        "/tmp/opencode/does-not-exist.pem",
        "/tmp/opencode/does-not-exist-key.pem",
    );
    try std.testing.expectError(error.NoCertificate, result);
}
