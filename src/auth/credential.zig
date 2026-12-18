const std = @import("std");

const HmacSha256 = std.crypto.auth.hmac.sha2.HmacSha256;
const salt_len = 16;
const hash_len = 32;
const default_iterations: u32 = 120_000;

const hex_digits = "0123456789abcdef";

fn encodeHex(input: []const u8, output: []u8) []u8 {
    for (input, 0..) |byte, i| {
        output[i * 2] = hex_digits[byte >> 4];
        output[i * 2 + 1] = hex_digits[byte & 0x0f];
    }
    return output[0 .. input.len * 2];
}

fn decodeHex(input: []const u8, output: []u8) ![]u8 {
    if (input.len != output.len * 2) return error.InvalidCredential;
    for (output, 0..) |*byte, i| {
        const high = std.fmt.charToDigit(input[i * 2], 16) catch return error.InvalidCredential;
        const low = std.fmt.charToDigit(input[i * 2 + 1], 16) catch return error.InvalidCredential;
        byte.* = high * 16 + low;
    }
    return output;
}

/// Format: pbkdf2-sha256$<iterations>$<salt-hex>$<hash-hex>
pub fn hash(allocator: std.mem.Allocator, password: []const u8) ![]u8 {
    if (password.len == 0) return error.EmptyPassword;
    var salt: [salt_len]u8 = undefined;
    if (std.os.linux.getrandom(&salt, salt.len, 0) != salt.len) {
        return error.NoRandom;
    }
    var derived: [hash_len]u8 = undefined;
    try std.crypto.pwhash.pbkdf2(
        &derived,
        password,
        &salt,
        default_iterations,
        HmacSha256,
    );
    var salt_hex: [salt_len * 2]u8 = undefined;
    var hash_hex: [hash_len * 2]u8 = undefined;
    return std.fmt.allocPrint(
        allocator,
        "pbkdf2-sha256${d}${s}${s}",
        .{
            default_iterations,
            encodeHex(&salt, &salt_hex),
            encodeHex(&derived, &hash_hex),
        },
    );
}

pub fn verify(encoded: []const u8, password: []const u8) !bool {
    if (password.len == 0) return false;
    const trimmed = std.mem.trim(u8, encoded, " \t\r\n");
    var parts = std.mem.splitScalar(u8, trimmed, '$');
    const scheme = parts.next() orelse return error.InvalidCredential;
    if (!std.mem.eql(u8, scheme, "pbkdf2-sha256")) return error.InvalidCredential;
    const iterations_text = parts.next() orelse return error.InvalidCredential;
    const salt_text = parts.next() orelse return error.InvalidCredential;
    const hash_text = parts.next() orelse return error.InvalidCredential;
    if (parts.next() != null) return error.InvalidCredential;
    const iterations = std.fmt.parseInt(u32, iterations_text, 10) catch
        return error.InvalidCredential;
    if (iterations == 0 or iterations > 10_000_000) return error.InvalidCredential;
    var salt: [salt_len]u8 = undefined;
    var expected: [hash_len]u8 = undefined;
    _ = try decodeHex(salt_text, &salt);
    _ = try decodeHex(hash_text, &expected);
    var derived: [hash_len]u8 = undefined;
    try std.crypto.pwhash.pbkdf2(
        &derived,
        password,
        &salt,
        iterations,
        HmacSha256,
    );
    return std.crypto.timing_safe.eql([hash_len]u8, derived, expected);
}

test "credential hash verifies only the original password" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const encoded = try hash(allocator, "correct horse battery staple");
    try std.testing.expect(try verify(encoded, "correct horse battery staple"));
    try std.testing.expect(!try verify(encoded, "wrong password"));
    try std.testing.expect(!try verify(encoded, ""));
    try std.testing.expectError(error.InvalidCredential, verify("not-a-hash", "x"));
}
