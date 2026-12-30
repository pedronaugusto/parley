//! A session with an agent: its turns, its permission requests, what is held
//! back and what is given up, its settings, and opening one again.
const std = @import("std");
const aegis = @import("aegis");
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

/// The text of a piece of the agent's message.
fn textOf(event: ?Session.Event) ![]const u8 {
    const said = event orelse return error.TestUnexpectedResult;
    if (said.what != .update or said.what.update != .chunk) return error.TestUnexpectedResult;
    return said.what.update.chunk.content.text.text;
}

fn finished(turn: *const Session.Turn) !types.Stop {
    const end = turn.end orelse return error.TestUnexpectedResult;
    if (end.what.settled.how != .finished) return error.TestUnexpectedResult;
    return end.what.settled.how.finished;
}

fn askAndDo(a: *Agent) !void {
    try a.greet("{}");
    // It speaks of the session before it gives its id.
    const opening = try a.expect("session/new");
    try opening.has("\"cwd\":\"/work\"");
    try opening.has("\"mcpServers\":[]");
    try a.speak("s1", "welcome");
    try a.speak("nobody", "lost");
    try a.answer(opening, "{\"sessionId\":\"s1\",\"_meta\":{\"seat\":4}}");
    const prompt = try a.expect("session/prompt");
    try prompt.has("\"text\":\"build it\"");
    try prompt.has("\"_meta\":{\"trace\":\"t\"}");
    try a.speak("s1", "looking");
    try a.askLeave("p", "s1");
    try a.expectAnswer("p", "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"yes\"}}");
    try a.update("s1", "{\"sessionUpdate\":\"vendor_mood\",\"mood\":\"good\"}");
    try a.update("s1", "{\"sessionUpdate\":\"agent_message_chunk\",\"content\":7}");
    try a.stop(prompt, "end_turn");
    try a.listen();
}

fn watchAndAllow(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    try testing.expectEqualStrings("s1", session.id);
    try testing.expect(std.mem.find(u8, (try session.answer(io, a)).bytes, "\"seat\":4") != null);
    try testing.expectEqualStrings("welcome", try textOf(try session.next(io, a)));
    const ticket = try session.prompt(io, &.{.{ .text = .{ .text = "build it" } }}, .{ .meta = .{ .bytes = "{\"trace\":\"t\"}" } });
    try testing.expectEqualStrings("looking", try textOf(try session.next(io, a)));
    const permission = (try session.next(io, a)).?.what.permission;
    try testing.expectEqualStrings("Run make", permission.title.?);
    try testing.expectEqualStrings("t1", permission.subject.tool.id);
    try expect.equal(@as(usize, 2), permission.options.len);
    try testing.expect(permission.options[0].kind == .allow_once);
    // One it did not offer is not sent, and the request waits on.
    try expect.failure(error.NotOffered, session.decide(io, permission.ask, .{ .option = "always" }));
    try session.decide(io, permission.ask, .{ .option = "yes" });
    try expect.failure(error.Gone, session.decide(io, permission.ask, .{ .option = "yes" }));
    const unknown = (try session.next(io, a)).?;
    try testing.expectEqualStrings("vendor_mood", unknown.what.update.other);
    try testing.expect(std.mem.find(u8, unknown.raw.?.bytes, "\"mood\":\"good\"") != null);
    const unread = (try session.next(io, a)).?;
    try testing.expect(unread.what == .unread);
    try testing.expect(unread.raw != null);
    const settled = (try session.next(io, a)).?.what.settled;
    try expect.equal(ticket, settled.ticket);
    try testing.expect(settled.how.finished == .end_turn);
}

fn turning(io: Io) !void {
    try scripted.play(io, .{}, askAndDo, watchAndAllow);
}

test "a turn is read as it comes, a permission in its place, and what nobody named yet whole" {
    try scripted.simulated(turning);
}

fn stopWhenTold(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try a.askLeave("p", "s1");
    try (try a.expect("session/cancel")).has("\"sessionId\":\"s1\"");
    try a.expectAnswer("p", "{\"outcome\":{\"outcome\":\"cancelled\"}}");
    // The turn is not over yet, and nobody is asked.
    try a.askLeave("q", "s1");
    try a.expectAnswer("q", "{\"outcome\":{\"outcome\":\"cancelled\"}}");
    try a.speak("s1", "stopping");
    try a.stop(prompt, "cancelled");
    // The next turn is asked about again.
    const next = try a.expect("session/prompt");
    try a.askLeave("r", "s1");
    try a.expectAnswer("r", "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"no\"}}");
    try a.stop(next, "refusal");
    try a.listen();
}

fn cancelAtWork(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    const permission = (try turn.next(io, a)).?.what.permission;
    try session.cancel(io, .{});
    try expect.failure(error.Gone, session.decide(io, permission.ask, .{ .option = "yes" }));
    try expect.equal(permission.ask, (try turn.next(io, a)).?.what.withdrawn);
    try testing.expectEqualStrings("stopping", try textOf(try turn.next(io, a)));
    try testing.expect(try turn.next(io, a) == null);
    try testing.expect(try finished(&turn) == .cancelled);
    var after = try session.ask(io, "other work");
    try session.decide(io, (try after.next(io, a)).?.what.permission.ask, .{ .option = "no" });
    try testing.expect(try after.next(io, a) == null);
    try testing.expect(try finished(&after) == .refusal);
}

