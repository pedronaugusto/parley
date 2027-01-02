//! The tests of the Language Server Protocol, which need nothing of parley
//! above `Peer`.
test {
    _ = @import("lsp/uri.zig");
    _ = @import("lsp/text_test.zig");
    _ = @import("lsp/tokens_test.zig");
    _ = @import("lsp/server_test.zig");
    _ = @import("lsp/types_test.zig");
    _ = @import("lsp/messages_test.zig");
}
