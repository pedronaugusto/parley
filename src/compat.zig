//! The revisions before 2026-07-28, served above the stateless core: a
//! session opened by `initialize`, which holds what a 2026-07-28 request
//! carries in its `_meta` (the version, the client's capabilities and
//! identity, the log level), and the methods those revisions have that the
//! core does not (`initialize`, `ping`, `logging/setLevel`,
//! `resources/subscribe` and `unsubscribe`).
//!
//! Input a handler asks for is asked the way those revisions ask: as
//! requests from the server on the session's stream, whose answers the
//! session gathers and gives the handler on its next round. A handler is the
//! same in both eras.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("types.zig");
const wire = @import("wire.zig");
const meta = @import("meta.zig");
const subscriptions = @import("subscriptions.zig");
const Server = @import("Server.zig");
const Revision = @import("revision.zig").Revision;
const Context = @import("context.zig").Context;
const Sink = @import("context.zig").Sink;
const Gate = @import("context.zig").Gate;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// Where a session stands.
pub const Lifecycle = aegis.state.Machine(enum { awaiting, initializing, ready, closed }, enum { initialize, initialized, close }, .{
    .initial = .awaiting,
    .terminal = &.{.closed},
    .edges = &.{
        .{ .from = .awaiting, .on = .initialize, .to = .initializing },
        .{ .from = .initializing, .on = .initialized, .to = .ready },
        .{ .from = .awaiting, .on = .close, .to = .closed },
        .{ .from = .initializing, .on = .close, .to = .closed },
        .{ .from = .ready, .on = .close, .to = .closed },
    },
});

pub const Options = struct {
    /// How long the session waits for the client to answer a request of
    /// the server's (an elicitation the user is filling in).
    input_timeout: Io.Duration = .fromSeconds(10 * 60),
    /// Rounds of input one request may ask for.
    max_rounds: u8 = 8,
};

/// A batch's answers (2025-03-26 and 2024-11-05), gathered into the one array
/// they go out as, never longer than the server's message limit. Each element
/// that is answered is promised room for a refusal before the first runs; an
/// answer the rest leaves no room for is answered with that refusal.
pub const Answers = struct {
    gpa: Allocator,
    /// Private: `[` and the answers so far, comma separated, with room for
    /// the `]`.
    out: std.ArrayList(u8) = .empty,
    /// Private: where each answer ends in `out`.
    ends: std.ArrayList(usize) = .empty,
    /// Private: the bytes neither taken by an answer nor promised to one.
    left: usize,

    /// Why a batch `take` does not take is refused.
    pub const too_many = "the batch asks for more answers than fit in one message";

    /// What stands for an answer too long to join the others.
    const refusal: Server.Answer = .{ .failure = .{ .code = .internal_error, .message = "the batch's answers are too long together" } };

    pub fn init(gpa: Allocator, server: *const Server) Answers {
        return .{ .gpa = gpa, .left = @as(usize, server.options.limits.message.raw()) -| 1 };
    }

    pub fn deinit(a: *Answers) void {
        a.out.deinit(a.gpa);
        a.ends.deinit(a.gpa);
        a.* = undefined;
    }

    /// Promises each request and each refused element of `elements` its room.
    /// False: they do not all have it, and the batch is refused whole.
    pub fn take(a: *Answers, elements: []const wire.Element) bool {
        for (elements) |element| {
            const id: ?wire.Id = switch (element.read) {
                .refused => |f| f.id,
                .message => |message| if (message == .request) message.request.id else continue,
            };
            const room = promised(id);
            if (room > a.left) return false;
            a.left -= room;
        }
        return true;
    }

    /// The bracket or comma before the refusal of `id`, and the refusal.
    fn promised(id: ?wire.Id) usize {
        return 1 +| refusal.len(id);
    }

    /// The answer to the element `id` names, which `take` took; once for
    /// each. `OutOfMemory` leaves the answers as they were.
    pub fn add(a: *Answers, id: ?wire.Id, answer: Server.Answer) Allocator.Error!void {
        const kept = promised(id);
        const left = a.left + kept;
        const whole = 1 +| answer.len(id);
        const fits = whole <= left;
        const size = if (fits) whole else kept;
        try a.ends.ensureUnusedCapacity(a.gpa, 1);
        try a.out.ensureUnusedCapacity(a.gpa, size + 1);
        a.out.appendAssumeCapacity(if (a.out.items.len == 0) '[' else ',');
        var w: Writer = .fixed(a.out.unusedCapacitySlice()[0 .. size - 1]);
        (if (fits) answer else refusal).write(&w, id) catch aegis.assert.never("an answer was counted, and fits its length exactly");
        a.out.items.len += w.end;
        a.ends.appendAssumeCapacity(a.out.items.len);
        a.left = left - size;
    }

    /// The answers there are.
    pub fn count(a: *const Answers) usize {
        return a.ends.items.len;
    }

    /// One of them, by the order they were added in.
    pub fn at(a: *const Answers, i: usize) []const u8 {
        return a.out.items[(if (i == 0) 0 else a.ends.items[i - 1]) + 1 .. a.ends.items[i]];
    }

    /// All of them as one array, after the last is added; null where there
    /// is none, which is answered with nothing (JSON-RPC 2.0 §6: never an
    /// empty array).
    pub fn array(a: *Answers) ?[]const u8 {
        if (a.count() == 0) return null;
        a.out.appendAssumeCapacity(']');
        return a.out.items;
    }
};

