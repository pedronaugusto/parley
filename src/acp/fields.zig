//! How the fields of ACP's data are read and written where a type's shape
//! does not say it: words that may be new, lists that may be null, an error's
//! code and a request's id. And how a record is read whose members may be
//! passed over one by one.
const strand = @import("strand");
const std = @import("std");
const mcp = @import("../types.zig");

const json = strand.json;
const jsonrpc = strand.jsonrpc;
const Allocator = std.mem.Allocator;
const Limits = strand.core.Limits;
const Raw = json.Raw;

/// The reading and writing of `Word`, an open set of words: a union with an
/// arm for each word the protocol has, and an arm `unknown` that keeps the
/// text of any other, so that a newer peer's word is lost by nobody who hands
/// the value on.
pub fn Words(comptime Word: type) type {
    return struct {
        /// The arm whose name `text` is, or `unknown`, which points at `text`.
        pub fn of(text: []const u8) Word {
            const arms = @typeInfo(Word).@"union";
            inline for (arms.field_names, arms.field_types) |name, Payload| {
                if (Payload == void) {
                    if (std.mem.eql(u8, name, text)) return @unionInit(Word, name, {});
                }
            }
            return .{ .unknown = text };
        }
        /// The word as the wire has it.
        pub fn word(value: Word) []const u8 {
            return switch (value) {
                .unknown => |text| text,
                inline else => |_, tag| @tagName(tag),
            };
        }
        pub fn read(access: anytype) @TypeOf(access.*).Error!Word {
            return of(try access.read([]const u8));
        }
        pub fn write(value: Word, access: anytype) @TypeOf(access.*).Error!void {
            try access.write(word(value));
        }
    };
}

/// The codec of a list for which the wire may give null, which is an empty
/// one. It is written as a list.
pub fn List(comptime Item: type) type {
    return struct {
        pub fn decode(access: anytype) @TypeOf(access.*).Error![]const Item {
            const items = try access.read(?[]const Item);
            return items orelse &.{};
        }
        pub fn encode(items: []const Item, access: anytype) @TypeOf(access.*).Error!void {
            try access.write(items);
        }
        /// Whether the list is empty: an `omit_if` for a field that may be
        /// left out.
        pub fn none(items: []const Item) bool {
            return items.len == 0;
        }
    };
}

/// The codec of an error's code, which may be one nobody named.
pub const Code = struct {
    pub fn decode(access: anytype) @TypeOf(access.*).Error!jsonrpc.Code {
        const number = try access.read(i64);
        // safe: `jsonrpc.Code` is open, so each i64 is one of its values.
        return @fromBackingInt(number);
    }
    pub fn encode(code: jsonrpc.Code, access: anytype) @TypeOf(access.*).Error!void {
        const number: i64 = @backingInt(code);
        try access.write(number);
    }
};

/// The codec of a request's id named in another message's params: an integer
/// or a text.
pub const Id = struct {
    pub fn decode(access: anytype) @TypeOf(access.*).Error!jsonrpc.Id {
        return switch (try access.peek()) {
            .number => .{ .integer = try access.read(i64) },
            .text => .{ .string = try access.read([]const u8) },
            else => error.UnexpectedType,
        };
    }
    pub fn encode(id: jsonrpc.Id, access: anytype) @TypeOf(access.*).Error!void {
        switch (id) {
            .integer => |number| try access.write(number),
            .string => |text| try access.write(text),
        }
    }
};

/// How `_meta` is spelled and read: an object, or null.
pub const meta = .{ .name = "_meta", .validate = isObject };

/// Whether the value is an object, or is not there.
pub fn isObject(value: ?Raw) bool {
    const raw = value orelse return true;
    return raw.bytes.len != 0 and raw.bytes[0] == '{';
}

/// `Malformed`: the bytes are not what the schema says of the type, or are
/// past the limits.
pub const ReadError = error{ Malformed, OutOfMemory };

/// What becomes of a member that does not read, where the schema marks it so
/// (`x-deserialize-default-on-error`, `x-deserialize-skip-invalid-items`). A
/// record declares its own in `marks`, a member of that name each; a member
/// it does not declare makes the whole record malformed. Every `_meta` is
/// marked by the schema, and is `object` without being declared.
pub const Mark = enum {
    /// It is read as if it had been left out.
    left_out,
    /// So is anything but an object and null.
    object,
    /// An item of the list that does not read is passed over, and a value
    /// that is no list is read as if it had been left out.
    items,
    /// The same of a list that has to be there: a value that is no list is an
    /// empty one.
    items_or_none,
};

