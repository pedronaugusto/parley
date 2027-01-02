//! Writes `src/lsp/types.zig` from the model the Language Server Protocol
//! publishes of itself.
//!
//! `lsp_types <metaModel.json> <types.zig>` writes the file. With `--check` it
//! writes nothing, and fails where the file is not what it would write. `bay
//! lsp-types` and `bay check-lsp-types` run it.
//!
//! What a type is called and how it is spelled follows from the model alone:
//!
//! - A type has the protocol's name, an acronym written as a word: `LSPAny` is
//!   `LspAny`. One the protocol gives no name, the
//!   choices of a member or of an answer, is named after what it is in:
//!   `CompletionItemTextEdit` is what `CompletionItem.textEdit` may be.
//! - A member is its name in snake_case. So is an arm of a choice, after its
//!   type: `text_edit`, `string`, `location_array`.
//! - A word is what the wire has of it in snake_case, a number its name.
//! - A type has the members of those it extends as its own.
//! - A member that may be left out is null then. One that has to be there and
//!   may be null is written so, and one that may be either is null twice over.
//! - A choice is read as the first arm that fits. The arm that asks for more,
//!   or for a member another has not, stands first; of two that ask for the
//!   same, the one with a member the other has not. One that another holds whole
//!   is left out.
//! - Every set of words or numbers is open: what a later version adds is kept.
//! - A `DocumentFilter` may be a string besides, the language's name, which the
//!   model describes as deprecated and does not list: servers still send it.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");

const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const check = args.len == 4 and std.mem.eql(u8, args[3], "--check");
    if (args.len != 3 and !check) {
        std.log.err("usage: lsp_types <metaModel.json> <types.zig> [--check]", .{});
        return error.Usage;
    }
    const cwd = std.Io.Dir.cwd();
    const bytes = try aegis.own.readFile(init.io, cwd, args[1], arena, max_file);
    const model = try strand.json.parseLeaky(Model, arena, bytes, .{ .ignore_unknown_fields = true });
    const written = try generate(arena, model);
    if (!check) return cwd.writeFile(init.io, .{ .sub_path = args[2], .data = written });
    const have = aegis.own.readFile(init.io, cwd, args[2], arena, max_file) catch |err| switch (err) {
        error.FileNotFound => "",
        else => |e| return e,
    };
    if (std.mem.eql(u8, have, written)) return;
    std.log.err("{s} is not what the generator writes from {s}; `bay lsp-types` writes it", .{ args[2], args[1] });
    return error.TypesDiffer;
}

const max_file: aegis.units.Bytes(u64) = .literal("8MiB");

// The model.

const Model = struct {
    metaData: struct { version: []const u8 },
    requests: []const Message,
    notifications: []const Message,
    structures: []const Structure,
    enumerations: []const Enumeration,
    typeAliases: []const Alias,
};

const Message = struct {
    method: []const u8,
    typeName: []const u8,
    messageDirection: enum { clientToServer, serverToClient, both },
    params: ?Type = null,
    result: ?Type = null,
    partialResult: ?Type = null,
    errorData: ?Type = null,
    registrationOptions: ?Type = null,
    registrationMethod: ?[]const u8 = null,
    documentation: ?[]const u8 = null,
};

const Structure = struct {
    name: []const u8,
    properties: []const Property,
    extends: []const Type = &.{},
    mixins: []const Type = &.{},
    documentation: ?[]const u8 = null,
};

const Property = struct {
    name: []const u8,
    type: Type,
    optional: bool = false,
    /// Why the protocol has it no more, or null.
    deprecated: ?[]const u8 = null,
    documentation: ?[]const u8 = null,
};

const Enumeration = struct {
    name: []const u8,
    type: struct { name: []const u8 },
    values: []const struct {
        name: []const u8,
        value: Value,
        documentation: ?[]const u8 = null,
    },
    documentation: ?[]const u8 = null,

    const Value = union(enum) {
        number: i64,
        text: []const u8,
        pub const strand = .{ .untagged = true };
    };
};

const Alias = struct {
    name: []const u8,
    type: Type,
    documentation: ?[]const u8 = null,
};

const Type = union(enum) {
    base: struct { name: []const u8 },
    reference: struct { name: []const u8 },
    array: struct { element: *const Type },
    map: struct { key: *const Type, value: *const Type },
    @"or": struct { items: []const Type },
    @"and": struct { items: []const Type },
    tuple: struct { items: []const Type },
    literal: struct { value: struct { properties: []const Property } },
    stringLiteral: struct { value: []const u8 },
    pub const strand = .{ .tag = "kind" };
};

// The names.

