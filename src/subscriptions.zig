//! Change notifications: the open `subscriptions/listen` streams (and a
//! legacy session's stream, which is one more listener), each with the kinds
//! it asked for, and the changes waiting for it. A server's streams write
//! what a listener has pending; a client's subscription hands it to the
//! application.
//!
//! A change never queues: each listener keeps a flag per kind of list and
//! one bit per resource it watches, set by whoever changes something and
//! cleared by the listener's own task as it writes. Every one of these
//! notifications means "fetch again", so ten changes before a slow reader
//! catches up are rightly one notification, and a listener costs the same
//! however many changes it misses.
//!
//! A stream ends by an explicit act, never by canceling its task: the server
//! closing (`Hub.close`, answered `complete`), or the stream's owner ending it
//! (`Listener.end`, `End.end`: the client canceled the request, its input
//! ended, its session was deleted), each seen by the stream's next wait, after
//! which its task returns on its own: with nothing to answer
//! (`error.Closed`), never with `error.Canceled`.
const std = @import("std");
const expect = @import("shakedown").expect;
const aegis = @import("aegis");

const Io = std.Io;
const Allocator = std.mem.Allocator;

/// The kinds of change a listener can ask for.
pub const Kind = enum(u3) {
    tools,
    prompts,
    resources,
    /// A watched resource was updated (its bit says which).
    resource,
    /// A watched task's status changed (its bit says which).
    task,
};

/// What a listener watches one by one, by name: resources by URI, tasks by
/// id.
pub const Watch = enum { resource, task };

/// The locks here, in the order one is taken while another is held: a
/// stream's end, or the hub, before a listener.
const Locks = aegis.Order(&.{
    .{ .name = "end" },
    .{ .name = "hub" },
    .{ .name = "listener", .after = &.{ 0, 1 } },
});

/// The names a listener watches of one kind, and which changed.
const Watched = struct {
    names: std.ArrayList([]const u8) = .empty,
    /// One per name: changed and not yet written.
    changed: std.ArrayList(bool) = .empty,

    /// The names that changed, as copies on `arena`.
    fn copyChanged(w: *const Watched, arena: Allocator) Allocator.Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (w.changed.items, w.names.items) |changed, name| if (changed) try out.append(arena, try arena.dupe(u8, name));
        return out.items;
    }

    fn deinit(w: *Watched, gpa: Allocator) void {
        for (w.names.items) |n| gpa.free(n);
        w.names.deinit(gpa);
        w.changed.deinit(gpa);
    }
};

/// What `Listener.take` takes.
pub const Taken = struct {
    lists: std.EnumSet(Kind),
    /// The watched URIs updated, and the watched tasks changed.
    resources: []const []const u8,
    tasks: []const []const u8,
};

/// Which watched names a change of one tells: itself, or also those it lies
/// under, as an update may name a part of the resource that is watched
/// (2026-07-28, `notifications/resources/updated`).
pub const Reach = enum { itself, above };

/// Whether `uri` is `watched`, or lies under it: past a `/`, a `?` or a `#`.
pub fn covers(watched: []const u8, uri: []const u8) bool {
    if (!std.mem.startsWith(u8, uri, watched)) return false;
    if (uri.len == watched.len) return true;
    if (std.mem.endsWith(u8, watched, "/")) return true;
    return std.mem.findScalar(u8, "/?#", uri[watched.len]) != null;
}

