//! One conversation with a coding agent: prompts sent, what the agent says of
//! them read in its order, its permission requests answered, its settings
//! changed.
//!
//! What the agent says waits in a queue until the program takes it (`next`): an
//! answer, a permission request and an update keep the order they were sent in.
//! A program that reads slowly holds the agent back, and loses nothing, unless
//! another session has to be read meanwhile and it falls `Limits.most` behind
//! (`error.Behind`).
//!
//! `next` is for one task at a time; everything else may be called from any
//! task, while another waits in `next`. The program frees the session with
//! `deinit`, before its client.
const Session = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Peer = @import("../Peer.zig");
const mcp = @import("../types.zig");
const Queue = @import("Queue.zig");
const Link = @import("Link.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Item = Queue.Item;
const Raw = types.Raw;
const Call = Link.Call;
const CallError = Link.CallError;

pub const AskId = @import("Queue.zig").AskId;
pub const Ticket = @import("Queue.zig").Ticket;
pub const End = @import("Queue.zig").End;
pub const DecideError = @import("Link.zig").DecideError;

/// The agent's name for the session, by which `Client.reopen` finds it again;
/// as long as the session.
id: []const u8 = "",
/// Whether the agent tells what was said before (`Past.told`), ahead of
/// `Event.What.opened`.
is_past_told: bool = false,
/// Private: what it shares with its client.
link: *Link,
/// Private: what came and was not read.
inbox: Link.Inbox = .{},
/// Private: the prompts sent, each a `Prompted`, under the link's lock.
prompts: std.DoublyLinkedList = .{},
/// Private: what asks to open it again.
reopening: Reopening = .{},

/// Where a session works, and with what.
pub const Place = struct {
    /// Absolute.
    cwd: []const u8,
    /// More directories to work in, each absolute, where the agent takes them
    /// (`Can.directories`).
    additional_directories: []const []const u8 = &.{},
    mcp_servers: []const types.McpServer = &.{},
    /// Where the agent takes one (`Can.system_prompt`).
    system_prompt: ?types.SystemPrompt = null,
    /// What to set before the first prompt, where the agent takes it
    /// (`Can.settings`).
    settings: []const types.Chosen = &.{},
    meta: ?Raw = null,
};

/// What of a session's past is wanted when it is opened again.
pub const Past = enum { told, untold };

/// One thing in a session, on the arena given to `next`.
pub const Event = struct {
    /// This session's id, or that of one it started, whose events come here.
    session: []const u8,
    /// What the agent sent, whole: an update's or a request's params, or a
    /// prompt's answer. Null for what parley says itself.
    raw: ?Raw = null,
    /// The members that did not read and were passed over; `raw` has them.
    skipped: []const []const u8 = &.{},
    what: What,

    pub const What = union(enum) {
        /// The session is open again: what came before was said before, and it
        /// takes prompts now.
        opened,
        /// It was not opened again. Nothing more comes, and it is freed.
        unopened: Unopened,
        update: types.Update,
        /// All it is set to, and the commands it takes, as they are by now. Of
        /// a session it started, what was said alone.
        settings: types.Settings,
        /// A prompt is over.
        settled: Settled,
        /// The agent waits for `Session.decide`.
        permission: Permission,
        /// The agent took back the permission request, or it went with its
        /// turn, a cancel or the conversation: `decide` is `Gone`. The
        /// session's own come before the prompt they went with is settled.
        withdrawn: AskId,
        /// The agent said nothing here for `Client.Options.silence`, with a
        /// prompt to answer or the session to open and nothing to wait for:
        /// told once, until something moves here. Nothing is ended by it: go
        /// on waiting, `cancel`, or end the agent.
        silent,
        /// It did not read as what it says it is. A permission request that
        /// did not is refused.
        unread,
        /// Something was said right before this that could not be kept: longer
        /// than is read, or there was no memory for it. It may have been
        /// another session's.
        missed,
    };
};

/// Why a session was not opened again.
pub const Unopened = union(enum) {
    /// The agent wants to be signed in to first (`Client.agent`'s `sign_ins`).
    sign_in_needed: types.Failure,
    /// It has no such session.
    not_found: types.Failure,
    /// It answered with another error.
    refused: types.Failure,
    /// Its answer was longer than is read or no answer at all, or there was no
    /// memory for it. The agent may hold the session open.
    unheard,
    /// The conversation ended first.
    unanswered: End,
};

/// The end of a prompt. The last under way in a session takes with it what the
/// session still asked permission for, which is answered as canceled.
pub const Settled = struct {
    ticket: Ticket,
    how: How,

    pub const How = union(enum) {
        /// The turn is over; `cancelled` where the program canceled it.
        finished: types.Stop,
        /// The agent wants to be signed in to first (`Client.agent`'s
        /// `sign_ins`).
        sign_in_needed: types.Failure,
        /// The agent answered with an error. One that was canceled may be.
        refused: types.Failure,
        /// Its answer came, or may have, and was longer than is read or no
        /// answer at all, or there was no memory for it. Where it may not
        /// have, the agent may be at work yet: `cancel` before the next
        /// prompt.
        unheard,
        /// The conversation ended first.
        unanswered: End,
    };
};

/// What the agent wants a person's word for.
pub const Permission = struct {
    ask: AskId,
    /// The agent's words, for `acp.show`; null where it gave none.
    title: ?[]const u8,
    description: ?[]const u8 = null,
    subject: Subject,
    /// What may be chosen, by `Option.id`. `Option.kind` says what each means.
    options: []const types.Option,
    meta: ?Raw = null,

    pub const Subject = union(enum) {
        tool: types.Tool,
        command: types.Execution,
        /// A kind this package does not know, whole.
        other: Raw,
        unsaid,
    };
};

/// A person's word on a permission request.
pub const Decision = struct {
    /// The id of one of the options offered; null for none of them: the
    /// request is answered as canceled.
    option: ?[]const u8,
    meta: ?Raw = null,
};

pub const Prompt = struct {
    meta: ?Raw = null,
    call: Call = .{},
};

pub const NextError = error{
    /// The program was too far behind, and what was held is gone. `cancel` it
    /// where its work is not to go on unread, free it, and open it again with
    /// its past, which comes no faster than it is read.
    Behind,
    Canceled,
    OutOfMemory,
};

// Opening.

/// A new session (`Client.open`).
pub fn open(l: *Link, io: Io, place: Place, how: Call) CallError!*Session {
    try check(l, place, how);
    var arena: std.heap.ArenaAllocator = .init(l.gpa);
    defer arena.deinit();
    const wire: Wire = try .of(arena.allocator(), place);
    const s = try create(l);
    errdefer s.deinit(io);
    // The agent may speak of the session before it gives its id.
    l.beginOpening(io);
    defer l.endOpening(io);
    const id = try l.seek(io, "");
    var opening: Opening = .{ .session = s, .id = id };
    const limit: Call = .{ .timeout = how.timeout orelse l.options.opening, .diagnostics = how.diagnostics };
    if (l.ask(io, arena.allocator(), v1.agent.new.name, v1.New{
        .cwd = place.cwd,
        .additional_directories = wire.directories,
        .mcp_servers = wire.servers,
        .system_prompt = place.system_prompt,
        .config_options = wire.settings,
        .meta = place.meta,
    }, limit, .{ .heard = &opening.heard, .id = id })) |_| {} else |err| {
        l.giveUp(io, id, err);
        if (!opening.is_open) return err;
        // It opened just as it was given up.
        if (err == error.Canceled) io.recancel();
    }
    if (opening.fault) |err| return Link.wrong(how, err, "the agent opened no session, or one that is open here already");
    s.id = s.inbox.id;
    return s;
}

/// The session `id` again (`Client.reopen`).
pub fn reopen(l: *Link, io: Io, id: []const u8, place: Place, past: Past, how: Call) CallError!*Session {
    if (!l.can.history and !l.can.reopen) return Link.wrong(how, error.NotOffered, "the agent opens no session again: it offers neither session/load nor session/resume");
    try check(l, place, how);
    var arena: std.heap.ArenaAllocator = .init(l.gpa);
    defer arena.deinit();
    const wire: Wire = try .of(arena.allocator(), place);
    const s = try create(l);
    errdefer s.deinit(io);
    const loads = switch (past) {
        .told => l.can.history,
        .untold => !l.can.reopen,
    };
    s.is_past_told = loads and past == .told;
    s.inbox.is_quiet = loads and past == .untold;
    s.inbox.is_opening = true;
    // It is waited for as a prompt is: read on for whoever waits in `next`,
    // and the agent held back by whoever does not.
    s.inbox.in_flight = 1;
    l.enlist(io, &s.inbox, id) catch |err| return switch (err) {
        error.Taken => Link.wrong(how, error.Misconfigured, "the session is open here already"),
        error.Closed => error.Closed,
        error.OutOfMemory => error.OutOfMemory,
    };
    s.id = s.inbox.id;
    const r = &s.reopening;
    r.item = try Item.create(l.gpa, id, "", .opened);
    const request = try l.seek(io, id);
    r.ask.id = request;
    l.beginCall(io);
    defer l.endCall(io);
    const sent = if (loads) l.peer.beginWithin(io, &r.ask, v1.agent.load.name, v1.Load{
        .session_id = id,
        .cwd = place.cwd,
        .additional_directories = wire.directories,
        .mcp_servers = wire.servers,
        .system_prompt = place.system_prompt,
        .config_options = wire.settings,
        .meta = place.meta,
    }, l.timeoutOf(how)) else l.peer.beginWithin(io, &r.ask, v1.agent.reopen.name, v1.Reopen{
        .session_id = id,
        .cwd = place.cwd,
        .additional_directories = wire.directories,
        .mcp_servers = wire.servers,
        .system_prompt = place.system_prompt,
        .config_options = wire.settings,
        .meta = place.meta,
    }, l.timeoutOf(how));
    sent catch |err| {
        if (r.item != null) {
            const why = Link.callError(err, how);
            l.giveUp(io, request, why);
            return why;
        }
        // It was answered as it went out, which `next` tells.
        if (err == error.Canceled) io.recancel();
    };
    return s;
}

fn create(l: *Link) Allocator.Error!*Session {
    const s = try l.gpa.create(Session);
    s.* = .{ .link = l };
    return s;
}

/// Forgets the session here, which the agent is not told: `cancel` or `close`
/// it first where its work is not to go on. Permission requests that wait are
/// answered as canceled. One not open again yet is closed once it is, where the
/// agent can (`Can.close`), and goes on telling its past until then. Nobody is in `next`, and no call of the session's is
/// under way.
pub fn deinit(s: *Session, io: Io) void {
    const l = s.link;
    while (s.prompts.popFirst()) |node| {
        const p = Prompted.of(node);
        // One answered gave its item to the queue.
        if (l.peer.asks.remove(io, &p.ask)) p.item.destroy(l.gpa);
        p.destroy(l.gpa);
    }
    const r = &s.reopening;
    // Whoever answers it is done with it once this returns.
    _ = l.peer.asks.remove(io, &r.ask);
    if (r.item) |item| {
        item.destroy(l.gpa);
        if (r.ask.id) |request| l.giveUp(io, request, error.Canceled);
    }
    l.dismiss(io, &s.inbox);
    l.gpa.destroy(s);
}

/// Whether the agent takes a session in `place`.
fn check(l: *const Link, place: Place, how: Call) CallError!void {
    const can = l.can;
    if (!std.Io.Dir.path.isAbsolute(place.cwd)) return Link.wrong(how, error.Misconfigured, "the working directory is not absolute");
    for (place.additional_directories) |directory| {
        if (!can.directories) return Link.wrong(how, error.NotOffered, "the agent takes no more than one directory");
        if (!std.Io.Dir.path.isAbsolute(directory)) return Link.wrong(how, error.Misconfigured, "an additional directory is not absolute");
    }
    for (place.mcp_servers) |server| {
        const is_taken = switch (server) {
            .stdio => true,
            .http => can.mcp_http,
            .sse => can.mcp_sse,
        };
        if (!is_taken) return Link.wrong(how, error.NotOffered, "the agent does not reach MCP servers that way");
    }
    if (place.system_prompt) |prompted| {
        const is_taken = switch (prompted.mode) {
            .append => can.system_prompt,
            .override => can.override,
        };
        if (!is_taken) return Link.wrong(how, error.NotOffered, "the agent takes no such system prompt");
    }
    if (place.settings.len != 0 and !can.settings) return Link.wrong(how, error.NotOffered, "the agent takes no settings as it opens a session: `set` them once it is open");
}

/// What the three ways to open a session send alike, as version 1 has it.
const Wire = struct {
    directories: ?[]const []const u8,
    servers: []const v1.McpServer,
    settings: ?[]const v1.Chosen,

    fn of(arena: Allocator, place: Place) Allocator.Error!Wire {
        const servers = try arena.alloc(v1.McpServer, place.mcp_servers.len);
        for (servers, place.mcp_servers) |*to, server| to.* = .of(server);
        const chosen = try arena.alloc(v1.Chosen, place.settings.len);
        for (chosen, place.settings) |*to, setting| to.* = .of(setting);
        return .{
            .directories = if (place.additional_directories.len != 0) place.additional_directories else null,
            .servers = servers,
            .settings = if (chosen.len != 0) chosen else null,
        };
    }
};

/// The answer to a new session, taken where it is read: what comes after it
/// finds the session.
const Opening = struct {
    heard: Peer.Heard = .{ .heardFn = came },
    session: *Session,
    /// The request's.
    id: strand.jsonrpc.Id,
    is_open: bool = false,
    fault: ?CallError = null,

    fn came(h: *Peer.Heard, io: Io, given: Peer.Answer) void {
        const o: *Opening = @alignCast(@fieldParentPtr("heard", h));
        {
            const l = o.session.link;
            var guard = l.state.acquireUncancelable(io);
            defer guard.deinit(io);
            l.settled(guard.value(), o.id);
        }
        switch (given) {
            .result => |result| {
                o.take(io, result) catch |err| {
                    o.fault = err;
                    return;
                };
                o.is_open = true;
            },
            // The call says it.
            .failure, .too_long, .malformed, .out_of_memory, .closed => {},
        }
    }

    fn take(o: *Opening, io: Io, result: []const u8) CallError!void {
        const s = o.session;
        const l = s.link;
        var arena: std.heap.ArenaAllocator = .init(l.gpa);
        defer arena.deinit();
        const named = try l.readAnswer(Link.Named, arena.allocator(), result, .{});
        l.enlist(io, &s.inbox, named.session_id) catch |err| return switch (err) {
            error.Taken => error.Protocol,
            error.Closed => error.Closed,
            error.OutOfMemory => error.OutOfMemory,
        };
        return s.keepOpened(io, result);
    }
};

/// The request that opens a session again, until it is answered.
pub const Reopening = struct {
    /// Its id is null until it is sent.
    ask: Peer.Ask = .{ .answeredFn = answered },
    /// Where its answer is told: the queue's once it is.
    item: ?*Item = null,

    /// On the task that reads, under the asks' lock.
    fn answered(a: *Peer.Ask, io: Io, given: Peer.Answer) void {
        const r: *Reopening = @alignCast(@fieldParentPtr("ask", a));
        const s: *Session = @alignCast(@fieldParentPtr("reopening", r));
        const l = s.link;
        const item = r.item orelse aegis.assert.never("an opening is answered once");
        r.item = null;
        item.what = s.openedAs(io, item, given) catch |err| switch (err) {
            error.OutOfMemory => .{ .unopened = .unheard },
        };
        var asks: std.DoublyLinkedList = .{};
        {
            var guard = l.state.acquireUncancelable(io);
            defer guard.deinit(io);
            const state = guard.value();
            l.settled(state, a.id orelse aegis.assert.never("a request sent has its id"));
            s.inbox.in_flight -= 1;
            s.inbox.is_quiet = false;
            if (item.what == .unopened) {
                if (given == .closed) item.what.unopened = .{ .unanswered = state.ended orelse .gone };
                l.withdraw(state, io, .{ .in = &s.inbox }, &asks);
                s.inbox.is_closed = true;
            }
            l.give(state, io, &s.inbox, item);
        }
        l.answerAll(io, &asks);
    }
};

/// What came of an opening, its bytes into `item`.
fn openedAs(s: *Session, io: Io, item: *Item, given: Peer.Answer) Allocator.Error!Queue.What {
    switch (given) {
        .result => |result| {
            try s.keepOpened(io, result);
            item.raw = try s.link.gpa.dupe(u8, result);
            return .opened;
        },
        .failure => |failure| {
            try item.fail(s.link.gpa, failure);
            return .{ .unopened = .{ .refused = failure.code } };
        },
        .too_long, .malformed, .out_of_memory, .closed => return .{ .unopened = .unheard },
    }
}

/// Keeps the answer to an opening, which has the last word on each thing it
/// says: an update that came before it, of its past above all, no more counts.
fn keepOpened(s: *Session, io: Io, result: []const u8) Allocator.Error!void {
    const gpa = s.link.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const said = try s.readKept(v1.Reopened, arena.allocator(), result) orelse v1.Reopened{};
    var guard = s.link.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const kept = &s.inbox.kept;
    try Link.Kept.put(gpa, &kept.opened, result, .answer);
    if (said.config_options != null) Link.Kept.drop(gpa, &kept.options);
    if (said.modes != null) Link.Kept.drop(gpa, &kept.mode);
}

/// What the agent answered when the session was opened, on `arena`: members of
/// its own, and `_meta`.
pub fn answer(s: *Session, io: Io, arena: Allocator) Allocator.Error!Raw {
    var guard = s.link.state.acquireUncancelable(io);
    defer guard.deinit(io);
    return .{ .bytes = try arena.dupe(u8, s.inbox.kept.opened.bytes) };
}

// Reading.

/// The next thing the agent said, on `arena`, in the order it said it. Null:
/// the session is closed or the conversation over (`Client.ended`), and all was
/// read. `OutOfMemory` loses nothing: it is there to be read again.
pub fn next(s: *Session, io: Io, arena: Allocator) NextError!?Event {
    while (true) {
        const taken = switch (try s.link.next(io, &s.inbox, arena) orelse return null) {
            .missed => return .{ .session = s.id, .what = .missed },
            .item => |item| item,
        };
        var skipped: types.Skipped = .{};
        const what = try s.whatOf(io, arena, taken, &skipped);
        // Withdrawn while it was read, or given up with the session.
        if (!s.link.consume(io, &s.inbox, taken.number)) continue;
        if (what == .unread and taken.what == .permission) s.link.refuse(io, taken.what.permission);
        return .{
            .session = taken.session,
            .raw = if (taken.raw.len != 0) .{ .bytes = taken.raw } else null,
            .skipped = skipped.names(),
            .what = what,
        };
    }
}

fn whatOf(s: *Session, io: Io, arena: Allocator, taken: Link.Next.Taken, skipped: *types.Skipped) Allocator.Error!Event.What {
    return switch (taken.what) {
        .opened => .opened,
        .unopened => |why| .{ .unopened = switch (why) {
            .refused => |code| unopenedAs(code, taken),
            .unheard => .unheard,
            .unanswered => |end| .{ .unanswered = end },
        } },
        .settings => .{ .settings = (try s.known(io, arena)).all },
        .withdrawn => |id| .{ .withdrawn = id },
        .silent => .silent,
        .update => s.updateOf(io, arena, taken, skipped) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => .unread,
        },
        .permission => |id| s.permissionOf(arena, taken, id, skipped) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => .unread,
        },
        .settled => |settled| .{ .settled = .{ .ticket = settled.ticket, .how = switch (settled.how) {
            .finished => .{ .finished = try s.stopOf(arena, taken.raw, skipped) },
            .refused => |code| refusedAs(code, taken),
            .unheard => .unheard,
            .unanswered => |end| .{ .unanswered = end },
        } } },
    };
}

