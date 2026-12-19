const std = @import("std");

/// The D-Bus wire format, limited to the types the portals use. Keeping this
/// codec small and pure makes it testable without a session bus: the byte
/// vectors in the tests are the contract the connection code relies on.
pub const MAX_MESSAGE_SIZE = 1 << 20;
const MAX_DEPTH = 16;

pub const Error = error{
    InvalidSignature,
    InvalidMessage,
    NoSpace,
    UnexpectedEof,
    OutOfMemory,
};

pub const MessageType = enum(u8) {
    method_call = 1,
    method_return = 2,
    error_reply = 3,
    signal = 4,
};

pub const FieldCode = enum(u8) {
    path = 1,
    interface = 2,
    member = 3,
    error_name = 4,
    reply_serial = 5,
    destination = 6,
    sender = 7,
    signature = 8,
    unix_fds = 9,
};

pub const Array = struct {
    element_signature: []const u8,
    items: []const Value,
};

pub const DictEntry = struct {
    key: Value,
    value: Value,
};

pub const Variant = struct {
    signature: []const u8,
    /// A pointer breaks the otherwise infinite type: a variant can hold a
    /// variant. The allocator that decoded or built it owns the pointee.
    value: *const Value,
};

pub const Value = union(enum) {
    byte: u8,
    boolean: bool,
    int16: i16,
    uint16: u16,
    int32: i32,
    uint32: u32,
    int64: i64,
    uint64: u64,
    double: f64,
    string: []const u8,
    object_path: []const u8,
    signature: []const u8,
    unix_fd: u32,
    array: Array,
    structure: []const Value,
    dict: []const DictEntry,
    variant: Variant,
};

pub const HeaderField = struct {
    code: FieldCode,
    signature: []const u8,
    value: Value,
};

pub const Message = struct {
    type: MessageType,
    flags: u8 = 0,
    serial: u32,
    fields: []const HeaderField,
    body_signature: []const u8 = "",
    body: []const Value = &.{},
    /// Received messages keep the backing bytes so string slices stay valid.
    raw: []const u8 = &.{},
    /// Indexes into the file descriptors attached to the message.
    fds: []const u32 = &.{},

    pub fn field(self: Message, code: FieldCode) ?Value {
        for (self.fields) |item| {
            if (item.code == code) {
                return item.value;
            }
        }
        return null;
    }
};

/// Allocate a variant value. Callers use this to build header fields and
/// dictionary entries without leaking the inner value.
pub fn makeVariant(allocator: std.mem.Allocator, signature: []const u8, value: Value) Error!Value {
    const inner = try allocator.create(Value);
    inner.* = value;
    return .{ .variant = .{ .signature = signature, .value = inner } };
}

/// Length of the first complete type in a signature. Used to walk a body or a
/// struct one value at a time.
pub fn typeEnd(signature: []const u8) ?usize {
    var pos: usize = 0;
    return singleTypeEnd(signature, &pos, 0);
}

fn singleTypeEnd(signature: []const u8, pos: *usize, depth: usize) ?usize {
    if (depth > MAX_DEPTH or pos.* >= signature.len) {
        return null;
    }
    const code = signature[pos.*];
    pos.* += 1;
    switch (code) {
        'a' => return singleTypeEnd(signature, pos, depth + 1),
        '(' => {
            while (pos.* < signature.len and signature[pos.*] != ')') {
                if (singleTypeEnd(signature, pos, depth + 1) == null) {
                    return null;
                }
            }
            if (pos.* >= signature.len) {
                return null;
            }
            pos.* += 1;
            return pos.*;
        },
        '{' => {
            while (pos.* < signature.len and signature[pos.*] != '}') {
                if (singleTypeEnd(signature, pos, depth + 1) == null) {
                    return null;
                }
            }
            if (pos.* >= signature.len) {
                return null;
            }
            pos.* += 1;
            return pos.*;
        },
        'y', 'b', 'n', 'q', 'i', 'u', 'x', 't', 'd', 's', 'o', 'g', 'h', 'v' => return pos.*,
        else => return null,
    }
}

pub fn alignmentOf(signature: []const u8) usize {
    if (signature.len == 0) {
        return 1;
    }
    return switch (signature[0]) {
        // A variant's value can need eight-byte alignment, so libdbus aligns
        // the variant itself to eight even though its signature starts on a
        // single byte.
        'y', 'g' => 1,
        'v' => 8,
        'n', 'q' => 2,
        'b', 'i', 'u', 'h', 's', 'o', 'a' => 4,
        'x', 't', 'd', '(', '{' => 8,
        else => 1,
    };
}

