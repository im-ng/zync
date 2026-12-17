const std = @import("std");

/// The H.264 encoder is configured to emit length-prefixed NAL units, which is the form
/// WebCodecs expects. This module builds the avcC decoder description and
/// concatenates the NALs into one frame payload.
pub fn description(allocator: std.mem.Allocator, sps: []const u8, pps: []const u8) ![]u8 {
    if (sps.len < 4 or pps.len < 4 or sps.len > 0xffff or pps.len > 0xffff) {
        return error.InvalidSetup;
    }
    // Skip the four-byte length prefix; keep the NAL type byte.
    const sps_nal = sps[4..];
    const pps_nal = pps[4..];
    if (sps_nal.len == 0 or pps_nal.len == 0) {
        return error.InvalidSetup;
    }
    var out = std.ArrayList(u8).empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &.{
        1, // configurationVersion
        sps_nal[1], // profile_idc
        sps_nal[2], // profile compatibility flags from the SPS
        sps_nal[3], // level_idc
        0xff, // reserved + lengthSizeMinusOne = 4 bytes
        0xe1, // reserved + numOfSequenceParameterSets = 1
    });
    var length: [2]u8 = undefined;
    std.mem.writeInt(u16, &length, @intCast(sps_nal.len), .big);
    try out.appendSlice(allocator, &length);
    try out.appendSlice(allocator, sps_nal);
    try out.append(allocator, 1);
    std.mem.writeInt(u16, &length, @intCast(pps_nal.len), .big);
    try out.appendSlice(allocator, &length);
    try out.appendSlice(allocator, pps_nal);
    return out.toOwnedSlice(allocator);
}

/// Each NAL is already length-prefixed by the encoder, so a frame is their simple
/// concatenation. NAL pointers are copied because the encoder invalidates them on
/// the next encode call.
pub fn frame(allocator: std.mem.Allocator, nals: []const []const u8) ![]u8 {
    var total: usize = 0;
    for (nals) |nal| {
        total += nal.len;
    }
    var out = try allocator.alloc(u8, total);
    var position: usize = 0;
    for (nals) |nal| {
        @memcpy(out[position..][0..nal.len], nal);
        position += nal.len;
    }
    return out;
}

test "avcC description wraps SPS and PPS" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const sps = [_]u8{ 0, 0, 0, 4, 0x67, 0x64, 0x00, 0x2a };
    const pps = [_]u8{ 0, 0, 0, 2, 0x68, 0xce };
    const result = try description(allocator, &sps, &pps);
    try std.testing.expectEqual(1, result[0]);
    try std.testing.expectEqual(0x64, result[1]);
    try std.testing.expectEqual(0x2a, result[4]);
    try std.testing.expectEqual(0xe1, result[6]);
    try std.testing.expectEqual(4, std.mem.readInt(u16, result[7..9], .big));
    try std.testing.expectEqualSlices(u8, &sps[4..], result[9..13]);
}
