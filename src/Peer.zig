//! One end of a JSON-RPC 2.0 conversation in which both sides ask and both
//! answer, many at once: a line a message or each after its length (`run`,
//! `Options.framing`), or any other framing (`take`).
//!
//! - What the other side sends is handed on one message at a time, in the
//!   order it came, to a `Handler`. An answer reaches the request it is of
//!   after every notification read before it was handed on.
//! - A request of the other side's is an `Incoming`, answered from any task,
//!   now or in an hour.
//! - A request of this side's waits as an `Ask`, or in `ask`.
//! - Messages go out whole, one at a time, each flushed. One whose task is
//!   canceled partway is finished by whoever writes next.
//! - The task that reads writes nothing: what it refuses goes out on a task of
//!   the peer's, so two sides that write much at once do not wait for each
//!   other's reading. With no task to spare it is written where it arises.
//!
//! A peer must not move once it is used.
const Peer = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const described = @import("described.zig");
const Writing = @import("peer/Writing.zig");
const Lines = @import("peer/Lines.zig");
const Headers = @import("peer/Headers.zig");
const Long = @import("peer/Long.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const jsonrpc = strand.jsonrpc;

pub const Out = @import("peer/Writing.zig").Out;
pub const Asks = @import("peer/Asks.zig").Asks;
pub const Ask = @import("peer/Asks.zig").Ask;
pub const Answer = @import("peer/Asks.zig").Answer;
pub const Line = @import("peer/Lines.zig").Line;
pub const limitsFor = @import("peer/Lines.zig").limitsFor;

pub const Options = struct {
    /// How `run` finds the messages in a stream, and `initStream` writes them.
    framing: Framing = .lines,
    /// The longest message read. Nested deeper than 128 none is, whatever this
    /// says, its own object counted: a request is refused, and an answer is
    /// `.malformed`.
    message: aegis.units.Bytes(u32) = .literal("16MiB"),
    /// The other side's requests in flight at once; one past it is refused
    /// as busy.
    max_in_flight: u32 = 64,
    /// The `jsonrpc` member: what is read, and what is written.
    version: Version = .{},
    /// A message with text that is not Unicode, half a surrogate pair or a
    /// byte that is not UTF-8: refused, or read (`strand.jsonrpc.DecodeOptions`,
    /// which says what then becomes of it).
    invalid_unicode: strand.core.InvalidUnicode = .refuse,
    /// How a request is given up; null where the protocol has no way.
    cancel: ?Cancel = null,
    /// What becomes of a message that does not read, or is longer than is read,
    /// and names no id of a request; `Handler.strayFn` hears of it either way.
    stray: Stray = .refused,
    says: Says = .{},
    /// Once nothing more is read: how long the other side has to take a
    /// message, twice this at most, before it is taken for gone and what is
    /// not written is dropped (`finish`).
    last_writes: Io.Duration = .fromSeconds(30),
};

/// What `Options.framing` holds.
pub const Framing = enum {
    /// A message is a line.
    lines,
    /// A message comes after header lines, one of which gives its length
    /// (`Content-Length`), and an empty line.
    headers,
};

/// What `Options.version` holds.
pub const Version = struct {
    read: @FieldType(jsonrpc.DecodeOptions, "version") = .required,
    write: @FieldType(jsonrpc.WriteOptions, "version") = .write,
};

/// A notification whose params name the request.
pub const Cancel = struct {
    method: []const u8,
    /// The member of its params that is the request's id.
    member: []const u8 = "requestId",
    /// Whether a request that is canceled is still answered, or never.
    answered: bool,
};

/// What `Options.stray` holds.
pub const Stray = enum {
    /// It is refused under the id null.
    refused,
    /// It is passed over: a program's own output among its messages, which it
    /// is not told of.
    passed_over,
};

/// What the peer says of the requests it refuses itself.
pub const Says = struct {
    busy: []const u8 = "as many requests are being answered as are taken at once",
    too_long: []const u8 = "the message is longer than is read",
};

/// What hears the other side, on the task that reads, in reading order. Its
/// owner embeds it and finds itself from it by `@fieldParentPtr`. Each returns
/// quickly: while one runs nothing more is read, which is how a program holds
/// the other side back. None of them asks and waits: the answer could not be
/// read. Nor does one answer with `Incoming.answer`, which waits until the
/// other side has read: `Incoming.answerLater` does not, and a task may use
/// either. An error ends the reading.
pub const Handler = struct {
    /// The request is the handler's: answered, refused or dropped once, from
    /// any task, now or in an hour; before this returns, where it fails.
    requestFn: *const fn (h: *Handler, io: Io, request: *Incoming) Error!void,
    /// `notification` is valid during the call. The one that cancels a request
    /// (`Options.cancel`) comes here too, once the request it names is marked.
    notificationFn: *const fn (h: *Handler, io: Io, arena: Allocator, notification: jsonrpc.Notification) Error!void,
    /// An array of messages, the handler's to free with the peer's allocator,
    /// whatever it returns; null where the protocol has none: refused.
    batchFn: ?*const fn (h: *Handler, io: Io, line: Line) Error!void = null,
    /// An answer to no request of the peer's own, for one asked elsewhere
    /// whose answer may come on this stream: whether it is such a one. True
    /// for `.too_long`: the message is refused under no id, as the id is not
    /// one of the other side's requests. True for `.malformed`: nothing more
    /// comes of the message.
    answerFn: ?*const fn (h: *Handler, io: Io, id: jsonrpc.Id, answer: Answer) bool = null,
    /// There was no memory for a message, and the requests it may have been
    /// the answer of are told; or a call above was `OutOfMemory`. Returning,
    /// it lets `run` go on with the next message. Null: `run` ends with
    /// `OutOfMemory`.
    lostFn: ?*const fn (h: *Handler, io: Io) Error!void = null,
    /// A message that does not read and names no request (`Options.stray`),
    /// valid during the call; null for one longer than is read, whose bytes are
    /// gone. It may have been a notification: what the program knew by those of
    /// its kind may no longer hold, and nobody else says so.
    strayFn: ?*const fn (h: *Handler, io: Io, line: ?[]const u8) Error!void = null,
    /// Nothing more comes, and the asks still waiting are told so next.
    endingFn: ?*const fn (h: *Handler, io: Io) void = null,
    /// Nothing more comes, and the peer's asks are answered already.
    endedFn: ?*const fn (h: *Handler, io: Io) void = null,

    /// `Ended`: it hears nothing more. `run` ends then as at the input's end,
    /// and `take` takes no other message.
    pub const Error = error{ WriteFailed, Canceled, OutOfMemory, ConcurrencyUnavailable, Ended };
};

/// `Unframed`, under `Framing.headers` alone: the stream does not say where the
/// next message begins, or ended inside one.
pub const RunError = error{ ReadFailed, WriteFailed, Canceled, OutOfMemory, ConcurrencyUnavailable, Unframed };
/// `Ended`: nothing is taken any more (`stopTaking`, the end of `run`, or the
/// handler said so).
pub const TakeError = Handler.Error || error{ReadFailed};
/// `Closed`: the conversation is over, `stopSending` came first, or what is
/// written to broke. `Canceled`: the task sending was.
pub const SendError = error{ Closed, Canceled, OutOfMemory };
/// A value that is not sent as JSON: text in it is not UTF-8, a raw value does
/// not read, or it nests too deep. Params may nest 127 deep, which with the
/// message about them is as deep as a peer reads; an answer's result, which a
/// reader of another make may take deeper, 512.
pub const ValueError = error{NotJson};
pub const AskError = SendError || ValueError || error{ TimedOut, TooLong, Malformed, ConcurrencyUnavailable };

gpa: Allocator,
options: Options,
/// Private: where messages go, one at a time.
writing: Writing,
/// The requests this side waits for.
asks: Asks = .{},
/// Private: one message handed on at a time, in the order they come; once
/// ended, no more are.
taking: aegis.BlockingGuarded(Taking) = .init(.open),
/// Private: the other side's requests in flight.
requests: aegis.BlockingGuarded(Requests) = .init(.{}),
/// Private: what is refused and not written yet, by the reader above all; the
/// task that writes it; and the room for more of it.
refusals: aegis.BlockingGuarded(Refusals) = .init(.{}),
refusing: Io.Group = .init,
room: aegis.Condition = .init(),
/// Private: set once nothing can be written any more, and why.
broke: aegis.Signal(Broke) = .{},

/// `failed`: a write said so. `not_taken`: the other side did not take a
/// message in time, once nothing more was read (`Options.last_writes`).
const Broke = enum { failed, not_taken };

const Taking = enum { open, ended };

const Requests = struct {
    list: std.DoublyLinkedList = .{},
    count: u32 = 0,
};

const Refusals = struct {
    /// Of `Incoming`, by their `node`.
    list: std.DoublyLinkedList = .{},
    /// How many are not written yet, the one being written among them.
    count: u32 = 0,
    /// Whether one of them, freed already, was stopped partway: the next to
    /// take the turn writes the rest.
    partway: bool = false,
    /// Whether a task writes them.
    written: bool = false,
    /// None is written any more: one made is dropped, and no task is started.
    over: bool = false,
};

/// The refusals unwritten at which whoever refuses waits: only a side that
/// sends what is refused and reads nothing brings it about.
const most_refusals: u32 = 64;

/// How long the other side has to take the notice that a request is given up,
/// before it is given up without it.
const notice_wait = aegis.units.Duration(.second, u32).literal("1s").toIoDuration();

/// The bytes of such a notice: room for a method and an id of a usual length.
const notice_bytes = 256;

/// The bytes of a refusal in the peer's own words.
const refusal_bytes = 512;

/// std's durations, compared.
const Nanoseconds = aegis.units.Duration(.nanosecond, i96);

/// The least time between two looks at whether the last messages are taken.
const least_look: Nanoseconds = .literal("1ms");

/// The answer to a request that was canceled, where one is due.
const request_canceled: jsonrpc.Code = @fromBackingInt(-32800);

/// Over `out`, which stays where it is until `deinit`.
pub fn init(gpa: Allocator, out: *Out, options: Options) Peer {
    return .{ .gpa = gpa, .options = options, .writing = .{ .to = .{ .out = out } } };
}

/// `init` for messages that go out on `end`, framed as `options` say.
pub fn initStream(gpa: Allocator, end: aegis.io.WriteEnd, options: Options) Peer {
    return .{ .gpa = gpa, .options = options, .writing = .{ .to = switch (options.framing) {
        .lines => .{ .lines = .{ .end = end } },
        .headers => .{ .headers = .{ .end = end } },
    } } };
}

/// Every task that reads, asks or sends has ended first, and every request
/// taken is settled. An ask still waiting is told `.closed`.
pub fn deinit(p: *Peer, io: Io) void {
    p.refusing.cancel(io);
    p.dropRefusals(io);
    p.asks.close(io);
    aegis.assert.invariant(p.requests.teardown().count == 0, "every request taken is answered, refused or dropped before its peer goes");
    p.writing.deinit(p.gpa);
}

// Reading.

/// Reads messages, framed as the options say, until `in` ends or `stopTaking`. However it
/// ends, what was read is handed on first; then every ask still waiting is
/// told `.closed`, none can be added, and `handler` hears the end, before that
/// (`Handler.endingFn`) and after it (`Handler.endedFn`). What the
/// peer refused is written before it returns, where that end is the input's
/// and the other side takes it (`Options.last_writes`). Requests in flight are
/// still answered after it: `finish` waits for them. `Canceled`: the task
/// reading was.
pub fn run(p: *Peer, io: Io, in: aegis.io.ReadEnd, handler: *Handler) RunError!void {
    const read = p.readAll(io, in, handler);
    p.stopTaking(io);
    if (handler.endingFn) |ending| ending(handler, io);
    p.asks.close(io);
    if (handler.endedFn) |ended| ended(handler, io);
    try read;
    if (!p.refusalsLeft(io)) return;
    var none: Io.Group = .init;
    return p.finish(io, &none);
}

/// Waits, once nothing more is read, for `answering`, the tasks that answer
/// the other side's requests, and for the refusals. The tasks may work as long
/// as they do; but where the other side does not take a message in time
/// (`Options.last_writes`) nothing is written any more, and they are canceled.
/// What broke before is no error either: nobody is left to answer. `Canceled`:
/// this task was, and `answering` with it. Where the `Io` has no task to spare
/// it waits for as long as the other side takes.
pub fn finish(p: *Peer, io: Io, answering: *Io.Group) Io.Cancelable!void {
    if (p.broke.get()) |why| if (why.* == .not_taken) return answering.cancel(io);
    var over: aegis.Signal(void) = .{};
    var last: Io.Group = .init;
    last.concurrent(io, finishAndTell, .{ p, io, answering, &over }) catch return p.writeLast(io, answering);
    // A cancel of it is one of `answering`'s tasks too.
    defer last.cancel(io);
    const span: Nanoseconds = .fromIoDuration(aegis.units.clampSpan(p.options.last_writes), .exact);
    const between = if (span.compare(least_look) == .lt) least_look else span;
    const look: Io.Timeout = .{ .duration = .{ .raw = between.toIoDuration(), .clock = .awake } };
    var seen = p.writing.turns.load(.monotonic);
    while (true) {
        _ = over.waitTimeout(io, look) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            error.Timeout => {
                const turns = p.writing.turns.load(.monotonic);
                if (!turns.eql(seen) or !Writing.isHeld(turns)) {
                    seen = turns;
                    continue;
                }
                return p.giveUpWriting(io);
            },
        };
        return;
    }
}

