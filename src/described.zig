//! Reading and writing by a description of a type. strand compiles a reader and
//! a writer for each type it meets, which cost a compiler little for a few types and
//! minutes and gigabytes for a protocol of hundreds that hold one another. Here a type is a
//! constant (`Shape`), made from the type when it is compiled, and one reader and
//! one writer go over any of them: what a program pays for a type is its table.
//!
//! What is read, refused, counted, charged and written is what strand's own
//! reader and writer do for the type, and every token is theirs: this is the walk
//! over the type alone. A type is read and written so where it takes `Hooks` as
//! its `strandDeserialize` and `strandSerialize`.
//!
//! What a type may hold: text, `bool`, `i32`, `u32`, `f64`, a JSON value as it
//! came, pairs of `u32`, an enum of one word, optionals, pointers to one, slices,
//! `strand.core.Pairs` by text, records, and unions without a tag. A record's
//! options are `rename_all` and, of a field, `name`, `codec`, `omit_if`, a
//! union's `untagged`. Anything else does not compile. A type or a codec with
//! hooks of its own says what they do in a declaration `strand_form`.
const std = @import("std");
const strand = @import("strand");
const places = @import("places.zig");

const core = strand.core;
const Context = core.Context;
const Checkpoint = core.Diagnostics.Checkpoint;

/// What a type or a codec with hooks of its own reads and writes, as its
/// declaration `strand_form` says it.
pub const Form = union(enum) {
    /// Text, which the type's `of` makes a value of, and its `text` text again.
    words,
    /// The `u32` an open enum is.
    number,
    /// A union without a tag, read as this one: its arms under their names, and
    /// others between them. A value that is one of the others is refused.
    choice: type,
    /// Any value, passed over, and never written.
    passed,
    /// Any value but null, passed over, and never written.
    present,
    /// The members of its field `base` and then those of its field `own`, both
    /// records. Those of `own` are of any type.
    joined,
    /// A codec: an optional that is never left out.
    or_null,
    /// A codec: an optional in an optional, where null is a null in it.
    left_out_or_null,
};

/// A type as the reader and the writer know it. A place is the bytes of
/// a value of the type, and may have others after them.
pub const Shape = struct {
    /// What a backend is asked for.
    request: core.Request,
    /// Whether the type has hooks of its own, which are counted as entered. Those
    /// of a `Leaf` are strand's to count.
    hooked: bool = false,
    kind: Kind,
};

const Kind = union(enum) {
    leaf: Leaf,
    /// An enum of one word, of which there is nothing to store.
    word: []const u8,
    number,
    words: Words,
    optional: Optional,
    /// What a codec reads and writes as another shape: a value more.
    coded: Optional,
    pointer: Pointer,
    list: List,
    pairs: Pairs,
    record: Record,
    /// One of the types that only the reader and the writer of a whole know
    /// (`Joined`).
    foreign: usize,
    choice: Choice,
    passed,
    present,
};
/// What strand reads and writes whole.
const Leaf = enum { text, boolean, int32, uint32, float64, raw, pair };

fn LeafOf(comptime leaf: Leaf) type {
    return switch (leaf) {
        .text => []const u8,
        .boolean => bool,
        .int32 => i32,
        .uint32 => u32,
        .float64 => f64,
        .raw => strand.json.Raw,
        .pair => [2]u32,
    };
}

const Words = struct {
    of: *const fn (word: []const u8, place: []u8) void,
    text: *const fn (place: []const u8) []const u8,
};
const Optional = struct {
    child: *const Shape,
    /// Makes it hold a value, which is not one yet, and says where.
    set: *const fn (place: []u8) []u8,
    clear: *const fn (place: []u8) void,
    get: *const fn (place: []const u8) ?[]const u8,
};
/// What a pointer points to, and the allocation that takes.
const Items = struct {
    child: *const Shape,
    size: usize,
    alignment: usize,
};
const Pointer = struct {
    items: Items,
    set: *const fn (place: []u8, item: []u8) void,
    get: *const fn (place: []const u8) []const u8,
};
const List = struct {
    items: Items,
    set: *const fn (place: []u8, items: []u8) void,
    get: *const fn (place: []const u8) []const u8,
};
const Pairs = struct {
    /// An entry, its value's shape and not its own.
    entries: Items,
    key_at: usize,
    value_at: usize,
    set: *const fn (place: []u8, items: []u8) void,
    get: *const fn (place: []const u8) []const u8,
};
const Record = struct {
    type_name: []const u8,
    members: []const Member,
};
const Member = struct {
    /// Its name in the document.
    name: []const u8,
    /// The field's, which diagnostics say.
    field: []const u8,
    at: usize,
    shape: *const Shape,
    /// Gives the field its default. Without one the member has to be there.
    default: ?Default = null,
    /// Whether it is left out where nulls are.
    is_null: ?*const Test = null,
    /// Whether it is left out wherever it is.
    left_out: LeftOut = .never,

    const Test = fn (place: []const u8) bool;
    const LeftOut = union(enum) {
        never,
        where: *const Test,
        /// Held against its default, which counts what it compares.
        by_default: *const fn (place: []const u8, c: *Context) core.EncodeError!bool,
    };
    const Default = union(enum) {
        /// One value, with nothing to allocate.
        set: *const fn (place: []u8) void,
        /// A copy, which counts what it is.
        copy: *const fn (place: []u8, c: *Context) core.DecodeError!void,
    };
};
const Choice = struct {
    arms: []const *const Shape,
    /// Whether a codec reads the union through another, a value more.
    through: bool,
    /// Makes the union hold an arm, which is not a value yet, and says where:
    /// nowhere for one the type has not got.
    set: *const fn (place: []u8, arm: usize) ?[]u8,
    get: *const fn (place: []const u8) Held,

    const Held = struct { shape: *const Shape, at: []const u8 };
};

/// The most members a record may have: what a reader knows as given is a bit each.
const most_members = 128;

/// `T` described. The address is the same wherever it is asked for, so a type
/// that holds itself is described by a table that does.
pub fn shapeOf(comptime T: type) *const Shape {
    return &Described(T).shape;
}

fn Described(comptime T: type) type {
    return struct {
        const shape: Shape = describe(T);
    };
}

fn describe(comptime T: type) Shape {
    @setEvalBranchQuota(1_000_000);
    return .{ .request = requestOf(T), .hooked = hasOwnHooks(T) and T != strand.json.Raw, .kind = kindOf(T) };
}

fn refuse(comptime T: type, comptime why: []const u8) noreturn {
    @compileError(@typeName(T) ++ " is not described: " ++ why);
}

fn formOf(comptime T: type) ?Form {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => if (@hasDecl(T, "strand_form")) T.strand_form else null,
        else => null,
    };
}

fn isPairs(comptime T: type) bool {
    if (@typeInfo(T) != .@"struct" or !@hasField(T, "items")) return false;
    const Entries = @FieldType(T, "items");
    if (@typeInfo(Entries) != .pointer) return false;
    const Entry = @typeInfo(Entries).pointer.child;
    if (@typeInfo(Entry) != .@"struct" or !@hasField(Entry, "value")) return false;
    return T == core.Pairs([]const u8, @FieldType(Entry, "value"));
}

