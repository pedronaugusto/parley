//! What a description reads and writes, held to what strand's own reader and
//! writer do for the same type: the values, the errors and where they are said
//! to be, the text, and what each counts against the limits.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const described = @import("described.zig");

const testing = std.testing;
const debug = @import("builtin").optimize == .debug;
const json = strand.json;
const Pairs = strand.core.Pairs;
const gen = shakedown.gen;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const Limits = strand.core.Limits;
const Diagnostics = strand.core.Diagnostics;
const Form = described.Form;

// The types, one of each kind there is: strand reads and writes them by their
// options and by what hooks and codecs they have, and the description by those
// and their forms.

const Color = union(enum) {
    red,
    other: []const u8,

    pub const strand_form: Form = .words;
    pub fn of(word: []const u8) Color {
        return if (std.mem.eql(u8, word, "red")) .red else .{ .other = word };
    }
    pub fn text(color: Color) []const u8 {
        return switch (color) {
            .red => "red",
            .other => |word| word,
        };
    }
    pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Color {
        return of(try access.read([]const u8));
    }
    pub fn strandSerialize(color: Color, access: anytype) @TypeOf(access.*).Error!void {
        try access.write(text(color));
    }
};

const Level = enum(u32) {
    low = 1,
    _,

    pub const strand_form: Form = .number;
    pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Level {
        return @fromBackingInt(try access.read(u32)); // safe: the enum is open
    }
    pub fn strandSerialize(level: Level, access: anytype) @TypeOf(access.*).Error!void {
        try access.write(@as(u32, @backingInt(level)));
    }
};

const Anything = struct {
    pub const strand_form: Form = .passed;
    pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Anything {
        try access.skip();
        return .{};
    }
};

const Something = struct {
    pub const strand_form: Form = .present;
    pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Something {
        _ = try access.read(?Anything) orelse return error.CustomRejected;
        return .{};
    }
};

const OrNull = struct {
    pub const strand_form: Form = .or_null;
    pub fn decode(access: anytype) @TypeOf(access.*).Error!?i32 {
        return access.read(?i32);
    }
    pub fn encode(value: ?i32, access: anytype) @TypeOf(access.*).Error!void {
        try access.write(value);
    }
};

const LeftOutOrNull = struct {
    pub const strand_form: Form = .left_out_or_null;
    pub fn decode(access: anytype) @TypeOf(access.*).Error!??[]const u8 {
        return try access.read(?[]const u8);
    }
    pub fn encode(value: ??[]const u8, access: anytype) @TypeOf(access.*).Error!void {
        try access.write(value orelse null);
    }
    pub fn isLeftOut(value: ??[]const u8) bool {
        return value == null;
    }
};

const Shade = struct { shade: f64 };
const Choice = union(enum) {
    word: []const u8,
    color: struct { kind: enum { color } = .color, color: Color },
    shade: Shade,
    nodes: []const Node,

    pub const strand = .{ .untagged = true };
    pub const strand_form: Form = .{ .choice = Read };
    const Read = union(enum) {
        word: []const u8,
        color: @FieldType(Choice, "color"),
        not_tone: struct { tone: Something },
        not_hue: struct { hue: Anything },
        shade: Shade,
        nodes: []const Node,

        pub const strand = .{ .untagged = true };
    };
    pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Choice {
        return switch (try access.read(Read)) {
            .not_tone, .not_hue => error.CustomRejected,
            inline else => |value, arm| @unionInit(Choice, @tagName(arm), value),
        };
    }
    pub fn strandSerialize(choice: Choice, access: anytype) @TypeOf(access.*).Error!void {
        switch (choice) {
            inline else => |value| try access.write(value),
        }
    }
};
const Plain = union(enum) {
    flag: bool,
    count: u32,
    pair: [2]u32,

    pub const strand = .{ .untagged = true };
};

