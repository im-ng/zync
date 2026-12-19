const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const linux = target.result.os.tag == .linux;

    // Header and library locations come from the environment so a machine
    // with dev packages in a non-standard prefix can build without changing
    // this file. The defaults are the Debian/Ubuntu system locations, which
    // CI also uses after installing the -dev packages.
    const pw_include = b.graph.environ_map.get("ZYNC_PIPEWIRE_INCLUDE") orelse
        "/usr/include/pipewire-0.3";
    const spa_include = b.graph.environ_map.get("ZYNC_SPA_INCLUDE") orelse
        "/usr/include/spa-0.2";
    const lib_dir_env = b.graph.environ_map.get("ZYNC_DEV_LIB_DIR");
    const default_lib_dir = switch (target.result.cpu.arch) {
        .x86_64 => "/usr/lib/x86_64-linux-gnu",
        .aarch64 => "/usr/lib/aarch64-linux-gnu",
        else => "/usr/lib",
    };
    var lib_dir = lib_dir_env orelse default_lib_dir;

    // Local development packages extracted into ~/.cache/zync-deps/root are
    // used when the system -dev packages are absent and no explicit override
    // was given. This keeps `zig build` working on a fresh login without
    // requiring system-wide development packages.
    var cache_lib_dir: ?[]const u8 = null;
    if (linux) {
        if (b.graph.environ_map.get("HOME")) |home| {
            if (home.len > 0) {
                cache_lib_dir = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/.cache/zync-deps/root{s}",
                    .{ home, default_lib_dir },
                ) catch @panic("OOM");
            }
        }
    }
    if (linux and lib_dir_env == null) {
        if (cache_lib_dir) |cache_lib| {
            const io = b.graph.io;
            const system_vpx = fileExists(io, "/usr/include/vpx/vpx_encoder.h");
            const cache_vpx = std.fmt.allocPrint(
                b.allocator,
                "{s}/libvpx.so",
                .{cache_lib},
            ) catch @panic("OOM");
            if (!system_vpx and fileExists(io, cache_vpx)) {
                lib_dir = cache_lib;
            }
        }
    }

    const vpx_include_env = b.graph.environ_map.get("ZYNC_VPX_INCLUDE");
    var vpx_include = vpx_include_env orelse "/usr/include";
    if (linux and vpx_include_env == null) {
        if (b.graph.environ_map.get("HOME")) |home| {
            if (home.len > 0) {
                const cache_include = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/.cache/zync-deps/root/usr/include",
                    .{home},
                ) catch @panic("OOM");
                const cache_header = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/vpx/vpx_encoder.h",
                    .{cache_include},
                ) catch @panic("OOM");
                const system_header = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/vpx/vpx_encoder.h",
                    .{vpx_include},
                ) catch @panic("OOM");
                const io = b.graph.io;
                if (!fileExists(io, system_header) and fileExists(io, cache_header)) {
                    vpx_include = cache_include;
                }
            }
        }
    }
    const openh264_include_env = b.graph.environ_map.get("ZYNC_OPENH264_INCLUDE");
    var openh264_include = openh264_include_env orelse "/usr/include";
    const openh264_lib_dir_env = b.graph.environ_map.get("ZYNC_OPENH264_LIB_DIR");
    var openh264_lib_dir = openh264_lib_dir_env orelse lib_dir;
    if (linux and openh264_include_env == null) {
        if (cache_lib_dir) |cache_lib| {
            if (b.graph.environ_map.get("HOME")) |home| {
                if (home.len > 0) {
                    const cache_include = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/.cache/zync-deps/root/usr/include",
                        .{home},
                    ) catch @panic("OOM");
                    const cache_header = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/wels/codec_api.h",
                        .{cache_include},
                    ) catch @panic("OOM");
                    const cache_lib_file = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/libopenh264.so",
                        .{cache_lib},
                    ) catch @panic("OOM");
                    const system_header = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/wels/codec_api.h",
                        .{openh264_include},
                    ) catch @panic("OOM");
                    const io = b.graph.io;
                    if (!fileExists(io, system_header) and
                        fileExists(io, cache_header) and
                        fileExists(io, cache_lib_file))
                    {
                        openh264_include = cache_include;
                        if (openh264_lib_dir_env == null) {
                            openh264_lib_dir = cache_lib;
                        }
                    }
                }
            }
        }
    }

    const vaapi_include_env = b.graph.environ_map.get("ZYNC_VAAPI_INCLUDE");
    var vaapi_include = vaapi_include_env orelse "/usr/include";
    const vaapi_lib_dir_env = b.graph.environ_map.get("ZYNC_VAAPI_LIB_DIR");
    var vaapi_lib_dir = vaapi_lib_dir_env orelse lib_dir;
    if (linux and vaapi_include_env == null) {
        if (cache_lib_dir) |cache_lib| {
            if (b.graph.environ_map.get("HOME")) |home| {
                if (home.len > 0) {
                    const cache_include = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/.cache/zync-deps/root/usr/include",
                        .{home},
                    ) catch @panic("OOM");
                    const cache_header = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/va/va.h",
                        .{cache_include},
                    ) catch @panic("OOM");
                    const cache_lib_file = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/libva.so",
                        .{cache_lib},
                    ) catch @panic("OOM");
                    const system_header = std.fmt.allocPrint(
                        b.allocator,
                        "{s}/va/va.h",
                        .{vaapi_include},
                    ) catch @panic("OOM");
                    const io = b.graph.io;
                    if (!fileExists(io, system_header) and
                        fileExists(io, cache_header) and
                        fileExists(io, cache_lib_file))
                    {
                        vaapi_include = cache_include;
                        if (vaapi_lib_dir_env == null) {
                            vaapi_lib_dir = cache_lib;
                        }
                    }
                }
            }
        }
    }

    const turbojpeg_include = b.graph.environ_map.get("ZYNC_TURBOJPEG_INCLUDE") orelse
        "/usr/include";
    const gpu_override = b.option(
        bool,
        "gpu",
        "Enable hardware H.264 encoders (direct VA-API / dynamically loaded NVENC)",
    );
    const hub_enabled = b.option(
        bool,
        "hub",
        "Build the experimental zync-hub DVUI control panel",
    ) orelse false;
    // NVENC is loaded dynamically at runtime; VA-API is compiled only when
    // its development headers and libraries are present. The Zig dispatcher
    // reports unavailable backends without C stubs.
    const gpu_enabled = linux and (gpu_override orelse true);
    const tiles_enabled = linux and
        turbojpegAvailable(b, turbojpeg_include, lib_dir);
    const vpx_enabled = linux and vpxAvailable(b, vpx_include, lib_dir);
    const openh264_enabled = linux and
        openh264Available(b, openh264_include, openh264_lib_dir);
    const vaapi_enabled = gpu_enabled and
        vaapiAvailable(b, vaapi_include, vaapi_lib_dir);

    const build_options = b.addOptions();
    build_options.addOption(bool, "gpu", gpu_enabled);
    build_options.addOption(bool, "vaapi", vaapi_enabled);
    build_options.addOption(bool, "tiles", tiles_enabled);
    build_options.addOption(bool, "vpx", vpx_enabled);
    build_options.addOption(bool, "openh264", openh264_enabled);
    const options_module = build_options.createModule();

    // Zig 0.17 removed @cImport. Translate the optional library headers into
    // Zig modules at build time; when a library is absent the implementation
    // uses its Zig stub and the dummy module is never referenced.
    const vpx_bindings = addHeaderBinding(
        b,
        target,
        optimize,
        vpx_enabled,
        "src/cimport/vpx.h",
        vpx_include,
        "src/cimport/vpx_disabled.zig",
    );
    const turbojpeg_bindings = addHeaderBinding(
        b,
        target,
        optimize,
        tiles_enabled,
        "src/cimport/turbojpeg.h",
        turbojpeg_include,
        "src/cimport/turbojpeg_disabled.zig",
    );

    // zync ships as one executable, not as an importable library.
    const exe = b.addExecutable(.{
        .name = "zync",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    exe.root_module.link_libc = linux;
    if (linux) {
        linkDesktopLibs(
            b,
            exe.root_module,
            pw_include,
            spa_include,
            lib_dir,
            tiles_enabled,
            vpx_enabled,
            openh264_enabled,
            openh264_lib_dir,
            vaapi_enabled,
            vaapi_lib_dir,
        );
        addCbackendSources(
            b,
            exe.root_module,
            pw_include,
            spa_include,
            gpu_enabled,
            vaapi_enabled,
            vaapi_include,
            openh264_enabled,
            openh264_include,
        );
    }
    exe.root_module.addImport("build_options", options_module);
    exe.root_module.addImport("vpx_bindings", vpx_bindings);
    exe.root_module.addImport("turbojpeg_bindings", turbojpeg_bindings);
    b.installArtifact(exe);

    // Experimental native control panel. Kept behind -Dhub=true so the
    // default server build stays small and dependency-free.
    if (hub_enabled) {
        const dvui_dep = b.dependency("dvui", .{
            .target = target,
            .optimize = optimize,
            .backend = .wio,
            .freetype = false,
            .@"tiny-file-dialogs" = false,
            .@"stb-image" = true,
            .@"tree-sitter" = false,
        });
        const hub = b.addExecutable(.{
            .name = "zync-hub",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/hub/main.zig"),
                .target = target,
                .optimize = optimize,
            }),
        });
        hub.root_module.link_libc = linux;
        hub.root_module.strip = true;
        hub.root_module.addImport("dvui", dvui_dep.module("dvui_wio"));
        b.installArtifact(hub);
        const run_hub = b.addRunArtifact(hub);
        run_hub.addPassthruArgs();
        const hub_step = b.step("hub", "Run the experimental Zync Hub control panel");
        hub_step.dependOn(&run_hub.step);
    } else {
        const hub_step = b.step("hub", "Run the experimental Zync Hub control panel");
        hub_step.dependOn(&b.addFail(
            "zync-hub is experimental; pass -Dhub=true (first build fetches DVUI/wio)",
        ).step);
    }

    // Tests cover the CLI, configuration, codec wrappers, and desktop protocol modules.
    const test_module = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_module.link_libc = linux;
    if (linux) {
        linkDesktopLibs(
            b,
            test_module,
            pw_include,
            spa_include,
            lib_dir,
            tiles_enabled,
            vpx_enabled,
            openh264_enabled,
            openh264_lib_dir,
            vaapi_enabled,
            vaapi_lib_dir,
        );
        addCbackendSources(
            b,
            test_module,
            pw_include,
            spa_include,
            gpu_enabled,
            vaapi_enabled,
            vaapi_include,
            openh264_enabled,
            openh264_include,
        );
    }
    test_module.addImport("build_options", options_module);
    test_module.addImport("vpx_bindings", vpx_bindings);
    test_module.addImport("turbojpeg_bindings", turbojpeg_bindings);
    const unit_tests = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
}

