//! What a client and its sessions share: the conversation with the agent, what
//! came for each session and is not read yet, the permission requests that wait
//! for an answer, the sessions asked for, and how the conversation ends.
//!
//! One task reads (`read`). It gives each message its place in a session's
//! queue and reads no more of it than whose it is, so that the order of the
//! wire is the order of the queue and a long message holds nobody up. All the
//! queues are under one lock, held for a few instructions and one copy.
//!
//! What came and was not read is bounded. Past `Limits.held` nothing more is
//! read from the agent, which its writing then waits for, unless something is
//! waited for that is behind the unread bytes. Where it has to be read on past
//! `Limits.most`, the session that holds the most is given up.
const Link = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Peer = @import("../Peer.zig");
const mcp = @import("../types.zig");
const Queue = @import("Queue.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Item = Queue.Item;
const End = Queue.End;
const Raw = types.Raw;
const jsonrpc = strand.jsonrpc;
const log = std.log.scoped(.parley);

gpa: Allocator,
options: Options,
in: aegis.io.ReadEnd,
peer: Peer,
handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .strayFn = strayed, .lostFn = lost, .endingFn = ending, .answerFn = answeredLate },
/// What the agent offers, once it said so.
can: Can = .{},
state: aegis.BlockingGuarded(State) = .init(.{}),
/// Something the reading may wait for came about.
moved: aegis.Condition = .init(),
reading: ?Io.Future(void) = null,
watching: Io.Group = .init,
/// Closes the sessions that were opened once nobody waited for them.
closing: Io.Group = .init,

pub const Options = struct {
    timeout: Io.Duration = .fromSeconds(60),
    opening: Io.Duration = .fromSeconds(300),
    silence: ?Io.Duration = null,
    limits: Limits = .{},
    handlers: ?*Handlers = null,
};

/// What bounds a connection.
pub const Limits = struct {
    /// The longest message read. A session is told that one was missed.
    message: aegis.units.Bytes(u32) = .literal("64MiB"),
    /// The bytes unread by the program, over all sessions, past which the
    /// agent is read no further.
    held: Queue.Size = .literal("64MiB"),
    /// The bytes unread past which the session holding the most is given up,
    /// where the agent has to be read on for another.
    most: Queue.Size = .literal("256MiB"),
    /// The agent's requests waiting for an answer at once; one past it is
    /// refused. So is a permission request where those that wait hold `held`
    /// bytes already, read or not.
    asks: u32 = 64,
    /// The sessions one session started whose events it is told: one past it,
    /// the first is forgotten, and what that still says is passed over.
    children: u32 = 1024,
    /// The most sessions a list takes.
    listed: u32 = 10_000,
    /// The lines in a row that may be no messages, as a program prints when it
    /// starts, before the conversation ends as nonsense.
    strays: u32 = 1000,
};

/// What hears the agent beside its sessions, on the task that reads: short, and
/// none of them asks the agent and waits. The program embeds it and finds
/// itself from it by `@fieldParentPtr`; it stays until the client is freed.
pub const Handlers = struct {
    /// Whether it is signed in, and as whom, where it says so unasked.
    standing: ?*const fn (h: *Handlers, io: Io, now: types.Standing) void = null,
    /// A request of a method parley does not answer itself: answered, refused
    /// or dropped once, now or later, from any task, before the client is
    /// freed; from here with `Peer.Incoming.answerLater`, which does not wait
    /// for the agent to read. Null: refused as no such method.
    method: ?*const fn (h: *Handlers, io: Io, request: *Peer.Incoming) Peer.Handler.Error!void = null,
    /// A notification of a method parley does not know, valid during the call.
    other: ?*const fn (h: *Handlers, io: Io, arena: Allocator, notification: jsonrpc.Notification) Peer.Handler.Error!void = null,
    /// A line that is no message, valid during the call: for a log.
    stray: ?*const fn (h: *Handlers, io: Io, line: []const u8) void = null,
};

/// What an agent offers beside opening a session and answering its prompts.
pub const Can = struct {
    /// Open a session again and tell its past.
    history: bool = false,
    /// Open a session again without it.
    reopen: bool = false,
    list: bool = false,
    close: bool = false,
    delete: bool = false,
    rename: bool = false,
    /// Say what a session's settings would be, and take some when it opens.
    settings: bool = false,
    directories: bool = false,
    system_prompt: bool = false,
    /// Take a system prompt in place of its own.
    override: bool = false,
    images: bool = false,
    audio: bool = false,
    /// Take resources whole in a prompt.
    embedded: bool = false,
    mcp_http: bool = false,
    mcp_sse: bool = false,
    sign_out: bool = false,
    standing: bool = false,
};

/// How one call goes.
pub const Call = struct {
    /// How long it may take; null for the client's `timeout`.
    timeout: ?Io.Duration = null,
    /// Told why it failed.
    diagnostics: ?*Diagnostics = null,
};

/// Why a call failed.
pub const Diagnostics = struct {
    /// Where `failure` is kept.
    arena: Allocator,
    /// The agent's error, where it sent one and there was memory for it.
    failure: ?types.Failure = null,
    /// What parley has to say of it: why it sent nothing, or what of the
    /// answer did not read.
    said: []const u8 = "",
};

pub const CallError = error{
    /// The agent answered with an error (`Diagnostics.failure`).
    Failed,
    /// It wants to be signed in to first.
    SignInNeeded,
    /// It has no such session, or no such resource.
    NotFound,
    /// It does not have the method, or did not say that it does: nothing was
    /// sent then.
    NotOffered,
    /// The call cannot be made with these arguments: nothing was sent.
    Misconfigured,
    /// It answered with what the protocol does not have there.
    Protocol,
    /// Its answer was longer than `Limits.message`.
    TooLong,
    /// It did not take the request, or did not answer it, in time.
    TimedOut,
    /// The conversation is over, and `Client.ended` says how; or the session
    /// is, closed or given up.
    Closed,
    Canceled,
    OutOfMemory,
    ConcurrencyUnavailable,
};

