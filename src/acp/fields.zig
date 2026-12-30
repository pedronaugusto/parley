//! How the fields of ACP's data are read and written where a type's shape
//! does not say it: words that may be new, lists that may be null, an error's
//! code and a request's id.
const strand = @import("strand");
const std = @import("std");

const jsonrpc = strand.jsonrpc;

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