/// `Canceled`: `finish` stopped it, which hears of it no more.
fn finishAndTell(p: *Peer, io: Io, answering: *Io.Group, over: *aegis.Signal(void)) Io.Cancelable!void {
    try p.writeLast(io, answering);
    aegis.assert.invariant(over.set(io, {}), "one task finishes");
}

/// The other side is taken for gone: nothing is written any more, and the
/// task that writes refusals is stopped.
fn giveUpWriting(p: *Peer, io: Io) void {
    // One that broke meanwhile said so itself.
    _ = p.broke.set(io, .not_taken);
    {
        var held = p.refusals.acquireUncancelable(io);
        defer held.deinit(io);
        held.value().over = true;
    }
    p.refusing.cancel(io);
    p.dropRefusals(io);
}

fn writeLast(p: *Peer, io: Io, answering: *Io.Group) Io.Cancelable!void {
    try answering.await(io);
    p.flush(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.Closed => {},
    };
}

fn readAll(p: *Peer, io: Io, in: aegis.io.ReadEnd, handler: *Handler) RunError!void {
    var messages: Messages = switch (p.options.framing) {
        .lines => .{ .lines = .{ .gpa = p.gpa, .in = in, .longest = p.options.message } },
        .headers => .{ .headers = .{ .gpa = p.gpa, .in = in, .longest = p.options.message } },
    };
    while (true) p.readOne(io, &messages, handler) catch |err| switch (err) {
        error.Ended => return,
        error.OutOfMemory => {
            const lost = handler.lostFn orelse return error.OutOfMemory;
            lost(handler, io) catch |told| switch (told) {
                error.Ended => return,
                else => |e| return e,
            };
        },
        else => |e| return e,
    };
}