fn canceling(io: Io) !void {
    try scripted.play(io, .{}, stopWhenTold, cancelAtWork);
}

test "a cancel answers each permission request, those that come after it too, and the turn ends as canceled" {
    try scripted.simulated(canceling);
}

const allowed = "{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"yes\"}}";
const refused = "{\"outcome\":{\"outcome\":\"cancelled\"}}";

fn workWithChild(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try a.update("s1", "{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"c1\",\"title\":\"Tests\",\"capabilities\":{\"cancel\":{}}}");
    try a.speak("c1", "testing");
    try a.askLeave("own", "s1");
    try a.askLeave("child", "c1");
    // The turn is canceled, the session it started is not.
    try (try a.expect("session/cancel")).has("\"sessionId\":\"s1\"");
    try a.expectAnswer("own", refused);
    try a.askLeave("later", "c1");
    try a.expectAnswer("child", allowed);
    try a.expectAnswer("later", allowed);
    try a.askLeave("last", "c1");
    try (try a.expect("session/cancel")).has("\"sessionId\":\"c1\"");
    try a.expectAnswer("last", refused);
    try a.stop(prompt, "cancelled");
    try a.listen();
}

fn cancelParent(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    try testing.expect((try turn.next(io, a)).?.what.update == .subagent);
    const said = (try turn.next(io, a)).?;
    try testing.expectEqualStrings("c1", said.session);
    try testing.expectEqualStrings("testing", try textOf(said));
    const own = (try turn.next(io, a)).?.what.permission;
    const child = (try turn.next(io, a)).?;
    try testing.expectEqualStrings("c1", child.session);
    try session.cancel(io, .{});
    try expect.equal(own.ask, (try turn.next(io, a)).?.what.withdrawn);
    const later = (try turn.next(io, a)).?;
    try testing.expectEqualStrings("c1", later.session);
    try session.decide(io, child.what.permission.ask, .{ .option = "yes" });
    try session.decide(io, later.what.permission.ask, .{ .option = "yes" });
    const last = (try turn.next(io, a)).?.what.permission;
    try session.cancelChild(io, "c1", .{});
    try expect.failure(error.Gone, session.decide(io, last.ask, .{ .option = "yes" }));
    try expect.equal(last.ask, (try turn.next(io, a)).?.what.withdrawn);
    try testing.expect(try turn.next(io, a) == null);
    try testing.expect(try finished(&turn) == .cancelled);
}

fn cancelingParent(io: Io) !void {
    try scripted.play(io, .{}, workWithChild, cancelParent);
}

test "a cancel is the session's own: one it started is asked about on, until it is canceled itself" {
    try scripted.simulated(cancelingParent);
}

/// Longer than what goes to an agent that takes little at a time.
const long_text: [2048]u8 = @splat('w');
const narrow: scripted.Setup = .{ .client = .{ .info = desk, .timeout = .fromSeconds(10) }, .to = 512 };

fn sayLong(client: *Client, io: Io) Client.CallError!void {
    return client.notify(io, "vendor/hold", .{ .text = @as([]const u8, &long_text) }, .{});
}

/// Has the client write to an agent that does not read: whatever it says next
/// waits for that.
fn hold(p: Person) !Io.Future(Client.CallError!void) {
    const holding = try p.io.concurrent(sayLong, .{ p.client, p.io });
    // Long enough for it to have its turn to write.
    try p.io.sleep(.fromMilliseconds(100), .awake);
    return holding;
}

fn hearLateCancel(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    try a.io.sleep(.fromSeconds(5), .awake);
    _ = try a.expect("vendor/hold");
    const prompt = try a.expect("session/prompt");
    try (try a.expect("session/cancel")).has("\"sessionId\":\"s1\"");
    try a.stop(prompt, "cancelled");
    // One nobody canceled is followed by nothing.
    const next = try a.expect("session/prompt");
    _ = try a.expect("vendor/then");
    try a.stop(next, "end_turn");
    try a.listen();
}

fn cancelUnsent(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var holding = try hold(p);
    defer if (holding.cancel(io)) |_| {} else |_| {};
    var asking = try io.concurrent(Session.ask, .{ session, io, "work" });
    defer if (asking.cancel(io)) |_| {} else |_| {};
    try io.sleep(.fromMilliseconds(100), .awake);
    // It is not told itself: the agent takes nothing yet.
    try expect.failure(error.TimedOut, session.cancel(io, .{ .timeout = .fromSeconds(1) }));
    var turn = try asking.await(io);
    try testing.expect(try turn.next(io, p.arena) == null);
    try testing.expect(try finished(&turn) == .cancelled);
    var after = try session.ask(io, "other work");
    try p.client.notify(io, "vendor/then", .{}, .{});
    try testing.expect(try after.next(io, p.arena) == null);
    try testing.expect(try finished(&after) == .end_turn);
}

