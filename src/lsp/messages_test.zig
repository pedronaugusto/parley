//! The types held to the protocol's model of itself: whatever a message may
//! be by the model reads as its type here, and is written back with nothing
//! lost and nothing more. The messages are dealt out to several programs, each
//! with every so manyth of them (`group`): one program with them all takes
//! more memory to compile than most machines have to spare.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const group = @import("group");
const parley = @import("parley");
const model_test = @import("model_test.zig");
const types = parley.lsp.types;

const testing = std.testing;
const gen = shakedown.gen;
const Value = strand.json.Value;
const Writer = std.Io.Writer;
const textOf = model_test.textOf;
const listOf = model_test.listOf;
const named = model_test.named;

/// Every message, the requests first.
const all_messages = types.requests ++ types.notifications;

/// Where this program's messages stand among them.
const mine = blk: {
    var places: []const usize = &.{};
    for (0..all_messages.len) |i| {
        if (i % group.count == group.index) places = places ++ .{i};
    }
    break :blk places;
};

/// Writes JSON the model allows.
const Sampler = struct {
    model: Value,
    case: *shakedown.Case,
    w: *Writer,
    depth: u32 = 0,
    /// Whether the type sampled is one of a choice. Of two that ask for the
    /// same, the one read first may lack a member the protocol has deprecated in
    /// the other.
    in_choice: bool = false,
    /// How many members may still have a value of another type.
    wrong: u32 = 0,

    const Error = Writer.Error || std.mem.Allocator.Error;

    fn any(s: *Sampler, t: Value) Error!void {
        const src = s.case.source;
        const kind = textOf(t, "kind");
        const of = std.meta.stringToEnum(enum { base, reference, array, map, @"or", @"and", tuple, literal, stringLiteral }, kind).?;
        switch (of) {
            .base => try s.base(textOf(t, "name")),
            .reference => try s.reference(textOf(t, "name")),
            .array => {
                try s.w.writeByte('[');
                for (0..if (s.depth > 6) 0 else gen.intRange(src, u8, 0, 2)) |i| {
                    if (i != 0) try s.w.writeByte(',');
                    try s.any(t.get("element").?);
                }
                try s.w.writeByte(']');
            },
            .map => {
                try s.w.writeAll("{\"file:///a b\":");
                try s.any(t.get("value").?);
                try s.w.writeByte('}');
            },
            .@"or" => {
                s.in_choice = true;
                try s.any(gen.oneOf(src, Value, listOf(t, "items")));
            },
            .@"and" => {
                try s.w.writeByte('{');
                var first = true;
                for (listOf(t, "items")) |item| try s.members(named(listOf(s.model, "structures"), textOf(item, "name")).?, &first, &.{});
                try s.w.writeByte('}');
            },
            .tuple => {
                try s.w.writeByte('[');
                for (listOf(t, "items"), 0..) |item, i| {
                    if (i != 0) try s.w.writeByte(',');
                    try s.any(item);
                }
                try s.w.writeByte(']');
            },
            // The one kind there is has no members.
            .literal => try s.w.writeAll("{}"),
            .stringLiteral => try s.w.print("\"{s}\"", .{textOf(t, "value")}),
        }
    }

    /// A value, or where one is to be wrong, now and then something that no type
    /// of the model but the one of any value has.
    fn nearly(s: *Sampler, t: Value) Error!void {
        const src = s.case.source;
        if (s.wrong == 0 or gen.intRange(src, u8, 0, 5) != 0) return s.any(t);
        s.wrong -= 1;
        try s.w.writeAll(gen.oneOf(src, []const u8, &.{ "-1", "1.5", "4294967296", "[[[[3]]]]", "\"a wrong word\"", "true" }));
    }

    fn base(s: *Sampler, name: []const u8) Error!void {
        const src = s.case.source;
        const of = std.meta.stringToEnum(enum { string, boolean, integer, uinteger, decimal, URI, DocumentUri, null }, name).?;
        try s.w.writeAll(switch (of) {
            .string => gen.oneOf(src, []const u8, &.{ "\"\"", "\"a word\"", "\"\\u00e9\\n\"" }),
            .boolean => gen.oneOf(src, []const u8, &.{ "true", "false" }),
            .integer => gen.oneOf(src, []const u8, &.{ "0", "-1", "2147483647", "-2147483648" }),
            .uinteger => gen.oneOf(src, []const u8, &.{ "0", "7", "4294967295" }),
            .decimal => "0.5",
            .URI, .DocumentUri => "\"file:///a%20b\"",
            .null => "null",
        });
    }

    fn reference(s: *Sampler, name: []const u8) Error!void {
        const src = s.case.source;
        if (std.mem.eql(u8, name, "LSPAny")) return s.w.writeAll(gen.oneOf(src, []const u8, &.{ "{\"any\":[1,null,{}]}", "\"x\"", "3" }));
        if (std.mem.eql(u8, name, "LSPObject")) return s.w.writeAll("{\"any\":true}");
        if (named(listOf(s.model, "typeAliases"), name)) |alias| return s.any(alias.get("type").?);
        if (named(listOf(s.model, "enumerations"), name)) |set| {
            const is_text = std.mem.eql(u8, textOf(set.get("type").?, "name"), "string");
            // One a later version adds.
            if (gen.intRange(src, u8, 0, 4) == 0) return s.w.writeAll(if (is_text) "\"newer\"" else "77");
            const value = gen.oneOf(src, Value, listOf(set, "values")).get("value").?;
            return if (value == .string) s.w.print("\"{s}\"", .{value.string}) else s.w.writeAll(value.number);
        }
        s.depth += 1;
        defer s.depth -= 1;
        try s.w.writeByte('{');
        var first = true;
        try s.members(named(listOf(s.model, "structures"), name).?, &first, &.{});
        try s.w.writeByte('}');
    }

    /// A type's own members, then those of what it extends that it does not say
    /// again.
    fn members(s: *Sampler, of: Value, first: *bool, said: []const Value) Error!void {
        const own = listOf(of, "properties");
        const in_choice = s.in_choice;
        defer s.in_choice = in_choice;
        for (own) |property| {
            if (named(said, textOf(property, "name")) != null) continue;
            const optional = if (property.get("optional")) |o| o.boolean else false;
            if (optional and in_choice and property.get("deprecated") != null) continue;
            if (optional and (s.depth > 4 or !gen.boolean(s.case.source))) continue;
            if (!first.*) try s.w.writeByte(',');
            first.* = false;
            try s.w.print("\"{s}\":", .{textOf(property, "name")});
            s.in_choice = false;
            try s.nearly(property.get("type").?);
        }
        s.in_choice = in_choice;
        for ([_][]const u8{ "extends", "mixins" }) |how| for (listOf(of, how)) |extended| {
            try s.members(named(listOf(s.model, "structures"), textOf(extended, "name")).?, first, own);
        };
    }
};

