//! Detect when GDM hands a remote display from the greeter session to the
//! newly logged-in user session. The old greeter session deliberately stays
//! alive until the remote client closes it, so the greeter server watches for
//! a second RemoteDisplay object with the same RemoteId and logs itself out.
const std = @import("std");
const dbus = @import("dbus.zig");
const codec = @import("dbus_codec.zig");

const system_bus_address = "unix:path=/run/dbus/system_bus_socket";

fn ownSessionPath(
    bus: *dbus.Connection,
    allocator: std.mem.Allocator,
) ![]u8 {
    const reply = try bus.call(.{
        .destination = "org.freedesktop.login1",
        .path = "/org/freedesktop/login1",
        .interface = "org.freedesktop.login1.Manager",
        .member = "GetSessionByPID",
        .body_signature = "u",
        .body = &.{.{ .uint32 = @intCast(std.os.linux.getpid()) }},
    });
    if (reply.body.len != 1 or reply.body[0] != .object_path) {
        return error.UnexpectedReply;
    }
    return allocator.dupe(u8, reply.body[0].object_path);
}

fn sessionProperty(
    bus: *dbus.Connection,
    session_path: []const u8,
    name: []const u8,
) !codec.Value {
    const reply = try bus.call(.{
        .destination = "org.freedesktop.login1",
        .path = session_path,
        .interface = "org.freedesktop.DBus.Properties",
        .member = "Get",
        .body_signature = "ss",
        .body = &.{
            .{ .string = "org.freedesktop.login1.Session" },
            .{ .string = name },
        },
    });
    if (reply.body.len != 1 or reply.body[0] != .variant) {
        return error.UnexpectedReply;
    }
    return reply.body[0].variant.value.*;
}

/// True only for GDM remote greeter sessions. The same autostart entry also
/// runs in the ordinary local greeter, which must not bind Zync's port.
pub fn isRemoteGreeter(allocator: std.mem.Allocator, io: std.Io) bool {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const scratch = arena.allocator();
    var bus = dbus.Connection.connect(scratch, io, system_bus_address) catch |err| {
        std.debug.print("zync: session lookup failed: {s}\n", .{@errorName(err)});
        return false;
    };
    defer bus.deinit();
    const session_path = ownSessionPath(&bus, scratch) catch |err| {
        std.debug.print("zync: own login session lookup failed: {s} ({s})\n", .{
            @errorName(err),
            bus.last_error,
        });
        return false;
    };
    const class_value = sessionProperty(&bus, session_path, "Class") catch return false;
    if (class_value != .string or !std.mem.eql(u8, class_value.string, "greeter")) {
        return false;
    }
    const remote_value = sessionProperty(&bus, session_path, "Remote") catch return false;
    return remote_value == .boolean and remote_value.boolean;
}

fn singleEntry(value: codec.Value) ?codec.DictEntry {
    if (value != .dict or value.dict.len != 1) return null;
    return value.dict[0];
}

fn displayIds(entry: codec.Value, remote_id: *?[]const u8, session_id: *?[]const u8) void {
    const root = singleEntry(entry) orelse return;
    if (root.value != .array) return;
    for (root.value.array.items) |interface_entry| {
        const iface = singleEntry(interface_entry) orelse continue;
        if (iface.key != .string or iface.value != .array) continue;
        if (!std.mem.eql(u8, iface.key.string, "org.gnome.DisplayManager.RemoteDisplay")) continue;
        for (iface.value.array.items) |property_entry| {
            const prop = singleEntry(property_entry) orelse continue;
            if (prop.key != .string) continue;
            const value = if (prop.value == .variant) prop.value.variant.value.* else prop.value;
            if (std.mem.eql(u8, prop.key.string, "RemoteId") and value == .object_path) {
                remote_id.* = value.object_path;
            } else if (std.mem.eql(u8, prop.key.string, "SessionId") and value == .string) {
                session_id.* = value.string;
            }
        }
    }
}

fn logoutGreeter(allocator: std.mem.Allocator, io: std.Io, session_bus_address: []const u8) void {
    var bus = dbus.Connection.connect(allocator, io, session_bus_address) catch |err| {
        std.debug.print("zync: handoff logout connect failed: {s}\n", .{@errorName(err)});
        return;
    };
    defer bus.deinit();
    _ = bus.call(.{
        .destination = "org.gnome.SessionManager",
        .path = "/org/gnome/SessionManager",
        .interface = "org.gnome.SessionManager",
        .member = "Logout",
        .body_signature = "u",
        .body = &.{.{ .uint32 = 1 }}, // GSM_LOGOUT_MODE_NO_CONFIRMATION
    }) catch |err| {
        std.debug.print("zync: handoff logout failed: {s} ({s})\n", .{ @errorName(err), bus.last_error });
        return;
    };
    std.debug.print("zync: requested greeter session logout after handoff\n", .{});
}

