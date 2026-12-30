//! Properties of what reads and shows an agent's bytes. Run seeded in every
//! test run, and by the fuzzer under `bay properties --fuzz`.
const std = @import("std");
const shake = @import("shakedown");
const strand = @import("strand");
const mcp = @import("../types.zig");
const wire = @import("../wire.zig");
const show = @import("show.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const limits = wire.limitsFor(wire.default_message);

/// The text `written` spells, or an error where it is not a writing of
/// `show`'s.
fn unspelled(gpa: std.mem.Allocator, written: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var rest = written;
    while (rest.len > 0) {
        if (std.mem.startsWith(u8, rest, "\\u{")) {
            const end = std.mem.findScalar(u8, rest, '}') orelse return error.CutSpelling;
            const character = try std.fmt.parseInt(u21, rest[3..end], 16);
            var utf8: [4]u8 = undefined;
            const len = try std.unicode.utf8Encode(character, &utf8);
            try out.appendSlice(gpa, utf8[0..len]);
            rest = rest[end + 1 ..];
        } else if (rest.len >= 4 and rest[0] == '\\' and rest[1] == 'x' and std.ascii.isHex(rest[2]) and std.ascii.isHex(rest[3])) {
            try out.append(gpa, try std.fmt.parseInt(u8, rest[2..4], 16));
            rest = rest[4..];
        } else {
            try out.append(gpa, rest[0]);
            rest = rest[1..];
        }
    }
    return out.items;
}

const texts = [_][]const u8{
    "rm -rf build\r\nmake \\u{202e} \\xff C:\\new",
    "\x1b[31mred\x1b[0m \u{202e}abc\u{202c} \u{200d}\u{e0041}\u{feff}",
    "a\u{85}b\u{2028}c\\\\u{5c}\xe4\xb8",
};

/// Any bytes: what is written is UTF-8 with no control character in it but a
/// block's own line breaks and tabs, spells the bytes it was written from,
/// and is those bytes exactly where nothing is hidden.
fn shown(_: void, c: *shake.Case) !void {
    var buffer: [256]u8 = undefined;
    const input = shake.gen.mutated(c.source, &buffer, &texts);
    const form: show.Form = if (shake.gen.boolean(c.source)) .line else .block;
    var out: std.Io.Writer.Allocating = .init(c.gpa);
    try show.write(&out.writer, input, form);
    const written = out.written();

    if (!std.unicode.utf8ValidateSlice(written)) return error.NotUtf8;
    for (written, 0..) |byte, i| switch (byte) {
        '\n', '\t' => if (form == .line) return error.LineBroken,
        '\r' => if (form == .line or i + 1 == written.len or written[i + 1] != '\n') return error.ControlShown,
        0x00...0x08, 0x0b, 0x0c, 0x0e...0x1f, 0x7f => return error.ControlShown,
        else => {},
    };
    // The C1 controls are two bytes in UTF-8.
    for (0x80..0xa0) |second| {
        const last: u8 = @intCast(second); // safe: under 0xa0
        if (std.mem.find(u8, written, &.{ 0xc2, last }) != null) return error.ControlShown;
    }
    if (!std.mem.eql(u8, try unspelled(c.gpa, written), input)) return error.NotTheText;
    if (show.hides(input, form) == std.mem.eql(u8, written, input)) return error.HidesDisagrees;
}

test "text shown holds no control character and reads back as the text" {
    try shake.check(std.testing.allocator, {}, shown, .{ .cases = 2000 });
}

const urls = [_][]const u8{
    "https://user:pass@example.com:8080/path?q=@x#f",
    "http://[2001:db8::1]:80/",
    "https://good.example\\@evil.test/",
};

/// Any URL: a host is a part of it, and holds nothing a host does not.
fn hosted(_: void, c: *shake.Case) !void {
    var buffer: [128]u8 = undefined;
    const input = shake.gen.mutated(c.source, &buffer, &urls);
    const host = show.host(input) orelse return;
    if (host.len == 0) return error.EmptyHost;
    if (std.mem.find(u8, input, host) == null) return error.HostNotInUrl;
    if (std.mem.findAny(u8, host, "/\\@?#% \t\r\n") != null) return error.HostHoldsMore;
}

test "the host of any URL is a host, from the URL" {
    try shake.check(std.testing.allocator, {}, hosted, .{ .cases = 2000 });
}

const updates = [_][]const u8{
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"hi\"}}}",
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"tool_call\",\"toolCallId\":\"t\",\"title\":\"T\",\"kind\":\"edit\",\"content\":[{\"type\":\"diff\",\"path\":\"/a\",\"newText\":\"b\"}]}}",
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"plan_update\",\"plan\":{\"type\":\"items\",\"planId\":\"p\",\"entries\":[]}}}",
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"usage_update\",\"used\":5,\"size\":9,\"cost\":{\"amount\":0.5,\"currency\":\"USD\"}}}",
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"config_option_update\",\"configOptions\":[{\"type\":\"select\",\"id\":\"i\",\"name\":\"n\",\"currentValue\":\"v\",\"options\":[{\"value\":\"v\",\"name\":\"V\"}]}]}}",
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"subagent_update\",\"sessionId\":\"c\",\"state\":{\"state\":\"idle\"},\"title\":null}}",
    "{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"_ours\",\"n\":[1,2]}}",
};

fn encoded(gpa: std.mem.Allocator, value: anytype) ![]const u8 {
    return (try strand.json.Raw.encode(gpa, value, mcp.valueOptions(gpa, limits))).bytes;
}

/// Any params of an update: they are refused, or they are written as bytes
/// that read as the same with nothing passed over, and what `types` makes of them can be said again
/// where it is a kind this package knows.
fn anyUpdate(_: void, c: *shake.Case) !void {
    var buffer: [512]u8 = undefined;
    const input = shake.gen.mutated(c.source, &buffer, &updates);
    var skipped: types.Skipped = .{};
    const read = v1.read(v1.Updated, c.gpa, input, limits, &skipped) catch |err| switch (err) {
        error.Malformed => return,
        error.OutOfMemory => return err,
    };
    const written = try encoded(c.gpa, read);
    var nothing: types.Skipped = .{};
    const again = try v1.read(v1.Updated, c.gpa, written, limits, &nothing);
    if (nothing.names().len != 0) return error.SkippedAgain;
    if (!std.mem.eql(u8, written, try encoded(c.gpa, again))) return error.NotTheSame;

    const said = read.update.plain(c.gpa, limits, &skipped) catch |err| switch (err) {
        error.Malformed => return,
        error.OutOfMemory => return err,
    };
    switch (said) {
        .update => |update| {
            if (update == .other) return if (read.update != .other) error.KindLost;
            const back = try v1.Update.of(c.gpa, update, read.update == .tool_call);
            if (std.meta.activeTag(back) != std.meta.activeTag(read.update)) return error.KindChanged;
        },
        .commands, .mode, .settings => {},
    }
}

test "any update is refused, or says the same when it is written" {
    try shake.check(std.testing.allocator, {}, anyUpdate, .{ .cases = 2000 });
}
