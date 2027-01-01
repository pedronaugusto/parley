//! A server's place in a session, the documents it is told of, and a client
//! and a server that speak the protocol over two streams.
const std = @import("std");
const strand = @import("strand");
const aegis = @import("aegis");
const shakedown = @import("shakedown");
const Peer = @import("../Peer.zig");
const Pipe = @import("../Pipe.zig");
const lsp = @import("../lsp.zig");
const types = @import("types.zig");
const Documents = @import("Documents.zig");
const Lifecycle = @import("Lifecycle.zig");

const Io = std.Io;
const testing = std.testing;
const expect = shakedown.expect;
const jsonrpc = strand.jsonrpc;

fn expectRefused(l: *Lifecycle, method: []const u8, code: i64) !void {
    const step = l.request(method);
    try testing.expect(step == .refused);
    try testing.expectEqual(code, @backingInt(step.refused.code));
}

test "initialize comes first and once, and nothing is answered after shutdown" {
    var l: Lifecycle = .{};
    try expectRefused(&l, "textDocument/hover", -32002);
    try expectRefused(&l, "shutdown", -32002);
    try testing.expectEqual(.ignored, l.notification("textDocument/didOpen"));
    try testing.expect(l.request("initialize") == .initialize);
    // Not answered yet.
    try expectRefused(&l, "textDocument/hover", -32002);
    try expectRefused(&l, "initialize", -32600);
    try testing.expectEqual(.ignored, l.notification("textDocument/didOpen"));
    l.started();
    try testing.expectEqual(.heard, l.notification("initialized"));
    try testing.expect(l.request("textDocument/hover") == .other);
    try expectRefused(&l, "initialize", -32600);
    try testing.expectEqual(@as(u8, 1), l.status());
    try testing.expect(l.request("shutdown") == .shutdown);
    for ([_][]const u8{ "initialize", "shutdown", "textDocument/hover" }) |method| try expectRefused(&l, method, -32600);
    try testing.expectEqual(.ignored, l.notification("textDocument/didOpen"));
    try testing.expectEqual(.exit, l.notification("exit"));
    try testing.expectEqual(@as(u8, 0), l.status());
}

test "exit before initialize ends the process, as a failure" {
    var l: Lifecycle = .{};
    try testing.expectEqual(.exit, l.notification("exit"));
    try testing.expectEqual(@as(u8, 1), l.status());
}

test "a server that refuses initialize may be asked again" {
    var l: Lifecycle = .{};
    try testing.expect(l.request("initialize") == .initialize);
    l.notStarted();
    try expectRefused(&l, "textDocument/hover", -32002);
    try testing.expectEqual(.ignored, l.notification("initialized"));
    try testing.expect(l.request("initialize") == .initialize);
    l.started();
    try testing.expect(l.request("textDocument/hover") == .other);
}

fn opened(uri: []const u8, version: i32, text: []const u8) types.DidOpenTextDocumentParams {
    return .{ .text_document = .{ .uri = uri, .language_id = .{ .other = "river" }, .version = version, .text = text } };
}

fn changeOf(uri: []const u8, version: i32, changes: []const types.TextDocumentContentChangeEvent) types.DidChangeTextDocumentParams {
    return .{ .text_document = .{ .uri = uri, .version = version }, .content_changes = changes };
}

const first_character: types.Range = .{ .start = .{ .line = 0, .character = 0 }, .end = .{ .line = 0, .character = 1 } };

fn follow(gpa: std.mem.Allocator) !void {
    var documents: Documents = .init(gpa, .utf_16);
    defer documents.deinit();
    _ = try documents.open(opened("a", 1, "one"));
    _ = try documents.open(opened("b", 1, "two"));
    const part: types.TextDocumentContentChangeEvent = .{ .text_document_content_change_partial = .{ .range = first_character, .text = "O" } };
    const a = (try documents.change(changeOf("a", 2, &.{part}))).?;
    try testing.expectEqualStrings("One", a.text.?);
    try testing.expectEqual(@as(i32, 2), a.version);
    try testing.expectEqualStrings("river", a.language);
    try testing.expect(try documents.change(changeOf("c", 2, &.{part})) == null);
    // Not known, an edit of it says nothing; given whole, it is known again.
    try testing.expect(documents.lose("a", 3));
    try testing.expect((try documents.change(changeOf("a", 4, &.{part}))).?.text == null);
    const whole: types.TextDocumentContentChangeEvent = .{ .text_document_content_change_whole_document = .{ .text = "1" } };
    try testing.expectEqualStrings("O", (try documents.change(changeOf("a", 5, &.{ whole, part }))).?.text.?);
    // Opened again, it is what that says.
    _ = try documents.open(opened("a", 1, "again"));
    try testing.expectEqualStrings("again", documents.get("a").?.text.?);
    try testing.expect(documents.close("a"));
    try testing.expect(!documents.close("a"));
    try testing.expect(documents.get("a") == null);
    const b = documents.get("b").?;
    try testing.expectEqualStrings("two", b.text.?);
    try testing.expectEqual(@as(usize, 2), b.lines.?.offset(.{ .line = 0, .character = 2 }));
    // A change came and nothing says of which: none of them is known.
    documents.loseAll();
    try testing.expect(b.text == null and b.lines == null);
    try testing.expect((try documents.change(changeOf("b", 2, &.{part}))).?.text == null);
}