/// The mark of `T`'s `field`; null for a member that has to read.
pub fn markOf(comptime T: type, comptime field: []const u8) ?Mark {
    if (@hasDecl(T, "marks")) {
        if (@hasField(@TypeOf(T.marks), field)) return @field(T.marks, field);
    }
    return if (std.mem.eql(u8, field, "meta")) .object else null;
}

/// What a reading passed over, by name, for a caller to tell.
pub const Skipped = struct {
    list: std.ArrayList([]const u8) = .empty,

    /// One for each member and each item passed over, as the path to it from
    /// what was read: `agentCapabilities.auth`, and `authMethods[]` for an
    /// item of a list. The names are the protocol's own, never the peer's;
    /// what was there is in the bytes that were read.
    pub fn names(skipped: Skipped) []const []const u8 {
        return skipped.list.items;
    }
    /// Adds the member or the item at `path`, which is copied to `arena`.
    pub fn add(skipped: *Skipped, arena: Allocator, path: []const u8) Allocator.Error!void {
        try skipped.list.append(arena, try arena.dupe(u8, path));
    }
};

/// `bytes` as a `T` on `arena`, without the marked members and items that do
/// not read, each added to `skipped`; `at` is the path to `bytes`, empty for
/// a whole message. `arena` outlives `skipped` and the value, and `bytes` do.
///
/// Bytes that read as they are cost one reading. Others are gone through
/// again at each level of `T`, a number of times its shape bounds.
pub fn read(comptime T: type, arena: Allocator, bytes: []const u8, limits: Limits, skipped: *Skipped, at: []const u8) ReadError!T {
    if (try parsed(T, arena, bytes, limits)) |value| return value;
    const before = skipped.list.items.len;
    errdefer skipped.list.shrinkRetainingCapacity(before);
    var mender: Mender = .{ .arena = arena, .limits = limits, .skipped = skipped };
    try mender.path.appendSlice(arena, at);
    const mended = try mender.value(T, bytes);
    return try parsed(T, arena, mended, limits) orelse return error.Malformed;
}