/// Whether strand calls hooks of the type's own, and not these.
fn hasOwnHooks(comptime T: type) bool {
    return T == strand.json.Raw or formOf(T) != null or isPairs(T);
}

fn expectedOf(comptime T: type) core.Diagnostics.Expected {
    if (hasOwnHooks(T)) return .unknown;
    return switch (@typeInfo(T)) {
        .bool => .boolean,
        .int => .integer,
        .float => .floating,
        .optional => |i| if (@typeInfo(i.child) == .optional) .option else expectedOf(i.child),
        .pointer => |i| if (i.size == .one) expectedOf(i.child) else if (i.child == u8) .text else .sequence,
        .array => .tuple,
        .@"struct" => .record,
        .@"enum" => .symbol,
        else => .unknown,
    };
}

fn requestOf(comptime T: type) core.Request {
    var request: core.Request = .{ .expected = expectedOf(T) };
    if (hasOwnHooks(T)) return request;
    switch (@typeInfo(T)) {
        .int => |i| request.integer_bits = i.bits,
        .float => |i| request.float_bits = i.bits,
        .optional => |i| {
            const child = requestOf(i.child);
            request.integer_bits = child.integer_bits;
            request.float_bits = child.float_bits;
            request.nullable = true;
        },
        .pointer => |i| if (i.size == .one) {
            const child = requestOf(i.child);
            request.integer_bits = child.integer_bits;
            request.float_bits = child.float_bits;
        },
        else => {},
    }
    return request;
}

fn kindOf(comptime T: type) Kind {
    for (@typeInfo(Leaf).@"enum".field_names) |name| {
        if (T == LeafOf(@field(Leaf, name))) return .{ .leaf = @field(Leaf, name) };
    }
    if (formOf(T)) |form| return switch (form) {
        .words => .{ .words = .{ .of = Typed(T).of, .text = Typed(T).text } },
        .number => number: {
            const info = @typeInfo(T).@"enum";
            if (info.tag_type != u32 or info.mode == .exhaustive) refuse(T, "a number is an open enum of u32");
            break :number .number;
        },
        .choice => |Read| choiceOf(T, Read),
        .passed => .passed,
        .present => .present,
        .or_null, .left_out_or_null => refuse(T, "it has the form of a codec"),
        .joined => refuse(T, "it is read and written whole, and not in another"),
    };
    if (isPairs(T)) return pairsOf(T);
    switch (@typeInfo(T)) {
        .optional => |i| return .{ .optional = optionalOf(i.child, shapeOf(i.child)) },
        .pointer => |i| {
            if (i.sentinel() != null or i.attrs.@"align" != null) refuse(T, "a pointer with a sentinel or an alignment of its own");
            // Their number is what their bytes come to.
            if (i.size == .slice and @sizeOf(i.child) == 0) refuse(T, "a list of values of no bytes");
            return switch (i.size) {
                .one => .{ .pointer = .{ .items = itemsOf(i.child, i.child), .set = Typed(T).setPointer, .get = Typed(T).getPointer } },
                .slice => .{ .list = .{ .items = itemsOf(i.child, i.child), .set = Typed(T).setItems, .get = Typed(T).getItems } },
                else => refuse(T, "a pointer without a length"),
            };
        },
        .@"enum" => |i| {
            if (i.field_names.len != 1 or @hasDecl(T, "strand")) refuse(T, "an enum has one word");
            return .{ .word = i.field_names[0] };
        },
        .@"struct" => return recordOf(T),
        .@"union" => return choiceOf(T, null),
        else => refuse(T, "no such type is known"),
    }
}

fn itemsOf(comptime T: type, comptime Child: type) Items {
    if (@alignOf(T) > 16) refuse(T, "its alignment is more than 16");
    return .{ .child = shapeOf(Child), .size = @sizeOf(T), .alignment = @alignOf(T) };
}

fn optionalOf(comptime T: type, comptime child: *const Shape) Optional {
    return .{ .child = child, .set = Typed(?T).set, .clear = Typed(?T).clear, .get = Typed(?T).get };
}

fn pairsOf(comptime T: type) Kind {
    const Entry = @typeInfo(@FieldType(T, "items")).pointer.child;
    return .{ .pairs = .{
        .entries = itemsOf(Entry, @FieldType(Entry, "value")),
        .key_at = @offsetOf(Entry, "key"),
        .value_at = @offsetOf(Entry, "value"),
        .set = Typed(T).setEntries,
        .get = Typed(T).getEntries,
    } };
}

fn allow(comptime T: type, comptime options: anytype, comptime known: []const []const u8) void {
    for (@typeInfo(@TypeOf(options)).@"struct".field_names) |option| {
        for (known) |name| {
            if (std.mem.eql(u8, option, name)) break;
        } else refuse(T, "its option " ++ option ++ " is not known");
    }
}

fn recordOf(comptime T: type) Kind {
    return .{ .record = .{ .type_name = @typeName(T), .members = &membersOf(T) } };
}

fn membersOf(comptime T: type) [core.wireNames(T).len]Member {
    const info = @typeInfo(T).@"struct";
    const options = if (@hasDecl(T, "strand")) T.strand else .{};
    allow(T, options, &.{ "rename_all", "fields" });
    const names = core.wireNames(T);
    if (info.is_tuple or info.layout != .auto or names.len != info.field_names.len) refuse(T, "a record has each of its fields as a member");
    if (names.len > most_members) refuse(T, "it has more members than a reader keeps count of");
    var members: [names.len]Member = undefined;
    for (&members, names, info.field_names, info.field_types, info.field_attrs) |*member, name, field, F, attrs| {
        if (attrs.@"comptime") refuse(T, "a field known when it is compiled");
        // The names are compared as ASCII where a reading folds their case.
        for (name) |c| if (!std.ascii.isAscii(c)) refuse(T, "a member's name that is not ASCII");
        const fields = if (@hasField(@TypeOf(options), "fields")) options.fields else .{};
        const own = if (@hasField(@TypeOf(fields), field)) @field(fields, field) else .{};
        allow(T, own, &.{ "name", "codec", "omit_if" });
        member.* = .{
            .name = name,
            .field = field,
            .at = @offsetOf(T, field),
            .shape = shapeOf(F),
            .default = if (attrs.defaultValue(F)) |value| .{ .set = defaultOf(T, F, value) } else null,
            .is_null = if (@typeInfo(F) == .optional) Typed(F).isNull else null,
        };
        if (@hasField(@TypeOf(own), "codec")) {
            switch (@as(Form, own.codec.strand_form)) {
                .or_null => {
                    member.shape = &Coded(F, false).shape;
                    member.is_null = null;
                },
                .left_out_or_null => {
                    member.shape = &Coded(F, true).shape;
                    member.is_null = null;
                    member.left_out = .{ .where = Typed(F).isNull };
                    if (!@hasField(@TypeOf(own), "omit_if") or own.omit_if != own.codec.isLeftOut) refuse(T, "a member whose codec tells left out from null is left out by it");
                },
                else => refuse(T, "a codec has the form of one"),
            }
        } else if (@hasField(@TypeOf(own), "omit_if")) refuse(T, "a member is left out by its codec");
    }
    return members;
}

