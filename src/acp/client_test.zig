//! The connection to an agent: what it offers, signing in, the sessions it
//! holds, the ways a conversation ends, and what is the vendor's own.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const Peer = @import("../Peer.zig");
const Client = @import("Client.zig");
const Session = @import("Session.zig");
const types = @import("types.zig");
const scripted = @import("agent_test.zig");

const Io = std.Io;
const testing = std.testing;
const expect = shakedown.expect;
const Agent = scripted.Agent;
const Person = scripted.Person;
const desk: types.Implementation = .{ .name = "desk", .version = "1" };

fn offerMuch(a: *Agent) !void {
    try a.say("starting the agent");
    const hello = try a.expect("initialize");
    try hello.has("\"subagents\":{}");
    try hello.has("\"auth\":{\"terminal\":true}");
    try hello.has("\"_meta\":{\"vendor/x\":true}");
    try a.answer(hello,
        \\{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true},"mcpCapabilities":7,"sessionCapabilities":{"resume":{},"list":{},"delete":{}}},"authMethods":[{"id":"web","name":"Browser"},{"id":"tty","name":"Terminal","type":"terminal","args":["--login"]}],"agentInfo":{"name":"scripted","version":"2"},"_meta":{"vendor":"y"}}
    );
    try a.listen();
}

fn hearOffer(p: Person) !void {
    try p.client.connect(p.io, .{});
    const agent = p.client.agent();
    try testing.expectEqualStrings("scripted", agent.info.?.name);
    try testing.expect(agent.can.history);
    try testing.expect(agent.can.reopen);
    try testing.expect(agent.can.list);
    try testing.expect(agent.can.images);
    try testing.expect(!agent.can.audio);
    try testing.expect(!agent.can.close);
    try testing.expect(!agent.can.mcp_http);
    try expect.equal(@as(usize, 1), agent.skipped.len);
    try expect.equal(@as(usize, 2), agent.sign_ins.len);
    try testing.expect(agent.sign_ins[0].how == .agent);
    try testing.expectEqualStrings("--login", agent.sign_ins[1].how.terminal.args[0]);
    try testing.expect(std.mem.find(u8, agent.raw.bytes, "\"vendor\":\"y\"") != null);
}

fn offering(io: Io) !void {
    try scripted.play(io, .{ .client = .{
        .info = desk,
        .shows = .{ .subagents = true, .terminal_sign_in = true },
        .extensions = .{ .bytes = "{\"vendor/x\":true}" },
    } }, offerMuch, hearOffer);
}

test "an agent is told what the program shows, and says what it offers, past a line that is no message" {
    try scripted.simulated(offering);
}

fn speakLater(a: *Agent) !void {
    try a.answer(try a.expect("initialize"), "{\"protocolVersion\":9}");
    try a.listen();
}

fn hearLater(p: Person) !void {
    var why: Client.Diagnostics = .{ .arena = p.arena };
    try expect.failure(error.Protocol, p.client.connect(p.io, .{ .diagnostics = &why }));
    try testing.expect(why.said.len != 0);
}

fn otherVersion(io: Io) !void {
    try scripted.play(io, .{}, speakLater, hearLater);
}

test "an agent that speaks another version is told as that" {
    try scripted.simulated(otherVersion);
}

fn wantSignIn(a: *Agent) !void {
    try a.answer(try a.expect("initialize"),
        \\{"protocolVersion":1,"authMethods":[{"id":"web","name":"Browser"},{"id":"tty","name":"Terminal","type":"terminal","args":["--login"]}]}
    );
    try a.refuse(try a.expect("session/new"), -32000, "sign in first");
    const signing = try a.expect("authenticate");
    try signing.has("\"methodId\":\"web\"");
    // A person takes their time in a browser.
    try a.io.sleep(.fromSeconds(1800), .awake);
    try a.answer(signing, "{}");
    try a.openAs("s1");
    try a.refuse(try a.expect("session/prompt"), -32000, "signed out");
    try a.listen();
}

