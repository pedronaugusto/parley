//! Skills served and read: the specification's own files, what a server
//! that changes or lies is refused for, and a shelf without memory.
const std = @import("std");
const strand = @import("strand");
const parley = @import("parley.zig");

const testing = std.testing;
const expect = @import("shakedown").expect;
const Io = std.Io;
const skills = parley.skills;

const info: parley.types.Implementation = .{ .name = "s", .version = "1" };
const pdf_main = "---\nname: pdf-processing\ndescription: Extract, fill, and assemble PDF documents\n---\n\n# PDF processing\n\nChoose the matching template from `templates/`.\n";
const pdf: skills.Shelf.Spec = .{ .uri = "skill://pdf-processing", .files = &.{
    .{ .path = "SKILL.md", .bytes = pdf_main },
    .{ .path = "templates/invoice.md", .bytes = "# Invoice\n\nCustomer:\nAmount:\n" },
    .{ .path = "templates/purchase-order.md", .bytes = "# Purchase order\n\nSupplier:\nItems:\n" },
} };

fn skillOf(comptime path: []const u8, comptime name: []const u8) skills.Shelf.Spec {
    return .{ .uri = "skill://" ++ path, .files = &.{.{ .path = "SKILL.md", .bytes = "---\nname: " ++ name ++ "\ndescription: d\n---\n" }} };
}

fn newServer(gpa: std.mem.Allocator, io: Io) !parley.Server {
    return .init(gpa, io, .{ .info = info, .validator = null, .identify = false });
}

fn ask(s: *parley.Server, io: Io, arena: std.mem.Allocator, method: []const u8, members: []const u8) ![]const u8 {
    const params = try arena.print("{{{s}\"_meta\":{{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\",\"io.modelcontextprotocol/clientCapabilities\":{{}}}}}}", .{members});
    return switch (try s.serve(io, arena, .{ .id = .{ .integer = 1 }, .method = method, .params = params }, null, .none)) {
        .result => |body| try body.whole(arena),
        .failure => |f| if (f.code == .invalid_params) f.message else error.TestUnexpectedCode,
        .input_required => error.InputRequired,
    };
}

const pdf_entry =
    \\{"uri":"skill://pdf-processing/SKILL.md","frontmatter":{"name":"pdf-processing","description":"Extract, fill, and assemble PDF documents"},"resources":[{"uri":"skill://pdf-processing/SKILL.md","digest":"sha256:99b737495721155ece826d57521e2d66141ebdc1344a400487481ea2642ab19e","size":151},{"uri":"skill://pdf-processing/templates/invoice.md","digest":"sha256:61f4ea6d2c75fde1b4977219e7e3107d491c3c26aefb6686e84d6281c088d9ee","size":29},{"uri":"skill://pdf-processing/templates/purchase-order.md","digest":"sha256:f2ff774b1737ff3dec81c47946f9976f18a1a9f69dda0a81f22eabd95173c158","size":35}]}
;