fn updateOf(s: *Session, io: Io, arena: Allocator, taken: Link.Next.Taken, skipped: *types.Skipped) v1.ReadError!Event.What {
    const limits = s.link.readLimits();
    const params = try v1.read(v1.Updated, arena, taken.raw, limits, skipped);
    const is_own = std.mem.eql(u8, taken.session, s.id);
    return switch (try params.update.plain(arena, limits, skipped)) {
        .update => |update| .{ .update = update },
        .settings => |now| .{ .settings = if (is_own) (try s.known(io, arena)).all else .{ .settings = now.settings } },
        .commands => |now| .{ .settings = if (is_own) (try s.known(io, arena)).all else .{ .commands = now.available_commands } },
        .mode => if (is_own) .{ .settings = (try s.known(io, arena)).all } else .{ .update = .{ .other = "current_mode_update" } },
    };
}

fn permissionOf(s: *const Session, arena: Allocator, taken: Link.Next.Taken, id: AskId, skipped: *types.Skipped) v1.ReadError!Event.What {
    const asked = try v1.read(v1.AskPermission, arena, taken.raw, s.link.readLimits(), skipped);
    return .{ .permission = .{
        .ask = id,
        .title = asked.tool_call.title,
        .subject = .{ .tool = try asked.tool_call.plain(arena) },
        .options = asked.options,
        .meta = asked.meta,
    } };
}

