const std = @import("std");
const Event = @import("../input/events.zig").Event;
const macos = @import("macos.zig");
const keymap = @import("keymap.zig");
const timeout = @import("../net/timeout.zig");

/// macOS input sink. Browser threads enqueue into a fixed ring; one worker
/// thread converts events to CGEventPost calls. Motion is coalesced while
/// keyboard and button ordering is preserved.
pub const Injector = struct {
    pub const queue_capacity = 256;

    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    events: [queue_capacity]Event = undefined,
    head: usize = 0,
    count: usize = 0,
    stop: std.atomic.Value(bool) = .init(false),
    modifiers: u32 = 0,

    pub fn init(allocator: std.mem.Allocator, io: std.Io) Injector {
        return .{ .allocator = allocator, .io = io };
    }

    pub fn deinit(self: *Injector) void {
        self.stop.store(true, .release);
        self.changed.broadcast(self.io);
    }

    pub fn enqueue(self: *Injector, event: Event) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.count > 0) {
            switch (event) {
                .move => {
                    const last_index = (self.head + self.count - 1) % queue_capacity;
                    if (self.events[last_index] == .move) {
                        self.events[last_index] = event;
                        return;
                    }
                },
                else => {},
            }
        }
        if (self.count >= queue_capacity) {
            return error.QueueFull;
        }
        const tail = (self.head + self.count) % queue_capacity;
        self.events[tail] = event;
        self.count += 1;
        self.changed.broadcast(self.io);
    }

    fn pop(self: *Injector) ?Event {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.count == 0) {
            return null;
        }
        const event = self.events[self.head];
        self.head = (self.head + 1) % queue_capacity;
        self.count -= 1;
        return event;
    }

    pub fn run(self: *Injector) void {
        while (!self.stop.load(.acquire)) {
            var worked = false;
            while (self.pop()) |event| {
                worked = true;
                self.dispatch(event);
                if (self.stop.load(.acquire)) {
                    break;
                }
            }
            if (!worked) {
                self.waitForWork();
            }
        }
        self.releaseModifiers();
    }

    fn waitForWork(self: *Injector) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.count != 0 or self.stop.load(.acquire)) {
            return;
        }
        const wait = timeout.durationTimeout(std.Io.Duration.fromMilliseconds(50));
        self.changed.waitTimeout(self.io, &self.mutex, wait) catch |err| switch (err) {
            error.Timeout => return,
            error.Canceled => return,
        };
    }

    fn dispatch(self: *Injector, event: Event) void {
        switch (event) {
            .key => |value| {
                if (value.code < 0 or value.code > 0xffff) {
                    return;
                }
                const key_code: u16 = @intCast(value.code);
                if (keymap.modifierMask(key_code)) |bit| {
                    if (value.down) {
                        self.modifiers |= bit;
                    } else {
                        self.modifiers &= ~bit;
                    }
                }
                _ = macos.keyEvent(key_code, value.down, self.modifiers);
            },
            .move => |value| {
                _ = macos.pointerMove(value.x, value.y);
            },
            .button => |value| {
                const button: c_int = switch (value.button) {
                    0 => 0,
                    1 => 1,
                    2 => 2,
                    3 => 3,
                    4 => 4,
                    else => return,
                };
                _ = macos.pointerButton(button, value.down);
            },
            .wheel => |value| {
                const axis: c_int = if (value.axis == 1) 1 else 0;
                _ = macos.pointerScroll(axis, value.steps);
            },
        }
    }

    fn releaseModifiers(self: *Injector) void {
        if (self.modifiers == 0) {
            return;
        }
        const modifier_keys = [_]u16{ 0x38, 0x3C, 0x3B, 0x3E, 0x3A, 0x3D, 0x37, 0x36 };
        for (modifier_keys) |key_code| {
            _ = macos.keyEvent(key_code, false, 0);
        }
        self.modifiers = 0;
    }
};