test "a document is as the client's changes leave it, and lost until it is given whole" {
    try follow(testing.allocator);
}

test "with no memory, whichever allocation fails, no document leaks" {
    try testing.checkAllAllocationFailures(testing.allocator, follow, .{});
}

/// A server that says of a word where it stands, answering on the task that
/// reads.
const Server = struct {
    const longest = lsp.peer_options.message;

    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told, .strayFn = strayed },
    peer: Peer,
    lifecycle: Lifecycle = .{},
    documents: Documents,
    /// What the peer's memory comes of, where one allocation of it fails.
    failing: ?*testing.FailingAllocator = null,

    fn asked(h: *Peer.Handler, io: Io, q: *Peer.Incoming) Peer.Handler.Error!void {
        const s: *Server = @alignCast(@fieldParentPtr("handler", h));
        const answer = switch (s.lifecycle.request(q.method)) {
            .refused => |why| return q.refuse(io, why.code, why.message, null),
            .shutdown => q.answerLater(io, {}),
            .initialize => s.begin(io, q),
            .other => s.hover(io, q),
        };
        answer catch |err| return switch (err) {
            error.NotJson => aegis.assert.never("all it says is text it read as Unicode"),
            else => |e| e,
        };
    }

    fn begin(s: *Server, io: Io, q: *Peer.Incoming) !void {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const params = lsp.read(types.InitializeParams, arena.allocator(), q.params, longest) catch {
            s.lifecycle.notStarted();
            return q.refuse(io, .invalid_params, "these are no params of initialize", null);
        };
        s.documents.encoding = .chosen(if (params.capabilities.general) |general| general.position_encodings else null);
        s.lifecycle.started();
        return q.answerLater(io, types.InitializeResult{ .capabilities = .{
            .position_encoding = s.documents.encoding.kind(),
            .text_document_sync = .{ .text_document_sync_kind = .incremental },
            .hover_provider = .{ .boolean = true },
        } });
    }

    fn hover(s: *Server, io: Io, q: *Peer.Incoming) !void {
        if (!std.mem.eql(u8, q.method, types.HoverRequest.method)) return q.refuse(io, .method_not_found, "no such method", null);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const params = lsp.read(types.HoverParams, arena.allocator(), q.params, longest) catch
            return q.refuse(io, .invalid_params, "these are no params of a hover", null);
        const document = s.documents.get(params.text_document.uri);
        const text = (if (document) |it| it.text else null) orelse return q.answerLater(io, @as(types.HoverRequest.Result, null));
        return q.answerLater(io, @as(types.HoverRequest.Result, .{ .contents = .{ .markup_content = .{ .kind = .plaintext, .value = text } } }));
    }

    fn told(h: *Peer.Handler, _: Io, arena: std.mem.Allocator, n: jsonrpc.Notification) Peer.Handler.Error!void {
        const s: *Server = @alignCast(@fieldParentPtr("handler", h));
        switch (s.lifecycle.notification(n.method)) {
            .exit => return error.Ended,
            .ignored => return,
            .heard => {},
        }
        s.follow(arena, n) catch |err| switch (err) {
            error.Malformed, error.TooLarge => return lsp.loseNamed(&s.documents, arena, n.params, longest),
            error.OutOfMemory => |e| return e,
        };
    }

    fn follow(s: *Server, arena: std.mem.Allocator, n: jsonrpc.Notification) lsp.ReadError!void {
        if (std.mem.eql(u8, n.method, types.DidOpenTextDocumentNotification.method)) {
            _ = try s.documents.open(try lsp.read(types.DidOpenTextDocumentParams, arena, n.params, longest));
        } else if (std.mem.eql(u8, n.method, types.DidChangeTextDocumentNotification.method)) {
            _ = try s.documents.change(try lsp.read(types.DidChangeTextDocumentParams, arena, n.params, longest));
        }
    }

    fn strayed(h: *Peer.Handler, _: Io, _: ?[]const u8) Peer.Handler.Error!void {
        const s: *Server = @alignCast(@fieldParentPtr("handler", h));
        s.documents.loseAll();
    }

    fn losing(h: *Peer.Handler, _: Io) Peer.Handler.Error!void {
        const s: *Server = @alignCast(@fieldParentPtr("handler", h));
        s.documents.loseAll();
        // There is memory again for what comes next.
        if (s.failing) |failing| failing.fail_index = std.math.maxInt(usize);
    }

    fn serve(s: *Server, io: Io, in: aegis.io.ReadEnd) Peer.RunError!void {
        return s.peer.run(io, in, &s.handler);
    }
};