/// One client's session: a stdio process, or an `Mcp-Session-Id`.
pub const Session = struct {
    gpa: Allocator,
    server: *Server,
    options: Options,
    /// Private: what the handshake set, and the server's requests waiting
    /// for their answers.
    held: aegis.BlockingGuarded(Held),
    /// The session's change stream: every list, and the resources the
    /// client subscribed to.
    listener: subscriptions.Listener,
    /// Private: the server's requests sent, which number the next.
    next_id: aegis.Atomic(Asked) = .init(.fromRaw(1)),
    /// Who opened the session, as the transport authenticated them; null
    /// where it did not (stdio). Every request on it is theirs: the
    /// transport sets it before the session is given a request, takes none
    /// on it from another, and keeps its bytes for the session's life.
    principal: ?[]const u8 = null,

    const Held = struct {
        /// What the handshake gave, kept for the session's life.
        arena: std.heap.ArenaAllocator,
        lifecycle: Lifecycle.Runtime(void) = .init({}),
        revision: Revision = Revision.latest_legacy,
        client: types.ClientCapabilities = .{},
        client_info: ?types.Implementation = null,
        log_level: ?types.LoggingLevel = null,
        outgoing: std.ArrayList(*Outgoing) = .empty,
        /// The client's requests `serve` is answering.
        running: std.ArrayList(*Running) = .empty,
        /// Nothing more comes from the client: none of its answers is
        /// waited for.
        ended: bool = false,
    };

    /// The server's requests to the client: one at a time, they never
    /// reach 2^64.
    const Asked = aegis.units.Count(enum { asked }, u64);

    pub fn init(gpa: Allocator, server: *Server, options: Options) Session {
        var lists: std.EnumSet(subscriptions.Kind) = .empty;
        lists.insert(.tools);
        lists.insert(.prompts);
        lists.insert(.resources);
        return .{ .gpa = gpa, .server = server, .options = options, .held = .init(.{ .arena = .init(gpa) }), .listener = .{ .id = null, .lists = lists } };
    }

    pub fn deinit(s: *Session) void {
        s.listener.deinit(s.gpa);
        const h = s.held.teardown();
        h.outgoing.deinit(s.gpa);
        h.running.deinit(s.gpa);
        h.arena.deinit();
    }

    /// Whether `initialize` has been answered.
    pub fn open(s: *Session, io: Io) bool {
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        return switch (guard.value().lifecycle.current()) {
            .initializing, .ready => true,
            .awaiting, .closed => false,
        };
    }

    /// The revision the session speaks: the session era's newest until
    /// `initialize` names one.
    pub fn revision(s: *Session, io: Io) Revision {
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        return guard.value().revision;
    }

    /// Answers a request of the session's era. `sink` takes what belongs
    /// to the request: its notifications, and the server's requests for
    /// input, whose answers come back through `deliver`.
    pub fn handle(s: *Session, io: Io, arena: Allocator, request: wire.Request, sink: Sink) Server.HandleError!Server.Reply {
        const methods = [_][]const u8{ "initialize", "ping", "logging/setLevel", "resources/subscribe", "resources/unsubscribe" };
        const index = for (methods, 0..) |name, i| {
            if (std.mem.eql(u8, request.method, name)) break i;
        } else null;
        if (index) |i| return switch (i) {
            0 => s.initialize(io, arena, request),
            1 => .{ .result = .{ .json = "{}" } },
            2 => s.setLevel(io, arena, request),
            3 => s.subscribe(io, arena, request, true),
            4 => s.subscribe(io, arena, request, false),
            else => unreachable,
        };
        if (!s.open(io)) return failure(.invalid_request, "the session is not initialized: send initialize first");
        if (std.mem.eql(u8, request.method, "server/discover") or std.mem.eql(u8, request.method, "subscriptions/listen"))
            return failure(.method_not_found, "Method not found");

        const m = meta.read(arena, request.params, s.server.jsonLimits()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => return failure(.invalid_params, "params or _meta are not what the schema says"),
        };
        const context = s.contextOf(io, m);
        var current = request;
        // What only the later revision's retry carries is not the session's
        // client's to give: input is asked of it here, and state kept.
        if (givesInput(request.params, s.server.jsonLimits())) current.params = try withInput(arena, s.server.jsonLimits(), request.params, null, null);
        // Wider than the most `max_rounds` allows, so one past it is counted too.
        var rounds: u16 = 0;
        while (true) {
            const reply = try s.server.handle(io, arena, current, &context, sink);
            const ir = switch (reply) {
                .input_required => |ir| ir,
                else => return reply,
            };
            rounds += 1;
            if (rounds > s.options.max_rounds) return failure(.internal_error, "the handler asked for input more rounds than the server allows");
            const responses = s.ask(io, arena, ir.requests, sink) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                error.Closed => return error.Closed,
                error.OutOfMemory => return error.OutOfMemory,
                error.Refused => return failure(.internal_error, "the client did not give the input the request needs"),
            };
            current.params = try withInput(arena, s.server.jsonLimits(), current.params, responses, ir.state);
        }
    }

    const Watched = union(enum) {
        done: Server.HandleError!Server.Reply,
        canceled: Io.Cancelable!void,
    };

    /// `handle`, until the client cancels the request (`cancel`): its
    /// handler is stopped then, seeing `error.Canceled`, and the request is
    /// `Closed`, with nothing to answer. A message it is sending goes out
    /// whole first: the stream may be shared with other requests. For a
    /// transport that keeps no requests of its own to cancel.
    pub fn serve(s: *Session, io: Io, arena: Allocator, request: wire.Request, sink: Sink) Server.HandleError!Server.Reply {
        var running: Running = .{ .id = request.id };
        {
            var guard = s.held.acquireUncancelable(io);
            defer guard.deinit(io);
            try guard.value().running.append(s.gpa, &running);
        }
        defer s.finished(io, &running);
        var gate: Gate = .{ .to = sink };
        var buffer: [2]Watched = undefined;
        var select: Io.Select(Watched) = .init(io, &buffer);
        // Both tasks have ended before the request's memory goes.
        defer select.cancelDiscard();
        select.concurrent(.done, handle, .{ s, io, arena, request, gate.sink() }) catch
            // No task to spare: answered here, and never stopped.
            return s.handle(io, arena, request, sink);
        select.concurrent(.canceled, Running.waitCancel, .{ &running, io }) catch {
            const outcome = try select.await();
            return outcome.done;
        };
        switch (try select.await()) {
            .done => |reply| return reply,
            .canceled => |waited| {
                try waited;
                try gate.shut(io);
                return error.Closed;
            },
        }
    }

    fn finished(s: *Session, io: Io, running: *Running) void {
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        const all = &guard.value().running;
        for (all.items, 0..) |r, i| if (r == running) {
            _ = all.swapRemove(i);
            return;
        };
    }

    /// `notifications/cancelled`: the request it names, if `serve` is
    /// answering it, is stopped. One it does not name, or one already
    /// answered, is passed over (cancellation §error handling).
    pub fn cancel(s: *Session, io: Io, arena: Allocator, params: ?[]const u8) Allocator.Error!void {
        const id = try canceledRequest(arena, s.server.jsonLimits(), params) orelse return;
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        // One canceled twice was stopped by the first.
        for (guard.value().running.items) |r| if (r.id.eql(id)) {
            _ = r.canceled.set(io, {});
        };
    }

    /// What a request with the `_meta` `m` is answered in: what the
    /// handshake gave, and its own.
    fn contextOf(s: *Session, io: Io, m: meta.Meta) Context {
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        const h = guard.value();
        return .{
            .revision = h.revision,
            .client = h.client,
            .client_info = h.client_info,
            .log_level = s.server.logLevel(h.log_level),
            .progress_token = m.progress_token,
            .meta = m.raw,
            .principal = s.principal,
        };
    }

    /// An answer from the client to one of the server's requests.
    pub fn deliver(s: *Session, io: Io, message: wire.Message) void {
        // A failure's result is null.
        const id: ?wire.Id, const result: ?[]const u8 = switch (message) {
            .result => |r| .{ r.id, r.result },
            .failure => |f| .{ f.id, null },
            else => return,
        };
        const n = switch (id orelse return) {
            .integer => |n| n,
            .string => return,
        };
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        for (guard.value().outgoing.items) |o| if (o.id == n and o.answer.get() == null) {
            // Copied on the session's allocator: the asking task owns its
            // arena, and is waiting. One that cannot be copied fails the
            // request for want of memory.
            const answer: Outcome = if (result) |bytes|
                (if (s.gpa.dupe(u8, bytes)) |copy| .{ .result = copy } else |_| .out_of_memory)
            else
                .{ .failure = "" };
            // Under the session's lock, the one place it is set: unset here.
            aegis.assert.invariant(o.answer.set(io, answer), "an answer is set under the session's lock, checked unset above");
            return;
        };
    }

    /// Whether `id` is one of the server's requests, not answered yet.
    pub fn awaits(s: *Session, io: Io, id: wire.Id) bool {
        const n = switch (id) {
            .integer => |n| n,
            .string => return false,
        };
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        return for (guard.value().outgoing.items) |o| {
            if (o.id == n and o.answer.get() == null) break true;
        } else false;
    }

    /// Ends the session, whose client is heard no more: `stream` returns at
    /// its next wait, now or as it starts, and a request waiting for the
    /// client's input fails, as if it had refused, now or as it asks.
    pub fn end(s: *Session, io: Io) void {
        s.listener.end(io);
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        const h = guard.value();
        h.ended = true;
        for (h.outgoing.items) |o| if (o.answer.get() == null) {
            aegis.assert.invariant(o.answer.set(io, .{ .failure = "" }), "an answer is set under the session's lock, checked unset above");
        };
    }

    /// Writes the session's list changes and resource updates to `sink`
    /// until the session ends (`end`), the transport ends the stream
    /// (`Sink.end`: its client left, and may open another) or the server
    /// closes. `Closed`: the stream is gone, or the server holds as many
    /// streams as it takes and this one ends at once.
    pub fn stream(s: *Session, io: Io, sink: Sink) Server.HandleError!void {
        s.server.hub.add(io, s.gpa, &s.listener, s.server.options.limits.listeners) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            error.TooMany => return error.Closed,
        };
        defer s.server.hub.remove(io, &s.listener);
        // Ended before it started: its client left already.
        if (sink.end) |e| if (!e.attach(io, &s.listener)) return;
        defer if (sink.end) |e| e.detach(io);
        const quiet: Io.Timeout = if (sink.keep_alive) |every| .{ .duration = .{ .raw = aegis.units.clampSpan(every), .clock = .awake } } else .none;
        var seen: u32 = 0;
        while (true) {
            seen = (s.listener.wait(io, seen, quiet) catch return error.Canceled) orelse {
                // Quiet for a while: a comment keeps the stream open, and a
                // stream the client left fails to take it.
                try sink.keepAlive(io);
                continue;
            };
            if (s.listener.over(io)) return;
            var turn: std.heap.ArenaAllocator = .init(s.gpa);
            defer turn.deinit();
            const a = turn.allocator();
            const changed = s.listener.takeLists(io);
            if (changed.contains(.tools)) try s.server.notify(io, a, sink, "notifications/tools/list_changed", .{}, "");
            if (changed.contains(.prompts)) try s.server.notify(io, a, sink, "notifications/prompts/list_changed", .{}, "");
            if (changed.contains(.resources)) try s.server.notify(io, a, sink, "notifications/resources/list_changed", .{}, "");
            if (changed.contains(.resource)) {
                const uris = s.listener.takeChanged(io, a, .resource) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Canceled => return error.Canceled,
                };
                for (uris) |uri| try s.server.notify(io, a, sink, "notifications/resources/updated", .{ .uri = uri }, "");
            }
        }
    }

    /// `notifications/initialized`: true when it ended the handshake, false
    /// for one outside it, which changes nothing.
    pub fn initialized(s: *Session, io: Io) bool {
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        _ = guard.value().lifecycle.step(.initialized) catch return false;
        return true;
    }

    fn initialize(s: *Session, io: Io, arena: Allocator, request: wire.Request) Server.HandleError!Server.Reply {
        const Params = struct {
            protocolVersion: []const u8,
            capabilities: types.ClientCapabilities = .{},
            clientInfo: ?types.Implementation = null,
        };
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        const h = guard.value();
        if (h.lifecycle.current() != .awaiting) return failure(.invalid_request, "the session is initialized already");
        const given = request.params orelse return failure(.invalid_params, "initialize has no params");
        // Read on the request's arena first: the session keeps nothing of
        // one it refuses.
        _ = strand.json.parseLeaky(Params, arena, given, types.readOptions(s.server.jsonLimits())) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return failure(.invalid_params, "initialize's params are not what the schema says"),
        };
        const p = kept: {
            // The arena holds the handshake alone, and none is held yet.
            errdefer _ = h.arena.reset(.free_all);
            const owned = h.arena.allocator();
            const params = try owned.dupe(u8, given);
            // Read once already: only memory can fail it.
            break :kept strand.json.parseLeaky(Params, owned, params, types.readOptions(s.server.jsonLimits())) catch return error.OutOfMemory;
        };
        // The client's version when this server speaks it; else the newest
        // of the session era, which the client may refuse.
        h.revision = if (Revision.named(p.protocolVersion)) |r| (if (r.stateless()) Revision.latest_legacy else r) else Revision.latest_legacy;
        h.client = p.capabilities;
        h.client_info = p.clientInfo;
        _ = h.lifecycle.step(.initialize) catch aegis.assert.never("the session awaits its handshake, checked above under its lock");
        var out: Writer.Allocating = .init(arena);
        const w = &out.writer;
        w.print("{{\"protocolVersion\":\"{s}\",\"capabilities\":", .{h.revision.text()}) catch return error.OutOfMemory;
        w.writeAll(try s.server.capabilitiesJson(io, arena)) catch return error.OutOfMemory;
        w.writeAll(",\"serverInfo\":") catch return error.OutOfMemory;
        strand.json.write(w, s.server.options.info, types.writeOptions(s.server.jsonLimits())) catch return error.OutOfMemory;
        if (s.server.options.instructions) |text| {
            w.writeAll(",\"instructions\":") catch return error.OutOfMemory;
            wire.writeString(w, text) catch return error.OutOfMemory;
        }
        w.writeByte('}') catch return error.OutOfMemory;
        return .{ .result = .{ .json = out.written() } };
    }

    fn setLevel(s: *Session, io: Io, arena: Allocator, request: wire.Request) Server.HandleError!Server.Reply {
        if (!s.server.options.logging) return failure(.method_not_found, "Method not found");
        const p = strand.json.parseLeaky(struct { level: types.LoggingLevel }, arena, request.params orelse "{}", types.readOptions(s.server.jsonLimits())) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return failure(.invalid_params, "level is not a logging level"),
        };
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        guard.value().log_level = p.level;
        return .{ .result = .{ .json = "{}" } };
    }

    fn subscribe(s: *Session, io: Io, arena: Allocator, request: wire.Request, on: bool) Server.HandleError!Server.Reply {
        const p = strand.json.parseLeaky(struct { uri: []const u8 }, arena, request.params orelse "{}", types.readOptions(s.server.jsonLimits())) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return failure(.invalid_params, "uri is missing"),
        };
        if (on) {
            const m = meta.read(arena, request.params, s.server.jsonLimits()) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Malformed => return failure(.invalid_params, "params or _meta are not what the schema says"),
            };
            const context = s.contextOf(io, m);
            if (!try s.server.mayRead(io, &context, p.uri)) return failure(wire.resource_not_found, "Resource not found");
            s.listener.watch(io, s.gpa, .resource, p.uri, s.server.options.limits.watched) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                error.TooMany => return failure(.invalid_params, "more resources than one session may watch"),
            };
        } else s.listener.unwatch(io, s.gpa, .resource, p.uri) catch return error.Canceled;
        return .{ .result = .{ .json = "{}" } };
    }

    /// `Closed`: the stream the requests go on is gone.
    const AskError = error{ Canceled, Closed, OutOfMemory, Refused };

    /// Sends each input request to the client and waits for every answer:
    /// the `inputResponses` object, keyed as the handler asked.
    fn ask(s: *Session, io: Io, arena: Allocator, requests: []const @import("Call.zig").Pending, sink: Sink) AskError![]const u8 {
        var pending: std.ArrayList(*Outgoing) = .empty;
        defer for (pending.items) |o| s.retire(io, o);
        // Each is retired once it is among the session's: nothing may fail
        // between the two.
        try pending.ensureTotalCapacity(arena, requests.len);
        for (requests) |r| {
            const o = try arena.create(Outgoing);
            o.* = .{ .id = s.next_id.fetchAddWrapping(.fromRaw(1), .monotonic).raw() };
            {
                var guard = s.held.acquireUncancelable(io);
                defer guard.deinit(io);
                if (guard.value().ended) return error.Refused;
                try guard.value().outgoing.append(s.gpa, o);
            }
            pending.appendAssumeCapacity(o);
            var out: Writer.Allocating = .init(arena);
            const w = &out.writer;
            w.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"method\":\"{s}\",\"params\":", .{ o.id, r.request.method() }) catch return error.OutOfMemory;
            writeParams(io, w, r.request, types.valueOptions(arena, s.server.jsonLimits())) catch return error.OutOfMemory;
            w.writeByte('}') catch return error.OutOfMemory;
            try sink.send(io, out.written());
        }
        var out: Writer.Allocating = .init(arena);
        const w = &out.writer;
        w.writeByte('{') catch return error.OutOfMemory;
        for (requests, pending.items, 0..) |r, o, i| {
            const got = o.answer.waitTimeout(io, .{ .duration = .{ .raw = aegis.units.clampSpan(s.options.input_timeout), .clock = .awake } }) catch |err| switch (err) {
                error.Canceled => return error.Canceled,
                error.Timeout => return error.Refused,
            };
            const answer = switch (got.*) {
                .result => |bytes| bytes,
                .failure => return error.Refused,
                .out_of_memory => return error.OutOfMemory,
            };
            if (i != 0) w.writeByte(',') catch return error.OutOfMemory;
            wire.writeString(w, r.key) catch return error.OutOfMemory;
            w.writeByte(':') catch return error.OutOfMemory;
            w.writeAll(answer) catch return error.OutOfMemory;
        }
        w.writeByte('}') catch return error.OutOfMemory;
        return out.written();
    }

    fn retire(s: *Session, io: Io, o: *Outgoing) void {
        var guard = s.held.acquireUncancelable(io);
        defer guard.deinit(io);
        if (o.answer.get()) |answer| switch (answer.*) {
            .result => |bytes| s.gpa.free(bytes),
            .failure, .out_of_memory => {},
        };
        const outgoing = &guard.value().outgoing;
        for (outgoing.items, 0..) |x, i| if (x == o) {
            _ = outgoing.swapRemove(i);
            return;
        };
    }
};

