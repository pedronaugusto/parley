//! Views served and read, a tool's link to one, and the policies a host
//! writes from what a view that is not trusted declares.
const std = @import("std");
const parley = @import("parley.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const apps = parley.apps;

const info: parley.types.Implementation = .{ .name = "s", .version = "1" };

fn newServer(gpa: std.mem.Allocator, io: Io) !parley.Server {
    return .init(gpa, io, .{ .info = info, .validator = null, .identify = false });
}

/// Says whether its client shows views.
fn forecast(call: *parley.Call) parley.Call.Error![]const u8 {
    return if (try apps.isShownTo(call)) "shown" else "told";
}

const view: apps.View = .{
    .uri = "ui://weather/forecast",
    .name = "forecast",
    .html = "<!DOCTYPE html><title>Forecast</title>",
    .wants = .{
        .origins = .{ .connect = &.{"https://api.openweathermap.org"}, .resource = &.{"https://cdn.jsdelivr.net"} },
        .permissions = .{ .geolocation = true },
        .border = true,
    },
};

test "a view crosses as the specification writes it, and comes back as it was" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    try apps.addView(&server, io, view);
    try apps.addView(&server, io, .{ .uri = "ui://weather/plain", .name = "plain", .html = "<p>", .listed = true });
    try server.addTool(io, .{ .name = "forecast", .meta = try apps.toolMeta(a, .{ .view = view.uri }) }, forecast);
    try server.addTool(io, .{ .name = "refresh", .meta = try apps.toolMeta(a, .{ .view = view.uri, .model = false }) }, forecast);
    for ([_]parley.Revision{ .@"2026-07-28", .@"2025-11-25" }) |revision| {
        const joined = try parley.Loopback.open(testing.allocator, io, &server, .{ .client = .{
            .info = info,
            .validator = null,
            .revisions = &.{revision},
            .extensions = &.{apps.client_extension},
        } });
        defer joined.close(io);
        const client = &joined.client;
        try client.connect(io);
        const contents = try client.readResource(io, a, view.uri, .{});
        try testing.expectEqualStrings("text/html;profile=mcp-app", contents[0].mime_type.?);
        try testing.expectEqualStrings(
            "{\"ui\":{\"csp\":{\"connectDomains\":[\"https://api.openweathermap.org\"],\"resourceDomains\":[\"https://cdn.jsdelivr.net\"]},\"permissions\":{\"geolocation\":{}},\"prefersBorder\":true}}",
            contents[0].meta.?.bytes,
        );
        const page = try apps.read(client, io, a, view.uri, .{});
        try testing.expectEqualStrings(view.html, page.html);
        try testing.expectEqualDeep(view.wants, page.wants);
        try testing.expectEqualDeep(apps.Wants{}, (try apps.read(client, io, a, "ui://weather/plain", .{})).wants);
        // Hosts find a view by its tool.
        try expect.equal(@as(usize, 1), (try client.listResources(io, a, .{})).len);
        const tools = try client.listTools(io, a, .{});
        try testing.expectEqualStrings("{\"ui\":{\"resourceUri\":\"ui://weather/forecast\",\"visibility\":[\"app\"]}}", tools[1].meta.?.bytes);
        try testing.expectEqualDeep(apps.Link{ .view = view.uri }, try apps.linkOf(a, &tools[0], .{}));
        try testing.expectEqualDeep(apps.Link{ .view = view.uri, .model = false }, try apps.linkOf(a, &tools[1], .{}));
        try testing.expectEqualStrings("shown", (try client.callTool(io, a, "forecast", .{}, .{})).content[0].text.text);
    }
    const plain = try parley.Loopback.open(testing.allocator, io, &server, .{ .client = .{ .info = info, .validator = null } });
    defer plain.close(io);
    try plain.client.connect(io);
    try testing.expectEqualStrings("told", (try plain.client.callTool(io, a, "forecast", .{}, .{})).content[0].text.text);
}

fn linkFrom(arena: std.mem.Allocator, meta: ?[]const u8) !apps.Link {
    const tool: parley.types.Tool = .{ .name = "t", .input_schema = .{ .bytes = "{}" }, .meta = if (meta) |bytes| .{ .bytes = bytes } else null };
    return apps.linkOf(arena, &tool, .{});
}

test "a tool is for whom its link says, and for no one known where it does not read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("{\"ui\":{\"visibility\":[\"model\"]}}", try apps.toolMeta(a, .{ .app = false }));
    try testing.expectEqualStrings("{\"ui\":{\"visibility\":[]}}", try apps.toolMeta(a, .{ .app = false, .model = false }));
    try testing.expectError(error.InvalidView, apps.toolMeta(a, .{ .view = "https://example.com" }));
    try testing.expectEqualDeep(apps.Link{}, try linkFrom(a, null));
    try testing.expectEqualDeep(apps.Link{}, try linkFrom(a, "{\"other\":1}"));
    try testing.expectEqualDeep(apps.Link{ .app = false }, try linkFrom(a, "{\"ui\":{\"visibility\":[\"model\",\"later\"]}}"));
    try testing.expectEqualDeep(apps.Link{ .model = false, .app = false }, try linkFrom(a, "{\"ui\":{\"visibility\":[]}}"));
    for ([_][]const u8{ "[]", "{\"ui\":3}", "{\"ui\":{\"visibility\":\"model\"}}", "{\"ui\":{\"resourceUri\":\"file:///etc/passwd\"}}", "{\"ui\":{\"resourceUri\":\"ui://\"}}" }) |meta|
        try testing.expectError(error.InvalidView, linkFrom(a, meta));
}

