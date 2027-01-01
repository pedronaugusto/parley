//! `Peer` against bytes and against another peer: the order of what is heard,
//! who is answered and who is told, and what a cancel, a long line, an end or
//! no memory leaves behind.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const shakedown = @import("shakedown");
const Peer = @import("Peer.zig");
const Pipe = @import("Pipe.zig");
const expect = shakedown.expect;

const Io = std.Io;
const testing = std.testing;
const jsonrpc = strand.jsonrpc;

/// Cancels by a notice, and never answers what is canceled.
const unanswered: Peer.Cancel = .{ .method = "notifications/cancelled", .answered = false };
/// Cancels by a notice, and answers it all the same.
const answered: Peer.Cancel = .{ .method = "$/cancel_request", .answered = true };

/// Writes down what it hears in order, one word each, and keeps the requests.
const Ear = struct {
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .endingFn = ending, .endedFn = ended },
    log: Io.Writer.Allocating = .init(testing.allocator),
    requests: std.ArrayList(*Peer.Incoming) = .empty,

    fn deinit(e: *Ear) void {
        e.log.deinit();
        e.requests.deinit(testing.allocator);
    }

    fn note(e: *Ear, word: []const u8) void {
        e.log.writer.print("{s} ", .{word}) catch @panic("out of memory");
    }

    fn asked(h: *Peer.Handler, _: Io, request: *Peer.Incoming) Peer.Handler.Error!void {
        const e: *Ear = @alignCast(@fieldParentPtr("handler", h));
        e.note(request.method);
        e.requests.append(testing.allocator, request) catch @panic("out of memory");
    }

    fn told(h: *Peer.Handler, _: Io, _: std.mem.Allocator, n: jsonrpc.Notification) Peer.Handler.Error!void {
        const e: *Ear = @alignCast(@fieldParentPtr("handler", h));
        e.note(n.method);
    }

    fn strayed(h: *Peer.Handler, _: Io, line: ?[]const u8) Peer.Handler.Error!void {
        const e: *Ear = @alignCast(@fieldParentPtr("handler", h));
        e.note(line orelse "stray");
    }

    fn ending(h: *Peer.Handler, _: Io) void {
        const e: *Ear = @alignCast(@fieldParentPtr("handler", h));
        e.note("ending");
    }

    fn ended(h: *Peer.Handler, _: Io) void {
        const e: *Ear = @alignCast(@fieldParentPtr("handler", h));
        e.note("end");
    }
};

/// A request whose answer is written down beside what is heard.
const Noted = struct {
    ask: Peer.Ask = .{ .answeredFn = came },
    ear: *Ear,

    fn came(a: *Peer.Ask, _: Io, answer: Peer.Answer) void {
        const n: *Noted = @alignCast(@fieldParentPtr("ask", a));
        n.ear.note(switch (answer) {
            .result => |result| result,
            .failure => |f| f.message,
            .too_long => "too-long",
            .malformed => "malformed",
            .out_of_memory => "out-of-memory",
            .closed => "closed",
        });
    }
};

/// Gives `peer` one message.
fn take(peer: *Peer, io: Io, ear: *Ear, message: []const u8) !void {
    return peer.take(io, try peer.gpa.dupe(u8, message), &ear.handler);
}

/// A peer whose lines are kept, and what hears its other side.
const Desk = struct {
    out: Io.Writer.Allocating = .init(testing.allocator),
    ear: Ear = .{},
    peer: Peer = undefined,

    fn open(d: *Desk, options: Peer.Options) void {
        d.peer = .initStream(testing.allocator, .causeless(&d.out.writer), options);
    }

    fn close(d: *Desk, io: Io) void {
        d.peer.deinit(io);
        d.ear.deinit();
        d.out.deinit();
    }

    fn expectWritten(d: *Desk, io: Io, lines: []const u8) !void {
        try d.peer.flush(io);
        try testing.expectEqualStrings(lines, d.out.written());
    }
};

test "an answer is heard after all that was read before it, and before all that was read after" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    const peer = &desk.peer;
    var first: Noted = .{ .ear = &desk.ear };
    var second: Noted = .{ .ear = &desk.ear };
    try peer.begin(io, &first.ask, "a", .{});
    try peer.begin(io, &second.ask, "b", null);
    try desk.expectWritten(io, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"a\",\"params\":{}}\n{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"b\"}\n");
    for ([_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"method\":\"one\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":2}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"two\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":1,\"message\":\"no\"}}",
        // Nobody waits for these.
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":1}",
        "{\"jsonrpc\":\"2.0\",\"id\":\"1\",\"result\":1}",
        "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":1,\"message\":\"what\"}}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"three\"}",
    }) |message| try take(peer, io, &desk.ear, message);
    try testing.expectEqualStrings("one 2 two no three ", desk.ear.log.written());
}

test "a conversation without the jsonrpc member reads without it, and writes none" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .version = .{ .read = .optional, .write = .omit } });
    defer desk.close(io);
    const peer = &desk.peer;
    var turn: Noted = .{ .ear = &desk.ear };
    turn.ask.id = .{ .string = "turn-7" };
    try peer.begin(io, &turn.ask, "turn/start", .{ .threadId = "t", .model = @as(?[]const u8, null) });
    try take(peer, io, &desk.ear, "{\"id\":\"turn-7\",\"result\":{}}");
    try take(peer, io, &desk.ear, "{\"id\":0,\"method\":\"approve\",\"params\":{\"command\":\"ls\"}}");
    const request = desk.ear.requests.items[0];
    try testing.expectEqualStrings("{\"command\":\"ls\"}", request.params.?);
    try request.answer(io, .{ .decision = "accept" });
    try peer.notify(io, "initialized", null);
    try testing.expectEqualStrings("{} approve ", desk.ear.log.written());
    try desk.expectWritten(io,
        \\{"id":"turn-7","method":"turn/start","params":{"threadId":"t"}}
        \\{"id":0,"result":{"decision":"accept"}}
        \\{"method":"initialized"}
        \\
    );
}

test "a request is answered, refused or dropped once, from what its handler keeps" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    for ([_][]const u8{ "1", "2", "3", "\"four\"", "5" }) |id| {
        var buffer: [64]u8 = undefined;
        try take(&desk.peer, io, &desk.ear, try std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"method\":\"m\"}}", .{id}));
    }
    const requests = desk.ear.requests.items;
    const Whole = struct {
        pub fn write(_: @This(), w: *Io.Writer, id: jsonrpc.Id) Io.Writer.Error!void {
            try jsonrpc.writeResult(w, .{ .id = id, .result = "[3]" }, .{});
        }
    };
    try requests[2].answerWith(io, Whole{});
    requests[1].drop(io);
    try requests[3].refuse(io, .method_not_found, "no such method", "{\"method\":\"m\"}");
    // Text that is no UTF-8 is not JSON: the other side is told all the same.
    try expect.failure(error.NotJson, requests[4].answer(io, .{ .path = @as([]const u8, "\xff") }));
    try requests[0].answer(io, .{});
    try desk.expectWritten(io,
        \\{"jsonrpc":"2.0","id":3,"result":[3]}
        \\{"jsonrpc":"2.0","id":"four","error":{"code":-32601,"message":"no such method","data":{"method":"m"}}}
        \\{"jsonrpc":"2.0","id":5,"error":{"code":-32603,"message":"the answer is not JSON"}}
        \\{"jsonrpc":"2.0","id":1,"result":{}}
        \\
    );
}

