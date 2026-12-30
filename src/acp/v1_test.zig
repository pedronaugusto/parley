//! Version 1 on the wire: every example of its pages read and written back,
//! as it is and by way of `types`, and what neither way may lose or invent.
const std = @import("std");
const strand = @import("strand");
const testdata = @import("testdata");
const mcp = @import("../types.zig");
const wire = @import("../wire.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const testing = std.testing;
const json = strand.json;
const Allocator = std.mem.Allocator;
const Raw = json.Raw;
const limits = wire.limitsFor(wire.default_message);

/// `bytes` as a `T`, of which nothing is passed over.
fn read(comptime T: type, a: Allocator, bytes: ?[]const u8) !T {
    var skipped: types.Skipped = .{};
    const value = try v1.read(T, a, bytes, limits, &skipped);
    try testing.expectEqual(@as(usize, 0), skipped.names().len);
    return value;
}

/// A block of the protocol's pages (testdata/acp/README.md).
const Example = struct {
    name: []const u8,
    part: Part,
    of: []const u8,
    block: Raw,

    const Part = enum { params, result, @"error", fragment, extension };
};

/// A message's parts, of which a response has one.
const Message = struct { params: ?Raw = null, result: ?Raw = null, @"error": ?Raw = null };

/// The blocks that are not read here, and why.
const left_out = [_]struct { name: []const u8, why: []const u8 }{
    .{ .name = "extensibility2", .why = "a request of an extension's own" },
    .{ .name = "extensibility3", .why = "the answer to it" },
    .{ .name = "extensibility5", .why = "a notification of an extension's own" },
};

test "every example of the pages is read, and written back as it was" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var skipped: usize = 0;
    var lines = std.mem.tokenizeScalar(u8, testdata.file("acp/v1/examples.jsonl"), '\n');
    while (lines.next()) |line| {
        const example = try read(Example, a, line);
        errdefer std.log.err("{s}: {s}", .{ example.name, example.block.bytes });
        const is_left_out = for (left_out) |left| {
            if (std.mem.eql(u8, left.name, example.name)) break true;
        } else false;
        try testing.expectEqual(is_left_out, example.part == .extension);
        if (is_left_out) {
            skipped += 1;
            continue;
        }
        const message: Message = if (example.part == .fragment) .{} else try read(Message, a, example.block.bytes);
        switch (example.part) {
            .params => try expectParams(a, example.of, message.params.?),
            .result => try expectResult(a, example.of, message.result.?),
            .@"error" => try expectRound(types.Failure, a, message.@"error".?),
            .fragment => try expectFragment(a, example.of, example.block),
            .extension => return error.ExampleNotRead,
        }
    }
    try testing.expectEqual(left_out.len, skipped);
}

fn expectParams(a: Allocator, method: []const u8, bytes: Raw) !void {
    inline for (.{ v1.agent, v1.client, v1.either }) |Side| {
        inline for (@typeInfo(Side).@"struct".decl_names) |name| {
            const known = comptime @field(Side, name);
            if (std.mem.eql(u8, known.name, method)) return expectRound(known.Params, a, bytes);
        }
    }
    return error.NoSuchMethod;
}

fn expectResult(a: Allocator, method: []const u8, bytes: Raw) !void {
    inline for (.{ v1.agent, v1.client }) |Side| {
        inline for (@typeInfo(Side).@"struct".decl_names) |name| {
            const known = comptime @field(Side, name);
            if (comptime known.Result) |Result| {
                if (std.mem.eql(u8, known.name, method)) return expectRound(Result, a, bytes);
            }
        }
    }
    return error.NoSuchMethod;
}

fn expectFragment(a: Allocator, kind: []const u8, bytes: Raw) !void {
    const Options = struct { options: []const v1.Entry };
    const Capabilities = struct {
        client_capabilities: v1.ClientCan,

        pub const strand = .{ .rename_all = .camel_case };
    };
    inline for (.{
        .{ "content", types.Content },
        .{ "location", types.Location },
        .{ "tool_content", v1.ToolContent },
        .{ "mcp_server", v1.McpServer },
        .{ "config_option", v1.ConfigOption },
        .{ "auth_method", v1.AuthMethod },
        .{ "options", Options },
        .{ "initialize", Capabilities },
    }) |known| {
        if (std.mem.eql(u8, known[0], kind)) {
            try expectRound(known[1], a, bytes);
            // A way to sign in goes by way of `types` in its list.
            if (known[1] == v1.AuthMethod) try expectWays(a, &.{bytes});
            return;
        }
    }
    return error.NoSuchKind;
}

