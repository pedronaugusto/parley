//! The Agent Client Protocol (ACP): what an editor, or any program a person
//! sits before, says to a coding agent it runs, and hears of it.
//!
//! - `types`: the protocol's data, one shape over its versions.
//! - `show`: an agent's text on a person's screen, with nothing in it unseen.

/// The protocol's data.
pub const types = @import("acp/types.zig");
/// An agent's text, made safe to look at.
pub const show = @import("acp/show.zig");
