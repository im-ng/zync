const std = @import("std");
const builtin = @import("builtin");
const Config = @import("../config.zig").Config;
const diag = @import("../diag.zig");
const http = @import("http.zig");
const session = @import("../auth/session.zig");
const conn = @import("conn.zig");
const tls = @import("tls.zig");
const dbus = @import("../desktop/dbus.zig");
const portal_mod = @import("../desktop/portal.zig");
const mutter_mod = @import("../desktop/mutter.zig");
const handoff_mod = @import("../desktop/handoff.zig");
const pw = @import("../desktop/pipewire.zig");
const tray = @import("../desktop/tray.zig");
const Slot = @import("../video/frame.zig").Slot;
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const Live = @import("../video/frame.zig").Live;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;
const Injector = @import("../input/inject.zig").Injector;
const InjectorRegistry = @import("../input/inject.zig").Registry;
const Codec = @import("../video/codec.zig").Encoder;

var shutdown_requested = std.atomic.Value(bool).init(false);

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
const encoder = @import("../video/encoder.zig");

pub const Backend = enum {
    portal,
    mutter,
};

const Desktop = struct {
    allocator: std.mem.Allocator,
    backend: Backend,
    /// GNOME pauses the portal PipeWire stream when the D-Bus client that
    /// created the session disconnects, so the bus must stay open.
    bus: *dbus.Connection,
    session_path: []u8,
    mutter_session: ?mutter_mod.Session = null,
    injector: *Injector,
    injector_thread: std.Thread,
    encoder: *Codec,
    capture: pw.Capture,
    frame_filter: ExpectedFrameSink,
    loop: encoder.Loop,
    thread: std.Thread,
    description: []u8,
    /// Published to browser connections once capture is live.
    live: Live,

    fn deinit(self: *Desktop) void {
        self.capture.stop();
        self.loop.stop.store(true, .release);
        self.thread.join();
        self.injector.deinit();
        self.injector_thread.join();
        self.allocator.destroy(self.injector);
        // Tell the portal the session is finished before closing the bus.
        // Without this GNOME keeps the screen-sharing session alive after
        // zync exits.
        if (self.backend == .portal) {
            portal_mod.closeSessionOn(self.bus, self.session_path);
        }
        if (self.mutter_session) |*mutter_session| {
            mutter_session.deinit();
        }
        self.bus.deinit();
        self.encoder.deinit();
        self.allocator.destroy(self.encoder);
        self.allocator.destroy(self.bus);
        self.allocator.free(self.session_path);
        self.allocator.free(self.description);
        self.allocator.destroy(self);
    }
};

fn onFrame(user: *anyopaque, frame: pw.Frame) void {
    // No Zig debug printing here: this runs on PipeWire's C thread, which
    // has no Zig thread-local state for the logging writer.
    const slot: *Slot = @ptrCast(@alignCast(user));
    slot.publish(
        frame.pixels,
        frame.stride,
        frame.width,
        frame.height,
        frame.format,
        frame.pts_ns,
    ) catch return;
}

fn onViewerActive(user: *anyopaque, active: bool) void {
    const capture: *pw.Capture = @ptrCast(@alignCast(user));
    capture.setActive(active);
}

/// Mutter can deliver a frame at a different geometry while a virtual output
/// is being created or renegotiated. The encoder geometry is fixed from the
/// configured size, so discard any mismatched frame rather than encoding it
/// at the wrong dimensions.
const ExpectedFrameSink = struct {
    slot: *Slot,
    width: u32,
    height: u32,
};

fn onMutterFrame(user: *anyopaque, frame: pw.Frame) void {
    const sink: *ExpectedFrameSink = @ptrCast(@alignCast(user));
    if (frame.width != sink.width or frame.height != sink.height) {
        return;
    }
    onFrame(sink.slot, frame);
}