/// What the task that reads and the program's tasks share.
pub const State = struct {
    inboxes: std.DoublyLinkedList = .{},
    /// The permission requests that wait, each a `Held`.
    asks: std.DoublyLinkedList = .{},
    /// What was said in sessions nobody knows yet, while one is being opened.
    early: Queue = .{},
    /// Some of it was dropped, as there was too much.
    has_lost_early: bool = false,
    opening: u32 = 0,
    /// The sessions asked for whose answers were not read, each a `Sought`.
    sought: std.DoublyLinkedList = .{},
    /// The bytes of every queue.
    held: Queue.Size = .fromRaw(0),
    /// The calls under way.
    calls: u32 = 0,
    /// The last number given to an item, an ask or a ticket.
    last: u64 = 0,
    /// Lines in a row that were no messages.
    strays: u32 = 0,
    /// The agent is not read: the program has as much as it holds.
    is_held: bool = false,
    /// How often it was, and is not any more.
    holds: u32 = 0,
    ended: ?End = null,

    /// The inbox of the session `id`, or, where none is open here under that
    /// name, of the one it is a child of.
    pub fn find(s: *State, id: []const u8) ?*Inbox {
        if (s.open(id)) |inbox| return inbox;
        var node = s.inboxes.first;
        while (node) |n| : (node = n.next) if (Inbox.of(n).hasChild(id)) return Inbox.of(n);
        return null;
    }

    /// The inbox of the session `id`, opened here.
    fn open(s: *State, id: []const u8) ?*Inbox {
        var node = s.inboxes.first;
        while (node) |n| : (node = n.next) if (std.mem.eql(u8, Inbox.of(n).id, id)) return Inbox.of(n);
        return null;
    }

    /// The bytes of the requests that wait.
    fn asking(s: *State) Queue.Size {
        var bytes: Queue.Size = .fromRaw(0);
        var node = s.asks.first;
        while (node) |n| : (node = n.next) bytes = Queue.plus(bytes, Held.of(n).item.size());
        return bytes;
    }

    pub fn number(s: *State) u64 {
        s.last += 1;
        return s.last;
    }

    /// Whether something is waited for that only reading on brings. A session
    /// whose reader has something to read waits for that alone, though its task
    /// may not have run since it came.
    fn isDue(s: *State) bool {
        if (s.calls != 0) return true;
        var node = s.inboxes.first;
        while (node) |n| : (node = n.next) {
            const inbox = Inbox.of(n);
            const has_none = inbox.queue.first() == null and inbox.missed == null;
            if (inbox.is_blocked and inbox.in_flight != 0 and has_none) return true;
        }
        return false;
    }

    /// Whether more than `most` is unread, and more has to be read all the
    /// same.
    fn isPressed(s: *State, most: Queue.Size) bool {
        return s.held.compare(most) == .gt and s.ended == null and s.isDue();
    }

    /// Whether it is the agent's turn in the session: it has a prompt there,
    /// or the opening, and waits for no permission.
    fn isAwaited(s: *State, inbox: *const Inbox) bool {
        return !s.is_held and inbox.in_flight != 0 and !s.asksIn(inbox);
    }

    fn asksIn(s: *State, inbox: *const Inbox) bool {
        var node = s.asks.first;
        while (node) |n| : (node = n.next) if (Held.of(n).inbox == inbox) return true;
        return false;
    }

    fn heldAs(s: *State, id: Queue.AskId) ?*Held {
        var node = s.asks.first;
        while (node) |n| : (node = n.next) if (Held.of(n).id == id) return Held.of(n);
        return null;
    }

    /// The session with the most bytes unread; null where what was said early
    /// holds more than any.
    fn longest(s: *State) ?*Inbox {
        var most: ?*Inbox = null;
        var node = s.inboxes.first;
        while (node) |n| : (node = n.next) {
            const inbox = Inbox.of(n);
            if (inbox.queue.first() == null) continue;
            const than = most orelse {
                most = inbox;
                continue;
            };
            if (inbox.queue.size.compare(than.queue.size) == .gt) most = inbox;
        }
        const found = most orelse return null;
        return if (s.early.size.compare(found.queue.size) == .gt) null else found;
    }
};

/// A session asked for, by the request that asks. One whose answer comes when
/// nobody waits for it any more is closed.
const Sought = struct {
    id: jsonrpc.Id,
    /// The agent's name for it; empty for a new one, which the answer names.
    session: []const u8,
    is_given_up: bool = false,
    node: std.DoublyLinkedList.Node = .{},

    fn of(node: *std.DoublyLinkedList.Node) *Sought {
        return @alignCast(@fieldParentPtr("node", node));
    }

    fn destroy(sought: *Sought, gpa: Allocator) void {
        gpa.free(sought.session);
        gpa.destroy(sought);
    }
};

/// The sessions given up whose answers may come yet: one past it, the first is
/// forgotten.
const most_given_up = 64;

/// What came for one session, under the link's lock.
pub const Inbox = struct {
    /// The agent's name for the session; empty until it gave one.
    id: []const u8 = "",
    queue: Queue = .{},
    /// The sessions it started, whose events come here too.
    children: std.ArrayList([]const u8) = .empty,
    kept: Kept = .{},
    /// Something came, or nothing more will.
    came: aegis.Condition = .init(),
    /// Prompts not answered yet, and the opening of a session opened again.
    in_flight: u32 = 0,
    /// Those of them the program canceled: until they are answered the
    /// session's own asks are answered as canceled, not those of its children.
    canceling: u32 = 0,
    /// Its past is being told to a program that asked for none of it.
    is_quiet: bool = false,
    /// It was given up, and what it held is gone.
    is_behind: bool = false,
    /// The program has not read yet that it is open again.
    is_opening: bool = false,
    /// The agent closed it, asked to, or did not open it.
    is_closed: bool = false,
    /// What was said and could not be kept.
    missed: ?Missed = null,
    /// Counts what came, and what the agent was given to go on with.
    moves: u32 = 0,
    /// `moves` at the last look for silence that found it the agent's turn.
    seen: ?u32 = null,
    /// `moves` when silence was last told.
    silent_at: ?u32 = null,
    /// A task waits for something to come.
    is_blocked: bool = false,
    is_listed: bool = false,
    node: std.DoublyLinkedList.Node = .{},

    /// Where the first and the last of it would be, as items are numbered.
    /// What was missed between the two is told with the last.
    const Missed = struct { first: u64, last: u64 };

    /// Something was missed, which would have been `number`.
    fn miss(inbox: *Inbox, number: u64) void {
        // Read before it is written: the one is made in the other's place.
        const first = if (inbox.missed) |before| before.first else number;
        inbox.missed = .{ .first = first, .last = number };
    }

    /// Whether something was missed before the next in the queue: it is told
    /// then, and no more.
    fn tellMissed(inbox: *Inbox) bool {
        const lost_at = inbox.missed orelse return false;
        if (inbox.queue.first()) |item| if (item.number < lost_at.first) return false;
        inbox.missed = if (lost_at.last == lost_at.first) null else .{ .first = lost_at.last, .last = lost_at.last };
        return true;
    }

    fn of(node: *std.DoublyLinkedList.Node) *Inbox {
        return @alignCast(@fieldParentPtr("node", node));
    }

    fn hasChild(inbox: *const Inbox, id: []const u8) bool {
        for (inbox.children.items) |child| if (std.mem.eql(u8, child, id)) return true;
        return false;
    }

    /// `inbox` is in no list and its queue is empty.
    fn deinit(inbox: *Inbox, gpa: Allocator) void {
        gpa.free(inbox.id);
        for (inbox.children.items) |child| gpa.free(child);
        inbox.children.deinit(gpa);
        inbox.kept.deinit(gpa);
    }
};

