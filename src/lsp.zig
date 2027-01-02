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
//! - `Documents`: the open documents' texts, as the client's changes leave
//!   them; `read` says what to do about a change that is lost.
//! - `text`: positions and byte offsets, and edits applied.
//! - `tokens`: semantic tokens, written and read.
//! - `uri`: a file's URI and its path.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const Peer = @import("Peer.zig");
const described = @import("described.zig");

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

/// `Malformed`: the value is not what its type says. `TooLarge`: it may be, and
/// takes more to read than `read` gives it.
pub const ReadError = error{ Malformed, TooLarge, OutOfMemory };

/// `value`, a message's params or an answer's result, as a `T`, which points
/// into `value` and `arena`. Members `T` does not name are passed over. Text
/// that is not Unicode has U+FFFD in its place: one UTF-16 unit for half of a
/// surrogate pair, as it was. Params left out are `{}`, and a `T` of `void`
/// reads nothing. `longest` is the peer's `Options.message`, and what is
/// allocated is at most sixteen times that.
///
/// A notification that does not read has nobody waiting to hear so. Where it
/// was a document's change, the next one counts from a text the server has not
/// got: it calls `loseNamed` then, and `Documents.loseAll` in its
/// `Peer.Handler.strayFn` and `Peer.Handler.lostFn`.
///
/// A message nested deeper than 128 does not get as far as this
/// (`Peer.Options.message`), as the answer that holds 125 selection ranges,
/// each the parent of the one before.
pub fn read(comptime T: type, arena: Allocator, value: ?[]const u8, longest: aegis.units.Bytes(u32)) ReadError!T {
    if (T == void) return;
    var limits = Peer.limitsFor(longest);
    // A list of short items is many times longer as values than as it is written.
    limits.allocation_bytes = limits.input_bytes.mul(16) catch limits.allocation_bytes;
    // So is the count of its members, those left out among them: each has a
    // byte at least of what is allocated, which is the bound.
    limits.items = limits.allocation_bytes.raw();
    const given = value orelse "{}";
    const options: strand.json.ParseOptions = .{ .limits = limits, .ignore_unknown_fields = true, .invalid_unicode = .replace };
    return (if (comptime described.isDescribed(T))
        described.parseLeaky(T, arena, given, options)
    else
        strand.json.parseLeaky(T, arena, given, options)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InputLimit, error.DepthLimit, error.ItemLimit, error.LengthLimit, error.AllocationLimit, error.WorkLimit => error.TooLarge,
        else => error.Malformed,
    };
}

/// A notification of a document that `read` did not read, `params` what it
/// came with: the document it names is not known any more (`Documents.lose`),
/// or none is, where not even that reads (`Documents.loseAll`).
pub fn loseNamed(documents: *Documents, arena: Allocator, params: ?[]const u8, longest: aegis.units.Bytes(u32)) Allocator.Error!void {
    const Named = struct {
        text_document: struct { uri: []const u8 },

        pub const strand = .{ .rename_all = .camel_case };
    };
    const named = read(Named, arena, params, longest) catch |err| return switch (err) {
        error.OutOfMemory => |e| e,
        error.Malformed, error.TooLarge => documents.loseAll(),
    };
    // One that is not open has no text to lose.
    _ = documents.lose(named.text_document.uri, null);
}

/// What `ask` comes back with.
pub fn Reply(comptime Request: type) type {
    return union(enum) { result: Request.Result, failure: strand.jsonrpc.Failure };
}

/// Asks the other side `Request`, one of `types`, and waits: `Peer.ask` with its
/// types. `Malformed` is also an answer that is not the request's, and
/// `TooLarge` one that `read` does not read. An honest answer nested deeper
/// than 128 is `Malformed` too: `Peer` does not read it.
///
///     const reply = try lsp.ask(&peer, io, arena, lsp.types.HoverRequest, params, .{});
pub fn ask(p: *Peer, io: Io, arena: Allocator, comptime Request: type, params: Request.Params, wait: Peer.Wait) (Peer.AskError || ReadError)!Reply(Request) {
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
/// types, and its limit on how deep params nest.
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

        pub const strand_form: described.Form = .joined;
        pub const strandDeserialize = described.Hooks(@This()).read;
        pub const strandSerialize = described.Hooks(@This()).write;
    };
}