test "a request canceled is marked, and answered only where its protocol answers one" {
    const io = testing.io;
    for ([_]Peer.Cancel{ unanswered, answered }) |cancel| {
        var desk: Desk = .{};
        desk.open(.{ .cancel = cancel });
        defer desk.close(io);
        for ([_][]const u8{ "1", "2", "3", "4" }) |id| {
            var buffer: [64]u8 = undefined;
            try take(&desk.peer, io, &desk.ear, try std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"method\":\"m\"}}", .{id}));
        }
        const requests = desk.ear.requests.items;
        for ([_][]const u8{ "1", "2", "3", "99", "{}" }) |id| {
            var buffer: [128]u8 = undefined;
            try take(&desk.peer, io, &desk.ear, try std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\",\"params\":{{\"requestId\":{s}}}}}", .{ cancel.method, id }));
        }
        for (requests, [_]bool{ true, true, true, false }) |q, marked| try expect.equal(marked, q.canceled.get() != null);
        requests[0].drop(io);
        try requests[1].answer(io, .{ .stop = "canceled" });
        try requests[2].refuse(io, .internal_error, "stopped", null);
        requests[3].drop(io);
        try desk.expectWritten(io, if (cancel.answered)
            \\{"jsonrpc":"2.0","id":1,"error":{"code":-32800,"message":"the request was canceled"}}
            \\{"jsonrpc":"2.0","id":2,"result":{"stop":"canceled"}}
            \\{"jsonrpc":"2.0","id":3,"error":{"code":-32603,"message":"stopped"}}
            \\
        else
            "");
    }
}

/// Answers, on a task of its own.
fn answerLate(q: *Peer.Incoming, io: Io) (Peer.Incoming.SettleError || Peer.ValueError)!void {
    return q.answer(io, .{ .done = true });
}

test "an answer whose task is canceled while it waits for its turn goes out all the same" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .cancel = answered });
    defer desk.close(io);
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}");
    {
        try desk.peer.writing.take(io);
        defer desk.peer.writing.give(io);
        var late = try io.concurrent(answerLate, .{ desk.ear.requests.items[0], io });
        try expect.failure(error.Canceled, late.cancel(io));
    }
    try desk.expectWritten(io, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"done\":true}}\n");
}

test "a request given up: the other side is told once, and its late answer is passed over" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .cancel = answered });
    defer desk.close(io);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try expect.failure(error.TimedOut, desk.peer.ask(io, arena.allocator(), "slow", null, .{ .timeout = .fromMilliseconds(20) }));
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}");
    var noted: Noted = .{ .ear = &desk.ear };
    try desk.peer.begin(io, &noted.ask, "quick", null);
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":{}}");
    // Answered already: nobody is told anything.
    try desk.peer.giveUp(io, &noted.ask);
    try testing.expectEqualStrings("{} ", desk.ear.log.written());
    try desk.expectWritten(io,
        \\{"jsonrpc":"2.0","id":1,"method":"slow"}
        \\{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":1}}
        \\{"jsonrpc":"2.0","id":2,"method":"quick"}
        \\
    );
}

test "a message longer than is read: an answer tells its request, a request is refused under its id, one without is told to the handler" {
    const io = testing.io;
    const long = "\"" ++ @as([600]u8, @splat('x')) ++ "\"";
    for ([_]Peer.Stray{ .refused, .passed_over }) |stray| {
        var desk: Desk = .{};
        desk.open(.{ .message = .fromRaw(200), .stray = stray });
        defer desk.close(io);
        desk.ear.handler.strayFn = Ear.strayed;
        var asks: [3]Noted = @splat(.{ .ear = &desk.ear });
        for (&asks) |*a| try desk.peer.begin(io, &a.ask, "m", null);
        desk.out.clearRetainingCapacity();
        const input =
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":" ++ long ++ "}\n" ++
            "{\"jsonrpc\":\"2.0\",\"result\":" ++ long ++ ",\"id\":2}\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":\"theirs\",\"method\":\"m\",\"params\":[" ++ long ++ "]}\n" ++
            // The other side's own, with the id of one still waiting.
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"m\",\"params\":[" ++ long ++ "]}\n" ++
            // An answer nobody waits for.
            "{\"jsonrpc\":\"2.0\",\"id\":4,\"result\":" ++ long ++ "}\n" ++
            "{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"params\":[" ++ long ++ "]}\n" ++
            "unread\n\n" ++
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"result\":3}";
        // A stream that holds less than a line, and one that holds them all.
        var storage: [64]u8 = undefined;
        var whole: Io.Reader = .fixed(input);
        var in = whole.limited(.unlimited, &storage);
        try desk.peer.run(io, .causeless(if (stray == .refused) &in.interface else &whole), &desk.ear.handler);
        try testing.expectEqualStrings("too-long too-long stray unread 3 ending end ", desk.ear.log.written());
        var lines = std.mem.splitScalar(u8, desk.out.written(), '\n');
        try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":\"theirs\",\"error\":{\"code\":-32600,\"message\":\"the message is longer than is read\"}}", lines.next().?);
        try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":-32600,\"message\":\"the message is longer than is read\"}}", lines.next().?);
        if (stray == .refused) {
            try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"the message is longer than is read\"}}", lines.next().?);
            try testing.expectStringStartsWith(lines.next().?, "{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32700,");
        }
        try testing.expectEqualStrings("", lines.next().?);
        try testing.expect(lines.next() == null);
    }
}

test "an answer that is none settles the request it names, and a request with the same id is still one" {
    const io = testing.io;
    for ([_]Peer.Stray{ .refused, .passed_over }) |stray| {
        var desk: Desk = .{};
        desk.open(.{ .message = .fromRaw(400), .stray = stray });
        defer desk.close(io);
        var asks: [7]Noted = @splat(.{ .ear = &desk.ear });
        for (&asks) |*a| try desk.peer.begin(io, &a.ask, "m", null);
        desk.out.clearRetainingCapacity();
        for ([_][]const u8{
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{},\"error\":null}",
            "{\"id\":2,\"result\":{}}",
            "{\"jsonrpc\":\"2.0\",\"id\":3,\"error\":{\"code\":1}}",
            "{\"jsonrpc\":\"2.0\",\"id\":4}",
            // The id of one that gives a member twice is read all the same.
            "{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":1,\"result\":2}",
            // So is that of one nested deeper than is read.
            "{\"jsonrpc\":\"2.0\",\"result\":" ++ @as([150]u8, @splat('[')) ++ @as([150]u8, @splat(']')) ++ ",\"id\":7}",
            "{\"jsonrpc\":\"2.0\",\"method\":\"after\"}",
            // The other side's own, with the id of one still waiting.
            "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":7}",
        }) |message| try take(&desk.peer, io, &desk.ear, message);
        try testing.expectEqualStrings("malformed malformed malformed malformed malformed malformed after ", desk.ear.log.written());
        try expect.equal(@as(usize, 1), desk.peer.asks.count(io));
        try desk.expectWritten(io, "{\"jsonrpc\":\"2.0\",\"id\":6,\"error\":{\"code\":-32600,\"message\":\"the method is not a string\"}}\n");
        try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":6}");
    }
}

