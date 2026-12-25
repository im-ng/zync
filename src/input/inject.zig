const std = @import("std");
const dbus = @import("../desktop/dbus.zig");
const Value = @import("../desktop/dbus_codec.zig").Value;
const timeout = @import("../net/timeout.zig");

const desktop_bus = "org.freedesktop.portal.Desktop";
const desktop_path = "/org/freedesktop/portal/desktop";
const remote_interface = "org.freedesktop.portal.RemoteDesktop";

/// The injector only exists once the portal session starts, which happens
/// after the first browser connects. Connections therefore look it up at
/// event time through this registry instead of caching a pointer that may
/// still be null when the socket is accepted.
pub const Registry = struct {
    handle: std.atomic.Value(usize) = std.atomic.Value(usize).init(0),

    pub fn set(self: *Registry, injector: ?*Injector) void {
        self.handle.store(if (injector) |value| @intFromPtr(value) else 0, .release);
    }

    pub fn get(self: *Registry) ?*Injector {
        const value = self.handle.load(.acquire);
        if (value == 0) {
            return null;
        }
        return @ptrFromInt(value);
    }
};

pub const Event = @import("events.zig").Event;

/// Browser MouseEvent.button is 0 left, 1 middle, 2 right, 3 back, 4 forward.
/// Linux RemoteDesktop expects Linux evdev button codes.
fn evdevButton(button: i32) i32 {
    return switch (button) {
        0 => 0x110,
        1 => 0x112,
        2 => 0x111,
        3 => 0x113,
        4 => 0x114,
        else => button,
    };
}

/// Input events are queued by browser threads and sent by one dedicated
/// thread, so D-Bus calls never block the video sender.
pub const Backend = enum {
    portal,
    mutter,
};

