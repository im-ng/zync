const std = @import("std");
const dbus = @import("dbus.zig");
const codec = @import("dbus_codec.zig");

const sni_path = "/StatusNotifierItem";
const menu_path = "/MenuBar";
const sni_interface = "org.kde.StatusNotifierItem";
const menu_interface = "com.canonical.dbusmenu";
const props_interface = "org.freedesktop.DBus.Properties";
const introspect_interface = "org.freedesktop.DBus.Introspectable";

pub const Options = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    dbus_address: []const u8,
    url: []const u8,
    icon_path: []const u8,
    stop: *std.atomic.Value(bool),
};

/// Owns the tray thread and the connection it is blocked on. `stopAndJoin`
/// cancels the D-Bus read so shutdown never waits for the next tray message.
pub const Task = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    conn: ?*dbus.Connection = null,
    stop_requested: bool = false,
    thread: std.Thread = undefined,

    pub fn stopAndJoin(self: *Task) void {
        self.mutex.lockUncancelable(self.io);
        self.stop_requested = true;
        if (self.conn) |connection| {
            connection.cancel();
        }
        self.mutex.unlock(self.io);
        self.thread.join();
        self.allocator.destroy(self);
    }

    fn attach(self: *Task, connection: *dbus.Connection) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.stop_requested) {
            return false;
        }
        self.conn = connection;
        return true;
    }

    fn detach(self: *Task, connection: *dbus.Connection) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.conn == connection) {
            self.conn = null;
        }
    }

    fn shouldStop(self: *Task) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return self.stop_requested;
    }
};

pub fn start(options: Options) ?*Task {
    const task = options.allocator.create(Task) catch |err| {
        std.debug.print("zync: tray task allocation failed: {s}\n", .{@errorName(err)});
        return null;
    };
    task.* = .{
        .allocator = options.allocator,
        .io = options.io,
    };
    task.thread = std.Thread.spawn(.{}, run, .{ task, options }) catch |err| {
        std.debug.print("zync: tray thread failed: {s}\n", .{@errorName(err)});
        options.allocator.destroy(task);
        return null;
    };
    return task;
}

fn run(task: *Task, options: Options) void {
    var conn = dbus.Connection.connect(
        options.allocator,
        options.io,
        options.dbus_address,
    ) catch |err| {
        if (!options.stop.load(.acquire) and !task.shouldStop()) {
            std.debug.print("zync: tray unavailable ({s})\n", .{@errorName(err)});
        }
        return;
    };
    defer conn.deinit();
    if (!task.attach(&conn)) {
        return;
    }
    defer task.detach(&conn);

    var name_buffer: [64]u8 = undefined;
    const name = std.fmt.bufPrint(
        &name_buffer,
        "org.kde.StatusNotifierItem-{d}-1",
        .{std.os.linux.getpid()},
    ) catch return;
    const request_result = conn.requestName(name, 0) catch |err| {
        if (!options.stop.load(.acquire) and !task.shouldStop() and err != error.Cancelled) {
            std.debug.print("zync: tray name request failed: {s}\n", .{@errorName(err)});
        }
        return;
    };
    if (request_result != 1 and request_result != 4) {
        std.debug.print("zync: tray name is already owned\n", .{});
        return;
    }

    registerWithWatcher(&conn, options, name);
    notifyStarted(&conn, options);
    std.debug.print("zync: tray icon ready ({s})\n", .{name});

    while (!options.stop.load(.acquire) and !task.shouldStop()) {
        const message = conn.nextMessage() catch |err| {
            if (!options.stop.load(.acquire) and !task.shouldStop() and err != error.Cancelled) {
                std.debug.print("zync: tray bus closed: {s}\n", .{@errorName(err)});
            }
            break;
        };
        if (message.type != .method_call) {
            continue;
        }
        dispatch(&conn, message, options) catch |err| {
            std.debug.print("zync: tray request failed: {s}\n", .{@errorName(err)});
        };
    }
}

