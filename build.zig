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
    // The NVENC header is vendored and loaded dynamically at runtime, so the
    // hardware build works on every Linux target; VA-API itself compiles to a
    // stub when libva development files are absent.
    const gpu_enabled = linux and (gpu_override orelse true);
    const tiles_enabled = linux and
        turbojpegAvailable(b, turbojpeg_include, lib_dir);
    const vpx_enabled = linux and vpxAvailable(b, vpx_include, lib_dir);
    const openh264_enabled = linux and
        openh264Available(b, openh264_include, openh264_lib_dir);
    const vaapi_enabled = gpu_enabled and
        vaapiAvailable(b, vaapi_include, vaapi_lib_dir);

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
        exe.root_module.addCSourceFile(.{
            .file = b.path("src/c/zync_pw.c"),
            .flags = &.{
                std.fmt.allocPrint(b.allocator, "-I{s}", .{pw_include}) catch @panic("OOM"),
                std.fmt.allocPrint(b.allocator, "-I{s}", .{spa_include}) catch @panic("OOM"),
                "-D_REENTRANT",
            },
        });
        exe.root_module.addCSourceFile(.{
            .file = b.path("src/c/zync_x264_stub.c"),
            .flags = &.{"-D_REENTRANT"},
        });
        if (gpu_enabled) {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_hw.c"),
                .flags = &.{"-D_REENTRANT"},
            });
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_nvenc.c"),
                .flags = &.{"-D_REENTRANT"},
            });
            if (vaapi_enabled) {
                exe.root_module.addCSourceFile(.{
                    .file = b.path("src/c/zync_vaapi.c"),
                    .flags = &.{
                        std.fmt.allocPrint(b.allocator, "-I{s}", .{vaapi_include}) catch @panic("OOM"),
                        "-D_REENTRANT",
                    },
                });
            } else {
                exe.root_module.addCSourceFile(.{
                    .file = b.path("src/c/zync_vaapi_stub.c"),
                    .flags = &.{"-D_REENTRANT"},
                });
            }
        } else {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_hw_stub.c"),
                .flags = &.{"-D_REENTRANT"},
            });
        }
        if (tiles_enabled) {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_tile.c"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{turbojpeg_include},
                    ) catch @panic("OOM"),
                    "-D_REENTRANT",
                },
            });
        } else {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_tile_stub.c"),
                .flags = &.{"-D_REENTRANT"},
            });
        }
        if (vpx_enabled) {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp9.c"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{vpx_include},
                    ) catch @panic("OOM"),
                    "-D_REENTRANT",
                },
            });
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp8.c"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{vpx_include},
                    ) catch @panic("OOM"),
                    "-D_REENTRANT",
                },
            });
        } else {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp9_stub.c"),
                .flags = &.{"-D_REENTRANT"},
            });
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp8_stub.c"),
                .flags = &.{"-D_REENTRANT"},
            });
        }
        if (openh264_enabled) {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_openh264.cpp"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{openh264_include},
                    ) catch @panic("OOM"),
                    "-std=c++11",
                    "-fno-exceptions",
                    "-fno-rtti",
                    "-D_REENTRANT",
                },
            });
        } else {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_openh264_stub.c"),
                .flags = &.{"-D_REENTRANT"},
            });
        }
    }
    b.installArtifact(exe);

    // Tests cover the CLI, configuration and the desktop protocol modules.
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
        test_module.addCSourceFile(.{
            .file = b.path("src/c/zync_x264_stub.c"),
            .flags = &.{},
        });
        if (gpu_enabled) {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_hw.c"),
                .flags = &.{},
            });
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_nvenc.c"),
                .flags = &.{},
            });
            if (vaapi_enabled) {
                test_module.addCSourceFile(.{
                    .file = b.path("src/c/zync_vaapi.c"),
                    .flags = &.{
                        std.fmt.allocPrint(b.allocator, "-I{s}", .{vaapi_include}) catch @panic("OOM"),
                    },
                });
            } else {
                test_module.addCSourceFile(.{
                    .file = b.path("src/c/zync_vaapi_stub.c"),
                    .flags = &.{},
                });
            }
        } else {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_hw_stub.c"),
                .flags = &.{},
            });
        }
        if (tiles_enabled) {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_tile.c"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{turbojpeg_include},
                    ) catch @panic("OOM"),
                },
            });
        } else {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_tile_stub.c"),
                .flags = &.{},
            });
        }
        if (vpx_enabled) {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp9.c"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{vpx_include},
                    ) catch @panic("OOM"),
                },
            });
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp8.c"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{vpx_include},
                    ) catch @panic("OOM"),
                },
            });
        } else {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp9_stub.c"),
                .flags = &.{},
            });
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_vp8_stub.c"),
                .flags = &.{},
            });
        }
        if (openh264_enabled) {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_openh264.cpp"),
                .flags = &.{
                    std.fmt.allocPrint(
                        b.allocator,
                        "-I{s}",
                        .{openh264_include},
                    ) catch @panic("OOM"),
                    "-std=c++11",
                    "-fno-exceptions",
                    "-fno-rtti",
                },
            });
        } else {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_openh264_stub.c"),
                .flags = &.{},
            });
        }
    }
    const unit_tests = b.addTest(.{ .root_module = test_module });
    const run_tests = b.addRunArtifact(unit_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_tests.step);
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