fn expectWays(a: Allocator, methods: []const Raw) !void {
    const answer: v1.Initialized = .{ .protocol_version = 1, .auth_methods = methods };
    var skipped: types.Skipped = .{};
    const ways = try answer.signIns(a, limits, &skipped);
    try testing.expectEqual(@as(usize, 0), skipped.names().len);
    const again = try v1.authMethods(a, ways, limits);
    try testing.expectEqual(methods.len, again.len);
    for (methods, again) |before, after| try expectSame(a, before, after);
}

/// `bytes` read as a `T` and written says what `bytes` did, and so it does
/// by way of `types`.
fn expectRound(comptime T: type, a: Allocator, bytes: Raw) !void {
    const value = try read(T, a, bytes.bytes);
    try expectSame(a, bytes, try encoded(a, value));
    try expectSame(a, bytes, try encoded(a, try through(T, a, value)));
}

fn encoded(a: Allocator, value: anytype) !Raw {
    return Raw.encode(a, value, mcp.valueOptions(a, limits));
}

/// Whether `after` says what the page's `before` does. A null on a page may
/// be left out: the members of a result it stands in are optional.
fn expectSame(a: Allocator, before: Raw, after: Raw) !void {
    const page = try before.parse(json.Value, a, .{ .limits = limits });
    const ours = try after.parse(json.Value, a, .{ .limits = limits });
    if (same(page, ours)) return;
    // They differ: this shows where.
    try testing.expectEqualStrings(before.bytes, after.bytes);
    return error.NotTheSame;
}

fn same(page: json.Value, ours: json.Value) bool {
    if (page == .array and ours == .array) {
        if (page.array.len != ours.array.len) return false;
        for (page.array, ours.array) |x, y| if (!same(x, y)) return false;
        return true;
    }
    if (page != .object or ours != .object) return page.eql(ours);
    for (page.object) |member| {
        const kept = ours.get(member.key) orelse {
            if (member.value == .null_value) continue;
            return false;
        };
        if (!same(member.value, kept)) return false;
    }
    // Nothing was added.
    for (ours.object) |member| if (page.get(member.key) == null) return false;
    return true;
}

/// `value` as `types` has it, and back; as it is, where it is all wire.
fn through(comptime T: type, a: Allocator, value: T) !T {
    var out = value;
    var skipped: types.Skipped = .{};
    switch (T) {
        v1.Updated => out.update = try throughUpdate(a, value.update),
        v1.Initialized => if (value.auth_methods != null) {
            out.auth_methods = try v1.authMethods(a, try value.signIns(a, limits, &skipped), limits);
        },
        v1.New, v1.Load => {
            out.mcp_servers = try throughServers(a, value.mcp_servers);
            out.config_options = try throughChosen(a, value.config_options);
        },
        v1.Reopen => {
            if (value.mcp_servers) |servers| out.mcp_servers = try throughServers(a, servers);
            out.config_options = try throughChosen(a, value.config_options);
        },
        v1.Opened, v1.Reopened => if (value.config_options) |options| {
            out.config_options = try v1.configOptions(a, try v1.settings(a, value.modes, options, limits, &skipped, "configOptions"));
        },
        v1.OptionsNow => out.config_options = try v1.configOptions(a, try v1.settings(a, null, value.config_options, limits, &skipped, "configOptions")),
        v1.ConfigOption => out = try .of(a, try value.plain(a, limits, &skipped, "")),
        v1.McpServer => out = .of(try value.plain()),
        v1.ToolContent => out = try .of(value.plain()),
        v1.SetOption => out = .of(value.session_id, try value.plain()),
        v1.AskPermission => out.tool_call = try .of(a, try value.tool_call.plain(a)),
        v1.Elicit => out = try .of(try value.plain()),
        v1.Stopped => out.stop_reason = try .of(value.stop_reason.plain()),
        else => {},
    }
    try testing.expectEqual(@as(usize, 0), skipped.names().len);
    return out;
}

fn throughUpdate(a: Allocator, update: v1.Update) !v1.Update {
    return switch (try saidBy(a, update)) {
        .update => |plain| v1.Update.of(a, plain, update == .tool_call),
        .commands => |now| .{ .available_commands_update = now },
        .mode => |now| .{ .current_mode_update = now },
        .settings => |now| .{ .config_option_update = .{ .config_options = try v1.configOptions(a, now.settings), .meta = now.meta } },
    };
}