test "a view that is none is not added" {
    const io = testing.io;
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    const cases = [_]apps.View{
        .{ .uri = "https://example.com", .name = "v", .html = "" },
        .{ .uri = "ui://", .name = "v", .html = "" },
        .{ .uri = "ui://v w", .name = "v", .html = "" },
        .{ .uri = "ui://v\r\nx", .name = "v", .html = "" },
        .{ .uri = "ui://v", .name = "v", .html = "\xff" },
        .{ .uri = "ui://v", .name = "v", .html = "", .wants = .{ .origins = .{ .frame = &.{"example.com"} } } },
        .{ .uri = "ui://v", .name = "v", .html = "", .wants = .{ .origins = .{ .base = &.{"*"} } } },
    };
    for (cases) |case| try expect.failure(error.InvalidView, apps.addView(&server, io, case));
}

/// Gives contents of any shape for a view.
const Odd = struct {
    contents: parley.types.ResourceContents,

    fn read(odd: *Odd, _: *parley.Call, _: []const u8) parley.Call.Error!parley.ReadResult {
        return .{ .contents = (&odd.contents)[0..1] };
    }
};

test "a server's view is refused where it is not one" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    var odd: Odd = .{ .contents = .{ .uri = "ui://v" } };
    try server.addResourceFor(io, .{ .uri = "ui://v", .name = "v" }, &odd, Odd.read);
    const joined = try parley.Loopback.open(testing.allocator, io, &server, .{ .client = .{ .info = info, .validator = null } });
    defer joined.close(io);
    try joined.client.connect(io);
    odd.contents = .{ .uri = "ui://v", .mime_type = apps.mime_type, .blob = "PHA+" };
    try testing.expectEqualStrings("<p>", (try apps.read(&joined.client, io, a, "ui://v", .{})).html);
    for ([_]parley.types.ResourceContents{
        .{ .uri = "ui://v", .mime_type = "text/html", .text = "<p>" },
        .{ .uri = "ui://v", .text = "<p>" },
        .{ .uri = "ui://w", .mime_type = apps.mime_type, .text = "<p>" },
        .{ .uri = "ui://v", .mime_type = apps.mime_type },
        .{ .uri = "ui://v", .mime_type = apps.mime_type, .blob = "?" },
        .{ .uri = "ui://v", .mime_type = apps.mime_type, .blob = "/w==" },
        .{ .uri = "ui://v", .mime_type = apps.mime_type, .text = "<p>", .meta = .{ .bytes = "{\"ui\":{\"csp\":[]}}" } },
    }) |contents| {
        odd.contents = contents;
        try expect.failure(error.InvalidView, apps.read(&joined.client, io, a, "ui://v", .{}));
    }
    try expect.failure(error.InvalidView, apps.read(&joined.client, io, a, "https://v", .{}));
}

fn policyOf(arena: std.mem.Allocator, origins: apps.Origins) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    try apps.writeContentPolicy(&out.writer, origins);
    return out.written();
}

test "a policy allows what was declared, and what is no origin adds nothing to it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const closed = "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; media-src 'self' data:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'self'";
    try testing.expectEqualStrings(closed, try policyOf(a, .{}));
    const malformed = [_][]const u8{ "*", "https:", "https://a; script-src *", "'unsafe-eval'", "data:", "https://", "https://*", "https://a b", "https://a/x;y", "https://a\n", "https://a:80x", "https://a:", "//a", "javascript://a", "https://a..b", "https://user@a" };
    for (malformed) |origin| try testing.expect(!apps.isOrigin(origin));
    try testing.expectEqualStrings(closed, try policyOf(a, .{ .connect = &malformed, .resource = &malformed, .frame = &malformed, .base = &malformed }));
    try testing.expectEqualStrings(
        "default-src 'none'; script-src 'self' 'unsafe-inline' https://*.b.example; style-src 'self' 'unsafe-inline' https://*.b.example; img-src 'self' data: https://*.b.example; media-src 'self' data: https://*.b.example; font-src 'self' https://*.b.example; connect-src 'self' wss://a.example:8443 https://a.example; frame-src https://c.example; object-src 'none'; base-uri https://d.example",
        try policyOf(a, .{
            .connect = &.{ "wss://a.example:8443", "*", "https://a.example" },
            .resource = &.{"https://*.b.example"},
            .frame = &.{"https://c.example"},
            .base = &.{"https://d.example"},
        }),
    );
    var out: Io.Writer.Allocating = .init(a);
    try apps.writeAllow(&out.writer, .{ .microphone = true, .clipboard_write = true });
    try testing.expectEqualStrings("microphone; clipboard-write", out.written());
}

fn withoutMemory(gpa: std.mem.Allocator) !void {
    const io = testing.io;
    var server = try newServer(gpa, io);
    defer server.deinit(io);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try apps.addView(&server, io, view);
    try server.addTool(io, .{ .name = "forecast", .meta = try apps.toolMeta(arena.allocator(), .{ .view = view.uri }) }, forecast);
}

test "a server without memory for a view fails as that, and leaks none" {
    try testing.checkAllAllocationFailures(testing.allocator, withoutMemory, .{});
}