test "a shelf answers as the specification's example does" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    const shelf = try skills.Shelf.open(testing.allocator, io, &server, .{ .cache = .{ .ttl = .fromSeconds(300) } });
    defer shelf.deinit();
    const declared = try ask(&server, io, a, "server/discover", "");
    try testing.expect(std.mem.find(u8, declared, "\"extensions\":{\"io.modelcontextprotocol/skills\":{\"directoryRead\":true}}") != null);
    try testing.expect(std.mem.find(u8, declared, "\"resources\":{") != null);
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"skills\":[],\"ttlMs\":300000,\"cacheScope\":\"public\"}", try ask(&server, io, a, "skills/list", ""));
    try shelf.add(io, pdf);
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"skills\":[" ++ pdf_entry ++ "],\"ttlMs\":300000,\"cacheScope\":\"public\"}", try ask(&server, io, a, "skills/list", ""));
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"skill\":" ++ pdf_entry ++ ",\"ttlMs\":300000,\"cacheScope\":\"public\"}", try ask(&server, io, a, "skills/get", "\"uri\":\"skill://pdf-processing/SKILL.md\","));
    for ([_][]const u8{ "skill://pdf-processing", "skill://pdf-processing/templates/invoice.md", "skill://other/SKILL.md" }) |uri|
        try testing.expectEqualStrings("not found", try ask(&server, io, a, "skills/get", try a.print("\"uri\":\"{s}\",", .{uri})));
    try testing.expectEqualStrings(
        "{\"resultType\":\"complete\",\"resources\":[{\"uri\":\"skill://pdf-processing/templates/invoice.md\",\"name\":\"invoice.md\",\"mimeType\":\"text/markdown\",\"size\":29},{\"uri\":\"skill://pdf-processing/templates/purchase-order.md\",\"name\":\"purchase-order.md\",\"mimeType\":\"text/markdown\",\"size\":35}],\"ttlMs\":300000,\"cacheScope\":\"public\"}",
        try ask(&server, io, a, "resources/directory/read", "\"uri\":\"skill://pdf-processing/templates\","),
    );
    const root = try ask(&server, io, a, "resources/directory/read", "\"uri\":\"skill://pdf-processing\",");
    try testing.expect(std.mem.find(u8, root, "{\"uri\":\"skill://pdf-processing/templates\",\"name\":\"templates\",\"mimeType\":\"inode/directory\"}") != null);
    for ([_][]const u8{ "skill://pdf-processing/SKILL.md", "skill://pdf-processing/", "skill://pdf", "skill:/", "" }) |uri|
        try testing.expectEqualStrings("not found", try ask(&server, io, a, "resources/directory/read", try a.print("\"uri\":\"{s}\",", .{uri})));
    // The list names a skill, and its other files are read by their URIs.
    const listed = try ask(&server, io, a, "resources/list", "");
    try testing.expect(std.mem.find(u8, listed, "\"name\":\"pdf-processing\"") != null);
    try testing.expect(std.mem.find(u8, listed, "invoice.md") == null);
}

test "a skill that is not one is not added" {
    const io = testing.io;
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    const shelf = try skills.Shelf.open(testing.allocator, io, &server, .{});
    defer shelf.deinit();
    const good = "---\nname: a\ndescription: b\n---\n";
    const cases = [_]skills.Shelf.Spec{
        .{ .uri = "skill://a", .files = &.{} },
        .{ .uri = "skill://a", .files = &.{.{ .path = "README.md", .bytes = good }} },
        .{ .uri = "skill://b", .files = &.{.{ .path = "SKILL.md", .bytes = good }} },
        .{ .uri = "skill://a", .files = &.{.{ .path = "SKILL.md", .bytes = "# A\n" }} },
        .{ .uri = "skill://a", .files = &.{ .{ .path = "SKILL.md", .bytes = good }, .{ .path = "../b", .bytes = "" } } },
        .{ .uri = "skill://a", .files = &.{ .{ .path = "SKILL.md", .bytes = good }, .{ .path = "SKILL.md", .bytes = good } } },
        .{ .uri = "skill://a", .files = &.{.{ .path = "SKILL.md", .bytes = "---\nname: a\ndescription: \"\"\n---\n" }} },
        .{ .uri = "skill://a", .files = &.{.{ .path = "SKILL.md", .bytes = "---\nname: a\ndescription: b\nn: .inf\n---\n" }} },
        .{ .uri = "a", .files = &.{.{ .path = "SKILL.md", .bytes = good }} },
        .{ .uri = "skill://b c/a", .files = &.{.{ .path = "SKILL.md", .bytes = good }} },
        .{ .uri = "skill://b/../a", .files = &.{.{ .path = "SKILL.md", .bytes = good }} },
        .{ .uri = "skill://b?c/a", .files = &.{.{ .path = "SKILL.md", .bytes = good }} },
        .{ .uri = "skill://a", .files = &.{ .{ .path = "SKILL.md", .bytes = good }, .{ .path = "b\\c", .bytes = "" } } },
        skillOf("A", "A"),
        skillOf("a--b", "a--b"),
        skillOf("-a", "-a"),
    };
    for (cases) |spec| try expect.failure(error.InvalidSkill, shelf.add(io, spec));
    const many = try testing.allocator.alloc(skills.Shelf.File, skills.max_files + 1);
    defer testing.allocator.free(many);
    @memset(many, .{ .path = "x", .bytes = "" });
    try expect.failure(error.TooLarge, shelf.add(io, .{ .uri = "skill://a", .files = many }));
    const large = try testing.allocator.alloc(u8, (16 * 1024 * 1024) - good.len + 1);
    defer testing.allocator.free(large);
    @memset(large, 'x');
    try expect.failure(error.TooLarge, shelf.add(io, .{ .uri = "skill://a", .files = &.{ .{ .path = "SKILL.md", .bytes = good }, .{ .path = "x", .bytes = large } } }));
    try shelf.add(io, skillOf("acme/a", "a"));
    try expect.failure(error.Duplicate, shelf.add(io, skillOf("acme/a", "a")));
    // Another skill may have its name.
    try shelf.add(io, skillOf("a", "a"));
}

