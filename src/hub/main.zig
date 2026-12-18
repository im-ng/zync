//! Experimental Zync Hub: a small DVUI control panel for starting/stopping the
//! Zync user service and toggling a preconfigured WireGuard interface.
//! Source-build only for now; see docs/experimental.md.

const std = @import("std");
const dvui = @import("dvui");
const control = @import("control.zig");

pub const dvui_app: dvui.App = .{
    .config = .{
        .options = .{
            .size = .{ .w = 560.0, .h = 500.0 },
            .min_size = .{ .w = 420.0, .h = 360.0 },
            .title = "Zync Hub",
            .app = "zync-hub",
            .org = "im-ng",
        },
    },
    .frameFn = appFrame,
    .initFn = appInit,
    .deinitFn = appDeinit,
};

pub const main = dvui.App.main;
pub const panic = dvui.App.panic;

pub const std_options: std.Options = .{
    .logFn = dvui.App.logFn,
};

const HubState = struct {
    zync_state: []const u8 = "checking...",
    zync_detail: []const u8 = "",
    zync_installed: bool = false,
    wg_interface: []const u8 = "wg0",
    wg_present: bool = false,
    wg_up: bool = false,
    wg_addresses: []const u8 = "",
    wg_unit_state: []const u8 = "checking...",
    wg_unit_installed: bool = false,
    wg_config: control.ConfigState = .unknown,
};

var app_init: ?std.process.Init = null;
var hub_arena: ?std.heap.ArenaAllocator = null;
var state: HubState = .{};
var wg_interface_storage: [64]u8 = undefined;
var wg_interface: []const u8 = "wg0";
var action_message: [512]u8 = undefined;
var action_message_length: usize = 0;
var last_refresh_ns: i96 = 0;
var setup_open: bool = false;

const ActionRequest = enum {
    zync_start,
    zync_stop,
    zync_restart,
    wg_start,
    wg_stop,
};

var worker_busy = std.atomic.Value(bool).init(false);
var worker_done = std.atomic.Value(bool).init(false);
var worker_message: [512]u8 = undefined;
var worker_message_length: usize = 0;
var app_window: ?*dvui.Window = null;

fn appInit(win: *dvui.Window) !void {
    app_window = win;
    app_init = dvui.App.main_init;
    if (app_init) |init| {
        if (hub_arena) |*arena| {
            arena.deinit();
        }
        hub_arena = std.heap.ArenaAllocator.init(init.gpa);
        parseOptions(init);
        refreshState();
    }
}

fn appDeinit(win: *dvui.Window) void {
    _ = win;
    app_window = null;
    if (hub_arena) |*arena| {
        arena.deinit();
        hub_arena = null;
    }
}

fn parseOptions(init: std.process.Init) void {
    if (init.environ_map.get("ZYNC_HUB_WG_INTERFACE")) |value| {
        setWgInterface(value);
    }
    var args = std.process.Args.Iterator.init(init.minimal.args);
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--wg-interface")) {
            if (args.next()) |value| {
                setWgInterface(value);
            }
        }
    }
}

fn setWgInterface(value: []const u8) void {
    if (value.len == 0) return;
    const length = @min(value.len, wg_interface_storage.len);
    @memcpy(wg_interface_storage[0..length], value[0..length]);
    wg_interface = wg_interface_storage[0..length];
}

fn setMessage(comptime format: []const u8, args: anytype) void {
    if (std.fmt.bufPrint(&action_message, format, args)) |written| {
        action_message_length = written.len;
    } else |_| {
        const fallback = "Action message was too long.";
        @memcpy(action_message[0..fallback.len], fallback);
        action_message_length = fallback.len;
    }
}

fn clearMessage() void {
    action_message_length = 0;
}

fn openSetup() void {
    setup_open = true;
    dvui.refresh(null, @src(), null);
}

fn refreshState() void {
    const init = app_init orelse return;
    const arena_state = if (hub_arena) |*arena| arena else return;
    _ = arena_state.reset(.retain_capacity);
    const arena = arena_state.allocator();

    const zync = control.zyncStatus(arena, init.io) catch |err| control.ServiceStatus{
        .state = std.fmt.allocPrint(
            arena,
            "unavailable ({s})",
            .{@errorName(err)},
        ) catch "unavailable",
        .detail = "",
        .installed = false,
    };
    const wg = control.wireguardStatus(arena, init.io, wg_interface) catch |err| control.WireGuardStatus{
        .interface = wg_interface,
        .present = false,
        .up = false,
        .addresses = "",
        .unit_state = std.fmt.allocPrint(
            arena,
            "unavailable ({s})",
            .{@errorName(err)},
        ) catch "unavailable",
        .unit_installed = false,
        .config = .unknown,
    };

    state = .{
        .zync_state = zync.state,
        .zync_detail = zync.detail,
        .zync_installed = zync.installed,
        .wg_interface = wg.interface,
        .wg_present = wg.present,
        .wg_up = wg.up,
        .wg_addresses = wg.addresses,
        .wg_unit_state = wg.unit_state,
        .wg_unit_installed = wg.unit_installed,
        .wg_config = wg.config,
    };
    last_refresh_ns = std.Io.Timestamp.now(init.io, .awake).nanoseconds;
}