/// Arrays in one another, `n` of them.
fn nested(comptime n: usize) []const u8 {
    return &(@as([n]u8, @splat('[')) ++ @as([n]u8, @splat(']')));
}

test "a request nested deeper than is read is refused under its id, and only what names none is a stray" {
    const io = testing.io;
    for ([_]Peer.Stray{ .refused, .passed_over }) |stray| {
        var desk: Desk = .{};
        desk.open(.{ .stray = stray });
        defer desk.close(io);
        desk.ear.handler.strayFn = Ear.strayed;
        for ([_][]const u8{
            "{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"method\":\"m\",\"params\":" ++ comptime nested(200) ++ "}",
            // Wherever its id stands.
            "{\"method\":\"m\",\"params\":" ++ comptime nested(200) ++ ",\"id\":2,\"jsonrpc\":\"2.0\"}",
        }) |message| try take(&desk.peer, io, &desk.ear, message);
        try testing.expectEqualStrings("", desk.ear.log.written());
        try desk.peer.flush(io);
        var lines = std.mem.splitScalar(u8, desk.out.written(), '\n');
        try testing.expectStringStartsWith(lines.next().?, "{\"jsonrpc\":\"2.0\",\"id\":\"a\",\"error\":{\"code\":-32600,");
        try testing.expectStringStartsWith(lines.next().?, "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-32600,");
        try testing.expectEqualStrings("", lines.next().?);
        desk.out.clearRetainingCapacity();
        const named_none = [_][]const u8{
            "{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"params\":" ++ comptime nested(200) ++ "}",
            // Which of the two its sender waits under is not known.
            "{\"jsonrpc\":\"2.0\",\"id\":1,\"id\":2,\"method\":\"m\",\"params\":" ++ comptime nested(200) ++ "}",
        };
        for (named_none) |message| try take(&desk.peer, io, &desk.ear, message);
        try testing.expectEqualStrings(named_none[0] ++ " " ++ named_none[1] ++ " ", desk.ear.log.written());
        try desk.peer.flush(io);
        try testing.expectEqual(if (stray == .refused) named_none.len else 0, std.mem.count(u8, desk.out.written(), "\"id\":null"));
    }
}

test "a call is written as deep as the other side reads, and its sender is told of a deeper one" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    var deep: Noted = .{ .ear = &desk.ear };
    const too_deep: strand.json.Raw = .{ .bytes = comptime nested(128) };
    try expect.failure(error.NotJson, desk.peer.notify(io, "n", too_deep));
    try expect.failure(error.NotJson, desk.peer.begin(io, &deep.ask, "m", too_deep));
    try desk.expectWritten(io, "");
    try expect.equal(@as(usize, 0), desk.peer.asks.count(io));
    // What is written is read, by a peer that takes what the first one sends.
    try desk.peer.notify(io, "n", strand.json.Raw{ .bytes = comptime nested(127) });
    var other: Desk = .{};
    other.open(.{});
    defer other.close(io);
    try take(&other.peer, io, &other.ear, std.mem.trimEnd(u8, desk.out.written(), "\n"));
    try testing.expectEqualStrings("n ", other.ear.log.written());
}

test "a request too deep for the other side ends as a failure" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    var other: Desk = .{};
    other.open(.{ .stray = .passed_over });
    defer other.close(io);
    var deep: Noted = .{ .ear = &desk.ear };
    deep.ask.id = .{ .integer = 1 };
    // Written by the program itself, which a peer's `begin` would not.
    const request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\",\"params\":" ++ comptime nested(200) ++ "}";
    try desk.peer.beginWritten(io, &deep.ask, request);
    try take(&other.peer, io, &other.ear, request);
    try other.peer.flush(io);
    try take(&desk.peer, io, &desk.ear, std.mem.trimEnd(u8, other.out.written(), "\n"));
    try testing.expect(desk.ear.log.written().len != 0);
    try testing.expect(!std.mem.eql(u8, desk.ear.log.written(), "malformed "));
    try expect.equal(@as(usize, 0), desk.peer.asks.count(io));
}

fn askInVain(peer: *Peer, io: Io) Peer.AskError!void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    _ = try peer.ask(io, arena.allocator(), "m", null, .{});
}

test "a request waited for ends as malformed where its answer is none" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .stray = .passed_over });
    defer desk.close(io);
    var asking = try io.concurrent(askInVain, .{ &desk.peer, io });
    defer if (asking.cancel(io)) |_| {} else |_| {};
    while (desk.peer.asks.count(io) == 0) try io.sleep(.fromMilliseconds(1), .awake);
    try take(&desk.peer, io, &desk.ear, "{\"id\":1,\"result\":{}}");
    try expect.failure(error.Malformed, asking.await(io));
}

test "requests past the bound are refused as busy, in the order they came, and a settled one makes room" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .max_in_flight = 1, .says = .{ .busy = "busy" } });
    defer desk.close(io);
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}");
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"m\"}");
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"m\"}");
    try expect.failure(error.Busy, desk.peer.admit(io, .{ .id = .{ .integer = 4 }, .method = "m", .params = null }));
    desk.ear.requests.items[0].drop(io);
    const q = try desk.peer.admit(io, .{ .id = .{ .integer = 5 }, .method = "m", .params = null });
    try q.answer(io, null);
    try desk.expectWritten(io,
        \\{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"busy"}}
        \\{"jsonrpc":"2.0","id":3,"error":{"code":-32603,"message":"busy"}}
        \\{"jsonrpc":"2.0","id":5,"result":null}
        \\
    );
}

test "at the end of the input every ask is closed, none is added, and nothing more is taken" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    var waiting: Noted = .{ .ear = &desk.ear };
    var late: Noted = .{ .ear = &desk.ear };
    try desk.peer.begin(io, &waiting.ask, "m", null);
    var in: Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"method\":\"last\"}\n{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"ask\"}\n");
    try desk.peer.run(io, .causeless(&in), &desk.ear.handler);
    try testing.expectEqualStrings("last ask ending closed end ", desk.ear.log.written());
    try expect.failure(error.Closed, desk.peer.begin(io, &late.ask, "m", null));
    try expect.failure(error.Ended, take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"method\":\"later\"}"));
    // What was asked before the end is still answered.
    try desk.ear.requests.items[0].answer(io, .{});
    try testing.expect(std.mem.endsWith(u8, desk.out.written(), "{\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{}}\n"));
    try testing.expect(desk.peer.stopSending(io, .none));
    try expect.failure(error.Closed, desk.peer.notify(io, "m", null));
}