/// A stream's messages, each framing's own way.
const Messages = union(Framing) {
    lines: Lines,
    headers: Headers,

    fn next(m: *Messages) Headers.Error!?Lines.Read {
        return switch (m.*) {
            inline else => |*framed| framed.next(),
        };
    }
};

/// `Ended`: the stream did, or `stopTaking` came.
fn readOne(p: *Peer, io: Io, messages: *Messages, handler: *Handler) (TakeError || error{Unframed})!void {
    try p.writeLeft(io);
    const next = messages.next() catch |err| {
        // Any request may be the one it answered.
        if (err == error.OutOfMemory) p.asks.settleAll(io, .out_of_memory);
        return err;
    };
    switch (next orelse return error.Ended) {
        .line => |line| return p.handOn(io, line, handler),
        .too_long => |too_long| {
            var held = try p.taking.acquire(io);
            defer held.deinit(io);
            if (held.value().* == .ended) return error.Ended;
            return p.passLong(io, &too_long, handler);
        },
    }
}

/// One message, however it was framed. `bytes`, on the peer's allocator, is
/// the peer's from here, whatever is returned. Messages are handed on one at a
/// time, in the order of the calls.
pub fn take(p: *Peer, io: Io, bytes: []u8, handler: *Handler) TakeError!void {
    return p.handOn(io, .{ .text = bytes, .memory = .{ .bytes = bytes } }, handler);
}

/// Takes no message more: `take` is `Ended`, and `run` returns once it has
/// read another or its input ends. Returns once the one being handed on is.
/// Not a cancelation point.
pub fn stopTaking(p: *Peer, io: Io) void {
    var held = p.taking.acquireUncancelable(io);
    defer held.deinit(io);
    held.value().* = .ended;
}

fn handOn(p: *Peer, io: Io, line: Line, handler: *Handler) TakeError!void {
    var held = p.taking.acquire(io) catch |err| {
        line.free(p.gpa);
        return err;
    };
    defer held.deinit(io);
    if (held.value().* == .ended) {
        line.free(p.gpa);
        return error.Ended;
    }
    return p.dispatch(io, line, handler) catch |err| {
        if (err == error.Ended) held.value().* = .ended;
        return err;
    };
}

fn dispatch(p: *Peer, io: Io, line: Line, handler: *Handler) Handler.Error!void {
    if (jsonrpc.isBatch(line.text)) if (handler.batchFn) |batch| return batch(handler, io, line);
    var arena: std.heap.ArenaAllocator = .init(p.gpa);
    var fault: jsonrpc.Diagnostics = .{};
    const message = jsonrpc.decode(arena.allocator(), line.text, .{
        .limits = limitsFor(p.options.message),
        .version = p.options.version.read,
        .invalid_unicode = p.options.invalid_unicode,
        .diagnostics = &fault,
    }) catch |err| return p.notRead(io, arena, line, handler, err, fault);
    if (message == .request) {
        const q = try p.hold(arena, line, message.request.id);
        q.method = message.request.method;
        q.params = message.request.params;
        const admitted = p.enter(io, q) catch |err| {
            q.free();
            return err;
        };
        if (!admitted) return p.refuseLater(io, q, .internal_error, p.options.says.busy);
        return handler.requestFn(handler, io, q);
    }
    defer {
        arena.deinit();
        line.free(p.gpa);
    }
    switch (message) {
        .request => aegis.assert.never("a request was handed on above"),
        .notification => |n| {
            if (p.options.cancel) |c| if (std.mem.eql(u8, n.method, c.method)) {
                if (try p.namedBy(arena.allocator(), c.member, n.params)) |id| p.cancel(io, id);
            };
            return handler.notificationFn(handler, io, arena.allocator(), n);
        },
        .result => |r| p.answered(io, handler, r.id, .{ .result = r.result }),
        .failure => |f| if (f.id) |id| p.answered(io, handler, id, .{ .failure = f }),
    }
}

/// `line` holds no message. An answer all the same to a request of this
/// side's settles that request; anything else is refused, or passed over.
/// `kept` is its own from here, as `line` is.
fn notRead(p: *Peer, io: Io, kept: std.heap.ArenaAllocator, line: Line, handler: *Handler, why: jsonrpc.DecodeError, fault: jsonrpc.Diagnostics) Handler.Error!void {
    var arena = kept;
    const known: Allocator.Error!Named = switch (why) {
        error.OutOfMemory => error.OutOfMemory,
        // What is not JSON names nothing.
        error.Malformed => .{},
        error.Invalid => p.namedIn(arena.allocator(), line.text),
    };
    const named = known catch |err| {
        arena.deinit();
        line.free(p.gpa);
        p.asks.settleAll(io, .out_of_memory);
        return err;
    };
    if (named.id) |id| if (!named.has_method and p.settledBadly(io, handler, id)) {
        arena.deinit();
        line.free(p.gpa);
        return;
    };
    // Whoever sent a request waits for its answer, whatever did not read.
    const request = fault.id orelse if (named.has_method) named.id else null;
    // Told first: refused, the line is another task's.
    const heard: Handler.Error!void = if (request == null) strays(io, handler, line.text) else {};
    if (request == null and p.options.stray == .passed_over) {
        arena.deinit();
        line.free(p.gpa);
    } else try p.refuseLater(io, try p.hold(arena, line, request), fault.code, fault.reason);
    return heard;
}

fn strays(io: Io, handler: *Handler, line: ?[]const u8) Handler.Error!void {
    if (handler.strayFn) |strayFn| return strayFn(handler, io, line);
}

fn settledBadly(p: *Peer, io: Io, handler: *Handler, id: jsonrpc.Id) bool {
    if (p.asks.settle(io, id, .malformed)) return true;
    const answerFn = handler.answerFn orelse return false;
    return answerFn(handler, io, id, .malformed);
}

/// What JSON that is no message has of one: an id, of a request where there is
/// a method and of an answer where there is none.
const Named = struct { id: ?jsonrpc.Id = null, has_method: bool = false };

/// What `text`, JSON that is no message, names as far as it reads.
fn namedIn(p: *const Peer, arena: Allocator, text: []const u8) Allocator.Error!Named {
    const limits = limitsFor(p.options.message);
    var members: strand.json.Members = undefined;
    // What is past a limit still says which request it is, or answers.
    members.init(text, .{ .limits = limits, .raw = .syntax, .invalid_unicode = p.options.invalid_unicode, .gpa = arena });
    var named: Named = .{};
    var ids: usize = 0;
    while (members.next() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    }) |member| {
        if (member.is("method")) named.has_method = true;
        if (!member.is("id")) continue;
        ids += 1;
        if (named.id != null) continue;
        named.id = jsonrpc.idFrom(arena, member.value, limits) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => null,
        };
    }
    // Of two ids it is not known which its sender waits under.
    if (named.has_method and ids > 1) named.id = null;
    return named;
}