fn maybeRefresh() void {
    if (worker_busy.load(.acquire)) return;
    const init = app_init orelse return;
    const now = std.Io.Timestamp.now(init.io, .awake).nanoseconds;
    const interval: i96 = 2 * std.time.ns_per_s;
    if (last_refresh_ns == 0 or now - last_refresh_ns >= interval) {
        refreshState();
    }
}

fn workerSetMessage(comptime format: []const u8, args: anytype) void {
    if (std.fmt.bufPrint(&worker_message, format, args)) |written| {
        worker_message_length = written.len;
    } else |_| {
        const fallback = "Action message was too long.";
        @memcpy(worker_message[0..fallback.len], fallback);
        worker_message_length = fallback.len;
    }
}

fn errorText(err: anyerror) []const u8 {
    return if (err == error.Timeout) "timed out" else @errorName(err);
}

fn finishWorker() void {
    worker_done.store(true, .release);
    if (app_window) |win| {
        dvui.refresh(win, @src(), null);
    }
}

fn runActionWorker(request: ActionRequest, init: std.process.Init) void {
    var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    switch (request) {
        .zync_start, .zync_stop, .zync_restart => {
            const action: control.ZyncAction = switch (request) {
                .zync_start => .start,
                .zync_stop => .stop,
                .zync_restart => .restart,
                else => unreachable,
            };
            const result = control.zyncAction(arena, init.io, action) catch |err| {
                workerSetMessage("Zync {s} failed: {s}", .{ @tagName(action), errorText(err) });
                finishWorker();
                return;
            };
            if (result.ok) {
                workerSetMessage("Zync {s} requested.", .{@tagName(action)});
            } else {
                const stderr = result.stderrTrimmed();
                const stdout = result.stdoutTrimmed();
                if (stderr.len > 0) {
                    workerSetMessage("Zync {s} failed: {s}", .{ @tagName(action), stderr });
                } else if (stdout.len > 0) {
                    workerSetMessage("Zync {s} failed: {s}", .{ @tagName(action), stdout });
                } else {
                    workerSetMessage("Zync {s} failed.", .{@tagName(action)});
                }
            }
        },
        .wg_start, .wg_stop => {
            const action: control.WireGuardAction = if (request == .wg_start) .start else .stop;
            const result = control.wireguardAction(arena, init.io, wg_interface, action) catch |err| {
                workerSetMessage("WireGuard {s} failed: {s}", .{
                    @tagName(action),
                    errorText(err),
                });
                finishWorker();
                return;
            };
            if (result.ok) {
                workerSetMessage("WireGuard {s} requested for {s}.", .{
                    @tagName(action),
                    wg_interface,
                });
            } else {
                const stderr = result.stderrTrimmed();
                const stdout = result.stdoutTrimmed();
                const detail = if (stderr.len > 0) stderr else stdout;
                if (std.mem.indexOf(u8, detail, "Interactive authentication required") != null or
                    std.mem.indexOf(u8, detail, "Access denied") != null)
                {
                    workerSetMessage(
                        "WireGuard {s} needs permission. Run `sudo systemctl {s} wg-quick@{s}.service`, or add a polkit rule for this unit.",
                        .{ @tagName(action), @tagName(action), wg_interface },
                    );
                } else if (std.mem.indexOf(u8, detail, "not found") != null or
                    std.mem.indexOf(u8, detail, "not loaded") != null)
                {
                    workerSetMessage(
                        "WireGuard {s} failed: wg-quick@{s}.service is missing. Install wireguard-tools and create /etc/wireguard/{s}.conf.",
                        .{ @tagName(action), wg_interface, wg_interface },
                    );
                } else if (detail.len > 0) {
                    workerSetMessage("WireGuard {s} failed: {s}", .{
                        @tagName(action),
                        detail,
                    });
                } else {
                    workerSetMessage(
                        "WireGuard {s} failed (root or polkit access is required).",
                        .{@tagName(action)},
                    );
                }
            }
        },
    }
    finishWorker();
}