/// Takes `left` bytes, is canceled once, and takes the rest.
const Cutting = struct {
    writer: Io.Writer = .{ .vtable = &.{ .drain = drain }, .buffer = &.{} },
    left: usize,
    cut: bool = false,
    cause: ?anyerror = null,
    taken: std.ArrayList(u8) = .empty,

    fn end(c: *Cutting) aegis.io.WriteEnd {
        return .init(&c.writer, c, why);
    }

    fn why(context: *const anyopaque) ?anyerror {
        const c: *const Cutting = @ptrCast(@alignCast(context)); // safe: `end` passes its Cutting
        return c.cause;
    }

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const c: *Cutting = @alignCast(@fieldParentPtr("writer", w));
        if (splat == 0) return 0;
        const bytes = data[0];
        if (c.cut) {
            c.taken.appendSlice(testing.allocator, bytes) catch return error.WriteFailed;
            return bytes.len;
        }
        if (c.left == 0) {
            c.cut = true;
            c.cause = error.Canceled;
            return error.WriteFailed;
        }
        const n = @min(bytes.len, c.left);
        c.taken.appendSlice(testing.allocator, bytes[0..n]) catch return error.WriteFailed;
        c.left -= n;
        return n;
    }
};

test "a request canceled at any byte of its writing goes out whole, its notice after it, then the next message" {
    const io = testing.io;
    const request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\",\"params\":{\"text\":\"some of it\"}}";
    for (0..request.len + 1) |at| {
        var cutting: Cutting = .{ .left = at };
        defer cutting.taken.deinit(testing.allocator);
        var ear: Ear = .{};
        defer ear.deinit();
        var peer: Peer = .initStream(testing.allocator, cutting.end(), .{ .cancel = answered });
        defer peer.deinit(io);
        var noted: Noted = .{ .ear = &ear };
        noted.ask.id = .{ .integer = 1 };
        try expect.failure(error.Canceled, peer.beginWritten(io, &noted.ask, request));
        try peer.notify(io, "next", null);
        try testing.expectEqualStrings(request ++
            \\
            \\{"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":1}}
            \\{"jsonrpc":"2.0","method":"next"}
            \\
        , cutting.taken.items);
        // It is over: no answer reaches it.
        try take(&peer, io, &ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}");
        try testing.expectEqualStrings("", ear.log.written());
    }
}

test "nothing is written after an answer written straight to the stream and stopped partway" {
    const io = testing.io;
    var cutting: Cutting = .{ .left = 10 };
    defer cutting.taken.deinit(testing.allocator);
    var ear: Ear = .{};
    defer ear.deinit();
    var peer: Peer = .initStream(testing.allocator, cutting.end(), .{});
    defer peer.deinit(io);
    try take(&peer, io, &ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}");
    try expect.failure(error.Canceled, ear.requests.items[0].answerWith(io, Crossing.Echo{ .params = "[1,2,3]" }));
    try expect.failure(error.Closed, peer.notify(io, "next", null));
    try testing.expectEqualStrings("{\"jsonrpc\"", cutting.taken.items);
}

/// Writes another number of bytes the second time.
const Changing = struct {
    sizes: [2]u32,
    times: *u32,

    pub fn write(c: Changing, w: *Io.Writer, _: jsonrpc.Id) Io.Writer.Error!void {
        defer c.times.* += 1;
        try w.splatByteAll('x', c.sizes[c.times.*]);
    }
};

test "an answer that is not as long as it was counted ends the conversation" {
    const io = testing.io;
    for ([_][2]u32{ .{ 7, 6 }, .{ 7, 8 }, .{ 0, 1 }, .{ 1000, 999 }, .{ 1000, 1001 } }) |sizes| {
        var desk: Desk = .{};
        desk.open(.{ .framing = .headers });
        defer desk.close(io);
        try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}");
        var times: u32 = 0;
        try expect.failure(error.WriteFailed, desk.ear.requests.items[0].answerWith(io, Changing{ .sizes = sizes, .times = &times }));
        // No byte past the length given is there to be read as a message.
        const header, const body = std.mem.cut(u8, desk.out.written(), "\r\n\r\n").?;
        try testing.expectEqual(sizes[0], try std.fmt.parseInt(u32, header["Content-Length: ".len..], 10));
        try testing.expect(body.len <= sizes[0]);
        try expect.failure(error.Closed, desk.peer.notify(io, "next", null));
    }
}

/// `message` after its length.
fn headed(comptime message: []const u8) []const u8 {
    return std.fmt.comptimePrint("Content-Length: {d}\r\n\r\n{s}", .{ message.len, message });
}

test "a message canceled at any byte, its length's among them, goes out whole before the next" {
    const io = testing.io;
    const request = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\",\"params\":{\"text\":\"é\"}}";
    const by_id: Peer.Cancel = .{ .method = "$/cancelRequest", .member = "id", .answered = true };
    for (0..headed(request).len) |at| {
        var cutting: Cutting = .{ .left = at };
        defer cutting.taken.deinit(testing.allocator);
        var ear: Ear = .{};
        defer ear.deinit();
        var peer: Peer = .initStream(testing.allocator, cutting.end(), .{ .framing = .headers, .cancel = by_id });
        defer peer.deinit(io);
        var noted: Noted = .{ .ear = &ear };
        noted.ask.id = .{ .integer = 1 };
        try expect.failure(error.Canceled, peer.beginWritten(io, &noted.ask, request));
        try peer.notify(io, "next", null);
        try testing.expectEqualStrings(comptime headed(request) ++
            headed("{\"jsonrpc\":\"2.0\",\"method\":\"$/cancelRequest\",\"params\":{\"id\":1}}") ++
            headed("{\"jsonrpc\":\"2.0\",\"method\":\"next\"}"), cutting.taken.items);
    }
}

test "messages framed by their length are read and answered so, one too long and one that is none among them" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .framing = .headers, .message = .fromRaw(80), .cancel = .{ .method = "stop", .member = "id", .answered = true } });
    defer desk.close(io);
    var asks: [2]Noted = @splat(.{ .ear = &desk.ear });
    for (&asks) |*a| try desk.peer.begin(io, &a.ask, "m", null);
    desk.out.clearRetainingCapacity();
    const long = "\"" ++ @as([200]u8, @splat('x')) ++ "\"";
    var in: Io.Reader = .fixed(comptime headed("{\"jsonrpc\":\"2.0\",\n\"method\":\"note\"}\n") ++
        headed("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ask\"}") ++
        headed("{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"other\"}") ++
        headed("{\"jsonrpc\":\"2.0\",\"method\":\"stop\",\"params\":{\"requestId\":6,\"id\":5}}") ++
        headed("{\"jsonrpc\":\"2.0\",\"result\":" ++ long ++ ",\n\"id\":1}") ++
        headed("{\"jsonrpc\":\"2.0\",\"method\":\"m\",\"params\":[" ++ long ++ "],\n\"id\":\"theirs\"}") ++
        headed("no message") ++
        headed("{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":2}"));
    try desk.peer.run(io, .causeless(&in), &desk.ear.handler);
    try testing.expectEqualStrings("note ask other stop too-long 2 ending end ", desk.ear.log.written());
    const requests = desk.ear.requests.items;
    try testing.expect(requests[0].canceled.get() != null);
    try testing.expect(requests[1].canceled.get() == null);
    desk.out.clearRetainingCapacity();
    // Its length is counted, and nothing of it kept.
    try requests[0].answerWith(io, Crossing.Echo{ .params = "[1,\"é\"]" });
    try requests[1].answer(io, .{});
    try testing.expectEqualStrings(comptime headed("{\"jsonrpc\":\"2.0\",\"id\":5,\"result\":[1,\"é\"]}") ++
        headed("{\"jsonrpc\":\"2.0\",\"id\":6,\"result\":{}}"), desk.out.written());
}