fn saidBy(a: Allocator, update: v1.Update) !v1.Said {
    var skipped: types.Skipped = .{};
    const plain = try update.plain(a, limits, &skipped);
    try testing.expectEqual(@as(usize, 0), skipped.names().len);
    return plain;
}

fn throughServers(a: Allocator, servers: []const v1.McpServer) ![]const v1.McpServer {
    const out = try a.alloc(v1.McpServer, servers.len);
    for (out, servers) |*to, from| to.* = .of(try from.plain());
    return out;
}

fn throughChosen(a: Allocator, options: ?[]const v1.Chosen) !?[]const v1.Chosen {
    const chosen = options orelse return null;
    const out = try a.alloc(v1.Chosen, chosen.len);
    for (out, chosen) |*to, from| to.* = .of(try from.plain());
    return out;
}

fn said(a: Allocator, update: []const u8) !v1.Said {
    return saidBy(a, try read(v1.Update, a, update));
}

test "null in a tool call's update leaves the member as it was, and in a title's clears it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const tool = (try said(a, "{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t\",\"title\":null,\"content\":null,\"locations\":[],\"status\":\"failed\"}")).update.tool;
    try testing.expect(tool.title == .keep);
    try testing.expect(tool.content == .keep);
    try testing.expectEqual(@as(usize, 0), tool.locations.set.len);
    try testing.expect(tool.status.set == .failed);

    const info = (try said(a, "{\"sessionUpdate\":\"session_info_update\",\"title\":null}")).update.info;
    try testing.expect(info.title == .clear);
    try testing.expect(info.updated_at == .keep);

    const subagent = (try said(a, "{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"s\",\"capabilities\":{},\"cwd\":null}")).update.subagent;
    try testing.expectEqual(false, subagent.canCancel().set);
    try testing.expect(subagent.cwd == .clear);
    try testing.expect(subagent.title == .keep);
}

test "a kind of update nobody named is told by its name, and written back whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const bytes = "{\"sessionUpdate\":\"_ours.weather\",\"degrees\":21.50}";
    const update = try read(v1.Update, a, bytes);
    try testing.expectEqualStrings("_ours.weather", (try saidBy(a, update)).update.other);
    try testing.expectEqualStrings(bytes, (try encoded(a, update)).bytes);

    // The type of a plan and of a setting are kept so too.
    const plan = (try said(a, "{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"graph\",\"planId\":\"p\",\"edges\":[]}}")).update.plan;
    try testing.expectEqualStrings("p", plan.id.?);
    try testing.expectEqualStrings("{\"type\":\"graph\",\"planId\":\"p\",\"edges\":[]}", plan.what.other.bytes);
    const option = try read(v1.ConfigOption, a, "{\"type\":\"range\",\"id\":\"i\",\"name\":\"n\",\"max\":3}");
    var skipped: types.Skipped = .{};
    const setting = try option.plain(a, limits, &skipped, "");
    try testing.expectEqualStrings("i", setting.id);
    try testing.expectEqualStrings("{\"type\":\"range\",\"id\":\"i\",\"name\":\"n\",\"max\":3}", setting.value.other.bytes);
}

test "a known kind with a body that does not read is an error" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const bad = [_][]const u8{
        "{\"sessionUpdate\":\"agent_message_chunk\"}",
        "{\"sessionUpdate\":\"usage_update\",\"used\":1}",
        "{\"sessionUpdate\":\"usage_update\",\"used\":-1,\"size\":2}",
        "{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"items\",\"planId\":\"p\"}}",
        "{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"graph\"}}",
        // The first of a tool call has a title, and a compaction a status.
        "{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t\"}",
        "{\"sessionUpdate\":\"compaction_update\",\"compactionId\":\"c\"}",
        "{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t\",\"title\":5}",
        "{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"s\",\"cwd\":5}",
        "{\"sessionUpdate\":\"config_option_update\"}",
        "{\"update\":\"agent_message_chunk\"}",
        "[]",
        "",
    };
    for (bad) |bytes| {
        errdefer std.debug.print("{s}\n", .{bytes});
        try testing.expectError(error.Malformed, plainOf(a, bytes));
    }
}

/// What an update says, whatever of it had to be passed over.
fn plainOf(a: Allocator, bytes: []const u8) !v1.Said {
    var skipped: types.Skipped = .{};
    const update = try v1.read(v1.Update, a, bytes, limits, &skipped);
    return update.plain(a, limits, &skipped);
}

