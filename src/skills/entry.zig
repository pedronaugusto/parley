//! What both sides of the Skills extension share: a skill's entry read and
//! checked, its files' digests, and the frontmatter of its `SKILL.md`.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("../types.zig");

const Allocator = std.mem.Allocator;
const Limits = strand.core.Limits;
const Raw = strand.json.Raw;
const Value = strand.json.Value;
const Member = std.meta.Elem(@FieldType(Value, "object"));
const Sha256 = std.crypto.hash.sha2.Sha256;

/// The extension's identifier, as each side declares it.
pub const extension = "io.modelcontextprotocol/skills";
/// The revision of its specification this is.
pub const revision = "beta";
/// The file every skill has, at its root.
pub const main_file = "SKILL.md";
/// The type of a directory resource.
pub const directory_mime_type = "inode/directory";

/// The most files a skill has, `SKILL.md` included, and the most bytes in
/// all of them: what every host takes.
pub const max_files = 512;
pub const max_size: aegis.units.Bytes(u64) = .literal("16MiB");

/// What is wrong with a skill. `InvalidSkill`: it is not what the
/// specification says a skill is. `TooLarge`: it has more files than
/// `max_files`, or more bytes than `max_size`.
pub const Flaw = error{ InvalidSkill, TooLarge };

/// One file of a skill, as its entry names it.
pub const File = struct {
    uri: []const u8,
    /// `sha256:` and 64 lowercase hexadecimal digits.
    digest: []const u8,
    /// The file's length in bytes.
    size: u64,
};

/// `Unverified`: a file's bytes are not what its skill's entry says, or the
/// entry does not name it. They must not be used; a skill that changed since
/// is asked for again (`skills.get`).
pub const CheckError = Allocator.Error || error{Unverified};

/// A skill a server serves: all there is to know of it before a file is read.
pub const Skill = struct {
    /// The URI of its `SKILL.md`. It names the skill within its server
    /// alone: two servers may each have one of the same URI.
    uri: []const u8,
    /// What `SKILL.md` says it is called: a label, which two may share.
    name: []const u8,
    description: []const u8,
    /// The whole frontmatter of `SKILL.md`, one JSON object.
    frontmatter: Raw,
    /// Every file of the skill, `SKILL.md` among them. Null for a skill made
    /// as it is read (`dynamic`), whose bytes nothing vouches for.
    files: ?[]const File,
    meta: ?Raw = null,

    /// The URI of the skill's directory, without a slash at its end.
    pub fn directory(skill: *const Skill) []const u8 {
        return skill.uri[0 .. skill.uri.len - (main_file.len + 1)];
    }

    /// The URI of the file at `path` within the skill, on `arena`: what a
    /// reference in its text (`references/GUIDE.md`) names.
    pub fn uriOf(skill: *const Skill, arena: Allocator, path: []const u8) (Allocator.Error || error{InvalidSkill})![]const u8 {
        return fileUri(arena, skill.directory(), path);
    }

    /// The entry's file `uri`, or null where it names none.
    pub fn file(skill: *const Skill, uri: []const u8) ?*const File {
        for (skill.files orelse return null) |*f| if (std.mem.eql(u8, f.uri, uri)) return f;
        return null;
    }

    /// Checks that `bytes` are the skill's file `uri`: their length and
    /// digest, and for `SKILL.md` that its frontmatter is the entry's. A
    /// digest comes from the server that gives the bytes: it says the two
    /// belong together, and nothing of whether either is to be trusted.
    /// `arena` holds what the check needs.
    pub fn check(skill: *const Skill, arena: Allocator, uri: []const u8, bytes: []const u8, limits: Limits) CheckError!void {
        if (skill.files != null) {
            const named = skill.file(uri) orelse return error.Unverified;
            if (named.size != bytes.len) return error.Unverified;
            if (!std.mem.eql(u8, named.digest, &digest(bytes))) return error.Unverified;
        } else if (!isWithin(skill.directory(), uri)) return error.Unverified;
        if (!std.mem.eql(u8, uri, skill.uri)) return;
        const read = frontmatterOf(arena, bytes, limits) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidSkill => error.Unverified,
        };
        const declared = strand.json.parseLeaky(Value, arena, skill.frontmatter.bytes, .{ .limits = limits }) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.Unverified,
        };
        if (!try same(arena, read.value, declared)) return error.Unverified;
    }
};

