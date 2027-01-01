//! The tests of the Agent Client Protocol, which needs nothing of parley above
//! `Peer`: a program of their own, so that neither it nor the rest's takes more
//! memory to compile than a machine has.
test {
    _ = @import("acp/types_test.zig");
    _ = @import("acp/show_test.zig");
    _ = @import("acp/v1_test.zig");
    _ = @import("acp/v1_schema_test.zig");
    _ = @import("acp/property_test.zig");
    _ = @import("acp/queue_test.zig");
    _ = @import("acp/agent_test.zig");
    _ = @import("acp/client_test.zig");
    _ = @import("acp/session_test.zig");
}
