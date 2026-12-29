//! The skills a server serves. Each is a directory of files, every one a
//! resource of the server's, with an entry that names them all by size and
//! digest; the extension's methods list the entries, give one, and read a
//! directory.
//!
//! A skill's bytes are copied when it is added, and hashed once. One whose
//! content is made as it is read has no entry a shelf could keep: a program
//! serves that with a method and resources of its own.
const Shelf = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("../types.zig");
const cursor = @import("../cursor.zig");
const template = @import("../template.zig");
const registry = @import("../registry.zig");
const Call = @import("../Call.zig");
const Server = @import("../Server.zig");
const entry = @import("entry.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Raw = strand.json.Raw;
const base64 = std.base64.standard;
const log = std.log.scoped(.parley);

gpa: Allocator,
server: *Server,
options: Options,
/// Private: reads every file.
reader: registry.ReadHandler = .{ .readFn = readFile },
/// Private: the skills, each until it is removed.
state: aegis.BlockingGuarded(State) = .init(.{}),
/// Private: held by the one change under way. A change calls the server,
/// which `state` is not held for.
changing: Io.Semaphore = .{ .permits = 1 },

pub const Options = struct {
    /// How long a client may keep the list, an entry and a directory, and
    /// who may share them.
    cache: types.CacheHint = .{},
    /// Entries per page, one at the least. A page is shorter where they are
    /// long: they take half of what one message holds
    /// (`Server.Limits.message`), or are one entry.
    page_size: u32 = 100,
};

/// One file of a skill added.
pub const File = struct {
    /// Its path within the skill, parted by `/`: `references/FORMS.md`.
    path: []const u8,
    bytes: []const u8,
    /// Null: by the path's ending, where it is a common one.
    mime_type: ?[]const u8 = null,
};

/// A skill added.
pub const Spec = struct {
    /// The URI of its directory, whose last segment is the skill's name:
    /// `skill://acme/billing/refunds`.
    uri: []const u8,
    /// Every file of it, `SKILL.md` among them. A skill within its directory
    /// is part of it: that one's files are here too, and it is added as a
    /// skill of its own beside this one.
    files: []const File,
    /// Whether `skills/list` and `resources/list` name it. False: it is
    /// given to a client that knows its URI. A skill within one that is there
    /// already is named by `skills/list` alone, its files being resources of
    /// that one's.
    listed: bool = true,
};

/// `Duplicate`: the skill is there already, or a file of it is another
/// skill's too, with other bytes.
pub const AddError = Server.AddError || entry.Flaw;

const State = struct {
    skills: std.ArrayList(*Held) = .empty,
    /// Bumped by every change, so a cursor from before it is refused.
    generation: u32 = 0,

    fn find(st: *const State, uri: []const u8) ?*Held {
        for (st.skills.items) |held| if (std.mem.eql(u8, held.uri, uri)) return held;
        return null;
    }

    /// The file `uri` of any skill but `other`.
    fn file(st: *const State, uri: []const u8, other: ?*const Held) ?*const Stored {
        for (st.skills.items) |held| {
            if (held == other or entry.under(held.directory, uri) == null) continue;
            for (held.files) |*f| if (std.mem.eql(u8, f.uri, uri)) return f;
        }
        return null;
    }
};

const Stored = struct {
    uri: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    bytes: []const u8,
    mime_type: ?[]const u8,
};

/// A skill on the shelf, all of it on its own arena.
const Held = struct {
    arena: std.heap.ArenaAllocator,
    /// Its `SKILL.md`'s.
    uri: []const u8,
    directory: []const u8,
    /// The `Skill` object, as the methods write it.
    listing: []const u8,
    files: []const Stored,
    listed: bool,

    fn create(gpa: Allocator, spec: Spec, limits: strand.core.Limits) (Allocator.Error || entry.Flaw)!*Held {
        if (spec.files.len > entry.max_files) return error.TooLarge;
        var size: aegis.units.Bytes(u64) = .fromRaw(0);
        for (spec.files) |f| size = size.add(.fromRaw(f.bytes.len)) catch return error.TooLarge;
        if (size.compare(entry.max_size) == .gt) return error.TooLarge;
        const held = try gpa.create(Held);
        errdefer gpa.destroy(held);
        held.* = .{ .arena = .init(gpa), .uri = "", .directory = "", .listing = "", .files = &.{}, .listed = spec.listed };
        errdefer held.arena.deinit();
        const arena = held.arena.allocator();
        // Written as it is given, wherever the server names it.
        for (spec.uri) |c| if (!std.ascii.isGraphical(c)) return error.InvalidSkill;
        held.directory = try arena.dupe(u8, spec.uri);
        held.uri = try entry.fileUri(arena, held.directory, entry.main_file);
        const main = for (spec.files) |f| {
            if (std.mem.eql(u8, f.path, entry.main_file)) break f;
        } else return error.InvalidSkill;
        // What the entry is made from alone: given back once it is written.
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const front = try entry.frontmatterOf(scratch.allocator(), main.bytes, limits);
        if (!entry.isDirectory(held.directory, front.name)) return error.InvalidSkill;
        const characters = std.unicode.utf8CountCodepoints(front.description) catch return error.InvalidSkill;
        if (characters == 0 or characters > 1024) return error.InvalidSkill;
        held.files = try copyFiles(arena, held.directory, spec.files, front);
        held.listing = try writeEntry(arena, scratch.allocator(), held, front.value, limits);
        return held;
    }

    fn destroy(held: *Held, gpa: Allocator) void {
        held.arena.deinit();
        gpa.destroy(held);
    }
};

fn copyFiles(arena: Allocator, root: []const u8, files: []const File, front: entry.Frontmatter) (Allocator.Error || error{InvalidSkill})![]const Stored {
    const stored = try arena.alloc(Stored, files.len);
    for (stored, files, 0..) |*s, f, i| {
        const path = try arena.dupe(u8, f.path);
        const main = std.mem.eql(u8, path, entry.main_file);
        s.* = .{
            .uri = try entry.fileUri(arena, root, path),
            .name = if (main) try arena.dupe(u8, front.name) else entry.lastSegment(path),
            .description = if (main) try arena.dupe(u8, front.description) else null,
            .bytes = try arena.dupe(u8, f.bytes),
            .mime_type = if (f.mime_type) |given| try arena.dupe(u8, given) else typeOf(path),
        };
        // No more than `max_files` of them.
        for (stored[0..i]) |other| if (std.mem.eql(u8, other.uri, s.uri)) return error.InvalidSkill;
    }
    return stored;
}

/// The `Skill` object of `held`, on `arena`.
fn writeEntry(arena: Allocator, scratch: Allocator, held: *const Held, front: strand.json.Value, limits: strand.core.Limits) (Allocator.Error || error{InvalidSkill})![]const u8 {
    const digests = try scratch.alloc([entry.digest_len]u8, held.files.len);
    const files = try scratch.alloc(entry.File, held.files.len);
    for (files, digests, held.files) |*f, *d, stored| {
        d.* = entry.digest(stored.bytes);
        f.* = .{ .uri = stored.uri, .digest = d, .size = stored.bytes.len };
    }
    // Verbatim: a null the author wrote is one here.
    const frontmatter = try written(scratch, front, .{ .gpa = scratch, .limits = limits });
    return written(arena, .{
        .uri = held.uri,
        .frontmatter = @as(Raw, .{ .bytes = frontmatter }),
        .resources = @as([]const entry.File, files),
    }, types.valueOptions(scratch, limits));
}

fn written(arena: Allocator, value: anytype, options: strand.json.WriteOptions) (Allocator.Error || error{InvalidSkill})![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    strand.json.write(&out.writer, value, options) catch |err| return switch (err) {
        error.WriteFailed, error.OutOfMemory => error.OutOfMemory,
        // Text that is not UTF-8, or a number JSON does not have.
        else => error.InvalidSkill,
    };
    return out.written();
}

/// The type of a file by its path's ending, or null.
fn typeOf(path: []const u8) ?[]const u8 {
    const known = std.StaticStringMap([]const u8).initComptime(.{
        .{ ".md", "text/markdown" },
        .{ ".txt", "text/plain" },
        .{ ".csv", "text/csv" },
        .{ ".html", "text/html" },
        .{ ".css", "text/css" },
        .{ ".js", "text/javascript" },
        .{ ".json", "application/json" },
        .{ ".yaml", "application/yaml" },
        .{ ".yml", "application/yaml" },
        .{ ".toml", "application/toml" },
        .{ ".xml", "application/xml" },
        .{ ".pdf", "application/pdf" },
        .{ ".zip", "application/zip" },
        .{ ".svg", "image/svg+xml" },
        .{ ".png", "image/png" },
        .{ ".jpg", "image/jpeg" },
        .{ ".jpeg", "image/jpeg" },
        .{ ".gif", "image/gif" },
        .{ ".webp", "image/webp" },
        .{ ".py", "text/x-python" },
        .{ ".sh", "application/x-sh" },
    });
    return known.get(std.Io.Dir.path.extension(path));
}

/// A shelf of `server`'s, empty: the server declares the extension and
/// resources, and answers its methods. Before clients connect. The shelf is
/// the caller's to free (`deinit`).
pub fn open(gpa: Allocator, io: Io, server: *Server, options: Options) Server.AddError!*Shelf {
    const shelf = try gpa.create(Shelf);
    errdefer gpa.destroy(shelf);
    shelf.* = .{ .gpa = gpa, .server = server, .options = options };
    try server.addMethodFor(io, .{ .name = list_method, .cache = options.cache }, shelf, list);
    errdefer shelf.forget(io, list_method);
    try server.addMethodFor(io, .{ .name = get_method, .cache = options.cache }, shelf, get);
    errdefer shelf.forget(io, get_method);
    try server.addMethodFor(io, .{ .name = directory_method, .cache = options.cache }, shelf, directory);
    errdefer shelf.forget(io, directory_method);
    try server.addExtension(io, .{ .name = entry.extension, .settings = .{ .bytes = "{\"directoryRead\":true}" } });
    // A server of skills has resources, though it has none yet.
    server.options.offers.resources = true;
    return shelf;
}

pub const list_method = "skills/list";
pub const get_method = "skills/get";
pub const directory_method = "resources/directory/read";

/// Takes back a method of a shelf that is not opened after all.
fn forget(shelf: *Shelf, io: Io, method: []const u8) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    _ = shelf.server.removeMethod(io, method, null) catch |err| switch (err) {
        error.Canceled => aegis.assert.never("cancels are blocked here"),
        error.WaiterLimit => aegis.assert.never("a shelf is opened before clients connect, so no call of its methods is waited for"),
    };
}