/// The last the agent said of what a session is set to, as JSON: five messages
/// at most, however many come. They are no part of `Limits.held`, which holds
/// what the program can read away.
pub const Kept = struct {
    /// Its answer when the session was opened.
    opened: One = .{},
    options: One = .{},
    mode: One = .{},
    commands: One = .{},
    usage: One = .{},

    pub const One = struct {
        /// Empty for what was not said.
        bytes: []const u8 = "",
        /// An answer to a call, or the params of an update.
        from: From = .answer,

        pub const From = enum { answer, update };
    };

    pub fn put(gpa: Allocator, one: *One, bytes: []const u8, source: One.From) Allocator.Error!void {
        const new = try gpa.dupe(u8, bytes);
        gpa.free(one.bytes);
        one.* = .{ .bytes = new, .from = source };
    }

    /// As if it had not been said.
    pub fn drop(gpa: Allocator, one: *One) void {
        gpa.free(one.bytes);
        one.* = .{};
    }

    fn deinit(kept: *Kept, gpa: Allocator) void {
        for ([_]One{ kept.opened, kept.options, kept.mode, kept.commands, kept.usage }) |one| gpa.free(one.bytes);
    }
};

/// A permission request that waits, in its request's memory.
const Held = struct {
    id: Queue.AskId,
    request: *Peer.Incoming,
    /// Null for one in a session nobody knows yet.
    inbox: ?*Inbox,
    session: []const u8,
    /// The ids of what may be chosen.
    options: []const []const u8,
    /// In the queue until the program read it, and then its own.
    item: *Item,
    is_shown: bool = false,
    node: std.DoublyLinkedList.Node = .{},

    fn of(node: *std.DoublyLinkedList.Node) *Held {
        return @alignCast(@fieldParentPtr("node", node));
    }
};

pub fn init(gpa: Allocator, in: aegis.io.ReadEnd, out: aegis.io.WriteEnd, options: Options) Link {
    return .{ .gpa = gpa, .options = options, .in = in, .peer = .initStream(gpa, out, .{
        .message = options.limits.message,
        .max_in_flight = options.limits.asks,
        .cancel = .{ .method = v1.either.cancel_request.name, .answered = true },
        .stray = .passed_over,
    }) };
}

/// Every session is freed, and every call has returned.
pub fn deinit(l: *Link, io: Io) void {
    l.finish(io, .closed);
    l.watching.cancel(io);
    if (l.reading) |*reading| reading.cancel(io);
    l.closing.cancel(io);
    l.peer.deinit(io);
    const s = l.state.teardown();
    while (s.sought.popFirst()) |node| Sought.of(node).destroy(l.gpa);
    aegis.assert.invariant(s.inboxes.first == null, "a session is freed before its client");
    while (s.early.pop()) |item| item.destroy(l.gpa);
}

// Reading.

/// Begins to read the agent, and to watch it where its silence is told.
pub fn start(l: *Link, io: Io) Io.ConcurrentError!void {
    aegis.assert.invariant(l.reading == null, "a client connects once");
    l.reading = try io.concurrent(read, .{ l, io });
    const silence = l.options.silence orelse return;
    try l.watching.concurrent(io, watch, .{ l, io, aegis.units.clampSpan(silence) });
}

fn read(l: *Link, io: Io) void {
    l.peer.run(io, l.in, &l.handler) catch |err| switch (err) {
        // `deinit` stops the reading.
        error.Canceled => {},
        else => |e| log.debug("the agent is read no more: {t}", .{e}),
    };
}

/// Tells each session in which it is the agent's turn and nothing moved for
/// `span`, twice that at most: once, until something does. `Canceled`: `deinit`
/// came.
fn watch(l: *Link, io: Io, span: Io.Duration) Io.Cancelable!void {
    while (true) {
        try io.sleep(span, .awake);
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        if (s.ended != null) return;
        var node = s.inboxes.first;
        while (node) |n| : (node = n.next) l.look(s, io, Inbox.of(n));
    }
}

fn look(l: *Link, s: *State, io: Io, inbox: *Inbox) void {
    if (!s.isAwaited(inbox)) {
        inbox.seen = null;
        return;
    }
    const moves = inbox.moves;
    if (inbox.seen != moves) {
        inbox.seen = moves;
        return;
    }
    if (inbox.silent_at == moves) return;
    const item = Item.create(l.gpa, inbox.id, "", .silent) catch |err|
        return log.debug("silence is told at the next look: {t}", .{err});
    l.give(s, io, inbox, item);
    // Telling it is no move of the agent's.
    inbox.seen = inbox.moves;
    inbox.silent_at = inbox.moves;
}

fn of(h: *Peer.Handler) *Link {
    return @alignCast(@fieldParentPtr("handler", h));
}

/// A message came. False: the conversation is over, and it is passed over.
fn hears(l: *Link, io: Io) bool {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    s.strays = 0;
    return s.ended == null;
}

