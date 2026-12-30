//! What an agent said in one session and the program has not read yet, in the
//! order it was said, and how many bytes it holds.
const Queue = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");

const Allocator = std.mem.Allocator;

list: std.DoublyLinkedList = .{},
/// What all of it holds.
size: Size = .fromRaw(0),

pub const Size = aegis.units.Bytes(u64);

/// A permission request, by a number used once on a connection.
pub const AskId = enum(u64) { _ };
/// A prompt, by a number used once on a connection.
pub const Ticket = enum(u64) { _ };

/// How a conversation with an agent ended.
pub const End = enum {
    /// The program ended it here.
    closed,
    /// The agent did: its output is at its end, as when its process is.
    gone,
    /// It had a prompt to answer and said nothing for too long.
    silent,
    /// Too many lines in a row were no messages.
    nonsense,
};

/// What an item says, where its bytes do not.
pub const What = union(enum) {
    update: Keeps,
    /// A setting was agreed to.
    settings,
    /// The session is open again, and its past is told.
    opened,
    /// It was not opened, and nothing more comes.
    unopened: Unopened,
    permission: AskId,
    withdrawn: AskId,
    settled: Settled,

    /// What of an update is kept beside the queue, as the last of its kind.
    pub const Keeps = enum { nothing, options, mode, commands, usage };

    pub const Settled = struct {
        ticket: Ticket,
        how: How,
    };
    /// Why a session was not opened again.
    pub const Unopened = union(enum) {
        /// As `How.refused`.
        refused: strand.jsonrpc.Code,
        unheard,
        unanswered: End,
    };
    /// How a prompt ended.
    pub const How = union(enum) {
        /// `raw` is the answer.
        finished,
        /// `text` is what was said, and `raw` what came with it.
        refused: strand.jsonrpc.Code,
        /// The answer was longer than is read or none at all, or there was no
        /// memory for it.
        unheard,
        unanswered: End,
    };
};

/// One thing said. Its bytes are its own, on the allocator it was made with.
pub const Item = struct {
    /// Its place among all that came on the connection.
    number: u64 = 0,
    /// The session it was said in: the queue's, or a child of it.
    session: []const u8,
    /// JSON, as it came; empty where there is none.
    raw: []const u8,
    text: []const u8 = "",
    /// The session a subagent's update names.
    child: []const u8 = "",
    /// Bytes held for it elsewhere.
    beside: usize = 0,
    what: What,
    node: std.DoublyLinkedList.Node = .{},

    pub fn create(gpa: Allocator, session: []const u8, raw: []const u8, what: What) Allocator.Error!*Item {
        const item = try gpa.create(Item);
        errdefer gpa.destroy(item);
        const named = try gpa.dupe(u8, session);
        errdefer gpa.free(named);
        item.* = .{ .session = named, .raw = try gpa.dupe(u8, raw), .what = what };
        return item;
    }

    /// `text` and `raw` are what `failure` says, once: both were empty.
    pub fn fail(item: *Item, gpa: Allocator, failure: strand.jsonrpc.Failure) Allocator.Error!void {
        const data = try gpa.dupe(u8, failure.data orelse "");
        errdefer gpa.free(data);
        item.text = try gpa.dupe(u8, failure.message);
        item.raw = data;
    }

    pub fn destroy(item: *Item, gpa: Allocator) void {
        gpa.free(item.session);
        gpa.free(item.raw);
        gpa.free(item.text);
        gpa.free(item.child);
        gpa.destroy(item);
    }

    /// What it holds. It does not change while it is in a queue.
    pub fn size(item: *const Item) Size {
        const bytes: u64 = @sizeOf(Item) + item.session.len + item.raw.len + item.text.len + item.child.len + item.beside;
        return .fromRaw(bytes);
    }

    pub fn of(node: *std.DoublyLinkedList.Node) *Item {
        return @alignCast(@fieldParentPtr("node", node));
    }
};

pub fn append(q: *Queue, item: *Item) void {
    q.list.append(&item.node);
    q.size = plus(q.size, item.size());
}

/// The next to be read, which stays.
pub fn first(q: *const Queue) ?*Item {
    return Item.of(q.list.first orelse return null);
}

/// `item`, which is in it, is the caller's.
pub fn remove(q: *Queue, item: *Item) void {
    q.list.remove(&item.node);
    q.size = minus(q.size, item.size());
}

/// The first in it, the caller's; null for an empty one.
pub fn pop(q: *Queue) ?*Item {
    const item = q.first() orelse return null;
    q.remove(item);
    return item;
}

pub fn plus(a: Size, b: Size) Size {
    return a.add(b) catch aegis.assert.never("what is held in memory is counted in 64 bits");
}

pub fn minus(a: Size, b: Size) Size {
    return a.sub(b) catch aegis.assert.never("what is taken out was put in");
}