const Node = struct {
    node_id: i32,
    kind: enum { node } = .node,
    text: ?[]const u8 = null,
    or_null: ?i32,
    left_out: ??[]const u8 = null,
    color: ?Color = null,
    level: ?Level = null,
    choice: ?Choice = null,
    plain: ?Plain = null,
    any_value: ?json.Raw = null,
    sizes: ?Pairs([]const u8, []const Shade) = null,
    items: ?[]const Node = null,
    parent: ?*const Node = null,
    nothing: ?struct {} = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .or_null = .{ .codec = OrNull },
        .left_out = .{ .codec = LeftOutOrNull, .omit_if = LeftOutOrNull.isLeftOut },
        .any_value = .{ .name = "any" },
    } };
};

const Own = struct {
    weight: f32 = 1,
    tags: []const []const u8 = &.{},
    note: ?[]const u8 = null,
    is_kept: bool = false,
    unit: []const u8 = "g",
    sorts: []const []const u8 = &.{ "a", "bc" },
    shade: Color = .of("green"),
    place: struct { across: u32 = 1, down: ?bool = null } = .{},
    most: ?u32 = 7,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{ .is_kept = .{ .omit = .default_value }, .unit = .{ .omit = .default_value }, .most = .{ .omit = .null_value }, .weight = .{ .name = "kg" } } };
};
/// Two records as one, by strand and by their description.
const Both = struct {
    base: Node,
    own: Own,

    pub const strand = .{ .fields = .{ .base = .{ .flatten = true }, .own = .{ .flatten = true } } };
};
const Joined = struct {
    base: Node,
    own: Own,

    pub const strand_form: Form = .joined;
    pub const strandDeserialize = described.Hooks(@This()).read;
    pub const strandSerialize = described.Hooks(@This()).write;
};

/// `T` read and written by its description.
fn Described(comptime T: type) type {
    return struct {
        value: T,

        pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!@This() {
            return .{ .value = try described.Hooks(T).read(access) };
        }
        pub fn strandSerialize(self: @This(), access: anytype) @TypeOf(access.*).Error!void {
            return described.Hooks(T).write(self.value, access);
        }
    };
}

