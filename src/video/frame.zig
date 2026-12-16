const std = @import("std");

/// The newest captured frame, held in a fixed three-buffer ring. The capture
/// thread writes into a free buffer while the encoder reads the newest one;
/// no per-frame copy is needed on either side, and the buffers are allocated
/// once for the stream size.
pub const Slot = struct {
    pub const buffer_count = 3;

    const Buffers = [buffer_count][]u8;

    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    buffers: Buffers = @splat(&.{}),
    width: u32 = 0,
    height: u32 = 0,
    stride: u32 = 0,
    format: u32 = 0,
    pts_ns: i64 = 0,
    sequence: u64 = 0,
    latest_index: usize = 0,
    reading: ?usize = null,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) Slot {
        return .{ .allocator = allocator, .io = io };
    }

    pub fn deinit(self: *Slot) void {
        for (&self.buffers) |*buffer| {
            if (buffer.len > 0) {
                self.allocator.free(buffer.*);
                buffer.* = &.{};
            }
        }
    }

    fn freeBufferLocked(self: *Slot) usize {
        for (0..buffer_count) |index| {
            if (index == self.latest_index) continue;
            if (self.reading != null and index == self.reading.?) continue;
            return index;
        }
        return if (self.latest_index == 0) 1 else 0;
    }

    pub fn publish(
        self: *Slot,
        pixels: []const u8,
        stride: u32,
        width: u32,
        height: u32,
        format: u32,
        pts_ns: i64,
    ) !void {
        const needed = @as(usize, stride) * height;
        self.mutex.lockUncancelable(self.io);
        if (self.buffers[0].len < needed) {
            for (&self.buffers) |*buffer| {
                if (buffer.len > 0) {
                    self.allocator.free(buffer.*);
                    buffer.* = &.{};
                }
            }
            for (&self.buffers) |*buffer| {
                buffer.* = self.allocator.alloc(u8, needed) catch {
                    self.mutex.unlock(self.io);
                    return error.OutOfMemory;
                };
            }
        }
        const index = self.freeBufferLocked();
        self.mutex.unlock(self.io);

        @memcpy(self.buffers[index][0..needed], pixels[0..needed]);

        self.mutex.lockUncancelable(self.io);
        self.stride = stride;
        self.width = width;
        self.height = height;
        self.format = format;
        self.pts_ns = pts_ns;
        self.latest_index = index;
        self.sequence += 1;
        self.changed.broadcast(self.io);
        self.mutex.unlock(self.io);
    }

    pub fn waitForFrame(self: *Slot, seen: u64, timeout: std.Io.Timeout) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.sequence == seen) {
            self.changed.waitTimeout(self.io, &self.mutex, timeout) catch |err| switch (err) {
                error.Timeout => return,
                error.Canceled => return,
            };
        }
    }

    pub const Frame = struct {
        pixels: []const u8,
        width: u32,
        height: u32,
        stride: u32,
        format: u32,
        pts_ns: i64,
    };

    /// Take a read reference to the newest frame. The caller must call
    /// `release` after reading it; the buffer will not be reused until then.
    pub fn acquire(self: *Slot, seen: *u64) ?Frame {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.sequence == 0 or self.sequence == seen.*) {
            return null;
        }
        const index = self.latest_index;
        self.reading = index;
        seen.* = self.sequence;
        const length = @as(usize, self.stride) * self.height;
        return .{
            .pixels = self.buffers[index][0..length],
            .width = self.width,
            .height = self.height,
            .stride = self.stride,
            .format = self.format,
            .pts_ns = self.pts_ns,
        };
    }

    pub fn release(self: *Slot) void {
        self.mutex.lockUncancelable(self.io);
        self.reading = null;
        self.mutex.unlock(self.io);
    }

    pub const Snapshot = struct { width: u32, height: u32, stride: u32 };

    /// Copy the newest frame together with the dimensions that describe it,
    /// under one lock. Reading them separately races with `publish`.
    pub fn latestSnapshot(self: *Slot, out: []u8, seen: *u64) ?Snapshot {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.sequence == 0 or self.sequence == seen.*) {
            return null;
        }
        const needed = @as(usize, self.stride) * self.height;
        if (needed > out.len or self.buffers[self.latest_index].len < needed) {
            return null;
        }
        @memcpy(out[0..needed], self.buffers[self.latest_index][0..needed]);
        seen.* = self.sequence;
        return .{ .width = self.width, .height = self.height, .stride = self.stride };
    }
};

/// Everything a browser sender needs once the H.264 encoder is live. It is
/// published after the portal session starts, so connections accepted earlier
/// can switch from the test picture to the real stream.
pub const Live = struct {
    encoded: *EncodedSlot,
    description: []const u8,
    width: u32,
    height: u32,
    fps: u32,
    frame_capacity: usize,
    tiles: bool = false,
    /// Set by a viewer that needs an IDR (start of stream); the encoder turns
    /// the next frame into a keyframe so the P-frame chain is decodable.
    force_keyframe: *std.atomic.Value(bool),
};

/// Pointer to the current `Live` config, set once when capture starts.
pub const LiveRegistry = struct {
    handle: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),

    pub fn set(self: *LiveRegistry, live: ?*const Live) void {
        self.handle.store(if (live) |value| @intFromPtr(value) else 0, .release);
    }

    pub fn get(self: *LiveRegistry) ?*const Live {
        const value = self.handle.load(.acquire);
        if (value == 0) {
            return null;
        }
        return @ptrFromInt(value);
    }
};

