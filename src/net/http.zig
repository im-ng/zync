const std = @import("std");
const builtin = @import("builtin");
const session = @import("../auth/session.zig");
const credential = @import("../auth/credential.zig");
const auth = @import("../auth/backend.zig");
const ws = @import("ws.zig");
const EncodedSlot = @import("../video/frame.zig").EncodedSlot;
const InjectorRegistry = @import("../input/inject.zig").Registry;
const LiveRegistry = @import("../video/frame.zig").LiveRegistry;

const login_template = @embedFile("../web/index.html");
const viewer_page = @embedFile("../web/viewer.html");
const app_js = @embedFile("../web/app.js");
const style_css = @embedFile("../web/style.css");
const logo_png = @embedFile("../web/zync.png");

pub const LoginMode = enum {
    local,
    prelogin_passkey,
    after_prelogin,
};

pub const Context = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    sessions: *session.Store,
    user: []const u8,
    peer: []const u8,
    encoded: ?*EncodedSlot = null,
    slot: ?*@import("../video/frame.zig").Slot = null,
    injectors: ?*InjectorRegistry = null,
    lives: ?*LiveRegistry = null,
    width: u32 = 0,
    height: u32 = 0,
    fps: u32 = 30,
    description: []const u8 = "",
    /// When set, pre-login mode verifies the login form against this
    /// PBKDF2 credential file instead of PAM.
    gate_credential_path: ?[]const u8 = null,
    login_mode: LoginMode = .local,
};

// no-store keeps browsers from running a stale client after a rebuild; the
// pages and scripts are tiny, so re-fetching them costs nothing.
const html_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "text/html; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
};
const js_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "text/javascript; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
};
const css_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "text/css; charset=utf-8" },
    .{ .name = "Cache-Control", .value = "no-store" },
};
const png_header = [_]std.http.Header{
    .{ .name = "Content-Type", .value = "image/png" },
    .{ .name = "Cache-Control", .value = "no-store" },
};

/// Handle one HTTP request. The WebSocket path takes over the connection, so
/// it returns `true` when the caller must stop reading HTTP requests.
pub fn route(context: *Context, request: *std.http.Server.Request) !bool {
    const head = request.head;
    const path = targetPath(head.target);
    switch (head.method) {
        .GET => {
            if (std.mem.eql(u8, path, "/")) {
                const page = try renderLogin(context.allocator, context.login_mode);
                defer context.allocator.free(page);
                try request.respond(page, .{ .extra_headers = &html_header });
                return false;
            }
            if (std.mem.eql(u8, path, "/viewer")) {
                try request.respond(viewer_page, .{ .extra_headers = &html_header });
                return false;
            }
            if (std.mem.eql(u8, path, "/app.js")) {
                try request.respond(app_js, .{ .extra_headers = &js_header });
                return false;
            }
            if (std.mem.eql(u8, path, "/style.css")) {
                try request.respond(style_css, .{ .extra_headers = &css_header });
                return false;
            }
            if (std.mem.eql(u8, path, "/zync.png")) {
                try request.respond(logo_png, .{ .extra_headers = &png_header });
                return false;
            }
            if (std.mem.eql(u8, path, "/ws")) {
                return try serveWebSocket(context, request);
            }
            try request.respond("Not found", .{
                .status = .not_found,
                .extra_headers = &html_header,
            });
            return false;
        },
        .POST => {
            if (std.mem.eql(u8, path, "/login")) {
                try login(context, request);
                return false;
            }
            if (std.mem.eql(u8, path, "/logout")) {
                try logout(context, request);
                return false;
            }
            try request.respond("Not found", .{ .status = .not_found });
            return false;
        },
        else => {
            try request.respond("Method not allowed", .{ .status = .method_not_allowed });
            return false;
        },
    }
}

/// Strip the query string before matching a route. The login page uses
/// `/?error=denied` to show failed-password feedback.
pub fn targetPath(target: []const u8) []const u8 {
    const end = std.mem.indexOfAny(u8, target, "?#") orelse target.len;
    return target[0..end];
}

test "target path ignores query strings" {
    try std.testing.expectEqualStrings("/", targetPath("/?error=denied"));
    try std.testing.expectEqualStrings("/viewer", targetPath("/viewer?x=1#top"));
    try std.testing.expectEqualStrings("/style.css", targetPath("/style.css"));
}

const LoginCopy = struct {
    page_title: []const u8,
    badge: []const u8,
    title: []const u8,
    subtitle: []const u8,
    steps: []const u8,
    label: []const u8,
    placeholder: []const u8,
    autocomplete: []const u8,
    button: []const u8,
    footer: []const u8,
    denied: []const u8,
};

