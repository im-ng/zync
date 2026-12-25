const std = @import("std");
const builtin = @import("builtin");
const Config = @import("../config.zig").Config;
const diag = @import("../diag.zig");
const http = @import("http.zig");
const session = @import("../auth/session.zig");
const conn = @import("conn.zig");
const tls = @import("tls.zig");
const backend_mod = @import("../desktop/backend.zig");
const Slot = @import("../video/frame.zig").Slot;
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const Live = @import("../video/frame.zig").Live;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;
const InjectorRegistry = @import("../input/inject.zig").Registry;

var shutdown_requested = std.atomic.Value(bool).init(false);

pub fn requestShutdown() void {
    shutdown_requested.store(true, .release);
}

/// A listener thread is cheap until a socket is accepted, so cap active
/// connections before allocating a TLS object and a connection thread.
const max_connections = 32;

fn onSignal(_: std.posix.SIG) callconv(.c) void {
    shutdown_requested.store(true, .release);
}

fn installSignalHandlers() void {
    var action = std.posix.Sigaction{
        .handler = .{ .handler = onSignal },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(std.posix.SIG.INT, &action, null);
    std.posix.sigaction(std.posix.SIG.TERM, &action, null);
    std.posix.sigaction(std.posix.SIG.HUP, &action, null);
}
/// Bind a single exclusive listener with SO_REUSEADDR only. Zig's
/// ListenOptions.reuse_address also sets SO_REUSEPORT on POSIX, which lets two
/// zync processes share port 7731; then login and WebSocket connections can
/// land on different processes and the session cookie is rejected.
fn listenExclusive(io: std.Io, address: *const std.Io.net.IpAddress) !std.Io.net.Server {
    if (builtin.os.tag == .windows or builtin.os.tag == .macos) {
        // BSD sockets reject the Linux-style option layout used by the direct
        // call below; std's listener path is portable and keeps macOS
        // exclusive without SO_REUSEPORT.
        return address.listen(io, .{ .reuse_address = false });
    }
    var storage: std.Io.Threaded.PosixAddress = undefined;
    const addr_len = std.Io.Threaded.addressToPosix(address, &storage);
    const family = std.Io.Threaded.posixAddressFamily(address);
    const fd_rc = std.posix.system.socket(
        family,
        std.posix.SOCK.STREAM | std.posix.SOCK.CLOEXEC,
        std.posix.IPPROTO.TCP,
    );
    const fd: std.posix.fd_t = switch (std.posix.errno(fd_rc)) {
        .SUCCESS => @intCast(fd_rc),
        else => |errno_value| {
            std.debug.print("zync: listener socket failed: {s}\n", .{@tagName(errno_value)});
            return error.Unexpected;
        },
    };
    var socket = std.Io.net.Socket{ .handle = fd, .address = address.* };
    errdefer socket.close(io);

    const one: u32 = 1;
    try std.posix.setsockopt(
        fd,
        std.posix.SOL.SOCKET,
        std.posix.SO.REUSEADDR,
        std.mem.asBytes(&one),
    );
    switch (std.posix.errno(std.posix.system.bind(fd, &storage.any, addr_len))) {
        .SUCCESS => {},
        .ADDRINUSE => return error.AddressInUse,
        .ACCES => return error.AccessDenied,
        .ADDRNOTAVAIL => return error.AddressUnavailable,
        else => |errno_value| {
            std.debug.print("zync: listener bind failed: {s}\n", .{@tagName(errno_value)});
            return error.Unexpected;
        },
    }
    while (true) {
        switch (std.posix.errno(std.posix.system.listen(fd, std.Io.net.default_kernel_backlog))) {
            .SUCCESS => break,
            .INTR => continue,
            .ADDRINUSE => return error.AddressInUse,
            else => |errno_value| {
                std.debug.print("zync: listener listen failed: {s}\n", .{@tagName(errno_value)});
                return error.Unexpected;
            },
        }
    }
    return .{ .socket = socket, .options = {} };
}

const ConnectionTask = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    sessions: *session.Store,
    user: []const u8,
    peer: []u8,
    encoded: ?*EncodedSlot,
    slot: ?*Slot,
    injectors: *InjectorRegistry,
    lives: *LiveRegistry,
    width: u32,
    height: u32,
    fps: u32,
    description: []const u8,
    gate_credential_path: ?[]const u8,
    login_mode: http.LoginMode,
    transport: conn.Transport,
    thread: std.Thread = undefined,
    done: std.atomic.Value(bool) = .init(false),

    fn run(self: *ConnectionTask) void {
        conn.serve(
            self.allocator,
            self.io,
            self.sessions,
            self.user,
            self.peer,
            self.encoded,
            self.slot,
            self.injectors,
            self.lives,
            self.width,
            self.height,
            self.fps,
            self.description,
            self.gate_credential_path,
            self.login_mode,
            self.transport,
        );
        self.done.store(true, .release);
    }
};