/// Coordinates the capture startup thread with server shutdown. The capture
/// thread publishes the bus while it waits for the portal dialog so shutdown
/// can cancel that wait before joining the thread.
const CaptureControl = struct {
    io: std.Io,
    mutex: std.Io.Mutex = .init,
    desktop: ?*Desktop = null,
    startup_bus: ?*dbus.Connection = null,
    cancelled: bool = false,

    const Info = struct {
        width: u32 = 0,
        height: u32 = 0,
        fps: u32 = 30,
        description: []const u8 = "",
    };

    fn registerStartup(self: *CaptureControl, bus: *dbus.Connection) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.cancelled) {
            bus.cancel();
            return false;
        }
        self.startup_bus = bus;
        return true;
    }

    fn clearStartup(self: *CaptureControl, bus: *dbus.Connection) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.startup_bus == bus) {
            self.startup_bus = null;
        }
    }

    fn publish(self: *CaptureControl, desktop: *Desktop) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.startup_bus == desktop.bus) {
            self.startup_bus = null;
        }
        if (self.cancelled) {
            return false;
        }
        self.desktop = desktop;
        return true;
    }

    fn cancelStartup(self: *CaptureControl) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.cancelled = true;
        if (self.startup_bus) |bus| {
            bus.cancel();
            self.startup_bus = null;
        }
    }

    fn takeDesktop(self: *CaptureControl) ?*Desktop {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const desktop = self.desktop;
        self.desktop = null;
        return desktop;
    }

    fn info(self: *CaptureControl) Info {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const desktop = self.desktop orelse return .{};
        return .{
            .width = desktop.loop.width,
            .height = desktop.loop.height,
            .fps = desktop.loop.fps,
            .description = desktop.description,
        };
    }
};

const InjectorSetup = struct {
    width: u32,
    height: u32,
    node_id: u32,
    fd: ?i32 = null,
    session_path: []u8,
    injector: *Injector,
    injector_thread: std.Thread,
    mutter_session: ?mutter_mod.Session = null,

    fn deinit(self: *InjectorSetup, allocator: std.mem.Allocator) void {
        self.injector.deinit();
        self.injector_thread.join();
        allocator.destroy(self.injector);
        if (self.fd) |fd| {
            _ = std.os.linux.close(fd);
        }
        if (self.mutter_session) |*mutter_session| {
            mutter_session.deinit();
        }
        allocator.free(self.session_path);
    }
};

fn preparePortalInjector(
    allocator: std.mem.Allocator,
    io: std.Io,
    bus: *dbus.Connection,
    home: []const u8,
) !InjectorSetup {
    var portal = portal_mod.Portal.init(allocator, io, bus, home) catch |err| {
        if (err != error.Cancelled) {
            std.debug.print("zync: portal unavailable: {s}\n", .{@errorName(err)});
        }
        return err;
    };
    defer portal.deinit();
    portal.startSession() catch |err| {
        if (err != error.Cancelled) {
            std.debug.print(
                "zync: portal session failed: {s} ({s})\n",
                .{ @errorName(err), bus.last_error },
            );
        }
        return err;
    };
    errdefer portal.closeSession();
    std.debug.print("zync: portal session started (restore token used: {s})\n", .{
        if (portal.used_restore_token) "yes" else "no",
    });
    if (portal.streams.len == 0) {
        std.debug.print("zync: portal session returned no streams\n", .{});
        return error.MissingStream;
    }
    const stream = portal.streams[0];
    const fd = portal.openPipeWireRemote() catch |err| {
        if (err != error.Cancelled) {
            std.debug.print("zync: PipeWire fd failed: {s}\n", .{@errorName(err)});
        }
        return err;
    };
    var fd_owned = true;
    errdefer if (fd_owned) {
        _ = std.os.linux.close(fd);
    };

    const session_path = try allocator.dupe(u8, portal.session_path);
    errdefer allocator.free(session_path);
    const injector = try allocator.create(Injector);
    // NotifyPointerMotionAbsolute addresses the stream by its PipeWire node
    // id, not by an array index. Passing 0 here silently sent the pointer to
    // a nonexistent stream, so absolute motion never moved the cursor.
    injector.* = Injector.init(
        allocator,
        io,
        bus,
        session_path,
        stream.node_id,
        stream.width,
        stream.height,
    );
    const injector_thread = std.Thread.spawn(.{}, Injector.run, .{injector}) catch |err| {
        if (err != error.Cancelled) {
            std.debug.print("zync: input thread failed: {s}\n", .{@errorName(err)});
        }
        injector.deinit();
        allocator.destroy(injector);
        return err;
    };
    fd_owned = false;
    return .{
        .width = stream.width,
        .height = stream.height,
        .node_id = stream.node_id,
        .fd = fd,
        .session_path = session_path,
        .injector = injector,
        .injector_thread = injector_thread,
    };
}