const LinuxInjector = struct {
    pub const queue_capacity = 256;

    allocator: std.mem.Allocator,
    io: std.Io,
    bus: *dbus.Connection,
    backend: Backend = .portal,
    session_path: []const u8,
    /// Mutter's absolute pointer method addresses the stream by its object
    /// path rather than by PipeWire node id.
    stream_path: []const u8 = "",
    stream: u32,
    width: u32,
    height: u32,
    mutex: std.Io.Mutex = .init,
    changed: std.Io.Condition = .init,
    events: [queue_capacity]Event = undefined,
    head: usize = 0,
    count: usize = 0,
    stop: std.atomic.Value(bool) = .init(false),

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        bus: *dbus.Connection,
        session_path: []const u8,
        stream: u32,
        width: u32,
        height: u32,
    ) LinuxInjector {
        return .{
            .allocator = allocator,
            .io = io,
            .bus = bus,
            .backend = .portal,
            .session_path = session_path,
            .stream = stream,
            .width = width,
            .height = height,
        };
    }

    pub fn initMutter(
        allocator: std.mem.Allocator,
        io: std.Io,
        bus: *dbus.Connection,
        session_path: []const u8,
        stream_path: []const u8,
        width: u32,
        height: u32,
    ) LinuxInjector {
        return .{
            .allocator = allocator,
            .io = io,
            .bus = bus,
            .backend = .mutter,
            .session_path = session_path,
            .stream_path = stream_path,
            .stream = 0,
            .width = width,
            .height = height,
        };
    }

    pub fn deinit(self: *LinuxInjector) void {
        self.stop.store(true, .release);
        self.changed.broadcast(self.io);
    }

    pub fn enqueue(self: *LinuxInjector, event: Event) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        // Coalesce bursts of pointer motion into the newest pending position.
        // Keyboard and button events stay in order.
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

    fn pop(self: *LinuxInjector) ?Event {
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

    fn notify(
        self: *LinuxInjector,
        member: []const u8,
        signature: []const u8,
        body: []const Value,
    ) void {
        const destination = switch (self.backend) {
            .portal => "org.freedesktop.portal.Desktop",
            .mutter => "org.gnome.Mutter.RemoteDesktop",
        };
        const path = switch (self.backend) {
            .portal => "/org/freedesktop/portal/desktop",
            .mutter => self.session_path,
        };
        const interface = switch (self.backend) {
            .portal => "org.freedesktop.portal.RemoteDesktop",
            .mutter => "org.gnome.Mutter.RemoteDesktop.Session",
        };
        self.bus.notify(.{
            .destination = destination,
            .path = path,
            .interface = interface,
            .member = member,
            .body_signature = signature,
            .body = body,
        }) catch |err| {
            std.debug.print("zync: input notify {s} failed: {s}\n", .{ member, @errorName(err) });
            return;
        };
    }

    pub fn run(self: *LinuxInjector) void {
        const options = [_]Value{
            .{ .array = .{ .element_signature = "{sv}", .items = &.{} } },
        };
        while (!self.stop.load(.acquire)) {
            var worked = false;
            while (self.pop()) |event| {
                worked = true;
                self.dispatch(event, &options);
                if (self.stop.load(.acquire)) {
                    break;
                }
            }
            if (!worked) {
                self.waitForWork();
            }
        }
    }

    fn waitForWork(self: *LinuxInjector) void {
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

    fn dispatch(self: *LinuxInjector, event: Event, options: *const [1]Value) void {
        switch (event) {
            .key => |value| {
                if (self.backend == .mutter) {
                    var body = [_]Value{
                        .{ .uint32 = @intCast(@max(value.code, 0)) },
                        .{ .boolean = value.down },
                    };
                    self.notify("NotifyKeyboardKeycode", "ub", &body);
                } else {
                    var body = [_]Value{
                        .{ .object_path = self.session_path },
                        options[0],
                        .{ .int32 = value.code },
                        .{ .uint32 = if (value.down) 1 else 0 },
                    };
                    self.notify("NotifyKeyboardKeycode", "oa{sv}iu", &body);
                }
            },
            .move => |value| {
                if (self.backend == .mutter) {
                    var body = [_]Value{
                        .{ .string = self.stream_path },
                        .{ .double = value.x * @as(f64, @floatFromInt(self.width)) },
                        .{ .double = value.y * @as(f64, @floatFromInt(self.height)) },
                    };
                    self.notify("NotifyPointerMotionAbsolute", "sdd", &body);
                } else {
                    var body = [_]Value{
                        .{ .object_path = self.session_path },
                        options[0],
                        .{ .uint32 = self.stream },
                        // The portal expects stream pixels, not 0..1.
                        .{ .double = value.x * @as(f64, @floatFromInt(self.width)) },
                        .{ .double = value.y * @as(f64, @floatFromInt(self.height)) },
                    };
                    self.notify("NotifyPointerMotionAbsolute", "oa{sv}udd", &body);
                }
            },
            .button => |value| {
                const button = evdevButton(value.button);
                if (self.backend == .mutter) {
                    var body = [_]Value{
                        .{ .int32 = button },
                        .{ .boolean = value.down },
                    };
                    self.notify("NotifyPointerButton", "ib", &body);
                } else {
                    var body = [_]Value{
                        .{ .object_path = self.session_path },
                        options[0],
                        .{ .int32 = button },
                        .{ .uint32 = if (value.down) 1 else 0 },
                    };
                    self.notify("NotifyPointerButton", "oa{sv}iu", &body);
                }
            },
            .wheel => |value| {
                if (self.backend == .mutter) {
                    var body = [_]Value{
                        .{ .uint32 = value.axis },
                        .{ .int32 = value.steps },
                    };
                    self.notify("NotifyPointerAxisDiscrete", "ui", &body);
                } else {
                    var body = [_]Value{
                        .{ .object_path = self.session_path },
                        options[0],
                        .{ .uint32 = value.axis },
                        .{ .int32 = value.steps },
                    };
                    self.notify("NotifyPointerAxisDiscrete", "oa{sv}ui", &body);
                }
            },
        }
    }
};

const builtin = @import("builtin");

/// Select the platform injector while keeping Registry and Event shared.
pub const Injector = if (builtin.os.tag == .macos)
    @import("../macos/input.zig").Injector
else
    LinuxInjector;