/// An empty body still starts on an eight-byte boundary, exactly as libdbus
/// does. Both the encoder and the decoder must use the same rule or trailing
/// padding is mistaken for the next message.
pub fn bodyAlignment(signature: []const u8) usize {
    // libdbus starts every body on an eight-byte boundary. Individual values
    // then pad themselves to their own (smaller) alignment, so eight is always
    // a safe starting alignment regardless of the signature.
    _ = signature;
    return 8;
}

pub const Writer = struct {
    allocator: std.mem.Allocator,
    list: std.ArrayList(u8) = .empty,

    pub fn init(allocator: std.mem.Allocator) Writer {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Writer) void {
        self.list.deinit(self.allocator);
    }

    pub fn bytes(self: *const Writer) []const u8 {
        return self.list.items;
    }

    pub fn len(self: *const Writer) usize {
        return self.list.items.len;
    }

    pub fn pad(self: *Writer, alignment: usize) Error!void {
        const rem = self.list.items.len % alignment;
        if (rem == 0) {
            return;
        }
        try self.grow(alignment - rem);
        try self.list.appendNTimes(self.allocator, 0, alignment - rem);
    }

    pub fn writeByte(self: *Writer, value: u8) Error!void {
        try self.grow(1);
        try self.list.append(self.allocator, value);
    }

    pub fn writeU32Raw(self: *Writer, value: u32) Error!void {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, value, .little);
        try self.appendBytes(&buffer);
    }

    fn appendBytes(self: *Writer, values: []const u8) Error!void {
        try self.grow(values.len);
        try self.list.appendSlice(self.allocator, values);
    }

    fn grow(self: *Writer, count: usize) Error!void {
        if (self.list.items.len + count > MAX_MESSAGE_SIZE) {
            return error.NoSpace;
        }
    }

    fn writeU32(self: *Writer, value: u32) Error!void {
        try self.pad(4);
        try self.writeU32Raw(value);
    }

    fn writeString(self: *Writer, value: []const u8) Error!void {
        try self.pad(4);
        try self.writeU32Raw(@intCast(value.len));
        try self.appendBytes(value);
        try self.writeByte(0);
    }

    fn writeSignature(self: *Writer, value: []const u8) Error!void {
        try self.writeByte(@intCast(value.len));
        try self.appendBytes(value);
        try self.writeByte(0);
    }

    /// Write one value. `signature` must describe exactly that value.
    pub fn writeValue(self: *Writer, signature: []const u8, value: Value, depth: usize) Error!void {
        if (depth > MAX_DEPTH or signature.len == 0) {
            return error.InvalidSignature;
        }
        const code = signature[0];
        switch (code) {
            'y' => try self.writeByte(value.byte),
            'b' => try self.writeU32(if (value.boolean) 1 else 0),
            'n' => try self.writeInt(i16, value.int16, 2),
            'q' => try self.writeInt(u16, value.uint16, 2),
            'i' => try self.writeInt(i32, value.int32, 4),
            'u' => try self.writeInt(u32, value.uint32, 4),
            'x' => try self.writeInt(i64, value.int64, 8),
            't' => try self.writeInt(u64, value.uint64, 8),
            'd' => try self.writeInt(u64, @bitCast(value.double), 8),
            's' => try self.writeString(value.string),
            'o' => try self.writeString(value.object_path),
            'g' => try self.writeSignature(value.signature),
            'h' => try self.writeU32(value.unix_fd),
            'v' => {
                try self.writeSignature(value.variant.signature);
                try self.writeValue(value.variant.signature, value.variant.value.*, depth + 1);
            },
            'a' => {
                const element_signature = signature[1..];
                const end = typeEnd(element_signature) orelse return error.InvalidSignature;
                try self.writeArray(element_signature[0..end], value.array.items, depth + 1);
            },
            '(' => {
                try self.pad(8);
                var rest = signature[1..];
                var index: usize = 0;
                while (rest.len > 0 and rest[0] != ')') {
                    const end = typeEnd(rest) orelse return error.InvalidSignature;
                    if (index >= value.structure.len) {
                        return error.InvalidMessage;
                    }
                    try self.writeValue(rest[0..end], value.structure[index], depth + 1);
                    index += 1;
                    rest = rest[end..];
                }
                if (rest.len == 0 or index != value.structure.len) {
                    return error.InvalidMessage;
                }
            },
            '{' => {
                const key_end = typeEnd(signature[1..]) orelse return error.InvalidSignature;
                const key_signature = signature[1 .. key_end + 1];
                const value_start = 1 + key_end;
                const value_end =
                    typeEnd(signature[value_start..]) orelse return error.InvalidSignature;
                const value_signature = signature[value_start .. value_start + value_end];
                for (value.dict) |entry| {
                    try self.pad(8);
                    try self.writeValue(key_signature, entry.key, depth + 1);
                    try self.writeValue(value_signature, entry.value, depth + 1);
                }
            },
            else => return error.InvalidSignature,
        }
    }

    fn writeInt(self: *Writer, comptime T: type, value: T, size: usize) Error!void {
        try self.pad(size);
        var buffer: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &buffer, value, .little);
        try self.appendBytes(buffer[0..size]);
    }

    fn writeArray(
        self: *Writer,
        element_signature: []const u8,
        items: []const Value,
        depth: usize,
    ) Error!void {
        var content = Writer.init(self.allocator);
        defer content.deinit();
        for (items) |item| {
            try content.writeValue(element_signature, item, depth + 1);
        }
        try self.pad(4);
        try self.writeU32Raw(@intCast(content.len()));
        try self.pad(alignmentOf(element_signature));
        try self.appendBytes(content.bytes());
    }
};

