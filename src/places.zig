//! A value's bytes as the value, for a walk that knows a type only by its
//! description. Zig checks no such step by itself: here the bytes have to be
//! as many as the value takes, and aligned as it is, or a safe build stops.
const std = @import("std");

/// The `T` that `bytes` begin with.
pub fn valueAt(comptime T: type, bytes: []u8) *T {
    return std.mem.bytesAsValue(T, @as(*align(@alignOf(T)) [@sizeOf(T)]u8, @alignCast(bytes[0..@sizeOf(T)])));
}

/// The `T` that `bytes` begin with, to be read only.
pub fn constValueAt(comptime T: type, bytes: []const u8) *const T {
    return std.mem.bytesAsValue(T, @as(*align(@alignOf(T)) const [@sizeOf(T)]u8, @alignCast(bytes[0..@sizeOf(T)])));
}

/// The values that `bytes` are, whole ones and of some bytes each.
pub fn valuesAt(comptime T: type, bytes: []u8) []T {
    return std.mem.bytesAsSlice(T, @as([]align(@alignOf(T)) u8, @alignCast(bytes)));
}