fn addCbackendSources(
    b: *std.Build,
    module: *std.Build.Module,
    pw_include: []const u8,
    spa_include: []const u8,
    gpu_enabled: bool,
    vaapi_enabled: bool,
    vaapi_include: []const u8,
    openh264_enabled: bool,
    openh264_include: []const u8,
) void {
    module.addCSourceFile(.{
        .file = b.path("src/c/zync_pw.c"),
        .flags = &.{
            std.fmt.allocPrint(b.allocator, "-I{s}", .{pw_include}) catch @panic("OOM"),
            std.fmt.allocPrint(b.allocator, "-I{s}", .{spa_include}) catch @panic("OOM"),
            "-D_REENTRANT",
        },
    });
    if (gpu_enabled) {
        module.addCSourceFile(.{
            .file = b.path("src/c/zync_nvenc.c"),
            .flags = &.{"-D_REENTRANT"},
        });
        if (vaapi_enabled) {
            module.addCSourceFile(.{
                .file = b.path("src/c/zync_vaapi.c"),
                .flags = &.{
                    std.fmt.allocPrint(b.allocator, "-I{s}", .{vaapi_include}) catch @panic("OOM"),
                    "-D_REENTRANT",
                },
            });
        }
    }
    if (openh264_enabled) {
        module.addCSourceFile(.{
            .file = b.path("src/c/zync_openh264.cpp"),
            .flags = &.{
                std.fmt.allocPrint(b.allocator, "-I{s}", .{openh264_include}) catch @panic("OOM"),
                "-std=c++11",
                "-fno-exceptions",
                "-fno-rtti",
                "-D_REENTRANT",
            },
        });
    }
}

