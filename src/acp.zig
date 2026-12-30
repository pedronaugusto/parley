//! The Agent Client Protocol (ACP): what an editor, or any program a person
//! sits before, says to a coding agent it runs, and hears of it.
//!
//! - `Client`: a conversation with an agent: what it offers, signing in, the
//!   sessions it holds. `parley.process.Agent` starts the agent with one.
//! - `Session`: prompts, what comes of them, permission requests, settings.
//! - `types`: the protocol's data, one shape over its versions.
//! - `show`: an agent's text on a person's screen, with nothing in it unseen.

/// A conversation with an agent.
pub const Client = @import("acp/Client.zig");
/// One session of it.
pub const Session = @import("acp/Session.zig");
/// The protocol's data.
pub const types = @import("acp/types.zig");
/// An agent's text, made safe to look at.
pub const show = @import("acp/show.zig");
