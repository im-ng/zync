const std = @import("std");

/// Login sessions and the delay after failed attempts. All mutable state is
/// behind one mutex so the per-connection threads can share the store.
pub const MAX_SESSIONS = 32;
pub const MAX_FAILURES = 256;
pub const IDLE_TIMEOUT_NS: i96 = 30 * std.time.ns_per_s * 60;
pub const TOTAL_TIMEOUT_NS: i96 = 12 * std.time.ns_per_s * 60 * 60;

pub const Error = error{ OutOfMemory, NoRandom, NoSpace, StoreFull };

const Entry = struct {
    token: [43]u8,
    created_ns: i96,
    last_seen_ns: i96,
};

const Failure = struct {
    count: u32,
    first_ns: i96,
};

fn emptyEntries() [MAX_SESSIONS]?Entry {
    var entries: [MAX_SESSIONS]?Entry = undefined;
    for (&entries) |*entry| {
        entry.* = null;
    }
    return entries;
}

pub const Store = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    entries: [MAX_SESSIONS]?Entry = emptyEntries(),
    failures: std.StringHashMapUnmanaged(Failure) = .empty,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) Store {
        return .{ .allocator = allocator, .io = io };
    }

    pub fn deinit(self: *Store) void {
        var it = self.failures.iterator();
        while (it.next()) |item| {
            self.allocator.free(item.key_ptr.*);
        }
        self.failures.deinit(self.allocator);
    }

    /// Create a session with 256 random bits, base64url-encoded. The caller
    /// owns the returned copy of the cookie value.
    pub fn create(self: *Store) Error![]u8 {
        var bytes: [32]u8 = undefined;
        if (std.os.linux.getrandom(&bytes, bytes.len, 0) != bytes.len) {
            return error.NoRandom;
        }
        var encoded: [44]u8 = undefined;
        const token = std.base64.url_safe_no_pad.Encoder.encode(&encoded, &bytes);

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.pruneLocked();

        var index: ?usize = null;
        for (self.entries, 0..) |entry, i| {
            if (entry == null) {
                index = i;
                break;
            }
        }
        const slot = index orelse return error.StoreFull;
        const now = std.Io.Timestamp.now(self.io, .awake).nanoseconds;
        var stored: [43]u8 = undefined;
        @memcpy(&stored, token);
        self.entries[slot] = .{
            .token = stored,
            .created_ns = now,
            .last_seen_ns = now,
        };
        return self.allocator.dupe(u8, token);
    }

    /// End the session with this cookie, if it exists.
    pub fn remove(self: *Store, cookie: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        for (&self.entries) |*slot| {
            if (slot.*) |*entry| {
                if (std.mem.eql(u8, &entry.token, cookie)) {
                    slot.* = null;
                    return;
                }
            }
        }
    }

    /// Return true when the cookie names a live session, and refresh its idle
    /// timer. Expired sessions are removed on access.
    pub fn touch(self: *Store, cookie: []const u8) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const now = std.Io.Timestamp.now(self.io, .awake).nanoseconds;
        self.pruneLockedAt(now);
        for (&self.entries) |*slot| {
            if (slot.*) |*entry| {
                if (std.mem.eql(u8, &entry.token, cookie)) {
                    entry.last_seen_ns = now;
                    return true;
                }
            }
        }
        return false;
    }

    /// The wait before the next attempt from this address. One failed
    /// attempt waits one second; each further failure doubles up to a minute.
    pub fn delay(self: *Store, address: []const u8) std.Io.Duration {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const failure = self.failures.get(address) orelse return std.Io.Duration.fromSeconds(1);
        const shift: u6 = @intCast(@min(failure.count - 1, 6));
        const seconds: i64 = @min(@as(i64, 1) << shift, 60);
        return std.Io.Duration.fromSeconds(seconds);
    }

    pub fn recordFailure(self: *Store, address: []const u8) Error!void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const now = std.Io.Timestamp.now(self.io, .awake).nanoseconds;
        if (self.failures.getPtr(address)) |value| {
            value.count += 1;
            value.first_ns = now;
            return;
        }
        if (self.failures.count() >= MAX_FAILURES) {
            return error.NoSpace;
        }
        const key = try self.allocator.dupe(u8, address);
        errdefer self.allocator.free(key);
        try self.failures.put(self.allocator, key, .{ .count = 1, .first_ns = now });
    }

    pub fn clearFailures(self: *Store, address: []const u8) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.failures.fetchRemove(address)) |item| {
            self.allocator.free(item.key);
        }
    }

    fn pruneLocked(self: *Store) void {
        const now = std.Io.Timestamp.now(self.io, .awake).nanoseconds;
        self.pruneLockedAt(now);
    }

    fn pruneLockedAt(self: *Store, now: i96) void {
        for (&self.entries) |*slot| {
            if (slot.*) |entry| {
                const idle = now - entry.last_seen_ns > IDLE_TIMEOUT_NS;
                const total = now - entry.created_ns > TOTAL_TIMEOUT_NS;
                if (idle or total) {
                    slot.* = null;
                }
            }
        }
        // A single failure counter older than a minute is no longer relevant.
        var it = self.failures.iterator();
        while (it.next()) |item| {
            if (now - item.value_ptr.first_ns > 60 * std.time.ns_per_s) {
                const key = item.key_ptr.*;
                _ = self.failures.remove(key);
                self.allocator.free(key);
            }
        }
    }
};

