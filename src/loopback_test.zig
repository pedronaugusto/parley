//! A client and a server joined in memory: both eras, messages longer than
//! the streams between them, and a join that runs out of memory.
const std = @import("std");
const parley = @import("parley.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const Client = parley.Client;
const Loopback = parley.Loopback;

fn echo(_: *parley.Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

fn newServer(io: Io) !parley.Server {
    var server = try parley.Server.init(testing.allocator, io, .{ .info = .{ .name = "s", .version = "1" }, .validator = null });
    errdefer server.deinit(io);
    try server.addTool(io, .{ .name = "echo" }, echo);
    return server;
}

const client_options: Client.Options = .{ .info = .{ .name = "c", .version = "1" }, .validator = null };

test "a client calls the server beside it, in either era" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    for ([_]Client.Era{ .modern, .session }) |era| {
        var options: Loopback.Options = .{ .client = client_options };
        if (era == .session) options.client.revisions = &.{.@"2025-11-25"};
        const joined = try Loopback.open(testing.allocator, io, &server, options);
        defer joined.close(io);
        try joined.client.connect(io);
        try expect.equal(era, joined.client.era);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        // Far more than either stream holds at once.
        const long: [100_000]u8 = @splat('m');
        const echoed = try joined.client.callTool(io, arena.allocator(), "echo", .{ .text = @as([]const u8, &long) }, null);
        try testing.expectEqualStrings(&long, echoed.content[0].text.text);
    }
}

test "two joins on one server, each closed without a word sent" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    const one = try Loopback.open(testing.allocator, io, &server, .{ .client = client_options, .buffer = .fromRaw(0) });
    defer one.close(io);
    const other = try Loopback.open(testing.allocator, io, &server, .{ .client = client_options });
    defer other.close(io);
    try one.client.connect(io);
    try testing.expectEqualStrings("s", one.client.server_info.?.name);
}

test "a join without memory for it leaves nothing behind" {
    const io = testing.io;
    var server = try newServer(io);
    defer server.deinit(io);
    for (0..2) |index| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        try expect.failure(error.OutOfMemory, Loopback.open(failing.allocator(), io, &server, .{ .client = client_options }));
    }
}
