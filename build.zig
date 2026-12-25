const std = @import("std");
const linux = @import("build-linux.zig");
const macos = @import("build-macos.zig");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    if (target.result.os.tag == .macos) {
        macos.build(b, target, optimize);
        return;
    }
    linux.build(b, target, optimize);
}