/// Frees the shelf and its skills. Once the server answers no more requests:
/// it is not told, as it ends too.
pub fn deinit(shelf: *Shelf) void {
    const st = shelf.state.teardown();
    for (st.skills.items) |held| held.destroy(shelf.gpa);
    st.skills.deinit(shelf.gpa);
    shelf.gpa.destroy(shelf);
}

/// Adds a skill, copying it. It is checked first: `SKILL.md` begins with
/// frontmatter that names and describes it, the name is its directory's, and
/// it is within the specification's limits.
///
/// A file past what one message holds (`Server.Limits.message`) is named and
/// cannot be read: a server of large files raises that limit.
pub fn add(shelf: *Shelf, io: Io, spec: Spec) AddError!void {
    const held = try Held.create(shelf.gpa, spec, shelf.server.jsonLimits());
    errdefer held.destroy(shelf.gpa);
    try shelf.changing.wait(io);
    defer shelf.changing.post(io);
    {
        var guard = try shelf.state.acquire(io);
        defer guard.deinit(io);
        const st = guard.value();
        if (st.find(held.uri) != null) return error.Duplicate;
        for (held.files) |f| if (st.file(f.uri, null)) |other| {
            if (!std.mem.eql(u8, other.bytes, f.bytes)) return error.Duplicate;
        };
        try st.skills.append(shelf.gpa, held);
        st.generation +%= 1;
    }
    var added: usize = 0;
    errdefer shelf.withdraw(io, held, added);
    // Found by a read as soon as the server names it.
    for (held.files) |f| {
        if (!try shelf.isShared(io, held, f.uri)) try shelf.server.addResource(io, .{
            .uri = f.uri,
            .name = f.name,
            .description = f.description,
            .mime_type = f.mime_type,
            .size = f.bytes.len,
            .listed = held.listed and std.mem.eql(u8, f.uri, held.uri),
        }, &shelf.reader);
        added += 1;
    }
}