fn signIn(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    var why: Client.Diagnostics = .{ .arena = p.arena };
    try expect.failure(error.SignInNeeded, p.client.open(io, .{ .cwd = "/work" }, .{ .diagnostics = &why }));
    try testing.expectEqualStrings("sign in first", why.failure.?.message);
    // Neither is sent.
    try expect.failure(error.Misconfigured, p.client.signIn(io, "tty", .{}));
    try expect.failure(error.NotOffered, p.client.signIn(io, "sms", .{}));
    try p.client.signIn(io, "web", .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "hello");
    while (try turn.next(io, p.arena)) |_| return error.TestUnexpectedResult;
    try testing.expectEqualStrings("signed out", turn.end.?.what.settled.how.sign_in_needed.message);
}

fn signingIn(io: Io) !void {
    try scripted.play(io, .{}, wantSignIn, signIn);
}

test "an agent that wants to be signed in to says so by name, and opens a session once it is" {
    try scripted.simulated(signingIn);
}

fn holdSessions(a: *Agent) !void {
    try a.greet("{\"auth\":{\"status\":{},\"logout\":{}},\"sessionCapabilities\":{\"list\":{},\"delete\":{},\"options\":{}}}");
    try a.answer(try a.expect("auth/status"), "{\"state\":\"authenticated\"}");
    const first = try a.expect("session/list");
    try first.has("\"cwd\":\"/work\"");
    try a.answer(first, "{\"sessions\":[{\"sessionId\":\"a\",\"cwd\":\"/work\"}],\"nextCursor\":\"2\"}");
    const second = try a.expect("session/list");
    try second.has("\"cursor\":\"2\"");
    try a.answer(second, "{\"sessions\":[{\"sessionId\":\"b\",\"cwd\":\"/work\",\"title\":\"B\"}]}");
    const deleting = try a.expect("session/delete");
    try deleting.has("\"sessionId\":\"a\"");
    try a.answer(deleting, "{}");
    // A list that leads back to itself.
    for (0..2) |_| try a.answer(try a.expect("session/list"), "{\"sessions\":[],\"nextCursor\":\"x\"}");
    try a.answer(try a.expect("session/options"), "{\"modes\":{\"currentModeId\":\"plan\",\"availableModes\":[{\"id\":\"plan\",\"name\":\"Plan\"}]}}");
    try a.answer(try a.expect("logout"), "{}");
    try a.listen();
}

fn askOfSessions(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    try testing.expect((try p.client.standing(io, p.arena, .{})).state == .authenticated);
    const all = try p.client.list(io, p.arena, "/work", .{});
    try expect.equal(@as(usize, 2), all.len);
    try testing.expectEqualStrings("b", all[1].id);
    try p.client.delete(io, "a", .{});
    try expect.failure(error.Protocol, p.client.list(io, p.arena, null, .{}));
    const settings = try p.client.preview(io, p.arena, "/work", .{});
    try testing.expectEqualStrings("plan", settings[0].value.choice.current);
    try p.client.signOut(io, .{});
}

fn holding(io: Io) !void {
    try scripted.play(io, .{}, holdSessions, askOfSessions);
}

test "the sessions an agent holds are listed over every page, and deleted" {
    try scripted.simulated(holding);
}

fn offerNothing(a: *Agent) !void {
    try a.greet("{}");
    // Nothing else was sent.
    try expect.failure(error.EndOfStream, a.expect(""));
}

fn askForMore(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    try expect.failure(error.NotOffered, p.client.list(io, p.arena, null, .{}));
    try expect.failure(error.NotOffered, p.client.delete(io, "a", .{}));
    try expect.failure(error.NotOffered, p.client.standing(io, p.arena, .{}));
    try expect.failure(error.NotOffered, p.client.signOut(io, .{}));
    try expect.failure(error.NotOffered, p.client.preview(io, p.arena, "/work", .{}));
    try expect.failure(error.NotOffered, p.client.open(io, .{ .cwd = "/work", .additional_directories = &.{"/more"} }, .{}));
    try expect.failure(error.NotOffered, p.client.open(io, .{ .cwd = "/work", .mcp_servers = &.{.{ .http = .{ .name = "m", .url = "http://localhost/" } }} }, .{}));
    try expect.failure(error.Misconfigured, p.client.open(io, .{ .cwd = "work" }, .{}));
    var why: Client.Diagnostics = .{ .arena = p.arena };
    try expect.failure(error.NotOffered, p.client.reopen(io, "a", .{ .cwd = "/work" }, .told, .{ .diagnostics = &why }));
    try testing.expect(std.mem.find(u8, why.said, "session/resume") != null);
}

