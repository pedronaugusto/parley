//! ACP's data read and written: what is left out, null or given; words and
//! kinds nobody named yet; and what no `format` prints.
const std = @import("std");
const strand = @import("strand");
const mcp = @import("../types.zig");
const wire = @import("../wire.zig");
const types = @import("types.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const limits = wire.limitsFor(wire.default_message);

fn read(comptime T: type, arena: Allocator, bytes: []const u8) error{ Malformed, OutOfMemory }!T {
    return strand.json.parseLeaky(T, arena, bytes, mcp.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Malformed,
    };
}

/// `bytes` read as a `T` and written are `bytes`, with no allocator given to
/// the writing.
fn expectSame(comptime T: type, arena: Allocator, bytes: []const u8) !void {
    var out: std.Io.Writer.Allocating = .init(arena);
    try strand.json.write(&out.writer, try read(T, arena, bytes), mcp.writeOptions(limits));
    try testing.expectEqualStrings(bytes, out.written());
}

test "a patch tells a member left out, null and given apart, both ways" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const nothing = try read(types.Info, a, "{}");
    try testing.expect(nothing.title == .keep);
    const cleared = try read(types.Info, a, "{\"title\":null}");
    try testing.expect(cleared.title == .clear);
    try testing.expect(cleared.updated_at == .keep);
    const named = try read(types.Info, a, "{\"title\":\"New\"}");
    try testing.expectEqualStrings("New", named.title.set);

    try expectSame(types.Info, a, "{}");
    try expectSame(types.Info, a, "{\"title\":null}");
    try expectSame(types.Info, a, "{\"title\":\"New\",\"updatedAt\":null}");
    try expectSame(types.Usage, a, "{\"used\":0,\"size\":null}");
    try expectSame(types.SessionMessage, a, "{\"messageId\":\"m\",\"senderSessionId\":null,\"content\":[]}");
}

test "a patch over what was there keeps it, clears it or takes its place" {
    const Title = types.Patch([]const u8);
    const old: ?[]const u8 = "old";
    try testing.expectEqual(old, @as(Title, .keep).over(old));
    try testing.expectEqual(@as(?[]const u8, null), @as(Title, .clear).over(old));
    try testing.expectEqualStrings("new", @as(Title, .{ .set = "new" }).over(old).?);
    try testing.expectEqual(@as(?[]const u8, null), @as(Title, .keep).over(null));
}

test "a word nobody named is kept, however long it is" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const entry = try read(types.PlanEntry, a, "{\"content\":\"c\",\"priority\":\"high\",\"status\":\"_ours.blocked\"}");
    try testing.expect(entry.priority == .high);
    try testing.expectEqualStrings("_ours.blocked", entry.status.unknown);
    try testing.expectEqualStrings("_ours.blocked", entry.status.word());
    try testing.expectEqualStrings("high", entry.priority.word());

    const long: [4096]u8 = @splat('w');
    try expectSame(types.PlanEntry, a, "{\"content\":\"c\",\"priority\":\"" ++ long ++ "\",\"status\":\"pending\"}");
    try expectSame(types.Notice, a, "{\"severity\":\"error\",\"title\":\"t\"}");
}

test "the protocol's own words `other` and `unknown` are words like any" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expect(try read(types.ToolKind, a, "\"other\"") == .other);
    const standing = try read(types.Standing, a, "{\"state\":\"unknown\",\"accounts\":null}");
    try testing.expectEqualStrings("unknown", standing.state.word());
    try testing.expectEqual(@as(usize, 0), standing.accounts.len);
    try expectSame(types.Standing, a, "{\"state\":\"unknown\"}");
}

test "a type of content nobody named is kept whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const video = "{\"type\":\"video\",\"frames\":[1.50,null],\"_meta\":{\"a\":1}}";
    const content = try read(types.Content, a, video);
    try testing.expectEqualStrings(video, content.other.bytes);
    try expectSame(types.Content, a, video);
}

test "a known type with a body that does not read is an error, and not an unknown one" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const bad = [_][]const u8{
        "{\"type\":\"text\"}",
        "{\"type\":\"text\",\"text\":5}",
        "{\"type\":\"image\",\"data\":\"\"}",
        "{\"type\":\"resource_link\",\"name\":\"n\",\"uri\":\"u\",\"size\":\"big\"}",
        // Neither a text nor a blob.
        "{\"type\":\"resource\",\"resource\":{\"uri\":\"u\"}}",
        // No type at all.
        "{\"text\":\"t\"}",
    };
    for (bad) |bytes| try testing.expectError(error.Malformed, read(types.Content, a, bytes));
}

test "a resource without contents is not written" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const empty: types.Embedded = .{ .resource = .{ .uri = "u" } };
    try testing.expectError(error.CustomRejected, strand.json.write(&out.writer, empty, mcp.writeOptions(limits)));
}

test "a resource's bytes are its text, or what its blob stands for" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try testing.expectEqualStrings("hi", try (types.Resource{ .uri = "u", .text = "hi" }).bytes(a));
    // RFC 4648, section 10.
    try testing.expectEqualStrings("foobar", try (types.Resource{ .uri = "u", .blob = "Zm9vYmFy" }).bytes(a));
    try testing.expectError(error.InvalidContents, (types.Resource{ .uri = "u", .blob = "Zm9" }).bytes(a));
    try testing.expectError(error.InvalidContents, (types.Resource{ .uri = "u" }).bytes(a));
}

test "a date that is none, and a null list, lose nothing of a session listed" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const listed = try read(types.Listed, arena.allocator(), "{\"sessionId\":\"s\",\"cwd\":\"/\",\"updatedAt\":\"yesterday\",\"additionalDirectories\":null}");
    try testing.expectEqualStrings("yesterday", listed.updated_at.?);
    try testing.expectEqual(@as(usize, 0), listed.additional_directories.len);
}

test "an error's code nobody named is the number it was" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const failure = try read(types.Failure, a, "{\"code\":-32000,\"message\":\"Authentication required\"}");
    try testing.expectEqual(@as(i64, -32000), @backingInt(failure.code));
    try expectSame(types.Failure, a, "{\"code\":-32601,\"message\":\"Method not found\",\"data\":[1]}");
}

fn expectPrinted(expected: []const u8, value: anytype) !void {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try out.writer.print("{f}", .{value});
    try testing.expectEqualStrings(expected, out.written());
}

test "what may hold a credential prints as its name" {
    const token: types.Pair = .{ .name = "API_KEY", .value = "s3cret" };
    try expectPrinted("\"API_KEY\"", token);
    try expectPrinted("stdio \"files\"", types.McpServer{ .stdio = .{ .name = "files", .command = "run", .args = &.{"--key=s3cret"}, .env = &.{token} } });
    try expectPrinted("http \"api\"", types.McpServer{ .http = .{ .name = "api", .url = "https://api.example.com/?key=s3cret", .headers = &.{token} } });
    try expectPrinted("terminal \"login\"", types.SignIn{ .id = "login", .name = "Log in", .how = .{ .terminal = .{ .env = &.{token} } } });
}
