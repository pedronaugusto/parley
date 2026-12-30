//! An agent's text on a screen: what is spelled out, and the host of a URL.
const std = @import("std");
const show = @import("show.zig");

const testing = std.testing;

fn expectShown(expected: []const u8, bytes: []const u8, form: show.Form) !void {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try out.writer.print("{f}", .{show.text(bytes, form)});
    try testing.expectEqualStrings(expected, out.written());
    // A text that hides nothing is written as it is.
    try testing.expectEqual(!std.mem.eql(u8, expected, bytes), show.hides(bytes, form));
}

test "text a person can see is written as it is" {
    for ([_][]const u8{ "", "ls -la ~/src", "Grüße, 世界", "C:\\new\\Users", "\\\\server\\x", "⚠\u{fe0f} careful" }) |plain| {
        try expectShown(plain, plain, .line);
        try expectShown(plain, plain, .block);
    }
}

test "characters that are not seen or change others are spelled out" {
    const cases = [_]struct { []const u8, []const u8 }{
        // A terminal sequence that clears the screen, and one by its C1 control.
        .{ "\x1b[2Jok", "\\u{1b}[2Jok" },
        .{ "a\u{9b}2J", "a\\u{9b}2J" },
        .{ "\x00\x7f", "\\u{0}\\u{7f}" },
        // A right-to-left override: `gpj.exe` seen as `exe.jpg`.
        .{ "\u{202e}gpj.exe", "\\u{202e}gpj.exe" },
        .{ "a\u{200b}b\u{2060}c\u{feff}", "a\\u{200b}b\\u{2060}c\\u{feff}" },
        // Tags, which spell a text nobody sees.
        .{ "ok\u{e0061}\u{e0062}", "ok\\u{e0061}\\u{e0062}" },
        .{ "a\u{e0100}", "a\\u{e0100}" },
        .{ "a\u{2028}b", "a\\u{2028}b" },
        // A carriage return alone writes over the line.
        .{ "rm x\recho", "rm x\\u{d}echo" },
        // Bytes that are not UTF-8: one alone, an overlong `/`, a cut character.
        .{ "\xff", "\\xff" },
        .{ "\xc0\xaf", "\\xc0\\xaf" },
        .{ "\xe4\xb8", "\\xe4\\xb8" },
    };
    for (cases) |case| {
        try expectShown(case[1], case[0], .line);
        try expectShown(case[1], case[0], .block);
    }
}

test "a line break stays in a block and is spelled out in a line" {
    try expectShown("a\n\tb\r\nc", "a\n\tb\r\nc", .block);
    try expectShown("a\\u{a}\\u{9}b\\u{d}\\u{a}c", "a\n\tb\r\nc", .line);
}

test "a text that holds a spelling is not taken for what it spells" {
    try expectShown("\\u{5c}u{202e}", "\\u{202e}", .line);
    try expectShown("\\u{5c}xff", "\\xff", .line);
    // Not whole, so it spells nothing.
    try expectShown("\\xf", "\\xf", .line);
    try expectShown("\\user", "\\user", .line);
}

test "the host of a URL, or null where readers may differ" {
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "https://example.com", "example.com" },
        .{ "HTTP://Example.com:8080/a?b#c", "Example.com" },
        .{ "https://example.com?x=@evil.test", "example.com" },
        .{ "https://user:pass@example.com/", "example.com" },
        // What a hurried reader takes for the host is a user's name.
        .{ "https://bank.example@evil.test/login", "evil.test" },
        .{ "https://[2001:db8::1]:443/", "[2001:db8::1]" },
        .{ "https://xn--bcher-kva.example/", "xn--bcher-kva.example" },
        .{ "https://b\u{fc}cher.example/", null },
        .{ "https://good.example\\@evil.test/", null },
        .{ "https://good.example%2f.evil.test/", null },
        .{ "https://good.example\t/", null },
        .{ "https://", null },
        .{ "https:///example.com", null },
        .{ "https://user@", null },
        .{ "https://example.com:80a/", null },
        .{ "https://[::1", null },
        .{ "https:example.com", null },
        .{ "javascript:alert(1)", null },
        .{ "file:///etc/passwd", null },
        .{ " https://example.com", null },
        .{ "", null },
    };
    for (cases) |case| {
        const host = show.host(case[0]);
        if (case[1]) |expected| {
            try testing.expectEqualStrings(expected, host orelse return error.NoHost);
        } else try testing.expectEqual(@as(?[]const u8, null), host);
    }
}
