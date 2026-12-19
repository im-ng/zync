//! Direct Mutter RemoteDesktop/ScreenCast session for the GDM remote greeter.
//!
//! The greeter has no user portal and no physical monitor. This talks to
//! Mutter's private D-Bus interfaces on the greeter's session bus and records
//! a virtual output. This is the minimal path proven by the spike.
const std = @import("std");
const dbus = @import("dbus.zig");
const codec = @import("dbus_codec.zig");

const rd_bus = "org.gnome.Mutter.RemoteDesktop";
const rd_root = "/org/gnome/Mutter/RemoteDesktop";
const rd_interface = "org.gnome.Mutter.RemoteDesktop";
const rd_session_interface = "org.gnome.Mutter.RemoteDesktop.Session";

const sc_bus = "org.gnome.Mutter.ScreenCast";
const sc_root = "/org/gnome/Mutter/ScreenCast";
const sc_interface = "org.gnome.Mutter.ScreenCast";
const sc_session_interface = "org.gnome.Mutter.ScreenCast.Session";
const sc_stream_interface = "org.gnome.Mutter.ScreenCast.Stream";

const properties_interface = "org.freedesktop.DBus.Properties";

pub const Error = error{
    UnexpectedReply,
    MissingSessionId,
} || dbus.Error;

fn dictEntry(allocator: std.mem.Allocator, key: []const u8, value: codec.Value) !codec.Value {
    const entry = try allocator.create(codec.DictEntry);
    entry.* = .{ .key = .{ .string = key }, .value = value };
    return .{ .dict = entry[0..1] };
}

fn getProperty(
    conn: *dbus.Connection,
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
    name: []const u8,
) !codec.Value {
    const reply = try conn.call(.{
        .destination = destination,
        .path = path,
        .interface = properties_interface,
        .member = "Get",
        .body_signature = "ss",
        .body = &.{
            .{ .string = interface },
            .{ .string = name },
        },
    });
    if (reply.body.len != 1 or reply.body[0] != .variant) {
        return error.UnexpectedReply;
    }
    return reply.body[0].variant.value.*;
}

fn stopObject(
    conn: *dbus.Connection,
    destination: []const u8,
    path: []const u8,
    interface: []const u8,
) void {
    _ = conn.call(.{
        .destination = destination,
        .path = path,
        .interface = interface,
        .member = "Stop",
    }) catch {};
}

pub const Session = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    bus: *dbus.Connection,
    rd_path: []u8,
    sc_path: []u8,
    stream_path: []u8,
    node_id: u32,
    width: u32,
    height: u32,
    stopped: bool = false,

    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        bus: *dbus.Connection,
        width: u32,
        height: u32,
    ) !Session {
        const rd_create = try bus.call(.{
            .destination = rd_bus,
            .path = rd_root,
            .interface = rd_interface,
            .member = "CreateSession",
        });
        if (rd_create.body.len != 1 or rd_create.body[0] != .object_path) {
            return error.UnexpectedReply;
        }
        const rd_path = try allocator.dupe(u8, rd_create.body[0].object_path);
        errdefer allocator.free(rd_path);

        const session_id_value = getProperty(
            bus,
            rd_bus,
            rd_path,
            rd_session_interface,
            "SessionId",
        ) catch return error.MissingSessionId;
        if (session_id_value != .string or session_id_value.string.len == 0) {
            return error.MissingSessionId;
        }
        const session_id = try allocator.dupe(u8, session_id_value.string);
        defer allocator.free(session_id);

        const disable_variant = try codec.makeVariant(allocator, "b", .{ .boolean = true });
        const sc_props = [_]codec.Value{
            try dictEntry(
                allocator,
                "remote-desktop-session-id",
                try codec.makeVariant(allocator, "s", .{ .string = session_id }),
            ),
            try dictEntry(allocator, "disable-animations", disable_variant),
        };
        const sc_create = try bus.call(.{
            .destination = sc_bus,
            .path = sc_root,
            .interface = sc_interface,
            .member = "CreateSession",
            .body_signature = "a{sv}",
            .body = &.{.{ .array = .{ .element_signature = "{sv}", .items = &sc_props } }},
        });
        if (sc_create.body.len != 1 or sc_create.body[0] != .object_path) {
            return error.UnexpectedReply;
        }
        const sc_path = try allocator.dupe(u8, sc_create.body[0].object_path);
        errdefer allocator.free(sc_path);

        _ = try bus.call(.{
            .destination = rd_bus,
            .path = rd_path,
            .interface = rd_session_interface,
            .member = "Start",
        });

        const cursor_variant = try codec.makeVariant(allocator, "u", .{ .uint32 = 1 });
        const platform_variant = try codec.makeVariant(allocator, "b", .{ .boolean = true });
        const record_props = [_]codec.Value{
            try dictEntry(allocator, "cursor-mode", cursor_variant),
            try dictEntry(allocator, "is-platform", platform_variant),
        };
        const record_reply = try bus.call(.{
            .destination = sc_bus,
            .path = sc_path,
            .interface = sc_session_interface,
            .member = "RecordVirtual",
            .body_signature = "a{sv}",
            .body = &.{.{ .array = .{ .element_signature = "{sv}", .items = &record_props } }},
        });
        if (record_reply.body.len != 1 or record_reply.body[0] != .object_path) {
            return error.UnexpectedReply;
        }
        const stream_path = try allocator.dupe(u8, record_reply.body[0].object_path);
        errdefer allocator.free(stream_path);

        const match_rule = try std.fmt.allocPrint(
            allocator,
            "type='signal',interface='{s}',member='PipeWireStreamAdded',path='{s}'",
            .{ sc_stream_interface, stream_path },
        );
        defer allocator.free(match_rule);
        try bus.addMatch(match_rule);

        _ = try bus.call(.{
            .destination = sc_bus,
            .path = stream_path,
            .interface = sc_stream_interface,
            .member = "Start",
        });
        const stream_added = try bus.waitForSignal(
            sc_stream_interface,
            "PipeWireStreamAdded",
            stream_path,
        );
        if (stream_added.body.len != 1 or stream_added.body[0] != .uint32) {
            return error.UnexpectedReply;
        }

        return .{
            .allocator = allocator,
            .io = io,
            .bus = bus,
            .rd_path = rd_path,
            .sc_path = sc_path,
            .stream_path = stream_path,
            .node_id = stream_added.body[0].uint32,
            .width = width,
            .height = height,
        };
    }

    pub fn stop(self: *Session) void {
        if (self.stopped) return;
        self.stopped = true;
        stopObject(self.bus, sc_bus, self.stream_path, sc_stream_interface);
        stopObject(self.bus, sc_bus, self.sc_path, sc_session_interface);
        stopObject(self.bus, rd_bus, self.rd_path, rd_session_interface);
    }

    pub fn deinit(self: *Session) void {
        self.stop();
        self.allocator.free(self.stream_path);
        self.allocator.free(self.sc_path);
        self.allocator.free(self.rd_path);
    }
};
