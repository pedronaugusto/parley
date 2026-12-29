//! A client's subscription (`Client.subscribe`): what the server said it will
//! send, and what changed since the program last asked. It is the same
//! listener a server's streams are made of, marked here by the server's
//! notifications: a flag per list and per watched resource, so a flood of
//! them holds no more memory than one.
//!
//! `Client.unsubscribe` ends it and frees it.
const Subscription = @This();

const std = @import("std");
const aegis = @import("aegis");
const types = @import("types.zig");
const notice = @import("notice.zig");
const subscriptions = @import("subscriptions.zig");
const wire = @import("wire.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;

/// What the server will send, of what was asked: a kind it does not serve,
/// or a resource it does not let the client watch, is left out. Set once
/// `Client.subscribe` returns, and never changed after.
agreed: types.SubscriptionFilter = .{},
/// Private: what `agreed` names, and what was asked, for its life.
arena: std.heap.ArenaAllocator,
gpa: Allocator,
asked: types.SubscriptionFilter,
/// Private: room for the names agreed to, as many as were asked.
uris: [][]const u8,
ids: [][]const u8,
/// Private: what is pending, and whether it is over.
listener: subscriptions.Listener,
/// Private: set once the server answered: with what it agreed to, or with
/// nothing, where there is no subscription.
granted: aegis.Signal(bool) = .init(),
ending: aegis.Signal(End) = .init(),
/// Private: the task whose request the subscription is (2026-07-28).
running: ?Io.Future(void) = null,
/// Private: how that request failed, before it was granted.
refusal: ?Refusal = null,
/// Private: the changes seen, to wait past.
seen: u32 = 0,

/// Why a subscription ended. `closed`: the server ended it, having said all
/// it had to. `lost`: the connection ended, or the request failed: what
/// changed since is not known.
pub const End = enum { closed, lost };

/// Private: a request refused before anything was granted.
pub const Refusal = struct { err: anyerror, code: wire.Code = .internal_error, message: []const u8 = "", data: ?[]const u8 = null };

/// What changed: the lists to fetch again, and the watched resources and
/// tasks, by the names they were asked for by. One change of a part of a
/// resource is a change of the resource watched.
pub const Changes = struct {
    tools: bool = false,
    prompts: bool = false,
    resources: bool = false,
    updated: []const []const u8 = &.{},
    tasks: []const []const u8 = &.{},
};

/// Private: `Client.subscribe`'s, of what `asked` names, copied.
pub fn create(gpa: Allocator, io: Io, asked: types.SubscriptionFilter) (Allocator.Error || Io.Cancelable)!*Subscription {
    const s = try gpa.create(Subscription);
    errdefer gpa.destroy(s);
    s.* = .{ .gpa = gpa, .arena = .init(gpa), .asked = asked, .uris = &.{}, .ids = &.{}, .listener = .{ .lists = .empty } };
    errdefer s.arena.deinit();
    errdefer s.listener.deinit(gpa);
    if (asked.tools_list_changed orelse false) s.listener.lists.insert(.tools);
    if (asked.prompts_list_changed orelse false) s.listener.lists.insert(.prompts);
    if (asked.resources_list_changed orelse false) s.listener.lists.insert(.resources);
    s.asked.resource_subscriptions = try s.watchAll(io, .resource, asked.resource_subscriptions);
    s.asked.task_ids = try s.watchAll(io, .task, asked.task_ids);
    const arena = s.arena.allocator();
    s.uris = try arena.alloc([]const u8, if (asked.resource_subscriptions) |uris| uris.len else 0);
    s.ids = try arena.alloc([]const u8, if (asked.task_ids) |ids| ids.len else 0);
    return s;
}

fn watchAll(s: *Subscription, io: Io, which: subscriptions.Watch, names: ?[]const []const u8) (Allocator.Error || Io.Cancelable)!?[]const []const u8 {
    const given = names orelse return null;
    const kept = try s.arena.allocator().alloc([]const u8, given.len);
    for (given, kept) |name, *k| {
        k.* = try s.arena.allocator().dupe(u8, name);
        s.listener.watch(io, s.gpa, which, name, std.math.maxInt(usize)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            error.TooMany => aegis.assert.never("no list of names is longer than a usize counts"),
        };
    }
    return kept;
}

/// Private: `Client.unsubscribe`'s, once nothing marks it.
pub fn destroy(s: *Subscription) void {
    const gpa = s.gpa;
    s.listener.deinit(gpa);
    s.arena.deinit();
    gpa.destroy(s);
}

/// What changed since the last call, its names on `arena`: waits until
/// something did, and returns null once the subscription is over and all it
/// said is taken (`end` says why). `TimedOut`: nothing changed within
/// `timeout`. One task at a time asks. Nothing said before the subscription
/// began is told, so a program that keeps a list fetches it after
/// `Client.subscribe` returns.
pub fn next(s: *Subscription, io: Io, arena: Allocator, timeout: Io.Timeout) (Allocator.Error || Io.Cancelable || error{TimedOut})!?Changes {
    const deadline = aegis.units.clampTimeout(timeout).toDeadline(io);
    while (true) {
        // Asked first: a change comes before the end, never after it.
        const over = s.listener.over(io);
        if (try s.listener.take(io, arena)) |taken| return .{
            .tools = taken.lists.contains(.tools),
            .prompts = taken.lists.contains(.prompts),
            .resources = taken.lists.contains(.resources),
            .updated = taken.resources,
            .tasks = taken.tasks,
        };
        if (over) return null;
        s.seen = try s.listener.wait(io, s.seen, deadline) orelse return error.TimedOut;
    }
}

/// Why it ended, or null while it has not. A session's ends with its
/// connection, `lost`.
pub fn end(s: *Subscription, io: Io) ?End {
    if (s.ending.get()) |why| return why.*;
    return if (s.listener.closed(io)) .lost else null;
}

/// Private: what a notification on its stream says. Nothing before the
/// server's acknowledgment is heard, and nothing of a kind not asked for.
pub fn hear(s: *Subscription, io: Io, said: notice.What) void {
    switch (said) {
        .acknowledged => |given| {
            // The first stands.
            if (s.granted.get() == null) s.grant(io, given);
            return;
        },
        .canceled => return s.finish(io, .closed),
        else => {},
    }
    if (s.granted.get() == null) return;
    switch (said) {
        .list => |kind| s.listener.listChanged(io, kind),
        .updated => |uri| s.listener.changed(io, .resource, uri, .above),
        .task => |id| s.listener.changed(io, .task, id, .itself),
        .progress, .acknowledged, .canceled, .log, .other => {},
    }
}

/// Private: the server serves `given` of what was asked. By one task alone:
/// the one that reads the server, or `Client.subscribe`'s in a session.
pub fn grant(s: *Subscription, io: Io, given: types.SubscriptionFilter) void {
    s.agreed = .{
        .tools_list_changed = both(s.asked.tools_list_changed, given.tools_list_changed),
        .prompts_list_changed = both(s.asked.prompts_list_changed, given.prompts_list_changed),
        .resources_list_changed = both(s.asked.resources_list_changed, given.resources_list_changed),
        .resource_subscriptions = among(s.uris, s.asked.resource_subscriptions, given.resource_subscriptions),
        .task_ids = among(s.ids, s.asked.task_ids, given.task_ids),
    };
    // The request's failure sets it too, where it comes first.
    _ = s.granted.set(io, true);
}

fn both(asked: ?bool, given: ?bool) ?bool {
    return if ((asked orelse false) and (given orelse false)) true else null;
}

/// The names of `asked` that are in `given`, in `room`, which is as long.
fn among(room: [][]const u8, asked: ?[]const []const u8, given: ?[]const []const u8) ?[]const []const u8 {
    const names = asked orelse return null;
    var n: usize = 0;
    for (names) |name| for (given orelse &.{}) |g| if (std.mem.eql(u8, name, g)) {
        room[n] = name;
        n += 1;
        break;
    };
    return room[0..n];
}

/// Private: it is over: what is pending is still taken, and then `next` is
/// null.
pub fn finish(s: *Subscription, io: Io, why: End) void {
    // The first says why: a server that ended it closes the stream after.
    _ = s.ending.set(io, why);
    s.listener.finish(io);
    // Where nothing was granted, no one waits for it any longer.
    _ = s.granted.set(io, false);
}

/// Private: the request failed. Kept for `Client.subscribe`, its text on the
/// subscription's own memory, where nothing was granted yet.
pub fn fail(s: *Subscription, io: Io, refusal: Refusal) void {
    if (s.granted.get() == null) {
        const a = s.arena.allocator();
        s.refusal = kept: {
            var r = refusal;
            r.message = a.dupe(u8, refusal.message) catch break :kept .{ .err = error.OutOfMemory };
            if (refusal.data) |d| r.data = a.dupe(u8, d) catch break :kept .{ .err = error.OutOfMemory };
            break :kept r;
        };
    }
    s.finish(io, .lost);
}

const testing = std.testing;
const expect = @import("shakedown").expect;

test "a subscription tells what it was granted, each change once, then its end" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try create(testing.allocator, io, .{
        .tools_list_changed = true,
        .prompts_list_changed = true,
        .resource_subscriptions = &.{ "file:///a", "file:///b" },
    });
    defer s.destroy();
    // Before the acknowledgment nothing is heard.
    s.hear(io, .{ .list = .tools });
    s.hear(io, .{ .acknowledged = .{ .tools_list_changed = true, .resources_list_changed = true, .resource_subscriptions = &.{ "file:///z", "file:///b" } } });
    s.hear(io, .{ .acknowledged = .{} });
    try expect.equal(@as(?bool, true), s.agreed.tools_list_changed);
    try expect.equal(@as(?bool, null), s.agreed.prompts_list_changed);
    try expect.equal(@as(?bool, null), s.agreed.resources_list_changed);
    try expect.equal(@as(usize, 1), s.agreed.resource_subscriptions.?.len);
    try testing.expectEqualStrings("file:///b", s.agreed.resource_subscriptions.?[0]);
    try expect.failure(error.TimedOut, s.next(io, a, .{ .duration = .{ .raw = .fromMilliseconds(1), .clock = .awake } }));

    for (0..1000) |_| s.hear(io, .{ .list = .tools });
    s.hear(io, .{ .list = .resources });
    s.hear(io, .{ .updated = "file:///b/part" });
    s.hear(io, .{ .updated = "file:///elsewhere" });
    s.finish(io, .closed);
    s.finish(io, .lost);
    const changes = (try s.next(io, a, .none)).?;
    try testing.expect(changes.tools);
    try testing.expect(!changes.resources);
    try expect.equal(@as(usize, 1), changes.updated.len);
    try testing.expectEqualStrings("file:///b", changes.updated[0]);
    try testing.expect(try s.next(io, a, .none) == null);
    try testing.expect(try s.next(io, a, .none) == null);
    try expect.equal(@as(?End, .closed), s.end(io));
}

test "a subscription without memory is none, and leaks none" {
    const io = testing.io;
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        const s = create(failing.allocator(), io, .{ .resource_subscriptions = &.{ "a", "b" }, .task_ids = &.{"t"} }) catch |err| {
            try expect.equal(error.OutOfMemory, err);
            continue;
        };
        s.destroy();
        break;
    }
}