/// Encode a complete message, including the header field array and body
/// padding. The returned slice is owned by the caller.
pub fn encodeMessage(allocator: std.mem.Allocator, message: Message) Error![]u8 {
    var all_fields = std.ArrayList(HeaderField).empty;
    defer all_fields.deinit(allocator);
    try all_fields.appendSlice(allocator, message.fields);
    var has_signature = false;
    for (message.fields) |field| {
        if (field.code == .signature) {
            has_signature = true;
        }
    }
    // The receiver cannot parse the body without its signature, so add the
    // field automatically instead of trusting every caller to remember it.
    if (!has_signature and message.body_signature.len > 0) {
        try all_fields.append(allocator, .{
            .code = .signature,
            .signature = "g",
            .value = .{ .signature = message.body_signature },
        });
    }

    var fields = Writer.init(allocator);
    defer fields.deinit();
    for (all_fields.items) |field| {
        try fields.pad(8);
        try fields.writeByte(@backingInt(field.code));
        try fields.writeSignature(field.signature);
        try fields.writeValue(field.signature, field.value, 0);
    }

    var out = Writer.init(allocator);
    errdefer out.deinit();
    try out.writeByte('l');
    try out.writeByte(@backingInt(message.type));
    try out.writeByte(message.flags);
    try out.writeByte(1);
    try out.writeU32Raw(0); // Body length is patched after the body is written.
    try out.writeU32Raw(message.serial);
    try out.writeU32(@intCast(fields.len()));
    try out.pad(8);
    try out.appendBytes(fields.bytes());

    // Padding inside the body is relative to the start of the message, so
    // write the values into the message itself instead of a fresh buffer.
    // An empty body still ends on an eight-byte boundary; adding padding at
    // the *end* of a message would be read as the start of the next one.
    try out.pad(bodyAlignment(message.body_signature));
    const body_start = out.len();
    var rest = message.body_signature;
    var index: usize = 0;
    while (rest.len > 0) {
        const end = typeEnd(rest) orelse return error.InvalidSignature;
        if (index >= message.body.len) {
            return error.InvalidMessage;
        }
        try out.writeValue(rest[0..end], message.body[index], 0);
        index += 1;
        rest = rest[end..];
    }
    if (index != message.body.len) {
        return error.InvalidMessage;
    }
    std.mem.writeInt(u32, out.list.items[4..8], @intCast(out.len() - body_start), .little);
    return out.list.toOwnedSlice(allocator);
}