/// One open stream.
pub const Listener = struct {
    /// The kinds of list change asked for.
    lists: std.EnumSet(Kind),
    /// Private: what changed and is not yet written, and whether the
    /// stream is over.
    state: Locks.Ordered(aegis.BlockingGuarded(State), 2) = .init(.init(.{})),
    /// Private: signaled by every change, for the stream's task.
    changes: aegis.Condition = .init(),

    const State = struct {
        /// The resources and the tasks watched, as given. A legacy session
        /// adds to the resources.
        watched: std.EnumArray(Watch, Watched) = .initFill(.{}),
        /// Bumped by every change: what the stream's task waits past.
        version: u32 = 0,
        /// Kinds changed and not yet written.
        pending: std.EnumSet(Kind) = .empty,
        /// Set by `end`: the stream's task returns at its next wait.
        ended: bool = false,
        /// Set by the request's `End`: this stream's client left. A
        /// session's next stream, on the same listener, starts without it.
        left: bool = false,
        /// Set when the server closes (`Hub.close`).
        closed: bool = false,

        fn bump(st: *State) void {
            st.version +%= 1;
        }
    };

    /// Ends the stream: its task sees it at its next wait and returns,
    /// writing nothing more. Safe from any task, before the stream starts
    /// too, and more than once.
    pub fn end(l: *Listener, io: Io) void {
        var order: Locks.Context = .{};
        var held = l.state.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const st = held.value();
        st.ended = true;
        st.bump();
        l.changes.signal(io);
    }

    /// The stream's request began or ended (`End`): ends this stream alone,
    /// and a listener kept past it, a session's, may stream again.
    fn setLeft(l: *Listener, io: Io, order: *Locks.Context, left: bool) void {
        var held = l.state.acquireOrderedUncancelable(io, order);
        defer held.deinit(io);
        const st = held.value();
        st.left = left;
        if (!left) return;
        st.bump();
        l.changes.signal(io);
    }

    /// The server closed: the stream's task writes what is pending and
    /// returns.
    fn close(l: *Listener, io: Io, order: *Locks.Context) void {
        var held = l.state.acquireOrderedUncancelable(io, order);
        defer held.deinit(io);
        const st = held.value();
        st.closed = true;
        st.bump();
        l.changes.signal(io);
    }

    /// Whether the stream's owner ended it (`end`, `End.end`).
    pub fn ended(l: *Listener, io: Io) bool {
        var order: Locks.Context = .{};
        var held = l.state.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const st = held.value();
        return st.ended or st.left;
    }

    /// Whether the server closed (`Hub.close`).
    pub fn closed(l: *Listener, io: Io) bool {
        var order: Locks.Context = .{};
        var held = l.state.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        return held.value().closed;
    }

    /// Whether the stream is over: ended by its owner, or its server closed.
    pub fn over(l: *Listener, io: Io) bool {
        var order: Locks.Context = .{};
        var held = l.state.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const st = held.value();
        return st.ended or st.left or st.closed;
    }

    /// `kind` changed; `st` is the listener's state, held.
    fn mark(l: *Listener, io: Io, st: *State, kind: Kind) void {
        st.pending.insert(kind);
        st.bump();
        l.changes.signal(io);
    }

    /// Waits until something changed since `seen`, the stream is over
    /// (`over`), `timeout` passes (null), or the task is canceled. Returns
    /// the version seen, to wait past next time.
    pub fn wait(l: *Listener, io: Io, seen: u32, timeout: Io.Timeout) Io.Cancelable!?u32 {
        const deadline = timeout.toDeadline(io);
        var order: Locks.Context = .{};
        var held = try l.state.acquireOrdered(io, &order);
        defer held.deinit(io);
        while (true) {
            const st = held.value();
            if (st.version != seen or st.ended or st.left or st.closed) return st.version;
            held.wait(&l.changes, io, deadline) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                error.Timeout => return null,
                error.WaiterLimit => unreachable, // unreachable: one task waits on a listener, its stream's
            };
        }
    }

    /// What changed since the last call, cleared, the names as copies on
    /// `arena`; null when nothing did. `OutOfMemory`: nothing is cleared,
    /// and the next call has it all.
    pub fn take(l: *Listener, io: Io, arena: Allocator) (Allocator.Error || Io.Cancelable)!?Taken {
        var order: Locks.Context = .{};
        var held = try l.state.acquireOrdered(io, &order);
        defer held.deinit(io);
        const st = held.value();
        if (st.pending.count() == 0) return null;
        const taken: Taken = .{
            .lists = st.pending,
            .resources = try st.watched.getPtr(.resource).copyChanged(arena),
            .tasks = try st.watched.getPtr(.task).copyChanged(arena),
        };
        st.pending = .empty;
        for (&st.watched.values) |*w| @memset(w.changed.items, false);
        return taken;
    }

    /// Whether `name` is watched.
    fn watches(l: *Listener, io: Io, order: *Locks.Context, which: Watch, name: []const u8) bool {
        var held = l.state.acquireOrderedUncancelable(io, order);
        defer held.deinit(io);
        return for (held.value().watched.getPtr(which).names.items) |n| {
            if (std.mem.eql(u8, n, name)) break true;
        } else false;
    }

    /// The list `kind` changed, where the listener asked for it.
    pub fn listChanged(l: *Listener, io: Io, kind: Kind) void {
        var order: Locks.Context = .{};
        l.markList(io, &order, kind);
    }

    fn markList(l: *Listener, io: Io, order: *Locks.Context, kind: Kind) void {
        aegis.assert.invariant(kind != .resource and kind != .task, "a resource's update and a task's change name what changed");
        if (!l.lists.contains(kind)) return;
        var held = l.state.acquireOrderedUncancelable(io, order);
        defer held.deinit(io);
        l.mark(io, held.value(), kind);
    }

    /// The resource or task `name` changed, where the listener watches it.
    pub fn changed(l: *Listener, io: Io, which: Watch, name: []const u8, reach: Reach) void {
        var order: Locks.Context = .{};
        l.markName(io, &order, which, name, reach);
    }

    fn markName(l: *Listener, io: Io, order: *Locks.Context, which: Watch, name: []const u8, reach: Reach) void {
        var held = l.state.acquireOrderedUncancelable(io, order);
        defer held.deinit(io);
        const st = held.value();
        const w = st.watched.getPtr(which);
        for (w.names.items, w.changed.items) |n, *flag| {
            const reached = switch (reach) {
                .itself => std.mem.eql(u8, n, name),
                .above => covers(n, name),
            };
            if (!reached) continue;
            flag.* = true;
            l.mark(io, st, switch (which) {
                .resource => .resource,
                .task => .task,
            });
        }
    }

    /// The other side ended the stream: what is pending is still taken,
    /// and then it is over.
    pub fn finish(l: *Listener, io: Io) void {
        var order: Locks.Context = .{};
        l.close(io, &order);
    }

    /// Watches `name` too (for resources, also a legacy
    /// `resources/subscribe`), up to `max` of its kind.
    pub fn watch(l: *Listener, io: Io, gpa: Allocator, which: Watch, name: []const u8, max: usize) (Allocator.Error || Io.Cancelable || error{TooMany})!void {
        var order: Locks.Context = .{};
        var held = try l.state.acquireOrdered(io, &order);
        defer held.deinit(io);
        const w = held.value().watched.getPtr(which);
        for (w.names.items) |n| if (std.mem.eql(u8, n, name)) return;
        if (w.names.items.len >= max) return error.TooMany;
        try w.names.ensureUnusedCapacity(gpa, 1);
        try w.changed.ensureUnusedCapacity(gpa, 1);
        w.names.appendAssumeCapacity(try gpa.dupe(u8, name));
        w.changed.appendAssumeCapacity(false);
    }

    /// Stops watching `name` (a legacy `resources/unsubscribe`).
    pub fn unwatch(l: *Listener, io: Io, gpa: Allocator, which: Watch, name: []const u8) Io.Cancelable!void {
        var order: Locks.Context = .{};
        var held = try l.state.acquireOrdered(io, &order);
        defer held.deinit(io);
        const w = held.value().watched.getPtr(which);
        for (w.names.items, 0..) |n, i| if (std.mem.eql(u8, n, name)) {
            gpa.free(n);
            _ = w.names.orderedRemove(i);
            _ = w.changed.orderedRemove(i);
            return;
        };
    }

    pub fn deinit(l: *Listener, gpa: Allocator) void {
        for (&l.state.teardown().watched.values) |*w| w.deinit(gpa);
    }
};