/// A member `F` with a codec: itself, or where it is `in_another`, the optional
/// that it holds.
fn Coded(comptime F: type, comptime in_another: bool) type {
    const Child = if (in_another) @typeInfo(F).optional.child else F;
    return struct {
        const shape: Shape = .{ .request = requestOf(Child), .kind = .{ .coded = if (in_another) optionalOf(Child, shapeOf(Child)) else .{
            .child = shapeOf(Child),
            .set = same,
            .clear = Typed(F).clear,
            .get = there,
        } } };
        fn same(place: []u8) []u8 {
            return place;
        }
        fn there(place: []const u8) ?[]const u8 {
            return place;
        }
    };
}

fn defaultOf(comptime T: type, comptime F: type, comptime value: F) *const fn ([]u8) void {
    switch (@typeInfo(F)) {
        .optional => if (value == null) return Typed(F).clear,
        .@"enum" => |i| if (i.field_names.len == 1) return keep,
        else => {},
    }
    refuse(T, "a default is null, or the one word of an enum");
}
/// A value there is one of is there already.
fn keep(_: []u8) void {}

fn choiceOf(comptime T: type, comptime Read: ?type) Kind {
    const As = Read orelse T;
    for ([_]type{ T, As }) |U| {
        if (@typeInfo(U) != .@"union" or !@hasDecl(U, "strand")) refuse(U, "a union is one without a tag");
        allow(U, U.strand, &.{"untagged"});
        if (!U.strand.untagged) refuse(U, "a union is one without a tag");
    }
    for (@typeInfo(T).@"union".field_names) |name| if (!@hasField(As, name)) refuse(T, "every arm of it is read");
    for (@typeInfo(As).@"union".field_names, @typeInfo(As).@"union".field_types) |name, F| {
        if (!@hasField(T, name)) {
            if (@sizeOf(F) != 0) refuse(T, "an arm it has not got has no value");
        } else if (@FieldType(T, name) != F) refuse(T, "an arm is read as the type it is");
    }
    const types = @typeInfo(As).@"union".field_types;
    var arms: [types.len]*const Shape = undefined;
    for (&arms, types) |*arm, F| arm.* = shapeOf(F);
    const all = arms;
    return .{ .choice = .{ .arms = &all, .through = Read != null, .set = Arms(T, As).set, .get = Arms(T, As).get } };
}

/// What is done with a `T` where its layout is the compiler's to know.
fn Typed(comptime T: type) type {
    return struct {
        // An optional.

        fn set(place: []u8) []u8 {
            const Child = @typeInfo(T).optional.child;
            // A pointer, null where it is no address: whatever is put there is a value.
            if (comptime @sizeOf(Child) != 0 and @sizeOf(T) == @sizeOf(Child)) return place;
            const optional = places.valueAt(T, place);
            optional.* = @as(Child, undefined);
            return std.mem.asBytes(&optional.*.?);
        }
        fn clear(place: []u8) void {
            places.valueAt(T, place).* = null;
        }
        fn get(place: []const u8) ?[]const u8 {
            return if (places.constValueAt(T, place).*) |*value| std.mem.asBytes(value) else null;
        }
        fn isNull(place: []const u8) bool {
            return places.constValueAt(T, place).* == null;
        }

        // A pointer to one, a slice, and `Pairs`.

        fn setPointer(place: []u8, item: []u8) void {
            places.valueAt(T, place).* = places.valueAt(@typeInfo(T).pointer.child, item);
        }
        fn getPointer(place: []const u8) []const u8 {
            return std.mem.asBytes(places.constValueAt(T, place).*);
        }
        fn setItems(place: []u8, items: []u8) void {
            places.valueAt(T, place).* = places.valuesAt(@typeInfo(T).pointer.child, items);
        }
        fn getItems(place: []const u8) []const u8 {
            return std.mem.sliceAsBytes(places.constValueAt(T, place).*);
        }
        fn setEntries(place: []u8, items: []u8) void {
            places.valueAt(T, place).* = .{ .items = places.valuesAt(@typeInfo(@FieldType(T, "items")).pointer.child, items) };
        }
        fn getEntries(place: []const u8) []const u8 {
            return std.mem.sliceAsBytes(places.constValueAt(T, place).items);
        }

        // An open set of words.

        fn of(word: []const u8, place: []u8) void {
            places.valueAt(T, place).* = T.of(word);
        }
        fn text(place: []const u8) []const u8 {
            return T.text(places.constValueAt(T, place).*);
        }
    };
}

/// The arms of `T`, in the places of those of `Read`.
fn Arms(comptime T: type, comptime Read: type) type {
    const names = @typeInfo(Read).@"union".field_names;
    return struct {
        fn set(place: []u8, arm: usize) ?[]u8 {
            const choice = places.valueAt(T, place);
            switch (arm) {
                inline 0...names.len - 1 => |index| {
                    const name = names[index];
                    if (comptime !@hasField(T, name)) return null;
                    choice.* = @unionInit(T, name, undefined);
                    return std.mem.asBytes(&@field(choice, name));
                },
                // unreachable: an arm is one of the shape's, which are `names`.
                else => unreachable,
            }
        }
        fn get(place: []const u8) Choice.Held {
            switch (places.constValueAt(T, place).*) {
                inline else => |*value| return .{ .shape = shapeOf(@TypeOf(value.*)), .at = std.mem.asBytes(value) },
            }
        }
    };
}

/// The hooks of `T`, by its description.
pub fn Hooks(comptime T: type) type {
    return struct {
        pub fn read(access: anytype) @TypeOf(access.*).Error!T {
            if (access.used) return error.CustomRejected;
            access.used = true;
            var value: T = undefined;
            const Any = Reader(@TypeOf(access.*));
            const reader: Any = .{ .cursor = access.cursor, .foreign = if (comptime isJoined(T)) comptime &OwnTypes(T).readers(Any) else &.{} };
            try reader.root(wholeOf(T), std.mem.asBytes(&value));
            return value;
        }
        pub fn write(value: T, access: anytype) @TypeOf(access.*).Error!void {
            if (access.used) return error.CustomRejected;
            access.used = true;
            const Any = Writer(@TypeOf(access.*));
            const writer: Any = .{ .out = access.out, .context = access.context, .foreign = if (comptime isJoined(T)) comptime &OwnTypes(T).writers(Any) else &.{} };
            try writer.root(wholeOf(T), std.mem.asBytes(&value), access.active);
        }
    };
}

/// Whether `T` is read and written by its description wherever it is: a type
/// whose hooks are `Hooks`, or an optional, a pointer or a slice of one.
pub fn isDescribed(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum" => @hasDecl(T, "strandDeserialize") and !isJoined(T) and T.strandDeserialize == Hooks(T).read,
        .optional => |i| isDescribed(i.child),
        .pointer => |i| (i.size == .one or i.size == .slice) and isDescribed(i.child),
        else => false,
    };
}