fn registerWithWatcher(
    conn: *dbus.Connection,
    options: Options,
    name: []const u8,
) void {
    _ = conn.call(.{
        .destination = "org.kde.StatusNotifierWatcher",
        .path = "/StatusNotifierWatcher",
        .interface = "org.kde.StatusNotifierWatcher",
        .member = "RegisterStatusNotifierItem",
        .body_signature = "s",
        .body = &.{.{ .string = name }},
    }) catch |err| {
        if (!options.stop.load(.acquire) and err != error.Cancelled) {
            std.debug.print("zync: tray watcher registration failed: {s}\n", .{@errorName(err)});
        }
    };
}

fn notifyStarted(conn: *dbus.Connection, options: Options) void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const body = std.fmt.allocPrint(
        arena,
        "Open {s} in a browser on your network.",
        .{options.url},
    ) catch options.url;
    const actions = codec.Value{
        .array = .{ .element_signature = "s", .items = &.{} },
    };
    const hints = codec.Value{
        .array = .{ .element_signature = "{sv}", .items = &.{} },
    };
    _ = conn.call(.{
        .destination = "org.freedesktop.Notifications",
        .path = "/org/freedesktop/Notifications",
        .interface = "org.freedesktop.Notifications",
        .member = "Notify",
        .body_signature = "susssasa{sv}i",
        .body = &.{
            .{ .string = "Zync" },
            .{ .uint32 = 0 },
            .{ .string = options.icon_path },
            .{ .string = "Zync is running" },
            .{ .string = body },
            actions,
            hints,
            .{ .int32 = 5000 },
        },
    }) catch |err| {
        if (!options.stop.load(.acquire) and err != error.Cancelled) {
            std.debug.print("zync: desktop notification failed: {s}\n", .{@errorName(err)});
        }
    };
}

fn dispatch(
    conn: *dbus.Connection,
    message: codec.Message,
    options: Options,
) !void {
    const path = if (message.field(.path)) |value| value.object_path else "";
    const interface = if (message.field(.interface)) |value| value.string else "";
    const member = if (message.field(.member)) |value| value.string else "";
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    if (std.mem.eql(u8, path, sni_path)) {
        try dispatchSni(conn, message, arena, interface, member, options);
    } else if (std.mem.eql(u8, path, menu_path)) {
        try dispatchMenu(conn, message, arena, interface, member, options);
    } else {
        try conn.sendErrorReply(
            message,
            "org.freedesktop.DBus.Error.UnknownObject",
            "unknown tray object",
        );
    }
}

fn dispatchSni(
    conn: *dbus.Connection,
    message: codec.Message,
    arena: std.mem.Allocator,
    interface: []const u8,
    member: []const u8,
    options: Options,
) !void {
    if (std.mem.eql(u8, interface, props_interface)) {
        if (std.mem.eql(u8, member, "GetAll")) {
            const props = try sniProperties(arena, options);
            try conn.sendReply(message, "a{sv}", &.{props});
            return;
        }
        if (std.mem.eql(u8, member, "Get")) {
            if (message.body.len < 2 or message.body[0] != .string or
                message.body[1] != .string)
            {
                try conn.sendErrorReply(
                    message,
                    "org.freedesktop.DBus.Error.InvalidArgs",
                    "property name required",
                );
                return;
            }
            if (!std.mem.eql(u8, message.body[0].string, sni_interface)) {
                try conn.sendErrorReply(
                    message,
                    "org.freedesktop.DBus.Error.UnknownProperty",
                    "unknown interface",
                );
                return;
            }
            const props = try sniProperties(arena, options);
            if (findProperty(props, message.body[1].string)) |variant| {
                try conn.sendReply(message, "v", &.{variant});
            } else {
                try conn.sendErrorReply(
                    message,
                    "org.freedesktop.DBus.Error.UnknownProperty",
                    "unknown property",
                );
            }
            return;
        }
        try conn.sendErrorReply(
            message,
            "org.freedesktop.DBus.Error.UnknownMethod",
            "unsupported property method",
        );
        return;
    }
    if (std.mem.eql(u8, interface, introspect_interface) and
        std.mem.eql(u8, member, "Introspect"))
    {
        try conn.sendReply(message, "s", &.{.{ .string = sni_xml }});
        return;
    }
    if (std.mem.eql(u8, interface, sni_interface)) {
        if (std.mem.eql(u8, member, "Activate") or
            std.mem.eql(u8, member, "XAyatanaSecondaryActivate"))
        {
            openHub(options);
        }
        try conn.sendReply(message, "", &.{});
        return;
    }
    try conn.sendErrorReply(
        message,
        "org.freedesktop.DBus.Error.UnknownMethod",
        "unsupported tray method",
    );
}