/// The request the params of a `notifications/cancelled` name, on `arena`,
/// or null where they name none that reads.
pub fn canceledRequest(arena: Allocator, limits: strand.core.Limits, params: ?[]const u8) Allocator.Error!?wire.Id {
    const p = strand.json.parseLeaky(types.CancelledParams, arena, params orelse return null, types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // One that does not read names no request.
        else => return null,
    };
    return wire.idFrom(arena, p.request_id.bytes, limits) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // One naming no valid id names no request.
        error.Invalid => return null,
    };
}

/// A request of the client's being answered, and whether it was canceled.
const Running = struct {
    id: wire.Id,
    /// Set by `cancel`; the request's task waits on it.
    canceled: aegis.Signal(void) = .{},

    fn waitCancel(r: *const Running, io: Io) Io.Cancelable!void {
        _ = try r.canceled.wait(io);
    }
};

/// The client's answer: its result, its failure, or none, where the result
/// came and could not be copied for want of memory.
const Outcome = union(enum) { result: []const u8, failure: []const u8, out_of_memory };

/// A request of the server's, waiting for the client's answer.
const Outgoing = struct {
    id: u64,
    /// The client's answer, once it comes.
    answer: aegis.Signal(Outcome) = .{},
};

/// A request's params as the session sends them: what was asked, without
/// the method that 2026-07-28 wraps around it.
fn writeParams(io: Io, w: *Writer, request: types.InputRequest, options: strand.json.WriteOptions) !void {
    switch (request) {
        .elicit => |e| switch (e) {
            // The form mode is the only one before 2025-11-25, which also
            // reads one without a mode.
            .form => |f| try strand.json.write(w, f, options),
            .url => |u| {
                // 2025-11-25 names each: required, and no two alike.
                var random: [16]u8 = undefined;
                io.random(&random);
                try w.print("{{\"mode\":\"url\",\"elicitationId\":\"{s}\",\"message\":", .{&std.fmt.bytesToHex(random, .lower)});
                try wire.writeString(w, u.message);
                try w.writeAll(",\"url\":");
                try wire.writeString(w, u.url);
                try w.writeByte('}');
            },
        },
        .sample => |p| try strand.json.write(w, p, options),
        .roots => try w.writeAll("{}"),
    }
}

