//! What a server offers through handlers given a context, tools no list
//! names, and entries removed while a read of them runs.
const std = @import("std");
const parley = @import("parley.zig");
const subscriptions = @import("subscriptions.zig");
const shakedown = @import("shakedown");

const testing = std.testing;
const expect = shakedown.expect;
const Io = std.Io;
const Server = parley.Server;
const Call = parley.Call;

const meta =
    \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}
;

fn newServer(gpa: std.mem.Allocator, io: Io) !Server {
    return .init(gpa, io, .{ .info = .{ .name = "test", .version = "1.0.0" }, .validator = null });
}

/// The answer to `method` with `members` beside the request's `_meta`: the
/// result object, or the failure's message.
fn ask(s: *Server, io: Io, arena: std.mem.Allocator, method: []const u8, members: []const u8) ![]const u8 {
    const params = try arena.print("{{{s}{s}}}", .{ members, meta });
    const reply = try s.serve(io, arena, .{ .id = .{ .integer = 1 }, .method = method, .params = params }, null, .none);
    return switch (reply) {
        .result => |body| try body.whole(arena),
        .failure => |f| f.message,
        .input_required => error.InputRequired,
    };
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, haystack, needle) == null) {
        std.debug.print("\n{s}\ndoes not contain\n{s}\n", .{ haystack, needle });
        return error.TestExpectedContains;
    }
}

fn expectMissing(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.find(u8, haystack, needle) != null) {
        std.debug.print("\n{s}\ncontains\n{s}\n", .{ haystack, needle });
        return error.TestUnexpectedContains;
    }
}

/// A counter two tools, or two of anything else, each have one of.
const Counter = struct {
    name: []const u8,
    total: u32 = 0,

    const Total = struct { name: []const u8, total: u32 };

    fn add(c: *Counter, _: *Call, args: struct { by: u32 }) error{}!Total {
        c.total += args.by;
        return .{ .name = c.name, .total = c.total };
    }

    fn describe(c: *const Counter, call: *Call) Call.Error![]const u8 {
        return try call.arena.print("{s} is at {d}", .{ c.name, c.total });
    }

    fn ask(c: *Counter, call: *Call, args: struct { mood: []const u8 = "plain" }) Call.Error!parley.PromptResult {
        const messages = try call.arena.alloc(parley.types.PromptMessage, 1);
        messages[0] = .{ .role = .user, .content = .{ .text = .{ .text = try call.arena.print("{s}, {s}", .{ c.name, args.mood }) } } };
        return .{ .messages = messages };
    }

    fn read(c: *Counter, call: *Call, uri: []const u8) Call.Error!parley.ReadResult {
        const contents = try call.arena.alloc(parley.types.ResourceContents, 1);
        contents[0] = .{ .uri = uri, .text = c.name };
        return .{ .contents = contents };
    }
};

test "one function, two contexts, two tools" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var apples: Counter = .{ .name = "apples" };
    var pears: Counter = .{ .name = "pears" };
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addToolFor(io, .{ .name = "add_apples" }, &apples, Counter.add);
    try s.addToolFor(io, .{ .name = "add_pears" }, &pears, Counter.add);
    // A handler that only reads its context, and takes no arguments.
    try s.addToolFor(io, .{ .name = "describe_pears" }, &pears, Counter.describe);

    try expectContains(try ask(&s, io, a, "tools/call", "\"name\":\"add_apples\",\"arguments\":{\"by\":2},"), "\"structuredContent\":{\"name\":\"apples\",\"total\":2}");
    try expectContains(try ask(&s, io, a, "tools/call", "\"name\":\"add_pears\",\"arguments\":{\"by\":5},"), "\"structuredContent\":{\"name\":\"pears\",\"total\":5}");
    try expectContains(try ask(&s, io, a, "tools/call", "\"name\":\"describe_pears\","), "\"text\":\"pears is at 5\"");
    try expect.equal(@as(u32, 2), apples.total);
    try expect.equal(@as(u32, 5), pears.total);

    // Its schemas and its refusals are its types', as `addTool`'s are.
    try expectContains(try ask(&s, io, a, "tools/call", "\"name\":\"add_pears\",\"arguments\":{\"by\":\"five\"},"), "invalid arguments: ");
    const listed = try ask(&s, io, a, "tools/list", "");
    try expectContains(listed, "\"name\":\"add_pears\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"by\":");
    try expectContains(listed, "\"outputSchema\":{\"type\":\"object\",\"properties\":{\"name\":");
    try expectContains(listed, "{\"name\":\"describe_pears\",\"inputSchema\":{\"type\":\"object\",\"additionalProperties\":false}}");
}