fn addHeaderBinding(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.Optimize,
    enabled: bool,
    header: []const u8,
    include_dir: []const u8,
    disabled_source: []const u8,
) *std.Build.Module {
    if (!enabled) {
        return b.createModule(.{
            .root_source_file = b.path(disabled_source),
            .target = target,
            .optimize = optimize,
        });
    }
    const translate = b.addTranslateC(.{
        .root_source_file = b.path(header),
        .target = target,
        .optimize = optimize,
    });
    translate.addIncludePath(.{ .cwd_relative = include_dir });
    return translate.createModule();
}

fn linkDesktopLibs(
    b: *std.Build,
    module: *std.Build.Module,
    pw_include: []const u8,
    spa_include: []const u8,
    lib_dir: []const u8,
    tiles_enabled: bool,
    vpx_enabled: bool,
    openh264_enabled: bool,
    openh264_lib_dir: []const u8,
    vaapi_enabled: bool,
    vaapi_lib_dir: []const u8,
) void {
    _ = pw_include;
    _ = spa_include;
    module.addIncludePath(b.path("src/c"));
    module.addLibraryPath(.{ .cwd_relative = lib_dir });
    module.linkSystemLibrary("pipewire-0.3", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("pam", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("ssl", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("crypto", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("pthread", .{ .use_pkg_config = .no });
    if (vaapi_enabled) {
        module.addLibraryPath(.{ .cwd_relative = vaapi_lib_dir });
        module.linkSystemLibrary("va", .{ .use_pkg_config = .no });
        module.linkSystemLibrary("va-drm", .{ .use_pkg_config = .no });
    }
    if (tiles_enabled) {
        module.linkSystemLibrary("turbojpeg", .{ .use_pkg_config = .no });
    }
    if (vpx_enabled) {
        module.linkSystemLibrary("vpx", .{ .use_pkg_config = .no });
    }
    if (openh264_enabled) {
        module.addLibraryPath(.{ .cwd_relative = openh264_lib_dir });
        module.linkSystemLibrary("openh264", .{ .use_pkg_config = .no });
        module.linkSystemLibrary("stdc++", .{ .use_pkg_config = .no });
    }
}

fn fileExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
    return true;
}

fn turbojpegAvailable(b: *std.Build, include_dir: []const u8, lib_dir: []const u8) bool {
    const io = b.graph.io;
    if (fileExists(io, include_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = include_dir });
    }
    if (fileExists(io, lib_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = lib_dir });
    }
    const header = std.fmt.allocPrint(
        b.allocator,
        "{s}/turbojpeg.h",
        .{include_dir},
    ) catch @panic("OOM");
    if (!fileExists(io, header)) {
        return false;
    }
    const shared = std.fmt.allocPrint(
        b.allocator,
        "{s}/libturbojpeg.so",
        .{lib_dir},
    ) catch @panic("OOM");
    const static = std.fmt.allocPrint(
        b.allocator,
        "{s}/libturbojpeg.a",
        .{lib_dir},
    ) catch @panic("OOM");
    return fileExists(io, shared) or fileExists(io, static);
}

fn vpxAvailable(b: *std.Build, include_dir: []const u8, lib_dir: []const u8) bool {
    const io = b.graph.io;
    if (fileExists(io, include_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = include_dir });
    }
    if (fileExists(io, lib_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = lib_dir });
    }
    const header = std.fmt.allocPrint(
        b.allocator,
        "{s}/vpx/vpx_encoder.h",
        .{include_dir},
    ) catch @panic("OOM");
    if (!fileExists(io, header)) {
        return false;
    }
    const shared = std.fmt.allocPrint(
        b.allocator,
        "{s}/libvpx.so",
        .{lib_dir},
    ) catch @panic("OOM");
    const static = std.fmt.allocPrint(
        b.allocator,
        "{s}/libvpx.a",
        .{lib_dir},
    ) catch @panic("OOM");
    return fileExists(io, shared) or fileExists(io, static);
}