/// `strand.json.parseLeaky` of a described type: the same for each of them, so a
/// program has it once.
pub fn parseLeaky(comptime T: type, arena: std.mem.Allocator, input: []const u8, options: strand.json.ParseOptions) !T {
    var value: T = undefined;
    try parseInto(shapeOf(T), std.mem.asBytes(&value), arena, input, options);
    return value;
}
fn parseInto(shape: *const Shape, place: []u8, arena: std.mem.Allocator, input: []const u8, options: strand.json.ParseOptions) !void {
    return strand.json.parseLeakySeeded(Seed{ .shape = shape, .place = place }, arena, input, options);
}
const Seed = struct {
    shape: *const Shape,
    place: []u8,

    pub fn strandDeserializeSeed(seed: Seed, access: anytype) @TypeOf(access.*).Error!void {
        access.used = true;
        const reader: Reader(@TypeOf(access.*)) = .{ .cursor = access.cursor };
        try reader.root(seed.shape, seed.place);
    }
};

/// A value of any described type, to be written: one type for them all.
pub const Value = struct {
    shape: *const Shape,
    place: []const u8,

    /// Of `value`, a pointer to what outlives it.
    pub fn of(value: anytype) Value {
        return .{ .shape = shapeOf(@TypeOf(value.*)), .place = std.mem.asBytes(value) };
    }
    pub fn strandSerialize(value: Value, access: anytype) @TypeOf(access.*).Error!void {
        access.used = true;
        const writer: Writer(@TypeOf(access.*)) = .{ .out = access.out, .context = access.context };
        try writer.root(value.shape, value.place, access.active);
    }
};

fn isJoined(comptime T: type) bool {
    return if (formOf(T)) |form| form == .joined else false;
}

/// The shape of `T` where it is read or written by a hook of its own.
fn wholeOf(comptime T: type) *const Shape {
    return if (comptime isJoined(T)) &Joined(T).shape else shapeOf(T);
}

/// A type of the form `joined`.
fn Joined(comptime T: type) type {
    const Base = @FieldType(T, "base");
    const Own = @FieldType(T, "own");
    return struct {
        const shape: Shape = .{ .request = .{ .expected = .record }, .kind = .{ .record = .{ .type_name = @typeName(T), .members = &members } } };
        const members = all: {
            @setEvalBranchQuota(1_000_000);
            const base = if (isJoined(Base)) Joined(Base).members else membersOf(Base);
            const own = ownMembers(Own, if (isJoined(Base)) OwnTypes(Base).types.len else 0);
            var both = base ++ own;
            for (both[0..base.len]) |*member| member.at += @offsetOf(T, "base");
            for (both[base.len..]) |*member| member.at += @offsetOf(T, "own");
            for (both, 0..) |member, i| for (both[0..i]) |before| {
                if (std.mem.eql(u8, member.name, before.name)) refuse(T, "two of its members are " ++ member.name);
            };
            if (both.len > most_members) refuse(T, "it has more members than a reader keeps count of");
            break :all both;
        };
    };
}

/// The members of `T`, of any types, the first of them foreign type `first`.
fn ownMembers(comptime T: type, comptime first: usize) [core.wireNames(T).len]Member {
    const info = @typeInfo(T).@"struct";
    const options = if (@hasDecl(T, "strand")) T.strand else .{};
    allow(T, options, &.{ "rename_all", "fields" });
    const names = core.wireNames(T);
    if (info.is_tuple or info.layout != .auto or names.len != info.field_names.len) refuse(T, "a record has each of its fields as a member");
    var members: [names.len]Member = undefined;
    for (&members, names, info.field_names, info.field_types, info.field_attrs, first..) |*member, name, field, F, attrs, index| {
        if (attrs.@"comptime") refuse(T, "a field known when it is compiled");
        for (name) |c| if (!std.ascii.isAscii(c)) refuse(T, "a member's name that is not ASCII");
        const fields = if (@hasField(@TypeOf(options), "fields")) options.fields else .{};
        const own = if (@hasField(@TypeOf(fields), field)) @field(fields, field) else .{};
        allow(T, own, &.{ "name", "omit", "omit_if" });
        const Is = struct {
            fn default(place: []u8, c: *Context) core.DecodeError!void {
                places.valueAt(F, place).* = try copied(F, comptime attrs.defaultValue(F).?, c);
            }
            fn theDefault(place: []const u8, c: *Context) core.EncodeError!bool {
                const value = places.constValueAt(F, place).*;
                const other = comptime attrs.defaultValue(F).?;
                try c.chargeWork(1);
                if (F == []const u8) {
                    if (value.len != other.len) return false;
                    for (value, other) |x, y| {
                        try c.chargeWork(1);
                        if (x != y) return false;
                    }
                    return true;
                }
                return switch (@typeInfo(F)) {
                    .bool, .int, .float, .@"enum" => value == other,
                    .optional => value == null,
                    else => comptime refuse(T, "a default that is left out is null, text, a number, a word or a bool"),
                };
            }
            fn byItself(place: []const u8) bool {
                return own.omit_if(places.constValueAt(F, place).*);
            }
        };
        const omit: @EnumLiteral() = if (@hasField(@TypeOf(own), "omit")) own.omit else .never;
        if (omit == .default_value and @typeInfo(F) == .optional and attrs.defaultValue(F).? != null) refuse(T, "a default that is left out is null, text, a number, a word or a bool");
        member.* = .{
            .name = name,
            .field = field,
            .at = @offsetOf(T, field),
            .shape = &OfIndex(index).shape,
            .default = if (attrs.defaultValue(F) != null) .{ .copy = Is.default } else null,
            .is_null = if (@typeInfo(F) == .optional) Typed(F).isNull else null,
            .left_out = if (@hasField(@TypeOf(own), "omit_if")) .{ .where = Is.byItself } else switch (omit) {
                .never => .never,
                .null_value => .{ .where = Typed(F).isNull },
                .default_value => .{ .by_default = Is.theDefault },
                else => refuse(T, "no such omit"),
            },
        };
    }
    return members;
}
/// A field's default as strand gives it to a record: a copy in the reading's own memory,
/// counted and charged as what is read is.
fn copied(comptime T: type, value: T, c: *Context) core.DecodeError!T {
    try c.chargeWork(1);
    switch (@typeInfo(T)) {
        .optional => |i| if (value) |one| return try copied(i.child, one, c),
        .pointer => |i| {
            if (i.size != .slice) refuse(T, "a default with a pointer to one");
            try c.node();
            if (i.child == u8) {
                try c.span(value.len, false);
                try c.chargeWork(value.len);
                if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidUtf8;
                const text = try c.allocPointer(T, value.len);
                @memcpy(text, value);
                return text;
            }
            try c.enter();
            defer c.leave();
            try c.count(value.len);
            const items = try c.allocPointer(T, value.len);
            for (items, value) |*to, one| to.* = try copied(i.child, one, c);
            return items;
        },
        .@"struct" => |i| {
            var all = value;
            inline for (i.field_names, i.field_types) |name, F| @field(all, name) = try copied(F, @field(value, name), c);
            return all;
        },
        .@"union" => switch (value) {
            inline else => |one, tag| return @unionInit(T, @tagName(tag), try copied(@TypeOf(one), one, c)),
        },
        .array => refuse(T, "a default with an array"),
        else => {},
    }
    try c.node();
    return value;
}
fn OfIndex(comptime index: usize) type {
    return struct {
        const shape: Shape = .{ .request = .{}, .kind = .{ .foreign = index } };
    };
}

