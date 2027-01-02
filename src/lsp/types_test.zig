//! What the types do where a case says it best: what is told apart, what is
//! refused, and what a later version adds. Whatever else a message may be is
//! held to the protocol's model by messages_test.zig.
const std = @import("std");
const strand = @import("strand");
const lsp = @import("../lsp.zig");
const model_test = @import("model_test.zig");
const types = lsp.types;

const testing = std.testing;
const json = strand.json;
const Writer = std.Io.Writer;
const there = model_test.there;

test "null is told from nothing where the protocol tells them apart" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const none = try lsp.read(types.SignatureHelp, a, "{\"signatures\":[],\"activeParameter\":null}", .literal("1KiB"));
    try testing.expect(none.active_parameter != null and none.active_parameter.? == null);
    const unsaid = try lsp.read(types.SignatureHelp, a, "{\"signatures\":[]}", .literal("1KiB"));
    try testing.expect(unsaid.active_parameter == null);
    try there(types.SignatureHelp, a, "{\"signatures\":[],\"activeParameter\":null}");
    try there(types.SignatureHelp, a, "{\"signatures\":[],\"activeParameter\":2}");
    // The one that has to be there is written where nothing else is.
    var out: Writer.Allocating = .init(a);
    try json.write(&out.writer, types.OptionalVersionedTextDocumentIdentifier{ .uri = "u", .version = null }, .{ .nulls = .omit });
    try testing.expectEqualStrings("{\"version\":null,\"uri\":\"u\"}", out.written());
}

test "an edit whose range does not read is not taken for the whole text" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Change = types.TextDocumentContentChangeEvent;
    for ([_][]const u8{
        \\{"range":{"start":{"line":0,"character":-1},"end":{"line":0,"character":1}},"text":"x"}
        ,
        \\{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":4294967296}},"text":"x"}
        ,
        \\{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1.5}},"text":"x"}
        ,
        \\{"text":"x","range":{"start":{"line":0,"character":0}}}
        ,
        \\{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"rangeLength":-1,"text":"x"}
        ,
        \\{"range":7,"text":"x"}
    }) |bytes| try testing.expectError(error.Malformed, lsp.read(Change, a, bytes, .literal("1KiB")));
    // Null is nothing, as it is in every member that may be left out.
    for ([_][]const u8{ "{\"text\":\"x\"}", "{\"range\":null,\"text\":\"x\"}", "{\"text\":\"x\",\"newer\":1}" }) |bytes| {
        const change = try lsp.read(Change, a, bytes, .literal("1KiB"));
        try testing.expectEqualStrings("x", change.text_document_content_change_whole_document.text);
    }
}

test "a value of one type that does not read is not taken for another that has less" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.Malformed, lsp.read(types.WorkspaceSymbolLocation, a, "{\"uri\":\"u\",\"range\":{}}", .literal("1KiB")));
    const range = "\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":0,\"character\":1}}";
    try testing.expectError(error.Malformed, lsp.read(types.InlineValue, a, "{" ++ range ++ ",\"text\":1}", .literal("1KiB")));
    const edit = "{\"textDocument\":{\"uri\":\"u\",\"version\":1},\"edits\":[{" ++ range ++ ",\"newText\":\"x\",\"annotationId\":1}]}";
    try testing.expectError(error.Malformed, lsp.read(types.TextDocumentEdit, a, edit, .literal("1KiB")));
    // A null that says something is there too, and an arm of its own word is
    // never taken for another.
    const capabilities = "{\"capabilities\":{\"declarationProvider\":{\"documentSelector\":null,\"id\":1}}}";
    try testing.expectError(error.Malformed, lsp.read(types.InitializeResult, a, capabilities, .literal("1KiB")));
}

test "a code action with a command's members of its own is a code action, and a command that does not read is none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Result = types.CodeActionRequestResult;
    for ([_][]const u8{
        "{\"title\":\"t\",\"kind\":\"quickfix\",\"arguments\":[1]}",
        "{\"title\":\"t\",\"tooltip\":\"more\",\"command\":{\"title\":\"c\",\"command\":\"x\"}}",
    }) |bytes| try testing.expectEqualStrings("t", (try lsp.read(Result, a, bytes, .literal("1KiB"))).code_action.title);
    const command = try lsp.read(Result, a, "{\"title\":\"t\",\"command\":\"x\",\"arguments\":[1]}", .literal("1KiB"));
    try testing.expectEqualStrings("x", command.command.command);
    // A command is the one whose command is a word, whatever else it has.
    const with_data = try lsp.read(Result, a, "{\"title\":\"t\",\"command\":\"x\",\"data\":1}", .literal("1KiB"));
    try testing.expectEqualStrings("x", with_data.command.command);
    for ([_][]const u8{
        "{\"title\":\"t\",\"command\":\"x\",\"arguments\":1}",
        "{\"title\":\"t\",\"command\":\"x\",\"tooltip\":1}",
    }) |bytes| try testing.expectError(error.Malformed, lsp.read(Result, a, bytes, .literal("1KiB")));
}

test "a selector may name a language alone, as servers still do" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = "{\"documentSelector\":[\"river\",{\"language\":\"zig\"}]}";
    const options = try lsp.read(types.TextDocumentRegistrationOptions, a, bytes, .literal("1KiB"));
    try testing.expectEqualStrings("river", options.document_selector.?[0].string);
    try testing.expectEqualStrings("zig", options.document_selector.?[1].text_document_filter.text_document_filter_language.language);
    var out: Writer.Allocating = .init(a);
    try json.write(&out.writer, options, .{ .nulls = .omit });
    try testing.expectEqualStrings(bytes, out.written());
}

test "a word or a number a later version adds is kept" {
    try testing.expectEqualStrings("refactor.extract", types.CodeActionKind.text(.refactor_extract));
    try testing.expectEqual(types.CodeActionKind.empty, types.CodeActionKind.of(""));
    try testing.expectEqualStrings("source.newer", types.CodeActionKind.of("source.newer").text());
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const edit = try lsp.read(types.WorkspaceEditDocumentChanges, arena.allocator(), "{\"kind\":\"delete\",\"uri\":\"u\"}", .literal("1KiB"));
    try testing.expectEqualStrings("u", edit.delete_file.uri);
}

test "a server's own members stand among the protocol's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Unsure = lsp.With(types.Location, struct {
        unsure: bool = false,
        pub const strand = .{ .fields = .{ .unsure = .{ .omit = .default_value } } };
    });
    const range: types.Range = .{ .start = .{ .line = 0, .character = 1 }, .end = .{ .line = 0, .character = 2 } };
    for ([_]bool{ true, false }) |unsure| {
        var out: Writer.Allocating = .init(a);
        try json.write(&out.writer, Unsure{ .base = .{ .uri = "u", .range = range }, .own = .{ .unsure = unsure } }, .{ .nulls = .omit });
        const back = try lsp.read(Unsure, a, out.written(), .literal("1KiB"));
        try testing.expectEqual(unsure, back.own.unsure);
        try testing.expectEqual(unsure, std.mem.find(u8, out.written(), "unsure") != null);
        // A client that does not know it reads the protocol's.
        try testing.expectEqualDeep(range, (try lsp.read(types.Location, a, out.written(), .literal("1KiB"))).range);
    }
}
