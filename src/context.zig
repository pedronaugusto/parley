//! What the core knows of a request beyond its params: the revision it is
//! in, the client's identity and capabilities, its log level and progress
//! token, and where its notifications go. A 2026-07-28 request carries all
//! of it in `_meta`; under an earlier revision the session holds it.
const std = @import("std");
const aegis = @import("aegis");
const types = @import("types.zig");
const Revision = @import("revision.zig").Revision;
const subscriptions = @import("subscriptions.zig");

pub const Context = struct {
    revision: Revision,
    client: types.ClientCapabilities = .{},
    client_info: ?types.Implementation = null,
    log_level: ?types.LoggingLevel = null,
    progress_token: ?types.Token = null,
    /// The request's whole `_meta`, vendor keys included.
    meta: ?[]const u8 = null,
    /// Who sent the request, as the transport authenticated them; null when
    /// it did not (stdio).
    principal: ?[]const u8 = null,
};

/// Where the notifications that belong to one request go: a line on stdio,
/// an event on the request's HTTP stream. Each is one whole JSON-RPC
/// message.
pub const Sink = struct {
    /// What writes them: the transport's, which embeds it; null drops them.
    target: ?*Target,
    /// A stream that would close when nothing crosses it for a while (an
    /// HTTP response behind a proxy) is kept open by the target's
    /// `keepAliveFn`, every `keep_alive`, while a long-lived request has
    /// nothing to send.
    keep_alive: ?aegis.units.Duration(.millisecond, u32) = null,
    /// How the transport ends a stream this request opens
    /// (`subscriptions/listen`): its client canceling it, or leaving. Null
    /// for a transport whose streams end only with the server.
    end: ?*End = null,

    /// A transport embeds one and finds itself from it by `@fieldParentPtr`.
    pub const Target = struct {
        sendFn: *const fn (t: *Target, io: std.Io, message: []const u8) SendError!void,
        keepAliveFn: ?*const fn (t: *Target, io: std.Io) SendError!void = null,
    };

    /// The end of one request's stream, which its transport holds.
    pub const End = subscriptions.End;

    /// `Closed`: the stream the request came on is gone, or nothing more is
    /// written for the request (its client canceled it): there is nothing
    /// to answer, and a handler that meets it returns it (`Call.Error`,
    /// `Server.HandleError`). `Canceled`: the task sending was canceled; a
    /// target says it only for that, so a handler's `Canceled` always means
    /// its task was.
    pub const SendError = error{ Canceled, Closed, OutOfMemory };

    pub fn send(s: Sink, io: std.Io, message: []const u8) SendError!void {
        const t = s.target orelse return;
        return t.sendFn(t, io, message);
    }

    pub fn keepAlive(s: Sink, io: std.Io) SendError!void {
        const t = s.target orelse return;
        if (t.keepAliveFn) |f| return f(t, io);
    }

    /// A sink that drops everything: for a request whose notifications have
    /// nowhere to go.
    pub const none: Sink = .{ .target = null };
};