test "a stream that loses its framing is read no more, and the asks waiting are told" {
    const io = testing.io;
    for ([_][]const u8{ "Content-Type: x\r\n\r\n{}", "Content-Length: 90\r\n\r\n{\"jsonrpc\"" }) |stream| {
        var desk: Desk = .{};
        desk.open(.{ .framing = .headers });
        defer desk.close(io);
        var noted: Noted = .{ .ear = &desk.ear };
        try desk.peer.begin(io, &noted.ask, "m", null);
        var in: Io.Reader = .fixed(stream);
        try expect.failure(error.Unframed, desk.peer.run(io, .causeless(&in), &desk.ear.handler));
        try testing.expectEqualStrings("ending closed end ", desk.ear.log.written());
    }
}

test "text that is not Unicode refuses its message, or is the program's to read" {
    const io = testing.io;
    const change = "{\"jsonrpc\":\"2.0\",\"method\":\"change\",\"params\":{\"text\":\"\\ud83d\"}}";
    for (std.enums.values(strand.core.InvalidUnicode)) |how| {
        var desk: Desk = .{};
        desk.open(.{ .invalid_unicode = how });
        defer desk.close(io);
        try take(&desk.peer, io, &desk.ear, change);
        try testing.expectEqualStrings(if (how == .replace) "change " else "", desk.ear.log.written());
        try desk.peer.flush(io);
        try expect.equal(how == .refuse, desk.out.written().len != 0);
    }
}

/// Breaks at the first write.
fn broken(_: *Io.Writer, _: []const []const u8, _: usize) Io.Writer.Error!usize {
    return error.WriteFailed;
}

test "a refusal that cannot be written is told to whoever waits for it, and to whoever asks after it" {
    const io = testing.io;
    var out: Io.Writer = .{ .vtable = &.{ .drain = broken }, .buffer = &.{} };
    var ear: Ear = .{};
    defer ear.deinit();
    var peer: Peer = .initStream(testing.allocator, .causeless(&out), .{});
    defer peer.deinit(io);
    // Nothing is written yet, so nothing is known to be broken.
    try peer.flush(io);
    try take(&peer, io, &ear, "not a message");
    try expect.failure(error.Closed, peer.flush(io));
    try expect.failure(error.Closed, peer.flush(io));
}

/// Keeps the arrays it is given.
const Batches = struct {
    handler: Peer.Handler = .{ .requestFn = refuse, .notificationFn = ignore, .batchFn = batch },
    peer: *Peer,
    count: u32 = 0,

    fn refuse(_: *Peer.Handler, io: Io, request: *Peer.Incoming) Peer.Handler.Error!void {
        return request.refuse(io, .method_not_found, "no such method", null);
    }

    fn ignore(_: *Peer.Handler, _: Io, _: std.mem.Allocator, _: jsonrpc.Notification) Peer.Handler.Error!void {}

    fn batch(h: *Peer.Handler, io: Io, line: Peer.Line) Peer.Handler.Error!void {
        const b: *Batches = @alignCast(@fieldParentPtr("handler", h));
        defer line.free(b.peer.gpa);
        b.count += 1;
        try b.peer.refuse(io, .{ .string = line.text[1..4] }, .invalid_request, "not now");
    }
};

test "an array of messages is its handler's where there is one for it, and refused where not" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    try take(&desk.peer, io, &desk.ear, "[{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}]");
    var batches: Batches = .{ .peer = &desk.peer };
    try desk.peer.take(io, try testing.allocator.dupe(u8, "[abc]"), &batches.handler);
    try expect.equal(@as(u32, 1), batches.count);
    try desk.expectWritten(io,
        \\{"jsonrpc":"2.0","id":null,"error":{"code":-32600,"message":"a batch, where one message was asked for"}}
        \\{"jsonrpc":"2.0","id":"abc","error":{"code":-32600,"message":"not now"}}
        \\
    );
}

/// Hears the word that says it still reads.
const Listening = struct {
    handler: Peer.Handler = .{ .requestFn = Batches.refuse, .notificationFn = told },
    heard: aegis.Signal(void) = .{},

    fn told(h: *Peer.Handler, io: Io, _: std.mem.Allocator, _: jsonrpc.Notification) Peer.Handler.Error!void {
        const l: *Listening = @alignCast(@fieldParentPtr("handler", h));
        aegis.assert.invariant(l.heard.set(io, {}), "the test says it once");
    }
};

/// A while: past it, what a test waits for does not come.
const soon: Io.Timeout = .{ .duration = .{ .raw = .fromSeconds(20), .clock = .awake } };

fn runQuietly(peer: *Peer, io: Io, in: aegis.io.ReadEnd, handler: *Peer.Handler) void {
    peer.run(io, in, handler) catch |err| switch (err) {
        // The test's end cancels it, or closes what it writes to.
        error.Canceled, error.WriteFailed, error.ReadFailed => {},
        error.OutOfMemory, error.ConcurrencyUnavailable, error.Unframed => |e| std.debug.panic("the peer stopped reading: {t}", .{e}),
    };
}

test "a side whose refusals are not read goes on reading, and writes them once they are" {
    const io = testing.io;
    var storage: [2][64]u8 = undefined;
    var buffers: [2][256]u8 = undefined;
    var in: Pipe = .init(io, &storage[0], &buffers[0], &.{});
    var out: Pipe = .init(io, &storage[1], &buffers[1], &.{});
    var listening: Listening = .{};
    var peer: Peer = .initStream(testing.allocator, out.writeEnd(), .{});
    defer peer.deinit(io);
    var running = try io.concurrent(runQuietly, .{ &peer, io, in.readEnd(), &listening.handler });
    defer running.cancel(io);
    // Many times what the stream back holds, and less than the reader waits at.
    for (0..40) |id| {
        var buffer: [96]u8 = undefined;
        try in.write(try std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"m\"}}\n", .{id}));
    }
    try in.write("{\"jsonrpc\":\"2.0\",\"method\":\"still\"}\n");
    _ = try listening.heard.waitTimeout(io, soon);
    for (0..40) |id| {
        var buffer: [128]u8 = undefined;
        const refusal = try std.mem.print(&buffer, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{{\"code\":-32601,\"message\":\"no such method\"}}}}", .{id});
        try testing.expectEqualStrings(refusal, (try out.reader.takeDelimiter('\n')).?);
    }
    in.close();
    running.await(io);
}

/// Runs `body` in the simulation, over as many orders as there are seeds.
fn simulated(comptime body: anytype) !void {
    for (0..64) |seed| {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null, .seed = seed });
        defer sim.deinit();
        errdefer std.debug.print("seed {d}\n", .{seed});
        const outcome = sim.run(body, .{sim.io()});
        if (outcome == .failed) return outcome.failed;
        try testing.expect(outcome == .finished);
    }
}