/// Removes the skill whose directory is `uri`; false when there is none. A
/// file that is another skill's too stays.
pub fn remove(shelf: *Shelf, io: Io, uri: []const u8) Io.Cancelable!bool {
    try shelf.changing.wait(io);
    defer shelf.changing.post(io);
    const held = found: {
        var guard = try shelf.state.acquire(io);
        defer guard.deinit(io);
        for (guard.value().skills.items) |held| if (std.mem.eql(u8, held.directory, uri)) break :found held;
        return false;
    };
    shelf.withdraw(io, held, held.files.len);
    held.destroy(shelf.gpa);
    return true;
}

/// Whether the file `uri` of `held` is another skill's too.
fn isShared(shelf: *Shelf, io: Io, held: *const Held, uri: []const u8) Io.Cancelable!bool {
    var guard = try shelf.state.acquire(io);
    defer guard.deinit(io);
    return guard.value().file(uri, held) != null;
}

/// Takes `held` off the shelf, and the first `count` of its files from the
/// server. It is done whole, whoever cancels: nothing reads `held` after.
fn withdraw(shelf: *Shelf, io: Io, held: *const Held, count: usize) void {
    const protection = io.swapCancelProtection(.blocked);
    defer _ = io.swapCancelProtection(protection);
    {
        var guard = shelf.state.acquireUncancelable(io);
        defer guard.deinit(io);
        const st = guard.value();
        for (st.skills.items, 0..) |s, i| if (s == held) {
            _ = st.skills.orderedRemove(i);
            break;
        };
        st.generation +%= 1;
    }
    for (held.files[0..count]) |f| {
        const shared = shared: {
            var guard = shelf.state.acquireUncancelable(io);
            defer guard.deinit(io);
            break :shared guard.value().file(f.uri, held) != null;
        };
        if (shared) continue;
        if (shelf.server.removeResource(io, f.uri, null)) |_| {} else |err| switch (err) {
            error.Canceled => aegis.assert.never("cancels are blocked here"),
            // The server has it no more all the same. A read still under way
            // finds the file under the shelf's lock, or finds it gone.
            error.WaiterLimit => log.warn("a skill's file is removed without waiting for its reads: {t}", .{err}),
        }
    }
}