/// A skill's entry read from `bytes`, one JSON object, on `arena`, and
/// checked: that it is whole, names each file once and all within the
/// skill's directory, and is within the limits.
pub fn readSkill(arena: Allocator, bytes: []const u8, limits: Limits) (Allocator.Error || Flaw)!Skill {
    const Written = struct {
        uri: []const u8,
        frontmatter: Raw,
        resources: Raw,
        meta: ?Raw = null,

        pub const strand = .{ .fields = .{ .meta = .{ .name = "_meta" } } };
    };
    const written = try parse(Written, arena, bytes, limits);
    const Described = struct { name: []const u8, description: []const u8 };
    const described = try parse(Described, arena, written.frontmatter.bytes, limits);
    var skill: Skill = .{
        .uri = written.uri,
        .name = described.name,
        .description = described.description,
        .frontmatter = written.frontmatter,
        .files = null,
        .meta = written.meta,
    };
    if (!std.mem.endsWith(u8, skill.uri, "/" ++ main_file)) return error.InvalidSkill;
    if (!isDirectory(skill.directory(), skill.name)) return error.InvalidSkill;
    if (std.mem.eql(u8, written.resources.bytes, "\"dynamic\"")) return skill;
    const files = try parse([]const File, arena, written.resources.bytes, limits);
    try checkFiles(arena, &skill, files);
    skill.files = files;
    return skill;
}

fn checkFiles(arena: Allocator, skill: *const Skill, files: []const File) (Allocator.Error || Flaw)!void {
    if (files.len > max_files) return error.TooLarge;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var size: aegis.units.Bytes(u64) = .fromRaw(0);
    for (files) |f| {
        if (!isWithin(skill.directory(), f.uri) or !isDigest(f.digest)) return error.InvalidSkill;
        if ((try seen.getOrPut(arena, f.uri)).found_existing) return error.InvalidSkill;
        size = size.add(.fromRaw(f.size)) catch return error.TooLarge;
    }
    if (!seen.contains(skill.uri)) return error.InvalidSkill;
    if (size.compare(max_size) == .gt) return error.TooLarge;
}

fn parse(comptime T: type, arena: Allocator, bytes: []const u8, limits: Limits) (Allocator.Error || error{InvalidSkill})!T {
    return strand.json.parseLeaky(T, arena, bytes, types.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidSkill,
    };
}

/// The digest of a file whose content is `bytes`, as an entry writes it.
pub fn digest(bytes: []const u8) [digest_len]u8 {
    var hash: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &hash, .{});
    return digest_prefix.* ++ std.fmt.bytesToHex(hash, .lower);
}

const digest_prefix = "sha256:";
/// How long a digest is, as an entry writes it.
pub const digest_len = digest_prefix.len + (2 * Sha256.digest_length);

fn isDigest(text: []const u8) bool {
    if (text.len != digest_len or !std.mem.startsWith(u8, text, digest_prefix)) return false;
    for (text[digest_prefix.len..]) |c| switch (c) {
        '0'...'9', 'a'...'f' => {},
        else => return false,
    };
    return true;
}

/// Whether `uri` may be the directory of a skill called `name`: a scheme,
/// then a path that names one place, whose last segment is `name`, itself one
/// the Agent Skills specification allows. An authority may be empty
/// (`file:///skills/refunds`).
pub fn isDirectory(uri: []const u8, name: []const u8) bool {
    const colon = std.mem.findScalar(u8, uri, ':') orelse return false;
    if (colon == 0 or !std.ascii.isAlphabetic(uri[0])) return false;
    for (uri[0..colon]) |c| if (!std.ascii.isAlphanumeric(c) and std.mem.findScalar(u8, "+-.", c) == null) return false;
    const path = uri[colon + 1 ..];
    if (!isName(name) or !std.mem.eql(u8, lastSegment(path), name)) return false;
    // Up to three: those before an authority, and the one after it.
    const slashes = std.mem.findNone(u8, path, "/") orelse return false;
    return slashes <= 3 and isPath(path[slashes..]);
}

/// Whether `name` is one the Agent Skills specification allows.
fn isName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64 or name[0] == '-' or name[name.len - 1] == '-') return false;
    if (std.mem.find(u8, name, "--") != null) return false;
    for (name) |c| switch (c) {
        'a'...'z', '0'...'9', '-' => {},
        else => return false,
    };
    return true;
}

/// What follows the last slash of `uri`.
pub fn lastSegment(uri: []const u8) []const u8 {
    const slash = std.mem.findScalarLast(u8, uri, '/') orelse return uri;
    return uri[slash + 1 ..];
}