test "one function, two contexts: two prompts, two resources, two templates" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var apples: Counter = .{ .name = "apples" };
    var pears: Counter = .{ .name = "pears" };
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addPromptFor(io, .{ .name = "ask_apples" }, &apples, Counter.ask);
    try s.addPromptFor(io, .{ .name = "ask_pears" }, &pears, Counter.ask);
    try s.addResourceFor(io, .{ .uri = "test://apples", .name = "apples" }, &apples, Counter.read);
    try s.addResourceFor(io, .{ .uri = "test://pears", .name = "pears" }, &pears, Counter.read);
    try s.addTemplateFor(io, .{ .uri_template = "test://apples/{id}", .name = "an apple" }, &apples, Counter.read);
    try s.addTemplateFor(io, .{ .uri_template = "test://pears/{id}", .name = "a pear" }, &pears, Counter.read);

    try expectContains(try ask(&s, io, a, "prompts/get", "\"name\":\"ask_apples\","), "\"text\":\"apples, plain\"");
    try expectContains(try ask(&s, io, a, "prompts/get", "\"name\":\"ask_pears\",\"arguments\":{\"mood\":\"ripe\"},"), "\"text\":\"pears, ripe\"");
    try expectContains(try ask(&s, io, a, "prompts/list", ""), "\"arguments\":[{\"name\":\"mood\"}]");
    try expectContains(try ask(&s, io, a, "resources/read", "\"uri\":\"test://apples\","), "\"text\":\"apples\"");
    try expectContains(try ask(&s, io, a, "resources/read", "\"uri\":\"test://pears\","), "\"text\":\"pears\"");
    try expectContains(try ask(&s, io, a, "resources/read", "\"uri\":\"test://apples/1\","), "\"text\":\"apples\"");
    try expectContains(try ask(&s, io, a, "resources/read", "\"uri\":\"test://pears/1\","), "\"text\":\"pears\"");
}

/// What a tool, a resource and a form are answered with, in memory its owner
/// frees once the entry is removed.
const Lent = struct {
    text: []u8,
    contents: [1]parley.types.ResourceContents,

    fn create(gpa: std.mem.Allocator) !*Lent {
        const l = try gpa.create(Lent);
        errdefer gpa.destroy(l);
        const text = try gpa.dupe(u8, "lent out");
        l.* = .{ .text = text, .contents = .{.{ .uri = "test://lent", .text = text }} };
        return l;
    }

    /// Overwritten first: what still reads it does not find it as it was.
    fn destroy(l: *Lent, gpa: std.mem.Allocator) void {
        @memset(l.text, '#');
        gpa.free(l.text);
        l.contents = undefined;
        gpa.destroy(l);
    }

    fn say(l: *Lent, _: *Call) error{}![]const u8 {
        return l.text;
    }

    fn read(l: *Lent, _: *Call, _: []const u8) Call.Error!parley.ReadResult {
        return .{ .contents = &l.contents };
    }

    fn form(l: *Lent, call: *Call) Call.Error![]const u8 {
        _ = try call.elicit(l.text, .{ .form = .{ .message = l.text, .requested_schema = .{ .bytes = "{\"type\":\"object\"}" } } });
        return error.InputRequired;
    }
};

test "an answer holds nothing of a handler's context once the entry is removed" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    const with_forms =
        \\"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{"elicitation":{"form":{}}}}}
    ;
    for ([_][2][]const u8{
        .{ "tools/call", "{\"name\":\"say\"," },
        .{ "resources/read", "{\"uri\":\"test://lent\"," },
        .{ "tools/call", "{\"name\":\"form\"," },
    }) |case| {
        const lent: *Lent = try .create(testing.allocator);
        const reply = reply: {
            defer lent.destroy(testing.allocator);
            try s.addToolFor(io, .{ .name = "say" }, lent, Lent.say);
            try s.addToolFor(io, .{ .name = "form" }, lent, Lent.form);
            try s.addResourceFor(io, .{ .uri = "test://lent", .name = "lent" }, lent, Lent.read);
            const reply = try s.serve(io, a, .{ .id = .{ .integer = 1 }, .method = case[0], .params = try std.mem.concat(a, u8, &.{ case[1], with_forms }) }, null, .none);
            try testing.expect(try s.removeTool(io, "say", null));
            try testing.expect(try s.removeTool(io, "form", null));
            try testing.expect(try s.removeResource(io, "test://lent", null));
            break :reply reply;
        };
        const written = switch (reply) {
            .result => |body| try body.whole(a),
            .input_required => |ir| try s.inputRequiredJson(a, ir),
            .failure => |f| f.message,
        };
        try expectContains(written, "\"lent out\"");
    }
}