fn cancelingUnsent(io: Io) !void {
    try scripted.play(io, narrow, hearLateCancel, cancelUnsent);
}

test "a prompt canceled before the agent has it is followed by its cancel" {
    try scripted.simulated(cancelingUnsent);
}

fn hearCutPrompt(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    try a.io.sleep(.fromSeconds(15), .awake);
    try (try a.expect("session/prompt")).has("www");
    try (try a.expect("session/cancel")).has("\"sessionId\":\"s1\"");
    const next = try a.expect("session/prompt");
    try next.has("\"text\":\"again\"");
    try a.stop(next, "end_turn");
    try a.listen();
}

fn promptAgain(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    try expect.failure(error.TimedOut, session.ask(io, &long_text));
    var turn = try session.ask(io, "again");
    try testing.expect(try turn.next(io, p.arena) == null);
    try testing.expect(try finished(&turn) == .end_turn);
}

fn cuttingPrompt(io: Io) !void {
    try scripted.play(io, narrow, hearCutPrompt, promptAgain);
}

test "a prompt cut partway is whole once the agent reads, and canceled before the next is sent" {
    try scripted.simulated(cuttingPrompt);
}

fn askThenStall(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try a.askLeave("p", "s1");
    try a.io.sleep(.fromSeconds(5), .awake);
    _ = try a.expect("vendor/hold");
    _ = try a.expect("session/cancel");
    try a.expectAnswer("p", "{\"outcome\":{\"outcome\":\"cancelled\"}}");
    try a.stop(prompt, "cancelled");
    try a.listen();
}

fn decideTooLate(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    const permission = (try turn.next(io, p.arena)).?.what.permission;
    var holding = try hold(p);
    defer if (holding.cancel(io)) |_| {} else |_| {};
    var stopping = try io.concurrent(Session.cancel, .{ session, io, .{} });
    defer if (stopping.cancel(io)) |_| {} else |_| {};
    try io.sleep(.fromMilliseconds(100), .awake);
    // The agent has not been told yet, and the word comes too late.
    try expect.failure(error.Gone, session.decide(io, permission.ask, .{ .option = "yes" }));
    try stopping.await(io);
    try expect.equal(permission.ask, (try turn.next(io, p.arena)).?.what.withdrawn);
    try testing.expect(try turn.next(io, p.arena) == null);
    try testing.expect(try finished(&turn) == .cancelled);
}

fn decidingTooLate(io: Io) !void {
    try scripted.play(io, narrow, askThenStall, decideTooLate);
}

test "once a cancel is called no decision goes out, though the agent is not told yet" {
    try scripted.simulated(decidingTooLate);
}

fn failWhileAsking(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try a.update("s1", "{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"c1\"}");
    try a.askLeave("child", "c1");
    try a.askLeave("own", "s1");
    _ = try a.expect("vendor/seen");
    try a.refuse(prompt, -32603, "overloaded");
    try a.expectAnswer("own", refused);
    try a.expectAnswer("child", allowed);
    try a.listen();
}

fn seeItGo(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    try testing.expect((try turn.next(io, a)).?.what.update == .subagent);
    const child = (try turn.next(io, a)).?.what.permission;
    const own = (try turn.next(io, a)).?.what.permission;
    try p.client.notify(io, "vendor/seen", .{}, .{});
    // Within the turn it went with.
    try expect.equal(own.ask, (try turn.next(io, a)).?.what.withdrawn);
    try testing.expect(try turn.next(io, a) == null);
    try testing.expectEqualStrings("overloaded", turn.end.?.what.settled.how.refused.message);
    try expect.failure(error.Gone, session.decide(io, own.ask, .{ .option = "yes" }));
    try session.decide(io, child.ask, .{ .option = "yes" });
}

fn failingWhileAsking(io: Io) !void {
    try scripted.play(io, .{}, failWhileAsking, seeItGo);
}

test "what a turn still asked goes with it, and what a session it started asked does not" {
    try scripted.simulated(failingWhileAsking);
}

fn takeBack(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try a.askLeave("p", "s1");
    _ = try a.expect("vendor/seen");
    try a.tell("$/cancel_request", "{\"requestId\":\"p\"}");
    try a.expectAnswer("p", "-32800");
    // One nobody can answer is refused, and does not wait.
    try a.ask("q", "session/request_permission", "{\"sessionId\":\"s1\",\"options\":[{\"optionId\":\"x\"}]}");
    try a.expectAnswer("q", "-32602");
    try a.askLeave("r", "elsewhere");
    try a.expectAnswer("r", "-32002");
    try a.stop(prompt, "end_turn");
    try a.listen();
}

fn seeItTaken(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    const permission = (try turn.next(io, a)).?.what.permission;
    try p.client.notify(io, "vendor/seen", .{}, .{});
    try expect.equal(permission.ask, (try turn.next(io, a)).?.what.withdrawn);
    try expect.failure(error.Gone, session.decide(io, permission.ask, .{ .option = null }));
    try testing.expect((try turn.next(io, a)).?.what == .unread);
    try testing.expect(try turn.next(io, a) == null);
}