/// What of `uri` lies under `directory`, after its slash; null where it does
/// not lie there.
pub fn under(directory: []const u8, uri: []const u8) ?[]const u8 {
    if (uri.len <= directory.len + 1 or !std.mem.startsWith(u8, uri, directory) or uri[directory.len] != '/') return null;
    return uri[directory.len + 1 ..];
}

/// Whether `uri` is of a file under `directory`, by a path that does not
/// lead out of it, however it is written.
fn isWithin(directory: []const u8, uri: []const u8) bool {
    return isPath(under(directory, uri) orelse return false);
}

/// Whether `path`, of a URI, is segments that each name one thing within the
/// one before: none empty, `.` or `..`, and none that parts in two, or ends
/// the path, once it is decoded or written to a disk.
fn isPath(path: []const u8) bool {
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |segment| {
        if (segment.len == 0 or isDots(segment)) return false;
        var rest = segment;
        while (rest.len != 0) {
            if (rest[0] != '%') {
                if (rest[0] == '?' or rest[0] == '#' or !isNameByte(rest[0])) return false;
                rest = rest[1..];
                continue;
            }
            if (rest.len < 3) return false;
            const high = std.fmt.charToDigit(rest[1], 16) catch return false;
            const low = std.fmt.charToDigit(rest[2], 16) catch return false;
            if (!isNameByte((high << 4) | low)) return false;
            rest = rest[3..];
        }
    }
    return true;
}

/// Whether the name of a file may hold `c` wherever it is kept.
fn isNameByte(c: u8) bool {
    return c != '/' and c != '\\' and !std.ascii.isControl(c);
}

/// Whether a segment is `.` or `..`, a dot also written `%2e`.
fn isDots(segment: []const u8) bool {
    var rest = segment;
    var dots: usize = 0;
    while (rest.len != 0) : (dots += 1) {
        if (rest[0] == '.') {
            rest = rest[1..];
        } else if (std.ascii.startsWithIgnoreCase(rest, "%2e")) {
            rest = rest[3..];
        } else return false;
    }
    return dots == 1 or dots == 2;
}

/// The URI of the file at `path` within `directory`, on `arena`. A path is
/// relative, its segments parted by `/`, none of them empty, `.` or `..`, and
/// none with a backslash or a control character; a byte a URI's path does not
/// take is percent-encoded.
pub fn fileUri(arena: Allocator, directory: []const u8, path: []const u8) (Allocator.Error || error{InvalidSkill})![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll(directory) catch return error.OutOfMemory;
    var segments = std.mem.splitScalar(u8, path, '/');
    while (segments.next()) |segment| {
        if (segment.len == 0 or isDots(segment)) return error.InvalidSkill;
        w.writeByte('/') catch return error.OutOfMemory;
        for (segment) |c| {
            if (!isNameByte(c)) return error.InvalidSkill;
            const plain = std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "-._~!$&'()*+,;=:@", c) != null;
            (if (plain) w.writeByte(c) else w.print("%{X:0>2}", .{c})) catch return error.OutOfMemory;
        }
    }
    return out.written();
}

/// The frontmatter of a `SKILL.md`.
pub const Frontmatter = struct {
    value: Value,
    name: []const u8,
    description: []const u8,
};

/// The frontmatter of a `SKILL.md` whose content is `text`: the YAML between
/// a first line of `---` and the next, as JSON has it. A key that is no
/// text, or a number JSON does not have, is `InvalidSkill`.
pub fn frontmatterOf(arena: Allocator, text: []const u8, limits: Limits) (Allocator.Error || error{InvalidSkill})!Frontmatter {
    const yaml = yamlOf(text) orelse return error.InvalidSkill;
    const value = strand.yaml.parseLeaky(Value, arena, yaml, .{ .limits = limits }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidSkill,
    };
    if (value != .object) return error.InvalidSkill;
    return .{
        .value = value,
        .name = textUnder(value.object, "name") orelse return error.InvalidSkill,
        .description = textUnder(value.object, "description") orelse return error.InvalidSkill,
    };
}

fn yamlOf(text: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    if (!isFence(lines.first())) return null;
    const from = lines.index orelse return null;
    while (lines.next()) |line| {
        if (isFence(line)) return text[from .. @intFromPtr(line.ptr) - @intFromPtr(text.ptr)];
    }
    return null;
}

