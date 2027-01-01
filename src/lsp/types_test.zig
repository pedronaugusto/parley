//! The types held to the protocol's model of itself: whatever a message may
//! be by the model reads as its type here, and is written back with nothing
//! lost and nothing more.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const testdata = @import("testdata");
const lsp = @import("parley").lsp;
const types = lsp.types;

const testing = std.testing;
const json = strand.json;
const gen = shakedown.gen;
const Value = json.Value;
const Writer = std.Io.Writer;

fn textOf(value: Value, name: []const u8) []const u8 {
    return value.get(name).?.string;
}

fn listOf(value: Value, name: []const u8) []const Value {
    return if (value.get(name)) |list| list.array else &.{};
}

fn named(list: []const Value, name: []const u8) ?Value {
    for (list) |one| if (std.mem.eql(u8, textOf(one, "name"), name)) return one;
    return null;
}

/// Writes JSON the model allows.
const Sampler = struct {
    model: Value,
    case: *shakedown.Case,
    w: *Writer,
    depth: u32 = 0,
    /// Whether the type sampled is one of a choice. Of two that ask for the
    /// same, the one read first may lack a member the protocol has deprecated in
    /// the other.
    in_choice: bool = false,
    /// How many members may still have a value of another type.
    wrong: u32 = 0,

    const Error = Writer.Error || std.mem.Allocator.Error;

    fn any(s: *Sampler, t: Value) Error!void {
        const src = s.case.source;
        const kind = textOf(t, "kind");
        const of = std.meta.stringToEnum(enum { base, reference, array, map, @"or", @"and", tuple, literal, stringLiteral }, kind).?;
        switch (of) {
            .base => try s.base(textOf(t, "name")),
            .reference => try s.reference(textOf(t, "name")),
            .array => {
                try s.w.writeByte('[');
                for (0..if (s.depth > 6) 0 else gen.intRange(src, u8, 0, 2)) |i| {
                    if (i != 0) try s.w.writeByte(',');
                    try s.any(t.get("element").?);
                }
                try s.w.writeByte(']');
            },
            .map => {
                try s.w.writeAll("{\"file:///a b\":");
                try s.any(t.get("value").?);
                try s.w.writeByte('}');
            },
            .@"or" => {
                s.in_choice = true;
                try s.any(gen.oneOf(src, Value, listOf(t, "items")));
            },
            .@"and" => {
                try s.w.writeByte('{');
                var first = true;
                for (listOf(t, "items")) |item| try s.members(named(listOf(s.model, "structures"), textOf(item, "name")).?, &first, &.{});
                try s.w.writeByte('}');
            },
            .tuple => {
                try s.w.writeByte('[');
                for (listOf(t, "items"), 0..) |item, i| {
                    if (i != 0) try s.w.writeByte(',');
                    try s.any(item);
                }
                try s.w.writeByte(']');
            },
            // The one kind there is has no members.
            .literal => try s.w.writeAll("{}"),
            .stringLiteral => try s.w.print("\"{s}\"", .{textOf(t, "value")}),
        }
    }

    /// A value, or where one is to be wrong, now and then something that no type
    /// of the model but the one of any value has.
    fn nearly(s: *Sampler, t: Value) Error!void {
        const src = s.case.source;
        if (s.wrong == 0 or gen.intRange(src, u8, 0, 5) != 0) return s.any(t);
        s.wrong -= 1;
        try s.w.writeAll(gen.oneOf(src, []const u8, &.{ "-1", "1.5", "4294967296", "[[[[3]]]]", "\"a wrong word\"", "true" }));
    }

    fn base(s: *Sampler, name: []const u8) Error!void {
        const src = s.case.source;
        const of = std.meta.stringToEnum(enum { string, boolean, integer, uinteger, decimal, URI, DocumentUri, null }, name).?;
        try s.w.writeAll(switch (of) {
            .string => gen.oneOf(src, []const u8, &.{ "\"\"", "\"a word\"", "\"\\u00e9\\n\"" }),
            .boolean => gen.oneOf(src, []const u8, &.{ "true", "false" }),
            .integer => gen.oneOf(src, []const u8, &.{ "0", "-1", "2147483647", "-2147483648" }),
            .uinteger => gen.oneOf(src, []const u8, &.{ "0", "7", "4294967295" }),
            .decimal => "0.5",
            .URI, .DocumentUri => "\"file:///a%20b\"",
            .null => "null",
        });
    }

    fn reference(s: *Sampler, name: []const u8) Error!void {
        const src = s.case.source;
        if (std.mem.eql(u8, name, "LSPAny")) return s.w.writeAll(gen.oneOf(src, []const u8, &.{ "{\"any\":[1,null,{}]}", "\"x\"", "3" }));
        if (std.mem.eql(u8, name, "LSPObject")) return s.w.writeAll("{\"any\":true}");
        if (named(listOf(s.model, "typeAliases"), name)) |alias| return s.any(alias.get("type").?);
        if (named(listOf(s.model, "enumerations"), name)) |set| {
            const is_text = std.mem.eql(u8, textOf(set.get("type").?, "name"), "string");
            // One a later version adds.
            if (gen.intRange(src, u8, 0, 4) == 0) return s.w.writeAll(if (is_text) "\"newer\"" else "77");
            const value = gen.oneOf(src, Value, listOf(set, "values")).get("value").?;
            return if (value == .string) s.w.print("\"{s}\"", .{value.string}) else s.w.writeAll(value.number);
        }
        s.depth += 1;
        defer s.depth -= 1;
        try s.w.writeByte('{');
        var first = true;
        try s.members(named(listOf(s.model, "structures"), name).?, &first, &.{});
        try s.w.writeByte('}');
    }

    /// A type's own members, then those of what it extends that it does not say
    /// again.
    fn members(s: *Sampler, of: Value, first: *bool, said: []const Value) Error!void {
        const own = listOf(of, "properties");
        const in_choice = s.in_choice;
        defer s.in_choice = in_choice;
        for (own) |property| {
            if (named(said, textOf(property, "name")) != null) continue;
            const optional = if (property.get("optional")) |o| o.boolean else false;
            if (optional and in_choice and property.get("deprecated") != null) continue;
            if (optional and (s.depth > 4 or !gen.boolean(s.case.source))) continue;
            if (!first.*) try s.w.writeByte(',');
            first.* = false;
            try s.w.print("\"{s}\":", .{textOf(property, "name")});
            s.in_choice = false;
            try s.nearly(property.get("type").?);
        }
        s.in_choice = in_choice;
        for ([_][]const u8{ "extends", "mixins" }) |how| for (listOf(of, how)) |extended| {
            try s.members(named(listOf(s.model, "structures"), textOf(extended, "name")).?, first, own);
        };
    }
};