/// Adds and removes one of each under `gpa`, and adds each a second time.
fn addEach(gpa: std.mem.Allocator, io: Io) !void {
    var counter: Counter = .{ .name = "apples" };
    var s = try newServer(gpa, io);
    defer s.deinit(io);
    for ([_]bool{ false, true }) |again| {
        const tool = s.addToolFor(io, .{ .name = "add" }, &counter, Counter.add);
        const prompt = s.addPromptFor(io, .{ .name = "ask" }, &counter, Counter.ask);
        const resource = s.addResourceFor(io, .{ .uri = "test://apples", .name = "apples" }, &counter, Counter.read);
        const template = s.addTemplateFor(io, .{ .uri_template = "test://apples/{id}", .name = "an apple" }, &counter, Counter.read);
        for ([_]Server.AddError!void{ tool, prompt, resource, template }) |added| {
            if (added) |_| try testing.expect(!again) else |err| switch (err) {
                error.Duplicate => try testing.expect(again),
                else => |e| return e,
            }
        }
    }
    try testing.expect(try s.removeTool(io, "add", null));
    try testing.expect(try s.removePrompt(io, "ask", null));
    try testing.expect(try s.removeResource(io, "test://apples", null));
    try testing.expect(try s.removeTemplate(io, "test://apples/{id}", null));
    try testing.expect(!try s.removeResource(io, "test://apples", null));
    try testing.expect(!try s.removeTemplate(io, "test://apples/{id}", null));
}

test "a handler's binding is freed with its entry, and where the entry is not added" {
    try testing.checkAllAllocationFailures(testing.allocator, addEach, .{testing.io});
}

fn echo(_: *Call, args: struct { text: []const u8 }) error{}![]const u8 {
    return args.text;
}

test "a tool that is not listed is called by its name, is in no list, and tells no stream" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    s.options.page_size = 1;
    try s.addTool(io, .{ .name = "shown" }, echo);

    var listener: subscriptions.Listener = .{ .lists = .initOne(.tools) };
    defer listener.deinit(testing.allocator);
    try s.hub.add(io, testing.allocator, &listener, 1);
    defer s.hub.remove(io, &listener);
    try s.addTool(io, .{ .name = "quiet", .listed = false }, echo);
    try testing.expect(try listener.take(io, testing.allocator) == null);

    const listed = try ask(&s, io, a, "tools/list", "");
    try expectContains(listed, "\"name\":\"shown\"");
    try expectMissing(listed, "quiet");
    // Nothing a client can see comes after it: no page more is named.
    try expectMissing(listed, "nextCursor");
    try expectContains(try ask(&s, io, a, "tools/call", "\"name\":\"quiet\",\"arguments\":{\"text\":\"heard\"},"), "\"text\":\"heard\"");

    try testing.expect(try s.removeTool(io, "quiet", null));
    try testing.expect(try listener.take(io, testing.allocator) == null);
    try expectContains(try ask(&s, io, a, "tools/call", "\"name\":\"quiet\","), "Unknown tool: quiet");
    try testing.expect(try s.removeTool(io, "shown", null));
    try testing.expect((try listener.take(io, testing.allocator)).?.lists.contains(.tools));
}

const uri_template = "test://items/{id}";

/// The two entries read by a URI.
const Kind = enum { resource, template };

/// A reader whose reads wait at a gate, and what a remove beside them saw.
const Gated = struct {
    server: *Server,
    kind: Kind,
    gate: std.atomic.Value(bool) = .init(false),
    running: std.atomic.Value(u32) = .init(0),
    /// Set once the remove from outside any call returned.
    removed: std.atomic.Value(bool) = .init(false),
    /// Whether each read removes its own entry, and what it was answered.
    removes: bool = false,
    removal: ?Server.RemoveError!bool = null,

    const read_uri = "test://items/1";

    fn add(g: *Gated, io: Io) !void {
        switch (g.kind) {
            .resource => try g.server.addResourceFor(io, .{ .uri = read_uri, .name = "item" }, g, read),
            .template => try g.server.addTemplateFor(io, .{ .uri_template = uri_template, .name = "item" }, g, read),
        }
    }

    fn remove(g: *Gated, io: Io, from: ?*const Call) Server.RemoveError!bool {
        return switch (g.kind) {
            .resource => g.server.removeResource(io, read_uri, from),
            .template => g.server.removeTemplate(io, uri_template, from),
        };
    }

    fn read(g: *Gated, call: *Call, uri: []const u8) Call.Error!parley.ReadResult {
        _ = g.running.fetchAdd(1, .acq_rel);
        defer _ = g.running.fetchSub(1, .acq_rel);
        if (g.removes) g.removal = g.remove(call.io, call);
        while (!g.gate.load(.acquire)) try call.io.sleep(.fromMilliseconds(1), .awake);
        const contents = try call.arena.alloc(parley.types.ResourceContents, 1);
        contents[0] = .{ .uri = uri, .text = "read whole" };
        return .{ .contents = contents };
    }

    fn removeOutside(g: *Gated, io: Io) Server.RemoveError!bool {
        const removed = try g.remove(io, null);
        g.removed.store(true, .release);
        return removed;
    }

    /// Reads the entry; whether it was read.
    fn readOnce(g: *Gated, io: Io) bool {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const answer = ask(g.server, io, arena.allocator(), "resources/read", "\"uri\":\"" ++ read_uri ++ "\",") catch return false;
        return std.mem.find(u8, answer, "read whole") != null;
    }

    fn untilRunning(g: *Gated, io: Io) !void {
        while (g.running.load(.acquire) == 0) try io.sleep(.fromMilliseconds(1), .awake);
    }
};

