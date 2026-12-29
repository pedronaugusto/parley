//! The notifications a server sends, read once for whoever they are for: the
//! request whose progress it is, the subscription it belongs to, or the
//! client.
const std = @import("std");
const strand = @import("strand");
const types = @import("types.zig");
const wire = @import("wire.zig");
const meta = @import("meta.zig");
const subscriptions = @import("subscriptions.zig");

const Allocator = std.mem.Allocator;
const Raw = strand.json.Raw;

/// One notification: what it says, and the `subscriptions/listen` it is on.
/// Its text points into the notification or onto the arena it was read with.
pub const Notice = struct {
    /// The id of the `subscriptions/listen` request (2026-07-28); null for
    /// one on no subscription.
    subscription: ?wire.Id = null,
    what: What,
};

pub const What = union(enum) {
    /// How far a request is.
    progress: Progress,
    /// What a subscription was granted.
    acknowledged: types.SubscriptionFilter,
    /// A list changed: `.tools`, `.prompts` or `.resources`.
    list: subscriptions.Kind,
    /// The resource at this URI was updated.
    updated: []const u8,
    /// The status of the task with this id changed.
    task: []const u8,
    /// The server ends what it was asked for with this request.
    canceled: wire.Id,
    log: Log,
    /// One MCP does not name, or names for no one here.
    other,
};

/// `notifications/progress`.
pub const Progress = struct {
    token: types.Token,
    report: Report,

    /// Whether it is of the request `id`, whose id is its token.
    pub fn isOf(p: Progress, id: wire.Id) bool {
        return switch (p.token) {
            .integer => |n| id.eql(.{ .integer = n }),
            .string => |s| id.eql(.{ .string = s }),
        };
    }
};

/// How far a request is.
pub const Report = struct {
    /// More than the report before it had.
    progress: f64,
    total: ?f64 = null,
    message: ?[]const u8 = null,
};

/// `notifications/message`: a line of the server's log.
pub const Log = struct {
    level: types.LoggingLevel,
    logger: ?[]const u8 = null,
    data: Raw = .null,
};

/// The method that says the list `kind` changed.
pub fn listChanged(kind: subscriptions.Kind) []const u8 {
    return switch (kind) {
        .tools => wire.notifications.tools_changed,
        .prompts => wire.notifications.prompts_changed,
        .resources => wire.notifications.resources_changed,
        .resource, .task => wire.notifications.updated,
    };
}

/// What `n` says, read within `limits` (`wire.limitsFor` the message limit);
/// null for one whose params are not what the schema says, which is passed
/// over.
pub fn read(arena: Allocator, n: wire.Notification, limits: strand.core.Limits) Allocator.Error!?Notice {
    const what = try readWhat(arena, n, limits) orelse return null;
    return .{ .subscription = try subscriptionOf(arena, n.params, limits), .what = what };
}

fn readWhat(arena: Allocator, n: wire.Notification, limits: strand.core.Limits) Allocator.Error!?What {
    for ([_]subscriptions.Kind{ .tools, .prompts, .resources }) |kind| {
        if (std.mem.eql(u8, n.method, listChanged(kind))) return .{ .list = kind };
    }
    if (std.mem.eql(u8, n.method, wire.notifications.progress)) {
        const Said = struct { progressToken: types.Token, progress: f64, total: ?f64 = null, message: ?[]const u8 = null };
        const p = try parse(Said, arena, n.params, limits) orelse return null;
        return .{ .progress = .{ .token = p.progressToken, .report = .{ .progress = p.progress, .total = p.total, .message = p.message } } };
    }
    if (std.mem.eql(u8, n.method, wire.notifications.updated)) {
        const p = try parse(struct { uri: []const u8 }, arena, n.params, limits) orelse return null;
        return .{ .updated = p.uri };
    }
    if (std.mem.eql(u8, n.method, wire.notifications.log)) {
        return .{ .log = try parse(Log, arena, n.params, limits) orelse return null };
    }
    if (std.mem.eql(u8, n.method, wire.notifications.acknowledged)) {
        const p = try parse(types.ListenParams, arena, n.params, limits) orelse return null;
        return .{ .acknowledged = p.notifications };
    }
    if (std.mem.eql(u8, n.method, wire.notifications.task)) {
        const p = try parse(types.TaskParams, arena, n.params, limits) orelse return null;
        return .{ .task = p.task_id };
    }
    if (std.mem.eql(u8, n.method, wire.notifications.canceled)) {
        return .{ .canceled = try canceled(arena, n.params, limits) orelse return null };
    }
    return .other;
}