fn prepareMutterInjector(
    allocator: std.mem.Allocator,
    io: std.Io,
    bus: *dbus.Connection,
    width: u32,
    height: u32,
) !InjectorSetup {
    // Mutter's virtual screen cast defaults to 1280x720 unless the PipeWire
    // consumer offers a fixed format size; the capture stream negotiates the
    // configured size, which makes Mutter create the virtual output at it.
    var mutter_session = mutter_mod.Session.init(allocator, io, bus, width, height) catch |err| {
        std.debug.print("zync: Mutter greeter session failed: {s} ({s})\n", .{
            @errorName(err),
            bus.last_error,
        });
        return err;
    };
    errdefer mutter_session.deinit();
    std.debug.print(
        "zync: greeter session started: remote={s} stream={s} node={d} size={d}x{d}\n",
        .{
            mutter_session.rd_path,
            mutter_session.stream_path,
            mutter_session.node_id,
            width,
            height,
        },
    );

    const session_path = try allocator.dupe(u8, mutter_session.rd_path);
    errdefer allocator.free(session_path);
    const injector = try allocator.create(Injector);
    injector.* = Injector.initMutter(
        allocator,
        io,
        bus,
        session_path,
        mutter_session.stream_path,
        width,
        height,
    );
    const injector_thread = std.Thread.spawn(.{}, Injector.run, .{injector}) catch |err| {
        if (err != error.Cancelled) {
            std.debug.print("zync: input thread failed: {s}\n", .{@errorName(err)});
        }
        injector.deinit();
        allocator.destroy(injector);
        return err;
    };
    return .{
        .width = width,
        .height = height,
        .node_id = mutter_session.node_id,
        .fd = null,
        .session_path = session_path,
        .injector = injector,
        .injector_thread = injector_thread,
        .mutter_session = mutter_session,
    };
}