/// The end of one request's stream, held by the transport that carries the
/// request (`Sink.end`): the client's cancellation, or its input ending,
/// ends the stream through it whether or not the stream has started. A
/// stream started after its end returns at once.
pub const End = struct {
    /// Private: whether it ended, and the stream's listener once started.
    held: Locks.Ordered(aegis.BlockingGuarded(Ending), 0) = .init(.init(.{})),

    const Ending = struct {
        ended: bool = false,
        listener: ?*Listener = null,
    };

    /// Ends the request's stream, now or as it starts: its task returns on
    /// its own, so the caller awaits it rather than canceling it.
    pub fn end(e: *End, io: Io) void {
        var order: Locks.Context = .{};
        var held = e.held.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const ending = held.value();
        ending.ended = true;
        if (ending.listener) |l| l.setLeft(io, &order, true);
    }

    /// The stream's listener, from its start to `detach`; false, attaching
    /// nothing, when the request was ended before it started.
    pub fn attach(e: *End, io: Io, l: *Listener) bool {
        var order: Locks.Context = .{};
        var held = e.held.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const ending = held.value();
        if (ending.ended) return false;
        l.setLeft(io, &order, false);
        ending.listener = l;
        return true;
    }

    pub fn detach(e: *End, io: Io) void {
        var order: Locks.Context = .{};
        var held = e.held.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        held.value().listener = null;
    }
};