/// The request the params of a `notifications/cancelled` name, on `arena`;
/// null where they name none.
pub fn canceled(arena: Allocator, params: ?[]const u8, limits: strand.core.Limits) Allocator.Error!?wire.Id {
    const p = try parse(types.CancelledParams, arena, params, limits) orelse return null;
    return readId(arena, p.request_id.bytes, limits);
}

/// `_meta`'s subscription id, null where there is none.
fn subscriptionOf(arena: Allocator, params: ?[]const u8, limits: strand.core.Limits) Allocator.Error!?wire.Id {
    const Tagged = struct {
        _meta: ?struct { @"io.modelcontextprotocol/subscriptionId": ?Raw = null } = null,
    };
    comptime std.debug.assert(std.mem.eql(u8, meta.subscription_id, "io.modelcontextprotocol/subscriptionId"));
    const p = try parse(Tagged, arena, params, limits) orelse return null;
    const m = p._meta orelse return null;
    return readId(arena, (m.@"io.modelcontextprotocol/subscriptionId" orelse return null).bytes, limits);
}

fn readId(arena: Allocator, bytes: []const u8, limits: strand.core.Limits) Allocator.Error!?wire.Id {
    return wire.idFrom(arena, bytes, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // What is no id names no request.
        error.Invalid => null,
    };
}

fn parse(comptime T: type, arena: Allocator, bytes: ?[]const u8, limits: strand.core.Limits) Allocator.Error!?T {
    return strand.json.parseLeaky(T, arena, bytes orelse "{}", types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => null,
    };
}

const testing = std.testing;
const expect = @import("shakedown").expect;

fn readTest(arena: Allocator, method: []const u8, params: ?[]const u8) !?Notice {
    return read(arena, .{ .method = method, .params = params }, wire.limitsFor(wire.default_message));
}

test "each notification is read for what it says and the subscription it is on" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const progress = (try readTest(a, "notifications/progress", "{\"progressToken\":7,\"progress\":0.5,\"total\":2,\"message\":\"half\"}")).?;
    try expect.equal(@as(i64, 7), progress.what.progress.token.integer);
    try expect.equal(@as(f64, 0.5), progress.what.progress.report.progress);
    try expect.equal(@as(?f64, 2), progress.what.progress.report.total);
    try testing.expectEqualStrings("half", progress.what.progress.report.message.?);
    try testing.expect(progress.subscription == null);

    const tagged = (try readTest(a, "notifications/tools/list_changed", "{\"_meta\":{\"io.modelcontextprotocol/subscriptionId\":\"s1\"}}")).?;
    try expect.equal(subscriptions.Kind.tools, tagged.what.list);
    try testing.expectEqualStrings("s1", tagged.subscription.?.string);

    const updated = (try readTest(a, "notifications/resources/updated", "{\"_meta\":{\"io.modelcontextprotocol/subscriptionId\":3},\"uri\":\"file:///a\"}")).?;
    try testing.expectEqualStrings("file:///a", updated.what.updated);
    try expect.equal(@as(i64, 3), updated.subscription.?.integer);

    const line = (try readTest(a, "notifications/message", "{\"level\":\"warning\",\"logger\":\"db\",\"data\":{\"slow\":true}}")).?;
    try expect.equal(types.LoggingLevel.warning, line.what.log.level);
    try testing.expectEqualStrings("{\"slow\":true}", line.what.log.data.bytes);

    const granted = (try readTest(a, "notifications/subscriptions/acknowledged", "{\"notifications\":{\"toolsListChanged\":true}}")).?;
    try expect.equal(@as(?bool, true), granted.what.acknowledged.tools_list_changed);
    try expect.equal(@as(i64, 4), (try readTest(a, "notifications/cancelled", "{\"requestId\":4}")).?.what.canceled.integer);
    try testing.expectEqualStrings("t1", (try readTest(a, "notifications/tasks", "{\"taskId\":\"t1\",\"status\":\"working\"}")).?.what.task);
    try testing.expect((try readTest(a, "notifications/com.example/tick", null)).?.what == .other);
}

test "a notification that is not what the schema says is passed over, one without memory is not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expect(try readTest(a, "notifications/progress", "{\"progress\":1}") == null);
    try testing.expect(try readTest(a, "notifications/progress", "{\"progressToken\":true,\"progress\":1}") == null);
    try testing.expect(try readTest(a, "notifications/resources/updated", null) == null);
    try testing.expect(try readTest(a, "notifications/message", "[]") == null);
    try testing.expect(try readTest(a, "notifications/cancelled", "{\"requestId\":{}}") == null);
    try expect.failure(error.OutOfMemory, readTest(testing.failing_allocator, "notifications/resources/updated", "{\"uri\":\"a\\u0062\"}"));
}