fn dispatchMenu(
    conn: *dbus.Connection,
    message: codec.Message,
    arena: std.mem.Allocator,
    interface: []const u8,
    member: []const u8,
    options: Options,
) !void {
    if (std.mem.eql(u8, interface, props_interface)) {
        if (std.mem.eql(u8, member, "GetAll")) {
            const props = try menuProperties(arena, options);
            try conn.sendReply(message, "a{sv}", &.{props});
            return;
        }
        if (std.mem.eql(u8, member, "Get")) {
            if (message.body.len < 2 or message.body[0] != .string or
                message.body[1] != .string)
            {
                try conn.sendErrorReply(
                    message,
                    "org.freedesktop.DBus.Error.InvalidArgs",
                    "property name required",
                );
                return;
            }
            const props = try menuProperties(arena, options);
            if (findProperty(props, message.body[1].string)) |variant| {
                try conn.sendReply(message, "v", &.{variant});
            } else {
                try conn.sendErrorReply(
                    message,
                    "org.freedesktop.DBus.Error.UnknownProperty",
                    "unknown property",
                );
            }
            return;
        }
        try conn.sendErrorReply(
            message,
            "org.freedesktop.DBus.Error.UnknownMethod",
            "unsupported property method",
        );
        return;
    }
    if (std.mem.eql(u8, interface, introspect_interface) and
        std.mem.eql(u8, member, "Introspect"))
    {
        try conn.sendReply(message, "s", &.{.{ .string = menu_xml }});
        return;
    }
    if (std.mem.eql(u8, interface, menu_interface)) {
        if (std.mem.eql(u8, member, "GetLayout")) {
            const root = try rootLayout(arena, options);
            try conn.sendReply(message, "u(ia{sv}av)", &.{
                .{ .uint32 = 1 },
                root,
            });
            return;
        }
        if (std.mem.eql(u8, member, "GetGroupProperties")) {
            var entries = std.ArrayList(codec.Value).empty;
            if (message.body.len > 0 and message.body[0] == .array) {
                for (message.body[0].array.items) |item| {
                    if (item != .int32) {
                        continue;
                    }
                    if (try propsForId(arena, item.int32, options)) |props| {
                        const fields = try arena.alloc(codec.Value, 2);
                        fields[0] = .{ .int32 = item.int32 };
                        fields[1] = props;
                        try entries.append(arena, .{ .structure = fields });
                    }
                }
            }
            const result = codec.Value{
                .array = .{
                    .element_signature = "(ia{sv})",
                    .items = try entries.toOwnedSlice(arena),
                },
            };
            try conn.sendReply(message, "a(ia{sv})", &.{result});
            return;
        }
        if (std.mem.eql(u8, member, "GetProperty")) {
            if (message.body.len >= 2 and message.body[0] == .int32 and
                message.body[1] == .string)
            {
                if (try propsForId(arena, message.body[0].int32, options)) |props| {
                    if (findProperty(props, message.body[1].string)) |variant| {
                        try conn.sendReply(message, "v", &.{variant});
                        return;
                    }
                }
            }
            try conn.sendErrorReply(
                message,
                "org.freedesktop.DBus.Error.UnknownProperty",
                "unknown menu property",
            );
            return;
        }
        if (std.mem.eql(u8, member, "Event")) {
            if (message.body.len >= 2 and message.body[0] == .int32 and
                message.body[1] == .string)
            {
                const id = message.body[0].int32;
                const event_name = message.body[1].string;
                if (std.mem.eql(u8, event_name, "clicked")) {
                    if (id == 1) {
                        openUrl(options);
                    } else if (id == 3) {
                        options.stop.store(true, .release);
                    } else if (id == 4) {
                        openHub(options);
                    }
                }
            }
            try conn.sendReply(message, "", &.{});
            return;
        }
        if (std.mem.eql(u8, member, "EventGroup")) {
            const empty = codec.Value{
                .array = .{ .element_signature = "i", .items = &.{} },
            };
            try conn.sendReply(message, "ai", &.{empty});
            return;
        }
        if (std.mem.eql(u8, member, "AboutToShow")) {
            try conn.sendReply(message, "b", &.{.{ .boolean = false }});
            return;
        }
        if (std.mem.eql(u8, member, "AboutToShowGroup")) {
            const empty = codec.Value{
                .array = .{ .element_signature = "i", .items = &.{} },
            };
            try conn.sendReply(message, "aiai", &.{ empty, empty });
            return;
        }
    }
    try conn.sendErrorReply(
        message,
        "org.freedesktop.DBus.Error.UnknownMethod",
        "unsupported menu method",
    );
}