/// Whether the request may see the resource `uri` (`Server.Options.filter`).
fn admits(shelf: *const Shelf, call: *const Call, uri: []const u8) bool {
    const filter = shelf.server.options.filter orelse return true;
    return filter.admit(call.context, .resources, uri);
}

fn startOf(call: *Call, asked: ?[]const u8, generation: u32) error{InvalidInput}!usize {
    return switch (cursor.start(asked, generation)) {
        .at => |at| at,
        .refused => |why| call.invalid(why),
    };
}

fn readFile(h: *registry.ReadHandler, call: *Call, uri: []const u8) Call.Error!registry.ReadResult {
    const shelf: *Shelf = @alignCast(@fieldParentPtr("reader", h));
    const arena = call.arena;
    const contents = try arena.alloc(types.ResourceContents, 1);
    contents[0] = .{ .uri = uri };
    var guard = try shelf.state.acquire(call.io);
    defer guard.deinit(call.io);
    const file = guard.value().file(uri, null) orelse return error.NotFound;
    if (file.mime_type) |mime_type| contents[0].mime_type = try arena.dupe(u8, mime_type);
    if (std.unicode.utf8ValidateSlice(file.bytes)) {
        contents[0].text = try arena.dupe(u8, file.bytes);
    } else {
        contents[0].blob = base64.Encoder.encode(try arena.alloc(u8, base64.Encoder.calcSize(file.bytes.len)), file.bytes);
    }
    return .{ .contents = contents };
}