/// Writes JSON that is a node's, or nearly.
const Nodes = struct {
    source: *shakedown.Source,
    w: *Writer,
    depth: usize = 0,

    const Members = struct { []const u8, []const []const u8 };
    const members = [_]Members{
        .{ "nodeId", &.{ "0", "-7", "2147483648", "1e1", "1.5" } },
        .{ "kind", &.{ "\"node\"", "\"other\"", "3" } },
        .{ "text", &.{ "\"\"", "\"a word\"", "\"\\u00e9\\n\"", "\"\\ud800\"", "null", "7" } },
        .{ "orNull", &.{ "null", "3", "\"3\"" } },
        .{ "leftOut", &.{ "null", "\"x\"", "false" } },
        .{ "color", &.{ "\"red\"", "\"green\"", "null", "{}" } },
        .{ "level", &.{ "1", "77", "-1" } },
        .{ "choice", &.{ "\"red\"", "{\"kind\":\"color\",\"color\":\"red\"}", "{\"color\":\"blue\"}", "{\"shade\":1,\"tone\":2}", "{\"shade\":1,\"tone\":null}", "{\"shade\":1,\"hue\":null}", "{\"shade\":0.5}", "[]", "[1]", "true" } },
        .{ "plain", &.{ "true", "4294967295", "[1,2]", "[1,2,3]", "4294967296" } },
        .{ "any", &.{ "{\"a\":[1,null,{}]}", "{\"a\":1,\"a\":2}", "\"x\"", "[[[[[[]]]]]]" } },
        .{ "sizes", &.{ "{}", "{\"a\":[{\"shade\":1}],\"b\":[]}", "{\"a\":[],\"a\":[{\"shade\":1}]}", "{\"a\":{}}" } },
        .{ "nothing", &.{ "{}", "{\"x\":1}", "[]" } },
        .{ "x", &.{"1"} },
        .{ "y", &.{"[{}]"} },
        .{ "kg", &.{ "0.5", "\"heavy\"" } },
        .{ "tags", &.{ "[\"a\",\"b\"]", "[]", "[1]" } },
        .{ "note", &.{ "\"n\"", "null" } },
        .{ "isKept", &.{ "true", "false", "0" } },
        .{ "unit", &.{ "\"t\"", "\"g\"", "null" } },
        .{ "sorts", &.{ "[]", "[\"d\"]" } },
        .{ "shade", &.{ "\"red\"", "1" } },
        .{ "place", &.{ "{\"across\":2}", "{\"down\":true}", "[]" } },
        .{ "most", &.{ "null", "3" } },
    };

    fn chance(n: Nodes, in: u8) bool {
        return gen.intRange(n.source, u8, 1, in) == 1;
    }
    fn node(n: *Nodes) Writer.Error!void {
        n.depth += 1;
        defer n.depth -= 1;
        try n.w.writeByte('{');
        var first = true;
        for (members) |member| {
            const is_needed = std.mem.eql(u8, member[0], "nodeId") or std.mem.eql(u8, member[0], "orNull");
            if (if (is_needed) n.chance(12) else !n.chance(6)) continue;
            for (0..if (n.chance(20)) 2 else 1) |_| {
                try n.name(member[0], &first);
                // The first are right, more often than not.
                try n.w.writeAll(member[1][if (n.chance(3)) gen.intRange(n.source, usize, 0, member[1].len - 1) else 0]);
            }
        }
        // More members that no field has than are compared one by one.
        if (n.chance(8)) for (0..gen.intRange(n.source, u8, 1, 14)) |i| {
            try n.name("z", &first);
            try n.w.print("{d}", .{i});
        };
        if (n.chance(8)) for (0..gen.intRange(n.source, u8, 7, 12)) |i| {
            if (!first) try n.w.writeByte(',');
            first = false;
            try n.w.print("\"n{d}\":0", .{if (n.chance(40)) 0 else i});
        };
        if (n.depth < 4 and n.chance(2)) {
            try n.name("parent", &first);
            try n.node();
        }
        if (n.depth < 4 and n.chance(2)) {
            try n.name(if (n.chance(4)) "choice" else "items", &first);
            try n.w.writeByte('[');
            for (0..gen.intRange(n.source, u8, 0, 3)) |i| {
                if (i != 0) try n.w.writeByte(',');
                try n.node();
            }
            try n.w.writeByte(']');
        }
        try n.w.writeByte('}');
    }
    /// A member's name, now and then in another case or spelled by an escape.
    fn name(n: *Nodes, text: []const u8, first: *bool) Writer.Error!void {
        if (!first.*) try n.w.writeByte(',');
        first.* = false;
        try n.w.writeByte('"');
        const how = gen.intRange(n.source, u8, 0, 40);
        for (text, 0..) |c, i| {
            if (how == 1 and i == 0) {
                try n.w.writeByte(std.ascii.toUpper(c));
            } else if (how == 2 and c == 's') {
                try n.w.writeAll("\u{17f}");
            } else if (how == 2 and c == 'k') {
                try n.w.writeAll("\u{212a}");
            } else if (how == 3 and i == 1) {
                try n.w.print("\\u{x:0>4}", .{c});
            } else try n.w.writeByte(c);
        }
        try n.w.writeAll("\":");
    }
};

const limit_names = [_][]const u8{ "depth", "items", "container_items", "string_bytes", "key_bytes", "numeric_bytes", "allocation_bytes", "work", "output_bytes" };
/// More of any limit than what is read here takes.
const enough = 1 << 22;

fn limited(which: usize, n: usize) Limits {
    var limits: Limits = .{};
    inline for (limit_names, 0..) |name, i| if (i == which) {
        // `Described` is a hook itself, which a depth of none has no room for.
        @field(limits, name) = if (@FieldType(Limits, name) != usize) .fromRaw(n) else if (i == 0) @max(n, 1) else n;
    };
    return limits;
}