test "params left out are read as an empty object" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nothing = try read(v1.Done, a, null);
    try testing.expectEqualStrings("{}", (try encoded(a, nothing)).bytes);
    try testing.expectError(error.Malformed, read(v1.InSession, a, null));
}

test "what version 1 cannot say is not said" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const unsayable = [_]types.Update{
        .{ .message = .{ .from = .agent, .message_id = "m" } },
        .{ .terminal_chunk = .{ .id = "t", .data = "" } },
        .{ .other = "_ours.weather" },
        .{ .tool = .{ .id = "t", .title = .clear } },
        .{ .tool = .{ .id = "t", .content = .{ .set = &.{.{ .diff = .{ .changes = .{ .changes = &.{} } } }} } } },
        .{ .usage = .{ .used = .{ .set = 1 } } },
        .{ .compaction = .{ .id = "c" } },
        .{ .plan = .{ .what = .{ .markdown = .{ .content = "" } } } },
        // There is one place for a `_meta`, and the update's is in it.
        .{ .plan = .{ .what = .{ .items = &.{} }, .own_meta = .{ .bytes = "{}" } } },
    };
    for (unsayable) |update| try testing.expectError(error.Unsayable, v1.Update.of(a, update, false));

    // The first of a tool call has a title here.
    const untitled: types.Update = .{ .tool = .{ .id = "t" } };
    try testing.expectError(error.Unsayable, v1.Update.of(a, untitled, true));
    try testing.expectEqualStrings("{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t\"}", (try encoded(a, try v1.Update.of(a, untitled, false))).bytes);
    // A list cleared is an empty one.
    const emptied: types.Update = .{ .tool = .{ .id = "t", .content = .clear } };
    try testing.expectEqualStrings("{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t\",\"content\":[]}", (try encoded(a, try v1.Update.of(a, emptied, false))).bytes);

    try testing.expectError(error.Unsayable, v1.Stopped.Reason.of(.unsaid));
    try testing.expectError(error.Unsayable, v1.Stopped.Reason.of(.{ .failed = null }));
    const twice: types.SignIn = .{ .id = "i", .name = "n", .how = .{ .terminal = .{ .env = &.{ .{ .name = "A", .value = "1" }, .{ .name = "A", .value = "2" } } } } };
    try testing.expectError(error.Unsayable, v1.authMethods(a, &.{twice}, limits));
}

test "modes are one setting, and only where there are no config options" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const both =
        \\{"sessionId":"s","modes":{"currentModeId":"ask","availableModes":[{"id":"ask","name":"Ask"},{"id":"code","name":"Code"}]},
        \\"configOptions":[{"type":"boolean","id":"brave","name":"Brave","currentValue":false}]}
    ;
    const opened = try read(v1.Opened, a, both);
    var skipped: types.Skipped = .{};
    const options = try v1.settings(a, opened.modes, opened.config_options, limits, &skipped, "configOptions");
    try testing.expectEqual(@as(usize, 1), options.len);
    try testing.expectEqualStrings("brave", options[0].id);
    try testing.expectEqual(false, options[0].value.toggle);

    const modes = try v1.settings(a, opened.modes, null, limits, &skipped, "configOptions");
    try testing.expectEqual(@as(usize, 1), modes.len);
    try testing.expectEqualStrings("mode", modes[0].id);
    try testing.expect(modes[0].category.? == .mode);
    try testing.expectEqualStrings("ask", modes[0].value.choice.current);
    try testing.expectEqual(@as(usize, 1), modes[0].value.choice.groups.len);
    try testing.expectEqualStrings("code", modes[0].value.choice.groups[0].choices[1].value);

    try testing.expectEqual(@as(usize, 0), (try v1.settings(a, null, null, limits, &skipped, "configOptions")).len);
}

test "choices in groups and in none keep their order" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const bytes = "{\"type\":\"select\",\"id\":\"i\",\"name\":\"n\",\"currentValue\":\"b\",\"options\":[{\"value\":\"a\",\"name\":\"A\"},{\"value\":\"b\",\"name\":\"B\"},{\"group\":\"g\",\"name\":\"G\",\"options\":[{\"value\":\"c\",\"name\":\"C\"}]},{\"value\":\"d\",\"name\":\"D\"}]}";
    const option = try read(v1.ConfigOption, a, bytes);
    var skipped: types.Skipped = .{};
    const setting = try option.plain(a, limits, &skipped, "");
    const groups = setting.value.choice.groups;
    try testing.expectEqual(@as(usize, 3), groups.len);
    try testing.expectEqual(@as(?[]const u8, null), groups[0].id);
    try testing.expectEqual(@as(usize, 2), groups[0].choices.len);
    try testing.expectEqualStrings("g", groups[1].id.?);
    try testing.expectEqualStrings("d", groups[2].choices[0].value);
    try testing.expectEqualStrings(bytes, (try encoded(a, try v1.ConfigOption.of(a, setting))).bytes);
}