fn offeringNothing(io: Io) !void {
    try scripted.play(io, .{}, offerNothing, askForMore);
}

test "what an agent does not offer is told before anything is sent, reopening a session too" {
    try scripted.simulated(offeringNothing);
}

/// What the program hears beside its sessions.
const Ear = struct {
    handlers: Client.Handlers = .{ .standing = standing, .method = method, .other = other, .stray = stray },
    standings: u32 = 0,
    others: u32 = 0,
    strays: u32 = 0,

    fn of(h: *Client.Handlers) *Ear {
        return @alignCast(@fieldParentPtr("handlers", h));
    }

    fn standing(h: *Client.Handlers, _: Io, now: types.Standing) void {
        if (now.state == .unauthenticated) of(h).standings += 1;
    }

    fn method(_: *Client.Handlers, io: Io, request: *Peer.Incoming) Peer.Handler.Error!void {
        if (!std.mem.eql(u8, request.method, "vendor/pick")) return request.refuse(io, .method_not_found, "no such method", null);
        request.answerLater(io, .{ .picked = @as(u32, 2) }) catch |err| switch (err) {
            // It was refused instead.
            error.NotJson => {},
            else => |e| return e,
        };
    }

    fn other(h: *Client.Handlers, _: Io, _: std.mem.Allocator, n: strand.jsonrpc.Notification) Peer.Handler.Error!void {
        if (std.mem.eql(u8, n.method, "vendor/news")) of(h).others += 1;
    }

    fn stray(h: *Client.Handlers, _: Io, _: []const u8) void {
        of(h).strays += 1;
    }
};

fn speakVendor(a: *Agent) !void {
    try a.say("banner");
    try a.greet("{}");
    const asked = try a.expect("vendor/do");
    try asked.has("\"n\":3");
    try a.ask("p", "vendor/pick", "{\"of\":[1,2]}");
    try a.expectAnswer("p", "{\"picked\":2}");
    try a.ask("q", "fs/read_text_file", "{\"sessionId\":\"s\",\"path\":\"/etc/passwd\"}");
    try a.expectAnswer("q", "-32601");
    try a.tell("vendor/news", "{}");
    try a.tell("auth/status_update", "{\"state\":\"unauthenticated\"}");
    try a.answer(asked, "{\"done\":[true],\"_meta\":{}}");
    try (try a.expect("vendor/tell")).has("\"x\":\"y\"");
    try a.listen();
}

fn hearVendor(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const said = try p.client.request(io, p.arena, "vendor/do", .{ .n = @as(u32, 3) }, .{});
    try testing.expectEqualStrings("{\"done\":[true],\"_meta\":{}}", said.bytes);
    try p.client.notify(io, "vendor/tell", .{ .x = "y" }, .{});
    const ear = Ear.of(p.client.options.handlers.?);
    try expect.equal(@as(u32, 1), ear.standings);
    try expect.equal(@as(u32, 1), ear.others);
    try expect.equal(@as(u32, 1), ear.strays);
}

fn vendor(io: Io) !void {
    var ear: Ear = .{};
    try scripted.play(io, .{ .client = .{ .info = desk, .handlers = &ear.handlers } }, speakVendor, hearVendor);
}

test "a vendor's own methods go both ways, and one nobody takes is refused" {
    try scripted.simulated(vendor);
}

fn workOn(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    _ = try a.expect("session/prompt");
    try a.speak("s1", "one");
}

fn dieAtWork(a: *Agent) !void {
    try workOn(a);
    try a.askLeave("p", "s1");
    a.die();
    try a.listen();
}

