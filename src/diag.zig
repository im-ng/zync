const std = @import("std");

/// Opt-in streaming diagnostics. Off by default so the user journal only
/// contains startup, shutdown, and error messages.
var enabled = std.atomic.Value(bool).init(false);

pub fn set(value: bool) void {
    enabled.store(value, .release);
}

pub fn on() bool {
    return enabled.load(.acquire);
}