/// Seconds since `start`.
fn since(io: Io, start: Io.Timestamp) i96 {
    return @divFloor(Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, std.time.ns_per_s);
}

/// Refuses more than the stream back holds, which nobody reads.
fn refuseUnread(io: Io) !void {
    const unread: [8][14]u8 = @splat("not a message\n".*);
    var storage: [64]u8 = undefined;
    var out: Pipe = .init(io, &storage, &.{}, &.{});
    var in: Io.Reader = .fixed(std.mem.asBytes(&unread));
    var ear: Ear = .{};
    defer ear.deinit();
    var peer: Peer = .initStream(testing.allocator, out.writeEnd(), .{ .last_writes = .fromSeconds(10) });
    defer peer.deinit(io);
    const start = Io.Clock.awake.now(io);
    try peer.run(io, .causeless(&in), &ear.handler);
    const took = since(io, start);
    try testing.expect(took >= 10 and took <= 20);
    // Nothing is written to it any more, and nothing waits for it.
    try expect.failure(error.Closed, peer.send(io, "{}"));
    try expect.failure(error.Closed, peer.flush(io));
}

test "a side that reads nothing does not hold a reading whose input has ended" {
    try simulated(refuseUnread);
}

/// Answers a while after nothing more is read, to a side that reads slowly:
/// neither is cut off.
fn answerSlowly(io: Io) !void {
    var storage: [16]u8 = undefined;
    var out: Pipe = .init(io, &storage, &.{}, &.{});
    var in: Io.Reader = .fixed("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}\n");
    var ear: Ear = .{};
    defer ear.deinit();
    var peer: Peer = .initStream(testing.allocator, out.writeEnd(), .{ .last_writes = .fromSeconds(10) });
    defer peer.deinit(io);
    try peer.run(io, .causeless(&in), &ear.handler);
    var answering: Io.Group = .init;
    defer answering.cancel(io);
    try answering.concurrent(io, answerAfter, .{ io, ear.requests.items[0], Io.Duration.fromSeconds(600) });
    var read: [64]u8 = undefined;
    var reading = try io.concurrent(readSlowly, .{ &out, io, &read });
    defer _ = reading.cancel(io);
    try peer.finish(io, &answering);
    out.close();
    try testing.expectEqualStrings("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"done\":true}}\n", read[0..reading.await(io)]);
}

fn answerAfter(io: Io, q: *Peer.Incoming, wait: Io.Duration) Io.Cancelable!void {
    io.sleep(wait, .awake) catch |err| {
        q.drop(io);
        return err;
    };
    answerLate(q, io) catch |err| std.debug.panic("not answered: {t}", .{err});
}

/// Reads to the end, a second between two reads; how much it was.
fn readSlowly(pipe: *Pipe, io: Io, into: []u8) usize {
    var n: usize = 0;
    while (n < into.len) {
        n += pipe.queue.get(io, into[n..][0..@min(16, into.len - n)], 1) catch return n;
        io.sleep(.fromSeconds(1), .awake) catch return n;
    }
    return n;
}

test "answers still worked out when the input ends are waited for, and a slow reader is" {
    try simulated(answerSlowly);
}

/// Answers requests two by two, the later first, each after a word of its own.
const Crossing = struct {
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told },
    peer: Peer = undefined,
    held: ?*Peer.Incoming = null,
    /// What answers: a reader that wrote would wait for the other's reading.
    group: Io.Group = .init,
    /// The words heard.
    words: std.atomic.Value(u32) = .init(0),

    fn asked(h: *Peer.Handler, io: Io, request: *Peer.Incoming) Peer.Handler.Error!void {
        const c: *Crossing = @alignCast(@fieldParentPtr("handler", h));
        const before = c.held orelse {
            c.held = request;
            return;
        };
        c.held = null;
        c.group.concurrent(io, replyBoth, .{ c, io, request, before }) catch |err| {
            request.drop(io);
            before.drop(io);
            return err;
        };
    }

    fn replyBoth(c: *Crossing, io: Io, later: *Peer.Incoming, before: *Peer.Incoming) void {
        c.reply(io, later);
        c.reply(io, before);
    }

    /// One that cannot be answered is waited for in vain, which the test sees.
    fn reply(c: *Crossing, io: Io, request: *Peer.Incoming) void {
        c.peer.notify(io, "word", null) catch return request.drop(io);
        request.answerWith(io, Echo{ .params = request.params.? }) catch return;
    }

    fn told(h: *Peer.Handler, _: Io, _: std.mem.Allocator, _: jsonrpc.Notification) Peer.Handler.Error!void {
        const c: *Crossing = @alignCast(@fieldParentPtr("handler", h));
        _ = c.words.fetchAdd(1, .acq_rel);
    }

    const Echo = struct {
        params: []const u8,

        pub fn write(e: Echo, w: *Io.Writer, id: jsonrpc.Id) Io.Writer.Error!void {
            try jsonrpc.writeResult(w, .{ .id = id, .result = e.params }, .{});
        }
    };

    /// Asks with `value`: whether it was answered with it, after a word.
    fn ask(c: *Crossing, io: Io, value: u32) Peer.AskError!bool {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const answer = try c.peer.ask(io, arena.allocator(), "echo", .{ .value = value }, .{ .timeout = .fromSeconds(60) });
        if (c.words.load(.acquire) == 0) return false;
        const sent = try arena.allocator().print("{{\"value\":{d}}}", .{value});
        return answer == .result and std.mem.eql(u8, answer.result, sent);
    }
};

/// Two sides over two small pipes, each asking the other at once, a message a
/// line and each after its length.
fn cross(io: Io) !void {
    for (std.enums.values(Peer.Framing)) |framing| try crossFramed(io, framing);
}