fn addProp(
    allocator: std.mem.Allocator,
    props: *std.ArrayList(codec.Value),
    key: []const u8,
    signature: []const u8,
    value: codec.Value,
) !void {
    const variant = try codec.makeVariant(allocator, signature, value);
    const entry = try allocator.create(codec.DictEntry);
    entry.* = .{ .key = .{ .string = key }, .value = variant };
    try props.append(allocator, .{ .dict = entry[0..1] });
}

fn finishProps(
    allocator: std.mem.Allocator,
    props: *std.ArrayList(codec.Value),
) !codec.Value {
    return .{ .array = .{
        .element_signature = "{sv}",
        .items = try props.toOwnedSlice(allocator),
    } };
}

fn emptyPixmaps() codec.Value {
    return .{ .array = .{ .element_signature = "(iiay)", .items = &.{} } };
}

fn findProperty(props: codec.Value, name: []const u8) ?codec.Value {
    if (props != .array) {
        return null;
    }
    for (props.array.items) |item| {
        if (item != .dict or item.dict.len == 0) {
            continue;
        }
        const entry = item.dict[0];
        if (entry.key == .string and std.mem.eql(u8, entry.key.string, name)) {
            return entry.value;
        }
    }
    return null;
}

fn sniProperties(allocator: std.mem.Allocator, options: Options) !codec.Value {
    var props = std.ArrayList(codec.Value).empty;
    try addProp(allocator, &props, "Category", "s", .{
        .string = "ApplicationStatus",
    });
    try addProp(allocator, &props, "Id", "s", .{ .string = "zync" });
    try addProp(allocator, &props, "Title", "s", .{ .string = "Zync" });
    try addProp(allocator, &props, "Status", "s", .{ .string = "Active" });
    try addProp(allocator, &props, "WindowId", "i", .{ .int32 = 0 });
    try addProp(allocator, &props, "IconThemePath", "s", .{ .string = "" });
    try addProp(allocator, &props, "Menu", "o", .{
        .object_path = menu_path,
    });
    try addProp(allocator, &props, "ItemIsMenu", "b", .{ .boolean = false });
    const icon_name = if (options.icon_path.len > 0) options.icon_path else "zync";
    try addProp(allocator, &props, "IconName", "s", .{ .string = icon_name });
    try addProp(allocator, &props, "IconPixmap", "a(iiay)", emptyPixmaps());
    try addProp(allocator, &props, "OverlayIconName", "s", .{ .string = "" });
    try addProp(allocator, &props, "OverlayIconPixmap", "a(iiay)", emptyPixmaps());
    try addProp(allocator, &props, "AttentionIconName", "s", .{ .string = "" });
    try addProp(allocator, &props, "AttentionIconPixmap", "a(iiay)", emptyPixmaps());
    try addProp(allocator, &props, "AttentionMovieName", "s", .{ .string = "" });
    try addProp(allocator, &props, "XAyatanaLabel", "s", .{ .string = "Zync" });
    return finishProps(allocator, &props);
}

