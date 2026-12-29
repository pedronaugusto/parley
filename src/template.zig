//! Resource templates (RFC 6570): whether a URI is one of a template's, and
//! what each of the template's expressions stands for in it. Literal text
//! matches itself, `{name}` one or more characters but `/`, `{+name}` one or
//! more of any, and `{#name}` a `#` and any after it.
const std = @import("std");

const Allocator = std.mem.Allocator;

/// What one expression of a template stands for in a URI.
pub const Variable = struct {
    /// The variable's name, without its operator or modifier: `path` for
    /// `{+path}`.
    name: []const u8,
    /// A `{name}` value percent-decoded; a `{+name}` or `{#name}` one as the
    /// URI has it, without the `#`.
    value: []const u8,
};

/// Where an expression's text lies in the URI.
const Span = struct { start: usize, end: usize };

/// Whether `uri` matches `pattern`.
pub fn matches(pattern: []const u8, uri: []const u8) bool {
    return match(pattern, uri, &.{});
}

/// The variables of `pattern` in `uri`, in the pattern's order, on `arena`;
/// null where it does not match. Names point into `pattern`, and values may
/// point into `uri`.
pub fn variables(arena: Allocator, pattern: []const u8, uri: []const u8) Allocator.Error!?[]const Variable {
    const spans = try arena.alloc(Span, std.mem.countScalar(u8, pattern, '{'));
    if (!match(pattern, uri, spans)) return null;
    var found: std.ArrayList(Variable) = .empty;
    try found.ensureTotalCapacity(arena, spans.len);
    var at: usize = 0;
    for (spans) |span| {
        // Matched, every `{` opens an expression that closes.
        const open = std.mem.findScalarPos(u8, pattern, at, '{') orelse break;
        const close = std.mem.findScalarPos(u8, pattern, open, '}') orelse break;
        at = close + 1;
        const expression = pattern[open + 1 .. close];
        const text = uri[span.start..span.end];
        const wide = isWide(expression);
        found.appendAssumeCapacity(.{
            .name = nameOf(expression),
            .value = if (!wide) try decoded(arena, text) else if (expression[0] == '#') text[1..] else text,
        });
    }
    return found.items;
}

/// Whether an expression matches any character, `/` included.
fn isWide(expression: []const u8) bool {
    return expression.len != 0 and (expression[0] == '+' or expression[0] == '#');
}

fn nameOf(expression: []const u8) []const u8 {
    const operators = "+#./;?&";
    const start: usize = if (expression.len != 0 and std.mem.findScalar(u8, operators, expression[0]) != null) 1 else 0;
    const name = expression[start..];
    return name[0 .. std.mem.findAny(u8, name, ":*") orelse name.len];
}

/// `text` with each `%XX` as the byte it stands for; a `%` that begins none
/// stays as it is.
pub fn decoded(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.mem.findScalar(u8, text, '%') == null) return text;
    const out = try arena.alloc(u8, text.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) : (n += 1) {
        if (text[i] == '%' and text.len - i > 2) {
            const high = std.fmt.charToDigit(text[i + 1], 16) catch null;
            const low = std.fmt.charToDigit(text[i + 2], 16) catch null;
            if (high) |h| if (low) |l| {
                out[n] = (h << 4) | l;
                i += 3;
                continue;
            };
        }
        out[n] = text[i];
        i += 1;
    }
    return out[0..n];
}