/// An answer: to the ask it is of, or to who else may have asked. One nobody
/// waits for is passed over: its request was given up.
fn answered(p: *Peer, io: Io, handler: *Handler, id: jsonrpc.Id, answer: Answer) void {
    if (p.asks.settle(io, id, answer)) return;
    if (handler.answerFn) |answerFn| _ = answerFn(handler, io, id, answer);
}

/// A message longer than is read, of which its id is known at most and whether
/// it has a method: an answer to a request of this side's, which is told, or
/// the other side's request, which is refused under that id. Both sides may
/// have a request with the same id.
fn passLong(p: *Peer, io: Io, long: *const Long, handler: *Handler) Handler.Error!void {
    var arena: std.heap.ArenaAllocator = .init(p.gpa);
    var id = p.longId(arena.allocator(), long) catch |err| {
        arena.deinit();
        // Any request may be the one it answered.
        p.asks.settleAll(io, .out_of_memory);
        return err;
    };
    if (id) |named| if (!long.has_method) {
        if (p.asks.settle(io, named, .too_long)) {
            arena.deinit();
            return;
        }
        // One nobody waits for is passed over, as one that is read is.
        const elsewhere = if (handler.answerFn) |answerFn| answerFn(handler, io, named, .too_long) else false;
        if (!elsewhere) return arena.deinit();
        id = null;
    };
    const heard: Handler.Error!void = if (id == null) strays(io, handler, null) else {};
    if (id == null and p.options.stray == .passed_over)
        arena.deinit()
    else
        try p.refuseLater(io, try p.hold(arena, .{ .text = "" }, id), .invalid_request, p.options.says.too_long);
    return heard;
}

fn longId(p: *const Peer, arena: Allocator, long: *const Long) Allocator.Error!?jsonrpc.Id {
    // Copied: the id may be a slice of it.
    const raw = try arena.dupe(u8, long.id() orelse return null);
    return jsonrpc.idFrom(arena, raw, limitsFor(p.options.message)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // An id no request has.
        error.Invalid => null,
    };
}

/// Refuses a message as the peer refuses one itself, which holds up no
/// reading: for one that came in a batch, or a batch. `id` and `why` are
/// copied.
pub fn refuse(p: *Peer, io: Io, id: ?jsonrpc.Id, code: jsonrpc.Code, why: []const u8) error{ Canceled, OutOfMemory }!void {
    var arena: std.heap.ArenaAllocator = .init(p.gpa);
    const named, const said = copied(arena.allocator(), id, why) catch |err| {
        arena.deinit();
        return err;
    };
    return p.refuseLater(io, try p.hold(arena, .{ .text = "" }, named), code, said);
}

fn copied(arena: Allocator, id: ?jsonrpc.Id, why: []const u8) Allocator.Error!struct { ?jsonrpc.Id, []const u8 } {
    return .{ if (id) |given| try copyId(arena, given) else null, try arena.dupe(u8, why) };
}

fn copyId(arena: Allocator, id: jsonrpc.Id) Allocator.Error!jsonrpc.Id {
    return switch (id) {
        .integer => id,
        .string => |text| .{ .string = try arena.dupe(u8, text) },
    };
}

/// The request the params of a cancel name; null where they name none.
fn namedBy(p: *const Peer, arena: Allocator, name: []const u8, params: ?[]const u8) Allocator.Error!?jsonrpc.Id {
    const limits = limitsFor(p.options.message);
    var members: strand.json.Members = undefined;
    members.init(params orelse return null, .{ .limits = limits, .invalid_unicode = p.options.invalid_unicode });
    var id: ?jsonrpc.Id = null;
    while (members.next() catch return null) |member| {
        if (!member.is(name)) continue;
        // Named twice, neither is the one.
        if (id != null) return null;
        id = jsonrpc.idFrom(arena, member.value, limits) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Invalid => return null,
        };
    }
    return id;
}

/// Marks the request `id` as canceled, as the other side's notice does: for
/// one that came in a batch. One not in flight is passed over.
pub fn cancel(p: *Peer, io: Io, id: jsonrpc.Id) void {
    var held = p.requests.acquireUncancelable(io);
    defer held.deinit(io);
    var node = held.value().list.first;
    while (node) |n| : (node = n.next) {
        const q = Incoming.of(n);
        // One canceled twice was marked by the first.
        if (q.id.eql(id)) _ = q.canceled.set(io, {});
    }
}

// The other side's requests.

