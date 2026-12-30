//! Every test of parley, reached from here.
test {
    _ = @import("Peer_test.zig");
    _ = @import("wire_test.zig");
    _ = @import("server_test.zig");
    _ = @import("stdio_test.zig");
    _ = @import("compat_test.zig");
    _ = @import("client_test.zig");
    _ = @import("property_test.zig");
    _ = @import("subscriptions.zig");
    _ = @import("tasks.zig");
    _ = @import("tasks_test.zig");
    _ = @import("spans_test.zig");
    _ = @import("handlers_test.zig");
    _ = @import("template.zig");
    _ = @import("loopback_test.zig");
    _ = @import("client_calls_test.zig");
    _ = @import("methods_test.zig");
    _ = @import("skills_test.zig");
    _ = @import("apps_test.zig");
    _ = @import("skills/entry.zig");
    _ = @import("cursor.zig");
    _ = @import("notice.zig");
    _ = @import("around.zig");
    _ = @import("Cache.zig");
    _ = @import("Subscription.zig");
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