const prelogin_steps =
    \\<ol class="login-steps" aria-label="Login steps">
    \\  <li class="current"><span>1</span><div><strong>Pre-login passkey</strong><small>This page, set during Zync setup</small></div></li>
    \\  <li><span>2</span><div><strong>GDM login</strong><small>Your Linux account password</small></div></li>
    \\  <li><span>3</span><div><strong>Open Zync</strong><small>Your Linux password again to authorize the browser</small></div></li>
    \\</ol>
;

const after_prelogin_steps =
    \\<ol class="login-steps" aria-label="Login steps">
    \\  <li class="done"><span>1</span><div><strong>Pre-login passkey</strong><small>Accepted</small></div></li>
    \\  <li class="done"><span>2</span><div><strong>GDM login</strong><small>Linux login complete</small></div></li>
    \\  <li class="current"><span>3</span><div><strong>Linux account password</strong><small>This page, not the pre-login passkey</small></div></li>
    \\</ol>
;

const local_subtitle = if (builtin.os.tag == .macos)
    "Enter your macOS account password to open this desktop in your browser."
else
    "Enter your Linux account password to open this desktop in your browser.";
const local_label = if (builtin.os.tag == .macos)
    "macOS account password"
else
    "Linux account password";
const local_placeholder = if (builtin.os.tag == .macos)
    "macOS account password"
else
    "Linux account password";
const local_denied = if (builtin.os.tag == .macos)
    "Wrong macOS account password. Check it and try again."
else
    "Wrong Linux account password. Check it and try again.";

fn loginCopy(mode: LoginMode) LoginCopy {
    return switch (mode) {
        .prelogin_passkey => .{
            .page_title = "Zync — Pre-login",
            .badge = "Step 1 of 3 · Pre-login passkey",
            .title = "Enter pre-login passkey",
            .subtitle = "Use the pre-login passkey you set with Zync setup. This is not your Linux account password.",
            .steps = prelogin_steps,
            .label = "Pre-login passkey",
            .placeholder = "Pre-login passkey (not Linux password)",
            .autocomplete = "off",
            .button = "Open GDM login screen",
            .footer = "Next: sign in at GDM with your Linux password. Zync then asks for it once more to start sharing.",
            .denied = "Wrong pre-login passkey. Use the passkey you set during setup, not your Linux password.",
        },
        .after_prelogin => .{
            .page_title = "Zync — Sign in",
            .badge = "Step 3 of 3 · Linux account password",
            .title = "Sign in to Zync",
            .subtitle = "GNOME login succeeded. Enter your Linux account password again to authorize this browser session.",
            .steps = after_prelogin_steps,
            .label = "Linux account password",
            .placeholder = "Linux account password (not pre-login passkey)",
            .autocomplete = "current-password",
            .button = "Connect to desktop",
            .footer = "PAM checks your Linux account password. Do not enter the pre-login passkey here.",
            .denied = "Wrong Linux account password. Use your Linux account password, not the pre-login passkey.",
        },
        .local => .{
            .page_title = "Zync — Sign in",
            .badge = "Local desktop login",
            .title = "Sign in to Zync",
            .subtitle = local_subtitle,
            .steps = "",
            .label = local_label,
            .placeholder = local_placeholder,
            .autocomplete = "current-password",
            .button = "Connect to desktop",
            .footer = "Local connection over HTTPS. Your password stays on your machine.",
            .denied = local_denied,
        },
    };
}

fn renderLogin(allocator: std.mem.Allocator, mode: LoginMode) ![]u8 {
    const copy = loginCopy(mode);
    var page = try allocator.dupe(u8, login_template);
    errdefer allocator.free(page);
    const replacements = [_][2][]const u8{
        .{ "{{MODE}}", @tagName(mode) },
        .{ "{{PAGE_TITLE}}", copy.page_title },
        .{ "{{BADGE}}", copy.badge },
        .{ "{{TITLE}}", copy.title },
        .{ "{{SUBTITLE}}", copy.subtitle },
        .{ "{{STEPS}}", copy.steps },
        .{ "{{LABEL}}", copy.label },
        .{ "{{PLACEHOLDER}}", copy.placeholder },
        .{ "{{AUTOCOMPLETE}}", copy.autocomplete },
        .{ "{{BUTTON}}", copy.button },
        .{ "{{FOOTER}}", copy.footer },
        .{ "{{DENIED}}", copy.denied },
    };
    for (replacements) |replacement| {
        const next = try std.mem.replaceOwned(
            u8,
            allocator,
            page,
            replacement[0],
            replacement[1],
        );
        allocator.free(page);
        page = next;
    }
    return page;
}