fn hearDeath(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    const ticket = try session.prompt(io, &.{.{ .text = .{ .text = "work" } }}, .{});
    try testing.expectEqualStrings("one", (try session.next(io, p.arena)).?.what.update.chunk.content.text.text);
    // Whether the request was seen before the end came or not, none waits
    // once the prompt is settled, and the end is known by then.
    var waiting: usize = 0;
    var settled: ?Session.Settled = null;
    while (try session.next(io, p.arena)) |event| switch (event.what) {
        .permission => waiting += 1,
        .withdrawn => waiting -= 1,
        .settled => |end| {
            settled = end;
            try expect.equal(@as(usize, 0), waiting);
            try expect.equal(Client.End.gone, p.client.ended(io).?);
        },
        else => return error.TestUnexpectedResult,
    };
    try expect.equal(ticket, settled.?.ticket);
    try expect.equal(Client.End.gone, settled.?.how.unanswered);
    try expect.equal(Client.End.gone, p.client.ended(io).?);
    try expect.failure(error.Closed, session.ask(io, "more"));
    try expect.failure(error.Closed, p.open());
}

fn dying(io: Io) !void {
    try scripted.play(io, .{}, dieAtWork, hearDeath);
}

test "an agent that dies at its work is gone: what it said is read, and its prompt is unanswered" {
    try scripted.simulated(dying);
}

fn fallSilent(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try a.speak("s1", "one");
    // Waiting for a person is no silence.
    try a.askLeave("p", "s1");
    try a.expectAnswer("p", "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"yes\"}}");
    try a.io.sleep(.fromSeconds(7200), .awake);
    try a.speak("s1", "late");
    try a.io.sleep(.fromSeconds(200), .awake);
    try a.answer(prompt, "{\"stopReason\":\"end_turn\"}");
    try a.listen();
}

fn hearSilence(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    // With nothing asked of it, it may be silent as long as it likes.
    try io.sleep(.fromSeconds(7200), .awake);
    var turn = try session.ask(io, "work");
    _ = (try turn.next(io, p.arena)).?;
    const permission = (try turn.next(io, p.arena)).?.what.permission;
    try io.sleep(.fromSeconds(36_000), .awake);
    try testing.expect(p.client.ended(io) == null);
    try session.decide(io, permission.ask, .{ .option = "yes" });
    const start = Io.Clock.awake.now(io);
    try testing.expect((try turn.next(io, p.arena)).?.what == .silent);
    const took = @divFloor(Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, std.time.ns_per_s);
    try testing.expect(took >= 300 and took <= 600);
    try testing.expect(p.client.ended(io) == null);
    // Once, until it says something, and nothing is over.
    try testing.expectEqualStrings("late", (try turn.next(io, p.arena)).?.what.update.chunk.content.text.text);
    try testing.expect(try turn.next(io, p.arena) == null);
    try testing.expect(turn.end.?.what.settled.how.finished == .end_turn);
}

fn silent(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .silence = .fromSeconds(300) } }, fallSilent, hearSilence);
}

test "an agent that says nothing with a prompt to answer is told as silent, and one that waits for a person is not" {
    try scripted.simulated(silent);
}

fn hangInOne(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("hung");
    try a.openAs("busy");
    const hung = try a.expect("session/prompt");
    const busy = try a.expect("session/prompt");
    for (0..10) |_| {
        try a.io.sleep(.fromSeconds(100), .awake);
        try a.speak("busy", "working");
        try a.tell("vendor/alive", "{}");
    }
    try a.answer(busy, "{\"stopReason\":\"end_turn\"}");
    try a.answer(hung, "{\"stopReason\":\"end_turn\"}");
    try a.listen();
}

fn hearOneHang(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const hung = try p.open();
    defer hung.deinit(io);
    const busy = try p.open();
    defer busy.deinit(io);
    const start = Io.Clock.awake.now(io);
    var of_hung = try hung.ask(io, "work");
    var of_busy = try busy.ask(io, "work");
    try testing.expect((try of_hung.next(io, p.arena)).?.what == .silent);
    const took = @divFloor(Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, std.time.ns_per_s);
    try testing.expect(took >= 300 and took <= 600);
    while (try of_busy.next(io, p.arena)) |event| try testing.expect(event.what == .update);
    try testing.expect(try of_hung.next(io, p.arena) == null);
    try testing.expect(of_hung.end.?.what.settled.how.finished == .end_turn);
}

