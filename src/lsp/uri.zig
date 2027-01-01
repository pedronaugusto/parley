//! A document is named by a URI, and a file by its path: a `file:` URI turned
//! into the absolute path it names, and back, percent-escapes read and written.
//!
//! A document's name is the client's URI for it, letter for letter: one made of
//! its path may be spelled another way (`file:///c%3A/a`, `file:///C:/a`), and
//! the client would take that for another document.
const std = @import("std");
const builtin = @import("builtin");

/// How a system spells paths: Windows takes `\` and `/` and a drive letter in either case; in a
/// POSIX name `\` and `:` are bytes as any other.
const Style = enum { posix, windows };
/// How this one does.
const host: Style = if (builtin.target.os.tag == .windows) .windows else .posix;

/// The absolute path a `file:` URI names on this system, the caller's to free.
/// Null where it names none: another scheme (`untitled:`), a file of another
/// machine but for a share on Windows, an escape that is not two hex digits, or
/// a zero byte. A query and a fragment are passed over.
pub fn toPath(gpa: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error!?[]u8 {
    return toPathIn(host, gpa, uri);
}

fn toPathIn(style: Style, a: std.mem.Allocator, uri: []const u8) std.mem.Allocator.Error!?[]u8 {
    const scheme, const after = std.mem.cutScalar(u8, uri, ':') orelse return null;
    if (!std.ascii.eqlIgnoreCase(scheme, "file")) return null;
    // A query and a fragment are beside the path.
    var rest = after[0 .. std.mem.findAny(u8, after, "?#") orelse after.len];
    // `file://host/path`: this machine's, or on Windows a share's. `file:/path` names none.
    var share = false;
    if (std.mem.cutPrefix(u8, rest, "//")) |named| {
        const slash = std.mem.findScalar(u8, named, '/') orelse return null;
        const machine = named[0..slash];
        share = machine.len != 0 and !std.ascii.eqlIgnoreCase(machine, "localhost");
        if (share and style != .windows) return null;
        rest = if (share) named else named[slash..];
    } else if (!std.mem.startsWith(u8, rest, "/")) return null;
    // `file:///C:/x` on Windows: the drive is the path's start.
    if (style == .windows and !share and rest.len >= 3 and std.ascii.isAlphabetic(rest[1]) and
        (rest[2] == ':' or std.ascii.startsWithIgnoreCase(rest[2..], "%3a"))) rest = rest[1..];
    var out: std.ArrayList(u8) = try .initCapacity(a, rest.len + 2);
    errdefer out.deinit(a);
    if (share) out.appendSliceAssumeCapacity("//");
    var index: usize = 0;
    while (index < rest.len) : (index += 1) {
        const byte = if (rest[index] == '%') escaped(rest[index + 1 ..]) else rest[index];
        // No system has a path with a zero byte: what reads it would stop there.
        if (byte == null or byte == 0) {
            out.deinit(a);
            return null;
        }
        out.appendAssumeCapacity(byte.?);
        if (rest[index] == '%') index += 2;
    }
    return try out.toOwnedSlice(a);
}

/// The byte the two hex digits at the start of `text` are; null where they are
/// not there.
fn escaped(text: []const u8) ?u8 {
    if (text.len < 2) return null;
    const high = std.fmt.charToDigit(text[0], 16) catch return null;
    const low = std.fmt.charToDigit(text[1], 16) catch return null;
    return high * 16 + low;
}

/// The `file:` URI of the absolute path `path`, the caller's to free: every
/// byte but unreserved ones and `/` escaped, as editors write them. On Windows
/// a share's (`\\server\share\x`) is `file://server/share/x`.
pub fn fromPath(gpa: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    return fromPathIn(host, gpa, path);
}

fn fromPathIn(style: Style, a: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var rest = path;
    var share = false;
    if (style == .windows) {
        // `\\?\C:\x` and `\\?\UNC\server\share` are the same, spelled for the system.
        const unc = std.mem.cutPrefix(u8, path, "\\\\?\\UNC\\");
        rest = unc orelse std.mem.cutPrefix(u8, path, "\\\\?\\") orelse path;
        share = unc != null or (rest.len > 2 and isSeparator(rest[0]) and isSeparator(rest[1]));
        if (share and unc == null) rest = rest[2..];
    }
    // A Windows path (`C:\x`) is written `file:///C:/x`.
    const drive = style == .windows and !share and rest.len >= 2 and rest[1] == ':';
    try out.appendSlice(a, if (drive) "file:///" else "file://");
    for (rest, 0..) |byte, index| {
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

fn isSeparator(byte: u8) bool {
    return byte == '/' or byte == '\\';
}

/// That `uri` names `path` where paths are spelled so, or nothing.
fn expectPath(style: Style, path: ?[]const u8, uri: []const u8) !void {
    const a = std.testing.allocator;
    const found = try toPathIn(style, a, uri);
    defer if (found) |it| a.free(it);
    // Both with the URI, which says in a failure which one it was.
    const wanted = try a.print("{s} names {s}", .{ uri, path orelse "nothing" });
    defer a.free(wanted);
    const read = try a.print("{s} names {s}", .{ uri, found orelse "nothing" });
    defer a.free(read);
    try std.testing.expectEqualStrings(wanted, read);
}

test "a file URI names its path, escapes read" {
    for ([_]Style{ .posix, .windows }) |style| {
        try expectPath(style, "/home/me/a b/c.zig", "file:///home/me/a%20b/c.zig");
        for ([_][]const u8{ "file://localhost/x.zig", "FILE:///x.zig", "file:/x.zig", "file:///x.zig?version=1", "file:///x.zig#L3", "file:///x%2ezig" }) |uri| try expectPath(style, "/x.zig", uri);
        try expectPath(style, "/a?b#c", "file:///a%3Fb%23c");
        for ([_][]const u8{ "untitled:Untitled-1", "file:///a%2", "file:///a%", "file:///a%+1", "file:///a%zz", "file:///a%00b", "file:///a\x00b", "file:", "file://", "file://other", "file:x.zig", "file", "" }) |uri| try expectPath(style, null, uri);
    }
}

test "a share's file is Windows's alone" {
    const a = std.testing.allocator;
    for ([_]struct { []const u8, []const u8, []const u8 }{
        .{ "file://server/share/a%20b.zig", "//server/share/a b.zig", "\\\\server\\share\\a b.zig" },
        .{ "file://wsl%24/home/a.zig", "//wsl$/home/a.zig", "//wsl$/home/a.zig" },
        .{ "file://server/share/a.zig", "//server/share/a.zig", "\\\\?\\UNC\\server\\share\\a.zig" },
    }) |case| {
        const uri, const path, const spelled = case;
        try expectPath(.posix, null, uri);
        try expectPath(.windows, path, uri);
        for ([_][]const u8{ path, spelled }) |from| {
            const written = try fromPathIn(.windows, a, from);
            defer a.free(written);
            try std.testing.expectEqualStrings(uri, written);
        }
    }
    // Elsewhere two slashes are a path as any other.
    const written = try fromPathIn(.posix, a, "//server/a.zig");
    defer a.free(written);
    try std.testing.expectEqualStrings("file:////server/a.zig", written);
    try expectPath(.posix, "//server/a.zig", written);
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
        .{ .style = .windows, .path = "\\\\?\\c:\\a.zig", .uri = "file:///c:/a.zig", .back = "c:/a.zig" },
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
    for ([_][]const u8{ "file:///C%3A/src/a.zig", "file:///C%3a/src/a.zig", "file:/C:/src/a.zig" }) |uri| try expectPath(.windows, "C:/src/a.zig", uri);
    try expectPath(.posix, "/C:/src/a.zig", "file:///C%3a/src/a.zig");
}
