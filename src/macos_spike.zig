const std = @import("std");
const spike = @import("macos/spike.zig");

pub fn main(init: std.process.Init) !void {
    try spike.runMain(init);
}
