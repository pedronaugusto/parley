//! The tests of the two sides of the Agent Client Protocol and of a session
//! between them, which need nothing of parley above `Peer`.
test {
    _ = @import("acp/queue_test.zig");
    _ = @import("acp/agent_test.zig");
    _ = @import("acp/client_test.zig");
    _ = @import("acp/session_test.zig");
}
