//! parley.http: MCP over Streamable HTTP, on uplink.
//!
//! - `Endpoint`: the server side, an uplink handler for the MCP endpoint.
//! - `SseEndpoint`: 2024-11-05's HTTP+SSE transport, server side, for the
//!   clients that speak only it (deprecated since 2025-03-26).
//! - `Hosts` and `Access`: what both hold a request to before they read its
//!   body, the hosts it may name and who may send it.
//! - `headers`: the request headers mirrored from the body, and the Base64
//!   sentinel their values travel in.

pub const Endpoint = @import("http/Endpoint.zig");
pub const SseEndpoint = @import("http/SseEndpoint.zig");
/// The client's side: a server's endpoint, for `parley.Client`.
pub const Transport = @import("http/Transport.zig");
pub const headers = @import("http/headers.zig");

/// The HTTP library whose `Client`, `Handler`, `Request` and `Response` the
/// signatures here take.
pub const uplink = @import("uplink");

const guard = @import("http/guard.zig");
pub const Hosts = guard.Hosts;
pub const Access = guard.Access;
pub const Admission = guard.Admission;
pub const Pass = guard.Pass;
pub const Refusal = guard.Refusal;

// The tests of what only this module reaches; http/tests.zig meets it as a program does.
test {
    _ = Endpoint;
    _ = Transport;
}