/// Why the turn ended; `unsaid` for an answer that gives no reason.
fn stopOf(s: *const Session, arena: Allocator, raw: []const u8, skipped: *types.Skipped) Allocator.Error!types.Stop {
    const stopped = v1.read(v1.Stopped, arena, raw, s.link.readLimits(), skipped) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return .unsaid,
    };
    return stopped.stop_reason.plain();
}

fn failureOf(code: strand.jsonrpc.Code, taken: Link.Next.Taken) types.Failure {
    return .{
        .code = code,
        .message = taken.text,
        .data = if (taken.raw.len != 0) .{ .bytes = taken.raw } else null,
    };
}

fn unopenedAs(code: strand.jsonrpc.Code, taken: Link.Next.Taken) Unopened {
    const failure = failureOf(code, taken);
    return switch (@backingInt(code)) {
        -32000 => .{ .sign_in_needed = failure },
        -32002 => .{ .not_found = failure },
        else => .{ .refused = failure },
    };
}

fn refusedAs(code: strand.jsonrpc.Code, taken: Link.Next.Taken) Settled.How {
    const failure = failureOf(code, taken);
    return switch (@backingInt(code)) {
        // A request canceled, which some agents answer a canceled turn with.
        -32800 => .{ .finished = .cancelled },
        -32000 => .{ .sign_in_needed = failure },
        else => .{ .refused = failure },
    };
}