fn hangingInOne(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .silence = .fromSeconds(300) } }, hangInOne, hearOneHang);
}

test "a session the agent hangs in is told so while it works in another, which is not" {
    try scripted.simulated(hangingInOne);
}

fn exitTalking(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    _ = try a.expect("session/prompt");
    for (0..100) |n| try a.speak("s1", try a.print("{d}", .{n}));
    // Its output stays open, as where something it started has it.
    try a.listen();
}

fn readAfterExit(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    var exiting = try io.concurrent(Client.exited, .{ p.client, io, .fromSeconds(5) });
    defer if (exiting.cancel(io)) |_| {} else |_| {};
    // Most of what it said waits for the program, which takes its time.
    try io.sleep(.fromSeconds(3600), .awake);
    try testing.expect(p.client.ended(io) == null);
    const start = Io.Clock.awake.now(io);
    for (0..100) |n| try testing.expectEqualStrings(try std.mem.print(try p.arena.alloc(u8, 8), "{d}", .{n}), (try turn.next(io, p.arena)).?.what.update.chunk.content.text.text);
    try testing.expect(try turn.next(io, p.arena) == null);
    try expect.equal(Client.End.gone, turn.end.?.what.settled.how.unanswered);
    try exiting.await(io);
    const took = @divFloor(Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, std.time.ns_per_s);
    try testing.expect(took <= 10);
}

fn exitingTalking(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .held = .literal("4KiB") } }, .from = 1024 }, exitTalking, readAfterExit);
}

test "an agent whose process exited is read to what it said last, and then gone, its output open or not" {
    try scripted.simulated(exitingTalking);
}

fn talkNonsense(a: *Agent) !void {
    try workOn(a);
    for (0..11) |_| try a.say("Segmentation fault");
    try a.listen();
}

fn hearNonsense(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    while (try turn.next(io, p.arena)) |event| try testing.expect(event.what == .update);
    try expect.equal(Client.End.nonsense, turn.end.?.what.settled.how.unanswered);
    try expect.equal(Client.End.nonsense, p.client.ended(io).?);
}

fn nonsense(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .strays = 10 } } }, talkNonsense, hearNonsense);
}

test "an agent whose lines are no messages any more ends as nonsense" {
    try scripted.simulated(nonsense);
}

fn readNothing(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    try a.io.sleep(.fromSeconds(3600), .awake);
}

fn sendToNobody(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    const long: [4096]u8 = @splat('a');
    const start = Io.Clock.awake.now(io);
    try expect.failure(error.TimedOut, session.ask(io, &long));
    try expect.failure(error.TimedOut, session.cancel(io, .{}));
    try expect.failure(error.TimedOut, p.client.request(io, p.arena, "vendor/do", .{}, .{ .timeout = .fromSeconds(5) }));
    const took = @divFloor(Io.Clock.awake.now(io).nanoseconds - start.nanoseconds, std.time.ns_per_s);
    try testing.expect(took >= 25 and took <= 35);
    try testing.expect(p.client.ended(io) == null);
}

fn stalled(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .timeout = .fromSeconds(10) }, .to = 512 }, readNothing, sendToNobody);
}

test "an agent that reads nothing costs each call its time and no more" {
    try scripted.simulated(stalled);
}

fn stay(a: *Agent) !void {
    try workOn(a);
    try a.listen();
}

fn leave(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    _ = (try turn.next(io, p.arena)).?;
    p.client.close(io);
    try testing.expect(try turn.next(io, p.arena) == null);
    try expect.equal(Client.End.closed, turn.end.?.what.settled.how.unanswered);
    try expect.failure(error.Closed, p.client.notify(io, "x", .{}, .{}));
}

fn leaving(io: Io) !void {
    try scripted.play(io, .{}, stay, leave);
}

test "a conversation the program closes ends as closed" {
    try scripted.simulated(leaving);
}