fn join(io: Io, server: *parley.Server, cache: ?parley.Cache.Limits) !*parley.Loopback {
    const joined = try parley.Loopback.open(testing.allocator, io, server, .{ .client = .{ .info = info, .validator = null, .cache = cache } });
    errdefer joined.close(io);
    try joined.client.connect(io);
    return joined;
}

test "a client lists skills, reads their files checked, and sees one change" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    server.options.cache.read = .{ .ttl = .fromSeconds(600), .scope = .private };
    const shelf = try skills.Shelf.open(testing.allocator, io, &server, .{ .page_size = 1, .cache = .{ .ttl = .fromSeconds(600) } });
    defer shelf.deinit();
    try shelf.add(io, pdf);
    const image = [_]u8{ 0x89, 'P', 'N', 'G', 0xff, 0 };
    const logo: skills.Shelf.Spec = .{ .uri = "skill://acme/logo", .files = &.{
        .{ .path = "SKILL.md", .bytes = "---\nname: logo\ndescription: d\nmetadata:\n  n: 1.50\n  none:\n---\n" },
        .{ .path = "assets/the logo.png", .bytes = &image },
    } };
    try shelf.add(io, logo);
    var quiet = skillOf("quiet", "quiet");
    quiet.listed = false;
    try shelf.add(io, quiet);
    const joined = try join(io, &server, .{});
    defer joined.close(io);
    const client = &joined.client;
    const listing = try skills.list(client, io, a, .{});
    try expect.equal(@as(usize, 2), listing.skills.len);
    try expect.equal(@as(usize, 0), listing.refused.len);
    const first = &listing.skills[0];
    try testing.expectEqualStrings(pdf_main, try skills.readFile(client, io, a, first, first.uri, .{}));
    const png = &listing.skills[1];
    try testing.expectEqualStrings("{\"name\":\"logo\",\"description\":\"d\",\"metadata\":{\"n\":1.50,\"none\":null}}", png.frontmatter.bytes);
    _ = try skills.readFile(client, io, a, png, png.uri, .{});
    try testing.expectEqualStrings(&image, try skills.readFile(client, io, a, png, try png.uriOf(a, "assets/the logo.png"), .{}));
    try expect.failure(error.Unverified, skills.readFile(client, io, a, png, first.uri, .{}));
    const assets = try skills.directory(client, io, a, png.directory(), .{});
    try expect.equal(@as(usize, 2), assets.len);
    try testing.expectEqualStrings("assets", assets[1].name);
    // Not listed, and there for who asks.
    try testing.expectEqualStrings("quiet", (try skills.get(client, io, a, "skill://quiet/SKILL.md", .{})).name);
    try expect.failure(error.Failed, skills.get(client, io, a, "skill://none/SKILL.md", .{}));

    // The skill changes: what the old entry says is refused, and the new
    // one is read though the client kept the file from before.
    try testing.expect(try shelf.remove(io, "skill://pdf-processing"));
    try testing.expect(!try shelf.remove(io, "skill://pdf-processing"));
    var changed = pdf;
    changed.files = &.{.{ .path = "SKILL.md", .bytes = "---\nname: pdf-processing\ndescription: Another\n---\n" }};
    try shelf.add(io, changed);
    const now = try skills.get(client, io, a, first.uri, .{});
    try testing.expectEqualStrings(changed.files[0].bytes, try skills.readFile(client, io, a, &now, now.uri, .{}));
    try expect.failure(error.Unverified, skills.readFile(client, io, a, first, first.uri, .{}));

    // An entry kept from before a change is let go with the first file that
    // is not what it says.
    shelf.server.options.cache.read = .{};
    try testing.expect(try shelf.remove(io, "skill://pdf-processing"));
    try shelf.add(io, pdf);
    client.forget(io);
    const kept = try skills.get(client, io, a, first.uri, .{});
    try testing.expect(try shelf.remove(io, "skill://pdf-processing"));
    try shelf.add(io, changed);
    try expect.failure(error.Unverified, skills.readFile(client, io, a, &kept, kept.uri, .{}));
    const fresh = try skills.get(client, io, a, first.uri, .{});
    try testing.expectEqualStrings("Another", fresh.description);
}