fn Outcome(comptime T: type) type {
    return struct { value: ?T = null, err: ?anyerror = null, diagnostics: Diagnostics = .{} };
}
fn readAs(comptime T: type, gpa: Allocator, bytes: []const u8, options: json.ParseOptions) Outcome(T) {
    var result: Outcome(T) = .{};
    var with = options;
    with.diagnostics = &result.diagnostics;
    result.value = json.parseLeaky(T, gpa, bytes, with) catch |err| {
        result.err = err;
        return result;
    };
    return result;
}
const Written = struct { err: ?anyerror, text: []const u8 };
fn writeAs(gpa: Allocator, room: Allocator, value: anytype, options: json.WriteOptions) Written {
    var out: Writer.Allocating = .init(gpa);
    var with = options;
    with.gpa = room;
    const err: ?anyerror = if (json.write(&out.writer, value, with)) null else |e| e;
    return .{ .err = err, .text = out.written() };
}
fn expectSameError(expected: ?anyerror, actual: ?anyerror) !void {
    try testing.expectEqualStrings(if (expected) |err| @errorName(err) else "", if (actual) |err| @errorName(err) else "");
}

/// Memory for each of two ways, empty at the start of every call: what a call takes, and so
/// where its limit is, depends on whether a list grows in place.
const Rooms = struct {
    strands: std.heap.FixedBufferAllocator,
    described: std.heap.FixedBufferAllocator,

    fn init(gpa: Allocator) !Rooms {
        return .{
            .strands = .init(try gpa.alignedAlloc(u8, .fromByteUnits(4096), 256 << 10)),
            .described = .init(try gpa.alignedAlloc(u8, .fromByteUnits(4096), 256 << 10)),
        };
    }
    fn empty(room: *std.heap.FixedBufferAllocator) Allocator {
        room.reset();
        return room.allocator();
    }
};