fn isFence(line: []const u8) bool {
    return std.mem.eql(u8, std.mem.trimEnd(u8, line, " \t\r"), "---");
}

fn textUnder(members: []const Member, key: []const u8) ?[]const u8 {
    for (members) |m| if (std.mem.eql(u8, m.key, key)) return if (m.value == .string) m.value.string else null;
    return null;
}

/// Whether two values say the same: an object's members in any order, a
/// number by what it is and not how it is spelled. `arena` holds the
/// members sorted, so the time is not the square of their count.
fn same(arena: Allocator, a: Value, b: Value) Allocator.Error!bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    switch (a) {
        .null_value => return true,
        .boolean => |x| return x == b.boolean,
        .number => |x| return sameNumber(x, b.number),
        .string => |x| return std.mem.eql(u8, x, b.string),
        .array => |x| {
            if (x.len != b.array.len) return false;
            for (x, b.array) |p, q| if (!try same(arena, p, q)) return false;
            return true;
        },
        .object => |x| {
            if (x.len != b.object.len) return false;
            const left = try arena.dupe(Member, x);
            const right = try arena.dupe(Member, b.object);
            std.mem.sortUnstable(Member, left, {}, before);
            std.mem.sortUnstable(Member, right, {}, before);
            for (left, right) |p, q| {
                if (!std.mem.eql(u8, p.key, q.key)) return false;
                if (!try same(arena, p.value, q.value)) return false;
            }
            return true;
        },
    }
}

fn before(_: void, a: Member, b: Member) bool {
    return std.mem.lessThan(u8, a.key, b.key);
}

fn sameNumber(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return true;
    const whole_a: ?i128 = std.fmt.parseInt(i128, a, 0) catch null;
    const whole_b: ?i128 = std.fmt.parseInt(i128, b, 0) catch null;
    if (whole_a) |x| if (whole_b) |y| return x == y;
    const x = std.fmt.parseFloat(f64, a) catch return false;
    const y = std.fmt.parseFloat(f64, b) catch return false;
    return x == y;
}

const testing = std.testing;

test "a file's digest and frontmatter are the specification's own" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = "---\nname: pdf-processing\ndescription: Extract, fill, and assemble PDF documents\n---\n\n# PDF processing\n\nChoose the matching template from `templates/`.\n";
    try testing.expectEqual(@as(usize, 151), text.len);
    try testing.expectEqualStrings("sha256:99b737495721155ece826d57521e2d66141ebdc1344a400487481ea2642ab19e", &digest(text));
    try testing.expectEqualStrings("sha256:61f4ea6d2c75fde1b4977219e7e3107d491c3c26aefb6686e84d6281c088d9ee", &digest("# Invoice\n\nCustomer:\nAmount:\n"));
    const read = try frontmatterOf(arena.allocator(), text, .{});
    try testing.expectEqualStrings("pdf-processing", read.name);
    try testing.expectEqualStrings("Extract, fill, and assemble PDF documents", read.description);
}

test "a frontmatter ends at its fence, whatever ends its lines, and one that is none is refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{
        "---\r\nname: a\r\ndescription: b\r\n---\r\n# A\r\n",
        "---  \nname: a\ndescription: b\n---",
        "---\nname: a\ndescription: b\n---\n---\nname: c\n---\n",
    }) |text| try testing.expectEqualStrings("a", (try frontmatterOf(a, text, .{})).name);
    for ([_][]const u8{
        "",
        "---",
        "---\n",
        "# A\n---\nname: a\ndescription: b\n---\n",
        "---\nname: a\ndescription: b\n",
        "---\nname: a\n---\n",
        "---\nname: 3\ndescription: b\n---\n",
        "---\n- name\n---\n",
        "---\nname: [a\n---\n",
        "---\n---\n",
    }) |text| try testing.expectError(error.InvalidSkill, frontmatterOf(a, text, .{}));
}