fn startAction(request: ActionRequest) void {
    if (worker_busy.swap(true, .acq_rel)) return;
    const init = app_init orelse {
        worker_busy.store(false, .release);
        return;
    };
    worker_done.store(false, .release);
    const thread = std.Thread.spawn(.{}, runActionWorker, .{ request, init }) catch |err| {
        worker_busy.store(false, .release);
        setMessage("Could not start action worker: {s}", .{@errorName(err)});
        return;
    };
    thread.detach();
    switch (request) {
        .zync_start => setMessage("Starting Zync...", .{}),
        .zync_stop => setMessage("Stopping Zync...", .{}),
        .zync_restart => setMessage("Restarting Zync...", .{}),
        .wg_start => setMessage("Starting WireGuard {s}...", .{wg_interface}),
        .wg_stop => setMessage("Stopping WireGuard {s}...", .{wg_interface}),
    }
}

fn pollAction() void {
    if (!worker_busy.load(.acquire)) return;
    if (!worker_done.swap(false, .acq_rel)) return;
    const length = @min(worker_message_length, action_message.len);
    @memcpy(action_message[0..length], worker_message[0..length]);
    action_message_length = length;
    worker_busy.store(false, .release);
    refreshState();
}

fn performZyncAction(action: control.ZyncAction) void {
    if (!state.zync_installed and action != .stop) {
        openSetup();
        setMessage("Zync user service is not installed. Use Quick setup first.", .{});
        return;
    }
    startAction(switch (action) {
        .start => .zync_start,
        .stop => .zync_stop,
        .restart => .zync_restart,
    });
}

fn performWireGuardAction(action: control.WireGuardAction) void {
    if (action == .start) {
        if (!state.wg_unit_installed) {
            openSetup();
            setMessage("WireGuard dependency missing: wg-quick is not installed.", .{});
            return;
        }
        if (state.wg_config == .missing) {
            openSetup();
            setMessage("WireGuard config missing: /etc/wireguard/{s}.conf.", .{state.wg_interface});
            return;
        }
    }
    startAction(if (action == .start) .wg_start else .wg_stop);
}

fn wireguardStateLabel(present: bool, up: bool) []const u8 {
    if (!present) return "not found";
    return if (up) "up" else "down";
}

fn sectionTitle(src: std.builtin.SourceLocation, text: []const u8) void {
    dvui.label(src, "{s}", .{text}, .{
        .font = .theme(.title),
        .margin = .{ .y = 4 },
    });
}

fn warningText(
    src: std.builtin.SourceLocation,
    comptime format: []const u8,
    args: anytype,
) void {
    var buffer: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, format, args) catch return;
    var layout = dvui.textLayout(src, .{}, .{ .expand = .horizontal });
    layout.addText(text, .{ .color_text = .{ .color = dvui.Color.red } });
    layout.deinit();
}

fn setupCommands(buffer: []u8) []const u8 {
    if (state.zync_installed and state.wg_unit_installed and state.wg_config != .missing) {
        return "";
    }
    if (state.zync_installed) {
        return std.fmt.bufPrint(
            buffer,
            "sudo apt-get install wireguard-tools\n" ++
                "sudo install -d -m 0700 /etc/wireguard\n" ++
                "# Create /etc/wireguard/{s}.conf (see docs/experimental.md)\n" ++
                "sudo scripts/setup-wireguard-polkit.sh --interface {s} --user \"$USER\"\n",
            .{ state.wg_interface, state.wg_interface },
        ) catch "See docs/experimental.md for WireGuard setup.";
    }
    return std.fmt.bufPrint(
        buffer,
        "scripts/install.sh\n" ++
            "sudo apt-get install wireguard-tools\n" ++
            "sudo install -d -m 0700 /etc/wireguard\n" ++
            "# Create /etc/wireguard/{s}.conf (see docs/experimental.md)\n" ++
            "sudo scripts/setup-wireguard-polkit.sh --interface {s} --user \"$USER\"\n",
        .{ state.wg_interface, state.wg_interface },
    ) catch "See docs/experimental.md for setup.";
}