/// A type as strand reads it, and one that is read by its description.
fn Comparison(comptime ByStrand: type, comptime ByDescription: type) type {
    return struct {
        fn read(rooms: *Rooms, bytes: []const u8, options: json.ParseOptions) !?anyerror {
            const expected = readAs(ByStrand, Rooms.empty(&rooms.strands), bytes, options);
            const actual = readAs(ByDescription, Rooms.empty(&rooms.described), bytes, options);
            try expectSameError(expected.err, actual.err);
            var diagnostics = actual.diagnostics;
            // Spent on the value itself, before its hook is called.
            const is_before = expected.err != null and (expected.err.? == error.WorkLimit or expected.err.? == error.ItemLimit) and expected.diagnostics.path.len == 0;
            if (is_before and diagnostics.expected == .unknown) diagnostics.expected = expected.diagnostics.expected;
            try testing.expectEqualDeep(expected.diagnostics, diagnostics);
            return expected.err;
        }
        fn write(gpa: Allocator, rooms: *Rooms, expected: ByStrand, actual: ByDescription, options: json.WriteOptions) !void {
            const a = writeAs(gpa, Rooms.empty(&rooms.strands), expected, options);
            const b = writeAs(gpa, Rooms.empty(&rooms.described), actual, options);
            // Whatever the limit: what one writes the other does, so the least that is enough for a
            // value is the same for both.
            try testing.expectEqual(a.err == null, b.err == null);
            if (!try isEitherFault(gpa, rooms, expected, options, a.err, b.err)) try expectSameError(a.err, b.err);
            // What is written before an error is as much as a buffer let go: a name and its
            // colon are one piece for strand, and not here.
            const both = if (a.err == null) @max(a.text.len, b.text.len) else @min(a.text.len, b.text.len);
            try testing.expectEqualStrings(a.text[0..@min(both, a.text.len)], b.text[0..@min(both, b.text.len)]);
        }

        /// Whether both are refused, each for the limit that `options` lower or for the fault the
        /// value has without that: of the output's limit and the work's alone. What is written
        /// is counted as both, a buffer at a time, so which of the two is met first is a matter
        /// of how full the buffer is: strand's own answer changes with its caller's. strand
        /// writes a name with its comma and colon as one piece, which it offers only for a name
        /// known when it is compiled, and a description writes three. Once strand writes any
        /// name as one piece the two are the same again, and this goes.
        fn isEitherFault(gpa: Allocator, rooms: *Rooms, value: ByStrand, options: json.WriteOptions, a: ?anyerror, b: ?anyerror) !bool {
            const usual: Limits = .{};
            var roomy = options;
            roomy.limits.output_bytes = usual.output_bytes;
            roomy.limits.work = usual.work;
            const limit: anyerror = if (options.limits.work != usual.work) error.WorkLimit else if (!std.meta.eql(options.limits.output_bytes, usual.output_bytes)) error.OutputLimit else return false;
            const own = writeAs(gpa, Rooms.empty(&rooms.strands), value, roomy).err orelse return false;
            for ([_]?anyerror{ a, b }) |err| if (err == null or (err.? != own and err.? != limit)) return false;
            return true;
        }

        fn any(_: void, case: *shakedown.Case) !void {
            const gpa = case.gpa;
            const source = case.source;
            var out: Writer.Allocating = .init(gpa);
            var nodes: Nodes = .{ .source = source, .w = &out.writer };
            try nodes.node();
            var bytes = out.written();
            if (nodes.chance(8)) {
                const at = gen.intRange(source, usize, 0, bytes.len - 1);
                if (gen.boolean(source)) bytes = bytes[0..at] else bytes[at] = gen.oneOf(source, u8, "{}[]\",: 0a\\\x00\xff");
            }
            var options: json.ParseOptions = .{
                .ignore_unknown_fields = !nodes.chance(6),
                .duplicates = gen.enumValue(source, json.Duplicates),
                .names = gen.enumValue(source, strand.core.Names),
                .invalid_unicode = gen.enumValue(source, strand.core.InvalidUnicode),
                .raw = gen.enumValue(source, strand.core.RawCheck),
            };
            var rooms: Rooms = try .init(gpa);
            const err = try read(&rooms, bytes, options);
            // The least of a limit that is enough for one is for the other.
            const which = gen.intRange(source, usize, 0, limit_names.len - 2);
            var low: usize = 0;
            var high: usize = enough;
            while (low < high) {
                const middle = low + (high - low) / 2;
                options.limits = limited(which, middle);
                if (std.meta.eql(readAs(ByStrand, Rooms.empty(&rooms.strands), bytes, options).err, err)) high = middle else low = middle + 1;
            }
            for ([_]usize{ low, low -| 1, gen.intRange(source, usize, 0, low) }) |n| {
                options.limits = limited(which, n);
                _ = try read(&rooms, bytes, options);
            }
            options.limits = .{};
            // Where an allocation fails, it is the same one.
            const at = gen.intRange(source, usize, 0, 24);
            var ours: testing.FailingAllocator = .init(Rooms.empty(&rooms.described), .{ .fail_index = at });
            var theirs: testing.FailingAllocator = .init(Rooms.empty(&rooms.strands), .{ .fail_index = at });
            try expectSameError(readAs(ByStrand, theirs.allocator(), bytes, options).err, readAs(ByDescription, ours.allocator(), bytes, options).err);
            try testing.expectEqual(theirs.allocated_bytes, ours.allocated_bytes);

            const expected = readAs(ByStrand, gpa, bytes, options).value orelse return;
            const actual = readAs(ByDescription, gpa, bytes, options).value.?;
            if (@hasField(ByDescription, "value")) try testing.expectEqualDeep(expected, actual.value) else {
                try testing.expectEqualDeep(expected.base, actual.base);
                try testing.expectEqualDeep(expected.own, actual.own);
            }
            var writing: json.WriteOptions = .{ .nulls = if (gen.boolean(source)) .omit else .write, .raw = options.raw };
            try write(gpa, &rooms, expected, actual, writing);
            const other = gen.intRange(source, usize, 0, limit_names.len - 1);
            const text = writeAs(gpa, Rooms.empty(&rooms.strands), expected, writing);
            low = 0;
            high = enough;
            while (low < high) {
                const middle = low + (high - low) / 2;
                writing.limits = limited(other, middle);
                if (std.meta.eql(writeAs(gpa, Rooms.empty(&rooms.strands), expected, writing).err, text.err)) high = middle else low = middle + 1;
            }
            for ([_]usize{ low, low -| 1 }) |n| {
                writing.limits = limited(other, n);
                try write(gpa, &rooms, expected, actual, writing);
            }
        }
    };
}

