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
    try testing.expectEqualStrings("two", documents.get("b").?.text.?);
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
    handler: Peer.Handler = .{ .requestFn = asked, .notificationFn = told },
    peer: Peer,
    lifecycle: Lifecycle = .{},
    documents: Documents,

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
        const params = lsp.read(types.InitializeParams, arena.allocator(), q.params, .literal("1MiB")) catch {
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
        const params = lsp.read(types.HoverParams, arena.allocator(), q.params, .literal("1MiB")) catch
            return q.refuse(io, .invalid_params, "these are no params of a hover", null);
        const document = s.documents.get(params.text_document.uri) orelse return q.answerLater(io, @as(types.HoverRequest.Result, null));
        return q.answerLater(io, @as(types.HoverRequest.Result, .{ .contents = .{ .markup_content = .{ .kind = .plaintext, .value = document.text.? } } }));
    }

    fn told(h: *Peer.Handler, _: Io, arena: std.mem.Allocator, n: jsonrpc.Notification) Peer.Handler.Error!void {
        const s: *Server = @alignCast(@fieldParentPtr("handler", h));
        switch (s.lifecycle.notification(n.method)) {
            .exit => return error.Ended,
            .ignored => return,
            .heard => {},
        }
        if (std.mem.eql(u8, n.method, types.DidOpenTextDocumentNotification.method)) {
            const params = lsp.read(types.DidOpenTextDocumentParams, arena, n.params, .literal("1MiB")) catch return;
            _ = try s.documents.open(params);
        } else if (std.mem.eql(u8, n.method, types.DidChangeTextDocumentNotification.method)) {
            const params = lsp.read(types.DidChangeTextDocumentParams, arena, n.params, .literal("1MiB")) catch return;
            _ = try s.documents.change(params);
        }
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
    try testing.expect(try lsp.ask(&client, io, a, types.ShutdownRequest, {}, .{}) == .result);
    try lsp.tell(&client, io, types.ExitNotification, {});
    try serving.await(io);
    try testing.expectEqual(@as(u8, 0), server.lifecycle.status());
}

test "a client and a server speak from initialize to exit" {
    try talk(testing.io);
}