fn told(h: *Peer.Handler, io: Io, arena: Allocator, n: jsonrpc.Notification) Peer.Handler.Error!void {
    const l = of(h);
    if (std.mem.eql(u8, n.method, v1.client.update.name)) return l.updated(io, arena, n);
    if (!l.hears(io)) return;
    // The peer has marked the request it names.
    if (std.mem.eql(u8, n.method, v1.either.cancel_request.name)) return l.withdrawCanceled(io);
    const handlers = l.options.handlers orelse return;
    if (std.mem.eql(u8, n.method, v1.client.auth_status_update.name)) if (handlers.standing) |standing| {
        var skipped: types.Skipped = .{};
        if (v1.read(types.Standing, arena, n.params, l.readLimits(), &skipped)) |now| return standing(handlers, io, now) else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // What does not read is the program's as it came.
            error.Malformed => {},
        }
    };
    if (handlers.other) |other| return other(handlers, io, arena, n);
}

fn asked(h: *Peer.Handler, io: Io, q: *Peer.Incoming) Peer.Handler.Error!void {
    const l = of(h);
    if (!l.hears(io)) return q.drop(io);
    if (std.mem.eql(u8, q.method, v1.client.permission.name)) return l.permission(io, q);
    if (l.options.handlers) |handlers| if (handlers.method) |method| return method(handlers, io, q);
    return q.refuse(io, .method_not_found, "the client does not have the method", null);
}

fn strayed(h: *Peer.Handler, io: Io, line: ?[]const u8) Peer.Handler.Error!void {
    const l = of(h);
    // One too long to read may have been any session's.
    const text = line orelse return l.missed(io);
    return l.strays(io, text);
}

/// `text` is no message, or one with nothing of what its method has.
fn strays(l: *Link, io: Io, text: []const u8) Peer.Handler.Error!void {
    if (l.options.handlers) |handlers| if (handlers.stray) |stray| stray(handlers, io, text);
    const enough = count: {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        if (s.ended != null) return;
        s.strays += 1;
        break :count s.strays > l.options.limits.strays;
    };
    if (!enough) return;
    l.finish(io, .nonsense);
    return error.Ended;
}

/// No memory for a message: the next one is read.
fn lost(h: *Peer.Handler, io: Io) Peer.Handler.Error!void {
    return of(h).missed(io);
}

fn missed(l: *Link, io: Io) void {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    s.strays = 0;
    const number = s.number();
    var node = s.inboxes.first;
    while (node) |n| : (node = n.next) {
        const inbox = Inbox.of(n);
        inbox.miss(number);
        inbox.moves +%= 1;
        inbox.came.broadcast(io);
    }
}

/// Before the asks are told, so that a prompt settled as unanswered finds the
/// end said.
fn ending(h: *Peer.Handler, io: Io) void {
    of(h).finish(io, .gone);
}

/// Ends the conversation as `how`, once: every ask of the agent's is withdrawn
/// and every call told, each session's queue is read to its end, and what the
/// agent still says is passed over.
pub fn finish(l: *Link, io: Io, how: End) void {
    var asks: std.DoublyLinkedList = .{};
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        if (s.ended != null) return;
        s.ended = how;
        l.withdraw(s, io, .all, &asks);
        var node = s.inboxes.first;
        while (node) |n| : (node = n.next) Inbox.of(n).came.broadcast(io);
        l.moved.broadcast(io);
    }
    while (asks.popFirst()) |node| Held.of(node).request.drop(io);
    l.peer.asks.close(io);
}

/// Ends the conversation once the agent was read for `grace` with no pause.
pub fn exited(l: *Link, io: Io, grace: Io.Duration) Io.Cancelable!void {
    while (true) {
        const before = l.pauses(io);
        try io.sleep(grace, .awake);
        const after = l.pauses(io) orelse continue;
        if (after == before) return l.finish(io, .gone);
    }
}

/// How often the reading was held back so far; null while it is.
fn pauses(l: *Link, io: Io) ?u32 {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    return if (s.is_held) null else s.holds;
}

/// How the conversation ended; null while it goes on.
pub fn over(l: *Link, io: Io) ?End {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    return guard.value().ended;
}

/// `T` out of a message's params, whose other members are passed over; null
/// where they do not read as one.
fn headOf(l: *const Link, comptime T: type, arena: Allocator, params: ?[]const u8) Allocator.Error!?T {
    return strand.json.parseLeaky(T, arena, params orelse return null, mcp.readOptions(l.readLimits())) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

pub fn readLimits(l: *const Link) strand.core.Limits {
    return Peer.limitsFor(l.options.limits.message);
}

const camel = .{ .rename_all = .camel_case };

/// Whose update it is.
const UpdateHead = struct {
    session_id: []const u8,
    update: Raw,

    pub const strand = camel;
};
const KindHead = struct {
    session_update: []const u8,

    pub const strand = camel;
};
const ChildHead = struct {
    session_id: []const u8,

    pub const strand = camel;
};
/// Whose permission request it is, and what may be chosen.
const AskHead = struct {
    session_id: []const u8,
    options: []const Choice,

    const Choice = struct {
        option_id: []const u8,

        pub const strand = camel;
    };
    pub const strand = camel;
};

fn updated(l: *Link, io: Io, arena: Allocator, n: jsonrpc.Notification) Peer.Handler.Error!void {
    const params = n.params orelse "";
    const head = try l.headOf(UpdateHead, arena, n.params) orelse return l.strays(io, params);
    const kind = try l.headOf(KindHead, arena, head.update.bytes) orelse return l.strays(io, params);
    const item = try Item.create(l.gpa, head.session_id, params, .{ .update = keeps(kind.session_update) });
    {
        errdefer item.destroy(l.gpa);
        if (std.mem.eql(u8, kind.session_update, "subagent_update")) if (try l.headOf(ChildHead, arena, head.update.bytes)) |child| {
            item.child = try l.gpa.dupe(u8, child.session_id);
        };
    }
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        s.strays = 0;
        if (s.ended != null) {
            item.destroy(l.gpa);
        } else if (s.find(head.session_id)) |inbox| {
            l.deliver(s, io, inbox, item);
        } else if (s.opening != 0) {
            l.put(s, &s.early, item);
        } else {
            log.debug("an update of a session that is not open is passed over", .{});
            item.destroy(l.gpa);
        }
    }
    try l.relieve(io);
    return l.hold(io);
}

fn keeps(kind: []const u8) Queue.What.Keeps {
    const kinds = .{ .{ "config_option_update", .options }, .{ "current_mode_update", .mode }, .{ "available_commands_update", .commands }, .{ "usage_update", .usage } };
    inline for (kinds) |known| if (std.mem.eql(u8, kind, known[0])) return known[1];
    return .nothing;
}