test "a server's lists may be null, but `mcpServers` is there" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const new = try read(v1.New, a, "{\"cwd\":\"/\",\"mcpServers\":[{\"name\":\"n\",\"command\":\"c\",\"args\":null,\"env\":null}]}");
    const server = try new.mcp_servers[0].plain();
    try testing.expectEqual(@as(usize, 0), server.stdio.args.len);
    try testing.expectEqual(@as(usize, 0), server.stdio.env.len);
    // What is sent has the lists the schema requires.
    try testing.expectEqualStrings("{\"name\":\"n\",\"command\":\"c\",\"args\":[],\"env\":[]}", (try encoded(a, v1.McpServer.of(server))).bytes);

    try testing.expectEqual(@as(usize, 0), (try read(v1.New, a, "{\"cwd\":\"/\",\"mcpServers\":null}")).mcp_servers.len);
    try testing.expectError(error.Malformed, read(v1.New, a, "{\"cwd\":\"/\"}"));

    const unknown = try read(v1.McpServer, a, "{\"type\":\"pigeon\",\"name\":\"n\",\"url\":\"u\"}");
    try testing.expectError(error.Malformed, unknown.plain());
    const no_command = try read(v1.McpServer, a, "{\"name\":\"n\"}");
    try testing.expectError(error.Malformed, no_command.plain());
}

test "a setting's value is what its type says" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const cases = [_]struct { []const u8, ?types.Value }{
        .{ "{\"configId\":\"i\",\"value\":\"v\"}", .{ .choice = "v" } },
        .{ "{\"configId\":\"i\",\"type\":\"boolean\",\"value\":true}", .{ .toggle = true } },
        // A type the schema has not, with a text, is a choice.
        .{ "{\"configId\":\"i\",\"type\":\"_ours\",\"value\":\"v\"}", .{ .choice = "v" } },
        .{ "{\"configId\":\"i\",\"type\":\"boolean\",\"value\":\"true\"}", null },
        .{ "{\"configId\":\"i\",\"value\":true}", null },
    };
    for (cases) |case| {
        const chosen = try read(v1.Chosen, a, case[0]);
        if (case[1]) |expected| {
            try testing.expectEqualDeep(expected, (try chosen.plain()).value);
        } else try testing.expectError(error.Malformed, chosen.plain());
    }
}

test "an elicitation is in a session or for a request, and an unknown mode is no other" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const by_text = try read(v1.Elicit, a, "{\"mode\":\"url\",\"message\":\"m\",\"requestId\":\"r\",\"elicitationId\":\"e\",\"url\":\"https://example.com\"}");
    try testing.expectEqualStrings("r", (try by_text.plain()).scope.request.string);
    const other = try read(v1.Elicit, a, "{\"mode\":\"_ours\",\"message\":\"m\",\"sessionId\":\"s\"}");
    try testing.expectEqualStrings("_ours", (try other.plain()).what.other);
    for ([_][]const u8{
        "{\"mode\":\"form\",\"message\":\"m\",\"sessionId\":\"s\"}",
        "{\"mode\":\"url\",\"message\":\"m\",\"sessionId\":\"s\",\"url\":\"u\"}",
        "{\"mode\":\"form\",\"message\":\"m\",\"requestedSchema\":{}}",
    }) |bytes| try testing.expectError(error.Malformed, (try read(v1.Elicit, a, bytes)).plain());
}

test "a decision nobody named is no decision" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.Malformed, read(v1.Decided, a, "{\"outcome\":{\"outcome\":\"_ours\",\"optionId\":\"allow\"}}"));
    try testing.expectError(error.Malformed, read(v1.Decided, a, "{\"outcome\":{\"outcome\":\"selected\"}}"));
}