fn model(arena: std.mem.Allocator) !Value {
    return json.parseLeaky(Value, arena, testdata.file("lsp/metaModel.json"), .{});
}

/// Reads `bytes` as a `T`, and writes it as a peer does.
fn there(comptime T: type, gpa: std.mem.Allocator, bytes: []const u8) !void {
    return thereOr(T, gpa, bytes, false);
}

fn thereOr(comptime T: type, gpa: std.mem.Allocator, bytes: []const u8, may_be_refused: bool) !void {
    const value = lsp.read(T, gpa, bytes, .literal("1MiB")) catch |err| {
        if (may_be_refused and err == error.Malformed) return;
        std.log.err("{s} does not read: {s}", .{ @typeName(T), bytes });
        return err;
    };
    var out: Writer.Allocating = .init(gpa);
    try json.write(&out.writer, value, .{ .nulls = .omit });
    const before = try json.parseLeaky(Value, gpa, bytes, .{});
    const after = try json.parseLeaky(Value, gpa, out.written(), .{});
    if (before.eql(after)) return;
    std.log.err("{s} is written another:\n{s}\n{s}", .{ @typeName(T), bytes, out.written() });
    return error.WrittenAnother;
}

const Part = enum { params, result, partialResult, errorData, registrationOptions };

fn partOf(comptime Message: type, comptime part: Part) ?type {
    const name = switch (part) {
        .params => "Params",
        .result => "Result",
        .partialResult => "PartialResult",
        .errorData => "ErrorData",
        .registrationOptions => "RegistrationOptions",
    };
    return if (@hasDecl(Message, name)) @field(Message, name) else null;
}

fn anyMessage(all: Value, case: *shakedown.Case) !void {
    const list = gen.oneOf(case.source, []const u8, &.{ "requests", "notifications" });
    const message = gen.oneOf(case.source, Value, listOf(all, list));
    const part = gen.enumValue(case.source, Part);
    const t = message.get(@tagName(part)) orelse return;
    if (std.mem.eql(u8, textOf(t, "kind"), "base") and std.mem.eql(u8, textOf(t, "name"), "null")) return;
    var out: Writer.Allocating = .init(case.gpa);
    const is_wrong = gen.boolean(case.source);
    var sampler: Sampler = .{ .model = all, .case = case, .w = &out.writer, .wrong = if (is_wrong) 1 else 0 };
    try sampler.any(t);
    inline for (types.requests ++ types.notifications) |Message| {
        if (std.mem.eql(u8, Message.method, textOf(message, "method"))) switch (part) {
            inline else => |p| {
                const T = comptime partOf(Message, p) orelse void;
                if (T == void) return error.NoSuchPart;
                return thereOr(T, case.gpa, out.written(), is_wrong);
            },
        };
    }
    return error.NoSuchMessage;
}

test "whatever a message may be by the protocol's model is read and written back the same, and with one value wrong it is that or refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try shakedown.check(testing.allocator, try model(arena.allocator()), anyMessage, .{ .cases = 5000 });
}

test "every message of the model is here, under its name" {
    // Each message's name is found when compiled.
    @setEvalBranchQuota(100_000);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const all = try model(arena.allocator());
    try testing.expectEqualStrings(textOf(all.get("metaData").?, "version"), types.version);
    inline for (.{ types.requests, types.notifications }, .{ "requests", "notifications" }) |ours, list| {
        const theirs = listOf(all, list);
        try testing.expectEqual(theirs.len, ours.len);
        inline for (ours, 0..) |Message, i| {
            try testing.expectEqualStrings(textOf(theirs[i], "method"), Message.method);
            try testing.expectEqualStrings(textOf(theirs[i], "typeName"), comptime shortName(Message));
        }
    }
}

fn shortName(comptime T: type) []const u8 {
    return @typeName(T)[std.mem.findScalarLast(u8, @typeName(T), '.').? + 1 ..];
}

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