fn put(_: *Link, s: *State, queue: *Queue, item: *Item) void {
    item.number = s.number();
    queue.append(item);
    s.held = Queue.plus(s.held, item.size());
}

fn takeOut(_: *Link, s: *State, queue: *Queue, item: *Item) void {
    queue.remove(item);
    s.held = Queue.minus(s.held, item.size());
}

/// `item` at the end of what `inbox` holds, or freed where it holds nothing
/// any more.
pub fn give(l: *Link, s: *State, io: Io, inbox: *Inbox, item: *Item) void {
    inbox.moves +%= 1;
    if (inbox.is_behind) return item.destroy(l.gpa);
    l.put(s, &inbox.queue, item);
    inbox.came.broadcast(io);
}

/// An update of the session's, or of a child of it.
fn deliver(l: *Link, s: *State, io: Io, inbox: *Inbox, item: *Item) void {
    // What it says is told all the same, after word that something is not.
    if (item.child.len != 0) l.adoptChild(s, inbox, item.child) catch inbox.miss(s.number());
    if (std.mem.eql(u8, item.session, inbox.id)) l.keep(inbox, item) catch inbox.miss(s.number());
    if (inbox.is_quiet) {
        inbox.moves +%= 1;
        return item.destroy(l.gpa);
    }
    l.give(s, io, inbox, item);
}

/// What the session `id` says is told in `inbox` from here, unless it is open
/// here itself or another's child already.
fn adoptChild(l: *Link, s: *State, inbox: *Inbox, id: []const u8) Allocator.Error!void {
    if (s.find(id) != null) return;
    const children = &inbox.children;
    const own = try l.gpa.dupe(u8, id);
    errdefer l.gpa.free(own);
    try children.append(l.gpa, own);
    if (children.items.len > l.options.limits.children) l.gpa.free(children.orderedRemove(0));
}

fn keep(l: *Link, inbox: *Inbox, item: *const Item) Allocator.Error!void {
    const kept = &inbox.kept;
    const one = switch (item.what.update) {
        .nothing => return,
        .options => &kept.options,
        .mode => &kept.mode,
        .commands => &kept.commands,
        .usage => &kept.usage,
    };
    return Kept.put(l.gpa, one, item.raw, .update);
}

/// How long a session is not given up yet: enough for a task that is done
/// waiting to run and say so, as one whose request the agent has.
const settling = aegis.units.Duration(.millisecond, u32).literal("100ms").toIoDuration();

/// Gives up the sessions that hold the most, until all hold no more than
/// `Limits.most`, where the agent has to be read on. Where it has not, `hold`
/// holds it back, and nobody is given up.
fn relieve(l: *Link, io: Io) Io.Cancelable!void {
    const most = l.options.limits.most;
    var asks: std.DoublyLinkedList = .{};
    {
        var guard = try l.state.acquire(io);
        defer guard.deinit(io);
        const s = guard.value();
        if (!s.isPressed(most)) return;
        const pause: Io.Timeout = .{ .duration = .{ .raw = settling, .clock = .awake } };
        const deadline = pause.toDeadline(io);
        while (guard.wait(&l.moved, io, deadline)) |_| {
            if (!s.isPressed(most)) return;
        } else |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.Timeout => if (!s.isPressed(most)) return,
            error.WaiterLimit => aegis.assert.never("one task reads the agent"),
        }
        while (s.held.compare(most) == .gt) {
            const inbox = s.longest() orelse {
                l.withdraw(s, io, .early, &asks);
                l.clear(s, &s.early);
                s.has_lost_early = true;
                continue;
            };
            l.withdraw(s, io, .{ .in = inbox }, &asks);
            l.clear(s, &inbox.queue);
            inbox.is_behind = true;
            inbox.came.broadcast(io);
            log.warn("a session was read too slowly, and what it held is dropped", .{});
        }
    }
    l.answerAll(io, &asks);
}

fn clear(l: *Link, s: *State, queue: *Queue) void {
    while (queue.first()) |item| {
        l.takeOut(s, queue, item);
        item.destroy(l.gpa);
    }
}

/// Waits while the program has as much unread as it holds, and waits for
/// nothing that is behind it: how the agent is held back.
fn hold(l: *Link, io: Io) Io.Cancelable!void {
    var guard = try l.state.acquire(io);
    defer guard.deinit(io);
    const s = guard.value();
    while (s.held.compare(l.options.limits.held) == .gt and s.ended == null and !s.isDue()) {
        s.is_held = true;
        defer {
            s.is_held = false;
            s.holds +%= 1;
            // It could say nothing meanwhile.
            var node = s.inboxes.first;
            while (node) |n| : (node = n.next) Inbox.of(n).seen = null;
        }
        guard.wait(&l.moved, io, .none) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.Timeout => aegis.assert.never("the wait has no timeout"),
            error.WaiterLimit => aegis.assert.never("one task reads the agent"),
        };
    }
}

// Permission requests.

const Place = enum { kept, malformed, unknown, canceled, too_much, over };

fn permission(l: *Link, io: Io, q: *Peer.Incoming) Peer.Handler.Error!void {
    const place = l.placeOf(io, q) catch |err| {
        try q.refuse(io, .internal_error, "out of memory", null);
        return err;
    };
    switch (place) {
        .kept => {},
        .malformed => return q.refuse(io, .invalid_params, "the params are not a permission request's", null),
        .unknown => return q.refuse(io, not_found, "no such session", null),
        .canceled => return answerCanceled(io, q),
        .too_much => return q.refuse(io, .internal_error, "too much waits for an answer already", null),
        .over => return q.drop(io),
    }
    try l.relieve(io);
    return l.hold(io);
}

/// The code of what is not there, a session above all.
const not_found: jsonrpc.Code = @fromBackingInt(-32002);

/// Gives the request its place in its session's queue, or says why it has
/// none.
fn placeOf(l: *Link, io: Io, q: *Peer.Incoming) Allocator.Error!Place {
    const arena = q.arena.allocator();
    const head = try l.headOf(AskHead, arena, q.params) orelse return .malformed;
    const options = try arena.alloc([]const u8, head.options.len);
    for (options, head.options) |*to, option| to.* = option.option_id;
    const held = try arena.create(Held);
    const item = try Item.create(l.gpa, head.session_id, "", .settings);
    item.beside = if (q.params) |params| params.len else 0;
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    const inbox = s.find(head.session_id);
    const place = l.placeIn(s, inbox, head.session_id);
    if (place != .kept) {
        if (inbox) |known| known.moves +%= 1;
        item.destroy(l.gpa);
        return place;
    }
    const id: Queue.AskId = @fromBackingInt(s.number());
    item.what = .{ .permission = id };
    held.* = .{ .id = id, .request = q, .inbox = inbox, .session = head.session_id, .options = options, .item = item };
    s.asks.append(&held.node);
    if (inbox) |known| l.give(s, io, known, item) else l.put(s, &s.early, item);
    return .kept;
}

