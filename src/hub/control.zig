//! Pure-ish command helpers for the experimental Zync Hub control panel.
//! Every allocation is made with the caller's allocator; the hub passes an
//! arena owner and resets it on each status refresh.

const std = @import("std");

pub const CommandResult = struct {
    ok: bool,
    stdout: []u8,
    stderr: []u8,

    pub fn stdoutTrimmed(self: CommandResult) []const u8 {
        return std.mem.trim(u8, self.stdout, " \t\r\n");
    }

    pub fn stderrTrimmed(self: CommandResult) []const u8 {
        return std.mem.trim(u8, self.stderr, " \t\r\n");
    }
};

const command_timeout: std.Io.Timeout = .{
    .duration = .{
        .raw = std.Io.Duration.fromSeconds(10),
        .clock = .awake,
    },
};

pub fn runCommand(
    allocator: std.mem.Allocator,
    io: std.Io,
    argv: []const []const u8,
) !CommandResult {
    const result = try std.process.run(allocator, io, .{
        .argv = argv,
        .stdout_limit = .limited(64 * 1024),
        .stderr_limit = .limited(64 * 1024),
        .timeout = command_timeout,
    });
    return .{
        .ok = result.term.success(),
        .stdout = result.stdout,
        .stderr = result.stderr,
    };
}

pub const ServiceStatus = struct {
    state: []const u8,
    detail: []const u8,
    installed: bool,
};

pub fn zyncStatus(
    allocator: std.mem.Allocator,
    io: std.Io,
) !ServiceStatus {
    const result = try runCommand(allocator, io, &.{
        "systemctl", "--user", "is-active", "zync.service",
    });
    const stdout = result.stdoutTrimmed();
    const stderr = result.stderrTrimmed();
    const load = runCommand(allocator, io, &.{
        "systemctl", "--user", "show", "-p", "LoadState", "--value", "zync.service",
    }) catch null;
    const installed = if (load) |l|
        !std.mem.eql(u8, l.stdoutTrimmed(), "not-found")
    else
        false;
    return .{
        .state = if (stdout.len > 0)
            stdout
        else if (result.ok)
            "active"
        else
            "unknown",
        .detail = stderr,
        .installed = installed,
    };
}

pub const ZyncAction = enum {
    start,
    stop,
    restart,
};

fn verb(action: ZyncAction) []const u8 {
    return switch (action) {
        .start => "start",
        .stop => "stop",
        .restart => "restart",
    };
}

pub fn zyncAction(
    allocator: std.mem.Allocator,
    io: std.Io,
    action: ZyncAction,
) !CommandResult {
    const argv = [_][]const u8{
        "systemctl", "--user", verb(action), "zync.service",
    };
    return runCommand(allocator, io, &argv);
}

pub const ConfigState = enum {
    present,
    missing,
    unknown,
};

pub const WireGuardStatus = struct {
    interface: []const u8,
    present: bool,
    up: bool,
    addresses: []const u8,
    unit_state: []const u8,
    unit_installed: bool,
    config: ConfigState,
};

pub const WireGuardAction = enum {
    start,
    stop,
};