test "a request's id is an integer or a text" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "{\"requestId\":7}", "{\"requestId\":\"seven\"}" }) |bytes| try expectRound(v1.CancelRequest, a, .{ .bytes = bytes });
    try testing.expectError(error.Malformed, read(v1.CancelRequest, a, "{\"requestId\":null}"));
    try testing.expectError(error.Malformed, read(v1.CancelRequest, a, "{\"requestId\":1.5}"));
}

/// `bytes` read as a `T` are what `kept` are, and `names` were passed over.
fn expectKept(comptime T: type, a: Allocator, bytes: []const u8, kept: []const u8, names: []const []const u8) !void {
    errdefer std.log.err("{s}", .{bytes});
    var skipped: types.Skipped = .{};
    const value = try v1.read(T, a, bytes, limits, &skipped);
    try testing.expectEqualStrings(kept, (try encoded(a, value)).bytes);
    try testing.expectEqual(names.len, skipped.names().len);
    for (names, skipped.names()) |expected, name| try testing.expectEqualStrings(expected, name);
}

test "a member the schema marks that does not read is as if left out, and is named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // One bad capability costs that one; an `agentInfo` without a version
    // costs all of it, since the version is not marked.
    try expectKept(v1.Initialized, a,
        \\{"protocolVersion":1,"agentCapabilities":{"loadSession":"yes","promptCapabilities":{"image":true,"audio":3},"auth":[]},"agentInfo":{"name":"n","title":5}}
    ,
        \\{"protocolVersion":1,"agentCapabilities":{"promptCapabilities":{"image":true}}}
    , &.{ "agentCapabilities.loadSession", "agentCapabilities.promptCapabilities.audio", "agentCapabilities.auth", "agentInfo" });
    try expectKept(v1.Update, a,
        \\{"sessionUpdate":"tool_call_update","toolCallId":"t","kind":5,"status":null,"locations":"/a","title":"T"}
    ,
        \\{"sessionUpdate":"tool_call_update","toolCallId":"t","title":"T"}
    , &.{ "kind", "locations" });
    // The state of a subagent is an object, though it is kept as it came.
    try expectKept(v1.Update, a,
        \\{"sessionUpdate":"subagent_update","sessionId":"s","state":"idle","title":null}
    ,
        \\{"sessionUpdate":"subagent_update","sessionId":"s","title":null}
    , &.{"state"});
    // `_meta` is an object or null wherever it is.
    try expectKept(v1.Done, a, "{\"_meta\":[1]}", "{}", &.{"_meta"});
    try expectKept(v1.Done, a, "{\"_meta\":null}", "{}", &.{});
}

test "an item that does not read is passed over where the schema says so, and the others keep their bytes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    try expectKept(v1.Listing, a,
        \\{"sessions":[{"cwd":"/"},{"sessionId":"s","cwd":"/","title":7},5]}
    ,
        \\{"sessions":[{"sessionId":"s","cwd":"/"}]}
    , &.{ "sessions[]", "sessions[].title", "sessions[]" });
    // A list that has to be there: a value that is none is an empty list, and
    // no value at all is an error.
    try expectKept(v1.Listing, a, "{\"sessions\":null}", "{\"sessions\":[]}", &.{"sessions"});
    var skipped: types.Skipped = .{};
    try testing.expectError(error.Malformed, v1.read(v1.Listing, a, "{\"nextCursor\":5}", limits, &skipped));
    try testing.expectEqual(@as(usize, 0), skipped.names().len);

    // What is unknown is not what does not read, and keeps its spelling.
    try expectKept(v1.Update, a,
        \\{"sessionUpdate":"tool_call_update","toolCallId":"t","content":[{"type":"diff","path":"/a"},{"type":"_ours","n":1.50}]}
    ,
        \\{"sessionUpdate":"tool_call_update","toolCallId":"t","content":[{"type":"_ours","n":1.50}]}
    , &.{"content[]"});
    // A choice in no group is not marked, so its setting goes; one in a group
    // is, and goes alone.
    try expectKept(v1.OptionsNow, a,
        \\{"configOptions":[{"type":"select","id":"i","name":"n","currentValue":"v","options":[{"name":"no value"}]},{"type":"select","id":"j","name":"n","currentValue":"v","options":[{"group":"g","name":"G","options":[{"name":"no value"},{"value":"v","name":"V"}]}]}]}
    ,
        \\{"configOptions":[{"type":"select","id":"j","name":"n","currentValue":"v","options":[{"group":"g","name":"G","options":[{"value":"v","name":"V"}]}]}]}
    , &.{ "configOptions[]", "configOptions[].options[].options[]" });
}