fn takingBack(io: Io) !void {
    try scripted.play(io, .{}, takeBack, seeItTaken);
}

test "a permission request the agent takes back is withdrawn, and one that does not read is refused" {
    try scripted.simulated(takingBack);
}

const offers_both = "{\"loadSession\":true,\"sessionCapabilities\":{\"resume\":{}}}";
const mode_answer = "{\"modes\":{\"currentModeId\":\"plan\",\"availableModes\":[{\"id\":\"plan\",\"name\":\"Plan\"},{\"id\":\"do\",\"name\":\"Do\"}]}}";

fn tellPast(a: *Agent) !void {
    try a.greet(offers_both);
    const loading = try a.expect("session/load");
    try loading.has("\"sessionId\":\"old\"");
    try a.speak("old", "before");
    try a.update("old", "{\"sessionUpdate\":\"current_mode_update\",\"currentModeId\":\"do\"}");
    try a.answer(loading, mode_answer);
    try a.speak("old", "after");
    const again = try a.expect("session/resume");
    try again.has("\"sessionId\":\"other\"");
    try a.answer(again, "{}");
    try a.speak("other", "new");
    try a.refuse(try a.expect("session/resume"), -32002, "no such session");
    try a.listen();
}

fn openAgain(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const told = try p.client.reopen(io, "old", .{ .cwd = "/work" }, .told, .{});
    defer told.deinit(io);
    try testing.expect(told.is_past_told);
    // It takes neither before the program read that it is open.
    try expect.failure(error.Misconfigured, told.ask(io, "early"));
    try expect.failure(error.Misconfigured, told.set(io, "mode", .{ .choice = "do" }, .{}));
    try testing.expectEqualStrings("before", try textOf(try told.next(io, a)));
    try testing.expect((try told.next(io, a)).?.what == .settings);
    try testing.expect((try told.next(io, a)).?.what == .opened);
    // The mode in its past is not the one it is in.
    try testing.expectEqualStrings("plan", (try told.settings(io, a)).settings[0].value.choice.current);
    try testing.expectEqualStrings("after", try textOf(try told.next(io, a)));
    // One that is open here is not opened twice.
    try expect.failure(error.Misconfigured, p.client.reopen(io, "old", .{ .cwd = "/work" }, .told, .{}));
    const untold = try p.client.reopen(io, "other", .{ .cwd = "/work" }, .untold, .{});
    defer untold.deinit(io);
    try testing.expect(!untold.is_past_told);
    try testing.expect((try untold.next(io, a)).?.what == .opened);
    try testing.expectEqualStrings("new", try textOf(try untold.next(io, a)));
    const gone = try p.client.reopen(io, "gone", .{ .cwd = "/work" }, .untold, .{});
    defer gone.deinit(io);
    try testing.expectEqualStrings("no such session", (try gone.next(io, a)).?.what.unopened.not_found.message);
    try testing.expect(try gone.next(io, a) == null);
    try expect.failure(error.Closed, gone.ask(io, "work"));
}

fn reopening(io: Io) !void {
    try scripted.play(io, .{}, tellPast, openAgain);
}

test "a session is opened again with its past by load, and without it by resume" {
    try scripted.simulated(reopening);
}

fn tellLongPast(a: *Agent) !void {
    try a.greet(offers_both);
    const loading = try a.expect("session/load");
    try say(a, "old");
    try a.tell("vendor/said", "{}");
    try a.answer(loading, "{}");
    _ = try a.expect("session/load");
    try a.speak("other", "0");
    a.die();
    try a.listen();
}

fn readLongPast(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.client.reopen(io, "old", .{ .cwd = "/work" }, .told, .{});
    defer session.deinit(io);
    try io.sleep(.fromSeconds(3600), .awake);
    // The agent waits for the program to read what it said.
    try testing.expect(Hearing.of(p).said.get() == null);
    try readMuch(session, io);
    try testing.expect((try session.next(io, p.arena)).?.what == .opened);
    // One that ends before its past does.
    const cut = try p.client.reopen(io, "other", .{ .cwd = "/work" }, .told, .{});
    defer cut.deinit(io);
    try testing.expectEqualStrings("0", try textOf(try cut.next(io, p.arena)));
    try expect.equal(Session.End.gone, (try cut.next(io, p.arena)).?.what.unopened.unanswered);
    try testing.expect(try cut.next(io, p.arena) == null);
}

fn tellingLongPast(io: Io) !void {
    var hearing: Hearing = .{};
    try scripted.play(io, .{
        .client = .{ .info = desk, .handlers = &hearing.handlers, .limits = .{ .held = .literal("4KiB"), .most = .literal("8KiB") } },
        .from = 1024,
    }, tellLongPast, readLongPast);
}

test "a past longer than is held is read as it comes, and one cut short says so" {
    try scripted.simulated(tellingLongPast);
}

