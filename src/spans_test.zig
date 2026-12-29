//! The spans an application writes: any is taken, the longest there is and
//! a negative one among them, and none runs past the end of a clock.
const std = @import("std");
const parley = @import("parley.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const Client = parley.Client;
const state = parley.state;

test "a span is written in milliseconds: rounded as asked, zero for a negative one, the largest for one past them" {
    const milliseconds = parley.types.milliseconds;
    try expect.equal(@as(u32, 1), milliseconds(.fromMicroseconds(1500), .down));
    try expect.equal(@as(u32, 2), milliseconds(.fromMicroseconds(1500), .up));
    try expect.equal(@as(u32, 0), milliseconds(.fromSeconds(-1), .down));
    try expect.equal(@as(u32, std.math.maxInt(u32)), milliseconds(.fromSeconds(60 * 60 * 24 * 365), .down));
    try expect.equal(@as(u32, std.math.maxInt(u32)), milliseconds(.max, .up));
}

test "state sealed for the longest span opens, and for a negative one has expired" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const binding: state.Binding = .{ .principal = null, .method = "tools/call", .subject = "t" };
    var long: state.Sealer = .withKey(@splat(7), .max);
    defer long.deinit();
    try testing.expectEqualStrings("kept", try long.open(io, a, binding, try long.seal(io, a, binding, "kept")));
    var past: state.Sealer = .withKey(@splat(7), .fromSeconds(-60));
    defer past.deinit();
    try expect.failure(error.Expired, past.open(io, a, binding, try past.seal(io, a, binding, "kept")));
}

test "a list kept for the longest span says the most milliseconds there are, and a stream kept open as long is served" {
    const io = testing.io;
    var s: parley.Server = try .init(testing.allocator, io, .{
        .info = .{ .name = "s", .version = "1" },
        .validator = null,
        .cache = .{ .tools = .{ .ttl = .max } },
        .offers = .{ .tools = true },
    });
    defer s.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const meta = "\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{}}";
    const listed = try s.serve(io, a, .{ .id = .{ .integer = 1 }, .method = "tools/list", .params = "{" ++ meta ++ "}" }, null, .none);
    try testing.expect(std.mem.find(u8, try listed.result.whole(a), "\"ttlMs\":4294967295") != null);
    // A closed server's stream waits once, and is answered.
    s.close(io);
    const params = "{\"notifications\":{\"toolsListChanged\":true}," ++ meta ++ "}";
    const listened = try s.serve(io, a, .{ .id = .{ .integer = 2 }, .method = "subscriptions/listen", .params = params }, null, .{ .target = null, .keep_alive = .max });
    try testing.expect(std.mem.find(u8, try listened.result.whole(a), "\"resultType\":\"complete\"") != null);
}

/// A session server's transport, answering at once; it adds each wait it is
/// given to its clock, as one that waits does.
const Waits = struct {
    transport: Client.Transport = .{ .vtable = &.{ .request = request, .notify = notify, .opened = opened, .established = established } },
    waited: u32 = 0,

    fn request(t: *Client.Transport, io: Io, arena: std.mem.Allocator, exchange: *Client.Exchange) Client.RequestError![]const u8 {
        const w: *Waits = @alignCast(@fieldParentPtr("transport", t));
        const timeout: Io.Timeout = .{ .duration = .{ .raw = exchange.timeout, .clock = .awake } };
        w.wait(io, timeout);
        if (std.mem.eql(u8, exchange.method, "server/discover")) return error.TimedOut;
        return arena.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"protocolVersion\":\"2025-11-25\",\"capabilities\":{{}}}}}}", .{exchange.id.integer});
    }

    fn notify(_: *Client.Transport, _: Io, _: *Client, _: []const u8, _: Io.Timeout) Client.RequestError!void {}

    fn opened(_: *Client.Transport, _: Io, _: *Client) Io.ConcurrentError!void {}

    fn established(t: *Client.Transport, io: Io, timeout: Io.Timeout) Io.Cancelable!void {
        const w: *Waits = @alignCast(@fieldParentPtr("transport", t));
        w.wait(io, timeout);
    }

    fn wait(w: *Waits, io: Io, timeout: Io.Timeout) void {
        if (timeout.toDeadline(io) == .deadline) w.waited += 1;
    }
};

test "a client given the longest spans connects: each wait its transport is given ends within its clock" {
    const io = testing.io;
    var waits: Waits = .{};
    var client: Client = .init(testing.allocator, &waits.transport, .{
        .info = .{ .name = "c", .version = "1" },
        .validator = null,
        .timeout = .max,
        .probe_timeout = .max,
    });
    defer client.deinit();
    try client.connect(io);
    try expect.equal(Client.Era.session, client.era);
    // The probe, `initialize`, and the session's stream.
    try expect.equal(@as(u32, 3), waits.waited);
}