fn crossFramed(io: Io, framing: Peer.Framing) !void {
    var storage: [2][32]u8 = undefined;
    var buffers: [2][64]u8 = undefined;
    var pipes: [2]Pipe = undefined;
    for (&pipes, &storage, &buffers) |*pipe, *held, *buffer| pipe.* = .init(io, held, buffer, &.{});
    var sides: [2]Crossing = @splat(.{});
    for (&sides, &pipes) |*side, *pipe| side.peer = .initStream(testing.allocator, pipe.writeEnd(), .{ .framing = framing });
    defer for (&sides) |*side| {
        side.group.cancel(io);
        if (side.held) |request| request.drop(io);
        side.peer.deinit(io);
    };
    var running: [2]Io.Future(void) = undefined;
    running[0] = try io.concurrent(runQuietly, .{ &sides[0].peer, io, pipes[1].readEnd(), &sides[0].handler });
    defer running[0].cancel(io);
    running[1] = try io.concurrent(runQuietly, .{ &sides[1].peer, io, pipes[0].readEnd(), &sides[1].handler });
    defer running[1].cancel(io);
    var asking: [4]Io.Future(Peer.AskError!bool) = undefined;
    var begun: usize = 0;
    // The test awaits those that matter to it.
    defer for (asking[0..begun]) |*a| {
        _ = a.cancel(io) catch false;
    };
    for (&asking, 0..) |*a, i| {
        const value: u32 = @intCast(i); // safe: four of them
        a.* = try io.concurrent(Crossing.ask, .{ &sides[i % 2], io, value });
        begun += 1;
    }
    for (&asking) |*a| try testing.expect(try a.await(io));
    for (&pipes) |*pipe| pipe.close();
    for (&running) |*r| r.await(io);
    for (&sides) |*side| try expect.equal(@as(u32, 2), side.words.load(.acquire));
}

test "both sides ask at once over streams smaller than a message, and each is answered with its own" {
    try cross(testing.io);
    try simulated(cross);
}

/// An `Io` with no task to spare.
const Serial = shakedown.Layer(u8, .{
    .concurrent = struct {
        fn concurrent(_: ?*anyopaque, _: usize, _: std.mem.Alignment, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque, *anyopaque) void) Io.ConcurrentError!*Io.AnyFuture {
            return error.ConcurrencyUnavailable;
        }
    }.concurrent,
    .groupConcurrent = struct {
        fn groupConcurrent(_: ?*anyopaque, _: *Io.Group, _: []const u8, _: std.mem.Alignment, _: *const fn (*const anyopaque) void) Io.ConcurrentError!void {
            return error.ConcurrencyUnavailable;
        }
    }.groupConcurrent,
});

/// Answers what it can, on the reader's task, and goes on where memory ran
/// out.
const Frugal = struct {
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = Batches.ignore, .lostFn = lost },
    /// Fails until a loss is heard, then gives memory again.
    memory: *testing.FailingAllocator,
    losses: u32 = 0,

    fn asked(_: *Peer.Handler, io: Io, request: *Peer.Incoming) Peer.Handler.Error!void {
        if (std.mem.eql(u8, request.method, "refused")) return request.refuse(io, .method_not_found, "no such method", null);
        request.answer(io, .{ .text = "answered" }) catch |err| return switch (err) {
            error.NotJson => aegis.assert.never("the answer is a literal"),
            else => |e| e,
        };
    }

    fn lost(h: *Peer.Handler, _: Io) Peer.Handler.Error!void {
        const f: *Frugal = @alignCast(@fieldParentPtr("handler", h));
        f.losses += 1;
        f.memory.fail_index = std.math.maxInt(usize);
    }
};

test "with no memory for a message, whichever allocation fails, nothing leaks, the asks are told and the next line is read" {
    var serial: Serial = .init(testing.io, 0);
    const io = serial.io();
    const input = "{\"jsonrpc\":\"2.0\",\"id\":\"a\\u0062\",\"method\":\"answered\"}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"refused\",\"params\":{\"text\":\"" ++ @as([200]u8, @splat('x')) ++ "\"}}\n" ++
        "{\"jsonrpc\":\"1.0\",\"id\":3,\"method\":\"unread\"}\n" ++
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}\n";
    var allowed: usize = 0;
    while (true) : (allowed += 1) {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var out: Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        var ear: Ear = .{};
        defer ear.deinit();
        var frugal: Frugal = .{ .memory = &failing };
        {
            var peer: Peer = .initStream(failing.allocator(), .causeless(&out.writer), .{});
            defer peer.deinit(io);
            var noted: Noted = .{ .ear = &ear };
            try peer.begin(io, &noted.ask, "m", null);
            failing.fail_index = failing.alloc_index + allowed;
            // Smaller than the longest line, so that one is copied out.
            var storage: [96]u8 = undefined;
            var whole: Io.Reader = .fixed(input);
            var in = whole.limited(.unlimited, &storage);
            try peer.run(io, .causeless(&in.interface), &frugal.handler);
        }
        try expect.equal(failing.allocated_bytes, failing.freed_bytes);
        // Told once: of its answer, or that it may have been lost.
        try testing.expect(std.mem.eql(u8, ear.log.written(), "{} ") or std.mem.eql(u8, ear.log.written(), "out-of-memory "));
        if (!failing.has_induced_failure) {
            try testing.expectEqualStrings("{} ", ear.log.written());
            try expect.equal(@as(u32, 0), frugal.losses);
            break;
        }
        try expect.equal(@as(u32, 1), frugal.losses);
    }
}

/// Reads on its own task until its input ends, or it is canceled.
fn runPlainly(peer: *Peer, io: Io, in: aegis.io.ReadEnd, handler: *Peer.Handler) Peer.RunError!void {
    return peer.run(io, in, handler);
}

test "a reading canceled ends Canceled, and the requests it would have answered end Closed" {
    const io = testing.io;
    var storage: [64]u8 = undefined;
    var buffer: [64]u8 = undefined;
    var in: Pipe = .init(io, &storage, &buffer, &.{});
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    var running = try io.concurrent(runPlainly, .{ &desk.peer, io, in.readEnd(), &desk.ear.handler });
    var noted: Noted = .{ .ear = &desk.ear };
    const begun = desk.peer.begin(io, &noted.ask, "m", null);
    const ended = running.cancel(io);
    try begun;
    try expect.failure(error.Canceled, ended);
    try testing.expectEqualStrings("ending closed end ", desk.ear.log.written());
}

test "an answer that goes out by itself waits for no turn, and is written before the next message" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .cancel = answered });
    defer desk.close(io);
    for ([_][]const u8{ "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\"}", "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"m\"}" }) |message| try take(&desk.peer, io, &desk.ear, message);
    {
        // The turn to write is another's: neither waits for it.
        try desk.peer.writing.take(io);
        defer desk.peer.writing.give(io);
        try desk.ear.requests.items[0].answerLater(io, .{ .done = true });
        try expect.failure(error.NotJson, desk.ear.requests.items[1].answerLater(io, .{ .path = @as([]const u8, "\xff") }));
    }
    try desk.peer.notify(io, "next", null);
    try desk.expectWritten(io,
        \\{"jsonrpc":"2.0","id":1,"result":{"done":true}}
        \\{"jsonrpc":"2.0","id":2,"error":{"code":-32603,"message":"the answer is not JSON"}}
        \\{"jsonrpc":"2.0","method":"next"}
        \\
    );
}