fn menuProperties(allocator: std.mem.Allocator, options: Options) !codec.Value {
    _ = options;
    var props = std.ArrayList(codec.Value).empty;
    try addProp(allocator, &props, "Version", "u", .{ .uint32 = 3 });
    try addProp(allocator, &props, "TextDirection", "s", .{ .string = "ltr" });
    try addProp(allocator, &props, "Status", "s", .{ .string = "normal" });
    const empty_paths = codec.Value{
        .array = .{ .element_signature = "s", .items = &.{} },
    };
    try addProp(allocator, &props, "IconThemePath", "as", empty_paths);
    return finishProps(allocator, &props);
}

fn rootProps(allocator: std.mem.Allocator) !codec.Value {
    var props = std.ArrayList(codec.Value).empty;
    try addProp(allocator, &props, "children-display", "s", .{
        .string = "submenu",
    });
    try addProp(allocator, &props, "visible", "b", .{ .boolean = true });
    try addProp(allocator, &props, "enabled", "b", .{ .boolean = true });
    try addProp(allocator, &props, "type", "s", .{ .string = "standard" });
    return finishProps(allocator, &props);
}

fn itemProps(
    allocator: std.mem.Allocator,
    label: []const u8,
    enabled: bool,
) !codec.Value {
    var props = std.ArrayList(codec.Value).empty;
    try addProp(allocator, &props, "label", "s", .{ .string = label });
    try addProp(allocator, &props, "visible", "b", .{ .boolean = true });
    try addProp(allocator, &props, "enabled", "b", .{ .boolean = enabled });
    try addProp(allocator, &props, "type", "s", .{ .string = "standard" });
    return finishProps(allocator, &props);
}

fn propsForId(
    allocator: std.mem.Allocator,
    id: i32,
    options: Options,
) !?codec.Value {
    return switch (id) {
        0 => try rootProps(allocator),
        1 => try itemProps(allocator, "Open in browser", false),
        2 => try itemProps(allocator, options.url, false),
        3 => try itemProps(allocator, "Quit Zync", true),
        4 => try itemProps(allocator, "Control panel", true),
        else => null,
    };
}

fn layoutNode(
    allocator: std.mem.Allocator,
    id: i32,
    props: codec.Value,
    children: []const codec.Value,
) !codec.Value {
    const fields = try allocator.alloc(codec.Value, 3);
    fields[0] = .{ .int32 = id };
    fields[1] = props;
    fields[2] = .{ .array = .{ .element_signature = "v", .items = children } };
    return .{ .structure = fields };
}

fn variantLayout(allocator: std.mem.Allocator, layout: codec.Value) !codec.Value {
    return codec.makeVariant(allocator, "(ia{sv}av)", layout);
}

fn rootLayout(allocator: std.mem.Allocator, options: Options) !codec.Value {
    const empty_children = try allocator.alloc(codec.Value, 0);
    const child1 = try layoutNode(
        allocator,
        1,
        try itemProps(allocator, "Open in browser", true),
        empty_children,
    );
    const child2 = try layoutNode(
        allocator,
        2,
        try itemProps(allocator, options.url, false),
        empty_children,
    );
    const child3 = try layoutNode(
        allocator,
        3,
        try itemProps(allocator, "Quit Zync", true),
        empty_children,
    );
    const child4 = try layoutNode(
        allocator,
        4,
        try itemProps(allocator, "Control panel", true),
        empty_children,
    );
    const children = try allocator.alloc(codec.Value, 4);
    children[0] = try variantLayout(allocator, child4);
    children[1] = try variantLayout(allocator, child1);
    children[2] = try variantLayout(allocator, child2);
    children[3] = try variantLayout(allocator, child3);
    return layoutNode(allocator, 0, try rootProps(allocator), children);
}