pub fn appFrame() !dvui.App.Result {
    pollAction();
    maybeRefresh();

    var root = dvui.box(@src(), .{ .dir = .vertical }, .{
        .expand = .both,
        .background = true,
        .style = .window,
        .padding = dvui.Rect.all(16),
        .margin = dvui.Rect.all(8),
    });
    defer root.deinit();

    var scroll = dvui.scrollArea(@src(), .{}, .{ .expand = .both });
    defer scroll.deinit();

    var title = dvui.textLayout(@src(), .{}, .{
        .expand = .horizontal,
        .font = .theme(.title),
    });
    title.addText("Zync Hub (experimental)", .{});
    title.deinit();

    var intro = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal });
    intro.addText("Start or stop the Zync user service and toggle a preconfigured WireGuard interface.", .{});
    intro.deinit();

    if (setup_open) {
        var panel = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .background = true,
            .padding = dvui.Rect.all(10),
            .margin = .{ .y = 6 },
        });
        defer panel.deinit();
        sectionTitle(@src(), "Quick setup");
        var steps = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal });
        if (!state.zync_installed) {
            steps.addText("Install the Zync user service with scripts/install.sh or the Debian package.\n", .{});
        }
        if (!state.wg_unit_installed or state.wg_config == .missing) {
            steps.addText("Install wireguard-tools, create /etc/wireguard/", .{});
            steps.addText(state.wg_interface, .{});
            steps.addText(".conf, then allow the hub with the polkit setup script.\n", .{});
        }
        steps.deinit();
        var command_buffer: [768]u8 = undefined;
        const commands = setupCommands(&command_buffer);
        if (commands.len > 0) {
            var command_layout = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal });
            command_layout.addText(commands, .{ .font = .theme(.mono) });
            command_layout.deinit();
            if (dvui.button(@src(), "Copy setup commands", .{}, .{})) {
                dvui.clipboardTextSet(commands);
                setMessage("Setup commands copied to clipboard.", .{});
            }
        }
        if (dvui.button(@src(), "Close quick setup", .{}, .{})) {
            setup_open = false;
            dvui.refresh(null, @src(), null);
        }
    }

    if (action_message_length > 0) {
        var message = dvui.textLayout(@src(), .{}, .{ .expand = .horizontal });
        message.addText(action_message[0..action_message_length], .{});
        message.deinit();
    }

    {
        var card = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .background = true,
            .padding = dvui.Rect.all(10),
            .margin = .{ .y = 6 },
        });
        defer card.deinit();

        sectionTitle(@src(), "Zync");
        dvui.label(@src(), "Service: {s}", .{state.zync_state}, .{});
        if (!state.zync_installed) {
            warningText(@src(), "Missing dependency: zync.service user unit is not installed.", .{});
        }
        if (state.zync_detail.len > 0) {
            dvui.label(@src(), "Detail: {s}", .{state.zync_detail}, .{});
        }
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), "Start Zync", .{}, .{})) {
            performZyncAction(.start);
        }
        if (dvui.button(@src(), "Stop Zync", .{}, .{})) {
            performZyncAction(.stop);
        }
        if (dvui.button(@src(), "Restart Zync", .{}, .{})) {
            performZyncAction(.restart);
        }
        if (!state.zync_installed) {
            if (dvui.button(@src(), "Quick setup...", .{}, .{})) {
                openSetup();
            }
        }
    }

    {
        var card = dvui.box(@src(), .{ .dir = .vertical }, .{
            .expand = .horizontal,
            .background = true,
            .padding = dvui.Rect.all(10),
            .margin = .{ .y = 6 },
        });
        defer card.deinit();

        sectionTitle(@src(), "WireGuard");
        dvui.label(@src(), "Toggles wg-quick@{s}.service.", .{state.wg_interface}, .{});
        if (!state.wg_unit_installed) {
            warningText(@src(), "Missing dependency: wireguard-tools (wg-quick@.service is not installed).", .{});
        }
        if (state.wg_config == .missing) {
            warningText(@src(), "Missing config: /etc/wireguard/{s}.conf.", .{state.wg_interface});
        }
        dvui.label(@src(), "Interface: {s} ({s})", .{
            state.wg_interface,
            wireguardStateLabel(state.wg_present, state.wg_up),
        }, .{});
        if (state.wg_addresses.len > 0) {
            dvui.label(@src(), "Addresses: {s}", .{state.wg_addresses}, .{});
        } else {
            dvui.label(@src(), "Addresses: none", .{}, .{});
        }
        dvui.label(@src(), "wg-quick service: {s}", .{state.wg_unit_state}, .{});
        var row = dvui.box(@src(), .{ .dir = .horizontal }, .{ .expand = .horizontal });
        defer row.deinit();
        if (dvui.button(@src(), "Start WireGuard", .{}, .{})) {
            performWireGuardAction(.start);
        }
        if (dvui.button(@src(), "Stop WireGuard", .{}, .{})) {
            performWireGuardAction(.stop);
        }
        if (!state.wg_unit_installed or state.wg_config == .missing) {
            if (dvui.button(@src(), "Quick setup...", .{}, .{})) {
                openSetup();
            }
        }
    }

    var footer = dvui.box(@src(), .{ .dir = .horizontal }, .{
        .expand = .horizontal,
        .margin = .{ .y = 6 },
    });
    defer footer.deinit();
    if (dvui.button(@src(), "Refresh", .{}, .{})) {
        clearMessage();
        refreshState();
    }
    if (dvui.button(@src(), "Quit", .{}, .{})) {
        return .close;
    }

    return .ok;
}
