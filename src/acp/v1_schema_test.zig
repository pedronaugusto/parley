//! Version 1 held against its schema: every method and every kind of update
//! the schema has is here, each with the schema's members and no other. A new
//! schema put in the place of testdata/acp/v1/schema.json says what is new.
const std = @import("std");
const strand = @import("strand");
const testdata = @import("testdata");
const wire = @import("../wire.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const testing = std.testing;
const json = strand.json;
const Allocator = std.mem.Allocator;
const Value = json.Value;

fn schema(a: Allocator) !Value {
    const root = try json.parseLeaky(Value, a, testdata.file("acp/v1/schema.json"), .{ .limits = wire.limitsFor(wire.default_message) });
    return root.get("$defs") orelse error.NoDefinitions;
}

fn textOf(value: Value, name: []const u8) ?[]const u8 {
    const member = value.get(name) orelse return null;
    return if (member == .string) member.string else null;
}

/// Adds the members an object of the schema `node` may have, those of what it
/// refers to and of each of its alternatives among them.
fn addMembers(a: Allocator, defs: Value, node: Value, names: *std.ArrayList([]const u8)) !void {
    if (textOf(node, "$ref")) |to| {
        const name = std.mem.cutPrefix(u8, to, "#/$defs/") orelse return error.OtherReference;
        try addMembers(a, defs, defs.get(name) orelse return error.NoSuchDefinition, names);
    }
    for ([_][]const u8{ "allOf", "anyOf", "oneOf" }) |of| {
        const parts = node.get(of) orelse continue;
        for (parts.array) |part| try addMembers(a, defs, part, names);
    }
    const properties = node.get("properties") orelse return;
    for (properties.object) |member| {
        for (names.items) |name| {
            if (std.mem.eql(u8, name, member.key)) break;
        } else try names.append(a, member.key);
    }
}

/// The name a field has on the wire, as its type's `strand` declares it.
fn wireName(comptime T: type, comptime field: []const u8) []const u8 {
    const declared = T.strand;
    if (@hasField(@TypeOf(declared), "fields")) {
        if (@hasField(@TypeOf(declared.fields), field)) {
            const policy = @field(declared.fields, field);
            if (@hasField(@TypeOf(policy), "name")) return policy.name;
        }
    }
    return if (@hasField(@TypeOf(declared), "rename_all")) camelCase(field) else field;
}

fn camelCase(comptime field: []const u8) []const u8 {
    return comptime name: {
        var out: []const u8 = "";
        var upper = false;
        for (field) |byte| {
            if (byte != '_') out = out ++ &[_]u8{if (upper) std.ascii.toUpper(byte) else byte};
            upper = byte == '_';
        }
        break :name out;
    };
}

/// `T` has the members the schema `node` has, and no other but `tag`, which
/// its union reads.
fn expectMembers(comptime T: type, a: Allocator, defs: Value, node: Value, tag: ?[]const u8) !void {
    var ours: std.ArrayList([]const u8) = .empty;
    inline for (@typeInfo(T).@"struct".field_names) |field| try ours.append(a, comptime wireName(T, field));
    if (tag) |name| try ours.append(a, name);
    var theirs: std.ArrayList([]const u8) = .empty;
    try addMembers(a, defs, node, &theirs);
    try testing.expectEqualStrings(try sorted(a, theirs.items), try sorted(a, ours.items));
}

fn sorted(a: Allocator, names: [][]const u8) ![]const u8 {
    std.mem.sort([]const u8, names, {}, before);
    return std.mem.join(a, " ", names);
}

fn before(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// The params or the result of the schema's definition `named`, of `method`.
fn expectMethod(a: Allocator, defs: Value, method: []const u8, side: []const u8, named: []const u8) !void {
    const is_result = std.mem.endsWith(u8, named, "Response");
    const node = defs.get(named) orelse return error.NoSuchDefinition;
    inline for (.{ .{ "agent", v1.agent }, .{ "client", v1.client }, .{ "protocol", v1.either } }) |known| {
        if (std.mem.eql(u8, known[0], side)) {
            inline for (@typeInfo(known[1]).@"struct".decl_names) |decl| {
                const ours = comptime @field(known[1], decl);
                if (std.mem.eql(u8, ours.name, method)) {
                    if (!is_result) return expectMembers(ours.Params, a, defs, node, null);
                    if (comptime ours.Result) |Result| return expectMembers(Result, a, defs, node, null);
                    return error.ResultOfNotification;
                }
            }
        }
    }
    return error.NoSuchMethod;
}

test "every method of the schema is here, with the members of its params and result" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defs = try schema(a);

    var theirs: usize = 0;
    for (defs.object) |member| {
        const method = textOf(member.value, "x-method") orelse continue;
        errdefer std.log.err("{s}: {s}", .{ method, member.key });
        try expectMethod(a, defs, method, textOf(member.value, "x-side") orelse return error.NoSide, member.key);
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
}

fn expectKind(a: Allocator, defs: Value, kind: []const u8, node: Value) !void {
    const arms = @typeInfo(v1.Update).@"union";
    inline for (arms.field_names, arms.field_types) |name, Payload| {
        if (Payload != types.Raw) {
            if (std.mem.eql(u8, name, kind)) return expectMembers(Payload, a, defs, node, "sessionUpdate");
        }
    }
    return error.NoSuchKind;
}

test "every kind of update of the schema is here, with its members" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const defs = try schema(a);

    const updates = defs.get("SessionUpdate") orelse return error.NoSuchDefinition;
    const kinds = updates.get("oneOf") orelse return error.NoKinds;
    for (kinds.array) |node| {
        const tag = try node.pointer("/properties/sessionUpdate/const") orelse return error.NoKind;
        errdefer std.log.err("{s}", .{tag.string});
        try expectKind(a, defs, tag.string, node);
    }
    // All but `other` are the schema's.
    try testing.expectEqual(@typeInfo(v1.Update).@"union".field_names.len - 1, kinds.array.len);
}