/// `camelCase`, `PascalCase`, `dotted.words` and `dashed-words` as snake_case.
fn snake(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (name, 0..) |c, i| {
        if (std.ascii.isUpper(c)) {
            const after_small = i > 0 and !std.ascii.isUpper(name[i - 1]) and std.ascii.isAlphanumeric(name[i - 1]);
            // The last capital of a run begins the next word: `URIList`.
            const ends_run = i > 0 and std.ascii.isUpper(name[i - 1]) and i + 1 < name.len and std.ascii.isLower(name[i + 1]);
            if (after_small or ends_run) try out.append(arena, '_');
        }
        try out.append(arena, if (std.ascii.isAlphanumeric(c)) std.ascii.toLower(c) else '_');
    }
    return out.items;
}

/// snake_case as strand's `.camel_case` spells it.
fn camel(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var raise = false;
    for (name) |c| {
        if (c == '_') {
            raise = true;
            continue;
        }
        try out.append(arena, if (raise) std.ascii.toUpper(c) else c);
        raise = false;
    }
    return out.items;
}

/// A type's name with an acronym in it written as a word: `LSPAny` is `LspAny`.
fn typeName(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    return pascal(arena, try camel(arena, try snake(arena, name)));
}

/// `name` with its first letter a capital.
fn pascal(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    const out = try arena.dupe(u8, name);
    out[0] = std.ascii.toUpper(out[0]);
    return out;
}

// The writing.

/// The model as Zig, formatted as `zig fmt` formats it.
fn generate(arena: Allocator, model: Model) ![]const u8 {
    var g: Generator = .{ .arena = arena, .model = model, .out = .init(arena) };
    try g.write();
    const source = try arena.dupeSentinel(u8, g.out.written(), 0);
    const tree = try std.zig.Ast.parse(arena, source, .{});
    if (tree.errors.len != 0) {
        const at = tree.tokenLocation(0, tree.errors[0].token);
        var said: Writer.Allocating = .init(arena);
        try tree.renderError(tree.errors[0], &said.writer);
        std.log.err("what the generator wrote is not Zig: {s}, in: {s}", .{ said.written(), source[at.line_start..at.line_end] });
        return error.NotZig;
    }
    return tree.renderAlloc(arena);
}

/// A choice of the protocol's without a name of its own, to be written.
const Unnamed = struct { name: []const u8, items: []const Type };

/// How a member is spelled in Zig.
const Member = struct {
    type: []const u8,
    default: ?[]const u8 = null,
    codec: ?[]const u8 = null,
    omit_if: ?[]const u8 = null,
};

/// What each type is read and written by.
const hooks =
    \\pub const strandDeserialize = described.Hooks(@This()).read;
    \\pub const strandSerialize = described.Hooks(@This()).write;
    \\
;