fn startDesktop(
    allocator: std.mem.Allocator,
    io: std.Io,
    slot: *Slot,
    encoded: *EncodedSlot,
    control: *CaptureControl,
    address: []const u8,
    home: []const u8,
    config: Config,
    backend: Backend,
) !*Desktop {
    const bus = try allocator.create(dbus.Connection);
    errdefer allocator.destroy(bus);
    bus.* = dbus.Connection.connect(allocator, io, address) catch |err| {
        if (err != error.Cancelled) {
            std.debug.print("zync: desktop capture unavailable: {s}\n", .{@errorName(err)});
        }
        return err;
    };
    errdefer bus.deinit();
    if (!control.registerStartup(bus)) {
        return error.Cancelled;
    }
    errdefer control.clearStartup(bus);

    var setup = switch (backend) {
        .portal => try preparePortalInjector(allocator, io, bus, home),
        .mutter => try prepareMutterInjector(allocator, io, bus, config.width, config.height),
    };
    errdefer setup.deinit(allocator);
    const stream_width = setup.width;
    const stream_height = setup.height;

    const video_encoder = try allocator.create(Codec);
    errdefer allocator.destroy(video_encoder);
    video_encoder.* = Codec.init(
        allocator,
        stream_width,
        stream_height,
        config.fps,
        config.max_bitrate,
        config.gpu,
        config.video,
    ) catch |err| {
        std.debug.print("zync: encoder init failed: {s}\n", .{@errorName(err)});
        return err;
    };
    errdefer video_encoder.deinit();
    const desktop = try allocator.create(Desktop);
    errdefer allocator.destroy(desktop);
    desktop.* = .{
        .allocator = allocator,
        .backend = backend,
        .bus = bus,
        .session_path = setup.session_path,
        .mutter_session = setup.mutter_session,
        .injector = setup.injector,
        .injector_thread = setup.injector_thread,
        .encoder = video_encoder,
        .capture = .{},
        .frame_filter = .{
            .slot = slot,
            .width = stream_width,
            .height = stream_height,
        },
        .loop = .{
            .allocator = allocator,
            .io = io,
            .slot = slot,
            .encoded = encoded,
            .encoder = video_encoder,
            .width = stream_width,
            .height = stream_height,
            .fps = config.fps,
            .bitrate_kbps = config.max_bitrate,
        },
        .thread = undefined,
        .description = &.{},
        .live = .{
            .encoded = encoded,
            .description = &.{},
            .width = stream_width,
            .height = stream_height,
            .fps = config.fps,
            .frame_capacity = encoded.frame_capacity,
            .tiles = config.video == .tiles,
            .vp9 = config.video == .vp9,
            .vp8 = config.video == .vp8,
            .force_keyframe = &video_encoder.force_keyframe,
        },
    };
    var capture_started = false;
    errdefer if (capture_started) {
        desktop.capture.stop();
    };
    // C keeps a pointer to `desktop.capture`, so it must be started only after
    // the Desktop allocation is in its final, stable location.
    // Keep the portal request at the display rate even when the encoder target
    // is lower; Mutter's frame limiter does better at its maximum rate.
    const capture_fps = @max(config.fps, 60);
    if (backend == .portal) {
        const fd = setup.fd.?;
        setup.fd = null;
        pw.Capture.start(
            fd,
            null,
            setup.node_id,
            stream_width,
            stream_height,
            capture_fps,
            .{ .user = slot, .on_frame = onFrame },
            &desktop.capture,
        ) catch |err| {
            std.debug.print("zync: PipeWire start failed: {s}\n", .{@errorName(err)});
            return err;
        };
    } else {
        pw.Capture.startDirect(
            null,
            setup.node_id,
            stream_width,
            stream_height,
            capture_fps,
            .{ .user = &desktop.frame_filter, .on_frame = onMutterFrame },
            &desktop.capture,
        ) catch |err| {
            std.debug.print("zync: PipeWire start failed: {s}\n", .{@errorName(err)});
            return err;
        };
    }
    capture_started = true;
    slot.setActiveHook(&desktop.capture, onViewerActive);
    if (slot.viewerCount() == 0) {
        desktop.capture.setActive(false);
    }
    desktop.description = video_encoder.decoderDescription() catch |err| {
        std.debug.print("zync: encoder setup failed: {s}\n", .{@errorName(err)});
        return err;
    };
    errdefer allocator.free(desktop.description);
    desktop.live.description = desktop.description;
    if (slot.viewerCount() == 0) {
        video_encoder.release();
    }
    desktop.thread = std.Thread.spawn(.{}, encoder.Loop.run, .{&desktop.loop}) catch |err| {
        std.debug.print("zync: encoder thread failed: {s}\n", .{@errorName(err)});
        return err;
    };
    return desktop;
}

fn captureTask(
    allocator: std.mem.Allocator,
    io: std.Io,
    slot: *Slot,
    encoded: *EncodedSlot,
    control: *CaptureControl,
    injectors: *InjectorRegistry,
    lives: *LiveRegistry,
    address: []const u8,
    home: []const u8,
    config: Config,
    backend: Backend,
) void {
    const desktop = startDesktop(
        allocator,
        io,
        slot,
        encoded,
        control,
        address,
        home,
        config,
        backend,
    ) catch return;
    if (!control.publish(desktop)) {
        // Shutdown began while startup was finishing; do not publish state
        // that the server is already tearing down.
        desktop.deinit();
        return;
    }
    // Browser connections may already exist and have been waiting for input
    // and video; publish the injector and the video stream config.
    injectors.set(desktop.injector);
    lives.set(&desktop.live);
    std.debug.print("zync: live desktop capture ready\n", .{});
}