/// The types of a joined type's own members, read and written by strand itself.
fn OwnTypes(comptime T: type) type {
    const Base = @FieldType(T, "base");
    return struct {
        const types: []const type = (if (isJoined(Base)) OwnTypes(Base).types else &[_]type{}) ++ @typeInfo(@FieldType(T, "own")).@"struct".field_types;

        fn readers(comptime Any: type) [types.len]*const Any.Foreign {
            comptime {
                var all: [types.len]*const Any.Foreign = undefined;
                for (&all, types) |*one, F| one.* = struct {
                    fn read(cursor: *Any.Cursor, place: []u8) Any.Error!void {
                        places.valueAt(F, place).* = try cursor.read(F, .{});
                    }
                }.read;
                return all;
            }
        }
        fn writers(comptime Any: type) [types.len]*const Any.Foreign {
            comptime {
                var all: [types.len]*const Any.Foreign = undefined;
                for (&all, types) |*one, F| one.* = struct {
                    fn write(w: Any, place: []const u8, active: Any.Active) Any.Error!void {
                        return w.leaf(F, places.constValueAt(F, place).*, active);
                    }
                }.write;
                return all;
            }
        }
    };
}

fn Pointed(comptime T: type, comptime field: []const u8) type {
    return @typeInfo(@FieldType(T, field)).pointer.child;
}

