//! The protocol's model of itself as the tests read it, and a message held to
//! being read and written back.
const std = @import("std");
const strand = @import("strand");
const testdata = @import("testdata");
const described = @import("../described.zig");
const lsp = @import("../lsp.zig");

const json = strand.json;
const Value = json.Value;
const Writer = std.Io.Writer;

pub fn textOf(value: Value, name: []const u8) []const u8 {
    return value.get(name).?.string;
}

pub fn listOf(value: Value, name: []const u8) []const Value {
    return if (value.get(name)) |list| list.array else &.{};
}

pub fn named(list: []const Value, name: []const u8) ?Value {
    for (list) |one| if (std.mem.eql(u8, textOf(one, "name"), name)) return one;
    return null;
}

pub fn model(arena: std.mem.Allocator) !Value {
    return json.parseLeaky(Value, arena, testdata.file("lsp/metaModel.json"), .{});
}

/// Reads `bytes` as a `T`, and writes it as a peer does.
pub fn there(comptime T: type, gpa: std.mem.Allocator, bytes: []const u8) !void {
    return thereOr(T, gpa, bytes, false);
}

pub fn thereOr(comptime T: type, gpa: std.mem.Allocator, bytes: []const u8, may_be_refused: bool) !void {
    const value = lsp.read(T, gpa, bytes, .literal("1MiB")) catch |err| {
        if (may_be_refused and err == error.Malformed) return;
        std.log.err("{s} does not read: {s}", .{ @typeName(T), bytes });
        return err;
    };
    var out: Writer.Allocating = .init(gpa);
    const options: json.WriteOptions = .{ .nulls = .omit };
    try if (comptime described.isDescribed(T)) json.write(&out.writer, described.Value.of(&value), options) else json.write(&out.writer, value, options);
    const before = try json.parseLeaky(Value, gpa, bytes, .{});
    const after = try json.parseLeaky(Value, gpa, out.written(), .{});
    if (before.eql(after)) return;
    std.log.err("{s} is written another:\n{s}\n{s}", .{ @typeName(T), bytes, out.written() });
    return error.WrittenAnother;
}