/// A request of the other side's, its memory with it.
pub const Incoming = struct {
    id: jsonrpc.Id,
    method: []const u8,
    /// JSON, or null.
    params: ?[]const u8,
    /// Freed when the request is settled, and this with it.
    arena: std.heap.ArenaAllocator,
    /// Set when the other side cancels it. Nothing waits on it once the
    /// request is settled.
    canceled: aegis.Signal(void) = .{},
    /// Private: whose it is, what its text lies in, and its place among the
    /// requests in flight, then among the refusals.
    peer: *Peer,
    line: Line,
    node: std.DoublyLinkedList.Node = .{},
    /// Private: what a refusal is written from: the id it names, and either
    /// the whole message or its parts.
    named: ?jsonrpc.Id,
    code: jsonrpc.Code = .internal_error,
    why: []const u8 = "",
    text: []const u8 = "",

    /// `WriteFailed`: what is written to broke, or nothing is sent any more.
    /// `Canceled`: the task answering was.
    pub const SettleError = error{ WriteFailed, Canceled, OutOfMemory };

    fn of(node: *std.DoublyLinkedList.Node) *Incoming {
        return @alignCast(@fieldParentPtr("node", node));
    }

    // Each of these settles the request and frees it, whatever it returns.
    // Where the protocol answers no canceled request, one that is canceled is
    // dropped by each.

    /// Answers with `result` as JSON, its absent optionals left out; an empty
    /// literal (`.{}`) is `{}`. `NotJson`: it is refused as an internal error
    /// instead. `Canceled`: the answer goes out all the same, before the next
    /// message.
    pub fn answer(q: *Incoming, io: Io, result: anytype) (SettleError || ValueError)!void {
        if (q.unanswered()) return q.drop(io);
        const p = q.peer;
        var out: Writer.Allocating = .init(q.arena.allocator());
        p.writeResult(&out.writer, q.id, result) catch |err| {
            q.leave(io);
            try p.refuseLater(io, q, .internal_error, switch (err) {
                error.OutOfMemory => "out of memory",
                error.NotJson => "the answer is not JSON",
            });
            return err;
        };
        p.takeTurn(io) catch |err| {
            if (err == error.Closed or q.unanswered()) {
                q.settled(io);
                return failed(err);
            }
            // Its task is canceled; the other side still waits for the answer.
            q.leave(io);
            q.text = out.written();
            p.queue(io, q);
            return error.Canceled;
        };
        defer q.settled(io);
        defer p.writing.give(io);
        p.writing.write(p.gpa, out.written(), "") catch |err| return failed(p.gone(io, err));
    }

    /// Answers with the message `what.write(w, id)` writes, whole, straight to
    /// the stream: a long result is never copied first. Under
    /// `Framing.headers` `write` is called twice, first for the length, and
    /// writes the same both times; the conversation ends where it does not.
    /// Nothing can be written after one stopped partway. `Canceled`: the
    /// request is dropped, or its answer stopped partway.
    pub fn answerWith(q: *Incoming, io: Io, what: anytype) SettleError!void {
        if (q.unanswered()) return q.drop(io);
        const p = q.peer;
        p.takeTurn(io) catch |err| {
            q.drop(io);
            return failed(err);
        };
        defer q.settled(io);
        defer p.writing.give(io);
        p.writing.stream(p.gpa, what, q.id) catch |err| return failed(p.gone(io, err));
    }

    /// `answer` that goes out by itself, as `refuse` does: it may be called
    /// where the other side is read, and does not wait for a side that reads
    /// slowly, unless many are unwritten. `Canceled`: this task was, and the
    /// answer goes out all the same. `NotJson`, `OutOfMemory`: it is refused as
    /// an internal error instead.
    pub fn answerLater(q: *Incoming, io: Io, result: anytype) (SettleError || ValueError)!void {
        const p = q.peer;
        const answered_so = q.answerUnwaited(io, result);
        try p.awaitRoom(io);
        return answered_so;
    }

    /// `answerLater` that waits for nothing, for where a lock is held, as in
    /// an `Ask.answeredFn`. How many may be unwritten is the caller's to
    /// bound.
    pub fn answerUnwaited(q: *Incoming, io: Io, result: anytype) (Allocator.Error || ValueError)!void {
        if (q.unanswered()) return q.drop(io);
        const p = q.peer;
        q.leave(io);
        // Each frees it once it is written.
        defer p.queue(io, q);
        var out: Writer.Allocating = .init(q.arena.allocator());
        p.writeResult(&out.writer, q.id, result) catch |err| {
            q.why = switch (err) {
                error.OutOfMemory => "out of memory",
                error.NotJson => "the answer is not JSON",
            };
            return err;
        };
        q.text = out.written();
    }

    /// Answers with a failure; `data` is JSON. It goes out by itself, so it
    /// may be called where the other side is read: it waits only while many
    /// refusals are unwritten. `OutOfMemory`: it is refused as that instead.
    pub fn refuse(q: *Incoming, io: Io, code: jsonrpc.Code, message: []const u8, data: ?[]const u8) SettleError!void {
        if (q.unanswered()) return q.drop(io);
        q.leave(io);
        const p = q.peer;
        var out: Writer.Allocating = .init(q.arena.allocator());
        jsonrpc.writeFailure(&out.writer, .{ .id = q.id, .code = code, .message = message, .data = data }, .{ .version = p.options.version.write }) catch {
            try p.refuseLater(io, q, .internal_error, "out of memory");
            return error.OutOfMemory;
        };
        q.text = out.written();
        return p.refuseLater(io, q, code, "");
    }

    /// Answers nothing: the request is canceled, answered some other way, or
    /// the conversation is over. Where the protocol answers a canceled request
    /// all the same, one that is canceled is refused as that. Waits for
    /// nothing.
    pub fn drop(q: *Incoming, io: Io) void {
        const p = q.peer;
        const due = if (p.options.cancel) |c| c.answered and q.canceled.get() != null else false;
        if (!due) return q.settled(io);
        q.leave(io);
        q.code = request_canceled;
        q.why = "the request was canceled";
        // With no task for it, the reader writes it before its next message.
        p.queue(io, q);
    }

    fn unanswered(q: *const Incoming) bool {
        const c = q.peer.options.cancel orelse return false;
        return !c.answered and q.canceled.get() != null;
    }

    fn failed(err: error{ Closed, Canceled }) SettleError {
        return switch (err) {
            error.Closed => error.WriteFailed,
            error.Canceled => error.Canceled,
        };
    }

    /// No longer in flight.
    fn leave(q: *Incoming, io: Io) void {
        var held = q.peer.requests.acquireUncancelable(io);
        defer held.deinit(io);
        held.value().list.remove(&q.node);
        held.value().count -= 1;
    }

    fn settled(q: *Incoming, io: Io) void {
        q.leave(io);
        q.free();
    }

    /// It lies in its own arena, so what frees it is taken out first.
    fn free(q: *Incoming) void {
        const arena = q.arena;
        q.line.free(q.peer.gpa);
        arena.deinit();
    }
};

/// What `line` holds, as a request to be answered under `id`, on `arena`, which
/// is its own from here. Both are freed where there is no memory for it.
fn hold(p: *Peer, arena: std.heap.ArenaAllocator, line: Line, id: ?jsonrpc.Id) Allocator.Error!*Incoming {
    var kept = arena;
    const q = kept.allocator().create(Incoming) catch |err| {
        line.free(p.gpa);
        kept.deinit();
        return err;
    };
    q.* = .{ .id = id orelse .{ .integer = 0 }, .named = id, .method = "", .params = null, .arena = kept, .peer = p, .line = line };
    return q;
}

/// Adds `q` to the requests in flight, unless they are at the bound.
fn enter(p: *Peer, io: Io, q: *Incoming) Io.Cancelable!bool {
    var held = try p.requests.acquire(io);
    defer held.deinit(io);
    const requests = held.value();
    if (requests.count >= p.options.max_in_flight) return false;
    requests.list.append(&q.node);
    requests.count += 1;
    return true;
}

/// Takes a request that came inside a batch among those in flight. What
/// `request` points into stays until it is settled.
pub fn admit(p: *Peer, io: Io, request: jsonrpc.Request) error{ Busy, OutOfMemory, Canceled }!*Incoming {
    const q = try p.hold(.init(p.gpa), .{ .text = "" }, request.id);
    errdefer q.free();
    q.method = request.method;
    q.params = request.params;
    if (!try p.enter(io, q)) return error.Busy;
    return q;
}

// Refusing.

/// Refuses `q`, which is not in flight, on the task that writes refusals, and
/// frees it. Waits while many are unwritten. `Canceled`: this task was, while
/// it waited; the refusal goes out all the same.
fn refuseLater(p: *Peer, io: Io, q: *Incoming, code: jsonrpc.Code, why: []const u8) Io.Cancelable!void {
    q.code = code;
    q.why = why;
    p.queue(io, q);
    return p.awaitRoom(io);
}

/// Waits while many refusals are unwritten, and writes them where no task
/// does.
fn awaitRoom(p: *Peer, io: Io) Io.Cancelable!void {
    try p.writeLeft(io);
    var held = try p.refusals.acquire(io);
    defer held.deinit(io);
    while (held.value().count >= most_refusals) held.wait(&p.room, io, .none) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        error.Timeout => aegis.assert.never("the wait has no timeout"),
        // Tens of thousands wait already.
        error.WaiterLimit => return,
    };
}

/// Adds `q` to the refusals, and starts the task that writes them where none
/// does and one is to be had.
fn queue(p: *Peer, io: Io, q: *Incoming) void {
    var held = p.refusals.acquireUncancelable(io);
    defer held.deinit(io);
    const refusals = held.value();
    if (refusals.over) return q.free();
    refusals.list.append(&q.node);
    refusals.count += 1;
    if (refusals.written) return;
    // Under the lock, which the task takes too: std's `concurrent` runs it
    // beside the caller or fails, never in the call.
    refusals.written = if (p.refusing.concurrent(io, writeRefusals, .{ p, io })) |_| true else |_| false;
}