/// Every open listener of a server, or of a client's session. Its lock comes before a listener's.
pub const Hub = struct {
    listeners: Locks.Ordered(aegis.BlockingGuarded(Listeners), 1) = .init(.init(.{})),

    const Listeners = struct {
        list: std.ArrayList(*Listener) = .empty,
        /// Set when the server closes: every listener's task ends its
        /// stream, one added after too.
        closed: bool = false,
    };

    pub const AddError = Allocator.Error || Io.Cancelable || error{TooMany};

    /// Registers `l`, which the caller keeps until `remove`.
    pub fn add(h: *Hub, io: Io, gpa: Allocator, l: *Listener, max: usize) AddError!void {
        var order: Locks.Context = .{};
        var held = try h.listeners.acquireOrdered(io, &order);
        defer held.deinit(io);
        const ls = held.value();
        if (ls.list.items.len >= max) return error.TooMany;
        try ls.list.append(gpa, l);
        if (ls.closed) l.close(io, &order);
    }

    pub fn remove(h: *Hub, io: Io, l: *Listener) void {
        var order: Locks.Context = .{};
        var held = h.listeners.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const list = &held.value().list;
        for (list.items, 0..) |x, i| if (x == l) {
            _ = list.swapRemove(i);
            return;
        };
    }

    /// A list changed: every listener that asked for `kind` learns it.
    pub fn listChanged(h: *Hub, io: Io, kind: Kind) void {
        var order: Locks.Context = .{};
        var held = h.listeners.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        for (held.value().list.items) |l| l.markList(io, &order, kind);
    }

    /// The resource or task `name` changed: every listener watching it
    /// learns it.
    pub fn changed(h: *Hub, io: Io, which: Watch, name: []const u8, reach: Reach) void {
        var order: Locks.Context = .{};
        var held = h.listeners.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        for (held.value().list.items) |l| l.markName(io, &order, which, name, reach);
    }

    /// Whether a listener watches `name`.
    pub fn watches(h: *Hub, io: Io, which: Watch, name: []const u8) bool {
        var order: Locks.Context = .{};
        var held = h.listeners.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        return for (held.value().list.items) |l| {
            if (l.watches(io, &order, which, name)) break true;
        } else false;
    }

    /// Takes listeners that stream, after a `close`: those closed stay so.
    pub fn open(h: *Hub, io: Io) void {
        var order: Locks.Context = .{};
        var held = h.listeners.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        held.value().closed = false;
    }

    /// Ends every stream: each listener's task sees it closed and returns.
    pub fn close(h: *Hub, io: Io) void {
        var order: Locks.Context = .{};
        var held = h.listeners.acquireOrderedUncancelable(io, &order);
        defer held.deinit(io);
        const ls = held.value();
        ls.closed = true;
        for (ls.list.items) |l| l.close(io, &order);
    }

    pub fn deinit(h: *Hub, gpa: Allocator) void {
        h.listeners.teardown().list.deinit(gpa);
    }
};

