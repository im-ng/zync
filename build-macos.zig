const std = @import("std");
const common = @import("build-common.zig");

pub fn build(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
) void {
    const build_options = b.addOptions();
    build_options.addOption(bool, "gpu", false);
    build_options.addOption(bool, "vaapi", false);
    build_options.addOption(bool, "tiles", false);
    build_options.addOption(bool, "vpx", false);
    build_options.addOption(bool, "openh264", false);
    const options_module = build_options.createModule();
    const vpx_bindings = common.addHeaderBinding(
        b,
        target,
        optimize,
        false,
        "src/cimport/vpx.h",
        "",
        "src/cimport/vpx_disabled.zig",
    );
    const turbojpeg_bindings = common.addHeaderBinding(
        b,
        target,
        optimize,
        false,
        "src/cimport/turbojpeg.h",
        "",
        "src/cimport/turbojpeg_disabled.zig",
    );

    // Shared Zync server on macOS: OpenSSL TLS, OpenDirectory auth, and the
    // native ScreenCaptureKit/VideoToolbox/CGEvent backend.
    const main_exe = b.addExecutable(.{
        .name = "zync",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    main_exe.root_module.link_libc = true;
    addMacosSources(b, main_exe.root_module);
    addOpensslLink(b, main_exe.root_module);
    main_exe.root_module.addImport("build_options", options_module);
    main_exe.root_module.addImport("vpx_bindings", vpx_bindings);
    main_exe.root_module.addImport("turbojpeg_bindings", turbojpeg_bindings);
    b.installArtifact(main_exe);

    const exe = b.addExecutable(.{
        .name = "zync-spike",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/macos_spike.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.link_libc = true;
    addMacosSources(b, exe.root_module);
    b.installArtifact(exe);

    const run_spike = b.addRunArtifact(exe);
    run_spike.addPassthruArgs();
    const spike_step = b.step("spike", "Run the macOS streaming spike");
    spike_step.dependOn(&run_spike.step);

    const test_module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.link_libc = true;
    addMacosSources(b, test_module);
    addOpensslLink(b, test_module);
    test_module.addImport("build_options", options_module);
    test_module.addImport("vpx_bindings", vpx_bindings);
    test_module.addImport("turbojpeg_bindings", turbojpeg_bindings);
    const unit_tests = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run macOS shared-core tests");
    test_step.dependOn(&run_tests.step);

    const spike_test_module = b.createModule(.{
        .root_source_file = b.path("src/macos/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    spike_test_module.link_libc = true;
    addMacosSources(b, spike_test_module);
    const spike_tests = b.addTest(.{ .root_module = spike_test_module });
    const run_spike_tests = b.addRunArtifact(spike_tests);
    test_step.dependOn(&run_spike_tests.step);
}

fn addOpensslLink(b: *std.Build, module: *std.Build.Module) void {
    const io = b.graph.io;
    var selected: ?[]const u8 = null;
    if (b.graph.environ_map.get("ZYNC_OPENSSL_LIB_DIR")) |override| {
        selected = override;
    } else {
        const candidates = [_][]const u8{
            "/opt/homebrew/opt/openssl@4/lib",
            "/opt/homebrew/opt/openssl@3/lib",
            "/usr/local/opt/openssl@4/lib",
            "/usr/local/opt/openssl@3/lib",
            "/opt/homebrew/lib",
            "/usr/local/lib",
        };
        for (candidates) |candidate| {
            const dylib = std.fmt.allocPrint(b.allocator, "{s}/libssl.dylib", .{candidate}) catch @panic("OOM");
            const static = std.fmt.allocPrint(b.allocator, "{s}/libssl.a", .{candidate}) catch @panic("OOM");
            if (common.fileExists(io, dylib) or common.fileExists(io, static)) {
                selected = candidate;
                break;
            }
        }
    }
    const lib_dir = selected orelse @panic(
        "OpenSSL not found; install openssl@3 or openssl@4 or set ZYNC_OPENSSL_LIB_DIR",
    );
    module.addLibraryPath(.{ .cwd_relative = lib_dir });
    module.linkSystemLibrary("ssl", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("crypto", .{ .use_pkg_config = .no });
}

fn addMacosSources(b: *std.Build, module: *std.Build.Module) void {
    module.addIncludePath(b.path("src/c/macos"));
    const c_flags = [_][]const u8{
        "-fobjc-arc",
        "-fblocks",
    };
    const sources = [_][]const u8{
        "src/c/macos/zync_auth.m",
        "src/c/macos/zync_clipboard.m",
        "src/c/macos/zync_input.m",
        "src/c/macos/zync_capture.m",
        "src/c/macos/zync_videotoolbox.m",
        "src/c/macos/zync_tray.m",
    };
    for (sources) |source| {
        module.addCSourceFile(.{
            .file = b.path(source),
            .flags = &c_flags,
        });
    }
    for ([_][]const u8{
        "Foundation",
        "ScreenCaptureKit",
        "CoreFoundation",
        "CoreMedia",
        "CoreVideo",
        "CoreGraphics",
        "VideoToolbox",
        "ApplicationServices",
        "AppKit",
        "OpenDirectory",
        "UniformTypeIdentifiers",
    }) |framework| {
        module.linkFramework(framework, .{});
    }
}