/// Writes the refusals until there are none.
fn writeRefusals(p: *Peer, io: Io) Io.Cancelable!void {
    while (true) {
        const wrote = p.writeQueued(io);
        var held = p.refusals.acquireUncancelable(io);
        defer held.deinit(io);
        const refusals = held.value();
        // Where the other side is gone they are dropped, which is all of them.
        const stopped = if (wrote) |_| false else |err| err == error.Canceled;
        if (refusals.count != 0 and !stopped) continue;
        refusals.written = false;
        if (stopped) return error.Canceled;
        return;
    }
}

/// Writes here the refusals no task writes.
fn writeLeft(p: *Peer, io: Io) Io.Cancelable!void {
    {
        var held = p.refusals.acquireUncancelable(io);
        defer held.deinit(io);
        if (held.value().count == 0 or held.value().written) return;
    }
    p.writeQueued(io) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        // The other side is gone, and the reader sees its end.
        error.Closed => {},
    };
}

/// Returns once every refusal made before is written: what a program does
/// before it closes what it writes to, or before it says that a message it
/// took is taken. `Closed`: what is written to broke, now or before, or nothing
/// is sent any more; what was not written is not going to be.
pub fn flush(p: *Peer, io: Io) error{ Closed, Canceled }!void {
    if (p.refusalsLeft(io)) try p.writeQueued(io);
    if (p.broke.get() != null) return error.Closed;
}

fn refusalsLeft(p: *Peer, io: Io) bool {
    var held = p.refusals.acquireUncancelable(io);
    defer held.deinit(io);
    return held.value().count != 0;
}

/// The refusals there are now, written. `Closed`: dropped, as nothing can be.
fn writeQueued(p: *Peer, io: Io) error{ Closed, Canceled }!void {
    p.takeTurn(io) catch |err| {
        if (err == error.Closed) p.dropRefusals(io);
        return err;
    };
    p.writing.give(io);
}

/// The next refusal, the caller's to write or drop; counted until
/// `refused`.
fn nextRefusal(p: *Peer, io: Io) ?*Incoming {
    var held = p.refusals.acquireUncancelable(io);
    defer held.deinit(io);
    return Incoming.of(held.value().list.popFirst() orelse return null);
}

/// `q` is written, or is not going to be: it is freed.
fn refused(p: *Peer, io: Io, q: *Incoming) void {
    q.free();
    var held = p.refusals.acquireUncancelable(io);
    defer held.deinit(io);
    held.value().count -= 1;
    p.room.broadcast(io);
}

/// The one stopped partway is whole, or is not going to be.
fn endPartway(p: *Peer, io: Io) void {
    var held = p.refusals.acquireUncancelable(io);
    defer held.deinit(io);
    const refusals = held.value();
    if (!refusals.partway) return;
    refusals.partway = false;
    refusals.count -= 1;
    p.room.broadcast(io);
}

fn dropRefusals(p: *Peer, io: Io) void {
    p.endPartway(io);
    while (p.nextRefusal(io)) |q| p.refused(io, q);
}

/// The refusals, each whole; the task that has the turn.
fn putRefusals(p: *Peer, io: Io) Out.Error!void {
    while (p.nextRefusal(io)) |q| {
        var buffer: [refusal_bytes]u8 = undefined;
        const text = if (q.text.len != 0) q.text else p.refusalText(&buffer, q);
        p.writing.write(p.gpa, text, "") catch |err| {
            if (err == error.WriteFailed) {
                p.refused(io, q);
                return err;
            }
            // Still counted: all of it is to be written, or the rest.
            const whole = p.writing.whole();
            if (!whole) q.free();
            var held = p.refusals.acquireUncancelable(io);
            defer held.deinit(io);
            if (whole) held.value().list.prepend(&q.node) else held.value().partway = true;
            return err;
        };
        p.refused(io, q);
    }
}

/// A refusal in the peer's own words. An id too long for `buffer` is left out:
/// null.
fn refusalText(p: *const Peer, buffer: []u8, q: *const Incoming) []const u8 {
    const options: jsonrpc.WriteOptions = .{ .version = p.options.version.write };
    var w: Writer = .fixed(buffer);
    jsonrpc.writeFailure(&w, .{ .id = q.named, .code = q.code, .message = q.why, .data = null }, options) catch {
        w = .fixed(buffer);
        jsonrpc.writeFailure(&w, .{ .id = null, .code = q.code, .message = q.why, .data = null }, options) catch {
            w = .fixed(buffer);
            jsonrpc.writeFailure(&w, .{ .id = null, .code = q.code, .message = "", .data = null }, options) catch aegis.assert.never("a failure with no id and no message fits the buffer");
        };
    };
    return w.buffered();
}

// Sending.

/// Waits for the turn to write, with the stream between two messages and
/// nothing refused before still to be written. `p.writing.give` gives it back.
/// `Closed`: nothing is sent any more, or what is written to broke.
fn takeTurn(p: *Peer, io: Io) error{ Closed, Canceled }!void {
    try p.writing.take(io);
    errdefer p.writing.give(io);
    if (p.broke.get() != null) return error.Closed;
    p.writing.finish(p.gpa) catch |err| return p.gone(io, err);
    p.endPartway(io);
    p.putRefusals(io) catch |err| return p.gone(io, err);
}

/// What a failed write is to whoever sends. The turn is still held, so
/// `flush`, which waits for it, finds what broke said.
fn gone(p: *Peer, io: Io, err: Out.Error) error{ Closed, Canceled } {
    switch (err) {
        error.WriteFailed => {
            // One that broke before said so then.
            _ = p.broke.set(io, .failed);
            return error.Closed;
        },
        error.Canceled => return error.Canceled,
    }
}

/// Writes `message`, whole. One its task is canceled in is finished by the
/// next to write, and `after` follows it.
fn write(p: *Peer, io: Io, message: []const u8, after: []const u8) error{ Closed, Canceled }!void {
    try p.takeTurn(io);
    defer p.writing.give(io);
    p.writing.write(p.gpa, message, after) catch |err| return p.gone(io, err);
}

/// A whole message as it is. On a stream of lines it holds no line break.
pub fn send(p: *Peer, io: Io, message: []const u8) SendError!void {
    return p.write(io, message, "");
}

/// `send` on a task of its own, given up on after `timeout`: `TimedOut`, and
/// what the other side has not taken of the message goes before the next one.
pub fn sendWithin(p: *Peer, io: Io, message: []const u8, timeout: Io.Timeout) (SendError || error{ TimedOut, ConcurrencyUnavailable })!void {
    var written: aegis.Signal(bool) = .{};
    var writing = try io.concurrent(sendAndTell, .{ p, io, message, &written });
    defer writing.cancel(io);
    const whole = written.waitTimeout(io, timeout) catch |err| return switch (err) {
        error.Canceled => error.Canceled,
        error.Timeout => error.TimedOut,
    };
    if (!whole.*) return error.Closed;
}

fn sendAndTell(p: *Peer, io: Io, message: []const u8, written: *aegis.Signal(bool)) void {
    const whole = if (p.send(io, message)) |_| true else |_| false;
    aegis.assert.invariant(written.set(io, whole), "one task writes the message");
}

