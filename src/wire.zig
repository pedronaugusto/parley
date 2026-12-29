//! JSON-RPC 2.0 as MCP speaks it, without I/O: strand's reading and writing
//! of one message (`strand.jsonrpc`), named here beside what is MCP's own:
//! the error codes it adds, the bytes a message may hold, and the frame that
//! is one message or, in the revisions that have them, a batch.
//!
//! Reading looks only at the envelope: `jsonrpc`, `id`, `method`, `params`,
//! `result` and `error`. Everything else stays the bytes it was written as,
//! checked as JSON and handed on: `params` and `result` are one JSON value
//! each, for the layer that knows their shape. Nothing is allocated for a
//! message whose method and string id have no escapes in them; one that has
//! them is unescaped onto the arena.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");

const json = strand.json;
const jsonrpc = strand.jsonrpc;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// A request's id: a string or an integer, never null (MCP narrows JSON-RPC,
/// which also allows null and fractions).
pub const Id = jsonrpc.Id;
/// JSON-RPC's own codes; any other integer is one too. Those MCP gives a
/// meaning are below, compared with `==`.
pub const Code = jsonrpc.Code;
pub const Request = jsonrpc.Request;
pub const Notification = jsonrpc.Notification;
pub const Result = jsonrpc.Result;
pub const Failure = jsonrpc.Failure;
pub const Message = jsonrpc.Message;
/// Why a message was refused, and what to answer it with.
pub const Diagnostics = jsonrpc.Diagnostics;
/// `limits` are those of the message limit the reader set (`limitsFor`).
pub const DecodeOptions = jsonrpc.DecodeOptions;
/// `Malformed`: the bytes are not one JSON value (answered `parse_error`).
/// `Invalid`: JSON, but not a message (answered `invalid_request`).
pub const DecodeError = jsonrpc.DecodeError;
pub const Element = jsonrpc.Element;
pub const WriteOptions = jsonrpc.WriteOptions;

pub const decode = jsonrpc.decode;
pub const decodeBatch = jsonrpc.decodeBatch;
pub const isBatch = jsonrpc.isBatch;
pub const idFrom = jsonrpc.idFrom;
pub const writeRequest = jsonrpc.writeRequest;
pub const writeNotification = jsonrpc.writeNotification;
pub const writeResult = jsonrpc.writeResult;
pub const writeFailure = jsonrpc.writeFailure;
pub const beginResult = jsonrpc.beginResult;
pub const endResult = jsonrpc.endResult;

/// 2026-07-28: an HTTP header disagrees with the body, or a required one is
/// missing or malformed.
pub const header_mismatch: Code = @fromBackingInt(-32020);
/// 2026-07-28: serving the request needs a capability the client did not
/// declare.
pub const missing_required_client_capability: Code = @fromBackingInt(-32021);
/// 2026-07-28: the server does not serve the requested protocol version.
pub const unsupported_protocol_version: Code = @fromBackingInt(-32022);
/// 2025-11-25 and earlier: the resource does not exist (2026-07-28 says it
/// with `invalid_params`). A client accepts it from any server.
pub const resource_not_found: Code = @fromBackingInt(-32002);

/// The bytes one message may hold, by default: strand's own input limit.
pub const default_message: aegis.units.Bytes(u32) = .literal("16MiB");

/// strand's limits for a message of at most `message` bytes, and for every
/// read or write of a value within it: the message limit is the one a peer
/// sets, and no count inside it refuses what its bytes admit. Input, output
/// and strings are the message itself; items and a container's items are
/// as many as its bytes can hold (two bytes each, `1,`); what a decode may
/// allocate and the work it may do grow with it in strand's own
/// proportions (twice and eight times its input); depth and the sizes of
/// keys and numbers stay strand's, as no larger message needs more of them.
pub fn limitsFor(message: aegis.units.Bytes(u32)) strand.core.Limits {
    const bytes = message.convert(usize);
    const m: usize = bytes.raw();
    const base: strand.core.Limits = .{};
    // Two bytes an item (`1,`), and one item even in an empty message.
    const pairs = bytes.divTrunc(2) catch aegis.assert.never("two is not zero");
    const items: usize = if (pairs.eql(.fromRaw(0))) 1 else pairs.raw();
    return .{
        .input_bytes = bytes,
        .output_bytes = bytes,
        .string_bytes = bytes,
        .items = items,
        .container_items = items,
        // strand's default allocation per input byte, scaled to the message; past the range, the most there is.
        .allocation_bytes = if (base.allocation_bytes.ratio(base.input_bytes)) |per| bytes.mul(per) catch .fromRaw(std.math.maxInt(usize)) else |_| .fromRaw(std.math.maxInt(usize)),
        // As above for the work, a count and no size: so many steps per byte of input.
        .work = if (aegis.int.Checked(usize).init(base.work).div(base.input_bytes.raw())) |per| std.math.mul(usize, m, per.raw()) catch std.math.maxInt(usize) else |_| std.math.maxInt(usize),
        .depth = base.depth,
        .key_bytes = base.key_bytes,
        .numeric_bytes = base.numeric_bytes,
    };
}

/// The methods of MCP's notifications.
pub const notifications = struct {
    pub const canceled = "notifications/cancelled";
    pub const initialized = "notifications/initialized";
    pub const progress = "notifications/progress";
    pub const log = "notifications/message";
    pub const tools_changed = "notifications/tools/list_changed";
    pub const prompts_changed = "notifications/prompts/list_changed";
    pub const resources_changed = "notifications/resources/list_changed";
    pub const updated = "notifications/resources/updated";
    /// 2026-07-28: what a `subscriptions/listen` was granted.
    pub const acknowledged = "notifications/subscriptions/acknowledged";
    /// The tasks extension: a task's status.
    pub const task = "notifications/tasks";
};

/// Writes `notifications/cancelled` for the request `id`, whose answer
/// whoever sent it waits for no more.
pub fn writeCancelled(w: *Writer, id: Id) Writer.Error!void {
    try w.writeAll("{\"jsonrpc\":\"2.0\",\"method\":\"" ++ notifications.canceled ++ "\",\"params\":{\"requestId\":");
    try id.write(w);
    try w.writeAll("}}");
}

/// What one frame of a connection holds (a line, an event, a body): one
/// message, as `decode` reads it, or, where `batches` (2025-03-26 and
/// 2024-11-05 have them), a batch's elements, as `decodeBatch` reads them.
/// One message is one element.
pub fn decodeFrame(arena: Allocator, bytes: []const u8, batches: bool, options: DecodeOptions) DecodeError![]const Element {
    if (batches and isBatch(bytes)) return decodeBatch(arena, bytes, options);
    const one = try arena.alloc(Element, 1);
    one[0] = .{ .bytes = bytes, .read = .{ .message = try decode(arena, bytes, options) } };
    return one;
}

/// `s` as a JSON string, written by strand's own string writer. Text that
/// is not UTF-8 is written with each bad byte as U+FFFD, so the message stays
/// JSON whatever a caller passes.
pub fn writeString(w: *Writer, s: []const u8) Writer.Error!void {
    json.writeString(w, s, .replace) catch |err| switch (err) {
        error.WriteFailed => return error.WriteFailed,
        error.InvalidUtf8 => aegis.assert.never("strand replaces bad bytes, refusing none"),
    };
}