const Part = enum { params, result, partialResult, errorData, registrationOptions };

fn partOf(comptime Message: type, comptime part: Part) ?type {
    const name = switch (part) {
        .params => "Params",
        .result => "Result",
        .partialResult => "PartialResult",
        .errorData => "ErrorData",
        .registrationOptions => "RegistrationOptions",
    };
    return if (@hasDecl(Message, name)) @field(Message, name) else null;
}

fn anyMessage(all: Value, case: *shakedown.Case) !void {
    const place = gen.oneOf(case.source, usize, mine);
    const part = gen.enumValue(case.source, Part);
    const requests = listOf(all, "requests");
    const message = if (place < requests.len) requests[place] else listOf(all, "notifications")[place - requests.len];
    const t = message.get(@tagName(part)) orelse return;
    if (std.mem.eql(u8, textOf(t, "kind"), "base") and std.mem.eql(u8, textOf(t, "name"), "null")) return;
    var out: Writer.Allocating = .init(case.gpa);
    const is_wrong = gen.boolean(case.source);
    var sampler: Sampler = .{ .model = all, .case = case, .w = &out.writer, .wrong = if (is_wrong) 1 else 0 };
    try sampler.any(t);
    inline for (mine) |i| {
        if (i == place) switch (part) {
            inline else => |p| {
                const T = comptime partOf(all_messages[i], p) orelse void;
                if (T == void) return error.NoSuchPart;
                return model_test.thereOr(T, case.gpa, out.written(), is_wrong);
            },
        };
    }
    return error.NoSuchMessage;
}

test "whatever a message may be by the protocol's model is read and written back the same, and with one value wrong it is that or refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try shakedown.check(testing.allocator, try model_test.model(arena.allocator()), anyMessage, .{ .cases = 6000 / group.count });
}

test "every message of the model is here, under its name" {
    // Each message's name is found when compiled.
    @setEvalBranchQuota(100_000);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const all = try model_test.model(arena.allocator());
    try testing.expectEqualStrings(textOf(all.get("metaData").?, "version"), types.version);
    inline for (.{ types.requests, types.notifications }, .{ "requests", "notifications" }) |ours, list| {
        const theirs = listOf(all, list);
        try testing.expectEqual(theirs.len, ours.len);
        inline for (ours, 0..) |Message, i| {
            try testing.expectEqualStrings(textOf(theirs[i], "method"), Message.method);
            try testing.expectEqualStrings(textOf(theirs[i], "typeName"), comptime shortName(Message));
        }
    }
}

fn shortName(comptime T: type) []const u8 {
    return @typeName(T)[std.mem.findScalarLast(u8, @typeName(T), '.').? + 1 ..];
}