test "a member the schema does not mark has to read, whatever is beside it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var skipped: types.Skipped = .{};
    try testing.expectError(error.Malformed, v1.read(v1.Initialized, a, "{\"protocolVersion\":\"1\",\"agentInfo\":5}", limits, &skipped));
    try testing.expectError(error.Malformed, v1.read(v1.New, a, "{\"cwd\":\"/\",\"mcpServers\":[{\"command\":\"c\"}]}", limits, &skipped));
    try testing.expectError(error.Malformed, v1.read(v1.Prompt, a, "{\"sessionId\":\"s\",\"prompt\":[{\"type\":\"text\"}]}", limits, &skipped));
    try testing.expectEqual(@as(usize, 0), skipped.names().len);
}

test "what is kept as it came is passed over by name when it is read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    var skipped: types.Skipped = .{};
    const answer = try v1.read(v1.Initialized, a, "{\"protocolVersion\":1,\"authMethods\":[{\"id\":\"nameless\"},{\"id\":\"i\",\"name\":\"n\",\"description\":5}]}", limits, &skipped);
    try testing.expectEqual(@as(usize, 0), skipped.names().len);
    const ways = try answer.signIns(a, limits, &skipped);
    try testing.expectEqual(@as(usize, 1), ways.len);
    try testing.expectEqualStrings("i", ways[0].id);
    try testing.expectEqual(@as(usize, 2), skipped.names().len);
    try testing.expectEqualStrings("authMethods[]", skipped.names()[0]);
    try testing.expectEqualStrings("authMethods[].description", skipped.names()[1]);

    var of_update: types.Skipped = .{};
    const update = try v1.read(v1.Update, a, "{\"sessionUpdate\":\"config_option_update\",\"configOptions\":[{\"type\":\"range\",\"id\":\"i\"}]}", limits, &of_update);
    const now = (try update.plain(a, limits, &of_update)).settings;
    try testing.expectEqual(@as(usize, 0), now.settings.len);
    try testing.expectEqual(@as(usize, 1), of_update.names().len);
    try testing.expectEqualStrings("update.configOptions[]", of_update.names()[0]);
}