// Prompting.

const unopened_yet = "the session is not open yet: read it until Event.What.opened";

/// A prompt sent, until its answer is read or the session freed.
const Prompted = struct {
    /// Its notice is `session/cancel`, which every agent has.
    ask: Peer.Ask,
    session: *Session,
    ticket: Ticket,
    /// Where its end is told: the queue's once it is answered.
    item: *Item,
    is_sending: bool = true,
    is_answered: bool = false,
    is_canceled: bool = false,
    node: std.DoublyLinkedList.Node = .{},

    fn of(node: *std.DoublyLinkedList.Node) *Prompted {
        return @alignCast(@fieldParentPtr("node", node));
    }

    /// Its item is the queue's by now, or freed.
    fn destroy(p: *Prompted, gpa: Allocator) void {
        gpa.free(p.ask.notice orelse "");
        gpa.destroy(p);
    }

    /// The agent has all of it. One canceled before that is canceled again:
    /// what told of it may have gone out first, and said nothing to the agent.
    fn sent(a: *Peer.Ask, io: Io) ?[]const u8 {
        const p: *Prompted = @alignCast(@fieldParentPtr("ask", a));
        var guard = p.session.link.state.acquireUncancelable(io);
        defer guard.deinit(io);
        return if (p.is_canceled and !p.is_answered) a.notice else null;
    }

    /// On the task that reads, under the asks' lock.
    fn answered(a: *Peer.Ask, io: Io, given: Peer.Answer) void {
        const p: *Prompted = @alignCast(@fieldParentPtr("ask", a));
        const l = p.session.link;
        const inbox = &p.session.inbox;
        const how: ?Queue.What.How = p.howOf(given) catch |err| switch (err) {
            error.OutOfMemory => .unheard,
        };
        var asks: std.DoublyLinkedList = .{};
        {
            var guard = l.state.acquireUncancelable(io);
            defer guard.deinit(io);
            const state = guard.value();
            p.item.what = .{ .settled = .{
                .ticket = p.ticket,
                .how = how orelse .{ .unanswered = state.ended orelse .gone },
            } };
            p.is_answered = true;
            inbox.in_flight -= 1;
            if (p.is_canceled) inbox.canceling -= 1;
            // An agent that failed at its work may leave open what it asked.
            if (inbox.in_flight == 0) l.withdraw(state, io, .{ .of = inbox.id }, &asks);
            l.give(state, io, inbox, p.item);
        }
        l.answerAll(io, &asks);
    }

    /// The answer's bytes into the item; null where the conversation ended.
    fn howOf(p: *Prompted, given: Peer.Answer) Allocator.Error!?Queue.What.How {
        const gpa = p.session.link.gpa;
        switch (given) {
            .result => |result| {
                p.item.raw = try gpa.dupe(u8, result);
                return .finished;
            },
            .failure => |failure| {
                try p.item.fail(gpa, failure);
                return .{ .refused = failure.code };
            },
            .too_long, .malformed, .out_of_memory => return .unheard,
            .closed => return null,
        }
    }
};

