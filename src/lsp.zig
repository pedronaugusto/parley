//! The Language Server Protocol, version 3.18, for either side: what an editor
//! and a program that knows a language say to each other.
//!
//! These are parts, and not a framework. `Peer`, with `peer_options`, is the
//! conversation: it frames the messages, matches the answers, and cancels. A
//! program embeds a `Peer.Handler` and answers on whichever task it likes.
//!
//! - `types`: every type and message of the protocol, under its name.
//! - `read`, `ask` and `tell`: a message's params and answer as their types.
//! - `Lifecycle`: what a server may do before `initialize` and after `shutdown`.
//! - `Documents`: the open documents' texts, as the client's changes leave them.
//! - `text`: positions and byte offsets, and edits applied.
//! - `tokens`: semantic tokens, written and read.
//! - `uri`: a file's URI and its path.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Peer = @import("Peer.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const types = @import("lsp/types.zig");
pub const Lifecycle = @import("lsp/Lifecycle.zig");
pub const Documents = @import("lsp/Documents.zig");
pub const text = @import("lsp/text.zig");
pub const tokens = @import("lsp/tokens.zig");
pub const uri = @import("lsp/uri.zig");

/// How a `Peer` speaks the protocol: messages after their length, a request
/// canceled by `$/cancelRequest` and answered all the same, and half of a
/// surrogate pair, which an edit may leave, read.
pub const peer_options: Peer.Options = .{
    .framing = .headers,
    .cancel = .{ .method = types.CancelNotification.method, .member = "id", .answered = true },
    .invalid_unicode = .replace,
};

/// `Malformed`: the value is not what its type says.
pub const ReadError = error{ Malformed, OutOfMemory };

/// `value`, a message's params or an answer's result, as a `T`, which points
/// into `value` and `arena`. Members `T` does not name are passed over. Text
/// that is not Unicode has U+FFFD in its place: one UTF-16 unit for half of a
/// surrogate pair, as it was. Params left out are `{}`, and a `T` of `void`
/// reads nothing. `longest` is the peer's `Options.message`.
pub fn read(comptime T: type, arena: Allocator, value: ?[]const u8, longest: aegis.units.Bytes(u32)) ReadError!T {
    if (T == void) return;
    return strand.json.parseLeaky(T, arena, value orelse "{}", .{
        .limits = Peer.limitsFor(longest),
        .ignore_unknown_fields = true,
        .invalid_unicode = .replace,
    }) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Malformed,
    };
}

/// What `ask` comes back with.
pub fn Reply(comptime Request: type) type {
    return union(enum) { result: Request.Result, failure: strand.jsonrpc.Failure };
}

/// Asks the other side `Request`, one of `types`, and waits: `Peer.ask` with its
/// types. `Malformed` is also an answer that is not the request's.
///
///     const reply = try lsp.ask(&peer, io, arena, lsp.types.HoverRequest, params, .{});
pub fn ask(p: *Peer, io: Io, arena: Allocator, comptime Request: type, params: Request.Params, wait: Peer.Wait) Peer.AskError!Reply(Request) {
    const reply = if (Request.Params == void)
        try p.ask(io, arena, Request.method, null, wait)
    else
        try p.ask(io, arena, Request.method, params, wait);
    return switch (reply) {
        .result => |result| .{ .result = try read(Request.Result, arena, result, p.options.message) },
        .failure => |failure| .{ .failure = failure },
    };
}

/// Tells the other side `Notification`, one of `types`: `Peer.notify` with its
/// types.
pub fn tell(p: *Peer, io: Io, comptime Notification: type, params: Notification.Params) (Peer.SendError || Peer.ValueError)!void {
    return if (Notification.Params == void)
        p.notify(io, Notification.method, null)
    else
        p.notify(io, Notification.method, params);
}

/// `Base`, one of `types`, with the members of `Own` among its own: what a
/// server says beside the protocol, which a client that does not know it passes
/// over.
pub fn With(comptime Base: type, comptime Own: type) type {
    return struct {
        base: Base,
        own: Own,

        pub const strand = .{ .fields = .{ .base = .{ .flatten = true }, .own = .{ .flatten = true } } };
    };
}