/// Reads any shape from the cursor of `Access`.
fn Reader(comptime Access: type) type {
    const Backend = Pointed(Pointed(Access, "cursor"), "backend");
    if (!@hasDecl(Backend, "memberKey") or @hasDecl(Backend, "formatting") or !Backend.capabilities.scalar_roots or !Backend.capabilities.utf8_text) @compileError("a described type is read from JSON");
    return struct {
        cursor: *Cursor,
        foreign: []const *const Foreign = &.{},

        const Self = @This();
        const Error = Access.Error;
        const Cursor = Pointed(Access, "cursor");
        const Foreign = fn (cursor: *Cursor, place: []u8) Error!void;

        /// Reads the value whose type called this as its hook.
        fn root(r: Self, shape: *const Shape, place: []u8) Error!void {
            const c = r.cursor.context;
            // strand counts the hook that got here, which is none of the type's own.
            if (!shape.hooked) c.hook_depth -= 1;
            defer if (!shape.hooked) {
                c.hook_depth += 1;
            };
            r.ask(shape.request);
            try r.body(shape, place);
        }

        fn ask(r: Self, request: core.Request) void {
            r.cursor.request = request;
            if (r.cursor.context.diagnostics) |d| d.expected = request.expected;
        }
        /// A value that holds another is one value with it.
        fn uncount(r: Self) void {
            if (!r.cursor.context.replaying) r.cursor.context.items -= 1;
        }
        fn peek(r: Self) Error!core.Event {
            var access: Access = .{ .cursor = r.cursor };
            return access.peek();
        }
        fn take(r: Self) Error!core.Event {
            const event = try r.peek();
            r.cursor.pending = null;
            // Where raw values are checked for syntax alone, a look lets a number past its limit by,
            // as it may be kept as its bytes: what takes it holds it to that.
            if (event == .number and @TypeOf(r.cursor.context.limits.numeric_bytes).fromRaw(event.number.bytes.len).compare(r.cursor.context.limits.numeric_bytes) == .gt) return error.LengthLimit;
            return event;
        }
        fn mark(r: Self) Checkpoint {
            return if (r.cursor.context.diagnostics) |d| d.checkpoint() else .none;
        }
        fn restore(r: Self, to: Checkpoint) void {
            if (r.cursor.context.diagnostics) |d| d.restore(to);
        }

        fn value(r: Self, shape: *const Shape, place: []u8) Error!void {
            @setRuntimeSafety(true);
            const c = r.cursor.context;
            switch (shape.kind) {
                .leaf => |leaf| switch (leaf) {
                    inline else => |which| {
                        const T = LeafOf(which);
                        places.valueAt(T, place).* = try r.cursor.read(T, .{});
                        return;
                    },
                },
                .coded => |coded| {
                    try c.node();
                    r.uncount();
                    return r.value(coded.child, coded.set(place));
                },
                .foreign => |index| return r.foreign[index](r.cursor, place),
                else => {},
            }
            r.ask(shape.request);
            try c.node();
            try c.chargeWork(1);
            if (!shape.hooked) return r.body(shape, place);
            try c.enterHook();
            defer c.leaveHook();
            return r.body(shape, place);
        }

        /// Reads what is counted, and asked for, already.
        fn body(r: Self, shape: *const Shape, place: []u8) Error!void {
            switch (shape.kind) {
                .leaf, .coded, .foreign => {
                    r.uncount();
                    return r.value(shape, place);
                },
                .word => |word| return r.readWord(word),
                .number => {
                    r.uncount();
                    return r.value(shapeOf(u32), place);
                },
                .words => |words| {
                    r.uncount();
                    words.of(try r.cursor.read([]const u8, .{}), place);
                },
                .optional => |optional| {
                    if (try r.peek() == .none) {
                        r.cursor.pending = null;
                        return optional.clear(place);
                    }
                    r.uncount();
                    return r.value(optional.child, optional.set(place));
                },
                .pointer => |pointer| {
                    r.uncount();
                    const memory = try r.allocate(pointer.items, 1, pointer.items.alignment - 1);
                    try r.value(pointer.items.child, memory);
                    pointer.set(place, memory);
                },
                .list => |list| return r.readList(list, place),
                .pairs => |pairs| return r.readPairs(pairs, place),
                .record => |record| return r.readRecord(record, place),
                .choice => |choice| return r.readChoice(choice, place),
                .passed => {
                    var access: Access = .{ .cursor = r.cursor };
                    return access.skip();
                },
                .present => {
                    r.uncount();
                    r.ask(.{ .nullable = true });
                    try r.cursor.context.node();
                    try r.cursor.context.chargeWork(1);
                    if (try r.peek() == .none) {
                        r.cursor.pending = null;
                        return error.CustomRejected;
                    }
                    r.uncount();
                    return r.value(&passed, &.{});
                },
            }
        }

        fn readWord(r: Self, word: []const u8) Error!void {
            const c = r.cursor.context;
            r.cursor.request = .{ .expected = .symbol };
            const event = try r.take();
            if (event != .text) return error.UnexpectedType;
            const said = event.text.bytes;
            try c.span(said.len, false);
            // Once as text, and once as the word it is held to.
            try c.chargeWork(said.len);
            try c.chargeWork(said.len);
            if (!std.mem.eql(u8, said, word)) return error.UnknownVariant;
        }

        /// `padding` is what strand counts for an alignment.
        fn allocate(r: Self, items: Items, n: usize, padding: usize) Error![]u8 {
            const c = r.cursor.context;
            const bytes = std.math.mul(usize, items.size, n) catch return error.AllocationLimit;
            const charged = std.math.add(usize, bytes, padding) catch return error.AllocationLimit;
            var charge = c.allocation_budget.reserve(charged) catch return error.AllocationLimit;
            errdefer charge.release();
            const memory: []u8 = switch (items.alignment) {
                inline 1, 2, 4, 8, 16 => |alignment| try c.storage.alignedAlloc(u8, .fromByteUnits(alignment), bytes),
                // unreachable: `itemsOf` has no other.
                else => unreachable,
            };
            charge.consume();
            return memory;
        }
        /// Room for more than the `n` that `old` has, which are copied.
        fn grow(r: Self, items: Items, old: []u8, n: usize, hint: ?usize, padding: usize) Error!struct { []u8, usize } {
            const ceiling = r.cursor.context.limits.container_items;
            const capacity = if (n == 0 and hint != null) @min(@max(hint.?, 1), ceiling) else try Context.grownCapacity(n, ceiling);
            const memory = try r.allocate(items, capacity, padding);
            try r.cursor.context.chargeWork(n);
            @memcpy(memory[0 .. n * items.size], old[0 .. n * items.size]);
            return .{ memory, capacity };
        }
        fn opened(r: Self) ?usize {
            return if (comptime @hasDecl(Backend, "opened")) r.cursor.backend.opened() else null;
        }

        fn readList(r: Self, shape: List, place: []u8) Error!void {
            const c = r.cursor.context;
            var access: Access = .{ .cursor = r.cursor };
            var compound = try access.begin(.sequence);
            defer compound.abort();
            const hint = r.opened();
            const padding = shape.items.alignment - 1;
            var items = try r.allocate(shape.items, 0, padding);
            var capacity: usize = 0;
            var n: usize = 0;
            while (try compound.hasNext()) : (n += 1) {
                if (n >= c.limits.container_items) return error.ItemLimit;
                try c.count(1);
                if (n == capacity) items, capacity = try r.grow(shape.items, items, n, hint, padding);
                const before = r.mark();
                if (c.diagnostics) |d| d.index(n);
                try r.value(shape.items.child, items[n * shape.items.size ..]);
                r.restore(before);
            }
            compound.count = n;
            try compound.finish();
            shape.set(place, items[0 .. n * shape.items.size]);
        }

        fn readPairs(r: Self, shape: Pairs, place: []u8) Error!void {
            const c = r.cursor.context;
            const duplicates = c.acceptance.duplicates orelse .reject;
            var access: Access = .{ .cursor = r.cursor };
            var compound = try access.begin(.map);
            defer compound.abort();
            const hint = compound.header.len orelse r.opened();
            var items = try r.allocate(shape.entries, 0, 0);
            var capacity: usize = 0;
            var n: usize = 0;
            var index: Names(usize) = .{};
            defer index.deinit(c);
            while (try compound.hasNext()) {
                if (n >= c.limits.container_items) return error.ItemLimit;
                const key = try compound.key([]const u8);
                const before = r.mark();
                if (c.diagnostics) |d| d.field(key);
                // The format refuses a key given twice, unless it is asked to let it by.
                const again: ?usize = if (duplicates == .reject) null else try r.entryOf(shape, items, n, key, &index);
                if (again == null and n == capacity) items, capacity = try r.grow(shape.entries, items, n, hint, 0);
                const entry = items[(again orelse n) * shape.entries.size ..][0..shape.entries.size];
                compound.key_pending = false;
                compound.count += 1;
                if (again != null and duplicates == .first) {
                    // Checked as a raw value is, which a record's second member is not.
                    try r.cursor.skipUnread();
                } else {
                    if (again == null) places.valueAt([]const u8, entry[shape.key_at..]).* = key;
                    try r.value(shape.entries.child, entry[shape.value_at..]);
                }
                r.restore(before);
                if (again == null) n += 1;
            }
            try compound.finish();
            shape.set(place, items[0 .. n * shape.entries.size]);
        }
        /// Which of the `n` entries has `key`: the few compared one by one, and
        /// more found by their hashes.
        fn entryOf(r: Self, shape: Pairs, items: []const u8, n: usize, key: []const u8, index: *Names(usize)) Error!?usize {
            const c = r.cursor.context;
            if (n <= compared) {
                for (0..n) |i| {
                    const other = places.constValueAt([]const u8, items[i * shape.entries.size + shape.key_at ..]).*;
                    try c.chargeWork(@min(key.len, other.len) + 1);
                    if (std.mem.eql(u8, key, other)) return i;
                }
                return null;
            }
            for (index.entries.items.len..n) |i| {
                const other = places.constValueAt([]const u8, items[i * shape.entries.size + shape.key_at ..]).*;
                _ = try index.add(c, other, i);
            }
            try c.chargeWork(key.len + 1);
            return index.get(c, key);
        }
        const compared = 16;

        fn readRecord(r: Self, shape: Record, place: []u8) Error!void {
            const c = r.cursor.context;
            const duplicates = c.acceptance.duplicates orelse .reject;
            var access: Access = .{ .cursor = r.cursor };
            var compound = try access.begin(.record);
            defer compound.abort();
            var given: std.bit_set.Static(most_members) = .empty;
            var passed_over: PassedOver = .{};
            defer passed_over.deinit(c);
            var count: usize = 0;
            var next: usize = 0;
            while (try r.memberName()) |name| {
                const found = try member(shape, c, name, next);
                if (count >= c.limits.container_items) return error.ItemLimit;
                count += 1;
                const i = found orelse {
                    if (c.acceptance.reject_unknown_fields) {
                        if (c.diagnostics) |d| d.field(name);
                        return error.UnknownField;
                    }
                    if (c.acceptance.duplicates == .reject) try passed_over.add(c, name);
                    try r.cursor.skip();
                    continue;
                };
                next = i + 1;
                const m = shape.members[i];
                if (given.isSet(i) and duplicates == .reject) {
                    if (c.diagnostics) |d| d.field(m.field);
                    return error.DuplicateField;
                }
                if (given.isSet(i) and duplicates == .first) {
                    try r.cursor.skip();
                } else {
                    const before = r.mark();
                    if (c.diagnostics) |d| d.field(m.field);
                    try r.value(m.shape, place[m.at..]);
                    r.restore(before);
                }
                given.set(i);
            }
            if (compound.header.len) |n| if (n != count) return error.SyntaxError;
            for (shape.members, 0..) |m, i| {
                if (given.isSet(i)) continue;
                const before = r.mark();
                if (c.diagnostics) |d| {
                    d.offset = r.cursor.backend.offset();
                    d.field(m.field);
                }
                switch (m.default orelse return error.MissingField) {
                    .set => |set| {
                        try c.chargeWork(1);
                        try c.node();
                        set(place[m.at..]);
                    },
                    .copy => |copy| try copy(place[m.at..], c),
                }
                r.restore(before);
            }
        }
        /// The next member's name, or null where the record ends, which is taken.
        fn memberName(r: Self) Error!?[]const u8 {
            const c = r.cursor.context;
            const backend = r.cursor.backend;
            if (c.diagnostics) |d| d.offset = backend.offset();
            const found = backend.memberKey(c) catch |err| {
                if (c.diagnostics) |d| d.offset = backend.offset();
                return err;
            };
            const name = (found orelse return null).bytes;
            try c.node();
            try c.span(name.len, true);
            try c.chargeWork(name.len);
            return name;
        }
        /// The member `name` is, `next` the likeliest: a writer keeps an order.
        fn member(shape: Record, c: *Context, name: []const u8, next: usize) Error!?usize {
            if (next < shape.members.len and std.mem.eql(u8, shape.members[next].name, name)) return next;
            for (shape.members, 0..) |m, i| if (std.mem.eql(u8, m.name, name)) return i;
            if (c.acceptance.names != .fold_case) return null;
            for (shape.members, 0..) |m, i| {
                try c.chargeWork(@min(name.len, m.name.len) + 1);
                if (foldsTo(name, m.name)) return i;
            }
            return null;
        }

        fn readChoice(r: Self, shape: Choice, place: []u8) Error!void {
            const c = r.cursor.context;
            if (shape.through) {
                r.uncount();
                r.ask(.{});
                try c.node();
                try c.chargeWork(1);
            }
            // The arm is read where the union is, so one that reads the union
            // again is ended by the depth of hooks.
            const is_one = is_one: {
                try c.enterHook();
                defer c.leaveHook();
                break :is_one try r.readArm(shape, place);
            };
            if (!is_one) return error.CustomRejected;
        }
        /// Reads into `place` the first arm the value is, and says whether the
        /// type has it.
        fn readArm(r: Self, shape: Choice, place: []u8) Error!bool {
            const c = r.cursor.context;
            const backend = r.cursor.backend;
            const start = if (r.cursor.pending != null) r.cursor.pending_start else if (comptime @hasDecl(Backend, "valueOffset")) backend.valueOffset() else backend.offset();
            r.uncount();
            try r.cursor.skipUnread();
            const end = backend.offset();
            const was_replaying = c.replaying;
            c.replaying = true;
            defer c.replaying = was_replaying;
            for (shape.arms, 0..) |arm, i| {
                const to = shape.set(place, i);
                if (try r.trial(arm, to orelse &.{}, start, end)) return to != null;
            }
            if (c.diagnostics) |d| {
                d.offset = start;
                d.expected = .unknown;
            }
            return error.UnknownVariant;
        }
        /// Whether the value that lies between `start` and `end` is one of `arm`.
        noinline fn trial(r: Self, arm: *const Shape, place: []u8, start: usize, end: usize) Error!bool {
            const c = r.cursor.context;
            const depth = c.depth;
            const hooks = c.hook_depth;
            const before = r.mark();
            const code = if (c.diagnostics) |d| d.custom_code else null;
            r.replayed(arm, place, start, end) catch |err| switch (err) {
                // A budget is spent, which says nothing of the arm.
                error.WorkLimit, error.AllocationLimit, error.OutOfMemory, error.BorrowUnavailable => |e| return e,
                else => {
                    if (err == error.DepthLimit and c.acceptance.raw == .strict) return error.DepthLimit;
                    c.depth = depth;
                    c.hook_depth = hooks;
                    if (c.diagnostics) |d| {
                        d.restore(before);
                        d.custom_code = code;
                    }
                    return false;
                },
            };
            return true;
        }
        fn replayed(r: Self, arm: *const Shape, place: []u8, start: usize, end: usize) Error!void {
            comptime if (@hasDecl(Backend, "Replayed")) std.debug.assert(Backend.Replayed == Backend);
            var again: Backend = undefined;
            r.cursor.backend.replay(&again, start, end);
            defer again.deinit();
            var cursor: Cursor = .{ .backend = &again, .context = r.cursor.context };
            try (Self{ .cursor = &cursor }).value(arm, place);
            try again.endInput(r.cursor.context);
        }
    };
}