fn openh264Available(b: *std.Build, include_dir: []const u8, lib_dir: []const u8) bool {
    const io = b.graph.io;
    if (fileExists(io, include_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = include_dir });
    }
    if (fileExists(io, lib_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = lib_dir });
    }
    const header = std.fmt.allocPrint(
        b.allocator,
        "{s}/wels/codec_api.h",
        .{include_dir},
    ) catch @panic("OOM");
    if (!fileExists(io, header)) {
        return false;
    }
    const shared = std.fmt.allocPrint(
        b.allocator,
        "{s}/libopenh264.so",
        .{lib_dir},
    ) catch @panic("OOM");
    const static = std.fmt.allocPrint(
        b.allocator,
        "{s}/libopenh264.a",
        .{lib_dir},
    ) catch @panic("OOM");
    return fileExists(io, shared) or fileExists(io, static);
}

fn vaapiAvailable(b: *std.Build, include_dir: []const u8, lib_dir: []const u8) bool {
    const io = b.graph.io;
    if (fileExists(io, include_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = include_dir });
    }
    if (fileExists(io, lib_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = lib_dir });
    }
    const headers = [_][]const u8{
        "va/va.h",
        "va/va_drm.h",
        "va/va_enc_h264.h",
    };
    inline for (headers) |header_name| {
        const header = std.fmt.allocPrint(
            b.allocator,
            "{s}/{s}",
            .{ include_dir, header_name },
        ) catch @panic("OOM");
        if (!fileExists(io, header)) return false;
    }
    inline for (.{ "libva.so", "libva-drm.so" }) |name| {
        const shared = std.fmt.allocPrint(
            b.allocator,
            "{s}/{s}",
            .{ lib_dir, name },
        ) catch @panic("OOM");
        if (!fileExists(io, shared)) return false;
    }
    return true;
}