/// Null where `bytes` do not read as a `T`: running out of memory is no such
/// thing, and is an error.
fn parsed(comptime T: type, arena: Allocator, bytes: []const u8, limits: Limits) Allocator.Error!?T {
    return json.parseLeaky(T, arena, bytes, mcp.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// Takes out of a value's bytes the marked members and items that do not
/// read. What it leaves in keeps its bytes.
const Mender = struct {
    arena: Allocator,
    limits: Limits,
    skipped: *Skipped,
    /// The path to the value it is at.
    path: std.ArrayList(u8) = .empty,

    const Object = strand.core.Pairs([]const u8, Raw);
    const Member = strand.core.Pair([]const u8, Raw);

    /// `bytes`, which are to be a `T`, without what is to be passed over: the
    /// same bytes where there is nothing.
    fn value(m: *Mender, comptime T: type, bytes: []const u8) Allocator.Error![]const u8 {
        switch (@typeInfo(T)) {
            .optional => |optional| return m.value(optional.child, bytes),
            .pointer => |pointer| {
                if (pointer.size != .slice or pointer.child == u8) return bytes;
                return try m.items(pointer.child, bytes, false) orelse bytes;
            },
            .@"struct" => return if (@hasDecl(T, "strandDeserialize")) bytes else m.record(T, bytes),
            .@"union" => {
                // `types.Patch`, whose value is under `set`.
                if (@hasDecl(T, "strand_nullable")) return m.value(@FieldType(T, "set"), bytes);
                return if (comptime isTagged(T)) m.tagged(T, bytes) else bytes;
            },
            else => return bytes,
        }
    }

    fn record(m: *Mender, comptime T: type, bytes: []const u8) Allocator.Error![]const u8 {
        const object = try parsed(Object, m.arena, bytes, m.limits) orelse return bytes;
        var kept: std.ArrayList(Member) = try .initCapacity(m.arena, object.items.len);
        var is_changed = false;
        for (object.items) |entry| {
            if (try m.member(T, entry.key, entry.value.bytes)) |left| {
                if (!isSame(left, entry.value.bytes)) is_changed = true;
                kept.appendAssumeCapacity(.{ .key = entry.key, .value = .{ .bytes = left } });
            } else is_changed = true;
        }
        return if (is_changed) try m.written(Object{ .items = kept.items }) orelse bytes else bytes;
    }

    /// The arm that the record's tag names, as the record it is.
    fn tagged(m: *Mender, comptime T: type, bytes: []const u8) Allocator.Error![]const u8 {
        const object = try parsed(Object, m.arena, bytes, m.limits) orelse return bytes;
        const kind = for (object.items) |entry| {
            if (std.mem.eql(u8, entry.key, T.strand.tag)) break entry.value.bytes;
        } else return bytes;
        const word = try parsed([]const u8, m.arena, kind, m.limits) orelse return bytes;
        const arms = @typeInfo(T).@"union";
        inline for (arms.field_names, arms.field_types) |name, Payload| {
            if (Payload != void and Payload != Raw) {
                if (std.mem.eql(u8, name, word)) return m.record(Payload, bytes);
            }
        }
        return bytes;
    }

    /// The member `key` of a `T`; null where it is to be left out.
    fn member(m: *Mender, comptime T: type, key: []const u8, bytes: []const u8) Allocator.Error!?[]const u8 {
        const fields = @typeInfo(T).@"struct";
        inline for (fields.field_names, fields.field_types, comptime strand.core.wireNames(T)) |field, F, name| {
            if (std.mem.eql(u8, name, key)) {
                const above = m.path.items.len;
                defer m.path.shrinkRetainingCapacity(above);
                if (above != 0) try m.path.append(m.arena, '.');
                try m.path.appendSlice(m.arena, name);
                const declared = comptime markOf(T, field);
                return if (declared) |mark| try m.marked(F, mark, bytes) else try m.value(F, bytes);
            }
        }
        return bytes;
    }

    fn marked(m: *Mender, comptime F: type, comptime mark: Mark, bytes: []const u8) Allocator.Error!?[]const u8 {
        // What clears a member, or says nothing of it.
        if (comptime takesNull(F)) {
            if (std.mem.eql(u8, bytes, "null")) return bytes;
        }
        switch (mark) {
            .left_out => {
                const before = m.skipped.list.items.len;
                const left = try m.value(F, bytes);
                if (try parsed(F, m.arena, left, m.limits) != null) return left;
                try m.pass(before);
                return null;
            },
            .object => {
                if (isObject(.{ .bytes = bytes })) return bytes;
                try m.pass(m.skipped.list.items.len);
                return null;
            },
            .items, .items_or_none => {
                if (try m.items(ItemOf(F), bytes, true)) |left| return left;
                try m.pass(m.skipped.list.items.len);
                return if (mark == .items_or_none) "[]" else null;
            },
        }
    }

    /// The list, its items gone through; null where `bytes` are no list.
    /// `is_marked`: an item that does not read is left out.
    fn items(m: *Mender, comptime T: type, bytes: []const u8, comptime is_marked: bool) Allocator.Error!?[]const u8 {
        const list = try parsed([]const Raw, m.arena, bytes, m.limits) orelse return null;
        const above = m.path.items.len;
        defer m.path.shrinkRetainingCapacity(above);
        try m.path.appendSlice(m.arena, "[]");
        var kept: std.ArrayList(Raw) = try .initCapacity(m.arena, list.len);
        var is_changed = false;
        for (list) |item| {
            const before = m.skipped.list.items.len;
            const left = try m.value(T, item.bytes);
            if (is_marked and try parsed(T, m.arena, left, m.limits) == null) {
                try m.pass(before);
                is_changed = true;
            } else {
                if (!isSame(left, item.bytes)) is_changed = true;
                kept.appendAssumeCapacity(.{ .bytes = left });
            }
        }
        const all: []const Raw = kept.items;
        return if (is_changed) try m.written(all) orelse bytes else bytes;
    }

    /// Adds the value the mender is at, in place of those passed over inside
    /// it: the names after the first `before`.
    fn pass(m: *Mender, before: usize) Allocator.Error!void {
        m.skipped.list.shrinkRetainingCapacity(before);
        try m.skipped.add(m.arena, m.path.items);
    }

    /// `what` as bytes; null past the limits, where the bytes there were do
    /// not read either.
    fn written(m: *Mender, what: anytype) Allocator.Error!?[]const u8 {
        const raw = Raw.encode(m.arena, what, mcp.valueOptions(m.arena, m.limits)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        return raw.bytes;
    }
};

fn isSame(a: []const u8, b: []const u8) bool {
    return a.ptr == b.ptr and a.len == b.len;
}

/// Whether `T` is a record whose tag names its arm.
pub fn isTagged(comptime T: type) bool {
    return @hasDecl(T, "strand") and @hasField(@TypeOf(T.strand), "tag");
}

/// Whether `F` tells null from a value of its own.
pub fn takesNull(comptime F: type) bool {
    return switch (@typeInfo(F)) {
        .optional => true,
        .@"union" => @hasDecl(F, "strand_nullable"),
        else => false,
    };
}

/// What the list `F` is one of: a slice, and one in an optional or a patch.
pub fn ItemOf(comptime F: type) type {
    return switch (@typeInfo(F)) {
        .optional => |optional| ItemOf(optional.child),
        .@"union" => ItemOf(@FieldType(F, "set")),
        .pointer => |pointer| pointer.child,
        else => @compileError("no list: " ++ @typeName(F)),
    };
}