test "two frontmatters are the same by what they say" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const u8, bool }{
        .{ "{\"a\":1,\"b\":[true,null]}", "{\"b\":[true,null],\"a\":1}", true },
        .{ "{\"a\":1.0}", "{\"a\":1}", true },
        .{ "{\"a\":1e2}", "{\"a\":100}", true },
        .{ "{\"a\":\"1\"}", "{\"a\":1}", false },
        .{ "{\"a\":1}", "{\"a\":1,\"b\":2}", false },
        .{ "{\"a\":[1,2]}", "{\"a\":[2,1]}", false },
        .{ "{\"a\":{\"b\":1}}", "{\"a\":{\"b\":2}}", false },
        .{ "{\"a\":9007199254740993}", "{\"a\":9007199254740992}", false },
        .{ "{\"a\":null}", "{\"a\":false}", false },
    };
    for (cases) |case| {
        const left = try strand.json.parseLeaky(Value, a, case[0], .{});
        const right = try strand.json.parseLeaky(Value, a, case[1], .{});
        try testing.expectEqual(case[2], try same(a, left, right));
        try testing.expectEqual(case[2], try same(a, right, left));
    }
}

test "a path names a file within its directory, and never one outside" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("skill://a/b/my%20file%25.md", try fileUri(a, "skill://a", "b/my file%.md"));
    try testing.expectEqualStrings("skill://a/%C3%A9.md", try fileUri(a, "skill://a", "é.md"));
    for ([_][]const u8{ "", "/", "/etc/passwd", "a//b", "../b", "a/..", "./a", "a/", "%2E%2e/b", "a\\b", "a\x00", "a\nb" }) |path|
        try testing.expectError(error.InvalidSkill, fileUri(a, "skill://a", path));
    for ([_][]const u8{ "skill://a/...b/c", "skill://a/my%20file%3F.md", "skill://a/%C3%A9" }) |uri|
        try testing.expect(isWithin("skill://a", uri));
    for ([_][]const u8{ "skill://a/..%2fb", "skill://a/x%2F..%2F..%2Fb", "skill://a/..\\b", "skill://a/..%5cb", "skill://a/x%00", "skill://a/x?y", "skill://a/x#y", "skill://a/%", "skill://a/%2", "skill://a/%+1" }) |uri|
        try testing.expect(!isWithin("skill://a", uri));
    for ([_][]const u8{ "skill://a", "skill://a/", "skill://ab/c", "skill://a/../b", "skill://a/%2e%2E/b", "skill://a/.%2e/b", "http://a/b" }) |uri|
        try testing.expect(!isWithin("skill://a", uri));
}

test "a skill's directory is a URI of one place, under the skill's own name" {
    for ([_][]const u8{ "skill://a", "skill://acme/billing/a", "github://owner/repo/a", "file:///skills/a", "x:a", "x+y.z-1:/b/a" }) |uri|
        try testing.expect(isDirectory(uri, "a"));
    for ([_][]const u8{ "", "a", "/a", "://a", "1x://a", "skill://", "skill://b", "skill://a/", "skill:////a", "skill://b//a", "skill://../a", "skill://b/%2e%2E/a", "skill://b%2f../a", "skill://b?/a", "skill://b#/a", "skill://b\\/a" }) |uri|
        try testing.expect(!isDirectory(uri, "a"));
    for ([_][]const u8{ "..", ".", "A", "a_b", "a--b", "-a", "a-", &@as([65]u8, @splat('a')) }) |name| {
        var buffer: [80]u8 = undefined;
        try testing.expect(!isDirectory(try std.mem.print(&buffer, "skill://x/{s}", .{name}), name));
    }
}

const digest_a = digest_prefix ++ @as([64]u8, @splat('a'));

