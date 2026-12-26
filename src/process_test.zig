//! A real server process: the fixture server (src/testing/server.zig) and
//! the README's (examples/stdio_server.zig), built by the tests' build, their
//! paths in the tests' environment.
const std = @import("std");
const parley = @import("parley");
const process = @import("parley.process");

const testing = std.testing;
const expect = @import("shakedown").expect;

const client_options: parley.Client.Options = .{ .info = .{ .name = "c", .version = "1" }, .validator = null };

/// The fixture server's path, which the run gives the tests.
fn fixtureServer() ![]const u8 {
    return given("PARLEY_FIXTURE_SERVER");
}

/// The path the run gives the tests as `name`.
fn given(name: []const u8) ![]const u8 {
    var env = try testing.environ.createMap(testing.allocator);
    defer env.deinit();
    return testing.allocator.dupe(u8, env.get(name) orelse return error.NoServerGiven);
}

test "a server process answers its client, and ends when its input does" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{server},
        .client = client_options,
        .stderr = .{ .kept = .literal("4KiB") },
    });
    defer child.deinit(io);
    try child.client.connect(io);
    try expect.equal(parley.Client.Era.modern, child.client.era);
    try testing.expectEqualStrings("parley-fixture", child.client.server_info.?.name);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const echoed = try child.client.callTool(io, arena.allocator(), "echo", .{ .text = "over a pipe" }, null);
    try testing.expectEqualStrings("over a pipe", echoed.content[0].text.text);
    const term = try child.close(io);
    try expect.equal(@as(?u32, 0), process.exitCode(term));
    var tail: [64]u8 = undefined;
    try testing.expectEqualStrings("ready\n", child.stderrTail(io, &tail));
}

test "the README's server answers a call of its tool" {
    const io = testing.io;
    const server = try given("PARLEY_STDIO_SERVER");
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{server},
        .client = client_options,
        .stderr = .{ .kept = .literal("4KiB") },
    });
    defer child.deinit(io);
    try child.client.connect(io);
    try testing.expectEqualStrings("parley-example", child.client.server_info.?.name);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const added = try child.client.callTool(io, arena.allocator(), "add", .{ .numbers = [_]i64{ 1, 2, 39 } }, null);
    try testing.expect(!added.is_error);
    try testing.expectEqualStrings("{\"total\":42}", added.structured.?.bytes);
    try expect.equal(@as(?u32, 0), process.exitCode(try child.close(io)));
}

test "a server that stays after its input ends is asked to stop" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{ server, "--linger" },
        .client = client_options,
        .stderr = .ignore,
        .grace = .fromMilliseconds(100),
    });
    defer child.deinit(io);
    try child.client.connect(io);
    const term = try child.close(io);
    try testing.expect(!process.succeeded(term));
}

test "a server given the longest grace ends when its input does" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{server},
        .client = client_options,
        .stderr = .ignore,
        .grace = .max,
    });
    defer child.deinit(io);
    try child.client.connect(io);
    const term = try child.close(io);
    try testing.expect(process.succeeded(term));
}

fn callEcho(child: *process.Child, io: std.Io, arena: std.mem.Allocator, text: []const u8) parley.Client.CallError!parley.Client.ToolOutcome {
    return child.client.callTool(io, arena, "echo", .{ .text = text }, null);
}

/// Kills the server after ten seconds: what waits on its input ends then.
fn killLate(child: *process.Child, io: std.Io) void {
    io.sleep(.fromSeconds(10), .awake) catch return;
    // the test counts the time; how the kill went is not what it checks
    child.process.kill(io, .kill) catch {};
}

test "a server that reads nothing is ended within its grace, a call still being written to it" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{ server, "--deaf" },
        .client = client_options,
        .stderr = .ignore,
        .grace = .fromMilliseconds(100),
    });
    defer child.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // More than the client's buffer and the pipe hold.
    const text = try arena.allocator().alloc(u8, 1 << 20);
    @memset(text, 'x');
    var calling = try io.concurrent(callEcho, .{ child, io, arena.allocator(), text });
    defer if (calling.cancel(io)) |_| {} else |_| {};
    // Long enough for the call to fill the pipe.
    try io.sleep(.fromMilliseconds(200), .awake);
    var watching = try io.concurrent(killLate, .{ child, io });
    defer watching.cancel(io);
    const start = std.Io.Timestamp.now(io, .awake);
    const term = try child.close(io);
    try testing.expect(start.untilNow(io, .awake).toMilliseconds() < 5000);
    try testing.expect(!process.succeeded(term));
    try expect.failure(error.Closed, calling.await(io));
}