fn openLate(a: *Agent) !void {
    try a.greet("{\"sessionCapabilities\":{\"resume\":{},\"close\":{}}}");
    // Longer than any other call may take.
    const slow = try a.expect("session/new");
    try a.io.sleep(.fromSeconds(50), .awake);
    try a.answer(slow, "{\"sessionId\":\"slow\"}");
    const late = try a.expect("session/new");
    _ = try a.expect("$/cancel_request");
    try a.answer(late, "{\"sessionId\":\"late\"}");
    const closing = try a.expect("session/close");
    try closing.has("\"sessionId\":\"late\"");
    try a.answer(closing, "{}");
    const again = try a.expect("session/resume");
    try a.io.sleep(.fromSeconds(1), .awake);
    try a.answer(again, "{}");
    try (try a.expect("session/close")).has("\"sessionId\":\"old\"");
    try a.listen();
}

fn openInVain(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const slow = try p.open();
    defer slow.deinit(io);
    try expect.failure(error.TimedOut, p.open());
    try io.sleep(.fromSeconds(5), .awake);
    const again = try p.client.reopen(io, "old", .{ .cwd = "/work" }, .told, .{});
    again.deinit(io);
    try io.sleep(.fromSeconds(5), .awake);
}

fn openingLate(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .timeout = .fromSeconds(10), .opening = .fromSeconds(100) } }, openLate, openInVain);
}

test "a session opened once nobody waits for it is closed, and an opening has its own time" {
    try scripted.simulated(openingLate);
}

const model_options =
    \\"configOptions":[{{"type":"select","id":"model","name":"Model","currentValue":"{s}","options":[{{"value":"a","name":"A"}},{{"value":"b","name":"B"}}]}}]
;

fn openWithLastWord(a: *Agent) !void {
    try a.greet("{}");
    // It speaks of both before it answers with one: that one is as it answers.
    const opening = try a.expect("session/new");
    try a.update("s1", try a.print("{{\"sessionUpdate\":\"config_option_update\"," ++ model_options ++ "}}", .{"a"}));
    try a.update("s1", "{\"sessionUpdate\":\"available_commands_update\",\"availableCommands\":[{\"name\":\"plan\",\"description\":\"Plans\"}]}");
    try a.answer(opening, try a.print("{{\"sessionId\":\"s1\"," ++ model_options ++ "}}", .{"b"}));
    try a.listen();
}

fn hearLastWord(p: Person) !void {
    try p.client.connect(p.io, .{});
    const session = try p.open();
    defer session.deinit(p.io);
    const now = try session.settings(p.io, p.arena);
    try testing.expectEqualStrings("b", now.settings[0].value.choice.current);
    try testing.expectEqualStrings("plan", now.commands[0].name);
}

fn hearingLastWord(io: Io) !void {
    try scripted.play(io, .{}, openWithLastWord, hearLastWord);
}

test "the answer that opens a session has the last word on what it is set to" {
    try scripted.simulated(hearingLastWord);
}

fn loadOnly(a: *Agent) !void {
    try a.greet("{\"loadSession\":true}");
    const loading = try a.expect("session/load");
    for (0..50) |_| try a.speak("old", "a long past");
    try a.update("old", "{\"sessionUpdate\":\"current_mode_update\",\"currentModeId\":\"do\"}");
    try a.answer(loading, "{}");
    try a.speak("old", "now");
    try a.listen();
}

fn openWithoutPast(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.client.reopen(io, "old", .{ .cwd = "/work" }, .untold, .{});
    defer session.deinit(io);
    try testing.expect(!session.is_past_told);
    try testing.expect((try session.next(io, p.arena)).?.what == .opened);
    try testing.expectEqualStrings("now", try textOf(try session.next(io, p.arena)));
}

fn loadingOnly(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .held = .literal("4KiB"), .most = .literal("8KiB") } } }, loadOnly, openWithoutPast);
}

test "an agent that only opens a session with its past does, and the past is passed over where nobody wants it" {
    try scripted.simulated(loadingOnly);
}

fn resumeOnly(a: *Agent) !void {
    try a.greet("{\"sessionCapabilities\":{\"resume\":{}}}");
    try a.answer(try a.expect("session/resume"), "{}");
    try a.listen();
}

fn openWithNone(p: Person) !void {
    try p.client.connect(p.io, .{});
    const session = try p.client.reopen(p.io, "old", .{ .cwd = "/work" }, .told, .{});
    defer session.deinit(p.io);
    try testing.expect(!session.is_past_told);
}

fn resumingOnly(io: Io) !void {
    try scripted.play(io, .{}, resumeOnly, openWithNone);
}

test "an agent that cannot tell a session's past opens it without, and the session says so" {
    try scripted.simulated(resumingOnly);
}

const flood = 200;
/// Set once the agent has written all it had to say.
const Said = aegis.Signal(void);

fn say(a: *Agent, session: []const u8) !void {
    for (0..flood) |n| try a.speak(session, try a.print("{d}", .{n}));
}

fn sayMuch(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    try say(a, "s1");
    try a.tell("vendor/said", "{}");
    try a.stop(prompt, "end_turn");
    try a.listen();
}

