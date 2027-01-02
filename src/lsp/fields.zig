//! How the protocol's members are read and written where their type does not
//! say it: sets of words and numbers that may grow, and null where it is not
//! the same as nothing.
const std = @import("std");
const Form = @import("../described.zig").Form;

/// The reading and writing of `Set`, an open set of words: a union with an arm
/// for each of `words`, in their order, and last an arm `other` that keeps the
/// text of any other.
pub fn Words(comptime Set: type, comptime words: []const []const u8) type {
    const names = @typeInfo(Set).@"union".field_names;
    comptime std.debug.assert(names.len == words.len + 1);
    comptime std.debug.assert(std.mem.eql(u8, names[words.len], "other"));
    return struct {
        pub fn of(word: []const u8) Set {
            inline for (words, names[0..words.len]) |known, name| {
                if (std.mem.eql(u8, known, word)) return @unionInit(Set, name, {});
            }
            return .{ .other = word };
        }
        pub fn text(value: Set) []const u8 {
            return switch (value) {
                .other => |word| word,
                // An arm's number is its word's place.
                inline else => |_, tag| words[@backingInt(tag)],
            };
        }
    };
}

/// The codec of a member that is always there, and may be null: written so
/// where every other null is left out.
pub const OrNull = struct {
    pub const strand_form: Form = .or_null;
};

/// The codec of a member that may be left out, or be null, which says
/// something else: null, or a null in it.
pub fn LeftOutOrNull(comptime T: type) type {
    return struct {
        pub const strand_form: Form = .left_out_or_null;
        pub fn isLeftOut(value: ??T) bool {
            return value == null;
        }
    };
}

/// A record with a member `name`, whatever is in it: null is as if it were left
/// out.
pub fn Has(comptime name: []const u8) type {
    return Holding(Present, name);
}

/// A record with a member `name`, be it null.
pub fn HasOrNull(comptime name: []const u8) type {
    return Holding(Passed, name);
}

fn Holding(comptime Member: type, comptime name: []const u8) type {
    return struct {
        member: Member,

        pub const strand = .{ .fields = .{ .member = .{ .name = name } } };
    };
}

/// Any value, passed over.
const Passed = struct {
    pub const strand_form: Form = .passed;
};

/// Any value but null, passed over.
const Present = struct {
    pub const strand_form: Form = .present;
};