/// Hears nothing.
const Deaf = struct {
    fn asked(_: *Peer.Handler, io: Io, q: *Peer.Incoming) Peer.Handler.Error!void {
        return q.refuse(io, .method_not_found, "no such method", null);
    }
    fn told(_: *Peer.Handler, _: Io, _: std.mem.Allocator, _: jsonrpc.Notification) Peer.Handler.Error!void {}
};

fn talk(io: Io) !void {
    var storage: [2][64]u8 = undefined;
    var buffers: [2][64]u8 = undefined;
    var to_server: Pipe = .init(io, &storage[0], &buffers[0], &.{});
    var from_server: Pipe = .init(io, &storage[1], &buffers[1], &.{});
    var server: Server = .{ .peer = .initStream(testing.allocator, from_server.writeEnd(), lsp.peer_options), .documents = .init(testing.allocator, .utf_16) };
    defer server.documents.deinit();
    defer server.peer.deinit(io);
    var serving = try io.concurrent(Server.serve, .{ &server, io, to_server.readEnd() });
    defer serving.cancel(io) catch {};
    var client: Peer = .initStream(testing.allocator, to_server.writeEnd(), lsp.peer_options);
    defer client.deinit(io);
    var deaf: Peer.Handler = .{ .requestFn = Deaf.asked, .notificationFn = Deaf.told };
    var reading = try io.concurrent(Peer.run, .{ &client, io, from_server.readEnd(), &deaf });
    defer reading.cancel(io) catch {};
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const place: types.HoverParams = .{ .text_document = .{ .uri = "file:///a" }, .position = first_character.start };
    const early = try lsp.ask(&client, io, a, types.HoverRequest, place, .{});
    try testing.expectEqual(types.ErrorCodes.server_not_initialized, early.failure.code);
    // Refused, it is asked again.
    try testing.expect(try client.ask(io, a, types.InitializeRequest.method, .{}, .{}) == .failure);
    const offer = try lsp.ask(&client, io, a, types.InitializeRequest, .{
        .process_id = null,
        .root_uri = null,
        .capabilities = .{ .general = .{ .position_encodings = &.{ .utf_8, .utf_16 } } },
    }, .{});
    const can = offer.result.capabilities;
    try testing.expectEqual(lsp.text.Encoding.utf_8, lsp.text.Encoding.of(can.position_encoding).?);
    try testing.expect(can.hover_provider.?.boolean);
    try testing.expectEqual(.incremental, can.text_document_sync.?.text_document_sync_kind);
    try lsp.tell(&client, io, types.InitializedNotification, .{});
    try testing.expectEqual(@as(types.HoverRequest.Result, null), (try lsp.ask(&client, io, a, types.HoverRequest, place, .{})).result);
    try lsp.tell(&client, io, types.DidOpenTextDocumentNotification, opened("file:///a", 1, "one"));
    // Half of a pair, as a client sends one it cut an emoji in two with.
    try client.send(io,
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///a","version":2},"contentChanges":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"text":"\ud83d"}]}}
    );
    const said = try lsp.ask(&client, io, a, types.HoverRequest, place, .{});
    try testing.expectEqualStrings("\u{fffd}ne", said.result.?.contents.markup_content.value);
    // A change that does not read, whether as params or as a message: what the
    // next one counts from is not known, and it is not put anywhere.
    for ([_][]const u8{
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///a","version":3},"contentChanges":[{"range":{"start":{"line":0,"character":-1},"end":{"line":0,"character":1}},"text":"x"}]}}
        ,
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file:///a","version":3},"contentChanges":[{"text":"x"}]}
    }) |unread| {
        try client.send(io, unread);
        const part: types.TextDocumentContentChangeEvent = .{ .text_document_content_change_partial = .{ .range = first_character, .text = "O" } };
        try lsp.tell(&client, io, types.DidChangeTextDocumentNotification, changeOf("file:///a", 4, &.{part}));
        try testing.expectEqual(@as(types.HoverRequest.Result, null), (try lsp.ask(&client, io, a, types.HoverRequest, place, .{})).result);
        const whole: types.TextDocumentContentChangeEvent = .{ .text_document_content_change_whole_document = .{ .text = "one" } };
        try lsp.tell(&client, io, types.DidChangeTextDocumentNotification, changeOf("file:///a", 5, &.{whole}));
        const again = try lsp.ask(&client, io, a, types.HoverRequest, place, .{});
        try testing.expectEqualStrings("one", again.result.?.contents.markup_content.value);
    }
    try testing.expect(try lsp.ask(&client, io, a, types.ShutdownRequest, {}, .{}) == .result);
    try lsp.tell(&client, io, types.ExitNotification, {});
    try serving.await(io);
    try testing.expectEqual(@as(u8, 0), server.lifecycle.status());
}