/// Sends a prompt, and returns once the agent took it: what comes of it is read
/// with `next`, and its end with this ticket. Several may be under way, where
/// the agent has a way with them. `NotOffered`: the agent does not take what is
/// in it. `Misconfigured`: the session is not open again yet. `TimedOut`,
/// `Canceled`: the agent may have had part of it. The rest
/// goes out before the next message then, and `session/cancel` right behind it.
pub fn prompt(s: *Session, io: Io, content: []const types.Content, options: Prompt) CallError!Ticket {
    const l = s.link;
    const how = options.call;
    for (content) |block| if (!takes(l.can, block)) return Link.wrong(how, error.NotOffered, "the agent does not take such content in a prompt");
    s.reap(io);
    const p = try s.begin(io, how);
    const ticket = p.ticket;
    l.beginCall(io);
    defer l.endCall(io);
    l.peer.beginWithin(io, &p.ask, v1.agent.prompt.name, v1.Prompt{
        .session_id = s.id,
        .prompt = content,
        .meta = options.meta,
    }, l.timeoutOf(how)) catch |err| {
        if (!s.takeBack(io, p)) return Link.callError(err, how);
        // The conversation ended as it went out, which its end tells.
        if (err == error.Canceled) io.recancel();
        return ticket;
    };
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    p.is_sending = false;
    return ticket;
}