/// Hears that the agent came to the end of what it says.
const Hearing = struct {
    handlers: Client.Handlers = .{ .other = other },
    said: Said = .{},

    fn other(h: *Client.Handlers, io: Io, _: std.mem.Allocator, _: strand.jsonrpc.Notification) Peer.Handler.Error!void {
        const hearing: *Hearing = @alignCast(@fieldParentPtr("handlers", h));
        aegis.assert.invariant(hearing.said.set(io, {}), "it is said once");
    }

    fn of(p: Person) *Hearing {
        return @alignCast(@fieldParentPtr("handlers", p.client.options.handlers.?));
    }
};

fn readMuch(session: *Session, io: Io) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (0..flood) |n| {
        var buffer: [8]u8 = undefined;
        try testing.expectEqualStrings(try std.mem.print(&buffer, "{d}", .{n}), try textOf(try session.next(io, arena.allocator())));
        _ = arena.reset(.retain_capacity);
    }
}

fn readSlowly(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    try io.sleep(.fromSeconds(3600), .awake);
    // It is held back, an hour later, with most of it unsaid.
    try testing.expect(Hearing.of(p).said.get() == null);
    try readMuch(session, io);
    try testing.expect(try turn.next(io, p.arena) == null);
    try testing.expect(try finished(&turn) == .end_turn);
    try testing.expect(Hearing.of(p).said.get() != null);
}

fn holdingBack(io: Io) !void {
    var hearing: Hearing = .{};
    try scripted.play(io, .{
        .client = .{ .info = desk, .handlers = &hearing.handlers, .limits = .{ .held = .literal("4KiB") } },
        .from = 1024,
    }, sayMuch, readSlowly);
}

test "a program that reads slowly holds the agent back and loses nothing" {
    try scripted.simulated(holdingBack);
}

fn workInTwo(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("slow");
    try a.openAs("quick");
    const slow = try a.expect("session/prompt");
    const quick = try a.expect("session/prompt");
    try quick.has("\"quick\"");
    try say(a, "slow");
    try a.speak("quick", "done");
    try a.stop(quick, "end_turn");
    try a.stop(slow, "end_turn");
    try a.listen();
}

const Two = struct {
    slow: *Session,
    quick: *Session,
    of_slow: Session.Turn,

    /// Both at work, the quick one read to its end while nobody reads the
    /// slow one.
    fn open(p: Person) !Two {
        const io = p.io;
        try p.client.connect(io, .{});
        const slow = try p.open();
        errdefer slow.deinit(io);
        const quick = try p.open();
        errdefer quick.deinit(io);
        const of_slow = try slow.ask(io, "work");
        var turn = try quick.ask(io, "work");
        try testing.expectEqualStrings("done", try textOf(try turn.next(io, p.arena)));
        try testing.expect(try turn.next(io, p.arena) == null);
        try testing.expect(try finished(&turn) == .end_turn);
        return .{ .slow = slow, .quick = quick, .of_slow = of_slow };
    }

    fn deinit(two: *Two, io: Io) void {
        two.quick.deinit(io);
        two.slow.deinit(io);
    }
};

fn readOneOfTwo(p: Person) !void {
    var two: Two = try .open(p);
    defer two.deinit(p.io);
    try readMuch(two.slow, p.io);
    try testing.expect(try two.of_slow.next(p.io, p.arena) == null);
    try testing.expect(try finished(&two.of_slow) == .end_turn);
}

fn oneOfTwo(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .held = .literal("4KiB") } }, .from = 1024 }, workInTwo, readOneOfTwo);
}

test "a session nobody reads does not stop another, and loses nothing" {
    try scripted.simulated(oneOfTwo);
}

fn fallBehind(p: Person) !void {
    var two: Two = try .open(p);
    defer two.deinit(p.io);
    try expect.failure(error.Behind, two.slow.next(p.io, p.arena));
    try expect.failure(error.Closed, two.slow.ask(p.io, "more"));
    try testing.expect(p.client.ended(p.io) == null);
}

fn fallingBehind(io: Io) !void {
    try scripted.play(io, .{
        .client = .{ .info = desk, .limits = .{ .held = .literal("4KiB"), .most = .literal("16KiB") } },
        .from = 1024,
    }, workInTwo, fallBehind);
}

test "a session further behind than is held is given up by name, and the other goes on" {
    try scripted.simulated(fallingBehind);
}

fn startMany(a: *Agent) !void {
    try a.greet("{\"sessionCapabilities\":{\"resume\":{}}}");
    try a.openAs("s1");
    try a.openAs("s2");
    const prompt = try a.expect("session/prompt");
    // One that is open here is its own, whoever says to have started it.
    for ([_][]const u8{ "s2", "c1", "c2", "c3" }) |id| try a.update("s1", try a.print("{{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"{s}\"}}", .{id}));
    try a.speak("s2", "mine");
    for ([_][]const u8{ "c1", "c2", "c3" }) |id| try a.speak(id, id);
    try a.answer(try a.expect("session/resume"), "{}");
    try a.speak("c3", "alone");
    try a.stop(prompt, "end_turn");
    try a.listen();
}