/// A notification with `params` as JSON, an object or an array: none for
/// `null`, and `{}` for `.{}`. `NotJson`, here and wherever a request or a
/// notification is written: nothing is sent, also where `params` nest deeper
/// than 127, which the other side would not read.
pub fn notify(p: *Peer, io: Io, method: []const u8, params: anytype) (SendError || ValueError)!void {
    var out: Writer.Allocating = .init(p.gpa);
    defer out.deinit();
    try p.writeCall(&out, null, method, params);
    return p.send(io, out.written());
}

/// A notification as `notify` writes it, on `gpa`: for `Ask.notice` and
/// `Ask.sentFn`.
pub fn notification(p: *const Peer, gpa: Allocator, method: []const u8, params: anytype) (Allocator.Error || ValueError)![]u8 {
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try p.writeCall(&out, null, method, params);
    return out.toOwnedSlice();
}

/// `notify` with `sendWithin`'s limit.
pub fn notifyWithin(p: *Peer, io: Io, method: []const u8, params: anytype, timeout: Io.Timeout) (SendError || ValueError || error{ TimedOut, ConcurrencyUnavailable })!void {
    var out: Writer.Allocating = .init(p.gpa);
    defer out.deinit();
    try p.writeCall(&out, null, method, params);
    return p.sendWithin(io, out.written(), timeout);
}

/// Keeps a quiet stream open, where `Out` has a way to.
pub fn keepAlive(p: *Peer, io: Io) SendError!void {
    if (!p.writing.keepsAlive()) return;
    try p.takeTurn(io);
    defer p.writing.give(io);
    p.writing.keepAlive() catch |err| return p.gone(io, err);
}

/// Begins no message any more: what is sent from now on is `Closed`, while
/// the answers already asked for are still read. It waits for the message
/// being written, `timeout` at most. False: it still is, to a side that does
/// not read it, and what it goes to is not the caller's to close yet. Not a
/// cancelation point.
pub fn stopSending(p: *Peer, io: Io, timeout: Io.Timeout) bool {
    return p.writing.stop(io, timeout);
}

// Asking.

/// Sends the request and returns once it is written; the answer goes to
/// `a.answeredFn`, and may before this returns. An error: the ask is over, and
/// `answeredFn` is not called after it.
pub fn begin(p: *Peer, io: Io, a: *Ask, method: []const u8, params: anytype) (SendError || ValueError)!void {
    const id = a.id orelse p.asks.number(io);
    a.id = id;
    var out: Writer.Allocating = .init(p.gpa);
    defer out.deinit();
    try p.writeCall(&out, id, method, params);
    return p.beginWritten(io, a, out.written());
}

/// As `begin`, for a message written already, whose id is `a.id`. One its task
/// is canceled in is finished by the next to write, the notice that it is
/// given up after it.
pub fn beginWritten(p: *Peer, io: Io, a: *Ask, message: []const u8) SendError!void {
    const id = a.id orelse aegis.assert.never("a request written already has its id");
    try p.asks.add(io, a);
    var buffer: [notice_bytes]u8 = undefined;
    p.writeAsk(io, a, message, a.notice orelse p.cancelNotice(&buffer, id)) catch |err| {
        // Where it was answered already, the error is the sending's alone.
        _ = p.asks.remove(io, a);
        return err;
    };
}

/// `write` for a request, with what its `sentFn` has follow it.
fn writeAsk(p: *Peer, io: Io, a: *Ask, message: []const u8, notice: []const u8) error{ Closed, Canceled }!void {
    try p.takeTurn(io);
    defer p.writing.give(io);
    p.writing.write(p.gpa, message, notice) catch |err| return p.gone(io, err);
    const sentFn = a.sentFn orelse return;
    const follows = sentFn(a, io) orelse return;
    p.writing.write(p.gpa, follows, "") catch |err| switch (p.gone(io, err)) {
        // The request is out, and what follows it is finished by the next to
        // write.
        error.Canceled => io.recancel(),
        // Whoever waits for the answer hears of the end.
        error.Closed => {},
    };
}

/// `begin` on a task of its own, given up on after `timeout`: the ask is over
/// then. Of a request the other side was sent part of, the rest goes before the
/// next message, and the notice that it is given up after it.
pub fn beginWithin(p: *Peer, io: Io, a: *Ask, method: []const u8, params: anytype, timeout: Io.Timeout) (SendError || ValueError || error{ TimedOut, ConcurrencyUnavailable })!void {
    const deadline = aegis.units.clampTimeout(timeout).toDeadline(io);
    const id = a.id orelse p.asks.number(io);
    a.id = id;
    var out: Writer.Allocating = .init(p.gpa);
    defer out.deinit();
    try p.writeCall(&out, id, method, params);
    var begun: aegis.Signal(void) = .{};
    var beginning = try io.concurrent(beginAndTell, .{ p, io, a, out.written(), &begun });
    _ = begun.waitTimeout(io, deadline) catch |err| {
        beginning.cancel(io) catch |failed| return switch (failed) {
            error.Closed => error.Closed,
            error.OutOfMemory => error.OutOfMemory,
            // This cancel's, which is told as what brought it about.
            error.Canceled => switch (err) {
                error.Canceled => error.Canceled,
                error.Timeout => error.TimedOut,
            },
        };
        // It went out whole meanwhile, and is waited for.
        if (err == error.Canceled) io.recancel();
        return;
    };
    return beginning.await(io);
}

fn beginAndTell(p: *Peer, io: Io, a: *Ask, message: []const u8, begun: *aegis.Signal(void)) SendError!void {
    defer aegis.assert.invariant(begun.set(io, {}), "one task begins the ask");
    return p.beginWritten(io, a, message);
}

/// Waits for `a` no more: once this returns `answeredFn` is not called, and
/// the other side is told, which waits a second at most. Nothing, for one
/// answered already.
pub fn giveUp(p: *Peer, io: Io, a: *Ask) Io.Cancelable!void {
    if (!p.asks.remove(io, a)) return;
    const id = a.id orelse aegis.assert.never("an ask that waited has its id");
    var buffer: [notice_bytes]u8 = undefined;
    const notice = a.notice orelse p.cancelNotice(&buffer, id);
    if (notice.len == 0) return;
    p.sendWithin(io, notice, .{ .duration = .{ .raw = notice_wait, .clock = .awake } }) catch |err| switch (err) {
        error.Canceled => return error.Canceled,
        // The other side is gone, or takes too long to read: it is given up
        // without the notice.
        error.Closed, error.TimedOut, error.OutOfMemory, error.ConcurrencyUnavailable => {},
    };
}

/// How `ask` waits.
pub const Wait = struct {
    /// The caller's own; null for the conversation's next number.
    id: ?jsonrpc.Id = null,
    /// How long it may take, its sending included; null: as long as it does.
    timeout: ?Io.Duration = null,
    /// Who hears the answer where it is read, before the task that waits does.
    heard: ?*Heard = null,
};

/// What `Wait.heard` holds: the caller embeds it, finds itself from it by
/// `@fieldParentPtr`, and keeps it until `ask` returns.
pub const Heard = struct {
    /// Called once at most, as `Ask.answeredFn` is: in the order of what is
    /// read, short, and under the asks' lock. Not after `ask` has returned.
    heardFn: *const fn (h: *Heard, io: Io, answer: Answer) void,
};

pub const Reply = union(enum) {
    /// JSON.
    result: []const u8,
    failure: jsonrpc.Failure,
};