const Generator = struct {
    arena: Allocator,
    model: Model,
    out: Writer.Allocating,
    /// Found in the type being written, and written after it.
    unnamed: std.ArrayList(Unnamed) = .empty,

    const Error = Allocator.Error || Writer.Error || error{Unsupported};

    fn write(g: *Generator) Error!void {
        const w = &g.out.writer;
        try w.print(
            \\//! The types and messages of the Language Server Protocol, version {s}.
            \\//!
            \\//! Written by `bay lsp-types` from the protocol's own model of itself
            \\//! (`testdata/lsp`), and not by hand. A type and a message have the
            \\//! protocol's names, `LSPAny` as `LspAny`; a member, a choice and a word have
            \\//! theirs in snake_case.
            \\//! A choice without a name has that of the type and the member it is in. A
            \\//! message of a set that a later version of the protocol adds a word or a
            \\//! number to still reads, and is written as it came.
            \\//!
            \\//! The descriptions are the protocol's, from its model:
            \\//!
            \\//! Copyright (c) Microsoft Corporation. MIT License.
            \\//!
            \\//! Permission is hereby granted, free of charge, to any person obtaining a
            \\//! copy of this software and associated documentation files (the "Software"),
            \\//! to deal in the Software without restriction, including without limitation
            \\//! the rights to use, copy, modify, merge, publish, distribute, sublicense,
            \\//! and/or sell copies of the Software, and to permit persons to whom the
            \\//! Software is furnished to do so, subject to the following conditions: The
            \\//! above copyright notice and this permission notice shall be included in all
            \\//! copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED
            \\//! "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT
            \\//! NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR
            \\//! PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
            \\//! HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN
            \\//! ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
            \\//! CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
            \\const strand = @import("strand");
            \\const fields = @import("fields.zig");
            \\const described = @import("../described.zig");
            \\
            \\const Pairs = strand.core.Pairs;
            \\const Code = strand.jsonrpc.Code;
            \\
            \\/// The version of the protocol these are of.
            \\pub const version = "{s}";
            \\
            \\/// Any JSON value, as it came.
            \\pub const Raw = strand.json.Raw;
            \\
            \\/// A URI as text.
            \\pub const Uri = []const u8;
            \\/// The URI of a document, as text.
            \\pub const DocumentUri = []const u8;
            \\
            \\/// Which side sends a message.
            \\pub const Direction = enum {{ client_to_server, server_to_client, both }};
            \\
        , .{ g.model.metaData.version, g.model.metaData.version });
        try w.writeAll("\n// The types.\n");
        for (g.model.structures) |s| {
            // The part of another type, under a name that is not the
            // protocol's to say.
            if (s.name[0] == '_') continue;
            try g.structure(s.name, s.documentation, try g.members(s));
        }
        for (g.model.typeAliases) |a| try g.alias(a);
        for (g.model.enumerations) |e| try g.enumeration(e);
        try w.writeAll("\n// The messages.\n");
        for (g.model.requests) |m| try g.message(m, true);
        for (g.model.notifications) |m| try g.message(m, false);
        try g.list("requests", "Every request, for a program that goes over them.", g.model.requests);
        try g.list("notifications", "Every notification, for a program that goes over them.", g.model.notifications);
    }

    fn list(g: *Generator, name: []const u8, doc: []const u8, messages: []const Message) Error!void {
        try g.out.writer.print("\n/// {s}\npub const {s} = .{{", .{ doc, name });
        for (messages) |m| try g.out.writer.print("{s},", .{m.typeName});
        try g.out.writer.writeAll("};\n");
    }

    fn structureOf(g: *const Generator, name: []const u8) ?Structure {
        for (g.model.structures) |s| if (std.mem.eql(u8, s.name, name)) return s;
        return null;
    }

    fn aliasOf(g: *const Generator, name: []const u8) ?Alias {
        for (g.model.typeAliases) |a| if (std.mem.eql(u8, a.name, name)) return a;
        return null;
    }

    /// A type's members, those it extends among them, each by the type that
    /// declares it.
    const Declared = struct { by: []const u8, property: Property };

    fn members(g: *Generator, s: Structure) Error![]const Declared {
        var all: std.ArrayList(Declared) = .empty;
        try g.collect(&all, s);
        return all.items;
    }

    fn collect(g: *Generator, all: *std.ArrayList(Declared), s: Structure) Error!void {
        for (s.properties) |p| {
            // A type says again what it narrows of the one it extends.
            for (all.items) |have| {
                if (std.mem.eql(u8, have.property.name, p.name)) break;
            } else try all.append(g.arena, .{ .by = s.name, .property = p });
        }
        for ([_][]const Type{ s.extends, s.mixins }) |bases| for (bases) |extended| {
            if (extended != .reference) return refuse(s.name, extended);
            try g.collect(all, g.structureOf(extended.reference.name) orelse return refuse(s.name, extended));
        };
    }

    fn structure(g: *Generator, name: []const u8, doc: ?[]const u8, declared: []const Declared) Error!void {
        const w = &g.out.writer;
        try g.documentation(doc);
        try w.print("pub const {s} = struct {{\n", .{name});
        var options: Writer.Allocating = .init(g.arena);
        for (declared) |d| {
            const field = try snake(g.arena, d.property.name);
            const m = try g.member(name, d);
            try g.documentation(d.property.documentation);
            try w.print("{f}: {s}", .{ std.zig.fmtId(field), m.type });
            if (m.default) |default| try w.print(" = {s}", .{default});
            try w.writeAll(",\n");
            const renamed = !std.mem.eql(u8, try camel(g.arena, field), d.property.name);
            if (!renamed and m.codec == null) continue;
            const o = &options.writer;
            try o.print(".{f} = .{{", .{std.zig.fmtId(field)});
            if (renamed) try o.print(".name = \"{s}\",", .{d.property.name});
            if (m.codec) |codec| try o.print(".codec = {s},", .{codec});
            if (m.omit_if) |omit_if| try o.print(".omit_if = {s},", .{omit_if});
            try o.writeAll("},");
        }
        if (declared.len != 0) {
            try w.writeAll("\npub const strand = .{ .rename_all = .camel_case");
            if (options.written().len != 0) try w.print(", .fields = .{{ {s} }}", .{options.written()});
            try w.writeAll(" };\n");
        }
        try w.writeAll(hooks ++ "};\n\n");
        try g.choices();
    }

    fn member(g: *Generator, of: []const u8, d: Declared) Error!Member {
        const p = d.property;
        if (p.type == .stringLiteral) {
            // Left out, it says which type this is to nobody: always written.
            const word = try snake(g.arena, p.type.stringLiteral.value);
            return .{
                .type = try g.arena.print("enum {{ {f} }}", .{std.zig.fmtId(word)}),
                .default = try g.arena.print(".{f}", .{std.zig.fmtId(word)}),
            };
        }
        const name = try g.arena.print("{s}{s}", .{ if (d.by[0] == '_') d.by[1..] else d.by, try pascal(g.arena, p.name) });
        // The choice of an extended type's member is written with that type.
        const is_new = d.by[0] == '_' or std.mem.eql(u8, d.by, of);
        const whole, const nullable = withoutNull(&p.type);
        const inner = try g.spelled(whole, name, is_new);
        // A type that is in itself is behind a pointer.
        const held = if (whole.len == 1 and whole[0] == .reference and std.mem.eql(u8, whole[0].reference.name, of)) try g.arena.print("*const {s}", .{inner}) else inner;
        if (nullable and p.optional) return .{
            .type = try g.arena.print("??{s}", .{held}),
            .default = "null",
            .codec = try g.arena.print("fields.LeftOutOrNull({s})", .{held}),
            .omit_if = try g.arena.print("fields.LeftOutOrNull({s}).isLeftOut", .{held}),
        };
        if (nullable) return .{ .type = try g.arena.print("?{s}", .{held}), .codec = "fields.OrNull" };
        if (p.optional) return .{ .type = try g.arena.print("?{s}", .{held}), .default = "null" };
        return .{ .type = held };
    }

    /// The choices of a type without null among them, and whether it was.
    /// They are `t`'s, or `t` itself, and live as long.
    fn withoutNull(t: *const Type) struct { []const Type, bool } {
        if (t.* != .@"or") return .{ t[0..1], false };
        const items = t.@"or".items;
        const last = items[items.len - 1];
        if (last == .base and std.mem.eql(u8, last.base.name, "null")) return .{ items[0 .. items.len - 1], true };
        return .{ items, false };
    }

    /// One type, or a choice of several, which is `name`; written after the
    /// type it is in where `is_new`.
    fn spelled(g: *Generator, items: []const Type, name: []const u8, is_new: bool) Error![]const u8 {
        if (items.len == 1) return g.typeOf(items[0], name, is_new);
        const ordered = try g.arms(items);
        if (ordered.len == 1) return g.typeOf(ordered[0], name, is_new);
        if (is_new) try g.unnamed.append(g.arena, .{ .name = name, .items = ordered });
        return name;
    }

    fn typeOf(g: *Generator, t: Type, name: []const u8, is_new: bool) Error![]const u8 {
        return switch (t) {
            .base => |b| base(b.name) orelse refuse(name, t),
            .reference => |r| try typeName(g.arena, r.name),
            .array => |a| try g.arena.print("[]const {s}", .{try g.typeOf(a.element.*, name, is_new)}),
            .map => |m| try g.arena.print("Pairs({s}, {s})", .{ try g.typeOf(m.key.*, name, is_new), try g.typeOf(m.value.*, name, is_new) }),
            .@"or" => {
                const items, const nullable = withoutNull(&t);
                if (nullable) return refuse(name, t);
                return g.spelled(items, name, is_new);
            },
            .tuple => |tuple| {
                const first = try g.typeOf(tuple.items[0], name, is_new);
                for (tuple.items[1..]) |item| if (!std.mem.eql(u8, first, try g.typeOf(item, name, is_new))) return refuse(name, t);
                return try g.arena.print("[{d}]{s}", .{ tuple.items.len, first });
            },
            .literal => |l| if (l.value.properties.len == 0) "struct {}" else refuse(name, t),
            .@"and", .stringLiteral => refuse(name, t),
        };
    }

    /// A type of the model that has no spelling here, and where it is.
    fn refuse(name: []const u8, t: Type) error{Unsupported} {
        const what = switch (t) {
            .base => |b| b.name,
            .reference => |r| r.name,
            else => "of no name",
        };
        std.log.err("{s}: a type of the kind {t} ({s}), which the generator does not spell", .{ name, t, what });
        return error.Unsupported;
    }

    fn base(name: []const u8) ?[]const u8 {
        const spellings: std.StaticStringMap([]const u8) = .initComptime(.{
            .{ "string", "[]const u8" },
            .{ "boolean", "bool" },
            .{ "integer", "i32" },
            .{ "uinteger", "u32" },
            .{ "decimal", "f64" },
            .{ "URI", "Uri" },
            .{ "DocumentUri", "DocumentUri" },
        });
        return spellings.get(name);
    }

    /// `items` in the order they are read: one that asks for a member more
    /// than another stands before it, and one whose every member another has,
    /// which asks for no more, is left out.
    fn arms(g: *Generator, items: []const Type) Error![]const Type {
        var left: std.ArrayList(Type) = .empty;
        for (items, 0..) |item, i| {
            for (items, 0..) |other, k| {
                if (i != k and try g.isWithin(item, other)) break;
            } else try left.append(g.arena, item);
        }
        var ordered: std.ArrayList(Type) = .empty;
        for (left.items) |item| {
            const at = for (ordered.items, 0..) |before, i| {
                if (try g.asksMore(item, before)) break i;
            } else ordered.items.len;
            try ordered.insert(g.arena, at, item);
        }
        return g.settled(ordered.items);
    }

    /// `items`, which are in the order they are read, with one that has a
    /// member another refuses moved before that one.
    fn settled(g: *Generator, items: []Type) Error![]const Type {
        // Each move settles one of them for good, or it does not end.
        for (0..items.len * items.len + 1) |_| {
            const from, const to = try g.unsettled(items) orelse return items;
            for (items[to..from]) |between| if (try g.asksMore(between, items[from])) return refuse("a choice of no order", items[from]);
            std.mem.rotate(Type, items[to .. from + 1], from - to);
        }
        return refuse("a choice of no order", items[0]);
    }

    /// An item that has a member one before it refuses, and that one.
    fn unsettled(g: *Generator, items: []const Type) Error!?struct { usize, usize } {
        for (items, 0..) |_, to| for (try g.refusals(items, to)) |refused| {
            for (items[to + 1 ..], to + 1..) |later, from| for (try g.recordsOf(later)) |record| {
                if (find(record, refused.name) != null) return .{ from, to };
            };
        };
        return null;
    }

    const Refusal = struct {
        name: []const u8,
        /// Whether a null there says something: else it is as if left out.
        nullable: bool,
    };

    /// The members `items[at]` has not that show a value to be one of those
    /// before it, which did not read: taken for this one it would lose them.
    /// Such a member is one the earlier type asks for, or has where it asks
    /// for nothing that this one does not.
    fn refusals(g: *Generator, items: []const Type, at: usize) Error![]const Refusal {
        var all: std.ArrayList(Refusal) = .empty;
        const mine = try g.recordsOf(items[at]);
        for (items[0..at]) |before| {
            if ((before == .array) != (items[at] == .array)) continue;
            for (try g.recordsOf(before)) |earlier| for (mine) |later| {
                if (!g.mayPassFor(earlier, later)) continue;
                const asks_more = asksUnknown(earlier, later);
                for (earlier) |d| {
                    const p = d.property;
                    if (if (asks_more) !asksFor(p) else isAny(p.type)) continue;
                    for (mine) |record| {
                        if (find(record, p.name) != null) break;
                    } else for (all.items) |have| {
                        if (std.mem.eql(u8, have.name, p.name)) break;
                    } else {
                        _, const nullable = withoutNull(&p.type);
                        try all.append(g.arena, .{ .name = p.name, .nullable = nullable and !p.optional });
                    }
                }
            };
        }
        if (all.items.len != 0 and items[at] == .array) return refuse("a choice of arrays, told apart by what is in them", items[at]);
        return all.items;
    }

    /// Whether a value of `earlier` that does not read as it may read as
    /// `later`, which has not all of its members: `later` asks for nothing that
    /// `earlier` has not, and neither a word nor what `earlier` asks for tells
    /// them apart.
    fn mayPassFor(g: *const Generator, earlier: []const Declared, later: []const Declared) bool {
        for (later) |d| {
            const same = find(earlier, d.property.name) orelse {
                if (asksFor(d.property)) return false;
                continue;
            };
            if (same.type == .stringLiteral and d.property.type == .stringLiteral and !isSame(same.type, d.property.type)) return false;
            // A `command` that is a string, or an object.
            if (!asksFor(same)) continue;
            const one = g.jsonOf(same.type) orelse continue;
            const other = g.jsonOf(d.property.type) orelse continue;
            if (one != other) return false;
        }
        return true;
    }

    /// The one kind of JSON that every value of `t` is; null where there are
    /// several, or the generator does not say.
    fn jsonOf(g: *const Generator, t: Type) ?enum { string, number, boolean, object, array } {
        return switch (t) {
            .base => |b| {
                const spelling = base(b.name) orelse return null;
                if (std.mem.eql(u8, spelling, "bool")) return .boolean;
                return if (std.ascii.isDigit(spelling[spelling.len - 1])) .number else .string;
            },
            .reference => |r| if (g.structureOf(r.name) != null) .object else null,
            .array, .tuple => .array,
            .map, .literal => .object,
            .stringLiteral => .string,
            .@"or", .@"and" => null,
        };
    }

    /// A type that every value reads as.
    fn isAny(t: Type) bool {
        return t == .reference and std.mem.eql(u8, t.reference.name, "LSPAny");
    }

    /// The members of each record a value of `t`, or of what is in it where it
    /// is an array, may be.
    fn recordsOf(g: *Generator, t: Type) Error![]const []const Declared {
        var all: std.ArrayList([]const Declared) = .empty;
        try g.collectRecords(&all, if (t == .array) t.array.element.* else t);
        return all.items;
    }

    fn collectRecords(g: *Generator, all: *std.ArrayList([]const Declared), t: Type) Error!void {
        if (try g.membersOf(t)) |record| return all.append(g.arena, record);
        if (t == .@"or") for (t.@"or".items) |item| try g.collectRecords(all, item);
        if (t == .reference) if (g.aliasOf(t.reference.name)) |named| try g.collectRecords(all, named.type);
    }

    fn membersOf(g: *Generator, t: Type) Error!?[]const Declared {
        if (t != .reference) return null;
        return try g.members(g.structureOf(t.reference.name) orelse return null);
    }

    fn asksFor(p: Property) bool {
        return !p.optional and p.type != .stringLiteral;
    }

    fn find(all: []const Declared, name: []const u8) ?Property {
        for (all) |d| if (std.mem.eql(u8, d.property.name, name)) return d.property;
        return null;
    }

    fn isWithin(g: *Generator, t: Type, other: Type) Error!bool {
        const mine = try g.membersOf(t) orelse return false;
        const theirs = try g.membersOf(other) orelse return false;
        if (mine.len >= theirs.len) return false;
        for (mine) |d| {
            const same = find(theirs, d.property.name) orelse return false;
            if (!std.meta.eql(asksFor(d.property), asksFor(same)) or !isSame(d.property.type, same.type)) return false;
        }
        for (theirs) |d| if (asksFor(d.property) and find(mine, d.property.name) == null) return false;
        return true;
    }

    /// Whether `t` is read before `other`: a type `t` may be asks for more than
    /// one `other` may be, and none the other way.
    fn asksMore(g: *Generator, t: Type, other: Type) Error!bool {
        if (t == .array and other == .array) return g.asksMore(t.array.element.*, other.array.element.*);
        var is_more = false;
        for (try g.shapesOf(t)) |a| for (try g.shapesOf(other)) |b| {
            if (asksMoreThan(b, a)) return false;
            is_more = is_more or asksMoreThan(a, b);
        };
        return is_more;
    }

    /// The members of each type a value of `t` may be; none where one of them
    /// has none.
    fn shapesOf(g: *Generator, t: Type) Error![]const []const Declared {
        if (try g.membersOf(t)) |all| return g.arena.dupe([]const Declared, &.{all});
        if (t != .reference) return &.{};
        const named = g.aliasOf(t.reference.name) orelse return &.{};
        if (named.type != .@"or") return &.{};
        var shapes: std.ArrayList([]const Declared) = .empty;
        for (named.type.@"or".items) |item| try shapes.append(g.arena, try g.membersOf(item) orelse return &.{});
        return shapes.items;
    }

    /// What `mine` asks for is all `theirs` does and more, or a member that
    /// `theirs` has not, which would be lost in it, and not the other way.
    fn asksMoreThan(mine: []const Declared, theirs: []const Declared) bool {
        if (asksUnknown(mine, theirs)) return !asksUnknown(theirs, mine);
        for (theirs) |d| if (asksFor(d.property)) {
            const same = find(mine, d.property.name) orelse return false;
            if (!asksFor(same)) return false;
        };
        for (mine) |d| if (asksFor(d.property)) {
            const same = find(theirs, d.property.name) orelse return true;
            if (!asksFor(same)) return true;
        };
        // They ask for the same: the one that would keep more.
        return keepsUnknown(mine, theirs) and !keepsUnknown(theirs, mine);
    }

    /// Whether `mine` has a member that `theirs` has not, one the protocol has
    /// deprecated aside.
    fn keepsUnknown(mine: []const Declared, theirs: []const Declared) bool {
        for (mine) |d| if (d.property.deprecated == null and find(theirs, d.property.name) == null) return true;
        return false;
    }

    fn asksUnknown(mine: []const Declared, theirs: []const Declared) bool {
        for (mine) |d| if (asksFor(d.property) and find(theirs, d.property.name) == null) return true;
        return false;
    }

    fn isSame(a: Type, b: Type) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .base => |x| std.mem.eql(u8, x.name, b.base.name),
            .reference => |x| std.mem.eql(u8, x.name, b.reference.name),
            .array => |x| isSame(x.element.*, b.array.element.*),
            .map => |x| isSame(x.key.*, b.map.key.*) and isSame(x.value.*, b.map.value.*),
            .@"or" => |x| areSame(x.items, b.@"or".items),
            .@"and" => |x| areSame(x.items, b.@"and".items),
            .tuple => |x| areSame(x.items, b.tuple.items),
            .literal => |x| x.value.properties.len == 0 and b.literal.value.properties.len == 0,
            .stringLiteral => |x| std.mem.eql(u8, x.value, b.stringLiteral.value),
        };
    }

    fn areSame(a: []const Type, b: []const Type) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (!isSame(x, y)) return false;
        return true;
    }

    /// Writes the choices met since the last time, and those in them.
    fn choices(g: *Generator) Error!void {
        while (g.unnamed.pop()) |u| try g.choice(u.name, null, u.items);
    }

    fn choice(g: *Generator, name: []const u8, doc: ?[]const u8, items: []const Type) Error!void {
        const w = &g.out.writer;
        try g.documentation(doc);
        try w.print("pub const {s} = union(enum) {{\n", .{name});
        // The same, and between its arms the members that end the look.
        var reading: Writer.Allocating = .init(g.arena);
        var is_plain = true;
        for (items, 0..) |item, i| {
            for (try g.refusals(items, i)) |refused| {
                is_plain = false;
                try reading.writer.print("not_{s}: fields.{s}(\"{s}\"),\n", .{
                    try snake(g.arena, refused.name),
                    if (refused.nullable) "HasOrNull" else "Has",
                    refused.name,
                });
            }
            const arm = try g.armOf(item);
            const inner = try g.arena.print("{s}{s}", .{ name, try pascal(g.arena, try camel(g.arena, arm)) });
            const as = try g.typeOf(item, inner, true);
            try w.print("{f}: {s},\n", .{ std.zig.fmtId(arm), as });
            try reading.writer.print("{f}: {s},\n", .{ std.zig.fmtId(arm), as });
        }
        try w.writeAll("\npub const strand = .{ .untagged = true };\n" ++ hooks);
        if (!is_plain) try w.print(
            \\pub const strand_form: described.Form = .{{ .choice = Read }};
            \\const Read = union(enum) {{
            \\{s}
            \\pub const strand = .{{ .untagged = true }};
            \\}};
            \\
        , .{reading.written()});
        try w.writeAll("};\n\n");
    }

    fn armOf(g: *Generator, t: Type) Error![]const u8 {
        return switch (t) {
            .base => |b| try snake(g.arena, b.name),
            .reference => |r| try snake(g.arena, r.name),
            .array => |a| if (a.element.* == .@"or") "array" else try g.arena.print("{s}_array", .{try g.armOf(a.element.*)}),
            .tuple => "tuple",
            .map => "map",
            .literal => "empty",
            .@"or", .@"and", .stringLiteral => refuse("an arm", t),
        };
    }

    fn alias(g: *Generator, a: Alias) Error!void {
        // Any JSON, of one kind or another.
        const raw: std.StaticStringMap([]const u8) = .initComptime(.{ .{ "LSPAny", "Raw" }, .{ "LSPObject", "Raw" }, .{ "LSPArray", "[]const Raw" } });
        if (raw.get(a.name)) |as| {
            try g.documentation(a.documentation);
            try g.out.writer.print("pub const {s} = {s};\n\n", .{ try typeName(g.arena, a.name), as });
            return;
        }
        if (a.type == .@"or") {
            const is_filter = std.mem.eql(u8, a.name, "DocumentFilter");
            const more: []const Type = if (is_filter) &.{.{ .base = .{ .name = "string" } }} else &.{};
            try g.choice(a.name, a.documentation, try g.arms(try std.mem.concat(g.arena, Type, &.{ a.type.@"or".items, more })));
            return g.choices();
        }
        const as = try g.typeOf(a.type, a.name, true);
        try g.documentation(a.documentation);
        try g.out.writer.print("pub const {s} = {s};\n\n", .{ a.name, as });
        try g.choices();
    }

    fn enumeration(g: *Generator, e: Enumeration) Error!void {
        const w = &g.out.writer;
        try g.documentation(e.documentation);
        if (std.mem.eql(u8, e.type.name, "integer")) {
            // The codes of refusals: no type has one as a member.
            try w.print("pub const {s} = struct {{\n", .{try typeName(g.arena, e.name)});
            for (e.values) |v| {
                try g.documentation(v.documentation);
                try w.print("pub const {f}: Code = @fromBackingInt({d});\n", .{ std.zig.fmtId(try snake(g.arena, v.name)), v.value.number });
            }
            return w.writeAll("};\n\n");
        }
        if (std.mem.eql(u8, e.type.name, "uinteger")) {
            try w.print("pub const {s} = enum(u32) {{\n", .{e.name});
            for (e.values) |v| {
                try g.documentation(v.documentation);
                try w.print("{f} = {d},\n", .{ std.zig.fmtId(try snake(g.arena, v.name)), v.value.number });
            }
            return w.print(
                \\_,
                \\
                \\pub const strand_form: described.Form = .number;
                \\{s}}};
                \\
                \\
            , .{hooks});
        }
        try w.print("pub const {s} = union(enum) {{\n", .{e.name});
        var words: Writer.Allocating = .init(g.arena);
        for (e.values, 0..) |v, i| {
            const text = v.value.text;
            // Two names for one word are one arm.
            const again = for (e.values[0..i]) |before| {
                if (std.mem.eql(u8, before.value.text, text)) break true;
            } else false;
            if (again) continue;
            try g.documentation(v.documentation);
            try w.print("{f},\n", .{std.zig.fmtId(try snake(g.arena, if (text.len == 0) v.name else text))});
            try words.writer.print("\"{s}\",", .{text});
        }
        try w.print(
            \\/// One this version does not name, as it came.
            \\other: []const u8,
            \\
            \\const spelled = fields.Words({0s}, &.{{ {1s} }});
            \\/// The arm `word` is.
            \\pub const of = spelled.of;
            \\/// The word as the wire has it.
            \\pub const text = spelled.text;
            \\pub const strand_form: described.Form = .words;
            \\{2s}}};
            \\
            \\
        , .{ e.name, words.written(), hooks });
    }

    fn message(g: *Generator, m: Message, is_request: bool) Error!void {
        const w = &g.out.writer;
        try g.documentation(m.documentation);
        try w.print("pub const {s} = struct {{\npub const method = \"{s}\";\n", .{ m.typeName, m.method });
        try w.print("pub const direction: Direction = .{s};\n", .{switch (m.messageDirection) {
            .clientToServer => "client_to_server",
            .serverToClient => "server_to_client",
            .both => "both",
        }});
        try g.part(m.typeName, "Params", m.params);
        if (is_request) {
            try g.part(m.typeName, "Result", m.result);
            if (m.partialResult) |t| try g.part(m.typeName, "PartialResult", t);
            if (m.errorData) |t| try g.part(m.typeName, "ErrorData", t);
        }
        if (m.registrationOptions) |t| {
            if (t == .@"and") {
                // Several types' members in one.
                const name = try g.arena.print("{s}RegistrationOptions", .{m.typeName});
                try w.print("pub const RegistrationOptions = {s};\n", .{name});
                try g.registration(m);
                try w.writeAll("};\n\n");
                try g.choices();
                return g.structure(name, null, try g.members(.{ .name = name, .properties = &.{}, .extends = t.@"and".items }));
            }
            try g.part(m.typeName, "RegistrationOptions", t);
        }
        try g.registration(m);
        try w.writeAll("};\n\n");
        try g.choices();
    }

    fn registration(g: *Generator, m: Message) Error!void {
        const method = m.registrationMethod orelse return;
        try g.out.writer.print("/// The method it is registered under.\npub const registration_method = \"{s}\";\n", .{method});
    }

    fn part(g: *Generator, of: []const u8, name: []const u8, given: ?Type) Error!void {
        const w = &g.out.writer;
        const t: Type = given orelse .{ .base = .{ .name = "null" } };
        // Nothing, or null alone.
        if (t == .base and std.mem.eql(u8, t.base.name, "null")) return w.print("pub const {s} = void;\n", .{name});
        const items, const nullable = withoutNull(&t);
        const type_name = try g.arena.print("{s}{s}", .{ of, name });
        try w.print("pub const {s} = {s}{s};\n", .{ name, if (nullable) "?" else "", try g.spelled(items, type_name, true) });
    }

    /// The protocol's own description, without its markup.
    fn documentation(g: *Generator, given: ?[]const u8) Error!void {
        const text = given orelse return;
        const w = &g.out.writer;
        var blank = false;
        var begun = false;
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |raw| {
            var line = std.mem.trimEnd(u8, raw, " \t\r");
            const words = std.mem.trimStart(u8, line, " \t");
            if (words.len == 0) {
                blank = begun;
                continue;
            }
            var prefix: []const u8 = "";
            if (words[0] == '@') {
                const tag, const rest = std.mem.cutScalar(u8, words, ' ') orelse .{ words, "" };
                if (std.mem.eql(u8, tag, "@deprecated")) {
                    prefix = "The protocol has deprecated it: ";
                    line = rest;
                } else if (std.mem.eql(u8, tag, "@sample")) {
                    prefix = "Example: ";
                    line = rest;
                } else continue;
            }
            // What stood before it was a paragraph of its own.
            if (blank) try w.writeAll("///\n");
            blank = false;
            begun = true;
            try w.print("/// {s}", .{prefix});
            try plain(w, line);
            try w.writeByte('\n');
        }
    }

    /// `line` with `{@link Name words}` as its words, or its name.
    fn plain(w: *Writer, line: []const u8) Writer.Error!void {
        var rest = line;
        while (std.mem.find(u8, rest, "{@link ")) |at| {
            try spaced(w, rest[0..at]);
            const after = rest[at + "{@link ".len ..];
            const end = std.mem.findScalar(u8, after, '}') orelse break;
            const name, const words = std.mem.cutScalar(u8, after[0..end], ' ') orelse .{ after[0..end], "" };
            try spaced(w, if (words.len != 0) words else name);
            rest = after[end + 1 ..];
        }
        try spaced(w, rest);
    }

    /// Zig has no tab in a comment.
    fn spaced(w: *Writer, text: []const u8) Writer.Error!void {
        for (text) |c| if (c == '\t') try w.writeAll("  ") else try w.writeByte(c);
    }
};