test "a stream's end, before or after it starts, ends its wait" {
    const io = std.testing.io;
    var early: End = .{};
    early.end(io);
    var unstarted: Listener = .{ .lists = .empty };
    try std.testing.expect(!early.attach(io, &unstarted));

    var end: End = .{};
    var listener: Listener = .{ .lists = .empty };
    try std.testing.expect(end.attach(io, &listener));
    try expect.equal(@as(?u32, null), try listener.wait(io, 0, .{ .duration = .{ .raw = .fromMilliseconds(1), .clock = .awake } }));
    end.end(io);
    try std.testing.expect(listener.over(io));
    try std.testing.expect(try listener.wait(io, 0, .none) != null);
    end.detach(io);

    // The listener's next stream is its own; one its owner ended has none.
    var next: End = .{};
    try std.testing.expect(next.attach(io, &listener));
    try std.testing.expect(!listener.over(io));
    listener.end(io);
    next.detach(io);
    var last: End = .{};
    try std.testing.expect(last.attach(io, &listener));
    try std.testing.expect(listener.over(io));
    last.detach(io);
}

test "what a listener takes is all that changed, once, and kept where memory runs out" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var hub: Hub = .{};
    defer hub.deinit(gpa);
    var l: Listener = .{ .lists = .initOne(.tools) };
    defer l.deinit(gpa);
    try l.watch(io, gpa, .resource, "file:///a", 2);
    try l.watch(io, gpa, .resource, "file:///b", 2);
    try expect.failure(error.TooMany, l.watch(io, gpa, .resource, "file:///c", 2));
    try hub.add(io, gpa, &l, 1);
    defer hub.remove(io, &l);
    try std.testing.expect(try l.take(io, arena.allocator()) == null);
    hub.listChanged(io, .tools);
    hub.listChanged(io, .tools);
    hub.listChanged(io, .prompts);
    hub.changed(io, .resource, "file:///a/part", .itself);
    hub.changed(io, .resource, "file:///b/part", .above);
    try expect.failure(error.OutOfMemory, l.take(io, std.testing.failing_allocator));
    const taken = (try l.take(io, arena.allocator())).?;
    try std.testing.expect(taken.lists.contains(.tools));
    try std.testing.expect(!taken.lists.contains(.prompts));
    try expect.equal(@as(usize, 1), taken.resources.len);
    try std.testing.expectEqualStrings("file:///b", taken.resources[0]);
    try std.testing.expect(try l.take(io, arena.allocator()) == null);
    try std.testing.expect(hub.watches(io, .resource, "file:///a"));
    try std.testing.expect(!hub.watches(io, .task, "file:///a"));
}

test "a resource covers itself and what lies under it" {
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "file:///a", "file:///a", true },
        .{ "file:///a", "file:///a/b", true },
        .{ "file:///a/", "file:///a/b", true },
        .{ "db://t", "db://t?row=1", true },
        .{ "db://t", "db://t#1", true },
        .{ "file:///a", "file:///ab", false },
        .{ "file:///a/b", "file:///a", false },
    }) |case| try expect.equal(case[2], covers(case[0], case[1]));
}
