const std = @import("std");

/// Translate an optional C header at build time, or use the Zig stub when the
/// library is absent.
pub fn addHeaderBinding(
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

/// Shared across platform build scripts for probing library/header locations.
pub fn fileExists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.accessAbsolute(io, path, .{}) catch return false;
    return true;
}