/// Bind a single exclusive listener with SO_REUSEADDR only. Zig's
/// ListenOptions.reuse_address also sets SO_REUSEPORT on POSIX, which lets two
/// zync processes share port 7731; then login and WebSocket connections can
/// land on different processes and the session cookie is rejected.
fn listenExclusive(io: std.Io, address: *const std.Io.net.IpAddress) !std.Io.net.Server {
    if (builtin.os.tag == .windows) {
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
        else => return error.Unexpected,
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
        else => return error.Unexpected,
    }
    while (true) {
        switch (std.posix.errno(std.posix.system.listen(fd, std.Io.net.default_kernel_backlog))) {
            .SUCCESS => break,
            .INTR => continue,
            .ADDRINUSE => return error.AddressInUse,
            else => return error.Unexpected,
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

pub const DirectAuth = union(enum) {
    pam,
    credential_file: []const u8,
};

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
    installSignalHandlers();
    var control = CaptureControl{ .io = io };
    var capture_thread: ?std.Thread = null;
    var injectors = InjectorRegistry{};
    var lives = LiveRegistry{};
    var tray_task: ?*tray.Task = null;
    var tray_url: ?[]u8 = null;
    var tray_icon: ?[]u8 = null;
    defer {
        if (tray_task) |task| {
            task.stopAndJoin();
        }
        if (tray_url) |url| {
            allocator.free(url);
        }
        if (tray_icon) |icon| {
            allocator.free(icon);
        }
    }
    defer {
        control.cancelStartup();
        if (capture_thread) |thread| {
            thread.join();
        }
        injectors.set(null);
        lives.set(null);
        if (control.takeDesktop()) |desktop| {
            desktop.deinit();
        }
    }
    var connections = std.ArrayList(*ConnectionTask).empty;
    defer connections.deinit(allocator);
    defer stopConnections(allocator, io, &connections);

    var handoff_stop = std.atomic.Value(bool).init(false);
    var handoff_thread: ?std.Thread = null;
    defer {
        handoff_stop.store(true, .release);
        if (handoff_thread) |thread| {
            thread.join();
        }
    }
    if (watch_handoff) {
        if (dbus_address) |session_bus_address| {
            handoff_thread = std.Thread.spawn(.{}, handoff_mod.watch, .{
                std.heap.page_allocator,
                io,
                session_bus_address,
                &handoff_stop,
            }) catch |err| blk: {
                std.debug.print("zync: handoff monitor thread failed: {s}\n", .{@errorName(err)});
                break :blk null;
            };
        }
    }

    // The portal dialog waits for a person, so capture setup runs in its own
    // thread. The listener is already up and serves the test picture until
    // the session has been granted.
    if (dbus_address) |bus_address| {
        capture_thread = std.Thread.spawn(.{}, captureTask, .{
            allocator,
            io,
            &slot,
            &encoded_slot,
            &control,
            &injectors,
            &lives,
            bus_address,
            home,
            config,
            backend,
        }) catch |err| {
            std.debug.print("zync: capture thread failed: {s}\n", .{@errorName(err)});
            return;
        };
    }

    const out = std.Io.File.stdout();
    var line: [160]u8 = undefined;
    const mode: []const u8 = if (tls_context != null) "HTTPS" else "plain HTTP, loopback only";
    try out.writeStreamingAll(io, try std.fmt.bufPrint(
        &line,
        "zync: listening on {s}:{d} ({s})\n",
        .{ config.listen, config.port, mode },
    ));

    // The greeter runs before any user GNOME session and has no tray. Both the
    // normal portal backend and the logged-in remote pre-login user session
    // (direct backend, watch_handoff=false) can show a tray icon.
    if (backend == .portal or !watch_handoff) {
        if (dbus_address) |bus_address| {
            if (publicUrl(allocator, io, config)) |url| {
                tray_url = url;
                if (findIconPath(allocator, io, home)) |icon| {
                    tray_icon = icon;
                }
                tray_task = tray.start(.{
                    .allocator = allocator,
                    .io = io,
                    .dbus_address = bus_address,
                    .url = url,
                    .icon_path = tray_icon orelse "",
                    .stop = &shutdown_requested,
                });
                if (tray_task == null) {
                    allocator.free(url);
                    tray_url = null;
                    if (tray_icon) |icon| {
                        allocator.free(icon);
                        tray_icon = null;
                    }
                }
            } else |err| {
                std.debug.print("zync: could not build tray URL: {s}\n", .{@errorName(err)});
            }
        }
    }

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

        const info = control.info();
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

fn hostnameFallback(allocator: std.mem.Allocator) ?[]u8 {
    var buffer: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const name = std.posix.gethostname(&buffer) catch return null;
    if (name.len == 0) {
        return null;
    }
    return allocator.dupe(u8, name) catch null;
}

fn detectLanAddress(allocator: std.mem.Allocator, io: std.Io) ?[]u8 {
    const result = std.process.run(allocator, io, .{
        .argv = &.{ "hostname", "-I" },
        .stdout_limit = .limited(256),
        .stderr_limit = .limited(256),
    }) catch |err| {
        std.debug.print("zync: could not query LAN address: {s}\n", .{@errorName(err)});
        return hostnameFallback(allocator);
    };
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    var tokens = std.mem.tokenizeAny(u8, result.stdout, " \t\r\n");
    var first: ?[]const u8 = null;
    while (tokens.next()) |token| {
        if (token.len == 0) {
            continue;
        }
        if (std.mem.indexOfScalar(u8, token, ':') == null) {
            return allocator.dupe(u8, token) catch null;
        }
        if (first == null) {
            first = token;
        }
    }
    if (first) |token| {
        return allocator.dupe(u8, token) catch null;
    }
    return hostnameFallback(allocator);
}

fn publicUrl(
    allocator: std.mem.Allocator,
    io: std.Io,
    config: Config,
) ![]u8 {
    const scheme: []const u8 = if (config.insecure_http) "http" else "https";
    var host: []const u8 = config.listen;
    var owned: ?[]u8 = null;
    if (std.mem.eql(u8, host, "0.0.0.0") or
        std.mem.eql(u8, host, "::") or host.len == 0)
    {
        owned = detectLanAddress(allocator, io);
        host = owned orelse "localhost";
    }
    defer if (owned) |value| allocator.free(value);
    if (std.mem.indexOfScalar(u8, host, ':') != null and host[0] != '[') {
        return std.fmt.allocPrint(
            allocator,
            "{s}://[{s}]:{d}",
            .{ scheme, host, config.port },
        );
    }
    return std.fmt.allocPrint(
        allocator,
        "{s}://{s}:{d}",
        .{ scheme, host, config.port },
    );
}

fn findIconPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
) ?[]u8 {
    const home_icon = std.fs.path.join(
        allocator,
        &.{ home, ".local/share/icons/hicolor/128x128/apps/zync.png" },
    ) catch null;
    if (home_icon) |path| {
        if (iconExists(io, path)) {
            return path;
        }
        allocator.free(path);
    }
    const system_icon = "/usr/share/icons/hicolor/128x128/apps/zync.png";
    if (iconExists(io, system_icon)) {
        return allocator.dupe(u8, system_icon) catch null;
    }
    const relative = [_][]const u8{ "src/web/zync.png", "web/zync.png" };
    for (relative) |path| {
        std.Io.Dir.cwd().access(io, path, .{}) catch continue;
        const resolved = std.Io.Dir.cwd().realPathFileAlloc(
            io,
            path,
            allocator,
        ) catch continue;
        defer allocator.free(resolved);
        return allocator.dupe(u8, resolved) catch null;
    }
    return null;
}

fn iconExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;
    return true;
}
