//! How the protocol's members are read and written where their type does not
//! say it: sets of words and numbers that may grow, and null where it is not
//! the same as nothing.
const std = @import("std");

/// The reading and writing of `Set`, an open set of words: a union with an arm
/// for each of `words`, in their order, and last an arm `other` that keeps the
/// text of any other.
pub fn Words(comptime Set: type, comptime words: []const []const u8) type {
    const names = @typeInfo(Set).@"union".field_names;
    comptime std.debug.assert(names.len == words.len + 1 and std.mem.eql(u8, names[words.len], "other"));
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
                inline else => |_, tag| comptime spelling: {
                    for (words, names[0..words.len]) |known, name| if (std.mem.eql(u8, name, @tagName(tag))) break :spelling known;
                    unreachable;
                },
            };
        }
        pub fn read(access: anytype) @TypeOf(access.*).Error!Set {
            return of(try access.read([]const u8));
        }
        pub fn write(value: Set, access: anytype) @TypeOf(access.*).Error!void {
            try access.write(text(value));
        }
    };
}

/// The reading and writing of `Set`, an open enum of numbers, as its number.
pub fn Number(comptime Set: type) type {
    return struct {
        pub fn read(access: anytype) @TypeOf(access.*).Error!Set {
            const number = try access.read(u32);
            // safe: the enum is open, so each u32 is one of its values.
            return @fromBackingInt(number);
        }
        pub fn write(value: Set, access: anytype) @TypeOf(access.*).Error!void {
            const number: u32 = @backingInt(value);
            try access.write(number);
        }
    };
}

/// The codec of a member that is always there, and may be null: written so
/// where every other null is left out.
pub fn OrNull(comptime T: type) type {
    return struct {
        pub fn decode(access: anytype) @TypeOf(access.*).Error!?T {
            return access.read(?T);
        }
        pub fn encode(value: ?T, access: anytype) @TypeOf(access.*).Error!void {
            try access.write(value);
        }
    };
}

/// The codec of a member that may be left out, or be null, which says
/// something else: null, or a null in it.
pub fn LeftOutOrNull(comptime T: type) type {
    return struct {
        pub fn decode(access: anytype) @TypeOf(access.*).Error!??T {
            const value: ?T = try access.read(?T);
            return value;
        }
        pub fn encode(value: ??T, access: anytype) @TypeOf(access.*).Error!void {
            const given: ?T = value orelse null;
            try access.write(given);
        }
        pub fn isLeftOut(value: ??T) bool {
            return value == null;
        }
    };
}
