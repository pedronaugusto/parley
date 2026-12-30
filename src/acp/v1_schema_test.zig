//! Version 1 held against its schema: every method the schema has is here,
//! and every record in its params and its result, as deep as they go, has the
//! schema's members and no other, each of the schema's kind and marked where
//! the schema marks it. A new schema put in the place of
//! testdata/acp/v1/schema.json says what is new.
const std = @import("std");
const strand = @import("strand");
const testdata = @import("testdata");
const wire = @import("../wire.zig");
const fields = @import("fields.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const testing = std.testing;
const json = strand.json;
const Allocator = std.mem.Allocator;
const Value = json.Value;

/// Where a type here and the schema differ, and why. Each has to be met, so
/// that one that is no longer so is red.
const differences = [_]struct { in: []const u8, member: []const u8, why: []const u8 }{
    .{ .in = "AudioContent", .member = "uri", .why = "one type is an image and a sound" },
    .{ .in = "ResourceLink", .member = "icons", .why = "version 2 has it" },
    .{ .in = "CompactionCapabilities", .member = "_meta", .why = "one type is every capability without members" },
    .{ .in = "NoticeCapabilities", .member = "_meta", .why = "the same" },
    .{ .in = "ToolCall", .member = "title", .why = "one type is a tool call and its update, which marks it; `Update.plain` refuses a call without" },
};

/// Definitions with marks of their own that no type here reads: the form of
/// an elicitation and the state of a subagent are kept as they came.
const kept_raw = [_][]const u8{
    "BooleanPropertySchema",     "ElicitationSchema",     "EnumOption",                "ErrorStopReason",
    "IdleStateUpdate",           "IntegerPropertySchema", "MultiSelectPropertySchema", "NumberPropertySchema",
    "RequiresActionStateUpdate", "RunningStateUpdate",    "StringMultiSelectItems",    "StringPropertySchema",
    "TitledMultiSelectItems",    "UnknownStateUpdate",
};

const on_error = "x-deserialize-default-on-error";
const skips_items = "x-deserialize-skip-invalid-items";
const on_null = "x-deserialize-default-on-null";

fn isMarked(node: Value, mark: []const u8) bool {
    const value = node.get(mark) orelse return false;
    return value == .boolean and value.boolean;
}

/// Whether a mark that takes the place of a bad value is on `node` or on
/// anything in it.
fn hasMark(node: Value) bool {
    return switch (node) {
        .object => |members| for (members) |member| {
            if (std.mem.eql(u8, member.key, on_error) or std.mem.eql(u8, member.key, skips_items)) break true;
            if (hasMark(member.value)) break true;
        } else false,
        .array => |all| for (all) |item| {
            if (hasMark(item)) break true;
        } else false,
        else => false,
    };
}

fn textOf(value: Value, name: []const u8) ?[]const u8 {
    const member = value.get(name) orelse return null;
    return if (member == .string) member.string else null;
}

fn listOf(value: Value, name: []const u8) []const Value {
    const member = value.get(name) orelse return &.{};
    return if (member == .array) member.array else &.{};
}

fn isOneOf(name: []const u8, all: []const []const u8) bool {
    return for (all) |one| {
        if (std.mem.eql(u8, one, name)) break true;
    } else false;
}

/// A member of a record, in all the alternatives that have it.
const Member = struct {
    name: []const u8,
    is_required: bool,
    nodes: std.ArrayList(Value) = .empty,
};

/// A schema a record is held against; without its alternatives where one of
/// them is held beside it.
const Source = struct { node: Value, has_choices: bool = true };

/// An alternative that a tag names.
const Arm = struct { word: []const u8, sources: [2]Source };

const choices = [_][]const u8{ "anyOf", "oneOf" };
const parts = [_][]const u8{ "allOf", "anyOf", "oneOf" };

const Walk = struct {
    a: Allocator,
    defs: Value,
    /// The definitions a type here was held against.
    reached: std.StringHashMapUnmanaged(void) = .empty,
    /// The definition resolved last.
    at: []const u8 = "",
    is_met: [differences.len]bool = @splat(false),

    fn definition(w: *Walk, name: []const u8) !Value {
        const node = w.defs.get(name) orelse return error.NoSuchDefinition;
        try w.reached.put(w.a, name, {});
        w.at = name;
        return node;
    }

    /// What `node` refers to, if it does.
    fn referred(w: *Walk, node: Value) !?Value {
        const to = textOf(node, "$ref") orelse return null;
        return try w.definition(std.mem.cutPrefix(u8, to, "#/$defs/") orelse return error.OtherReference);
    }

    fn isDifferent(w: *Walk, in: []const u8, member: []const u8) bool {
        return for (differences, &w.is_met) |known, *is_met| {
            if (std.mem.eql(u8, known.in, in) and std.mem.eql(u8, known.member, member)) {
                is_met.* = true;
                break true;
            }
        } else false;
    }

    /// Holds `T` against `nodes`, each an alternative of one value's schema.
    fn expect(w: *Walk, comptime T: type, nodes: []const Value) anyerror!void {
        switch (@typeInfo(T)) {
            .optional => |optional| return w.expect(optional.child, nodes),
            .pointer => |pointer| if (pointer.child != u8) {
                var items: std.ArrayList(Value) = .empty;
                for (nodes) |node| try w.addItems(node, &items);
                if (items.items.len == 0) return error.NoList;
                return w.expect(pointer.child, items.items);
            },
            .@"struct" => if (!@hasDecl(T, "strandDeserialize")) {
                const sources = try w.a.alloc(Source, nodes.len);
                for (sources, nodes) |*to, node| to.* = .{ .node = node };
                return w.expectRecord(T, sources, null);
            },
            .@"union" => {
                if (@hasDecl(T, "strand_nullable")) return w.expect(@FieldType(T, "set"), nodes);
                if (comptime fields.isTagged(T)) return w.expectArms(T, nodes);
                if (@hasField(T, "unknown")) return w.expectWords(T, nodes);
            },
            .@"enum" => |set| if (set.mode == .exhaustive) return w.expectWords(T, nodes),
            else => {},
        }
        try w.expectKind(T, nodes);
    }

    fn addItems(w: *Walk, node: Value, into: *std.ArrayList(Value)) anyerror!void {
        if (try w.referred(node)) |to| try w.addItems(to, into);
        for (parts) |name| for (listOf(node, name)) |part| try w.addItems(part, into);
        if (node.get("items")) |items| try into.append(w.a, items);
    }

    /// The members an object of the schema `node` may have.
    fn addMembers(w: *Walk, node: Value, has_choices: bool, into: *std.ArrayList(Member)) anyerror!void {
        if (try w.referred(node)) |to| try w.addMembers(to, true, into);
        for (listOf(node, "allOf")) |part| try w.addMembers(part, true, into);
        if (has_choices) {
            for (choices) |name| for (listOf(node, name)) |part| try w.addMembers(part, true, into);
        }
        const properties = node.get("properties") orelse return;
        const required = listOf(node, "required");
        for (properties.object) |property| {
            const member = find(into.items, property.key) orelse new: {
                const is_required = for (required) |name| {
                    if (std.mem.eql(u8, name.string, property.key)) break true;
                } else false;
                try into.append(w.a, .{ .name = property.key, .is_required = is_required });
                break :new &into.items[into.items.len - 1];
            };
            // One member has one mark, whichever alternative has it.
            for (member.nodes.items) |other| {
                for ([_][]const u8{ on_error, skips_items, on_null }) |mark| {
                    try testing.expectEqual(isMarked(other, mark), isMarked(property.value, mark));
                }
            }
            try member.nodes.append(w.a, property.value);
        }
    }

    /// `T` has the members of `sources`, and no other but `tag`, which its
    /// union reads.
    fn expectRecord(w: *Walk, comptime T: type, sources: []const Source, tag: ?[]const u8) anyerror!void {
        var theirs: std.ArrayList(Member) = .empty;
        for (sources) |source| try w.addMembers(source.node, source.has_choices, &theirs);
        const in = w.at;
        const names = comptime strand.core.wireNames(T);
        for (theirs.items) |member| {
            const is_tag = if (tag) |name| std.mem.eql(u8, name, member.name) else false;
            if (is_tag or isOneOf(member.name, names)) continue;
            std.log.err("{s}: {s} has no {s}", .{ in, @typeName(T), member.name });
            return error.MemberMissing;
        }
        inline for (@typeInfo(T).@"struct".field_names, @typeInfo(T).@"struct".field_types, names) |field, F, name| {
            errdefer std.log.err("{s}: {s}.{s}", .{ in, @typeName(T), field });
            if (find(theirs.items, name)) |member| {
                try w.expectMarks(T, field, in, member.*);
                try w.expect(F, member.nodes.items);
            } else if (!w.isDifferent(in, name)) return error.NotInTheSchema;
        }
    }

    /// `field` is marked where the schema marks the member, and as it does.
    fn expectMarks(w: *Walk, comptime T: type, comptime field: []const u8, in: []const u8, member: Member) !void {
        const node = member.nodes.items[0];
        const declared = comptime fields.markOf(T, field);
        const has_items = if (declared) |mark| mark == .items or mark == .items_or_none else false;
        const is_same = isMarked(node, on_error) == (declared != null) and isMarked(node, skips_items) == has_items;
        if (!is_same and !w.isDifferent(in, member.name)) return error.MarkedOtherwise;
        // What stands in the place of a list that is none.
        if (has_items) try testing.expectEqual(member.is_required, declared.? == .items_or_none);
        if (isMarked(node, on_null)) try testing.expect(comptime readsNull(T, field));
    }

    /// Each word the schema has for the tag is an arm of `T`, and each arm
    /// but the one for the rest is such a word.
    fn expectArms(w: *Walk, comptime T: type, nodes: []const Value) anyerror!void {
        var theirs: std.ArrayList(Arm) = .empty;
        for (nodes) |node| try w.addArms(node, T.strand.tag, &theirs);
        for (theirs.items) |arm| {
            errdefer std.log.err("{s}: {s}", .{ @typeName(T), arm.word });
            try w.expectArm(T, arm);
        }
        const rest = if (@hasField(@TypeOf(T.strand), "other")) 1 else 0;
        try testing.expectEqual(@typeInfo(T).@"union".field_names.len - rest, theirs.items.len);
    }

    fn expectArm(w: *Walk, comptime T: type, arm: Arm) anyerror!void {
        inline for (@typeInfo(T).@"union".field_names, @typeInfo(T).@"union".field_types) |name, Payload| {
            if (Payload != types.Raw) {
                if (std.mem.eql(u8, name, arm.word)) {
                    const Read = if (Payload == void) struct {} else Payload;
                    return w.expectRecord(Read, &arm.sources, T.strand.tag);
                }
            }
        }
        return error.NoSuchKind;
    }

    fn addArms(w: *Walk, node: Value, tag: []const u8, into: *std.ArrayList(Arm)) anyerror!void {
        if (try w.referred(node)) |to| try w.addArms(to, tag, into);
        for (listOf(node, "allOf")) |part| try w.addArms(part, tag, into);
        for (choices) |name| for (listOf(node, name)) |choice| {
            const word = wordOf(choice, tag) orelse {
                try w.addArms(choice, tag, into);
                continue;
            };
            try into.append(w.a, .{ .word = word, .sources = .{ .{ .node = choice }, .{ .node = node, .has_choices = false } } });
        };
    }

    /// Each word the schema has is one of `T`'s. `T` may have more: a later
    /// version's, and an arm for the rest.
    fn expectWords(w: *Walk, comptime T: type, nodes: []const Value) anyerror!void {
        var theirs: std.ArrayList([]const u8) = .empty;
        for (nodes) |node| try w.addWords(node, &theirs);
        if (theirs.items.len == 0) return error.NoWords;
        for (theirs.items) |word| {
            if (isWord(T, word)) continue;
            std.log.err("{s} has no {s}", .{ @typeName(T), word });
            return error.WordMissing;
        }
    }

    fn addWords(w: *Walk, node: Value, into: *std.ArrayList([]const u8)) anyerror!void {
        if (try w.referred(node)) |to| try w.addWords(to, into);
        for (parts) |name| for (listOf(node, name)) |part| try w.addWords(part, into);
        if (textOf(node, "const")) |word| try into.append(w.a, word);
    }

    /// The schema's `type` is the one `T` reads. What is kept as it came, and
    /// what reads more than one type, is not looked at.
    fn expectKind(w: *Walk, comptime T: type, nodes: []const Value) anyerror!void {
        const kind: []const u8 = switch (@typeInfo(T)) {
            .bool => "boolean",
            .int => "integer",
            .float => "number",
            .pointer => "string",
            else => return,
        };
        var theirs: std.ArrayList([]const u8) = .empty;
        for (nodes) |node| try w.addKinds(node, &theirs);
        try testing.expect(isOneOf(kind, theirs.items));
        for (theirs.items) |other| {
            if (!std.mem.eql(u8, other, "null")) try testing.expectEqualStrings(kind, other);
        }
    }

    fn addKinds(w: *Walk, node: Value, into: *std.ArrayList([]const u8)) anyerror!void {
        if (try w.referred(node)) |to| try w.addKinds(to, into);
        for (parts) |name| for (listOf(node, name)) |part| try w.addKinds(part, into);
        if (textOf(node, "type")) |kind| try into.append(w.a, kind);
        for (listOf(node, "type")) |kind| try into.append(w.a, kind.string);
    }

    /// The params or the result of `method`, which the definition `named` is.
    fn expectMethod(w: *Walk, method: []const u8, side: []const u8, named: []const u8) !void {
        const node = try w.definition(named);
        inline for (.{ .{ "agent", v1.agent }, .{ "client", v1.client }, .{ "protocol", v1.either } }) |known| {
            if (std.mem.eql(u8, known[0], side)) {
                inline for (@typeInfo(known[1]).@"struct".decl_names) |decl| {
                    const ours = comptime @field(known[1], decl);
                    if (std.mem.eql(u8, ours.name, method)) {
                        if (!std.mem.endsWith(u8, named, "Response")) return w.expect(ours.Params, &.{node});
                        if (comptime ours.Result) |Result| return w.expect(Result, &.{node});
                        return error.ResultOfNotification;
                    }
                }
            }
        }
        return error.NoSuchMethod;
    }
};

fn find(members: []Member, name: []const u8) ?*Member {
    return for (members) |*member| {
        if (std.mem.eql(u8, member.name, name)) break member;
    } else null;
}

fn isWord(comptime T: type, word: []const u8) bool {
    const names = comptime switch (@typeInfo(T)) {
        .@"enum" => |of| of.field_names,
        .@"union" => |of| of.field_names,
        else => @compileError("words are an enum's or a union's, not " ++ @typeName(T) ++ "'s"),
    };
    inline for (names) |name| {
        if (std.mem.eql(u8, name, word)) return true;
    }
    return false;
}

/// The one word `choice` has for `tag`.
fn wordOf(choice: Value, tag: []const u8) ?[]const u8 {
    const properties = choice.get("properties") orelse return null;
    return textOf(properties.get(tag) orelse return null, "const");
}

/// Whether `T`'s `field` reads null, by its type or by its codec.
fn readsNull(comptime T: type, comptime field: []const u8) bool {
    if (fields.takesNull(@FieldType(T, field))) return true;
    if (!@hasField(@TypeOf(T.strand), "fields") or !@hasField(@TypeOf(T.strand.fields), field)) return false;
    return @hasField(@TypeOf(@field(T.strand.fields, field)), "codec");
}

test "every method of the schema is here, and each record in it has the schema's members and marks" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try json.parseLeaky(Value, a, testdata.file("acp/v1/schema.json"), .{ .limits = wire.limitsFor(wire.default_message) });
    const defs = root.get("$defs") orelse return error.NoDefinitions;
    var walk: Walk = .{ .a = a, .defs = defs };

    var theirs: usize = 0;
    for (defs.object) |member| {
        const method = textOf(member.value, "x-method") orelse continue;
        errdefer std.log.err("{s}: {s}", .{ method, member.key });
        try walk.expectMethod(method, textOf(member.value, "x-side") orelse return error.NoSide, member.key);
        theirs += 1;
    }
    // Each was one of ours: as many make all of ours the schema's.
    var ours: usize = 0;
    inline for (.{ v1.agent, v1.client, v1.either }) |Side| {
        inline for (@typeInfo(Side).@"struct".decl_names) |decl| {
            ours += if (comptime @field(Side, decl).Result != null) 2 else 1;
        }
    }
    try testing.expectEqual(ours, theirs);

    // What is read by itself: out of a `Raw`, and out of a response's error.
    try walk.expect(v1.AuthMethod, &.{try walk.definition("AuthMethod")});
    try walk.expect(types.Failure, &.{try walk.definition("Error")});
    try walk.expectRecord(v1.ConfigOption.Named, &.{.{ .node = try walk.definition("SessionConfigOption"), .has_choices = false }}, null);

    // No mark is anywhere else.
    for (defs.object) |member| {
        if (!hasMark(member.value)) continue;
        errdefer std.log.err("{s}", .{member.key});
        try testing.expect(walk.reached.contains(member.key) != isOneOf(member.key, &kept_raw));
    }
    for (kept_raw) |name| try testing.expect(defs.get(name) != null);
    for (differences, walk.is_met) |known, is_met| {
        errdefer std.log.err("{s}.{s} is no difference: {s}", .{ known.in, known.member, known.why });
        try testing.expect(is_met);
    }
}