const passed: Shape = .{ .request = .{}, .hooked = true, .kind = .passed };

fn spent(c: *const Context) error{ AllocationLimit, OutOfMemory } {
    return if (c.allocation_limited) error.AllocationLimit else error.OutOfMemory;
}

/// Whether `name` is `known`, which is ASCII, but for case: Unicode's simple
/// folding, which has two letters more for `s` and `k`.
fn foldsTo(name: []const u8, known: []const u8) bool {
    var rest = name;
    for (known) |letter| {
        const folded: u8, const len: usize = if (rest.len == 0)
            return false
        else if (std.mem.startsWith(u8, rest, "\u{17f}"))
            .{ 's', 2 }
        else if (std.mem.startsWith(u8, rest, "\u{212a}"))
            .{ 'k', 3 }
        else
            .{ std.ascii.toLower(rest[0]), 1 };
        if (folded != std.ascii.toLower(letter)) return false;
        rest = rest[len..];
    }
    return rest.len == 0;
}

/// The names of a record's members that no field has, to refuse one given
/// twice: a few compared one by one, and more found by their hashes.
const PassedOver = struct {
    few: [8][]const u8 = undefined,
    len: usize = 0,
    /// All of them, once there are more than `few`.
    all: Names(void) = .{},

    fn deinit(names: *PassedOver, c: *Context) void {
        names.all.deinit(c);
    }
    fn add(names: *PassedOver, c: *Context, name: []const u8) core.DecodeError!void {
        if (names.len < names.few.len) {
            for (names.few[0..names.len]) |prior| {
                try c.chargeWork(@min(name.len, prior.len));
                if (std.mem.eql(u8, name, prior)) return error.DuplicateField;
            }
            names.few[names.len] = name;
            names.len += 1;
            return;
        }
        if (names.all.entries.items.len == 0) for (names.few) |prior| {
            _ = try names.all.add(c, prior, {});
        };
        if (try names.all.add(c, name, {})) return error.DuplicateField;
    }
};