fn hearMany(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    const other = try p.open();
    defer other.deinit(io);
    var turn = try session.ask(io, "work");
    for (0..4) |_| try testing.expect((try turn.next(io, a)).?.what.update == .subagent);
    try testing.expectEqualStrings("mine", try textOf(try other.next(io, a)));
    // The first of more than are followed is forgotten.
    for ([_][]const u8{ "c2", "c3" }) |id| {
        const event = try turn.next(io, a);
        try testing.expectEqualStrings(id, event.?.session);
        try testing.expectEqualStrings(id, try textOf(event));
    }
    const child = try p.client.reopen(io, "c3", .{ .cwd = "/work" }, .untold, .{});
    defer child.deinit(io);
    try testing.expect((try child.next(io, a)).?.what == .opened);
    try testing.expectEqualStrings("alone", try textOf(try child.next(io, a)));
    try testing.expect(try turn.next(io, a) == null);
}

fn startingMany(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .children = 2 } } }, startMany, hearMany);
}

test "a session open here hears its own, and one follows so many of those it started" {
    try scripted.simulated(startingMany);
}

const long_title: [3000]u8 = @splat('t');

fn askTooMuch(a: *Agent) !void {
    try a.greet("{\"sessionCapabilities\":{\"close\":{}}}");
    try a.openAs("s1");
    const prompt = try a.expect("session/prompt");
    for ([_][]const u8{ "p", "q", "r" }) |id| try a.ask(id, "session/request_permission", try a.print(
        \\{{"sessionId":"s1","toolCall":{{"toolCallId":"t1","title":"{s}"}},"options":[{{"optionId":"yes","name":"Yes","kind":"allow_once"}}]}}
    , .{&long_title}));
    try a.expectAnswer("r", "-32603");
    try a.speak("s1", "refused");
    try a.expectAnswer("p", allowed);
    try a.expectAnswer("q", allowed);
    try a.stop(prompt, "end_turn");
    // It forgot the session by itself.
    try a.refuse(try a.expect("session/close"), -32002, "no such session");
    try a.listen();
}

fn answerSome(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var turn = try session.ask(io, "work");
    const first = (try turn.next(io, a)).?.what.permission;
    const second = (try turn.next(io, a)).?.what.permission;
    try testing.expectEqualStrings("refused", try textOf(try turn.next(io, a)));
    try session.decide(io, first.ask, .{ .option = "yes" });
    try session.decide(io, second.ask, .{ .option = "yes" });
    try testing.expect(try turn.next(io, a) == null);
    try session.close(io, .{});
    try testing.expect(try session.next(io, a) == null);
}

fn askingTooMuch(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .held = .literal("4KiB") } } }, askTooMuch, answerSome);
}

test "what waits for a person is bounded in bytes, and a session the agent has no more is closed" {
    try scripted.simulated(askingTooMuch);
}

fn talkWhileSigningIn(a: *Agent) !void {
    try a.answer(try a.expect("initialize"),
        \\{"protocolVersion":1,"authMethods":[{"id":"web","name":"Browser"}]}
    );
    try a.openAs("s1");
    const signing = try a.expect("authenticate");
    try say(a, "s1");
    try a.tell("vendor/said", "{}");
    try a.answer(signing, "{}");
    try a.listen();
}

fn signInSlowly(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    var signing = try io.concurrent(Client.signIn, .{ p.client, io, "web", .{} });
    defer if (signing.cancel(io)) |_| {} else |_| {};
    try io.sleep(.fromSeconds(3600), .awake);
    try testing.expect(Hearing.of(p).said.get() == null);
    try readMuch(session, io);
    try signing.await(io);
}

fn signingInSlowly(io: Io) !void {
    var hearing: Hearing = .{};
    try scripted.play(io, .{
        .client = .{ .info = desk, .handlers = &hearing.handlers, .limits = .{ .held = .literal("4KiB") } },
        .from = 1024,
    }, talkWhileSigningIn, signInSlowly);
}

test "an agent is held back while a person signs in, however long that takes" {
    try scripted.simulated(signingInSlowly);
}

fn changeSettings(a: *Agent) !void {
    try a.greet("{\"sessionCapabilities\":{\"title\":{},\"close\":{}}}");
    try a.answer(try a.expect("session/new"),
        \\{"sessionId":"s1","configOptions":[{"type":"select","id":"model","name":"Model","currentValue":"a","options":[{"value":"a","name":"A"},{"value":"b","name":"B"}]}]}
    );
    try a.update("s1", "{\"sessionUpdate\":\"available_commands_update\",\"availableCommands\":[{\"name\":\"plan\",\"description\":\"Plans\"}]}");
    try a.update("s1", "{\"sessionUpdate\":\"usage_update\",\"used\":10,\"size\":100}");
    const setting = try a.expect("session/set_config_option");
    try setting.has("\"configId\":\"model\"");
    try setting.has("\"value\":\"b\"");
    try a.answer(setting,
        \\{"configOptions":[{"type":"select","id":"model","name":"Model","currentValue":"b","options":[{"value":"a","name":"A"},{"value":"b","name":"B"}]}]}
    );
    const naming = try a.expect("session/set_title");
    try naming.has("\"title\":\"Build\"");
    try a.answer(naming, "{\"title\":\"Build\"}");
    try a.answer(try a.expect("session/close"), "{}");
    try a.answer(try a.expect("session/new"), try a.print("{{\"sessionId\":\"s2\",{s}", .{mode_answer[1..]}));
    const mode = try a.expect("session/set_mode");
    try mode.has("\"modeId\":\"do\"");
    try a.answer(mode, "{}");
    try a.listen();
}