/// Extract the zync session value from a Cookie header.
pub fn cookieValue(header: []const u8) ?[]const u8 {
    var parts = std.mem.splitScalar(u8, header, ';');
    while (parts.next()) |part| {
        const trimmed = std.mem.trim(u8, part, " \t");
        if (std.mem.startsWith(u8, trimmed, "zync_session=")) {
            return trimmed["zync_session=".len..];
        }
    }
    return null;
}

/// The Set-Cookie value sent after a successful login.
pub fn cookieHeader(token: []const u8, buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(
        buffer,
        "zync_session={s}; Path=/; Max-Age=1800; HttpOnly; Secure; SameSite=Strict",
        .{token},
    );
}

/// The Set-Cookie value sent by logout to remove the browser cookie.
pub const clearCookieHeader = "zync_session=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Strict";

test "cookie generation uses 256 random bits in base64url" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    // A fixed Io is not needed for the token itself; create exercises it, so
    // use the test runner's Io through a small store with a dummy clock.
    const io = std.testing.io;
    var store = Store.init(arena.allocator(), io);
    defer store.deinit();
    const token = try store.create();
    try std.testing.expectEqual(43, token.len);
    const bytes = try arena.allocator().alloc(u8, 32);
    try std.base64.url_safe_no_pad.Decoder.decode(bytes, token);
}

test "cookie parsing finds the session among other cookies" {
    const value = cookieValue("theme=dark; zync_session=abc123; other=1").?;
    try std.testing.expectEqualStrings("abc123", value);
    try std.testing.expectEqual(null, cookieValue("theme=dark"));
}

test "failed attempts wait longer" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var store = Store.init(arena.allocator(), std.testing.io);
    defer store.deinit();
    try std.testing.expectEqual(std.Io.Duration.fromSeconds(1), store.delay("127.0.0.1"));
    try store.recordFailure("127.0.0.1");
    try std.testing.expectEqual(std.Io.Duration.fromSeconds(1), store.delay("127.0.0.1"));
    for (0..4) |_| {
        try store.recordFailure("127.0.0.1");
    }
    try std.testing.expectEqual(std.Io.Duration.fromSeconds(16), store.delay("127.0.0.1"));
    for (0..10) |_| {
        try store.recordFailure("127.0.0.1");
    }
    try std.testing.expectEqual(std.Io.Duration.fromSeconds(60), store.delay("127.0.0.1"));
}

test "sessions expire after the idle timeout" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var store = Store.init(arena.allocator(), std.testing.io);
    defer store.deinit();
    const token = try store.create();
    try std.testing.expect(store.touch(token));
    // Move the stored timestamps back past the idle limit without sleeping.
    for (&store.entries) |*slot| {
        if (slot.*) |*entry| {
            entry.last_seen_ns -= IDLE_TIMEOUT_NS + std.time.ns_per_s;
        }
    }
    try std.testing.expect(!store.touch(token));
}
