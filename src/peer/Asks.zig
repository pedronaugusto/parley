//! The requests one side has sent and not had answered: a table that an answer
//! finds its request in, whichever task reads it.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");

const Io = std.Io;
const jsonrpc = strand.jsonrpc;

/// A request sent, in the caller's memory until it is answered or given up,
/// where it does not move.
pub const Ask = struct {
    /// The caller's, or null for the conversation's next number, which is set
    /// here as the request is sent. A conversation uses one of the two.
    id: ?jsonrpc.Id = null,
    /// Called once, on the task that reads, after everything read before the
    /// answer was handed on. Short, and under the table's lock: it takes no
    /// ask and gives none up. The ask's memory may go once `Asks.remove`
    /// has returned, not before.
    answeredFn: *const fn (a: *Ask, io: Io, answer: Answer) void,
    /// Called once the request is written whole, before any other message is:
    /// the message to write right behind it, or null. On the task that sends
    /// it, with the turn to write, so it sends nothing itself. Its answer may
    /// have come already.
    sentFn: ?*const fn (a: *Ask, io: Io) ?[]const u8 = null,
    /// What tells the other side that the request is given up, a whole
    /// message, in place of `Peer.Options.cancel`'s notice: null for that. It
    /// lies still until the request is answered or given up.
    notice: ?[]const u8 = null,
    /// Private: its place in the table, and whether it is there.
    node: std.DoublyLinkedList.Node = .{},
    waiting: bool = false,

    fn of(node: *std.DoublyLinkedList.Node) *Ask {
        return @alignCast(@fieldParentPtr("node", node));
    }
};

/// What came of a request, valid during the call that says it.
pub const Answer = union(enum) {
    /// JSON.
    result: []const u8,
    failure: jsonrpc.Failure,
    /// The answer came and was longer than a message may be.
    too_long,
    /// It came and is none: both a result and an error, neither, no version,
    /// or past a limit.
    malformed,
    /// It came, or may have, and there was no memory for it.
    out_of_memory,
    /// The conversation ended first.
    closed,
};

/// The asks waiting. Its own lock is held for a few instructions at a time,
/// and never while anything waits.
pub const Asks = struct {
    /// Private.
    held: aegis.BlockingGuarded(Table) = .init(.{}),

    const Table = struct {
        list: std.DoublyLinkedList = .{},
        /// Nothing more is answered.
        closed: bool = false,
        next: i64 = 1,

        fn find(t: *Table, id: jsonrpc.Id) ?*Ask {
            var node = t.list.first;
            while (node) |n| : (node = n.next) {
                const a = Ask.of(n);
                if (a.id) |its| if (its.eql(id)) return a;
            }
            return null;
        }

        /// Its place is free before it is told, and it is told once.
        fn tell(t: *Table, io: Io, a: *Ask, answer: Answer) void {
            t.list.remove(&a.node);
            a.waiting = false;
            a.answeredFn(a, io, answer);
        }
    };

    /// The next id of the conversation's own: 1, 2 and on.
    pub fn number(a: *Asks, io: Io) jsonrpc.Id {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        const n = held.value().next;
        held.value().next = n + 1;
        return .{ .integer = n };
    }

    /// `ask`, whose id is set, waits from here. `Closed`: nothing is answered
    /// any more, and it does not.
    pub fn add(a: *Asks, io: Io, ask: *Ask) error{Closed}!void {
        aegis.assert.invariant(ask.id != null, "an ask has its id before it waits");
        aegis.assert.invariant(!ask.waiting, "an ask waits once at a time");
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        const table = held.value();
        if (table.closed) return error.Closed;
        table.list.append(&ask.node);
        ask.waiting = true;
    }

    /// Once this returns, `answeredFn` is not called any more, nor running.
    /// False: it was called, or the ask never waited.
    pub fn remove(a: *Asks, io: Io, ask: *Ask) bool {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        if (!ask.waiting) return false;
        held.value().list.remove(&ask.node);
        ask.waiting = false;
        return true;
    }

    /// How many wait.
    pub fn count(a: *Asks, io: Io) usize {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        return held.value().list.len();
    }

    /// Whether an ask with this id waits.
    pub fn awaits(a: *Asks, io: Io, id: jsonrpc.Id) bool {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        return held.value().find(id) != null;
    }

    /// Gives `answer` to the ask with this id, which waits no more. False:
    /// none does.
    pub fn settle(a: *Asks, io: Io, id: jsonrpc.Id, answer: Answer) bool {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        const table = held.value();
        const ask = table.find(id) orelse return false;
        table.tell(io, ask, answer);
        return true;
    }

    /// Gives `answer` to every ask waiting.
    pub fn settleAll(a: *Asks, io: Io, answer: Answer) void {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        const table = held.value();
        while (table.list.first) |node| table.tell(io, Ask.of(node), answer);
    }

    /// Nothing is answered any more: every ask waiting is told `.closed`, and
    /// `add` takes no other.
    pub fn close(a: *Asks, io: Io) void {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        const table = held.value();
        table.closed = true;
        while (table.list.first) |node| table.tell(io, Ask.of(node), .closed);
    }

    /// Shows each ask to `matches` until it returns true, under the lock: how
    /// what comes for a request before its answer finds it.
    pub fn visit(a: *Asks, io: Io, context: anytype, comptime matches: fn (@TypeOf(context), *Ask) bool) void {
        var held = a.held.acquireUncancelable(io);
        defer held.deinit(io);
        var node = held.value().list.first;
        while (node) |n| {
            node = n.next;
            if (matches(context, Ask.of(n))) return;
        }
    }
};