fn takes(can: Link.Can, block: types.Content) bool {
    return switch (block) {
        .text, .resource_link, .other => true,
        .image => can.images,
        .audio => can.audio,
        .resource => can.embedded,
    };
}

/// A prompt under way, before it is sent: its answer may come at once.
fn begin(s: *Session, io: Io, how: Call) CallError!*Prompted {
    const l = s.link;
    const p = try l.gpa.create(Prompted);
    errdefer l.gpa.destroy(p);
    const notice = l.peer.notification(l.gpa, v1.agent.cancel.name, v1.InSession{ .session_id = s.id }) catch |err| return Link.callError(err, how);
    errdefer l.gpa.free(notice);
    const item = try Item.create(l.gpa, s.id, "", .settings);
    errdefer item.destroy(l.gpa);
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const state = guard.value();
    if (state.ended != null) return error.Closed;
    if (s.inbox.is_behind) return Link.wrong(how, error.Closed, "the session was read too slowly and given up: open it again");
    if (s.inbox.is_closed) return Link.wrong(how, error.Closed, "the session is closed");
    if (s.inbox.is_opening) return Link.wrong(how, error.Misconfigured, unopened_yet);
    p.* = .{
        .ask = .{ .answeredFn = Prompted.answered, .sentFn = Prompted.sent, .notice = notice },
        .session = s,
        .ticket = @fromBackingInt(state.number()),
        .item = item,
    };
    s.prompts.append(&p.node);
    s.inbox.in_flight += 1;
    s.inbox.moves +%= 1;
    // One that waits in `next` waits for this now.
    l.moved.broadcast(io);
    return p;
}

/// `p` was not sent. True: it is answered all the same, and stays.
fn takeBack(s: *Session, io: Io, p: *Prompted) bool {
    const l = s.link;
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        p.is_sending = false;
        if (p.is_answered) return true;
        s.prompts.remove(&p.node);
        s.inbox.in_flight -= 1;
        if (p.is_canceled) s.inbox.canceling -= 1;
        // `next` may have waited for it alone.
        s.inbox.came.broadcast(io);
    }
    p.item.destroy(l.gpa);
    p.destroy(l.gpa);
    return false;
}

/// Frees the prompts that are answered.
fn reap(s: *Session, io: Io) void {
    const l = s.link;
    var answered: std.DoublyLinkedList = .{};
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        var node = s.prompts.first;
        while (node) |n| {
            node = n.next;
            const p = Prompted.of(n);
            if (!p.is_answered or p.is_sending) continue;
            s.prompts.remove(n);
            answered.append(n);
        }
    }
    while (answered.popFirst()) |n| {
        const p = Prompted.of(n);
        // Whoever told it is done with it once this returns.
        _ = l.peer.asks.remove(io, &p.ask);
        p.destroy(l.gpa);
    }
}

/// A prompt of text, and a view of the queue until it is over.
pub fn ask(s: *Session, io: Io, text: []const u8) CallError!Turn {
    const ticket = try s.prompt(io, &.{.{ .text = .{ .text = text } }}, .{});
    return .{ .session = s, .ticket = ticket };
}

/// One prompt and what comes until it is over, for a program that has one at a
/// time. It reads the session's queue: beside it, nobody else does.
pub const Turn = struct {
    session: *Session,
    ticket: Ticket,
    /// How it ended, an `Event.What.settled`, on the arena that call of `next`
    /// was given. Null while it goes on, and where the session was closed.
    end: ?Event = null,
    is_over: bool = false,

    /// `Session.next`, and null once the turn is over.
    pub fn next(t: *Turn, io: Io, arena: Allocator) NextError!?Event {
        if (t.is_over) return null;
        const event = try t.session.next(io, arena) orelse {
            t.is_over = true;
            return null;
        };
        switch (event.what) {
            .settled => |settled| if (settled.ticket == t.ticket) {
                t.end = event;
                t.is_over = true;
                return null;
            },
            else => {},
        }
        return event;
    }
};

/// Stops the work under way. Every permission request of this session's that
/// waits, or comes before the prompts under way are answered, is answered as
/// canceled, told or not: from the moment this is called `decide` is `Gone`.
/// Those of a session it started wait on: that one works on unless the agent
/// stops it, or `cancelChild` does. The agent is told, and again behind a
/// prompt that was not sent whole by then. The events go on until each prompt
/// is settled, as `finished: cancelled` by an agent that does as the protocol
/// says. `TimedOut`: the agent does not take what it is sent.
pub fn cancel(s: *Session, io: Io, how: Call) CallError!void {
    var asks = s.halt(io, .{ .of = s.id }, .marked);
    const told = s.link.tell(io, v1.agent.cancel.name, v1.InSession{ .session_id = s.id }, how);
    s.link.answerAll(io, &asks);
    return told;
}