fn placeIn(l: *const Link, s: *State, inbox: ?*const Inbox, session: []const u8) Place {
    if (s.ended != null) return .over;
    if (inbox) |known| {
        if (known.is_behind or (known.canceling != 0 and std.mem.eql(u8, session, known.id))) return .canceled;
    } else if (s.opening == 0) return .unknown;
    return if (s.asking().compare(l.options.limits.held) == .gt) .too_much else .kept;
}

/// Which of the asks that wait.
pub const Which = union(enum) {
    all,
    /// Those in sessions nobody knows.
    early,
    /// Those of a session and its children.
    in: *const Inbox,
    /// Those of one session alone, by its id: not of its children.
    of: []const u8,
    /// Those the agent takes back.
    canceled,

    fn has(which: Which, held: *const Held) bool {
        return switch (which) {
            .all => true,
            .early => held.inbox == null,
            .in => |inbox| held.inbox == inbox,
            .of => |id| std.mem.eql(u8, held.session, id),
            .canceled => held.request.canceled.get() != null,
        };
    }
};

/// Takes asks out into `into`, whose requests are the caller's to settle. The
/// program is told of those it has read; the others it never sees.
pub fn withdraw(l: *Link, s: *State, io: Io, which: Which, into: *std.DoublyLinkedList) void {
    var node = s.asks.first;
    while (node) |n| {
        node = n.next;
        const held = Held.of(n);
        if (!which.has(held)) continue;
        s.asks.remove(n);
        into.append(n);
        const inbox = held.inbox;
        if (inbox) |known| known.moves +%= 1;
        if (!held.is_shown) {
            l.takeOut(s, if (inbox) |known| &known.queue else &s.early, held.item);
            held.item.destroy(l.gpa);
        } else {
            held.item.what = .{ .withdrawn = held.id };
            l.give(s, io, inbox orelse aegis.assert.never("an ask that was read is a session's"), held.item);
        }
    }
}

fn withdrawCanceled(l: *Link, io: Io) void {
    var asks: std.DoublyLinkedList = .{};
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        l.withdraw(guard.value(), io, .canceled, &asks);
    }
    while (asks.popFirst()) |node| Held.of(node).request.drop(io);
}

/// Answers each of `asks` as canceled. It waits for nothing, and may be called
/// under the asks' lock: they are no more than `Limits.asks`.
pub fn answerAll(_: *Link, io: Io, asks: *std.DoublyLinkedList) void {
    while (asks.popFirst()) |node| Held.of(node).request.answerUnwaited(io, canceled) catch |err|
        // The agent is told an error.
        log.debug("a permission request was not answered as canceled: {t}", .{err});
}

const canceled: v1.Decided = .{ .outcome = .cancelled };

fn answerCanceled(io: Io, q: *Peer.Incoming) void {
    q.answerLater(io, canceled) catch |err| switch (err) {
        // It goes out all the same.
        error.Canceled => io.recancel(),
        // The agent is gone, or is told an error.
        error.WriteFailed, error.OutOfMemory, error.NotJson => log.debug("a permission request was not answered as canceled: {t}", .{err}),
    };
}

pub const DecideError = error{
    /// It was answered, the agent took it back, or the turn was canceled.
    Gone,
    /// The agent did not offer the option. Nothing was sent, and the request
    /// waits on.
    NotOffered,
    /// `Decision.meta` is not JSON: the agent is told an error.
    NotJson,
    Closed,
    /// The task deciding was canceled. The decision goes out all the same.
    Canceled,
    OutOfMemory,
};

/// Answers the ask `id` of `inbox` with `option`, or as canceled.
pub fn decide(l: *Link, io: Io, inbox: *Inbox, id: Queue.AskId, option: ?[]const u8, meta: ?Raw) DecideError!void {
    const request = found: {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        const held = s.heldAs(id) orelse return error.Gone;
        // One taken back is the reading task's to settle.
        if (held.inbox != inbox or held.request.canceled.get() != null) return error.Gone;
        if (option) |chosen| {
            for (held.options) |offered| {
                if (std.mem.eql(u8, offered, chosen)) break;
            } else return error.NotOffered;
        }
        s.asks.remove(&held.node);
        inbox.moves +%= 1;
        if (!held.is_shown) l.takeOut(s, &inbox.queue, held.item);
        held.item.destroy(l.gpa);
        break :found held.request;
    };
    const decided: v1.Decided = .{
        .outcome = if (option) |chosen| .{ .selected = .{ .option_id = chosen } } else .cancelled,
        .meta = meta,
    };
    request.answerLater(io, decided) catch |err| return switch (err) {
        error.WriteFailed => error.Closed,
        error.NotJson => error.NotJson,
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
    };
}

// What a session reads.

/// The next thing in a session's queue, copied to the reader's arena.
pub const Next = union(enum) {
    /// Something could not be kept, right before what comes now.
    missed,
    item: Taken,

    pub const Taken = struct {
        number: u64,
        session: []const u8,
        raw: []const u8,
        text: []const u8,
        what: Queue.What,
    };
};

/// Waits for the next item, which stays in the queue until `consume`. Null:
/// nothing more will come.
pub fn next(l: *Link, io: Io, inbox: *Inbox, arena: Allocator) error{ Behind, Canceled, OutOfMemory }!?Next {
    var guard = try l.state.acquire(io);
    defer guard.deinit(io);
    const s = guard.value();
    aegis.assert.invariant(!inbox.is_blocked, "one task reads a session at a time");
    while (true) {
        if (inbox.is_behind) return error.Behind;
        if (inbox.tellMissed()) return .missed;
        if (inbox.queue.first()) |item| return .{ .item = .{
            .number = item.number,
            .session = try arena.dupe(u8, item.session),
            .raw = switch (item.what) {
                .permission => |id| try arena.dupe(u8, paramsOf(s, id)),
                else => try arena.dupe(u8, item.raw),
            },
            .text = try arena.dupe(u8, item.text),
            .what = item.what,
        } };
        if (inbox.is_closed or (s.ended != null and inbox.in_flight == 0)) return null;
        inbox.is_blocked = true;
        defer inbox.is_blocked = false;
        l.moved.broadcast(io);
        guard.wait(&inbox.came, io, .none) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.Timeout => aegis.assert.never("the wait has no timeout"),
            error.WaiterLimit => aegis.assert.never("one task reads a session"),
        };
    }
}

