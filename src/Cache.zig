//! The answers a client keeps (2026-07-28's caching hint): each as long as
//! its server said it is fresh, by its method and params, dropped when the
//! server says what it holds changed. It is off unless a client is given
//! `Limits`.
const Cache = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("types.zig");
const notice = @import("notice.zig");
const subscriptions = @import("subscriptions.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;

/// A time on the clock answers age by, which counts the time a machine
/// sleeps too: a server's hint does.
const Instant = aegis.units.Instant(.boot, .nanosecond, i96);
const Span = aegis.units.Duration(.nanosecond, i96);
const Size = aegis.units.Bytes(usize);

gpa: Allocator,
limits: Limits,
/// Private: what is kept.
held: aegis.BlockingGuarded(Held) = .init(.{}),

/// How much is kept, and how long.
pub const Limits = struct {
    /// Answers kept at once; one more puts out the least recently used.
    entries: u32 = 256,
    /// The bytes they may come to, their keys included.
    bytes: aegis.units.Bytes(u32) = .literal("16MiB"),
    /// The longest an answer is kept, whatever its server says.
    longest: Io.Duration = .fromSeconds(60 * 60),
};

/// Which answers may be kept: those MCP and its skills extension give a
/// caching hint, all of them reads. A hint on any other is not one.
const cacheable = [_][]const u8{
    "tools/list",               "prompts/list", "resources/list", "resources/templates/list", "resources/read",
    "resources/directory/read", "skills/list",  "skills/get",
};

const Entry = struct {
    /// The method, a NUL, then the params, then the answer, in one
    /// allocation; and the URI the params name, where they name one.
    bytes: []u8,
    key_len: usize,
    method_len: usize,
    uri: ?[]u8,
    /// Until when it is fresh.
    until: Instant,
    /// When it was used last, in the cache's own count.
    used: u32,

    fn key(e: *const Entry) []const u8 {
        return e.bytes[0..e.key_len];
    }

    fn method(e: *const Entry) []const u8 {
        return e.bytes[0..e.method_len];
    }

    fn size(e: *const Entry) Size {
        const named = if (e.uri) |uri| uri.len else 0;
        return Size.fromRaw(e.bytes.len).add(.fromRaw(named)) catch aegis.assert.never("two allocations are no more than memory");
    }

    fn free(e: *const Entry, gpa: Allocator) void {
        gpa.free(e.bytes);
        if (e.uri) |uri| gpa.free(uri);
    }
};

const Held = struct {
    entries: std.ArrayList(Entry) = .empty,
    /// The bytes of them all.
    size: Size = .fromRaw(0),
    /// Counts the uses, which orders them.
    uses: u32 = 0,
    /// Counts the changes the server told of: an answer asked for before
    /// one may be older than it.
    changes: u32 = 0,

    fn find(h: *Held, method: []const u8, params: []const u8) ?usize {
        for (h.entries.items, 0..) |*e, i| {
            const k = e.key();
            if (k.len == method.len + 1 + params.len and std.mem.eql(u8, e.method(), method) and std.mem.eql(u8, k[method.len + 1 ..], params)) return i;
        }
        return null;
    }

    fn removeAt(h: *Held, gpa: Allocator, i: usize) void {
        const e = h.entries.swapRemove(i);
        h.size = h.size.sub(e.size()) catch aegis.assert.never("an entry held is counted");
        e.free(gpa);
    }

    /// The size with `more` held too.
    fn with(h: *const Held, more: Size) Size {
        return h.size.add(more) catch aegis.assert.never("what is in memory is no more than memory");
    }

    /// The one used longest ago: the count wraps, so ages are compared, not
    /// the counts.
    fn oldest(h: *const Held) usize {
        var at: usize = 0;
        for (h.entries.items, 0..) |*e, i| {
            if (h.uses -% e.used > h.uses -% h.entries.items[at].used) at = i;
        }
        return at;
    }
};

fn now(io: Io) Instant {
    return .fromTimestampClamped(Io.Clock.boot.now(io), .exact);
}

pub fn init(gpa: Allocator, limits: Limits) Cache {
    return .{ .gpa = gpa, .limits = limits };
}

/// Frees all of it, and leaves it empty.
pub fn deinit(c: *Cache) void {
    const h = c.held.teardown();
    for (h.entries.items) |*e| e.free(c.gpa);
    h.entries.deinit(c.gpa);
    h.* = .{};
}

/// Whether an answer to `method` may be kept at all.
pub fn takes(method: []const u8) bool {
    return for (cacheable) |m| {
        if (std.mem.eql(u8, m, method)) break true;
    } else false;
}

/// The fresh answer to `method` with `params`, on `arena`, or null and, in
/// `asked`, what `keep` is given with the answer the server is asked for.
pub fn get(c: *Cache, io: Io, arena: Allocator, method: []const u8, params: []const u8, asked: *u32) (Allocator.Error || Io.Cancelable)!?[]const u8 {
    var guard = try c.held.acquire(io);
    defer guard.deinit(io);
    const h = guard.value();
    asked.* = h.changes;
    const i = h.find(method, params) orelse return null;
    const e = &h.entries.items[i];
    if (now(io).compare(e.until) != .lt) {
        h.removeAt(c.gpa, i);
        return null;
    }
    h.uses +%= 1;
    e.used = h.uses;
    return try arena.dupe(u8, e.bytes[e.key_len..]);
}

/// Keeps `answer`, where its hint says it is fresh for a while and nothing
/// changed since `asked`. One there is no room or no memory for is not
/// kept: nothing is wrong with the answer.
pub fn keep(c: *Cache, io: Io, scratch: Allocator, method: []const u8, params: []const u8, answer: []const u8, asked: u32, limits: strand.core.Limits) void {
    const Hint = struct { ttlMs: ?u64 = null };
    const hint: Hint = strand.json.parseLeaky(Hint, scratch, answer, types.readOptions(limits)) catch |err| switch (err) {
        // A hint that does not read, or that there is no memory to read, is
        // none.
        else => .{},
    };
    const ttl = hint.ttlMs orelse return;
    if (ttl == 0) return;
    const said: Span = .fromIoDuration(aegis.units.Duration(.millisecond, u64).fromRaw(ttl).toIoDuration(), .exact);
    const longest: Span = .fromIoDuration(aegis.units.clampSpan(c.limits.longest), .exact);
    const fresh = if (said.compare(longest) == .lt) said else longest;
    const made: ?Entry = c.entryOf(scratch, method, params, answer, limits) catch |err| switch (err) {
        error.OutOfMemory => null,
    };
    const entry = made orelse return;
    var guard = c.held.acquireUncancelable(io);
    defer guard.deinit(io);
    const h = guard.value();
    const room = c.limits.bytes.convert(usize);
    if (h.changes != asked or c.limits.entries == 0 or entry.size().compare(room) == .gt) return entry.free(c.gpa);
    if (h.find(method, params)) |i| h.removeAt(c.gpa, i);
    while (h.entries.items.len >= c.limits.entries or h.with(entry.size()).compare(room) == .gt) h.removeAt(c.gpa, h.oldest());
    h.entries.ensureUnusedCapacity(c.gpa, 1) catch return entry.free(c.gpa);
    h.uses +%= 1;
    var kept = entry;
    kept.used = h.uses;
    kept.until = now(io).saturatingAdd(fresh);
    h.size = h.with(kept.size());
    h.entries.appendAssumeCapacity(kept);
}

fn entryOf(c: *Cache, scratch: Allocator, method: []const u8, params: []const u8, answer: []const u8, limits: strand.core.Limits) Allocator.Error!Entry {
    const bytes = try std.mem.concat(c.gpa, u8, &.{ method, "\x00", params, answer });
    errdefer c.gpa.free(bytes);
    const Named = struct { uri: ?[]const u8 = null };
    const named: Named = strand.json.parseLeaky(Named, scratch, params, types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => .{},
    };
    return .{
        .bytes = bytes,
        .method_len = method.len,
        .key_len = method.len + 1 + params.len,
        .uri = if (named.uri) |uri| try c.gpa.dupe(u8, uri) else null,
        .until = .epoch,
        .used = 0,
    };
}

/// Drops what the server says changed: a list with every page of it, a
/// resource with what lies under it and what it lies in, and with any
/// resource the entries of skills, which name their files by digest.
pub fn hear(c: *Cache, io: Io, said: notice.What) void {
    switch (said) {
        .list, .updated => {},
        else => return,
    }
    var guard = c.held.acquireUncancelable(io);
    defer guard.deinit(io);
    const h = guard.value();
    h.changes +%= 1;
    var i: usize = 0;
    while (i < h.entries.items.len) {
        const e = &h.entries.items[i];
        const stale = switch (said) {
            .list => |kind| isOf(e.method(), kind),
            .updated => |uri| isOf(e.method(), .resource) or if (e.uri) |u| subscriptions.covers(u, uri) or subscriptions.covers(uri, u) else false,
            else => false,
        };
        if (stale) h.removeAt(c.gpa, i) else i += 1;
    }
}

/// Whether `method` lists what `kind` is a change of. A skill is resources.
fn isOf(method: []const u8, kind: subscriptions.Kind) bool {
    const methods: []const []const u8 = switch (kind) {
        .tools => &.{"tools/list"},
        .prompts => &.{"prompts/list"},
        .resources => &.{ "resources/list", "resources/templates/list", "resources/directory/read", "skills/list", "skills/get" },
        .resource => &.{ "skills/list", "skills/get" },
        .task => &.{},
    };
    return for (methods) |m| {
        if (std.mem.eql(u8, m, method)) break true;
    } else false;
}

/// Drops every answer to `method`, or all there are where it is null; one
/// asked for before is not kept after.
pub fn drop(c: *Cache, io: Io, method: ?[]const u8) void {
    var guard = c.held.acquireUncancelable(io);
    defer guard.deinit(io);
    const h = guard.value();
    h.changes +%= 1;
    var i: usize = 0;
    while (i < h.entries.items.len) {
        const wanted = if (method) |m| std.mem.eql(u8, h.entries.items[i].method(), m) else true;
        if (wanted) h.removeAt(c.gpa, i) else i += 1;
    }
}

const testing = std.testing;
const expect = @import("shakedown").expect;

const Bench = struct {
    cache: Cache,
    arena: std.heap.ArenaAllocator,

    fn put(b: *Bench, method: []const u8, params: []const u8, answer: []const u8) !void {
        var asked: u32 = 0;
        _ = try b.cache.get(testing.io, b.arena.allocator(), method, params, &asked);
        b.cache.keep(testing.io, b.arena.allocator(), method, params, answer, asked, .{});
    }

    fn has(b: *Bench, method: []const u8, params: []const u8) !bool {
        var asked: u32 = 0;
        return try b.cache.get(testing.io, b.arena.allocator(), method, params, &asked) != null;
    }

    fn deinit(b: *Bench) void {
        b.cache.deinit();
        b.arena.deinit();
    }
};

fn bench(limits: Limits) Bench {
    return .{ .cache = .init(testing.allocator, limits), .arena = .init(testing.allocator) };
}

const hour = "{\"ttlMs\":3600000,\"tools\":[]}";

test "an answer is kept only by its hint, its method and its params" {
    var b = bench(.{});
    defer b.deinit();
    try b.put("tools/list", "{}", hour);
    try testing.expect(try b.has("tools/list", "{}"));
    try testing.expect(!try b.has("tools/list", "{\"cursor\":\"2\"}"));
    try testing.expect(!try b.has("prompts/list", "{}"));
    for ([_][]const u8{ "{}", "{\"ttlMs\":0}", "{\"ttlMs\":-5}", "{\"ttlMs\":\"9\"}", "[]" }) |answer| {
        try b.put("prompts/list", "{}", answer);
        try testing.expect(!try b.has("prompts/list", "{}"));
    }
    // The longest there is does not overflow the clock.
    try b.put("prompts/list", "{}", "{\"ttlMs\":18446744073709551615}");
    try testing.expect(try b.has("prompts/list", "{}"));
    try testing.expect(takes("resources/read"));
    try testing.expect(!takes("tools/call"));
}

test "an answer past its time is not given" {
    var b = bench(.{ .longest = .zero });
    defer b.deinit();
    try b.put("tools/list", "{}", hour);
    try testing.expect(!try b.has("tools/list", "{}"));
}

test "a change drops what it names, and keeps out what was asked for before it" {
    const io = testing.io;
    var b = bench(.{});
    defer b.deinit();
    try b.put("tools/list", "{}", hour);
    try b.put("resources/list", "{}", hour);
    try b.put("resources/read", "{\"uri\":\"file:///a\"}", hour);
    try b.put("resources/read", "{\"uri\":\"file:///a/b\"}", hour);
    try b.put("resources/read", "{\"uri\":\"file:///z\"}", hour);
    try b.put("skills/get", "{\"uri\":\"skill://s/SKILL.md\"}", hour);
    b.cache.hear(io, .{ .updated = "file:///a" });
    // An entry holds the digests of files whose URIs its own does not cover.
    try testing.expect(!try b.has("skills/get", "{\"uri\":\"skill://s/SKILL.md\"}"));
    try testing.expect(!try b.has("resources/read", "{\"uri\":\"file:///a\"}"));
    try testing.expect(!try b.has("resources/read", "{\"uri\":\"file:///a/b\"}"));
    try testing.expect(try b.has("resources/read", "{\"uri\":\"file:///z\"}"));
    b.cache.hear(io, .{ .list = .tools });
    try testing.expect(!try b.has("tools/list", "{}"));
    try testing.expect(try b.has("resources/list", "{}"));

    var asked: u32 = 0;
    _ = try b.cache.get(io, b.arena.allocator(), "tools/list", "{}", &asked);
    b.cache.hear(io, .{ .list = .tools });
    b.cache.keep(io, b.arena.allocator(), "tools/list", "{}", hour, asked, .{});
    try testing.expect(!try b.has("tools/list", "{}"));
    b.cache.drop(io, null);
    try testing.expect(!try b.has("resources/list", "{}"));
}

test "a full cache puts out the least recently used, and takes nothing larger than it" {
    var b = bench(.{ .entries = 2, .bytes = .fromRaw(200) });
    defer b.deinit();
    try b.put("tools/list", "{\"cursor\":\"1\"}", hour);
    try b.put("tools/list", "{\"cursor\":\"2\"}", hour);
    try testing.expect(try b.has("tools/list", "{\"cursor\":\"1\"}"));
    try b.put("tools/list", "{\"cursor\":\"3\"}", hour);
    try testing.expect(try b.has("tools/list", "{\"cursor\":\"1\"}"));
    try testing.expect(!try b.has("tools/list", "{\"cursor\":\"2\"}"));
    const large = "{\"ttlMs\":3600000,\"tools\":[\"" ++ @as([200]u8, @splat('t')) ++ "\"]}";
    try b.put("prompts/list", "{}", large);
    try testing.expect(!try b.has("prompts/list", "{}"));
    try testing.expect(try b.has("tools/list", "{\"cursor\":\"3\"}"));
}

test "a cache without memory keeps nothing, and fails nothing" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for (0..3) |index| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        var c: Cache = .init(failing.allocator(), .{});
        defer c.deinit();
        c.keep(io, arena.allocator(), "resources/read", "{\"uri\":\"file:///a\"}", hour, 0, .{});
        var asked: u32 = 0;
        try testing.expect(try c.get(io, arena.allocator(), "resources/read", "{\"uri\":\"file:///a\"}", &asked) == null);
        try expect.equal(@as(u32, 0), asked);
    }
}