test "prelogin and after-prelogin login pages name the expected secret" {
    const prelogin_page = try renderLogin(std.testing.allocator, .prelogin_passkey);
    defer std.testing.allocator.free(prelogin_page);
    try std.testing.expect(std.mem.indexOf(u8, prelogin_page, "Enter pre-login passkey") != null);
    try std.testing.expect(std.mem.indexOf(u8, prelogin_page, "not your Linux account password") != null);
    try std.testing.expect(std.mem.indexOf(u8, prelogin_page, "{{") == null);

    const after_page = try renderLogin(std.testing.allocator, .after_prelogin);
    defer std.testing.allocator.free(after_page);
    try std.testing.expect(std.mem.indexOf(u8, after_page, "Linux account password (not pre-login passkey)") != null);
    try std.testing.expect(std.mem.indexOf(u8, after_page, "{{") == null);

    const local_page = try renderLogin(std.testing.allocator, .local);
    defer std.testing.allocator.free(local_page);
    try std.testing.expect(std.mem.indexOf(u8, local_page, "Sign in to Zync") != null);
    try std.testing.expect(std.mem.indexOf(u8, local_page, "Local desktop login") != null);
    try std.testing.expect(std.mem.indexOf(u8, local_page, "{{") == null);
}

fn login(context: *Context, request: *std.http.Server.Request) !void {
    const length: usize = @intCast(request.head.content_length orelse 0);
    if (length > 4096) {
        try request.respond("Too large", .{ .status = .payload_too_large });
        return;
    }
    var body_reader = request.readerExpectNone(&.{});
    const body = body_reader.readAllocAll(context.allocator, length) catch {
        try request.respond("Bad request", .{ .status = .bad_request });
        return;
    };
    defer context.allocator.free(body);

    const password = formValue(body, "password") orelse "";
    if (password.len == 0) {
        try redirect(request, "/?error=denied", &.{});
        return;
    }

    var result: auth.Result = undefined;
    if (context.gate_credential_path) |credential_path| {
        const ok = verifyGateCredential(context, credential_path, password) catch {
            @memset(@constCast(password), 0);
            try redirect(request, "/?error=error", &.{});
            return;
        };
        @memset(@constCast(password), 0);
        result = if (ok) .ok else .denied;
    } else {
        const auth_result = auth.check(
            context.allocator,
            context.io,
            context.user,
            password,
        ) catch {
            @memset(@constCast(password), 0);
            try redirect(request, "/?error=error", &.{});
            return;
        };
        @memset(@constCast(password), 0);
        result = auth_result;
    }

    switch (result) {
        .ok => {
            const token = try context.sessions.create();
            defer context.allocator.free(token);
            var cookie_buffer: [160]u8 = undefined;
            const cookie = try session.cookieHeader(token, &cookie_buffer);
            context.sessions.clearFailures(context.peer);
            try redirect(request, "/viewer", &.{
                .{ .name = "Set-Cookie", .value = cookie },
            });
        },
        .denied => {
            try std.Io.sleep(context.io, context.sessions.delay(context.peer), .awake);
            try context.sessions.recordFailure(context.peer);
            try redirect(request, "/?error=denied", &.{});
        },
    }
}

fn verifyGateCredential(
    context: *Context,
    credential_path: []const u8,
    password: []const u8,
) !bool {
    const contents = try std.Io.Dir.cwd().readFileAlloc(
        context.io,
        credential_path,
        context.allocator,
        .limited(512),
    );
    defer context.allocator.free(contents);
    return credential.verify(contents, password) catch |err| switch (err) {
        error.InvalidCredential => false,
        else => return err,
    };
}

fn logout(context: *Context, request: *std.http.Server.Request) !void {
    var cookie: ?[]const u8 = null;
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "cookie")) {
            cookie = session.cookieValue(header.value);
        }
    }
    if (cookie) |value| {
        context.sessions.remove(value);
    }
    try redirect(request, "/", &.{
        .{ .name = "Set-Cookie", .value = session.clearCookieHeader },
    });
}

fn redirect(
    request: *std.http.Server.Request,
    location: []const u8,
    extra: []const std.http.Header,
) !void {
    var headers: [4]std.http.Header = undefined;
    headers[0] = .{ .name = "Location", .value = location };
    for (extra, 0..) |header, i| {
        headers[i + 1] = header;
    }
    try request.respond("", .{
        .status = .found,
        .extra_headers = headers[0 .. extra.len + 1],
    });
}