/// `cancel` for a session this one started, by its id, where the agent lets it
/// be (`Subagent.canCancel`).
pub fn cancelChild(s: *Session, io: Io, id: []const u8, how: Call) CallError!void {
    var asks = s.halt(io, .{ .of = id }, .left);
    const told = s.link.tell(io, v1.agent.cancel.name, v1.InSession{ .session_id = id }, how);
    s.link.answerAll(io, &asks);
    return told;
}

/// Takes `which` of the asks out, for the caller to answer once the agent is
/// told, and marks the prompts under way as canceled or leaves them: one step,
/// so that no decision and no request comes between.
fn halt(s: *Session, io: Io, which: Link.Which, prompts: enum { marked, left }) std.DoublyLinkedList {
    var asks: std.DoublyLinkedList = .{};
    var guard = s.link.state.acquireUncancelable(io);
    defer guard.deinit(io);
    s.link.withdraw(guard.value(), io, which, &asks);
    if (prompts == .left) return asks;
    var node = s.prompts.first;
    while (node) |n| : (node = n.next) {
        const p = Prompted.of(n);
        if (p.is_answered or p.is_canceled) continue;
        p.is_canceled = true;
        s.inbox.canceling += 1;
    }
    return asks;
}

/// Answers a permission request, whenever the word comes: now or in an hour,
/// from any task. It does not wait for the agent to read it.
pub fn decide(s: *Session, io: Io, id: AskId, decision: Decision) DecideError!void {
    return s.link.decide(io, &s.inbox, id, decision.option, decision.meta);
}

// Settings.

/// What the session is set to and the commands it takes, on `arena`, as the
/// agent last gave them.
pub fn settings(s: *Session, io: Io, arena: Allocator) Allocator.Error!types.Settings {
    return (try s.known(io, arena)).all;
}

/// The tokens in its context and what it cost, on `arena`, as the agent last
/// gave them; null where it gave none.
pub fn usage(s: *Session, io: Io, arena: Allocator) Allocator.Error!?types.Usage {
    const kept = try s.keptOf(io, arena, .usage);
    const said = try s.updateIn(arena, kept.bytes) orelse return null;
    return switch (said) {
        .usage_update => |now| now.plain(),
        else => null,
    };
}

/// Sets the setting `id`, and returns once the agent agreed: what it has then
/// comes as `Event.What.settings`. `NotOffered`: the session has no such
/// setting. `Misconfigured`: the value is not of its kind, or the session is
/// not open again yet.
pub fn set(s: *Session, io: Io, id: []const u8, value: types.Value, how: Call) CallError!void {
    const l = s.link;
    var arena: std.heap.ArenaAllocator = .init(l.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (s.isOpening(io)) return Link.wrong(how, error.Misconfigured, unopened_yet);
    const now = try s.known(io, a);
    const setting = for (now.all.settings) |one| {
        if (std.mem.eql(u8, one.id, id)) break one;
    } else return Link.wrong(how, error.NotOffered, "the session has no such setting");
    const fits = switch (setting.value) {
        .choice => value == .choice,
        .toggle => value == .toggle,
        .other => true,
    };
    if (!fits) return Link.wrong(how, error.Misconfigured, "the value is not of the setting's kind");
    var agreed: Agreed = .{ .session = s };
    if (now.is_by_modes) {
        const mode = value.choice;
        const kept = Raw.encode(a, v1.ModeNow{ .current_mode_id = mode }, mcp.valueOptions(a, l.readLimits())) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => Link.wrong(how, error.Misconfigured, "the value is not text in UTF-8"),
        };
        agreed.mode = kept.bytes;
        _ = try l.ask(io, a, v1.agent.set_mode.name, v1.SetMode{ .session_id = s.id, .mode_id = mode }, how, .{ .heard = &agreed.heard });
    } else {
        _ = try l.ask(io, a, v1.agent.set_option.name, v1.SetOption.of(s.id, .{ .id = id, .value = value }), how, .{ .heard = &agreed.heard });
    }
    if (agreed.fault) |err| return Link.wrong(how, err, "the agent did not answer with its settings");
}

fn isOpening(s: *Session, io: Io) bool {
    var guard = s.link.state.acquireUncancelable(io);
    defer guard.deinit(io);
    return s.inbox.is_opening;
}

/// A setting's answer, taken where it is read: what is set after it comes after
/// it.
const Agreed = struct {
    heard: Peer.Heard = .{ .heardFn = came },
    session: *Session,
    /// The mode set, as JSON, where the session has modes alone, whose answer
    /// says nothing.
    mode: ?[]const u8 = null,
    fault: ?CallError = null,

    fn came(h: *Peer.Heard, io: Io, given: Peer.Answer) void {
        const agreed: *Agreed = @alignCast(@fieldParentPtr("heard", h));
        switch (given) {
            .result => |result| agreed.take(io, result) catch |err| {
                agreed.fault = err;
            },
            // The call says it.
            .failure, .too_long, .malformed, .out_of_memory, .closed => {},
        }
    }

    fn take(agreed: *Agreed, io: Io, result: []const u8) CallError!void {
        const s = agreed.session;
        const l = s.link;
        if (agreed.mode == null) {
            var arena: std.heap.ArenaAllocator = .init(l.gpa);
            defer arena.deinit();
            _ = try l.readAnswer(v1.OptionsNow, arena.allocator(), result, .{});
        }
        const item = try Item.create(l.gpa, s.id, "", .settings);
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const kept = &s.inbox.kept;
        const put = if (agreed.mode) |mode|
            Link.Kept.put(l.gpa, &kept.mode, mode, .answer)
        else
            Link.Kept.put(l.gpa, &kept.options, result, .answer);
        put catch |err| {
            item.destroy(l.gpa);
            return err;
        };
        l.give(guard.value(), io, &s.inbox, item);
    }
};