/// A number where a word belongs, longer than a number may be, in text whose raw values are
/// checked for syntax alone.
const node_tapes = [_][]const u8{
    "0:0:0:0:0:2:0:1:1:0:1:1:0:1:0:1:1:1:1:1:1:0:1:0:0:1:1:1:1:1:0:1:0:1:1:1:1:1:1:1:0:0:0:1:1:0:0:1:0:1:1:0:1:0:1:1:0:0:0:0:0:0:0:0:0:1:0:1:1:1:0:1:0:0:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1:5",
    "0:0:1:0:0:2:1:0:1:0:1:0:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:1:0:1:1:1:1:0:5:0:0:0:0:0:0:0:0:0:0:0:0:1:0:0:0:0:1:0:0:0:0:1:5",
    "0:0:1:0:0:2:1:0:1:1:1:1:1:1:1:1:0:0:0:0:0:0:0:1:0:0:1:1:0:0:0:2:0:1:1:1:1:0:1:0:1:1:0:1:0:1:1:1:1:1:1:0:0:0:0:1:5",
    // A raw value that is not written, and less work than it takes to find that out.
    "1:1:0:1:1:0:1:0:1:1:1:0:0:0:1:1:1:1:0:1:0:1:1:1:1:1:1:0:1:0:0:0:1:1:1:1:1:1:1:1:1:1:0:0:1:1:0:1:1:1:1:1:0:1:1:0:1:0:1:1:1:0:1:0:1:1:1:1:1:0:1:0:0:1:1:1:1:1:1:1:1:1:1:1:0:0:1:1:0:1:1:1:1:1:0:1:1:1:0:1:0:1:1:0:1:0:1:1:0:1:0:1:1:0:1:0:0:1:1:1:1:1:0:1:0:0:0:1:0:1:0:0:0:1:1:1:1:0:0:1:1:0:1:1:1:1:1:0:1:1:1:1:1:1:0:1:0:0:1:1:0:1:0:1:1:0:0:0:0:0:0:1:1:1:1:1:1:1:1:0:0:0:0:0:0:0:0:1:1:1:0:0:0:2:1:1:0:0:0:1:1:1:1:0:0:0:1:1:1:1:1:1:0:1:0:0:0:1:1:1:1:1:0:1:0:1:1:1:1:1:1:1:1:0:0:0:0:0:0:0:0:0:1:1:1:1:0:1:1:1:1:1:0:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:1:0:1:1:1:0:0:0:1:0:1:1:1:0:0:0:0:0:0:0:0:0:0:0:0:0:1:0:0:1:0:0:1:1:1:1:1:0:1:1:0:1:0:1:0:1:0:1:1:1:0:0:0:0:0:0:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:1:0:0:0:0:1:1:1:0:0:0:0:0:0:0:7",
};
const both_tapes = [_][]const u8{
    "0:0:e:13:0:2:4:2:3:5:1:0:11:16:0:0:3:2:3:0:0:1e:2:d:1:4:5:1:4:0:0:1:1:a:1:5:1:0:12:21:0:0:1:2:3:5:3:5:3:7:0:a:0:0:f:a:0:1:0:9:8:1:0:1:1:1:0:a:23:1:0:4:f:0:3:3:4:3:1:5:3:4:1:5:3:1:5:3:5:4:1:0:28:7:d:26:0:4:1:4:2:0:18:1:f:2:4:2:1:3:1:0:2:c:1:4:5:1:1:3:5:4:1:0:1:4:1:1:1:3:1:1:4:1:0:1:4:1:3:2:1:0:2:4:5:3:0:5:1:27:1:3:4:0:4:9:2:3:4:1:0:5:2:2:1:1:2:0:1:4:2:2:2:5:0:1:0:0:1:1:0:4:4:2:0:d:d:1:1:1:1:0:0:0:2:1:5:1:0:0:1:3:5:4:3:2:4:5:4:0:1:24:2:4:5:2:1:1:1:3:2:1:2:3:5:0:b:13:2:1:2:2:2:1:0:0:10:1:0:4:5:5:2:4:1:1:1:5:3:2:2:2:4:2:4:3:0:5:14:0:0:2:0:2:d:1:4:1:0:11:1b:0:0:5:2:5:2:4:0:11:0:4:2:2:2:0:6:7:2:5:2:2:2:4:1:4:0:1:f:0:6:5:1:1:0:6:2:2:2:1:0:f:2:0:0:2:4:1:4:1:1:1:1:5:5:0:5:9:12:a:1:1:0:8:28:2:0:4:2:3:2:5:3:1:4:2:3:4:0:d:1:2:4:3:3:0:0:20:0:0:2:0:0:2:1:4:4:4:0:2:15:0:1:4:0:1:1:1:1:5:0",
};