/// Whether `uri` matches `pattern`; where it does, `spans` holds where each
/// expression's text lies, as many as there is room for.
fn match(pattern: []const u8, uri: []const u8, spans: []Span) bool {
    // An expression matched: which it is, where the pattern goes on after
    // it, and where what it matches ends, one character in at first and
    // moved on where the rest of the pattern does not match from there.
    const Matched = struct { index: usize, after: usize, end: usize };
    // The last expression of any characters, and the last of a segment's
    // since. Nothing before either is tried again: it ends as early as it
    // can, and the expression after it takes whatever it leaves.
    var any: ?Matched = null;
    var segment: ?Matched = null;
    // Where the first segment expression since `any` begins.
    var first: usize = 0;
    // The expression the pattern comes to next.
    var index: usize = 0;
    var p: usize = 0;
    var u: usize = 0;
    while (p < pattern.len or u < uri.len) {
        if (p < pattern.len and u < uri.len) {
            if (pattern[p] != '{') {
                if (uri[u] == pattern[p]) {
                    p += 1;
                    u += 1;
                    continue;
                }
            } else {
                const close_at = std.mem.findScalarPos(u8, pattern, p, '}') orelse return false;
                const expression = pattern[p + 1 .. close_at];
                const wide = isWide(expression);
                const begins = if (wide and expression[0] == '#') uri[u] == '#' else wide or uri[u] != '/';
                if (begins) {
                    const matched: Matched = .{ .index = index, .after = close_at + 1, .end = u + 1 };
                    if (index < spans.len) spans[index] = .{ .start = u, .end = matched.end };
                    if (wide) {
                        any = matched;
                        segment = null;
                    } else {
                        if (segment == null) first = u;
                        segment = matched;
                    }
                    index += 1;
                    p = matched.after;
                    u = matched.end;
                    continue;
                }
            }
        }
        // The pattern does not go on here: the last expression takes one
        // character more.
        if (segment) |*s| if (s.end < uri.len and uri[s.end] != '/') {
            s.end += 1;
            if (s.index < spans.len) spans[s.index].end = s.end;
            index = s.index + 1;
            p = s.after;
            u = s.end;
            continue;
        };
        const w = if (any) |*a| a else return false;
        if (w.end == uri.len) return false;
        if (segment != null) {
            // Begun anywhere in this segment, the first segment expression
            // ends where it has ended already: it begins past the next `/`.
            const slash = std.mem.findScalarPos(u8, uri, first, '/') orelse return false;
            w.end += slash + 1 - first;
            segment = null;
        } else w.end += 1;
        if (w.index < spans.len) spans[w.index].end = w.end;
        index = w.index + 1;
        p = w.after;
        u = w.end;
    }
    return true;
}

fn expectVariables(expected: []const Variable, pattern: []const u8, uri: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const found = (try variables(arena.allocator(), pattern, uri)).?;
    try std.testing.expectEqual(expected.len, found.len);
    for (expected, found) |e, f| {
        try std.testing.expectEqualStrings(e.name, f.name);
        try std.testing.expectEqualStrings(e.value, f.value);
    }
}

test "a template's variables are what its expressions stand for" {
    try expectVariables(&.{}, "test://static", "test://static");
    try expectVariables(&.{ .{ .name = "table", .value = "users" }, .{ .name = "id", .value = "42" } }, "db://{table}/{id}", "db://users/42");
    try expectVariables(&.{.{ .name = "path", .value = "a/b%20c.txt" }}, "file:///{+path}", "file:///a/b%20c.txt");
    try expectVariables(&.{ .{ .name = "page", .value = "intro" }, .{ .name = "part", .value = "two" } }, "doc://{page}{#part}", "doc://intro#two");
    // A plain expression's text is decoded; what is no escape stays.
    try expectVariables(&.{.{ .name = "city", .value = "São/Paulo %zz%4" }}, "sky://{city}", "sky://S%C3%A3o%2FPaulo %zz%4");
    // Operators and modifiers are not the name's.
    try expectVariables(&.{ .{ .name = "a", .value = "xy" }, .{ .name = "b", .value = "z" } }, "t://{a:2}/{b*}", "t://xy/z");
}

test "an expression that runs on past a literal holds all it ran over" {
    try expectVariables(&.{ .{ .name = "name", .value = "a" }, .{ .name = "ext", .value = "b.c" } }, "f://{name}.{ext}!", "f://a.b.c!");
    try expectVariables(&.{ .{ .name = "dir", .value = "x/y" }, .{ .name = "file", .value = "z" } }, "f://{+dir}/{file}.md", "f://x/y/z.md");
}

test "a URI that is not the template's has no variables, and none are made without memory" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expect(try variables(arena.allocator(), "db://{table}/{id}", "db://users") == null);
    try std.testing.expect(try variables(arena.allocator(), "db://{table", "db://users") == null);
    try std.testing.expectError(error.OutOfMemory, variables(std.testing.failing_allocator, "db://{table}", "db://users"));
}