/// Sends the request and waits, the reply on `arena`. Canceled or out of
/// time, it is given up first, and the other side told. `TooLong`: the answer
/// was longer than `Options.message`. `Malformed`: what came under its id is no
/// answer, or one nested deeper than 128. `ConcurrencyUnavailable`: the `Io` has no task to send it on, and
/// nothing is sent.
pub fn ask(p: *Peer, io: Io, arena: Allocator, method: []const u8, params: anytype, wait: Wait) AskError!Reply {
    const timeout: Io.Timeout = if (wait.timeout) |span| .{ .duration = .{ .raw = aegis.units.clampSpan(span), .clock = .awake } } else .none;
    const deadline = timeout.toDeadline(io);
    const id = wait.id orelse p.asks.number(io);
    var out: Writer.Allocating = .init(p.gpa);
    defer out.deinit();
    try p.writeCall(&out, id, method, params);
    var asked: Asked = .{ .arena = .init(p.gpa), .ask = .{ .id = id, .answeredFn = Asked.answered }, .heard = wait.heard };
    defer asked.arena.deinit();
    // Whoever answers holds the table's lock until it is done with this.
    defer _ = p.asks.remove(io, &asked.ask);
    var sending = try io.concurrent(Asked.send, .{ &asked, io, p, out.written() });
    // Answered before it was read whole: the rest is written with the next
    // message.
    defer _ = sending.cancel(io);
    const got = asked.got.waitTimeout(io, deadline) catch |err| {
        // One not read whole is stopped partway, and its notice goes after
        // the rest of it.
        if (sending.cancel(io)) try p.giveUp(io, &asked.ask);
        return switch (err) {
            error.Canceled => error.Canceled,
            error.Timeout => error.TimedOut,
        };
    };
    return switch (try copy(arena, got.*)) {
        .result => |result| .{ .result = result },
        .failure => |failure| .{ .failure = failure },
        .too_long => error.TooLong,
        .malformed => error.Malformed,
        .out_of_memory => error.OutOfMemory,
        .closed => error.Closed,
    };
}

/// A request `ask` waits for.
const Asked = struct {
    ask: Ask,
    /// What its answer is kept on: written by the task that answers, before
    /// `got` is set.
    arena: std.heap.ArenaAllocator,
    heard: ?*Heard,
    got: aegis.Signal(Answer) = .{},

    fn answered(a: *Ask, io: Io, answer: Answer) void {
        const asked: *Asked = @alignCast(@fieldParentPtr("ask", a));
        if (asked.heard) |h| h.heardFn(h, io, answer);
        const kept = copy(asked.arena.allocator(), answer) catch .out_of_memory;
        aegis.assert.invariant(asked.got.set(io, kept), "an ask is answered once");
    }

    /// Whether the other side was sent it whole.
    fn send(asked: *Asked, io: Io, p: *Peer, message: []const u8) bool {
        p.beginWritten(io, &asked.ask, message) catch |err| {
            switch (err) {
                // Nothing answers what the other side cannot read. An answer
                // that came first stands.
                error.Closed => _ = asked.got.set(io, .closed),
                error.OutOfMemory => _ = asked.got.set(io, .out_of_memory),
                // Only the task that waits cancels this one.
                error.Canceled => {},
            }
            return false;
        };
        return true;
    }
};

/// `answer` on `arena`.
fn copy(arena: Allocator, answer: Answer) Allocator.Error!Answer {
    return switch (answer) {
        .result => |result| .{ .result = try arena.dupe(u8, result) },
        .failure => |f| .{ .failure = .{
            .id = if (f.id) |id| try copyId(arena, id) else null,
            .code = f.code,
            .message = try arena.dupe(u8, f.message),
            .data = if (f.data) |data| try arena.dupe(u8, data) else null,
        } },
        .too_long => .too_long,
        .malformed => .malformed,
        .out_of_memory => .out_of_memory,
        .closed => .closed,
    };
}

/// The notice that the request `id` is given up; empty where the protocol has
/// none, or for an id too long for `buffer`.
fn cancelNotice(p: *const Peer, buffer: *[notice_bytes]u8, id: jsonrpc.Id) []const u8 {
    const c = p.options.cancel orelse return "";
    var named: [notice_bytes]u8 = undefined;
    var params: Writer = .fixed(&named);
    params.writeByte('{') catch return "";
    strand.json.writeString(&params, c.member, .refuse) catch return "";
    params.writeByte(':') catch return "";
    id.write(&params) catch return "";
    params.writeByte('}') catch return "";
    var w: Writer = .fixed(buffer);
    jsonrpc.writeNotification(&w, .{ .method = c.method, .params = params.buffered() }, .{ .version = p.options.version.write }) catch return "";
    return w.buffered();
}

/// A request, or a notification where `id` is null, with `params` as JSON,
/// left out for `null`.
fn writeCall(p: *const Peer, out: *Writer.Allocating, id: ?jsonrpc.Id, method: []const u8, params: anytype) (Allocator.Error || ValueError)!void {
    const options: jsonrpc.WriteOptions = .{ .version = p.options.version.write };
    const w = &out.writer;
    (if (id) |known|
        jsonrpc.writeRequest(w, .{ .id = known, .method = method, .params = null }, options)
    else
        jsonrpc.writeNotification(w, .{ .method = method, .params = null }, options)) catch return error.OutOfMemory;
    if (@TypeOf(params) == @TypeOf(null)) return;
    // The params go in before the brace that ends the message: they are
    // written once, however long.
    out.shrinkRetainingCapacity(out.written().len - 1);
    w.writeAll(",\"params\":") catch return error.OutOfMemory;
    // No deeper than is read, this message's own object counted: the sender
    // learns here what the other side could only refuse, or pass over.
    try p.writeValue(w, params, limitsFor(p.options.message).depth - 1);
    w.writeByte('}') catch return error.OutOfMemory;
}

fn writeResult(p: *const Peer, w: *Writer, id: jsonrpc.Id, result: anytype) (Allocator.Error || ValueError)!void {
    jsonrpc.beginResult(w, id, .{ .version = p.options.version.write }) catch return error.OutOfMemory;
    // Deeper than this side reads, as another reader may: the most a value that
    // holds itself is written.
    try p.writeValue(w, result, 512);
    jsonrpc.endResult(w) catch return error.OutOfMemory;
}

/// `value` as JSON, its absent optionals left out. An empty literal is `{}`,
/// which strand takes for an empty array, and a `void` is null. Beside `depth`
/// no limit holds it: how much the other side reads is its own to say.
fn writeValue(p: *const Peer, w: *Writer, value: anytype, depth: usize) (Allocator.Error || ValueError)!void {
    const T = @TypeOf(value);
    if (T == @TypeOf(null) or T == void) return w.writeAll("null") catch return error.OutOfMemory;
    if (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".field_names.len == 0) return w.writeAll("{}") catch return error.OutOfMemory;
    var limits = limitsFor(.fromRaw(std.math.maxInt(u32)));
    limits.depth = depth;
    const options: strand.json.WriteOptions = .{ .gpa = p.gpa, .nulls = .omit, .limits = limits };
    (if (comptime described.isDescribed(T))
        strand.json.write(w, described.Value.of(&value), options)
    else
        strand.json.write(w, value, options)) catch |err| return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        else => error.NotJson,
    };
}
