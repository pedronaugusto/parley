//! An agent's text on a person's screen: titles, commands and paths are the
//! agent's words, and may hold characters that move the cursor, turn the
//! order of what follows, or are not seen at all. Written here, what is seen
//! is what is there.
const std = @import("std");

const Writer = std.Io.Writer;

/// Where the text goes. `line`: one line of a screen, where a line break or a
/// tab is spelled out too, so that a command on one line is one command.
/// `block`: a text of its own lines, whose line breaks and tabs stay.
pub const Form = enum { line, block };

/// Writes `bytes` with each character that is not seen, or changes how others
/// are, spelled `\u{202e}`: controls, and with them terminal sequences,
/// bidirectional controls, line and paragraph separators, zero-width and
/// filler characters, tags, and the selectors of variants past those of an
/// emoji. A byte that is not UTF-8 is spelled `\xff`. A backslash that would
/// begin such a spelling is spelled itself, so each text has its own writing.
///
/// A joined emoji holds a zero-width joiner, and shows it here.
pub fn write(w: *Writer, bytes: []const u8, form: Form) Writer.Error!void {
    var rest = bytes;
    while (rest.len > 0) {
        const piece = next(rest, form);
        try w.writeAll(rest[0..piece.plain]);
        switch (piece.spelled) {
            .nothing => {},
            .character => |character| try w.print("\\u{{{x}}}", .{character}),
            .byte => |byte| try w.print("\\x{x:0>2}", .{byte}),
        }
        rest = rest[piece.plain + piece.len ..];
    }
}

/// `write`, for `{f}`.
pub fn text(bytes: []const u8, form: Form) std.fmt.Alt(Shown, Shown.print) {
    return .{ .data = .{ .bytes = bytes, .form = form } };
}

/// What `text` prints.
pub const Shown = struct {
    bytes: []const u8,
    form: Form,

    fn print(shown: Shown, w: *Writer) Writer.Error!void {
        return write(w, shown.bytes, shown.form);
    }
};

/// Whether `write` in this form spells anything out: a reason to look twice.
pub fn hides(bytes: []const u8, form: Form) bool {
    return bytes.len > 0 and next(bytes, form).spelled != .nothing;
}

/// The host a URL goes to, without its port, for a person who is asked to
/// open it. Null where it is not an `http` or `https` URL, or is written so
/// that one reader of it may find another host than the next: with a
/// backslash after the host, a character no host has, or a percent sign in
/// it. A host in another script is one only as `xn--`.
pub fn host(url: []const u8) ?[]const u8 {
    const rest = for ([_][]const u8{ "https://", "http://" }) |scheme| {
        if (std.ascii.startsWithIgnoreCase(url, scheme)) break url[scheme.len..];
    } else return null;
    const end = std.mem.findAny(u8, rest, "/?#\\") orelse rest.len;
    if (end < rest.len and rest[end] == '\\') return null;
    const authority = rest[0..end];
    for (authority) |byte| if (!std.ascii.isGraphical(byte)) return null;
    const from = if (std.mem.findScalarLast(u8, authority, '@')) |at| at + 1 else 0;
    const place = authority[from..];
    const len = if (std.mem.startsWith(u8, place, "["))
        (std.mem.findScalar(u8, place, ']') orelse return null) + 1
    else
        std.mem.findScalar(u8, place, ':') orelse place.len;
    if (!isPort(place[len..])) return null;
    const name = place[0..len];
    return if (isHost(name)) name else null;
}

/// Whether what follows a host is nothing, or a port.
fn isPort(after: []const u8) bool {
    if (after.len == 0) return true;
    if (after[0] != ':') return false;
    for (after[1..]) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

fn isHost(name: []const u8) bool {
    if (name.len == 0) return false;
    if (name[0] == '[') {
        const address = name[1 .. name.len - 1];
        for (address) |byte| if (!std.ascii.isHex(byte) and byte != ':' and byte != '.') return false;
        return address.len > 0;
    }
    for (name) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '-' and byte != '.' and byte != '_') return false;
    return true;
}

/// The bytes written as they are, and what is spelled out after them.
const Piece = struct {
    plain: usize,
    spelled: Spelled = .nothing,
    /// The bytes `spelled` stands for.
    len: usize = 0,

    const Spelled = union(enum) { nothing, character: u21, byte: u8 };
};

fn next(bytes: []const u8, form: Form) Piece {
    var i: usize = 0;
    while (i < bytes.len) {
        const character = decode(bytes[i..]) orelse return .{ .plain = i, .spelled = .{ .byte = bytes[i] }, .len = 1 };
        if (isSpelled(character.value, bytes[i + character.len ..], form)) {
            return .{ .plain = i, .spelled = .{ .character = character.value }, .len = character.len };
        }
        i += character.len;
    }
    return .{ .plain = i };
}

const Character = struct { value: u21, len: usize };

/// The character `bytes` begin with; null where they begin with none.
fn decode(bytes: []const u8) ?Character {
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch |err| switch (err) {
        error.Utf8InvalidStartByte => return null,
    };
    if (len > bytes.len or !std.unicode.utf8ValidateSlice(bytes[0..len])) return null;
    var value: u21 = switch (len) {
        1 => bytes[0],
        2 => bytes[0] & 0x1f,
        3 => bytes[0] & 0x0f,
        else => bytes[0] & 0x07,
    };
    for (bytes[1..len]) |byte| value = (value << 6) | (byte & 0x3f);
    return .{ .value = value, .len = len };
}

fn isSpelled(character: u21, after: []const u8, form: Form) bool {
    return switch (character) {
        '\n', '\t' => form == .line,
        // The two of a line's end are one line break.
        '\r' => form == .line or after.len == 0 or after[0] != '\n',
        '\\' => beginsSpelling(after),
        0x20...0x5b, 0x5d...0x7e => false,
        else => isUnseen(character),
    };
}

/// Whether a backslash before `after` reads as the start of a spelling.
fn beginsSpelling(after: []const u8) bool {
    if (std.mem.startsWith(u8, after, "u{")) return true;
    return after.len >= 3 and after[0] == 'x' and std.ascii.isHex(after[1]) and std.ascii.isHex(after[2]);
}

/// Whether a character is not seen, or changes how those around it are.
fn isUnseen(character: u21) bool {
    return switch (character) {
        // Controls.
        0x00...0x1f, 0x7f...0x9f => true,
        // The soft hyphen, the grapheme joiner, and fillers with no ink.
        0xad, 0x34f, 0x115f, 0x1160, 0x17b4, 0x17b5, 0x3164, 0xffa0 => true,
        // The Arabic letter mark, Mongolian's variation selectors and separator.
        0x61c, 0x180b...0x180f => true,
        // Zero-width characters and the marks of a direction.
        0x200b...0x200f => true,
        // Line and paragraph separators, embeddings and overrides.
        0x2028...0x202e => true,
        // The word joiner, invisible operators, isolates, old format characters.
        0x2060...0x206f => true,
        // Selectors of variants, but for the two that say text or emoji.
        0xfe00...0xfe0d, 0xe0100...0xe01ef => true,
        // The byte order mark, and the anchors of an annotation.
        0xfeff, 0xfff9...0xfffb => true,
        // Shorthand and musical format characters.
        0x1bca0...0x1bca3, 0x1d173...0x1d17a => true,
        // Tags.
        0xe0000...0xe007f => true,
        else => false,
    };
}