fn reapConnections(allocator: std.mem.Allocator, tasks: *std.ArrayList(*ConnectionTask)) void {
    var index: usize = 0;
    while (index < tasks.items.len) {
        const task = tasks.items[index];
        if (task.done.load(.acquire)) {
            task.thread.join();
            allocator.destroy(task);
            _ = tasks.swapRemove(index);
        } else {
            index += 1;
        }
    }
}

fn stopConnections(
    allocator: std.mem.Allocator,
    io: std.Io,
    tasks: *std.ArrayList(*ConnectionTask),
) void {
    for (tasks.items) |task| {
        if (!task.done.load(.acquire)) {
            task.transport.shutdown(io);
        }
    }
    for (tasks.items) |task| {
        task.thread.join();
        allocator.destroy(task);
    }
    tasks.clearRetainingCapacity();
}

/// Accept loop. Each browser gets its own thread, its own socket buffers and
/// its own TLS state; only the session store is shared.
pub fn run(
    allocator: std.mem.Allocator,
    io: std.Io,
    config: Config,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,
) !void {
    return runMode(allocator, io, config, user, home, dbus_address, .portal, null, false);
}

pub const Backend = backend_mod.Backend;
pub const DirectAuth = backend_mod.DirectAuth;

/// Direct Mutter server used for the pre-login greeter and headless remote
/// user sessions. `watch_handoff` is enabled only for the greeter so it logs
/// itself out after GDM moves the remote display to the user session.
pub fn runDirect(
    allocator: std.mem.Allocator,
    io: std.Io,
    config: Config,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,
    auth: DirectAuth,
    watch_handoff: bool,
) !void {
    const credential_path: ?[]const u8 = switch (auth) {
        .pam => null,
        .credential_file => |path| path,
    };
    return runMode(
        allocator,
        io,
        config,
        user,
        home,
        dbus_address,
        .mutter,
        credential_path,
        watch_handoff,
    );
}

fn loginMode(backend: Backend, gate_credential_path: ?[]const u8) http.LoginMode {
    if (gate_credential_path != null) return .prelogin_passkey;
    if (backend == .mutter) return .after_prelogin;
    return .local;
}