/// Names found by their hashes, however those fall: below the first name by the
/// bits of its hash, the lowest first. Names of one hash are compared, which is
/// charged, so that no input chooses names that cost more than its limit on
/// work, as it can where they are in a table.
fn Names(comptime Kept: type) type {
    return struct {
        entries: std.ArrayList(Entry) = .empty,

        const Self = @This();
        const Entry = struct { hash: u64, below: [2]u32 = @splat(none), name: []const u8, value: Kept };
        const none = std.math.maxInt(u32);
        const Place = union(enum) { found: usize, free: struct { at: usize, side: u1 } };

        fn deinit(names: *Self, c: *Context) void {
            names.entries.deinit(c.allocator());
        }
        /// Whether `name` is there already. It is from here on.
        fn add(names: *Self, c: *Context, name: []const u8, value: Kept) core.DecodeError!bool {
            try c.chargeWork(name.len + 1);
            const count = std.math.cast(u32, names.entries.items.len) orelse return error.ItemLimit;
            if (count == none) return error.ItemLimit;
            const hash = std.hash.Wyhash.hash(0, name);
            const place: ?Place = if (count == 0) null else try names.find(c, name, hash);
            if (place) |known| if (known == .found) return true;
            names.entries.append(c.allocator(), .{ .hash = hash, .name = name, .value = value }) catch return spent(c);
            if (place) |known| names.entries.items[known.free.at].below[known.free.side] = count;
            return false;
        }
        fn get(names: *const Self, c: *Context, name: []const u8) core.DecodeError!?Kept {
            if (names.entries.items.len == 0) return null;
            return switch (try names.find(c, name, std.hash.Wyhash.hash(0, name))) {
                .found => |i| names.entries.items[i].value,
                .free => null,
            };
        }
        fn find(names: *const Self, c: *Context, name: []const u8, hash: u64) core.DecodeError!Place {
            var at: usize = 0;
            var bits = hash;
            while (true) {
                const entry = names.entries.items[at];
                if (entry.hash == hash) {
                    try c.chargeWork(@min(name.len, entry.name.len) + 1);
                    if (std.mem.eql(u8, name, entry.name)) return .{ .found = at };
                }
                const side: u1 = @truncate(bits);
                bits >>= 1;
                if (entry.below[side] == none) return .{ .free = .{ .at = at, .side = side } };
                at = entry.below[side];
            }
        }
    };
}

/// Writes any shape to the serializer of `Access`.
fn Writer(comptime Access: type) type {
    const Out = Pointed(Access, "out");
    if (Out.capabilities.nested_optional or @hasDecl(Out, "columns") or @hasDecl(Out, "holdsContent") or !@hasDecl(Out, "validates_text")) @compileError("a described type is written as JSON");
    return struct {
        out: *Out,
        context: *Context,
        foreign: []const *const Foreign = &.{},

        const Self = @This();
        const Foreign = fn (w: Self, place: []const u8, active: Active) Error!void;
        const Error = Access.Error;
        const Active = @FieldType(Access, "active");
        const Frame = @typeInfo(@typeInfo(Active).optional.child).pointer.child;

        /// Writes the value whose type called this as its hook.
        fn root(w: Self, shape: *const Shape, place: []const u8, active: Active) Error!void {
            const c = w.context;
            // strand counts the hook that got here, which is none of the type's own.
            if (!shape.hooked) c.hook_depth -= 1;
            defer if (!shape.hooked) {
                c.hook_depth += 1;
            };
            try w.body(shape, place, active);
        }

        fn leaf(w: Self, comptime T: type, one: T, active: Active) Error!void {
            try w.context.node();
            var access: Access = .{ .out = w.out, .context = w.context, .active = active };
            try access.write(one);
        }

        fn value(w: Self, shape: *const Shape, place: []const u8, active: Active) Error!void {
            @setRuntimeSafety(true);
            const c = w.context;
            switch (shape.kind) {
                .leaf => |which| switch (which) {
                    inline else => |one| {
                        const T = LeafOf(one);
                        return w.leaf(T, places.constValueAt(T, place).*, active);
                    },
                },
                .coded => |coded| if (coded.get(place)) |at| {
                    try c.node();
                    c.items -= 1;
                    return w.value(coded.child, at, active);
                },
                .foreign => |index| return w.foreign[index](w, place, active),
                else => {},
            }
            try c.node();
            try c.chargeWork(1);
            if (!shape.hooked) return w.body(shape, place, active);
            try c.enterHook();
            defer c.leaveHook();
            return w.body(shape, place, active);
        }

        /// Writes what is counted already.
        fn body(w: Self, shape: *const Shape, place: []const u8, active: Active) Error!void {
            const c = w.context;
            switch (shape.kind) {
                .leaf, .foreign => {
                    c.items -= 1;
                    return w.value(shape, place, active);
                },
                .word => |word| {
                    try c.span(word.len, false);
                    try c.chargeWork(word.len);
                    return w.out.text(word, c);
                },
                .number => {
                    c.items -= 1;
                    return w.value(shapeOf(u32), place, active);
                },
                .words => |words| {
                    c.items -= 1;
                    return w.leaf([]const u8, words.text(place), active);
                },
                .optional => |optional| {
                    const at = optional.get(place) orelse return w.out.nullValue(c);
                    c.items -= 1;
                    return w.value(optional.child, at, active);
                },
                // Nothing in the outer one: what is there is a null.
                .coded => return w.out.nullValue(c),
                .pointer => |pointer| {
                    const at = pointer.get(place);
                    var above = active;
                    while (above) |frame| : (above = frame.previous) {
                        try c.chargeWork(1);
                        if (frame.address == @intFromPtr(at.ptr)) return error.CycleDetected;
                    }
                    const frame: Frame = .{ .address = @intFromPtr(at.ptr), .previous = active };
                    c.items -= 1;
                    return w.value(pointer.items.child, at, &frame);
                },
                .list => |list| {
                    const items = list.get(place);
                    const n = items.len / list.items.size;
                    try w.begin(.sequence, "", n);
                    defer c.leave();
                    for (0..n) |i| try w.value(list.items.child, items[i * list.items.size ..], active);
                    return w.out.end(c);
                },
                .pairs => |pairs| {
                    const items = pairs.get(place);
                    const n = items.len / pairs.entries.size;
                    try w.begin(.map, "", n);
                    defer c.leave();
                    for (0..n) |i| {
                        const entry = items[i * pairs.entries.size ..][0..pairs.entries.size];
                        const key = places.constValueAt([]const u8, entry[pairs.key_at..]).*;
                        try c.span(key.len, true);
                        try w.leaf([]const u8, key, active);
                        try w.value(pairs.entries.child, entry[pairs.value_at..], active);
                    }
                    return w.out.end(c);
                },
                .record => |record| return w.writeRecord(record, place, active),
                .choice => |choice| {
                    c.items -= 1;
                    const held = choice.get(place);
                    return w.value(held.shape, held.at, active);
                },
                .passed, .present => return error.CustomRejected,
            }
        }

        fn begin(w: Self, kind: core.Kind, name: []const u8, n: usize) Error!void {
            try w.context.enter();
            errdefer w.context.leave();
            try w.context.count(n);
            try w.out.begin(kind, name, n, w.context);
        }

        fn writeRecord(w: Self, shape: Record, place: []const u8, active: Active) Error!void {
            const c = w.context;
            var count: usize = 0;
            for (shape.members) |m| {
                if (!try w.isLeftOut(m, place[m.at..])) count += 1;
            }
            try w.begin(.record, shape.type_name, count);
            defer c.leave();
            for (shape.members) |m| {
                if (try w.isLeftOut(m, place[m.at..])) continue;
                try c.node();
                try c.span(m.name.len, true);
                try c.chargeWork(m.name.len);
                try w.out.key(m.name, c);
                try w.value(m.shape, place[m.at..], active);
            }
            try w.out.end(c);
        }
        fn isLeftOut(w: Self, m: Member, place: []const u8) Error!bool {
            if (w.context.omit_nulls) if (m.is_null) |is_null| if (is_null(place)) return true;
            return switch (m.left_out) {
                .never => false,
                .where => |is_left_out| is_left_out(place),
                .by_default => |is_left_out| is_left_out(place, w.context),
            };
        }
    };
}