fn serveWebSocket(context: *Context, request: *std.http.Server.Request) !bool {
    var cookie: ?[]const u8 = null;
    var origin: ?[]const u8 = null;
    var host: ?[]const u8 = null;
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "cookie")) {
            cookie = session.cookieValue(header.value);
        } else if (std.ascii.eqlIgnoreCase(header.name, "origin")) {
            origin = header.value;
        } else if (std.ascii.eqlIgnoreCase(header.name, "host")) {
            host = header.value;
        }
    }
    if (cookie == null or !context.sessions.touch(cookie.?)) {
        try request.respond("Unauthorized", .{ .status = .unauthorized });
        return false;
    }
    if (origin == null or host == null or !originMatches(origin.?, host.?)) {
        try request.respond("Forbidden", .{ .status = .forbidden });
        return false;
    }
    const upgrade = request.upgradeRequested();
    const key = switch (upgrade) {
        .websocket => |value| value orelse {
            try request.respond("Bad request", .{ .status = .bad_request });
            return false;
        },
        else => {
            try request.respond("Bad request", .{ .status = .bad_request });
            return false;
        },
    };

    var socket = try request.respondWebSocket(.{ .key = key });
    // Send the 101 response before any WebSocket frames; OpenSSL buffers both
    // until the first flush, and the browser waits for the handshake.
    try socket.flush();
    var connection = ws.Session.init(context.allocator, context.io, &socket);
    // Attach the injector registry unconditionally: the portal session may
    // not exist yet, and the registry resolves it per input event.
    connection.injectors = context.injectors;
    connection.lives = context.lives;
    connection.width = context.width;
    connection.height = context.height;
    connection.fps = context.fps;
    if (context.encoded) |encoded| {
        connection.encoded = encoded;
        connection.slot = context.slot;
        // If capture was already running when this connection arrived, the
        // H.264 description is known now; otherwise sendPictures sends a
        // second hello once the encoder comes up.
        connection.description = context.description;
    }
    try connection.sendHello();

    var sender = try std.Thread.spawn(.{}, ws.Session.sendPictures, .{&connection});
    defer sender.join();
    connection.receive();
    connection.stop.store(true, .release);
    return true;
}

/// Compare an Origin header with the Host header. The scheme is ignored; the
/// browser is on the same origin when the authority matches.
pub fn originMatches(origin: []const u8, host: []const u8) bool {
    var value = origin;
    if (std.mem.indexOf(u8, value, "://")) |index| {
        value = value[index + 3 ..];
    }
    if (std.mem.indexOfScalar(u8, value, '/')) |index| {
        value = value[0..index];
    }
    return std.ascii.eqlIgnoreCase(value, host);
}

/// Read one field from an application/x-www-form-urlencoded body.
pub fn formValue(body: []const u8, name: []const u8) ?[]const u8 {
    var pairs = std.mem.splitScalar(u8, body, '&');
    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..equals], name)) {
            continue;
        }
        const raw = pair[equals + 1 ..];
        // Percent decoding only shrinks the value, so decode in place.
        const buffer = @constCast(raw);
        var out: usize = 0;
        var index: usize = 0;
        while (index < raw.len) {
            if (raw[index] == '+' or raw[index] == '%') {
                if (raw[index] == '+') {
                    buffer[out] = ' ';
                    out += 1;
                    index += 1;
                    continue;
                }
                if (index + 2 >= raw.len) {
                    return null;
                }
                const high = std.fmt.charToDigit(raw[index + 1], 16) catch return null;
                const low = std.fmt.charToDigit(raw[index + 2], 16) catch return null;
                buffer[out] = high * 16 + low;
                out += 1;
                index += 3;
                continue;
            }
            buffer[out] = raw[index];
            out += 1;
            index += 1;
        }
        return buffer[0..out];
    }
    return null;
}

test "form decoding handles spaces and percent escapes" {
    var buffer = "password=a%20b%26c+d".*;
    const value = formValue(&buffer, "password").?;
    try std.testing.expectEqualStrings("a b&c d", value);
    try std.testing.expectEqual(null, formValue(&buffer, "user"));
}

test "origin must match host" {
    try std.testing.expect(originMatches("http://localhost:7731", "localhost:7731"));
    try std.testing.expect(originMatches("https://LOCALHOST:7731/", "localhost:7731"));
    try std.testing.expect(!originMatches("http://example.com", "localhost:7731"));
}