pub const Reader = struct {
    bytes: []const u8,
    pos: usize = 0,
    allocator: std.mem.Allocator,
    fds: []const u32 = &.{},

    pub fn pad(self: *Reader, alignment: usize) Error!void {
        const rem = self.pos % alignment;
        if (rem == 0) {
            return;
        }
        const count = alignment - rem;
        if (count > self.bytes.len - self.pos) {
            return error.UnexpectedEof;
        }
        self.pos += count;
    }

    pub fn readByte(self: *Reader) Error!u8 {
        if (self.pos >= self.bytes.len) {
            return error.UnexpectedEof;
        }
        const value = self.bytes[self.pos];
        self.pos += 1;
        return value;
    }

    fn readInt(self: *Reader, comptime T: type) Error!T {
        const size = @sizeOf(T);
        try self.pad(size);
        if (size > self.bytes.len - self.pos) {
            return error.UnexpectedEof;
        }
        const value = std.mem.readInt(T, self.bytes[self.pos..][0..size], .little);
        self.pos += size;
        return value;
    }

    fn readString(self: *Reader) Error![]const u8 {
        const length = try self.readInt(u32);
        if (length > self.bytes.len - self.pos or length + 1 > self.bytes.len - self.pos) {
            return error.UnexpectedEof;
        }
        const value = self.bytes[self.pos .. self.pos + length];
        self.pos += length;
        if (self.bytes[self.pos] != 0) {
            return error.InvalidMessage;
        }
        self.pos += 1;
        return value;
    }

    fn readSignature(self: *Reader) Error![]const u8 {
        const length = try self.readByte();
        if (length > self.bytes.len - self.pos or length + 1 > self.bytes.len - self.pos) {
            return error.UnexpectedEof;
        }
        const value = self.bytes[self.pos .. self.pos + length];
        self.pos += length;
        if (self.bytes[self.pos] != 0) {
            return error.InvalidMessage;
        }
        self.pos += 1;
        return value;
    }

    pub fn readVariant(self: *Reader, depth: usize) Error!Value {
        const signature = try self.readSignature();
        const value = try self.readValue(signature, depth + 1);
        const stored = try self.allocator.create(Value);
        stored.* = value;
        return .{ .variant = .{ .signature = signature, .value = stored } };
    }

    pub fn readValue(self: *Reader, signature: []const u8, depth: usize) Error!Value {
        if (depth > MAX_DEPTH or signature.len == 0) {
            return error.InvalidSignature;
        }
        switch (signature[0]) {
            'y' => return .{ .byte = try self.readByte() },
            'b' => return .{ .boolean = (try self.readInt(u32)) != 0 },
            'n' => return .{ .int16 = try self.readInt(i16) },
            'q' => return .{ .uint16 = try self.readInt(u16) },
            'i' => return .{ .int32 = try self.readInt(i32) },
            'u' => return .{ .uint32 = try self.readInt(u32) },
            'x' => return .{ .int64 = try self.readInt(i64) },
            't' => return .{ .uint64 = try self.readInt(u64) },
            'd' => return .{ .double = @bitCast(try self.readInt(u64)) },
            's' => return .{ .string = try self.readString() },
            'o' => return .{ .object_path = try self.readString() },
            'g' => return .{ .signature = try self.readSignature() },
            'h' => {
                const index = try self.readInt(u32);
                if (index >= self.fds.len) {
                    return error.InvalidMessage;
                }
                return .{ .unix_fd = self.fds[index] };
            },
            'v' => return self.readVariant(depth + 1),
            'a' => {
                const length = try self.readInt(u32);
                const element_signature = signature[1..];
                const end = typeEnd(element_signature) orelse return error.InvalidSignature;
                const element = element_signature[0..end];
                try self.pad(alignmentOf(element));
                if (length > self.bytes.len - self.pos) {
                    return error.UnexpectedEof;
                }
                const limit = self.pos + length;
                var items = std.ArrayList(Value).empty;
                while (self.pos < limit) {
                    try items.append(self.allocator, try self.readValue(element, depth + 1));
                }
                if (self.pos != limit) {
                    return error.InvalidMessage;
                }
                return .{ .array = .{
                    .element_signature = element,
                    .items = try items.toOwnedSlice(self.allocator),
                } };
            },
            '(', '{' => {
                const closing: u8 = if (signature[0] == '(') ')' else '}';
                try self.pad(8);
                var rest = signature[1..];
                var values = std.ArrayList(Value).empty;
                while (rest.len > 0 and rest[0] != closing) {
                    const end = typeEnd(rest) orelse return error.InvalidSignature;
                    try values.append(self.allocator, try self.readValue(rest[0..end], depth + 1));
                    rest = rest[end..];
                }
                if (rest.len == 0) {
                    return error.InvalidSignature;
                }
                const slice = try values.toOwnedSlice(self.allocator);
                if (closing == ')') {
                    return .{ .structure = slice };
                }
                if (slice.len != 2) {
                    self.allocator.free(slice);
                    return error.InvalidMessage;
                }
                // The entry must outlive this frame: a pointer to a local
                // array literal would dangle as soon as readValue returns.
                const entry = try self.allocator.create(DictEntry);
                entry.* = .{ .key = slice[0], .value = slice[1] };
                self.allocator.free(slice);
                return .{ .dict = entry[0..1] };
            },
            else => return error.InvalidSignature,
        }
    }
};