const Page = struct { skills: []const Raw, nextCursor: ?[]const u8 };

fn list(shelf: *Shelf, call: *Call, params: struct { cursor: ?[]const u8 = null }) Call.Error!Page {
    const arena = call.arena;
    var guard = try shelf.state.acquire(call.io);
    defer guard.deinit(call.io);
    const st = guard.value();
    var at = try startOf(call, params.cursor, st.generation);
    var skills: std.ArrayList(Raw) = .empty;
    const room = shelf.server.options.limits.message.convert(usize).divTrunc(2) catch aegis.assert.never("two is not zero");
    var size: aegis.units.Bytes(usize) = .fromRaw(0);
    while (at < st.skills.items.len) : (at += 1) {
        const held = st.skills.items[at];
        if (!held.listed or !shelf.admits(call, held.uri)) continue;
        size = size.add(.fromRaw(held.listing.len)) catch aegis.assert.never("what is in memory is no more than memory");
        const full = skills.items.len >= shelf.options.page_size or size.compare(room) == .gt;
        // Another page is named only where it has an entry.
        if (skills.items.len != 0 and full) return .{ .skills = skills.items, .nextCursor = try cursor.write(arena, st.generation, at) };
        try skills.append(arena, .{ .bytes = try arena.dupe(u8, held.listing) });
    }
    return .{ .skills = skills.items, .nextCursor = null };
}

fn get(shelf: *Shelf, call: *Call, params: struct { uri: []const u8 }) Call.Error!struct { skill: Raw } {
    var guard = try shelf.state.acquire(call.io);
    defer guard.deinit(call.io);
    const held = guard.value().find(params.uri) orelse return error.NotFound;
    if (!shelf.admits(call, held.uri)) return error.NotFound;
    return .{ .skill = .{ .bytes = try call.arena.dupe(u8, held.listing) } };
}

const Children = struct { resources: []const types.Resource, nextCursor: ?[]const u8 };

fn directory(shelf: *Shelf, call: *Call, params: struct { uri: []const u8, cursor: ?[]const u8 = null }) Call.Error!Children {
    const arena = call.arena;
    var children: std.array_hash_map.String(types.Resource) = .empty;
    var guard = try shelf.state.acquire(call.io);
    defer guard.deinit(call.io);
    const st = guard.value();
    for (st.skills.items) |held| {
        const inside = std.mem.eql(u8, held.directory, params.uri) or entry.under(held.directory, params.uri) != null;
        if (!inside or !shelf.admits(call, held.uri)) continue;
        for (held.files) |f| {
            const rest = entry.under(params.uri, f.uri) orelse continue;
            if (!shelf.admits(call, f.uri)) continue;
            const slash = std.mem.findScalar(u8, rest, '/');
            const uri = f.uri[0 .. f.uri.len - rest.len + (slash orelse rest.len)];
            if (children.contains(uri)) continue;
            // Copied: the answer is written once the shelf may change again.
            const kept = try arena.dupe(u8, uri);
            try children.put(arena, kept, if (slash != null) .{
                .uri = kept,
                .name = try template.decoded(arena, entry.lastSegment(kept)),
                .mime_type = entry.directory_mime_type,
            } else .{
                .uri = kept,
                .name = try arena.dupe(u8, f.name),
                .description = if (f.description) |text| try arena.dupe(u8, text) else null,
                .mime_type = if (f.mime_type) |text| try arena.dupe(u8, text) else null,
                .size = f.bytes.len,
            });
        }
    }
    if (children.count() == 0) return error.NotFound;
    const all = children.values();
    const from = @min(try startOf(call, params.cursor, st.generation), all.len);
    const to = from + @min(all.len - from, @max(shelf.options.page_size, 1));
    return .{ .resources = all[from..to], .nextCursor = if (to < all.len) try cursor.write(arena, st.generation, to) else null };
}