test "a client and a server speak from initialize to exit" {
    try talk(testing.io);
}

test "a notification that does not read loses the document it names, and every one where it names none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    for ([_]struct { ?[]const u8, [2]bool }{
        .{ "{\"contentChanges\":7,\"textDocument\":{\"version\":\"x\",\"uri\":\"a\"}}", .{ false, true } },
        .{ "{\"textDocument\":{\"uri\":\"c\"}}", .{ true, true } },
        .{ "{\"textDocument\":{\"uri\":1}}", .{ false, false } },
        .{ null, .{ false, false } },
    }) |case| {
        const params, const known = case;
        var documents: Documents = .init(testing.allocator, .utf_16);
        defer documents.deinit();
        for ([_][]const u8{ "a", "b" }) |uri| _ = try documents.open(opened(uri, 1, "text"));
        try lsp.loseNamed(&documents, arena.allocator(), params, .literal("1KiB"));
        for ([_][]const u8{ "a", "b" }, known) |uri, is_known| try testing.expectEqual(is_known, documents.get(uri).?.text != null);
    }
}

/// An edit of the first line from one character to another.
fn edited(from: u32, to: u32, text: []const u8) types.TextDocumentContentChangeEvent {
    return .{ .text_document_content_change_partial = .{ .range = .{ .start = .{ .line = 0, .character = from }, .end = .{ .line = 0, .character = to } }, .text = text } };
}

fn inWhole(text: []const u8) types.TextDocumentContentChangeEvent {
    return .{ .text_document_content_change_whole_document = .{ .text = text } };
}

fn outgrow(gpa: std.mem.Allocator) !void {
    var documents: Documents = .init(gpa, .utf_16);
    defer documents.deinit();
    documents.longest = .fromRaw(4);
    const long = try documents.open(opened("a", 1, "five!"));
    try testing.expect(long.text == null and long.lines == null);
    try testing.expectEqualStrings("four", (try documents.open(opened("a", 1, "four"))).text.?);
    for ([_]struct { types.TextDocumentContentChangeEvent, ?[]const u8 }{
        .{ edited(0, 1, "4"), "4our" },
        .{ edited(0, 0, "x"), null },
        // Shorter again, by an edit counted in a text that is not kept.
        .{ edited(0, 2, ""), null },
        .{ inWhole("five!"), null },
        .{ inWhole("four"), "four" },
    }, 2..) |case, version| {
        const change, const wanted = case;
        const document = (try documents.change(changeOf("a", @intCast(version), &.{change}))).?;
        try testing.expectEqual(wanted == null, document.lines == null);
        if (wanted) |text| try testing.expectEqualStrings(text, document.text.?) else try testing.expect(document.text == null);
    }
}

test "a document longer than is kept is not known until it is given whole, and short enough" {
    try outgrow(testing.allocator);
    try testing.checkAllAllocationFailures(testing.allocator, outgrow, .{});
}