/// Decode one message from a complete byte slice. `fds` holds the file
/// descriptors received alongside it, indexed by the `h` values in the body.
pub fn decodeMessage(
    allocator: std.mem.Allocator,
    bytes: []const u8,
    fds: []const u32,
) Error!Message {
    if (bytes.len < 16 or bytes[0] != 'l' or bytes[3] != 1) {
        return error.InvalidMessage;
    }
    const message_type: MessageType = switch (bytes[1]) {
        1 => .method_call,
        2 => .method_return,
        3 => .error_reply,
        4 => .signal,
        else => return error.InvalidMessage,
    };
    const body_len = std.mem.readInt(u32, bytes[4..8], .little);
    const serial = std.mem.readInt(u32, bytes[8..12], .little);
    const fields_len = std.mem.readInt(u32, bytes[12..16], .little);
    if (fields_len > bytes.len - 16) {
        return error.InvalidMessage;
    }
    const fields_end = 16 + fields_len;

    var reader = Reader{ .bytes = bytes, .pos = 16, .allocator = allocator, .fds = fds };
    try reader.pad(8);
    var fields = std.ArrayList(HeaderField).empty;
    while (reader.pos < fields_end) {
        try reader.pad(8);
        const code: FieldCode = switch (try reader.readByte()) {
            1 => .path,
            2 => .interface,
            3 => .member,
            4 => .error_name,
            5 => .reply_serial,
            6 => .destination,
            7 => .sender,
            8 => .signature,
            9 => .unix_fds,
            else => return error.InvalidMessage,
        };
        const variant = try reader.readVariant(0);
        try fields.append(allocator, .{
            .code = code,
            .signature = variant.variant.signature,
            .value = variant.variant.value.*,
        });
        allocator.destroy(@constCast(variant.variant.value));
    }

    var body_signature: []const u8 = "";
    for (fields.items) |field| {
        if (field.code == .signature) {
            body_signature = field.value.signature;
        }
    }
    try reader.pad(bodyAlignment(body_signature));
    if (body_len > bytes.len - reader.pos) {
        return error.UnexpectedEof;
    }
    const body_end = reader.pos + body_len;
    var body = std.ArrayList(Value).empty;
    var rest = body_signature;
    while (rest.len > 0) {
        const end = typeEnd(rest) orelse return error.InvalidSignature;
        try body.append(allocator, try reader.readValue(rest[0..end], 0));
        rest = rest[end..];
    }
    if (reader.pos != body_end) {
        return error.InvalidMessage;
    }

    return .{
        .type = message_type,
        .flags = bytes[2],
        .serial = serial,
        .fields = try fields.toOwnedSlice(allocator),
        .body_signature = body_signature,
        .body = try body.toOwnedSlice(allocator),
        .raw = bytes,
        .fds = fds,
    };
}

test "typeEnd walks nested signatures" {
    try std.testing.expectEqual(1, typeEnd("s").?);
    try std.testing.expectEqual(5, typeEnd("a{sv}").?);
    try std.testing.expectEqual(4, typeEnd("(su)").?);
    try std.testing.expectEqual(null, typeEnd("a{sv"));
}