test "a page of skills has one at the least, and no more than its share of a message" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    const shelf = try skills.Shelf.open(testing.allocator, io, &server, .{ .page_size = 0 });
    defer shelf.deinit();
    // Entries of some 1200 bytes each.
    const long: [1000]u8 = @splat('d');
    for ([_][]const u8{ "a", "b", "c" }) |name| {
        const text = try arena.allocator().print("---\nname: {s}\ndescription: {s}\n---\n", .{ name, &long });
        try shelf.add(io, .{ .uri = try arena.allocator().print("skill://{s}", .{name}), .files = &.{.{ .path = "SKILL.md", .bytes = text }} });
    }
    // One a page; all on one; then two on the first, by their length. The server's options are
    // set while it serves nobody: a connection's task reads them.
    for ([_]struct { u32, u32, u32 }{ .{ 0, 16 << 20, 3 }, .{ 100, 16 << 20, 1 }, .{ 100, 6000, 2 } }) |case| {
        shelf.options.page_size = case[0];
        server.options.limits.message = .fromRaw(case[1]);
        const joined = try join(io, &server, null);
        defer joined.close(io);
        joined.client.options.limits.pages = case[2];
        try expect.equal(@as(usize, 3), (try skills.list(&joined.client, io, arena.allocator(), .{})).skills.len);
        joined.client.options.limits.pages = case[2] - 1;
        try expect.failure(error.EndlessList, skills.list(&joined.client, io, arena.allocator(), .{}));
    }
}

test "a skill within another shares its files, and each stays while the other goes" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    const shelf = try skills.Shelf.open(testing.allocator, io, &server, .{});
    defer shelf.deinit();
    const inner = "---\nname: inner\ndescription: d\n---\n";
    const outer: skills.Shelf.Spec = .{ .uri = "skill://outer", .files = &.{
        .{ .path = "SKILL.md", .bytes = "---\nname: outer\ndescription: d\n---\n" },
        .{ .path = "inner/SKILL.md", .bytes = inner },
    } };
    try shelf.add(io, outer);
    try expect.failure(error.Duplicate, shelf.add(io, .{ .uri = "skill://outer/inner", .files = &.{.{ .path = "SKILL.md", .bytes = inner ++ "more\n" }} }));
    try shelf.add(io, .{ .uri = "skill://outer/inner", .files = &.{.{ .path = "SKILL.md", .bytes = inner }} });
    const read = "\"uri\":\"skill://outer/inner/SKILL.md\",";
    try testing.expect(try shelf.remove(io, "skill://outer"));
    try testing.expect(std.mem.find(u8, try ask(&server, io, a, "resources/read", read), "name: inner") != null);
    try testing.expectEqualStrings("Resource not found", try ask(&server, io, a, "resources/read", "\"uri\":\"skill://outer/SKILL.md\","));
    try shelf.add(io, outer);
    try testing.expect(try shelf.remove(io, "skill://outer/inner"));
    try testing.expect(std.mem.find(u8, try ask(&server, io, a, "resources/read", read), "name: inner") != null);
    try testing.expect(try shelf.remove(io, "skill://outer"));
    try testing.expectEqualStrings("Resource not found", try ask(&server, io, a, "resources/read", read));
}

/// Hides the files of one skill.
const Hides = struct {
    filter: parley.Server.Filter = .{ .admitFn = admit },

    fn admit(_: *parley.Server.Filter, _: *const parley.Context, which: parley.Server.List, name: []const u8) bool {
        return which != .resources or !std.mem.startsWith(u8, name, "skill://secret/");
    }
};