test "a kept standard error that something left running holds is read no longer than one more grace" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{ server, "--leave", "10000" },
        .client = client_options,
        .stderr = .{ .kept = .literal("4KiB") },
        .grace = .fromMilliseconds(500),
        .descendants = .survive,
    });
    defer child.deinit(io);
    try child.client.connect(io);
    // As where a contained server's child got away from the system's watch:
    // the process runs on, and the client believes that nothing does.
    child.descendants = .contain;
    const start = std.Io.Timestamp.now(io, .awake);
    const term = try child.close(io);
    try testing.expect(start.untilNow(io, .awake).toMilliseconds() < 5000);
    try testing.expect(process.succeeded(term));
    var tail: [64]u8 = undefined;
    try testing.expectEqualStrings("ready\n", child.stderrTail(io, &tail));
}

test "a request to a server that has gone fails Closed" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    const child = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{ server, "--exit" },
        .client = client_options,
        .stderr = .ignore,
    });
    defer child.deinit(io);
    try expect.failure(error.Closed, child.client.connect(io));
}

test "a program that is not there is not spawned" {
    try expect.failure(error.FileNotFound, process.Child.spawn(testing.allocator, testing.io, .{
        .argv = &.{"parley-no-such-program-anywhere"},
        .client = client_options,
    }));
}

/// Set once the `concurrent` of `refusing` waits for the task's cancel.
var refusing_waits: std.atomic.Value(bool) = .init(false);

/// A `concurrent` for `refusing`: waits until the calling task is
/// canceled, then refuses, the cancel held for the task's next cancelation
/// point.
fn refuseOnceCanceled(_: ?*anyopaque, _: usize, _: std.mem.Alignment, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque, *anyopaque) void) std.Io.ConcurrentError!*std.Io.AnyFuture {
    refusing_waits.store(true, .release);
    testing.io.sleep(.fromSeconds(60), .awake) catch |err| switch (err) {
        error.Canceled => testing.io.recancel(),
    };
    return error.ConcurrencyUnavailable;
}

/// A spawn that fails with a cancel pending: the cancel is the task's
/// after it, where reaping the half-started child spent it.
fn spawnRefused(io: std.Io) !void {
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    try expect.failure(error.ConcurrencyUnavailable, process.Child.spawn(testing.allocator, io, .{
        .argv = &.{server},
        .client = client_options,
        // No task of conduit's own: the first `concurrent` is the reading
        // of the standard error kept.
        .stderr = .{ .kept = .literal("4KiB") },
        .descendants = .survive,
    }));
    return io.checkCancel();
}

test "a cancel that lands while a failed spawn reaps its child is the caller's after it" {
    var vtable = testing.io.vtable.*;
    vtable.concurrent = refuseOnceCanceled;
    const refusing: std.Io = .{ .userdata = testing.io.userdata, .vtable = &vtable };
    refusing_waits.store(false, .release);
    var spawning = try testing.io.concurrent(spawnRefused, .{refusing});
    var waited: u32 = 0;
    while (!refusing_waits.load(.acquire) and waited < 1000) : (waited += 1) try testing.io.sleep(.fromMilliseconds(10), .awake);
    try testing.expect(refusing_waits.load(.acquire));
    try expect.failure(error.Canceled, spawning.cancel(testing.io));
}

test "the latest bytes are kept" {
    const io = testing.io;
    const server = try fixtureServer();
    defer testing.allocator.free(server);
    // The server says "ready\n", then each text, a write each; the last four bytes of it all are kept.
    const said = [_]struct { texts: []const []const u8, tail: []const u8 }{
        .{ .texts = &.{}, .tail = "ady\n" },
        .{ .texts = &.{"ab"}, .tail = "y\nab" },
        .{ .texts = &.{ "ab", "cdef" }, .tail = "cdef" },
        .{ .texts = &.{ "ab", "cdef", "g" }, .tail = "defg" },
        .{ .texts = &.{ "ab", "cdef", "g", "0123456789" }, .tail = "6789" },
    };
    var buffer: [8]u8 = undefined;
    for (said) |case| {
        const argv = try std.mem.concat(testing.allocator, []const u8, &.{ &.{ server, "--say" }, case.texts });
        defer testing.allocator.free(argv);
        const child = try process.Child.spawn(testing.allocator, io, .{
            .argv = argv,
            .client = client_options,
            .stderr = .{ .kept = .literal("4B") },
        });
        defer child.deinit(io);
        try child.client.connect(io);
        _ = try child.close(io);
        try testing.expectEqualStrings(case.tail, child.stderrTail(io, &buffer));
        // A buffer smaller than what is kept takes the latest of it.
        try testing.expectEqualStrings(case.tail[2..], child.stderrTail(io, buffer[0..2]));
    }
    const silent = try process.Child.spawn(testing.allocator, io, .{
        .argv = &.{ server, "--exit" },
        .client = client_options,
        .stderr = .{ .kept = .literal("4B") },
    });
    defer silent.deinit(io);
    _ = try silent.close(io);
    try testing.expectEqualStrings("", silent.stderrTail(io, &buffer));
}