test "encode a Hello method call" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const bytes = try encodeMessage(allocator, .{
        .type = .method_call,
        .flags = 0,
        .serial = 1,
        .fields = &.{
            .{
                .code = .path,
                .signature = "o",
                .value = .{ .object_path = "/org/freedesktop/DBus" },
            },
            .{ .code = .member, .signature = "s", .value = .{ .string = "Hello" } },
            .{
                .code = .destination,
                .signature = "s",
                .value = .{ .string = "org.freedesktop.DBus" },
            },
            .{
                .code = .interface,
                .signature = "s",
                .value = .{ .string = "org.freedesktop.DBus" },
            },
        },
    });
    defer allocator.free(bytes);

    // The fixed header says little endian, method call, version 1, empty
    // body and serial 1. Decoding must recover every header field exactly.
    try std.testing.expectEqual('l', bytes[0]);
    try std.testing.expectEqual(1, bytes[1]);
    try std.testing.expectEqual(1, bytes[3]);
    try std.testing.expectEqual(0, std.mem.readInt(u32, bytes[4..8], .little));
    try std.testing.expectEqual(1, std.mem.readInt(u32, bytes[8..12], .little));
    const decoded = try decodeMessage(allocator, bytes, &.{});
    try std.testing.expectEqualStrings("/org/freedesktop/DBus", decoded.field(.path).?.object_path);
    try std.testing.expectEqualStrings("Hello", decoded.field(.member).?.string);
    try std.testing.expectEqualStrings(
        "org.freedesktop.DBus",
        decoded.field(.destination).?.string,
    );
}

test "round trip a Response signal body" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const token = Value{ .string = "a-token" };
    const variant = try makeVariant(allocator, "s", token);
    // Each `{sv}` element of the array is one dict entry, represented by a
    // Value.dict holding a single entry.
    const entries = [_]Value{
        .{ .dict = &.{.{ .key = .{ .string = "restore_token" }, .value = variant }} },
        .{ .dict = &.{.{ .key = .{ .string = "devices" }, .value = try makeVariant(
            allocator,
            "u",
            .{ .uint32 = 3 },
        ) }} },
    };
    const bytes = try encodeMessage(allocator, .{
        .type = .signal,
        .serial = 7,
        .fields = &.{
            .{
                .code = .path,
                .signature = "o",
                .value = .{ .object_path = "/org/freedesktop/portal/desktop/request/a/token" },
            },
            .{ .code = .member, .signature = "s", .value = .{ .string = "Response" } },
            .{
                .code = .interface,
                .signature = "s",
                .value = .{ .string = "org.freedesktop.portal.Request" },
            },
            .{ .code = .signature, .signature = "g", .value = .{ .signature = "ua{sv}" } },
        },
        .body_signature = "ua{sv}",
        .body = &.{
            .{ .uint32 = 0 },
            .{ .array = .{ .element_signature = "{sv}", .items = &entries } },
        },
    });
    const decoded = try decodeMessage(allocator, bytes, &.{});
    try std.testing.expectEqual(.signal, decoded.type);
    try std.testing.expectEqualStrings("ua{sv}", decoded.body_signature);
    try std.testing.expectEqual(0, decoded.body[0].uint32);
    const dict = decoded.body[1].array.items[0].dict;
    try std.testing.expectEqualStrings("restore_token", dict[0].key.string);
    try std.testing.expectEqualStrings("s", dict[0].value.variant.signature);
    try std.testing.expectEqualStrings("a-token", dict[0].value.variant.value.string);
}

test "decode a hand-built method return with a string body" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    // Fixed header: little endian, method return, version 1, a nine-byte
    // string body (u32 length, four bytes, terminator), serial 2, and a
    // seven-byte field array whose only field declares that body signature.
    // One pad byte aligns the body to four.
    const bytes = [_]u8{
        'l', 2,   0,   1,
        9,   0,   0,   0,
        2,   0,   0,   0,
        7,   0,   0,   0,
        8,   1,   'g', 0,
        1,   's', 0,   0,
        4,   0,   0,   0,
        ':', '1', '.', '4',
        0,
    };
    const message = try decodeMessage(allocator, &bytes, &.{});
    try std.testing.expectEqual(.method_return, message.type);
    try std.testing.expectEqualStrings("s", message.body_signature);
    try std.testing.expectEqualStrings(":1.4", message.body[0].string);
}

test "decode a file descriptor from control data" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();

    const bytes = try encodeMessage(allocator, .{
        .type = .method_return,
        .serial = 3,
        .fields = &.{},
        .body_signature = "h",
        .body = &.{.{ .unix_fd = 0 }},
    });
    const message = try decodeMessage(allocator, bytes, &.{42});
    try std.testing.expectEqual(42, message.body[0].unix_fd);
    try std.testing.expectError(error.InvalidMessage, decodeMessage(allocator, bytes, &.{}));
}