/// Runs `body` in the simulation, once for a resource and once for a template.
fn simulated(comptime body: fn (io: Io, kind: Kind) anyerror!void) !void {
    for ([_]Kind{ .resource, .template }) |kind| {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null });
        defer sim.deinit();
        errdefer std.debug.print("a {t}\n", .{kind});
        const ended = sim.run(body, .{ sim.io(), kind });
        if (ended == .failed) return ended.failed;
        try testing.expect(ended == .finished);
    }
}

fn removedWhileRead(io: Io, kind: Kind) anyerror!void {
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    var gated: Gated = .{ .server = &s, .kind = kind };
    try gated.add(io);
    var reading = try io.concurrent(Gated.readOnce, .{ &gated, io });
    try gated.untilRunning(io);
    var removal = try io.concurrent(Gated.removeOutside, .{ &gated, io });
    try io.sleep(.fromMilliseconds(5), .awake);
    // Unlinked at once, and not done while the read runs.
    try testing.expect(!gated.readOnce(io));
    try testing.expect(!gated.removed.load(.acquire));
    gated.gate.store(true, .release);
    try testing.expect(try removal.await(io));
    try expect.equal(@as(u32, 0), gated.running.load(.acquire));
    try testing.expect(reading.await(io));
}

test "removeResource waits for a read under way, and so does removeTemplate" {
    try simulated(removedWhileRead);
}

fn removedFromWithin(io: Io, kind: Kind) anyerror!void {
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    var gated: Gated = .{ .server = &s, .kind = kind, .gate = .init(true), .removes = true };
    try gated.add(io);
    // The read ends with its answer, and the allocator's leak check holds
    // its end to freeing the entry.
    try testing.expect(gated.readOnce(io));
    try testing.expect(try gated.removal.?);
    try testing.expect(!gated.readOnce(io));
    try testing.expect(!try gated.remove(io, null));
}

test "removeTemplate from inside its own read returns, and so does removeResource" {
    try simulated(removedFromWithin);
}

fn removeCanceled(io: Io, kind: Kind) anyerror!void {
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    var gated: Gated = .{ .server = &s, .kind = kind };
    try gated.add(io);
    var reading = try io.concurrent(Gated.readOnce, .{ &gated, io });
    try gated.untilRunning(io);
    var removal = try io.concurrent(Gated.removeOutside, .{ &gated, io });
    try io.sleep(.fromMilliseconds(5), .awake);
    try expect.failure(error.Canceled, removal.cancel(io));
    try testing.expect(!try gated.remove(io, null));
    gated.gate.store(true, .release);
    // The read's end frees the entry: the allocator's leak check holds it to that.
    try testing.expect(reading.await(io));
}

test "a canceled remove of what is being read returns Canceled, and the last read to end frees it" {
    try simulated(removeCanceled);
}

/// Answers with what two of a template's expressions stand for, and says
/// which name it does not have.
fn describeCell(_: *Counter, call: *Call, uri: []const u8) Call.Error!parley.ReadResult {
    const contents = try call.arena.alloc(parley.types.ResourceContents, 1);
    contents[0] = .{ .uri = uri, .text = try call.arena.print("{s} of {s}, {s}", .{
        call.variable("cell") orelse return error.HandlerFailed,
        call.variable("sheet") orelse return error.HandlerFailed,
        call.variable("book") orelse "no book",
    }) };
    return .{ .contents = contents };
}

test "a template's read sees what each expression stands for, and a resource's sees none" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var counter: Counter = .{ .name = "cells" };
    var s = try newServer(testing.allocator, io);
    defer s.deinit(io);
    try s.addTemplateFor(io, .{ .uri_template = "sheet://{sheet}/{cell}", .name = "a cell" }, &counter, describeCell);
    try s.addResourceFor(io, .{ .uri = "sheet://plain", .name = "plain" }, &counter, describeCell);
    try expectContains(try ask(&s, io, a, "resources/read", "\"uri\":\"sheet://my%20costs/B4\","), "\"text\":\"B4 of my costs, no book\"");
    try testing.expectEqualStrings("the handler failed", try ask(&s, io, a, "resources/read", "\"uri\":\"sheet://plain\","));
}
