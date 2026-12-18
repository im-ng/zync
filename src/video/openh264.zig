const build_options = @import("build_options");
const impl = if (build_options.openh264) @import("openh264_c.zig") else @import("openh264_stub.zig");

pub const Error = error{ EncoderFailed, OutputTooLarge };

pub fn lastError() []const u8 {
    return impl.lastError();
}

pub const Encoder = impl.Encoder;
