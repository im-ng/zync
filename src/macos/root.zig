//! Test root for the macOS spike. Only pure Zig modules are exercised here;
//! the native shims are validated with the `encode`, `capture`, `input`, and
//! `auth` commands.
test {
    _ = @import("keymap.zig");
}
