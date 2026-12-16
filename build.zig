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
    var lib_dir = lib_dir_env orelse "/usr/lib/x86_64-linux-gnu";
    const x264_include = b.graph.environ_map.get("ZYNC_X264_INCLUDE") orelse
        "/usr/include";
    const default_ffmpeg_include = switch (target.result.cpu.arch) {
        .x86_64 => "/usr/include/x86_64-linux-gnu",
        .aarch64 => "/usr/include/aarch64-linux-gnu",
        else => "/usr/include",
    };
    const ffmpeg_include_env = b.graph.environ_map.get("ZYNC_FFMPEG_INCLUDE");
    var ffmpeg_include = ffmpeg_include_env orelse default_ffmpeg_include;
    // Local development packages extracted into ~/.cache/zync-deps/root are
    // used when the system -dev packages are absent and no explicit override
    // was given. This keeps `zig build` on a fresh login using the GPU path
    // instead of silently falling back to CPU x264.
    if (linux and lib_dir_env == null and ffmpeg_include_env == null) {
        if (b.graph.environ_map.get("HOME")) |home| {
            if (home.len > 0) {
                const cache_root = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/.cache/zync-deps/root",
                    .{home},
                ) catch @panic("OOM");
                const cache_include = std.fmt.allocPrint(
                    b.allocator,
                    "{s}{s}",
                    .{ cache_root, default_ffmpeg_include },
                ) catch @panic("OOM");
                const cache_lib_dir = std.fmt.allocPrint(
                    b.allocator,
                    "{s}{s}",
                    .{ cache_root, lib_dir },
                ) catch @panic("OOM");
                const cache_header = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/libavcodec/avcodec.h",
                    .{cache_include},
                ) catch @panic("OOM");
                const cache_lib = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/libavcodec.so",
                    .{cache_lib_dir},
                ) catch @panic("OOM");
                const io = b.graph.io;
                const system_header = std.fmt.allocPrint(
                    b.allocator,
                    "{s}/libavcodec/avcodec.h",
                    .{ffmpeg_include},
                ) catch @panic("OOM");
                if (!fileExists(io, system_header) and
                    fileExists(io, cache_header) and
                    fileExists(io, cache_lib))
                {
                    ffmpeg_include = cache_include;
                    lib_dir = cache_lib_dir;
                }
            }
        }
    }
    const turbojpeg_include = b.graph.environ_map.get("ZYNC_TURBOJPEG_INCLUDE") orelse
        "/usr/include";
    const gpu_override = b.option(
        bool,
        "gpu",
        "Enable the GPU H.264 encoder (needs FFmpeg development libraries)",
    );
    const gpu_enabled = linux and
        (gpu_override orelse ffmpegAvailable(b, ffmpeg_include, lib_dir));
    const tiles_enabled = linux and
        turbojpegAvailable(b, turbojpeg_include, lib_dir);

    // zync ships as one executable, not as an importable library. The C
    // libraries from plan.md are wired into this module as stages land.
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
            gpu_enabled,
            tiles_enabled,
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
            .file = b.path("src/c/zync_x264.c"),
            .flags = &.{
                std.fmt.allocPrint(b.allocator, "-I{s}", .{x264_include}) catch @panic("OOM"),
                "-D_REENTRANT",
            },
        });
        if (gpu_enabled) {
            exe.root_module.addCSourceFile(.{
                .file = b.path("src/c/zync_hw.c"),
                .flags = &.{
                    std.fmt.allocPrint(b.allocator, "-I{s}", .{ffmpeg_include}) catch @panic("OOM"),
                    "-D_REENTRANT",
                },
            });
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
    }
    b.installArtifact(exe);

    // Tests cover the CLI, configuration and the desktop protocol modules.
    // Each later stage adds its own module here so `zig build test` compiles
    // the code that actually ships.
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
            gpu_enabled,
            tiles_enabled,
        );
        test_module.addCSourceFile(.{
            .file = b.path("src/c/zync_x264.c"),
            .flags = &.{
                std.fmt.allocPrint(b.allocator, "-I{s}", .{x264_include}) catch @panic("OOM"),
            },
        });
        if (gpu_enabled) {
            test_module.addCSourceFile(.{
                .file = b.path("src/c/zync_hw.c"),
                .flags = &.{
                    std.fmt.allocPrint(b.allocator, "-I{s}", .{ffmpeg_include}) catch @panic("OOM"),
                },
            });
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
    gpu_enabled: bool,
    tiles_enabled: bool,
) void {
    _ = pw_include;
    _ = spa_include;
    module.addIncludePath(b.path("src/c"));
    module.addLibraryPath(.{ .cwd_relative = lib_dir });
    module.linkSystemLibrary("pipewire-0.3", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("pam", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("ssl", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("crypto", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("x264", .{ .use_pkg_config = .no });
    module.linkSystemLibrary("pthread", .{ .use_pkg_config = .no });
    if (gpu_enabled) {
        module.linkSystemLibrary("avcodec", .{ .use_pkg_config = .no });
        module.linkSystemLibrary("avutil", .{ .use_pkg_config = .no });
        module.linkSystemLibrary("swscale", .{ .use_pkg_config = .no });
    }
    if (tiles_enabled) {
        module.linkSystemLibrary("turbojpeg", .{ .use_pkg_config = .no });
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

fn ffmpegAvailable(b: *std.Build, include_dir: []const u8, lib_dir: []const u8) bool {
    const io = b.graph.io;
    // Re-run this check if packages are installed or removed later.
    if (fileExists(io, include_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = include_dir });
    }
    if (fileExists(io, lib_dir)) {
        b.dependOnDirectoryMetadata(.{ .cwd_relative = lib_dir });
    }
    const header = std.fmt.allocPrint(
        b.allocator,
        "{s}/libavcodec/avcodec.h",
        .{include_dir},
    ) catch @panic("OOM");
    if (!fileExists(io, header)) {
        return false;
    }
    inline for (.{ "avcodec", "avutil", "swscale" }) |name| {
        const shared = std.fmt.allocPrint(
            b.allocator,
            "{s}/lib{s}.so",
            .{ lib_dir, name },
        ) catch @panic("OOM");
        const static = std.fmt.allocPrint(
            b.allocator,
            "{s}/lib{s}.a",
            .{ lib_dir, name },
        ) catch @panic("OOM");
        if (!fileExists(io, shared) and !fileExists(io, static)) {
            return false;
        }
    }
    return true;
}