test "a request the other side does not take in time is over, and one it takes is waited for" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .cancel = answered });
    defer desk.close(io);
    const short: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(20), .clock = .awake } };
    var late: Noted = .{ .ear = &desk.ear };
    {
        try desk.peer.writing.take(io);
        defer desk.peer.writing.give(io);
        try expect.failure(error.TimedOut, desk.peer.beginWithin(io, &late.ask, "late", null, short));
        try expect.failure(error.TimedOut, desk.peer.notifyWithin(io, "late", null, short));
    }
    var quick: Noted = .{ .ear = &desk.ear };
    try desk.peer.beginWithin(io, &quick.ask, "quick", .{}, soon);
    // What nothing of was sent leaves nothing behind.
    try desk.expectWritten(io, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"quick\",\"params\":{}}\n");
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":1}");
    try take(&desk.peer, io, &desk.ear, "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":2}");
    try testing.expectEqualStrings("2 ", desk.ear.log.written());
}

/// Hears lines that are no messages, and enough of them at the second.
const Patience = struct {
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .strayFn = strayed },
    log: Io.Writer.Allocating = .init(testing.allocator),
    left: u32 = 2,

    fn asked(_: *Peer.Handler, io: Io, request: *Peer.Incoming) Peer.Handler.Error!void {
        request.drop(io);
    }
    fn told(_: *Peer.Handler, _: Io, _: std.mem.Allocator, _: jsonrpc.Notification) Peer.Handler.Error!void {}
    fn strayed(h: *Peer.Handler, _: Io, line: ?[]const u8) Peer.Handler.Error!void {
        const p: *Patience = @alignCast(@fieldParentPtr("handler", h));
        p.log.writer.print("{s}|", .{line orelse "too long"}) catch return error.OutOfMemory;
        p.left -= 1;
        if (p.left == 0) return error.Ended;
    }
};

test "a line that is no message is told to a handler that hears them, which may have heard enough" {
    const io = testing.io;
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var peer: Peer = .initStream(testing.allocator, .causeless(&out.writer), .{ .stray = .passed_over, .message = .literal("64B") });
    defer peer.deinit(io);
    const unread: [80]u8 = @splat('x');
    var in: Io.Reader = .fixed("starting up\n" ++ unread ++ "\nnever read\n");
    var patience: Patience = .{};
    defer patience.log.deinit();
    try peer.run(io, .causeless(&in), &patience.handler);
    try testing.expectEqualStrings("starting up|too long|", patience.log.written());
    try testing.expectEqualStrings("", out.written());
    // Nothing is taken after it.
    try expect.failure(error.Ended, peer.take(io, try testing.allocator.dupe(u8, "more"), &patience.handler));
}

/// Writes down an answer where it is read.
const Overhears = struct {
    heard: Peer.Heard = .{ .heardFn = came },
    ear: *Ear,

    fn came(h: *Peer.Heard, _: Io, answer: Peer.Answer) void {
        const o: *Overhears = @alignCast(@fieldParentPtr("heard", h));
        o.ear.note(if (answer == .result) answer.result else "nothing");
    }
};

fn askOverheard(peer: *Peer, io: Io, heard: *Peer.Heard) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const reply = try peer.ask(io, arena.allocator(), "m", null, .{ .heard = heard });
    try testing.expectEqualStrings("[1]", reply.result);
}

test "an answer that is waited for can be heard where it is read, in its order" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{});
    defer desk.close(io);
    var overhears: Overhears = .{ .ear = &desk.ear };
    var asking = try io.concurrent(askOverheard, .{ &desk.peer, io, &overhears.heard });
    defer if (asking.cancel(io)) |_| {} else |_| {};
    while (desk.peer.asks.count(io) == 0) try io.sleep(.fromMilliseconds(1), .awake);
    for ([_][]const u8{
        "{\"jsonrpc\":\"2.0\",\"method\":\"one\"}",
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":[1]}",
        "{\"jsonrpc\":\"2.0\",\"method\":\"two\"}",
    }) |message| try take(&desk.peer, io, &desk.ear, message);
    try asking.await(io);
    try testing.expectEqualStrings("one [1] two ", desk.ear.log.written());
}

/// A request with a message of its own to follow it, where it asks for that.
const Followed = struct {
    ask: Peer.Ask = .{ .answeredFn = came, .sentFn = sent, .notice = "{\"stop\":\"a\"}" },
    is_stopped: bool,

    fn came(_: *Peer.Ask, _: Io, _: Peer.Answer) void {}

    fn sent(a: *Peer.Ask, _: Io) ?[]const u8 {
        const f: *Followed = @alignCast(@fieldParentPtr("ask", a));
        return if (f.is_stopped) a.notice else null;
    }
};

test "a request has its own notice follow it, and is given up with that" {
    const io = testing.io;
    var desk: Desk = .{};
    desk.open(.{ .cancel = answered });
    defer desk.close(io);
    var stopped: Followed = .{ .is_stopped = true };
    var going: Followed = .{ .is_stopped = false };
    defer _ = desk.peer.asks.remove(io, &stopped.ask);
    try desk.peer.begin(io, &stopped.ask, "a", null);
    try desk.peer.begin(io, &going.ask, "b", null);
    try desk.peer.giveUp(io, &going.ask);
    try desk.expectWritten(io,
        \\{"jsonrpc":"2.0","id":1,"method":"a"}
        \\{"stop":"a"}
        \\{"jsonrpc":"2.0","id":2,"method":"b"}
        \\{"stop":"a"}
        \\
    );
}

const examples = [_][]const u8{
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"m\",\"params\":{\"a\":[1,2]}}",
    "{\"jsonrpc\":\"2.0\",\"id\":\"1\",\"method\":\"m\"}",
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"a\":null}}",
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"error\":{\"code\":-1,\"message\":\"no\",\"data\":{}}}",
    "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/cancelled\",\"params\":{\"requestId\":1}}",
    "[{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"m\"}]",
};

/// Any messages: the peer fails at none, each of its asks is answered once at
/// most, and all it writes is messages.
fn anyMessages(_: void, c: *shakedown.Case) !void {
    // Refusals go out on a task of the peer's: its memory is shared.
    const gpa = testing.allocator;
    var threaded: Io.Threaded = .init(gpa, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var desk: Desk = .{};
    desk.open(.{ .cancel = unanswered, .max_in_flight = 2 });
    defer desk.close(io);
    var asks: [2]Noted = @splat(.{ .ear = &desk.ear });
    for (&asks) |*a| try desk.peer.begin(io, &a.ask, "m", null);
    defer for (&asks) |*a| {
        _ = desk.peer.asks.remove(io, &a.ask);
    };
    var messages = shakedown.gen.intRange(c.source, u8, 1, 6);
    while (messages > 0) : (messages -= 1) {
        var buffer: [256]u8 = undefined;
        const message = shakedown.gen.mutated(c.source, &buffer, &examples);
        try take(&desk.peer, io, &desk.ear, message);
    }
    for (desk.ear.requests.items) |q| if (shakedown.gen.boolean(c.source)) try q.answer(io, .{}) else q.drop(io);
    try desk.peer.flush(io);
    var lines = std.mem.splitScalar(u8, desk.out.written(), '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        _ = jsonrpc.decode(c.gpa, line, .{}) catch return error.WroteWhatIsNotAMessage;
    }
}

test "any messages are taken, answered or refused, and what is written is messages" {
    try shakedown.check(testing.allocator, {}, anyMessages, .{ .cases = 500 });
}
