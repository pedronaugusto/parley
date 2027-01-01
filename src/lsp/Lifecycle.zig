//! A server's place in a session, and so what a message that comes may do:
//! `initialize` first and once, nothing but `exit` after `shutdown`.
//!
//! It does no input or output. The server asks it of each request and each
//! notification, in the order they come, and does what it says; one task does,
//! or a lock is held.
//!
//!     switch (lifecycle.request(q.method)) {
//!         .initialize => ..., // `started`, then answer; or `notStarted`, then refuse
//!         .shutdown => ...,   // stop, and answer null
//!         .other => ...,      // the server's own to answer
//!         .refused => |why| try q.refuse(io, why.code, why.message, null),
//!     }
//!
//! A client needs none. It asks `initialize` and waits, tells `initialized`,
//! and asks what it likes of what the answer offers; at the end it asks
//! `shutdown`, waits, and tells `exit`. Until `initialize` is answered a server
//! sends it messages to show or log, telemetry and the progress `initialize`
//! asked for, and asks `window/showMessageRequest`, alone.
const Lifecycle = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("types.zig");

state: State = .waiting,

pub const State = enum {
    /// Nothing but `initialize` is answered.
    waiting,
    /// `initialize` came, and is not answered.
    starting,
    running,
    /// `shutdown` came: nothing but `exit` is heard.
    shut_down,
};

/// What becomes of a request.
pub const Step = union(enum) {
    /// The server's to say `started` and answer, or to say `notStarted` and
    /// refuse: the client may ask again. Said first, as the client's next
    /// message may come as soon as the answer is out.
    initialize,
    /// The server's to answer, with null. What it has not answered before stays
    /// its own to answer.
    shutdown,
    /// Any other, the server's to answer.
    other,
    refused: Refusal,
};

/// Why a request is refused, as it is answered.
pub const Refusal = struct { code: strand.jsonrpc.Code, message: []const u8 };

/// What becomes of the request of `method`, which has come.
pub fn request(l: *Lifecycle, method: []const u8) Step {
    const starts = std.mem.eql(u8, method, types.InitializeRequest.method);
    switch (l.state) {
        .waiting => {
            if (!starts) return .{ .refused = not_initialized };
            l.state = .starting;
            return .initialize;
        },
        .starting => return .{ .refused = if (starts) again else not_initialized },
        .running => {
            if (starts) return .{ .refused = again };
            if (!std.mem.eql(u8, method, types.ShutdownRequest.method)) return .other;
            l.state = .shut_down;
            return .shutdown;
        },
        .shut_down => return .{ .refused = .{ .code = .invalid_request, .message = "the server was shut down" } },
    }
}

const not_initialized: Refusal = .{ .code = types.ErrorCodes.server_not_initialized, .message = "initialize comes first" };
const again: Refusal = .{ .code = .invalid_request, .message = "initialize came before" };

/// The server answered `initialize`, and is about to take the next message.
pub fn started(l: *Lifecycle) void {
    aegis.assert.invariant(l.state == .starting, "initialize came, and was not answered");
    l.state = .running;
}

/// The server refused `initialize`: it is as if none had come.
pub fn notStarted(l: *Lifecycle) void {
    aegis.assert.invariant(l.state == .starting, "initialize came, and was not answered");
    l.state = .waiting;
}

/// What becomes of a notification.
pub const Notice = enum {
    /// The process ends, with `status`.
    exit,
    /// The server's to hear, `initialized` among them.
    heard,
    /// Passed over: `initialize` is not answered yet, or `shutdown` came.
    ignored,
};

/// What becomes of the notification of `method`, which has come.
pub fn notification(l: *const Lifecycle, method: []const u8) Notice {
    if (std.mem.eql(u8, method, types.ExitNotification.method)) return .exit;
    return if (l.state == .running) .heard else .ignored;
}

/// What the process ends with at `exit`, and where its input ends without one:
/// 0 after `shutdown`, else 1.
pub fn status(l: *const Lifecycle) u8 {
    return if (l.state == .shut_down) 0 else 1;
}