fn openUrl(options: Options) void {
    var child = std.process.spawn(options.io, .{
        .argv = &.{ "xdg-open", options.url },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| {
        std.debug.print("zync: could not open browser: {s}\n", .{@errorName(err)});
        return;
    };
    _ = child.wait(options.io) catch |err| {
        std.debug.print("zync: browser launch failed: {s}\n", .{@errorName(err)});
    };
}

fn openHub(options: Options) void {
    const child = std.heap.page_allocator.create(std.process.Child) catch {
        std.debug.print("zync: zync-hub launcher allocation failed; opening browser\n", .{});
        openUrl(options);
        return;
    };
    child.* = std.process.spawn(options.io, .{
        .argv = &.{"zync-hub"},
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch |err| {
        std.heap.page_allocator.destroy(child);
        std.debug.print(
            "zync: could not launch zync-hub: {s}; opening browser instead\n",
            .{@errorName(err)},
        );
        openUrl(options);
        return;
    };
    const thread = std.Thread.spawn(.{}, waitForHub, .{ child, options.io }) catch |err| {
        std.debug.print("zync: zync-hub waiter failed: {s}\n", .{@errorName(err)});
        _ = child.wait(options.io) catch {};
        std.heap.page_allocator.destroy(child);
        return;
    };
    thread.detach();
}

fn waitForHub(child: *std.process.Child, io: std.Io) void {
    defer std.heap.page_allocator.destroy(child);
    _ = child.wait(io) catch |err| {
        std.debug.print("zync: zync-hub wait failed: {s}\n", .{@errorName(err)});
    };
}

const sni_xml =
    \\<node>
    \\  <interface name="org.kde.StatusNotifierItem">
    \\    <method name="Activate">
    \\      <arg name="x" type="i" direction="in"/>
    \\      <arg name="y" type="i" direction="in"/>
    \\    </method>
    \\    <method name="SecondaryActivate">
    \\      <arg name="x" type="i" direction="in"/>
    \\      <arg name="y" type="i" direction="in"/>
    \\    </method>
    \\    <method name="XAyatanaSecondaryActivate">
    \\      <arg name="timestamp" type="u" direction="in"/>
    \\    </method>
    \\    <method name="ContextMenu">
    \\      <arg name="x" type="i" direction="in"/>
    \\      <arg name="y" type="i" direction="in"/>
    \\    </method>
    \\    <method name="ProvideXdgActivationToken">
    \\      <arg name="token" type="s" direction="in"/>
    \\    </method>
    \\    <method name="Scroll">
    \\      <arg name="delta" type="i" direction="in"/>
    \\      <arg name="orientation" type="s" direction="in"/>
    \\    </method>
    \\  </interface>
    \\  <interface name="org.freedesktop.DBus.Properties">
    \\    <method name="Get">
    \\      <arg name="interface" type="s" direction="in"/>
    \\      <arg name="name" type="s" direction="in"/>
    \\      <arg name="value" type="v" direction="out"/>
    \\    </method>
    \\    <method name="GetAll">
    \\      <arg name="interface" type="s" direction="in"/>
    \\      <arg name="properties" type="a{sv}" direction="out"/>
    \\    </method>
    \\  </interface>
    \\  <interface name="org.freedesktop.DBus.Introspectable">
    \\    <method name="Introspect">
    \\      <arg name="xml" type="s" direction="out"/>
    \\    </method>
    \\  </interface>
    \\</node>
;

const menu_xml =
    \\<node>
    \\  <interface name="com.canonical.dbusmenu">
    \\    <method name="GetLayout">
    \\      <arg name="parentId" type="i" direction="in"/>
    \\      <arg name="recursionDepth" type="i" direction="in"/>
    \\      <arg name="propertyNames" type="as" direction="in"/>
    \\      <arg name="revision" type="u" direction="out"/>
    \\      <arg name="layout" type="(ia{sv}av)" direction="out"/>
    \\    </method>
    \\    <method name="GetGroupProperties">
    \\      <arg name="ids" type="ai" direction="in"/>
    \\      <arg name="propertyNames" type="as" direction="in"/>
    \\      <arg name="properties" type="a(ia{sv})" direction="out"/>
    \\    </method>
    \\    <method name="Event">
    \\      <arg name="id" type="i" direction="in"/>
    \\      <arg name="eventId" type="s" direction="in"/>
    \\      <arg name="data" type="v" direction="in"/>
    \\      <arg name="timestamp" type="u" direction="in"/>
    \\    </method>
    \\    <method name="AboutToShow">
    \\      <arg name="id" type="i" direction="in"/>
    \\      <arg name="needUpdate" type="b" direction="out"/>
    \\    </method>
    \\  </interface>
    \\</node>
;