const Known = struct {
    all: types.Settings,
    /// The settings are one, of the modes the session has instead.
    is_by_modes: bool,
};

/// What is kept of the settings, read. A piece that does not read is as if it
/// had not been said.
fn known(s: *Session, io: Io, arena: Allocator) Allocator.Error!Known {
    const limits = s.link.readLimits();
    var skipped: types.Skipped = .{};
    const opened = try s.readKept(v1.Reopened, arena, (try s.keptOf(io, arena, .opened)).bytes) orelse v1.Reopened{};
    var modes = opened.modes;
    if (modes) |*of_session| if (try s.modeNow(io, arena)) |now| {
        of_session.current_mode_id = now;
    };
    const options = try s.optionsNow(io, arena) orelse opened.config_options;
    const commands = try s.updateIn(arena, (try s.keptOf(io, arena, .commands)).bytes);
    return .{
        .all = .{
            .settings = try v1.settings(arena, modes, options, limits, &skipped, "configOptions"),
            .commands = if (commands) |update| switch (update) {
                .available_commands_update => |now| now.available_commands,
                else => &.{},
            } else &.{},
        },
        .is_by_modes = modes != null and (if (options) |each| each.len == 0 else true),
    };
}

fn optionsNow(s: *Session, io: Io, arena: Allocator) Allocator.Error!?[]const v1.ConfigOption {
    const kept = try s.keptOf(io, arena, .options);
    if (kept.from == .answer) {
        const given = try s.readKept(v1.OptionsNow, arena, kept.bytes) orelse return null;
        return given.config_options;
    }
    const update = try s.updateIn(arena, kept.bytes) orelse return null;
    return switch (update) {
        .config_option_update => |now| now.config_options,
        else => null,
    };
}

fn modeNow(s: *Session, io: Io, arena: Allocator) Allocator.Error!?[]const u8 {
    const kept = try s.keptOf(io, arena, .mode);
    if (kept.from == .answer) {
        const given = try s.readKept(v1.ModeNow, arena, kept.bytes) orelse return null;
        return given.current_mode_id;
    }
    const update = try s.updateIn(arena, kept.bytes) orelse return null;
    return switch (update) {
        .current_mode_update => |now| now.current_mode_id,
        else => null,
    };
}

/// One thing kept, copied to `arena`.
fn keptOf(s: *Session, io: Io, arena: Allocator, comptime which: std.meta.FieldEnum(Link.Kept)) Allocator.Error!Link.Kept.One {
    var guard = s.link.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const one = @field(s.inbox.kept, @tagName(which));
    return .{ .bytes = try arena.dupe(u8, one.bytes), .from = one.from };
}

fn readKept(s: *const Session, comptime T: type, arena: Allocator, bytes: []const u8) Allocator.Error!?T {
    if (bytes.len == 0) return null;
    var skipped: types.Skipped = .{};
    return v1.read(T, arena, bytes, s.link.readLimits(), &skipped) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Malformed => null,
    };
}

fn updateIn(s: *const Session, arena: Allocator, bytes: []const u8) Allocator.Error!?v1.Update {
    const params = try s.readKept(v1.Updated, arena, bytes) orelse return null;
    return params.update;
}

/// Gives the session a title, where the agent takes one (`Can.rename`).
pub fn rename(s: *Session, io: Io, title: []const u8, how: Call) CallError!void {
    if (!s.link.can.rename) return Link.wrong(how, error.NotOffered, "the agent takes no titles");
    var arena: std.heap.ArenaAllocator = .init(s.link.gpa);
    defer arena.deinit();
    _ = try s.link.call(io, arena.allocator(), v1.agent.set_title, .{ .session_id = s.id, .title = title }, how, .{});
}

/// Has the agent cancel the session's work and forget what it holds of it,
/// where it can (`Can.close`); the program still frees the session. Permission
/// requests that wait, those of the sessions it started too, are answered as
/// canceled first. What was said before is read, and then `next` is null. One
/// the agent does not have any more is closed.
pub fn close(s: *Session, io: Io, how: Call) CallError!void {
    const l = s.link;
    if (!l.can.close) return Link.wrong(how, error.NotOffered, "the agent closes no sessions: `cancel` it, and free it here");
    var asks = s.halt(io, .{ .in = &s.inbox }, .marked);
    l.answerAll(io, &asks);
    var arena: std.heap.ArenaAllocator = .init(l.gpa);
    defer arena.deinit();
    if (l.call(io, arena.allocator(), v1.agent.close, .{ .session_id = s.id }, how, .{})) |_| {} else |err| switch (err) {
        error.NotFound => {},
        else => |e| return e,
    }
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    s.inbox.is_closed = true;
    s.inbox.came.broadcast(io);
}