test "a type is read and written by its description as strand reads and writes it" {
    try shakedown.check(testing.allocator, {}, Comparison(Node, Described(Node)).any, .{ .cases = if (debug) 1_000 else 10_000, .regressions = &node_tapes });
}

test "two records are read and written by their description as strand does one in the other" {
    try shakedown.check(testing.allocator, {}, Comparison(Both, Joined).any, .{ .cases = if (debug) 500 else 5_000, .regressions = &both_tapes });
}

test "each value of each member is read by a description as strand reads it, whatever little a limit leaves" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var rooms: Rooms = try .init(arena.allocator());
    var buffer: [256]u8 = undefined;
    for (Nodes.members) |member| for (member[1]) |value| {
        // First in its text, or a number before it would be what a limit refuses.
        const text = try std.mem.print(&buffer, "{{\"{s}\":{s},\"nodeId\":0,\"orNull\":null}}", .{ member[0], value });
        errdefer std.debug.print("{s}\n", .{text});
        for (std.enums.values(strand.core.RawCheck)) |raw| for (0..limit_names.len - 1) |which| for (0..40) |n| {
            errdefer std.debug.print("{t}, {s}: {d}\n", .{ raw, limit_names[which], n });
            const options: json.ParseOptions = .{ .ignore_unknown_fields = true, .raw = raw, .limits = limited(which, n) };
            _ = try Comparison(Node, Described(Node)).read(&rooms, text, options);
            _ = try Comparison(Both, Joined).read(&rooms, text, options);
        };
    };
}