pub fn watch(
    allocator: std.mem.Allocator,
    io: std.Io,
    session_bus_address: []const u8,
    stop: *std.atomic.Value(bool),
) void {
    var system_bus = dbus.Connection.connect(allocator, io, system_bus_address) catch |err| {
        std.debug.print("zync: handoff monitor system bus failed: {s}\n", .{@errorName(err)});
        return;
    };
    defer system_bus.deinit();

    const session_reply = system_bus.call(.{
        .destination = "org.freedesktop.login1",
        .path = "/org/freedesktop/login1",
        .interface = "org.freedesktop.login1.Manager",
        .member = "GetSessionByPID",
        .body_signature = "u",
        .body = &.{.{ .uint32 = @intCast(std.os.linux.getpid()) }},
    }) catch |err| {
        std.debug.print("zync: handoff monitor GetSessionByPID failed: {s} ({s})\n", .{
            @errorName(err),
            system_bus.last_error,
        });
        return;
    };
    if (session_reply.body.len != 1 or session_reply.body[0] != .object_path) {
        std.debug.print("zync: handoff monitor unexpected GetSessionByPID reply\n", .{});
        return;
    }
    const session_path = allocator.dupe(u8, session_reply.body[0].object_path) catch return;
    defer allocator.free(session_path);

    const id_reply = system_bus.call(.{
        .destination = "org.freedesktop.login1",
        .path = session_path,
        .interface = "org.freedesktop.DBus.Properties",
        .member = "Get",
        .body_signature = "ss",
        .body = &.{
            .{ .string = "org.freedesktop.login1.Session" },
            .{ .string = "Id" },
        },
    }) catch |err| {
        std.debug.print("zync: handoff monitor session Id failed: {s} ({s})\n", .{
            @errorName(err),
            system_bus.last_error,
        });
        return;
    };
    if (id_reply.body.len != 1 or id_reply.body[0] != .variant or
        id_reply.body[0].variant.value.* != .string)
    {
        return;
    }
    const session_id = allocator.dupe(u8, id_reply.body[0].variant.value.string) catch return;
    defer allocator.free(session_id);

    // Only a greeter session hands off to a newly created user session. A
    // user-session server must not log itself out when it sees the old
    // greeter still winding down.
    const class_reply = system_bus.call(.{
        .destination = "org.freedesktop.login1",
        .path = session_path,
        .interface = "org.freedesktop.DBus.Properties",
        .member = "Get",
        .body_signature = "ss",
        .body = &.{
            .{ .string = "org.freedesktop.login1.Session" },
            .{ .string = "Class" },
        },
    }) catch |err| {
        std.debug.print("zync: handoff monitor session Class failed: {s} ({s})\n", .{
            @errorName(err),
            system_bus.last_error,
        });
        return;
    };
    if (class_reply.body.len != 1 or class_reply.body[0] != .variant or
        class_reply.body[0].variant.value.* != .string or
        !std.mem.eql(u8, class_reply.body[0].variant.value.string, "greeter"))
    {
        return;
    }
    std.debug.print("zync: handoff monitor watching greeter session {s}\n", .{session_id});

    while (!stop.load(.acquire)) {
        const objects_reply = system_bus.call(.{
            .destination = "org.gnome.DisplayManager",
            .path = "/org/gnome/DisplayManager/Displays",
            .interface = "org.freedesktop.DBus.ObjectManager",
            .member = "GetManagedObjects",
        }) catch |err| {
            std.debug.print("zync: handoff monitor GDM query failed: {s} ({s})\n", .{
                @errorName(err),
                system_bus.last_error,
            });
            std.Io.sleep(io, std.Io.Duration.fromMilliseconds(500), .awake) catch return;
            continue;
        };
        if (objects_reply.body.len != 1 or objects_reply.body[0] != .array) {
            std.Io.sleep(io, std.Io.Duration.fromMilliseconds(500), .awake) catch return;
            continue;
        }
        const objects = objects_reply.body[0].array.items;
        var my_remote_id: ?[]const u8 = null;
        for (objects) |entry| {
            var remote_id: ?[]const u8 = null;
            var entry_session: ?[]const u8 = null;
            displayIds(entry, &remote_id, &entry_session);
            if (entry_session) |sid| {
                if (remote_id != null and std.mem.eql(u8, sid, session_id)) {
                    my_remote_id = remote_id;
                    break;
                }
            }
        }
        if (my_remote_id) |mine| {
            for (objects) |entry| {
                var remote_id: ?[]const u8 = null;
                var entry_session: ?[]const u8 = null;
                displayIds(entry, &remote_id, &entry_session);
                if (remote_id == null or entry_session == null) continue;
                if (std.mem.eql(u8, session_id, entry_session.?)) continue;
                if (entry_session.?.len == 0) continue;
                if (!std.mem.eql(u8, mine, remote_id.?)) continue;
                std.debug.print(
                    "zync: handoff detected for {s}: new session {s}; logging out old greeter {s}\n",
                    .{ mine, entry_session.?, session_id },
                );
                logoutGreeter(allocator, io, session_bus_address);
                // Make sure the port is released even if the session manager
                // is slow to stop this process.
                std.Io.sleep(io, std.Io.Duration.fromMilliseconds(1000), .awake) catch {};
                _ = std.posix.kill(std.os.linux.getpid(), std.posix.SIG.TERM) catch {};
                return;
            }
        }
        std.Io.sleep(io, std.Io.Duration.fromMilliseconds(500), .awake) catch return;
    }
}