/// A short queue of encoded H.264 frames. A single-frame slot made the sender
/// skip P-frames whenever its thread was delayed; the next delta then
/// referenced a missing picture and the stream had to restart with an IDR.
/// Keeping a few frames in order absorbs scheduling jitter, and only a sender
/// that falls far behind gets a gap and a fresh IDR.
///
/// The frame buffers are allocated once up front. Publishing copies into the
/// next ring slot and never touches the heap, so streaming does not churn the
/// allocator while the picture is moving.
pub const EncodedSlot = struct {
    /// Four slots still absorb scheduler jitter at 60 fps (about 67 ms) and
    /// keep the fixed ring half the size of the earlier eight-slot ring.
    pub const capacity = 4;

    const Entry = struct {
        length: usize = 0,
        keyframe: bool = false,
        sequence: u64 = 0,
    };

    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    entries: [capacity]Entry = @splat(.{}),
    buffer: []u8,
    frame_capacity: usize,
    /// Sequence number assigned to the next published frame. Starts at one so
    /// zero can mean "no frame yet".
    next_sequence: u64 = 1,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, max_bitrate_kbps: u32) !EncodedSlot {
        const one_second: usize = @as(usize, max_bitrate_kbps) * 128;
        const minimum: usize = 2 * 1024 * 1024;
        const maximum: usize = 8 * 1024 * 1024;
        const frame_capacity: usize = if (one_second < minimum)
            minimum
        else if (one_second > maximum)
            maximum
        else
            one_second;
        const total: usize = frame_capacity * capacity;
        const buffer = try allocator.alloc(u8, total);
        return .{
            .allocator = allocator,
            .io = io,
            .buffer = buffer,
            .frame_capacity = frame_capacity,
        };
    }

    pub fn deinit(self: *EncodedSlot) void {
        if (self.buffer.len > 0) {
            self.allocator.free(self.buffer);
            self.buffer = &.{};
        }
    }

    pub const PublishError = error{FrameTooLarge};

    pub fn publish(self: *EncodedSlot, bytes: []const u8, keyframe: bool) PublishError!void {
        if (bytes.len > self.frame_capacity) {
            return error.FrameTooLarge;
        }
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const sequence = self.next_sequence;
        const index: usize = @intCast((sequence - 1) % capacity);
        const target = self.buffer[index * self.frame_capacity ..][0..bytes.len];
        @memcpy(target, bytes);
        self.entries[index] = .{
            .length = bytes.len,
            .keyframe = keyframe,
            .sequence = sequence,
        };
        self.next_sequence += 1;
        self.changed.broadcast(self.io);
    }

    pub fn waitForSequence(self: *EncodedSlot, sequence: u64, timeout: std.Io.Timeout) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.next_sequence <= sequence) {
            self.changed.waitTimeout(self.io, &self.mutex, timeout) catch |err| switch (err) {
                error.Timeout => return,
                error.Canceled => return,
            };
        }
    }

    pub fn latestSequence(self: *EncodedSlot) u64 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.next_sequence - 1;
    }

    pub const Taken = struct {
        length: usize,
        sequence: u64,
        keyframe: bool,
    };

    pub const TakeResult = union(enum) {
        frame: Taken,
        /// The requested frame has not been published yet.
        empty,
        /// The frame is gone because the queue wrapped. Restart on an IDR.
        gap: u64,
        /// The frame exists but does not fit the caller's buffer.
        too_large,
    };

    /// Copy the exact frame at `sequence` into `out`. Consumers advance their
    /// own cursor by one sequence number per frame, so no P-frame is ever
    /// skipped unless the queue wraps.
    pub fn takeAt(self: *EncodedSlot, out: []u8, sequence: u64) TakeResult {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const latest = self.next_sequence - 1;
        if (sequence == 0 or sequence > latest) {
            return .empty;
        }
        const oldest: u64 = if (self.next_sequence > capacity) self.next_sequence - capacity else 1;
        if (sequence < oldest) {
            return .{ .gap = oldest };
        }
        const index: usize = @intCast((sequence - 1) % capacity);
        const entry = &self.entries[index];
        if (entry.sequence != sequence or entry.length > out.len) {
            return if (entry.sequence == sequence) .too_large else .empty;
        }
        const source = self.buffer[index * self.frame_capacity ..][0..entry.length];
        @memcpy(out[0..entry.length], source);
        return .{ .frame = .{
            .length = entry.length,
            .sequence = sequence,
            .keyframe = entry.keyframe,
        } };
    }
};

test "encoded frames stay ordered and expose a gap after wraparound" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var slot = try EncodedSlot.init(allocator, std.testing.io, 500);
    defer slot.deinit();
    var payload = [4]u8{ 1, 2, 3, 4 };
    for (0..EncodedSlot.capacity + 2) |index| {
        payload[0] = @intCast(index + 1);
        try slot.publish(payload[0..], index == 0);
    }
    var out: [4]u8 = undefined;
    switch (slot.takeAt(&out, 1)) {
        .gap => |oldest| try std.testing.expectEqual(@as(u64, 3), oldest),
        else => return error.TestUnexpectedResult,
    }
    switch (slot.takeAt(&out, 3)) {
        .frame => |frame| {
            try std.testing.expectEqual(@as(usize, 4), frame.length);
            try std.testing.expectEqual(@as(u8, 3), out[0]);
        },
        else => return error.TestUnexpectedResult,
    }
    switch (slot.takeAt(&out, 4)) {
        .frame => |frame| {
            try std.testing.expectEqual(@as(u64, 4), frame.sequence);
            try std.testing.expectEqual(@as(u8, 4), out[0]);
        },
        else => return error.TestUnexpectedResult,
    }
}