test "`_meta` is carried both ways wherever the schema has it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const updates = [_][]const u8{
        \\{"sessionUpdate":"plan_update","plan":{"type":"items","planId":"p","entries":[{"content":"c","priority":"low","status":"pending","_meta":{"a":1}}],"_meta":{"b":2}},"_meta":{"c":3}}
        ,
        \\{"sessionUpdate":"plan_update","plan":{"type":"markdown","planId":"p","content":"c","path":"/p","_meta":{"b":2}},"_meta":{"c":3}}
        ,
        \\{"sessionUpdate":"plan","entries":[],"_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"plan_removed","planId":"p","_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"n","description":"d","input":{"hint":"h","_meta":{"a":1}},"_meta":{"b":2}}],"_meta":{"c":3}}
        ,
        \\{"sessionUpdate":"current_mode_update","currentModeId":"m","_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"config_option_update","configOptions":[{"type":"select","id":"i","name":"n","currentValue":"v","options":[{"value":"v","name":"V","_meta":{"a":1}},{"group":"g","name":"G","options":[{"value":"w","name":"W","_meta":{"b":2}}],"_meta":{"c":3}}],"_meta":{"d":4}},{"type":"boolean","id":"j","name":"n","currentValue":true,"_meta":{"e":5}}],"_meta":{"f":6}}
        ,
        \\{"sessionUpdate":"agent_message_chunk","content":{"type":"resource","resource":{"uri":"u","text":"t","_meta":{"a":1}},"annotations":{"priority":0.5,"_meta":{"b":2}},"_meta":{"c":3}},"_meta":{"d":4}}
        ,
        \\{"sessionUpdate":"tool_call","toolCallId":"t","title":"T","content":[{"type":"content","content":{"type":"text","text":"x"},"_meta":{"a":1}},{"type":"diff","path":"/a","newText":"n","_meta":{"b":2}},{"type":"terminal","terminalId":"t","_meta":{"c":3}},{"type":"session","sessionId":"s","_meta":{"d":4}}],"locations":[{"path":"/a","_meta":{"e":5}}],"_meta":{"f":6}}
        ,
        \\{"sessionUpdate":"session_info_update","title":"T","_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"usage_update","used":1,"size":2,"cost":{"amount":0.5,"currency":"USD","_meta":{"a":1}},"_meta":{"b":2}}
        ,
        \\{"sessionUpdate":"notice","severity":"info","title":"T","_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"compaction_update","compactionId":"c","status":"completed","_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"compaction_summary_chunk","compactionId":"c","content":{"type":"text","text":"x"},"_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"subagent_update","sessionId":"s","capabilities":{"cancel":{"_meta":{"a":1}},"_meta":{"b":2}},"_meta":{"c":3}}
        ,
        \\{"sessionUpdate":"session_message","messageId":"m","_meta":{"a":1}}
        ,
        \\{"sessionUpdate":"session_message_chunk","messageId":"m","content":{"type":"text","text":"x"},"_meta":{"a":1}}
        ,
    };
    for (updates) |bytes| {
        errdefer std.log.err("{s}", .{bytes});
        const update = try read(v1.Update, a, bytes);
        try expectSame(a, .{ .bytes = bytes }, try encoded(a, try throughUpdate(a, update)));
    }
    try expectRound(v1.New, a, .{ .bytes =
        \\{"cwd":"/","mcpServers":[{"name":"p","command":"c","args":[],"env":[{"name":"A","value":"1","_meta":{"a":1}}],"_meta":{"b":2}},{"type":"http","name":"h","url":"u","headers":[{"name":"A","value":"1","_meta":{"a":1}}],"_meta":{"c":3}},{"type":"sse","name":"s","url":"u","headers":[],"_meta":{"d":4}}],"systemPrompt":{"mode":"append","content":[],"_meta":{"e":5}},"configOptions":[{"configId":"i","value":"v","_meta":{"f":6}}],"_meta":{"g":7}}
    });
    try expectRound(v1.SetOption, a, .{ .bytes =
        \\{"sessionId":"s","configId":"i","type":"boolean","value":true,"_meta":{"a":1}}
    });
    try expectRound(v1.Initialized, a, .{ .bytes =
        \\{"protocolVersion":1,"authMethods":[{"id":"i","name":"n","_meta":{"a":1}},{"type":"terminal","id":"j","name":"n","args":[],"env":{},"_meta":{"b":2}}],"_meta":{"c":3}}
    });
    try expectRound(v1.Elicit, a, .{ .bytes =
        \\{"mode":"form","message":"m","sessionId":"s","requestedSchema":{"type":"object","_meta":{"a":1}},"_meta":{"b":2}}
    });
    try expectRound(v1.AskPermission, a, .{ .bytes =
        \\{"sessionId":"s","toolCall":{"toolCallId":"t","_meta":{"a":1}},"options":[{"optionId":"o","name":"n","kind":"allow_once","_meta":{"b":2}}],"_meta":{"c":3}}
    });
}

/// Reads an update and an answer with much in them, and makes both again, on
/// an arena over `gpa`.
fn withoutMemory(gpa: Allocator) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const update = try read(v1.Update, a, "{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t\",\"title\":\"a\\nb\",\"content\":[{\"type\":\"content\",\"content\":{\"type\":\"text\",\"text\":\"x\"}},{\"type\":\"terminal\",\"terminalId\":\"t\"}],\"locations\":[{\"path\":\"/a\"}]}");
    try testing.expect(try throughUpdate(a, update) == .tool_call);
    const answer = try read(v1.Initialized, a, "{\"protocolVersion\":1,\"authMethods\":[{\"id\":\"i\",\"name\":\"n\",\"type\":\"terminal\",\"args\":[\"-l\"],\"env\":{\"A\":\"1\"}}]}");
    var skipped: types.Skipped = .{};
    const again = try v1.authMethods(a, try answer.signIns(a, limits, &skipped), limits);
    try testing.expectEqual(@as(usize, 1), again.len);
    try testing.expectEqual(@as(usize, 0), skipped.names().len);

    // Two items do not read, and no third for want of memory.
    const listing = try v1.read(v1.Listing, a, "{\"sessions\":[{\"sessionId\":\"a\\n\",\"cwd\":\"/\"},5,{\"cwd\":\"/\"},{\"sessionId\":\"b\",\"cwd\":\"/\"}]}", limits, &skipped);
    try testing.expectEqual(@as(usize, 2), listing.sessions.len);
    try testing.expectEqual(@as(usize, 2), skipped.names().len);
}

test "memory that runs out is OutOfMemory wherever it does, and not a message that does not read" {
    try testing.checkAllAllocationFailures(testing.allocator, withoutMemory, .{});
}