/// Whether `params` has what a 2026-07-28 client's retry carries.
fn givesInput(params: ?[]const u8, limits: strand.core.Limits) bool {
    var members: strand.json.Members = undefined;
    members.init(params orelse return false, .{ .limits = limits });
    while (members.next() catch null) |m| if (m.is("inputResponses") or m.is("requestState")) return true;
    return false;
}

/// `params` with `inputResponses` and `requestState` as given, in place of
/// any there are, as a 2026-07-28 client's retry carries them; without the
/// one that is null.
fn withInput(arena: Allocator, limits: strand.core.Limits, params: ?[]const u8, responses: ?[]const u8, state: ?[]const u8) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeByte('{') catch return error.OutOfMemory;
    var first = true;
    if (params) |object| {
        var members: strand.json.Members = undefined;
        members.init(object, .{ .limits = limits });
        while (members.next() catch null) |m| {
            if (m.is("inputResponses") or m.is("requestState")) continue;
            if (!first) w.writeByte(',') catch return error.OutOfMemory;
            first = false;
            w.writeAll(object[m.start..m.valueEnd()]) catch return error.OutOfMemory;
        }
    }
    if (responses) |object| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        first = false;
        w.writeAll("\"inputResponses\":") catch return error.OutOfMemory;
        w.writeAll(object) catch return error.OutOfMemory;
    }
    if (state) |sealed| {
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        w.writeAll("\"requestState\":") catch return error.OutOfMemory;
        wire.writeString(w, sealed) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

fn failure(code: wire.Code, message: []const u8) Server.Reply {
    return .{ .failure = .{ .code = code, .message = message } };
}