test "a document says whether its text may not be the client's, until it is given whole" {
    var documents: Documents = .init(testing.allocator, .utf_16);
    defer documents.deinit();
    try testing.expect(!(try documents.open(opened("a", 1, "\u{1f600}x"))).mayDiffer());
    for ([_]struct { types.TextDocumentContentChangeEvent, bool }{
        .{ edited(2, 3, "y"), false },
        .{ edited(1, 2, ""), true },
        .{ edited(0, 1, "plain"), true },
        .{ inWhole("plain"), false },
        .{ edited(0, 1, "\u{fffd}"), true },
        .{ inWhole("\u{fffd}"), true },
    }, 2..) |case, version| {
        const change, const may_differ = case;
        const document = (try documents.change(changeOf("a", @intCast(version), &.{change}))).?;
        try testing.expectEqual(may_differ, document.mayDiffer());
    }
    _ = try documents.change(changeOf("a", 9, &.{inWhole("plain")}));
    try testing.expect(documents.lose("a", 10));
    try testing.expect(documents.get("a").?.mayDiffer());
}

test "whichever allocation fails as messages are taken, a document is as the client has it or not known" {
    const io = testing.io;
    const messages = [_][]const u8{
        \\{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"a","languageId":"river","version":1,"text":"one"}}}
        ,
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"a","version":2},"contentChanges":[{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":1}},"text":"O"}]}}
        ,
        \\{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"a","version":3},"contentChanges":[{"range":{"start":{"line":0,"character":1},"end":{"line":0,"character":2}},"text":"2"}]}}
        ,
    };
    var sent: Io.Writer.Allocating = .init(testing.allocator);
    defer sent.deinit();
    for (messages) |message| try sent.writer.print("Content-Length: {d}\r\n\r\n{s}", .{ message.len, message });
    var lost: usize = 0;
    for (0..1000) |index| {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{ .fail_index = index });
        var in: Io.Reader = .fixed(sent.written());
        var out: Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        var server: Server = .{
            .peer = .initStream(failing.allocator(), .causeless(&out.writer), lsp.peer_options),
            .lifecycle = .{ .state = .running },
            .documents = .init(testing.allocator, .utf_16),
            .failing = &failing,
        };
        defer server.documents.deinit();
        defer server.peer.deinit(io);
        server.handler.lostFn = Server.losing;
        try server.serve(io, .causeless(&in));
        const text = if (server.documents.get("a")) |document| document.text else null;
        if (!failing.has_induced_failure) {
            try testing.expectEqualStrings("O2e", text.?);
            return testing.expect(lost != 0);
        }
        if (text) |known| try testing.expectEqualStrings("O2e", known) else lost += 1;
    }
    return error.NeverWhole;
}

test "a value too large to read is told from one that is not its type's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Values are many times longer than they are written.
    const item = "{\"label\":\"a completion of some length\"}";
    var long: Io.Writer.Allocating = .init(a);
    try long.writer.writeAll("[" ++ item);
    for (0..1000) |_| try long.writer.writeAll("," ++ item);
    try long.writer.writeByte(']');
    const many = try lsp.read([]const types.CompletionItem, a, long.written(), .fromRaw(@intCast(long.written().len)));
    try testing.expectEqual(@as(usize, 1001), many.len);
    try expect.failure(error.TooLarge, lsp.read([]const types.CompletionItem, a, long.written(), .literal("1KiB")));
    try expect.failure(error.Malformed, lsp.read([]const types.CompletionItem, a, "[{}]", .literal("1KiB")));
}

test "an answer is written however deep an honest one nests, and a request or a notification no deeper than is read" {
    const io = testing.io;
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var peer: Peer = .initStream(testing.allocator, .causeless(&out.writer), .{});
    defer peer.deinit(io);
    var ranges: [400]types.SelectionRange = undefined;
    for (&ranges, 0..) |*range, i| range.* = .{ .range = first_character, .parent = if (i == 0) null else &ranges[i - 1] };
    try expect.failure(error.NotJson, peer.notify(io, "deep", ranges[ranges.len - 1]));
    try testing.expectEqualStrings("", out.written());
    const asked = try peer.admit(io, .{ .id = .{ .integer = 1 }, .method = types.SelectionRangeRequest.method, .params = null });
    try asked.answer(io, ranges[ranges.len - 1 ..]);
    try testing.expectEqual(ranges.len, std.mem.count(u8, out.written(), "\"range\""));
}
