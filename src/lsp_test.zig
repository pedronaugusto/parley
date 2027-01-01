//! The tests of the Language Server Protocol, which need nothing of parley
//! above `Peer`; those of its types are programs of their own (build.zig).
test {
    _ = @import("lsp/uri.zig");
    _ = @import("lsp/text_test.zig");
    _ = @import("lsp/tokens_test.zig");
    _ = @import("lsp/server_test.zig");
}