test "a value with a fault and too little room is refused for either, and for nothing else" {
    const Each = Comparison(Node, Described(Node));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var rooms: Rooms = try .init(arena.allocator());
    var written: std.heap.ArenaAllocator = .init(testing.allocator);
    defer written.deinit();
    const gpa = written.allocator();
    const long: [buffered]u8 = @splat('a');
    var node: Node = .{ .node_id = 0, .or_null = null, .any_value = .{ .bytes = "{" } };
    // What is before the raw value fills strand's buffer, and the limit is near what has been
    // counted when that goes out.
    for ([_]struct { limit: usize, from: usize, to: usize }{
        .{ .limit = output_bytes, .from = buffered - 60, .to = buffered + 60 },
        .{ .limit = work, .from = 2 * buffered - 120, .to = 2 * buffered + 180 },
    }) |near| {
        var apart: usize = 0;
        for (0..30) |more| for (near.from..near.to) |n| {
            node.text = long[0 .. buffered - 60 + 2 * more];
            const options: json.WriteOptions = .{ .limits = limited(near.limit, n) };
            defer _ = written.reset(.retain_capacity);
            try Each.write(gpa, &rooms, node, .{ .value = node }, options);
            const theirs = writeAs(gpa, Rooms.empty(&rooms.strands), node, options).err.?;
            const ours = writeAs(gpa, Rooms.empty(&rooms.described), Described(Node){ .value = node }, options).err.?;
            if (theirs != ours) apart += 1;
        };
        // That it is never needed would be a reason to take it out.
        errdefer std.debug.print("{s}: never apart\n", .{limit_names[near.limit]});
        try testing.expect(apart != 0);
    }

    node.text = null;
    const tight: json.WriteOptions = .{ .limits = limited(output_bytes, 1) };
    try testing.expect(try Each.isEitherFault(gpa, &rooms, node, tight, error.InvalidRaw, error.OutputLimit));
    try testing.expect(try Each.isEitherFault(gpa, &rooms, node, .{ .limits = limited(work, 1) }, error.WorkLimit, error.InvalidRaw));
    try testing.expect(!try Each.isEitherFault(gpa, &rooms, node, .{ .limits = limited(work, 1) }, error.OutputLimit, error.InvalidRaw));
    try testing.expect(!try Each.isEitherFault(gpa, &rooms, node, .{}, error.InvalidRaw, error.OutputLimit));
    try testing.expect(!try Each.isEitherFault(gpa, &rooms, node, .{ .limits = limited(allocation_bytes, 1) }, error.InvalidRaw, error.OutputLimit));
    try testing.expect(!try Each.isEitherFault(gpa, &rooms, node, tight, error.InvalidRaw, null));
    try testing.expect(!try Each.isEitherFault(gpa, &rooms, node, tight, error.WorkLimit, error.OutputLimit));
    // A value with no fault of its own has only the limit to be refused for.
    node.any_value = null;
    try testing.expect(!try Each.isEitherFault(gpa, &rooms, node, tight, error.InvalidRaw, error.OutputLimit));
}
/// The bytes strand's encoder keeps before it counts them, where its writer has no buffer.
const buffered = 512;
const allocation_bytes = 6;
const work = 7;
const output_bytes = 8;

test "a key given twice in a map is counted and passed over as strand does" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var rooms: Rooms = try .init(arena.allocator());
    for ([_][]const u8{
        "{\"nodeId\":0,\"orNull\":null,\"sizes\":{\"a\":[],\"a\":[{\"shade\":1}],\"a\":[],\"a\":[]}}",
        "{\"nodeId\":0,\"orNull\":null,\"choice\":[{\"nodeId\":0,\"orNull\":null,\"sizes\":{\"a\":[],\"a\":[{\"shade\":1}]}}]}",
    }) |text| for (std.enums.values(json.Duplicates)) |duplicates| for (std.enums.values(strand.core.RawCheck)) |raw| for (1..9) |n| {
        const options: json.ParseOptions = .{ .duplicates = duplicates, .raw = raw };
        var tight = options;
        tight.limits.depth = n;
        _ = try Comparison(Node, Described(Node)).read(&rooms, text, tight);
        tight = options;
        tight.limits.container_items = n;
        _ = try Comparison(Node, Described(Node)).read(&rooms, text, tight);
    };
}

test "a value that holds itself is refused" {
    var node: Node = .{ .node_id = 1, .or_null = null };
    node.parent = &node;
    var buffer: [1024]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    try testing.expectError(error.CycleDetected, json.write(&w, described.Value.of(&node), .{}));
}

test "the one reader and the one writer of every described type are its own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = "[{\"nodeId\":1,\"kind\":\"node\",\"orNull\":null,\"choice\":{\"shade\":0.5}}]";
    const nodes = try described.parseLeaky([]const Node, arena.allocator(), text, .{});
    try testing.expectEqual(0.5, nodes[0].choice.?.shade.shade);
    var out: Writer.Allocating = .init(arena.allocator());
    try json.write(&out.writer, described.Value.of(&nodes), .{ .nulls = .omit });
    try testing.expectEqualStrings(text, out.written());
    try testing.expectError(error.MissingField, described.parseLeaky([]const Node, arena.allocator(), "[{}]", .{}));
    try testing.expect(described.isDescribed(?[]const struct {
        pub const strandDeserialize = described.Hooks(@This()).read;
    }));
    try testing.expect(!described.isDescribed(Node) and !described.isDescribed(Color) and !described.isDescribed(Joined) and !described.isDescribed([]const u8));
}