fn runMode(
    allocator: std.mem.Allocator,
    io: std.Io,
    config: Config,
    user: []const u8,
    home: []const u8,
    dbus_address: ?[]const u8,
    backend: Backend,
    gate_credential_path: ?[]const u8,
    watch_handoff: bool,
) !void {
    const login_mode = loginMode(backend, gate_credential_path);
    diag.set(config.debug);
    var address = try std.Io.net.IpAddress.resolve(io, config.listen, config.port);
    var listener = listenExclusive(io, &address) catch |err| {
        if (err == error.AddressInUse) {
            std.debug.print(
                "zync: port {d} is already in use; stop the other zync process/service or use --port\n",
                .{config.port},
            );
        }
        return err;
    };
    defer listener.deinit(io);

    var tls_context: ?*tls.SSL_CTX = null;
    if (!config.insecure_http) {
        const cert = try expandPath(allocator, config.cert, home);
        defer allocator.free(cert);
        const key = try expandPath(allocator, config.key, home);
        defer allocator.free(key);
        tls_context = try tls.createContext(allocator, io, cert, key);
    }
    defer {
        if (tls_context) |context| {
            tls.destroyContext(context);
        }
    }

    var sessions = session.Store.init(allocator, io);
    defer sessions.deinit();

    var slot = Slot.init(allocator, io);
    defer slot.deinit();
    var encoded_slot = try EncodedSlot.init(allocator, io, config.max_bitrate);
    defer encoded_slot.deinit();
    var desktop_manager = backend_mod.Manager.init(allocator, io);
    defer desktop_manager.deinit();
    installSignalHandlers();
    var injectors = InjectorRegistry{};
    var lives = LiveRegistry{};
    var connections = std.ArrayList(*ConnectionTask).empty;
    defer connections.deinit(allocator);
    defer stopConnections(allocator, io, &connections);

    try desktop_manager.start(.{
        .allocator = allocator,
        .io = io,
        .slot = &slot,
        .encoded = &encoded_slot,
        .injectors = &injectors,
        .lives = &lives,
        .dbus_address = dbus_address,
        .home = home,
        .config = config,
        .backend = backend,
        .watch_handoff = watch_handoff,
        .shutdown = &shutdown_requested,
    });

    const out = std.Io.File.stdout();
    var line: [160]u8 = undefined;
    const mode: []const u8 = if (tls_context != null) "HTTPS" else "plain HTTP, loopback only";
    try out.writeStreamingAll(io, try std.fmt.bufPrint(
        &line,
        "zync: listening on {s}:{d} ({s})\n",
        .{ config.listen, config.port, mode },
    ));

    var connection_limit_logged = false;
    while (!shutdown_requested.load(.acquire)) {
        reapConnections(allocator, &connections);
        if (connections.items.len < max_connections) {
            connection_limit_logged = false;
        }
        var poll_fds = [_]std.posix.pollfd{.{
            .fd = listener.socket.handle,
            .events = std.posix.POLL.IN,
            .revents = 0,
        }};
        // Poll with a timeout so SIGINT/SIGTERM stops the loop promptly;
        // std.Io's accept retries EINTR internally and would otherwise block.
        const ready = std.posix.poll(&poll_fds, 100) catch |err| {
            std.debug.print("zync: listener poll failed: {s}\n", .{@errorName(err)});
            std.Io.sleep(io, std.Io.Duration.fromMilliseconds(50), .awake) catch break;
            continue;
        };
        if (ready == 0) {
            continue;
        }
        const stream = listener.accept(io) catch |err| {
            if (shutdown_requested.load(.acquire)) {
                break;
            }
            std.debug.print("zync: accept failed: {s}\n", .{@errorName(err)});
            continue;
        };
        if (connections.items.len >= max_connections) {
            stream.close(io);
            if (!connection_limit_logged) {
                std.debug.print("zync: connection limit reached ({d})\n", .{max_connections});
                connection_limit_logged = true;
            }
            continue;
        }
        var peer_buffer: [80]u8 = undefined;
        var peer_writer = std.Io.Writer.fixed(&peer_buffer);
        stream.socket.address.format(&peer_writer) catch {
            @memcpy(peer_buffer[0..9], "unknown:0");
            peer_writer.end = 9;
        };
        const peer = try allocator.dupe(u8, peer_buffer[0..peer_writer.end]);

        var transport: conn.Transport = undefined;
        if (tls_context) |context| {
            const connection = tls.Connection.init(allocator, io, context, stream) catch |err| {
                std.debug.print("zync: TLS setup failed: {s}\n", .{@errorName(err)});
                allocator.free(peer);
                stream.close(io);
                continue;
            };
            transport = .{ .tls = connection };
        } else {
            transport = .{ .plain = stream };
        }

        const info = desktop_manager.info();
        const width = info.width;
        const height = info.height;
        const fps = info.fps;
        const description = info.description;

        try connections.ensureUnusedCapacity(allocator, 1);
        const task = try allocator.create(ConnectionTask);
        task.* = .{
            .allocator = allocator,
            .io = io,
            .sessions = &sessions,
            .user = user,
            .peer = peer,
            .encoded = &encoded_slot,
            .slot = &slot,
            .injectors = &injectors,
            .lives = &lives,
            .width = width,
            .height = height,
            .fps = fps,
            .description = description,
            .gate_credential_path = gate_credential_path,
            .login_mode = login_mode,
            .transport = transport,
        };
        task.thread = std.Thread.spawn(.{}, ConnectionTask.run, .{task}) catch |err| {
            std.debug.print("zync: could not start connection thread: {s}\n", .{@errorName(err)});
            allocator.destroy(task);
            allocator.free(peer);
            switch (transport) {
                .plain => |s| s.close(io),
                .tls => |c| c.deinit(),
            }
            continue;
        };
        connections.appendAssumeCapacity(task);
    }

    std.debug.print("zync: shutting down\n", .{});
}

fn expandPath(allocator: std.mem.Allocator, path: []const u8, home: []const u8) ![]u8 {
    if (std.mem.startsWith(u8, path, "~/")) {
        return std.fs.path.join(allocator, &.{ home, path[2..] });
    }
    return allocator.dupe(u8, path);
}