pub fn wireguardStatus(
    allocator: std.mem.Allocator,
    io: std.Io,
    interface: []const u8,
) !WireGuardStatus {
    const link_argv = [_][]const u8{
        "ip", "-o", "link", "show", "dev", interface,
    };
    const link = runCommand(allocator, io, &link_argv) catch |err| {
        return .{
            .interface = interface,
            .present = false,
            .up = false,
            .addresses = "",
            .unit_state = std.fmt.allocPrint(
                allocator,
                "unavailable ({s})",
                .{@errorName(err)},
            ) catch "unavailable",
            .unit_installed = false,
            .config = configPresence(allocator, io, interface),
        };
    };
    const present = link.ok;
    const up = present and linkFlagsUp(link.stdoutTrimmed());
    var addresses: []const u8 = "";
    if (present) {
        const addr_argv = [_][]const u8{
            "ip", "-4", "-o", "addr", "show", "dev", interface,
        };
        if (runCommand(allocator, io, &addr_argv)) |addr| {
            if (addr.ok) {
                addresses = parseIpv4Addresses(allocator, addr.stdoutTrimmed()) catch "";
            }
        } else |_| {}
    }

    const unit_name = try std.fmt.allocPrint(
        allocator,
        "wg-quick@{s}.service",
        .{interface},
    );
    const load_argv = [_][]const u8{
        "systemctl", "show", "-p", "LoadState", "--value", unit_name,
    };
    var unit_state: []const u8 = "unknown";
    var unit_installed = false;
    const load = runCommand(allocator, io, &load_argv) catch null;
    if (load) |l| {
        const load_state = l.stdoutTrimmed();
        if (std.mem.eql(u8, load_state, "not-found")) {
            unit_state = "not installed";
        } else {
            unit_installed = true;
            const unit_argv = [_][]const u8{ "systemctl", "is-active", unit_name };
            const unit = runCommand(allocator, io, &unit_argv) catch null;
            unit_state = if (unit) |u| blk: {
                const stdout = u.stdoutTrimmed();
                break :blk if (stdout.len > 0)
                    stdout
                else if (u.ok)
                    "active"
                else
                    "unknown";
            } else "unknown";
        }
    }

    return .{
        .interface = interface,
        .present = present,
        .up = up,
        .addresses = addresses,
        .unit_state = unit_state,
        .unit_installed = unit_installed,
        .config = configPresence(allocator, io, interface),
    };
}

fn configPresence(
    allocator: std.mem.Allocator,
    io: std.Io,
    interface: []const u8,
) ConfigState {
    const path = std.fmt.allocPrint(allocator, "/etc/wireguard/{s}.conf", .{interface}) catch return .unknown;
    std.Io.Dir.cwd().access(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return .missing,
        error.AccessDenied => return .unknown,
        else => return .unknown,
    };
    return .present;
}

pub fn wireguardAction(
    allocator: std.mem.Allocator,
    io: std.Io,
    interface: []const u8,
    action: WireGuardAction,
) !CommandResult {
    const unit_name = try std.fmt.allocPrint(
        allocator,
        "wg-quick@{s}.service",
        .{interface},
    );
    const argv = [_][]const u8{
        "systemctl",
        "--no-ask-password",
        switch (action) {
            .start => "start",
            .stop => "stop",
        },
        unit_name,
    };
    return runCommand(allocator, io, &argv);
}

pub fn linkFlagsUp(output: []const u8) bool {
    const start = std.mem.indexOfScalar(u8, output, '<') orelse return false;
    const rest = output[start + 1 ..];
    const end = std.mem.indexOfScalar(u8, rest, '>') orelse return false;
    var flags = std.mem.tokenizeScalar(u8, rest[0..end], ',');
    while (flags.next()) |flag| {
        if (std.mem.eql(u8, flag, "UP")) return true;
    }
    return false;
}

pub fn parseIpv4Addresses(
    allocator: std.mem.Allocator,
    output: []const u8,
) ![]const u8 {
    var addresses = std.ArrayList([]const u8).empty;
    defer addresses.deinit(allocator);
    var lines = std.mem.splitScalar(u8, output, '\n');
    while (lines.next()) |line| {
        var tokens = std.mem.tokenizeAny(u8, line, " \t\r");
        while (tokens.next()) |token| {
            if (!std.mem.eql(u8, token, "inet")) continue;
            if (tokens.next()) |address| {
                try addresses.append(allocator, address);
            }
        }
    }
    return std.mem.join(allocator, ", ", addresses.items);
}

test "link flags detect an up interface" {
    try std.testing.expect(linkFlagsUp(
        "5: wg0: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1420 qdisc noqueue state UNKNOWN",
    ));
    try std.testing.expect(!linkFlagsUp(
        "5: wg0: <POINTOPOINT,NOARP> mtu 1420 qdisc noqueue state DOWN",
    ));
    try std.testing.expect(!linkFlagsUp("not ip output"));
}

test "parse ipv4 addresses from ip output" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text =
        "5: wg0    inet 10.8.0.1/24 scope global wg0\\       valid_lft forever preferred_lft forever\n" ++
        "5: wg0    inet 10.9.0.1/24 scope global secondary wg0\n";
    const addresses = try parseIpv4Addresses(arena.allocator(), text);
    try std.testing.expectEqualStrings("10.8.0.1/24, 10.9.0.1/24", addresses);
}