fn paramsOf(s: *State, id: Queue.AskId) []const u8 {
    const held = s.heldAs(id) orelse aegis.assert.never("an ask leaves the queue when it is settled");
    return held.request.params orelse "";
}

/// The item `number` is read. False: it left the queue meanwhile, and is not
/// to be told.
pub fn consume(l: *Link, io: Io, inbox: *Inbox, number: u64) bool {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    const item = inbox.queue.first() orelse return false;
    if (item.number != number) return false;
    l.takeOut(s, &inbox.queue, item);
    l.moved.broadcast(io);
    switch (item.what) {
        .permission => |id| {
            const held = s.heldAs(id) orelse aegis.assert.never("an ask leaves the queue when it is settled");
            held.is_shown = true;
            return true;
        },
        .opened => inbox.is_opening = false,
        else => {},
    }
    item.destroy(l.gpa);
    return true;
}

/// The permission request `id`, just read, is none: it is refused.
pub fn refuse(l: *Link, io: Io, id: Queue.AskId) void {
    const request = found: {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        const held = s.heldAs(id) orelse return;
        s.asks.remove(&held.node);
        if (held.inbox) |known| known.moves +%= 1;
        held.item.destroy(l.gpa);
        break :found held.request;
    };
    request.refuse(io, .invalid_params, "the params are not a permission request's", null) catch |err| switch (err) {
        // It goes out all the same.
        error.Canceled => io.recancel(),
        // The agent is gone, or is told that instead.
        error.WriteFailed, error.OutOfMemory => {},
    };
}

// Calls.

/// How a call is made, for the few that are not made alike.
pub const Manner = struct {
    /// Hears the answer where it is read.
    heard: ?*Peer.Heard = null,
    /// The request's id, from `seek`; null for the next.
    id: ?jsonrpc.Id = null,
    /// Whether the agent is read on until it answers, however much is unread:
    /// not for one that waits for a person, who may take an hour.
    reads_on: bool = true,
};

/// Asks the agent and waits for its answer, JSON on `arena`.
pub fn ask(l: *Link, io: Io, arena: Allocator, method: []const u8, params: anytype, options: Call, manner: Manner) CallError![]const u8 {
    if (manner.reads_on) l.beginCall(io);
    defer if (manner.reads_on) l.endCall(io);
    const reply = l.peer.ask(io, arena, method, params, .{
        .id = manner.id,
        .timeout = options.timeout orelse l.options.timeout,
        .heard = manner.heard,
    }) catch |err| return callError(err, options);
    switch (reply) {
        .result => |result| return result,
        .failure => |failure| return failed(failure, options),
    }
}

/// `ask` with what the protocol says of `method`.
pub fn call(l: *Link, io: Io, arena: Allocator, comptime method: v1.Method, params: method.Params, options: Call, manner: Manner) CallError!method.Result.? {
    return l.readAnswer(method.Result.?, arena, try l.ask(io, arena, method.name, params, options, manner), options);
}

pub fn readAnswer(l: *const Link, comptime T: type, arena: Allocator, bytes: []const u8, options: Call) CallError!T {
    var skipped: types.Skipped = .{};
    return v1.read(T, arena, bytes, l.readLimits(), &skipped) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Malformed => wrong(options, error.Protocol, "the answer is not what the method answers with"),
    };
}

/// Tells the agent, which has the call's time to take it.
pub fn tell(l: *Link, io: Io, method: []const u8, params: anytype, options: Call) CallError!void {
    if (l.over(io) != null) return error.Closed;
    l.beginCall(io);
    defer l.endCall(io);
    l.peer.notifyWithin(io, method, params, l.timeoutOf(options)) catch |err| return callError(err, options);
}

pub fn timeoutOf(l: *const Link, options: Call) Io.Timeout {
    return .{ .duration = .{ .raw = aegis.units.clampSpan(options.timeout orelse l.options.timeout), .clock = .awake } };
}

/// Something is waited for: the agent is read on, however much is unread.
pub fn beginCall(l: *Link, io: Io) void {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    guard.value().calls += 1;
    l.moved.broadcast(io);
}

pub fn endCall(l: *Link, io: Io) void {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    guard.value().calls -= 1;
    l.moved.broadcast(io);
}

/// `err`, with what parley says of it in `options`.
pub fn wrong(options: Call, err: CallError, said: []const u8) CallError {
    if (options.diagnostics) |why| why.said = said;
    return err;
}

/// What a request that was not answered is to its caller.
pub fn callError(err: Peer.AskError, options: Call) CallError {
    return switch (err) {
        error.NotJson => wrong(options, error.Misconfigured, "the params are not JSON"),
        error.Closed => error.Closed,
        error.Canceled => error.Canceled,
        error.OutOfMemory => error.OutOfMemory,
        error.TimedOut => error.TimedOut,
        error.TooLong => error.TooLong,
        error.Malformed => wrong(options, error.Protocol, "what came under the call's id is no answer"),
        error.ConcurrencyUnavailable => error.ConcurrencyUnavailable,
    };
}

fn failed(failure: jsonrpc.Failure, options: Call) CallError {
    if (options.diagnostics) |why| why.failure = copied(why.arena, failure) catch null;
    return switch (@backingInt(failure.code)) {
        -32000 => error.SignInNeeded,
        -32002 => error.NotFound,
        -32601 => error.NotOffered,
        else => error.Failed,
    };
}

fn copied(arena: Allocator, failure: jsonrpc.Failure) Allocator.Error!types.Failure {
    return .{
        .code = failure.code,
        .message = try arena.dupe(u8, failure.message),
        .data = if (failure.data) |data| .{ .bytes = try arena.dupe(u8, data) } else null,
    };
}

// The sessions.

/// A session is being opened: what comes for ids nobody knows is kept.
pub fn beginOpening(l: *Link, io: Io) void {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    guard.value().opening += 1;
}

