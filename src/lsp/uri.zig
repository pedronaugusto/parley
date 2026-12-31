//! A document is named by a URI, and a file by its path: a `file:` URI turned
//! into the absolute path it names, and back, percent-escapes read and written.
const std = @import("std");
const builtin = @import("builtin");

/// How a system spells paths: Windows takes `\` and `/` and a drive letter in either case; in a
/// POSIX name `\` and `:` are bytes as any other.
const Style = enum { posix, windows };
/// How this one does.
const host: Style = if (builtin.target.os.tag == .windows) .windows else .posix;

/// The absolute path a `file:` URI names on this system, the caller's to free.
/// Null where it names none: another scheme (`untitled:`), a file of another
/// machine, or an escape that is not two hex digits.
pub fn toPath(gpa: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error!?[]u8 {
    return toPathIn(host, gpa, uri);
}

fn toPathIn(style: Style, a: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error!?[]u8 {
    const prefix = "file://";
    if (!std.mem.startsWith(u8, uri, prefix)) return null;
    var rest = uri[prefix.len..];
    // `file://host/path`: this machine's, or on Windows a share's.
    var share = false;
    if (rest.len == 0 or rest[0] != '/') {
        const slash = std.mem.findScalar(u8, rest, '/') orelse return null;
        const machine = rest[0..slash];
        if (std.ascii.eqlIgnoreCase(machine, "localhost")) {
            rest = rest[slash..];
        } else if (style == .windows and machine.len != 0) {
            share = true;
        } else return null;
    }
    // `file:///C:/x` on Windows: the drive is the path's start.
    if (style == .windows and rest.len >= 3 and rest[0] == '/' and std.ascii.isAlphabetic(rest[1]) and (rest[2] == ':' or (rest.len >= 5 and std.mem.eql(u8, rest[2..5], "%3A")))) rest = rest[1..];
    var out: std.ArrayList(u8) = try .initCapacity(a, rest.len + 2);
    errdefer out.deinit(a);
    if (share) out.appendSliceAssumeCapacity("//");
    var index: usize = 0;
    while (index < rest.len) : (index += 1) {
        const byte = rest[index];
        if (byte != '%') {
            out.appendAssumeCapacity(byte);
            continue;
        }
        if (index + 2 >= rest.len) {
            out.deinit(a);
            return null;
        }
        const high = std.fmt.charToDigit(rest[index + 1], 16) catch null;
        const low = std.fmt.charToDigit(rest[index + 2], 16) catch null;
        if (high == null or low == null) {
            out.deinit(a);
            return null;
        }
        out.appendAssumeCapacity(high.? * 16 + low.?);
        index += 2;
    }
    return try out.toOwnedSlice(a);
}

/// The `file:` URI of the absolute path `path`, the caller's to free: every
/// byte but unreserved ones and `/` escaped, as editors write them.
pub fn fromPath(gpa: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    return fromPathIn(host, gpa, path);
}

fn fromPathIn(style: Style, a: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.appendSlice(a, "file://");
    // A Windows path (`C:\x`) is written `file:///C:/x`.
    const drive = style == .windows and path.len >= 2 and path[1] == ':';
    if (drive) try out.append(a, '/');
    for (path, 0..) |byte, index| {
        const kept = std.ascii.isAlphanumeric(byte) or byte == '/' or byte == '-' or byte == '.' or byte == '_' or byte == '~';
        if (kept) {
            try out.append(a, byte);
        } else if (style == .windows and byte == '\\') {
            try out.append(a, '/');
        } else if (drive and index == 1) {
            try out.append(a, ':');
        } else {
            try out.print(a, "%{X:0>2}", .{byte});
        }
    }
    return out.toOwnedSlice(a);
}

test "a file URI names its path, escapes read" {
    const a = std.testing.allocator;
    const path = (try toPath(a, "file:///home/me/a%20b/c.zig")).?;
    defer a.free(path);
    try std.testing.expectEqualStrings("/home/me/a b/c.zig", path);
    const local = (try toPath(a, "file://localhost/x.zig")).?;
    defer a.free(local);
    try std.testing.expectEqualStrings("/x.zig", local);
    try std.testing.expect(try toPath(a, "untitled:Untitled-1") == null);
    try std.testing.expect(try toPath(a, "file://other/x.zig") == null);
    for ([_][]const u8{ "file:///a%2", "file:///a%", "file:///a%+1", "file:///a%zz", "file:", "file://", "" }) |uri| try std.testing.expect(try toPath(a, uri) == null);
}

test "a share's file is Windows's alone" {
    const a = std.testing.allocator;
    const share = (try toPathIn(.windows, a, "file://server/share/a%20b.zig")).?;
    defer a.free(share);
    try std.testing.expectEqualStrings("//server/share/a b.zig", share);
    try std.testing.expect(try toPathIn(.posix, a, "file://server/share/a.zig") == null);
    const uri = try fromPathIn(.windows, a, "\\\\server\\share\\a.zig");
    defer a.free(uri);
    const back = (try toPathIn(.windows, a, uri)).?;
    defer a.free(back);
    try std.testing.expectEqualStrings("//server/share/a.zig", back);
}

test "a path's URI reads back as the path" {
    const a = std.testing.allocator;
    const written = try fromPath(a, "/home/me/a b/c+d.zig");
    defer a.free(written);
    try std.testing.expectEqualStrings("file:///home/me/a%20b/c%2Bd.zig", written);
    const back = (try toPath(a, written)).?;
    defer a.free(back);
    try std.testing.expectEqualStrings("/home/me/a b/c+d.zig", back);
}

test "a drive and `\\` are Windows's: elsewhere they are bytes of a name" {
    const a = std.testing.allocator;
    const cases = [_]struct { style: Style, path: []const u8, uri: []const u8, back: []const u8 }{
        .{ .style = .windows, .path = "C:\\src\\a.zig", .uri = "file:///C:/src/a.zig", .back = "C:/src/a.zig" },
        .{ .style = .posix, .path = "/w/a\\b.zig", .uri = "file:///w/a%5Cb.zig", .back = "/w/a\\b.zig" },
        .{ .style = .posix, .path = "/c:/x.zig", .uri = "file:///c%3A/x.zig", .back = "/c:/x.zig" },
    };
    for (cases) |case| {
        const written = try fromPathIn(case.style, a, case.path);
        defer a.free(written);
        try std.testing.expectEqualStrings(case.uri, written);
        const back = (try toPathIn(case.style, a, written)).?;
        defer a.free(back);
        try std.testing.expectEqualStrings(case.back, back);
    }
    const escaped = (try toPathIn(.windows, a, "file:///C%3A/src/a.zig")).?;
    defer a.free(escaped);
    try std.testing.expectEqualStrings("C:/src/a.zig", escaped);
}
