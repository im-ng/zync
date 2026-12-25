const std = @import("std");

/// Platform-neutral input event queued by browser threads. Key codes and
/// button numbers are converted by each platform's injector/keymap.
pub const Event = union(enum) {
    key: struct { code: i32, down: bool },
    move: struct { x: f64, y: f64 },
    button: struct { button: i32, down: bool },
    wheel: struct { axis: u32, steps: i32 },
};
