//! parley: the Model Context Protocol (MCP) for Zig.
//!
//! - `Server`: what a server offers, and one request answered with one
//!   reply, whatever carries it.
//! - `stdio`: a server over a process's standard streams (or any byte
//!   stream), one message a line.
//! - `Peer`: one end of a JSON-RPC conversation in which both sides ask, for
//!   a protocol of a program's own; MCP's stdio is on it.
//! - `wire`: JSON-RPC 2.0 as MCP speaks it, read and written without I/O.
//! - `types`: MCP's data.
//! - `acp`: the Agent Client Protocol (ACP), a protocol of its own beside MCP.
//! - `lsp`: the Language Server Protocol (LSP), for either side: another.
/// One end of a JSON-RPC 2.0 conversation in which both sides ask and answer.
pub const Peer = @import("Peer.zig");
pub const wire = @import("wire.zig");
pub const types = @import("types.zig");
pub const Revision = @import("revision.zig").Revision;
pub const Server = @import("Server.zig");
pub const stdio = @import("stdio.zig");
pub const Client = @import("Client.zig");
/// What a server says changed, as `Client.subscribe` gives it.
pub const Subscription = @import("Subscription.zig");
/// The notifications of a server's, read.
pub const notice = @import("notice.zig");
/// The form of what a program puts around a request (`Server.Middleware`,
/// `Client.Middleware`).
pub const around = @import("around.zig");
/// The answers a client keeps, where it is told to (`Client.Options.cache`).
pub const Cache = @import("Cache.zig");
/// A client and a server the program holds, joined in memory.
pub const Loopback = @import("Loopback.zig");
/// The revisions before 2026-07-28: a session opened by `initialize`.
pub const compat = @import("compat.zig");
pub const Call = @import("Call.zig");
/// A JSON Schema validator, given to a client or a server; the module
/// `parley.validation` has strand_schema's (`json_schema`).
pub const Validator = @import("Validator.zig");
pub const Context = @import("context.zig").Context;
pub const Sink = @import("context.zig").Sink;
/// What a server offers, and the `x-mcp-header` marks of a tool's schema.
pub const registry = @import("registry.zig");
pub const ToolResult = @import("registry.zig").ToolResult;
pub const ToolSpec = @import("registry.zig").ToolSpec;
pub const ToolHandler = @import("registry.zig").ToolHandler;
pub const ResourceSpec = @import("registry.zig").ResourceSpec;
pub const TemplateSpec = @import("registry.zig").TemplateSpec;
pub const ReadResult = @import("registry.zig").ReadResult;
pub const ReadHandler = @import("registry.zig").ReadHandler;
pub const PromptSpec = @import("registry.zig").PromptSpec;
pub const PromptResult = @import("registry.zig").PromptResult;
pub const PromptHandler = @import("registry.zig").PromptHandler;
pub const MethodSpec = @import("registry.zig").MethodSpec;
pub const MethodHandler = @import("registry.zig").MethodHandler;
/// A request's `_meta`, read.
pub const meta = @import("meta.zig");
/// Resource templates: whether a URI is a template's, and its variables.
pub const template = @import("template.zig");
/// The state a handler keeps across rounds, sealed.
pub const state = @import("state.zig");
/// The tasks extension: the tasks a server holds, and how they are written.
pub const tasks = @import("tasks.zig");
/// The Apps extension: a server's views, and what a host does with them.
pub const apps = @import("apps.zig");
/// The Skills extension, both sides.
pub const skills = @import("skills.zig");
/// The Agent Client Protocol: a coding agent, and the program it works in.
pub const acp = @import("acp.zig");
pub const lsp = @import("lsp.zig");

// The tests run in this module, so test support that links parley takes
// this copy and the test binary holds one parley.
test {
    _ = @import("tests.zig");
}