fn set(p: Person) !void {
    const io = p.io;
    const a = p.arena;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    try testing.expectEqualStrings("a", (try session.settings(io, a)).settings[0].value.choice.current);
    const commands = (try session.next(io, a)).?.what.settings;
    try testing.expectEqualStrings("plan", commands.commands[0].name);
    try expect.equal(@as(usize, 1), commands.settings.len);
    try testing.expect((try session.next(io, a)).?.what.update == .usage);
    try expect.equal(@as(u64, 10), (try session.usage(io, a)).?.used.set);
    try expect.failure(error.NotOffered, session.set(io, "colour", .{ .choice = "b" }, .{}));
    try expect.failure(error.Misconfigured, session.set(io, "model", .{ .toggle = true }, .{}));
    try session.set(io, "model", .{ .choice = "b" }, .{});
    try testing.expectEqualStrings("b", (try session.next(io, a)).?.what.settings.settings[0].value.choice.current);
    try session.rename(io, "Build", .{});
    try session.close(io, .{});
    try testing.expect(try session.next(io, a) == null);
    try expect.failure(error.Closed, session.ask(io, "more"));
    // One with modes alone has them as a setting.
    const moded = try p.open();
    defer moded.deinit(io);
    try moded.set(io, "mode", .{ .choice = "do" }, .{});
    try testing.expectEqualStrings("do", (try moded.next(io, a)).?.what.settings.settings[0].value.choice.current);
}

fn changingSettings(io: Io) !void {
    try scripted.play(io, .{}, changeSettings, set);
}

test "a session's settings are what the agent last agreed to, by option or by mode" {
    try scripted.simulated(changingSettings);
}

fn sayTooMuch(a: *Agent) !void {
    try a.greet("{}");
    try a.openAs("s1");
    const long: [8192]u8 = @splat('a');
    try a.speak("s1", "first");
    try a.speak("s1", &long);
    try a.speak("s1", "short");
    const first = try a.expect("session/prompt");
    try a.answer(first, try a.print("{{\"stopReason\":\"end_turn\",\"_meta\":{{\"x\":\"{s}\"}}}}", .{&long}));
    // An answer that gives no reason, and an error for a canceled turn.
    try a.answer(try a.expect("session/prompt"), "{}");
    try a.refuse(try a.expect("session/prompt"), -32800, "canceled");
    try a.refuse(try a.expect("session/prompt"), -32603, "overloaded");
    // What some write beside a result, which makes an answer none.
    const last = try a.expect("session/prompt");
    try a.say(try a.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{\"stopReason\":\"end_turn\"}},\"error\":null}}", .{last.id.?.integer}));
    const asked = try a.expect("vendor/do");
    try a.say(try a.print("{{\"id\":{d},\"result\":{{}}}}", .{asked.id.?.integer}));
    try a.listen();
}

fn endOf(p: Person, session: *Session) !Session.Settled.How {
    var turn = try session.ask(p.io, "work");
    try testing.expect(try turn.next(p.io, p.arena) == null);
    return turn.end.?.what.settled.how;
}

fn hearWhatIsHeard(p: Person) !void {
    const io = p.io;
    try p.client.connect(io, .{});
    const session = try p.open();
    defer session.deinit(io);
    // With no memory for it, an event stays to be read again.
    var none: testing.FailingAllocator = .init(p.arena, .{ .fail_index = 0, .resize_fail_index = 0 });
    // All of it is there before any is read.
    try io.sleep(.fromSeconds(1), .awake);
    try testing.expectEqualStrings("first", try textOf(try session.next(io, p.arena)));
    try testing.expect((try session.next(io, p.arena)).?.what == .missed);
    try expect.failure(error.OutOfMemory, session.next(io, none.allocator()));
    try testing.expectEqualStrings("short", try textOf(try session.next(io, p.arena)));
    try testing.expect(try endOf(p, session) == .unheard);
    try testing.expect((try endOf(p, session)).finished == .unsaid);
    try testing.expect((try endOf(p, session)).finished == .cancelled);
    try testing.expectEqualStrings("overloaded", (try endOf(p, session)).refused.message);
    try testing.expect(try endOf(p, session) == .unheard);
    try expect.failure(error.Protocol, p.client.request(io, p.arena, "vendor/do", .{}, .{}));
}

fn namingEnds(io: Io) !void {
    try scripted.play(io, .{ .client = .{ .info = desk, .limits = .{ .message = .literal("4KiB") } } }, sayTooMuch, hearWhatIsHeard);
}

test "what could not be kept is told in its place, and each end of a turn by its name" {
    try scripted.simulated(namingEnds);
}
