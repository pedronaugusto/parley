//! The tests of the Agent Client Protocol's types, held to its schema and to
//! the examples of its pages, and of how an agent's text is shown.
test {
    _ = @import("acp/types_test.zig");
    _ = @import("acp/show_test.zig");
    _ = @import("acp/v1_test.zig");
    _ = @import("acp/v1_schema_test.zig");
    _ = @import("acp/property_test.zig");
}
