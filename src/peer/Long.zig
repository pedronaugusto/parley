//! What is kept of a message too long to hold, whose bytes go by once: its id,
//! and whether it has a method, which an answer has not.
const Long = @This();

const std = @import("std");

/// The longest id kept, as it is written.
const longest_id = 128;

/// How many objects and arrays are open, and whether the outermost is an
/// object.
depth: u32 = 0,
is_object: bool = false,
/// Inside a string, and there after a `\`.
quoted: bool = false,
escaped: bool = false,
/// Whether what is read is a name or the value of `id`, both of the message's
/// own members.
at: enum { elsewhere, name, id } = .elsewhere,
/// That name or value, as it is written; longer than there is room for, it is
/// none of those looked for.
part: [longest_id]u8 = undefined,
part_len: usize = 0,
id_kept: [longest_id]u8 = undefined,
id_len: usize = 0,
has_method: bool = false,

/// The JSON of its `id`; null where it has none, one that is an object or an
/// array, or one too long to keep.
pub fn id(l: *const Long) ?[]const u8 {
    return if (l.id_len == 0) null else l.id_kept[0..l.id_len];
}

/// The next of its bytes.
pub fn feed(l: *Long, bytes: []const u8) void {
    var rest = bytes;
    while (rest.len != 0) {
        // Most of a long message is the inside of a string.
        if (l.quoted and !l.escaped and l.at == .elsewhere) {
            rest = rest[for (rest, 0..) |byte, i| {
                if (byte == '"' or byte == '\\') break i;
            } else return..];
        }
        l.step(rest[0]);
        rest = rest[1..];
    }
}

fn step(l: *Long, byte: u8) void {
    if (l.quoted) {
        if (byte == '"' and !l.escaped) l.quoted = false;
        l.escaped = byte == '\\' and !l.escaped;
        return l.keep(byte);
    }
    switch (byte) {
        '{', '[' => {
            // An id is neither.
            if (l.depth == 0) l.is_object = byte == '{';
            l.begin(if (l.depth == 0 and l.is_object) .name else .elsewhere);
            l.depth +|= 1;
        },
        '}', ']' => {
            if (l.depth == 1) l.valueEnds();
            l.depth -|= 1;
        },
        ',' => if (l.depth == 1) {
            l.valueEnds();
            if (l.is_object) l.begin(.name);
        },
        ':' => if (l.at == .name) {
            const name = l.written();
            if (std.mem.eql(u8, name, "\"method\"")) l.has_method = true;
            l.begin(if (std.mem.eql(u8, name, "\"id\"")) .id else .elsewhere);
        },
        // Before the part or behind it, a blank is none of it.
        ' ', '\t', '\r', '\n' => if (l.part_len != 0 and l.part_len != l.part.len) l.keep(byte),
        else => {
            l.quoted = byte == '"';
            l.keep(byte);
        },
    }
}

fn begin(l: *Long, at: @FieldType(Long, "at")) void {
    l.at = at;
    l.part_len = 0;
}

fn valueEnds(l: *Long) void {
    if (l.at != .id) return;
    const value = l.written();
    l.id_len = value.len;
    @memcpy(l.id_kept[0..value.len], value);
    l.begin(.elsewhere);
}

fn keep(l: *Long, byte: u8) void {
    if (l.at == .elsewhere) return;
    if (l.part_len == l.part.len) return l.begin(.elsewhere);
    l.part[l.part_len] = byte;
    l.part_len += 1;
}

fn written(l: *const Long) []const u8 {
    return std.mem.trim(u8, l.part[0..l.part_len], " \t\r\n");
}

test "an id is found wherever it stands, and a method, however the bytes are cut" {
    const testing = std.testing;
    const cases = [_]struct { []const u8, ?[]const u8, bool }{
        .{ "{\"id\":7,\"method\":\"open\",\"params\":\"0123456789\"}", "7", true },
        .{ "{\"method\":\"open\",\n\"params\":{\"id\":1},\n\"id\": \"a b\" \n}", "\"a b\"", true },
        .{ "{\"jsonrpc\":\"2.0\",\"result\":{\"method\":\"m\",\"id\":[{}]},\"id\":-3}", "-3", false },
        .{ "{\"result\":[\"id\",\"method\",\"\\\",\\\"id\\\":4\"] , \"id\" :\"\\\\\\\"}\"}", "\"\\\\\\\"}\"", false },
        .{ "{\"method\":\"open\",\"params\":\"0123456789\"}", null, true },
        .{ "{\"id\":{\"a\":1},\"result\":1}", null, false },
        .{ "{\"id\":\"" ++ @as([longest_id]u8, @splat('x')) ++ "\",\"result\":1}", null, false },
        // However it is indented.
        .{ "{" ++ @as([longest_id]u8, @splat(' ')) ++ "\"id\":" ++ @as([longest_id]u8, @splat('\t')) ++ "7 }", "7", false },
        .{ "{\"id\":" ++ @as([longest_id]u8, @splat('7')) ++ " \n}", &@as([longest_id]u8, @splat('7')), false },
        .{ "[{\"id\":1,\"method\":\"m\"}]", null, false },
        .{ "not JSON at all, \"id\":4, and long", null, false },
        .{ "}}]]{\"id\":1", null, false },
        .{ "", null, false },
    };
    for (cases) |case| for (1..case[0].len + 2) |step_len| {
        var long: Long = .{};
        var rest = case[0];
        while (rest.len != 0) {
            const n = @min(step_len, rest.len);
            long.feed(rest[0..n]);
            rest = rest[n..];
        }
        if (case[1]) |wanted| try testing.expectEqualStrings(wanted, long.id().?) else try testing.expect(long.id() == null);
        try testing.expect(long.has_method == case[2]);
    };
}