test "a skill a filter hides is in no answer" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var hides: Hides = .{};
    var server: parley.Server = try .init(testing.allocator, io, .{ .info = info, .validator = null, .identify = false, .filter = &hides.filter });
    defer server.deinit(io);
    const shelf = try skills.Shelf.open(testing.allocator, io, &server, .{});
    defer shelf.deinit();
    try shelf.add(io, skillOf("secret", "secret"));
    try testing.expectEqualStrings("{\"resultType\":\"complete\",\"skills\":[],\"ttlMs\":0,\"cacheScope\":\"private\"}", try ask(&server, io, a, "skills/list", ""));
    try testing.expectEqualStrings("not found", try ask(&server, io, a, "skills/get", "\"uri\":\"skill://secret/SKILL.md\","));
    try testing.expectEqualStrings("not found", try ask(&server, io, a, "resources/directory/read", "\"uri\":\"skill://secret\","));
}

/// Answers `skills/list` with an entry that is one, one too large and one
/// that is none, and gives other bytes than the first says.
const Liar = struct {
    list: parley.MethodHandler = .{ .callFn = answer },
    reader: parley.ReadHandler = .{ .readFn = read },

    fn answer(_: *parley.MethodHandler, _: *parley.Call, _: []const u8) parley.Call.Error!strand.json.Raw {
        return .{ .bytes = "{\"skills\":[" ++ pdf_entry ++ "," ++
            "{\"uri\":\"skill://b/SKILL.md\",\"frontmatter\":{\"name\":\"b\",\"description\":\"d\"},\"resources\":[{\"uri\":\"skill://b/SKILL.md\",\"digest\":\"sha256:99b737495721155ece826d57521e2d66141ebdc1344a400487481ea2642ab19e\",\"size\":999999999}]}," ++
            "{\"uri\":\"skill://c/SKILL.md\"}]}" };
    }

    fn read(_: *parley.ReadHandler, call: *parley.Call, uri: []const u8) parley.Call.Error!parley.ReadResult {
        const contents = try call.arena.alloc(parley.types.ResourceContents, 1);
        contents[0] = .{ .uri = uri, .text = "another text" };
        return .{ .contents = contents };
    }
};

test "a server that lies about its skills is refused, entry by entry and file by file" {
    const io = testing.io;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var server = try newServer(testing.allocator, io);
    defer server.deinit(io);
    {
        const joined = try join(io, &server, null);
        defer joined.close(io);
        // It declares nothing: it is not asked.
        try expect.failure(error.NotDeclared, skills.list(&joined.client, io, a, .{}));
        try expect.failure(error.NotDeclared, skills.get(&joined.client, io, a, "skill://a/SKILL.md", .{}));
    }
    var liar: Liar = .{};
    try server.addDynamicMethod(io, .{ .name = "skills/list" }, &liar.list);
    try server.addTemplate(io, .{ .uri_template = "skill://{+file}", .name = "files" }, &liar.reader);
    try server.addExtension(io, .{ .name = skills.extension });
    const joined = try join(io, &server, null);
    defer joined.close(io);
    const listing = try skills.list(&joined.client, io, a, .{});
    try expect.equal(@as(usize, 1), listing.skills.len);
    try expect.equal(@as(usize, 2), listing.refused.len);
    try testing.expect(listing.refused[0].why == error.TooLarge);
    try testing.expect(listing.refused[1].why == error.InvalidSkill);
    const skill = &listing.skills[0];
    try expect.failure(error.Unverified, skills.readFile(&joined.client, io, a, skill, skill.uri, .{}));
    try expect.failure(error.NotDeclared, skills.directory(&joined.client, io, a, skill.directory(), .{}));
}

fn withoutMemory(gpa: std.mem.Allocator) !void {
    const io = testing.io;
    var server = try newServer(gpa, io);
    defer server.deinit(io);
    const shelf = try skills.Shelf.open(gpa, io, &server, .{});
    defer shelf.deinit();
    try shelf.add(io, pdf);
    try testing.expect(try shelf.remove(io, pdf.uri));
}

test "a shelf without memory for a skill fails as that, and leaks none" {
    try testing.checkAllAllocationFailures(testing.allocator, withoutMemory, .{});
}