pub fn endOpening(l: *Link, io: Io) void {
    var asks: std.DoublyLinkedList = .{};
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        s.opening -= 1;
        if (s.opening != 0) return;
        l.withdraw(s, io, .early, &asks);
        l.clear(s, &s.early);
        s.has_lost_early = false;
        l.moved.broadcast(io);
    }
    l.answerAll(io, &asks);
}

/// Notes that a session is asked for, `session` or a new one for an empty name,
/// and gives the id of the request to ask with. `settled` or `giveUp` ends it, and
/// so does its answer, come to nobody.
pub fn seek(l: *Link, io: Io, session: []const u8) Allocator.Error!jsonrpc.Id {
    const sought = try l.gpa.create(Sought);
    errdefer l.gpa.destroy(sought);
    sought.* = .{ .id = l.peer.asks.number(io), .session = try l.gpa.dupe(u8, session) };
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    guard.value().sought.append(&sought.node);
    return sought.id;
}

/// The answer to the request `id` came to whoever waited for it, or none can.
pub fn settled(l: *Link, s: *State, id: jsonrpc.Id) void {
    const sought = soughtAs(s, id) orelse return;
    s.sought.remove(&sought.node);
    sought.destroy(l.gpa);
}

/// Nobody waits for the request `id` any more, which failed with `why`. The
/// session it opens yet, where it still may, is closed.
pub fn giveUp(l: *Link, io: Io, id: jsonrpc.Id, why: CallError) void {
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    // An agent that closes none keeps it.
    const may_open = l.can.close and (why == error.TimedOut or why == error.Canceled);
    if (!may_open) return l.settled(s, id);
    // Answered since: it is being closed already.
    const given = soughtAs(s, id) orelse return;
    given.is_given_up = true;
    var count: usize = 0;
    var oldest: ?*Sought = null;
    var node = s.sought.first;
    while (node) |n| : (node = n.next) {
        const sought = Sought.of(n);
        if (!sought.is_given_up) continue;
        count += 1;
        if (oldest == null) oldest = sought;
    }
    if (count > most_given_up) if (oldest) |forgotten| l.settled(s, forgotten.id);
}

fn soughtAs(s: *State, id: jsonrpc.Id) ?*Sought {
    var node = s.sought.first;
    while (node) |n| : (node = n.next) if (Sought.of(n).id.eql(id)) return Sought.of(n);
    return null;
}

/// An answer nobody waits for: where it opened a session, that is closed.
fn answeredLate(h: *Peer.Handler, io: Io, id: jsonrpc.Id, given: Peer.Answer) bool {
    const l = of(h);
    const sought = taken: {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        const sought = soughtAs(s, id) orelse return false;
        s.sought.remove(&sought.node);
        break :taken sought;
    };
    defer sought.destroy(l.gpa);
    // Nothing was opened, or nobody can say what.
    if (given != .result) return true;
    l.closeLate(io, sought.session, given.result) catch |err| log.warn("a session opened too late is not closed: {t}", .{err});
    return true;
}

fn closeLate(l: *Link, io: Io, asked_for: []const u8, result: []const u8) (CallError || Io.ConcurrentError)!void {
    var arena: std.heap.ArenaAllocator = .init(l.gpa);
    defer arena.deinit();
    const named = if (asked_for.len != 0) asked_for else (try l.readAnswer(Named, arena.allocator(), result, .{})).session_id;
    const session = try l.gpa.dupe(u8, named);
    errdefer l.gpa.free(session);
    try l.closing.concurrent(io, closeSession, .{ l, io, session });
}

/// What the answer to a new session names it.
pub const Named = struct {
    session_id: []const u8,

    pub const strand = camel;
};

/// `session` is freed here.
fn closeSession(l: *Link, io: Io, session: []const u8) Io.Cancelable!void {
    defer l.gpa.free(session);
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        // It is open here, asked for again.
        if (guard.value().open(session) != null) return;
    }
    var arena: std.heap.ArenaAllocator = .init(l.gpa);
    defer arena.deinit();
    const params: v1.agent.close.Params = .{ .session_id = session };
    if (l.peer.ask(io, arena.allocator(), v1.agent.close.name, params, .{ .timeout = l.options.timeout })) |_| {} else |err| switch (err) {
        error.Canceled => return error.Canceled,
        else => |e| log.debug("a session opened too late is not closed: {t}", .{e}),
    }
}

/// `inbox` takes what comes for the session `id`, and what came already.
/// `Taken`: another does.
pub fn enlist(l: *Link, io: Io, inbox: *Inbox, id: []const u8) error{ Taken, Closed, OutOfMemory }!void {
    const own = try l.gpa.dupe(u8, id);
    errdefer l.gpa.free(own);
    var guard = l.state.acquireUncancelable(io);
    defer guard.deinit(io);
    const s = guard.value();
    if (s.ended != null) return error.Closed;
    if (s.open(id) != null) return error.Taken;
    inbox.id = own;
    inbox.is_listed = true;
    if (s.has_lost_early) inbox.miss(s.number());
    s.inboxes.append(&inbox.node);
    // One that names a child comes before what the child says.
    var node = s.early.list.first;
    while (node) |n| {
        node = n.next;
        const item = Item.of(n);
        if (!std.mem.eql(u8, item.session, id) and !inbox.hasChild(item.session)) continue;
        l.takeOut(s, &s.early, item);
        switch (item.what) {
            .permission => |asked_id| {
                if (s.heldAs(asked_id)) |held| held.inbox = inbox;
                l.give(s, io, inbox, item);
            },
            else => l.deliver(s, io, inbox, item),
        }
    }
}

/// Nothing comes to `inbox` any more, and its memory is given back. Its asks
/// are answered as canceled. Each prompt of its own is over already.
pub fn dismiss(l: *Link, io: Io, inbox: *Inbox) void {
    var asks: std.DoublyLinkedList = .{};
    {
        var guard = l.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const s = guard.value();
        aegis.assert.invariant(!inbox.is_blocked, "a session is freed once nobody reads it");
        l.withdraw(s, io, .{ .in = inbox }, &asks);
        l.clear(s, &inbox.queue);
        if (inbox.is_listed) s.inboxes.remove(&inbox.node);
        l.moved.broadcast(io);
    }
    l.answerAll(io, &asks);
    inbox.deinit(l.gpa);
}