test "an entry is read as it says, and refused where it is not a skill's" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const front = "\"frontmatter\":{\"name\":\"refunds\",\"description\":\"d\",\"license\":\"Apache-2.0\"}";
    const uri = "\"uri\":\"skill://acme/refunds/SKILL.md\"";
    const main = "{\"uri\":\"skill://acme/refunds/SKILL.md\",\"digest\":\"" ++ digest_a ++ "\",\"size\":175}";
    const skill = try readSkill(a, "{" ++ uri ++ "," ++ front ++ ",\"resources\":[" ++ main ++ "],\"_meta\":{\"x\":1},\"later\":2}", .{});
    try testing.expectEqualStrings("refunds", skill.name);
    try testing.expectEqualStrings("skill://acme/refunds", skill.directory());
    try testing.expectEqual(@as(u64, 175), skill.file(skill.uri).?.size);
    try testing.expectEqualStrings("{\"x\":1}", skill.meta.?.bytes);
    try testing.expect((try readSkill(a, "{" ++ uri ++ "," ++ front ++ ",\"resources\":\"dynamic\"}", .{})).files == null);
    for ([_][]const u8{
        "{" ++ uri ++ "," ++ front ++ "}",
        "{" ++ uri ++ "," ++ front ++ ",\"resources\":\"static\"}",
        "{" ++ uri ++ "," ++ front ++ ",\"resources\":null}",
        "{" ++ uri ++ "," ++ front ++ ",\"resources\":[]}",
        "{" ++ uri ++ "," ++ front ++ ",\"resources\":[" ++ main ++ "," ++ main ++ "]}",
        "{" ++ uri ++ "," ++ front ++ ",\"resources\":[" ++ main ++ ",{\"uri\":\"skill://acme/other/a\",\"digest\":\"" ++ digest_a ++ "\",\"size\":1}]}",
        "{" ++ uri ++ "," ++ front ++ ",\"resources\":[{\"uri\":\"skill://acme/refunds/SKILL.md\",\"digest\":\"sha256:AA\",\"size\":1}]}",
        "{" ++ uri ++ ",\"frontmatter\":{\"name\":\"refund\",\"description\":\"d\"},\"resources\":[" ++ main ++ "]}",
        "{" ++ uri ++ ",\"frontmatter\":{\"name\":\"refunds\"},\"resources\":[" ++ main ++ "]}",
        "{\"uri\":\"skill://acme/refunds\"," ++ front ++ ",\"resources\":\"dynamic\"}",
        "{\"uri\":\"/SKILL.md\",\"frontmatter\":{\"name\":\"\",\"description\":\"d\"},\"resources\":\"dynamic\"}",
        "{\"uri\":\"SKILL.md\"," ++ front ++ ",\"resources\":\"dynamic\"}",
        "[]",
    }) |bytes| try testing.expectError(error.InvalidSkill, readSkill(a, bytes, .{}));
    const large = "{\"uri\":\"skill://acme/refunds/SKILL.md\",\"digest\":\"" ++ digest_a ++ "\",\"size\":16777217}";
    try testing.expectError(error.TooLarge, readSkill(a, "{" ++ uri ++ "," ++ front ++ ",\"resources\":[" ++ large ++ "]}", .{}));
    const whole = "{\"uri\":\"skill://acme/refunds/SKILL.md\",\"digest\":\"" ++ digest_a ++ "\",\"size\":16777216}";
    _ = try readSkill(a, "{" ++ uri ++ "," ++ front ++ ",\"resources\":[" ++ whole ++ "]}", .{});
    const past = "{\"uri\":\"skill://acme/refunds/b\",\"digest\":\"" ++ digest_a ++ "\",\"size\":18446744073709551615}";
    try testing.expectError(error.TooLarge, readSkill(a, "{" ++ uri ++ "," ++ front ++ ",\"resources\":[" ++ whole ++ "," ++ past ++ "]}", .{}));
}

test "a file is checked against its entry" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = "---\nname: a\ndescription: b\n---\n";
    var skill: Skill = .{
        .uri = "skill://a/SKILL.md",
        .name = "a",
        .description = "b",
        .frontmatter = .{ .bytes = "{\"description\":\"b\",\"name\":\"a\"}" },
        .files = &.{
            .{ .uri = "skill://a/SKILL.md", .digest = &comptime constant(text), .size = text.len },
            .{ .uri = "skill://a/x", .digest = &comptime constant("x"), .size = 1 },
        },
    };
    try skill.check(a, "skill://a/SKILL.md", text, .{});
    try skill.check(a, "skill://a/x", "x", .{});
    try testing.expectError(error.Unverified, skill.check(a, "skill://a/x", "y", .{}));
    try testing.expectError(error.Unverified, skill.check(a, "skill://a/x", "xx", .{}));
    try testing.expectError(error.Unverified, skill.check(a, "skill://a/y", "x", .{}));
    skill.frontmatter = .{ .bytes = "{\"name\":\"a\",\"description\":\"b\",\"allowed-tools\":\"x\"}" };
    try testing.expectError(error.Unverified, skill.check(a, "skill://a/SKILL.md", text, .{}));
    // Made as it is read: its frontmatter alone is held to the entry's.
    skill.files = null;
    try testing.expectError(error.Unverified, skill.check(a, "skill://a/SKILL.md", text, .{}));
    try skill.check(a, "skill://a/anything", "at all", .{});
    try testing.expectError(error.Unverified, skill.check(a, "skill://b/x", "x", .{}));
}

/// `digest` where the compiler runs it.
fn constant(comptime bytes: []const u8) [digest_len]u8 {
    @setEvalBranchQuota(100_000);
    return digest(bytes);
}
