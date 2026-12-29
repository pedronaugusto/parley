//! The Skills extension (`io.modelcontextprotocol/skills`, revision beta):
//! instructions a server publishes for an agent, each a directory of files
//! read as resources. `Shelf` serves them; `list`, `get`, `readFile` and
//! `directory` are a client's.
//!
//! The specification is a beta. What is here follows it, and may change from
//! one version of parley to the next where the rest of parley would not;
//! `revision` names what this version speaks.
//!
//! A skill is another party's instructions. What comes with one is checked
//! here to be whole and to be what its entry says; whether to follow it,
//! and what it may do, is the program's to ask its user.
const std = @import("std");
const strand = @import("strand");
const types = @import("types.zig");
const wire = @import("wire.zig");
const entry = @import("skills/entry.zig");
const Client = @import("Client.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Raw = strand.json.Raw;

/// The skills a server serves.
pub const Shelf = @import("skills/Shelf.zig");
pub const extension = entry.extension;
pub const revision = entry.revision;
pub const main_file = entry.main_file;
pub const directory_mime_type = entry.directory_mime_type;
pub const max_files = entry.max_files;
pub const max_size = entry.max_size;
pub const Skill = entry.Skill;
pub const File = entry.File;
pub const Flaw = entry.Flaw;
pub const CheckError = entry.CheckError;
pub const Frontmatter = entry.Frontmatter;
pub const readSkill = entry.readSkill;
pub const frontmatterOf = entry.frontmatterOf;
pub const digest = entry.digest;

/// What a server lists.
pub const Listing = struct {
    skills: []const Skill,
    /// The entries that are no skill a host may load, each with why: for the
    /// user to be told.
    refused: []const Refused,
};

pub const Refused = struct {
    /// The entry as the server wrote it.
    entry: Raw,
    why: Flaw,
};

/// `NotDeclared`: the server did not declare the extension, or not the part
/// of it asked for, so nothing was sent.
pub const ListError = Client.ListError || error{NotDeclared};

/// Every skill the server lists, on `arena`. A server may serve more than it
/// lists: `get` asks for one by its URI.
pub fn list(client: *Client, io: Io, arena: Allocator, options: Client.CallOptions) ListError!Listing {
    if (client.extension(extension) == null) return error.NotDeclared;
    const entries = try client.listAll(io, arena, Raw, .{ .method = Shelf.list_method, .field = "skills" }, options);
    var skills: std.ArrayList(Skill) = .empty;
    var refused: std.ArrayList(Refused) = .empty;
    for (entries) |item| {
        if (readSkill(arena, item.bytes, client.jsonLimits())) |skill| {
            try skills.append(arena, skill);
        } else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidSkill, error.TooLarge => |why| try refused.append(arena, .{ .entry = item, .why = why }),
        }
    }
    return .{ .skills = skills.items, .refused = refused.items };
}

pub const GetError = Client.CallError || Flaw || error{NotDeclared};

/// The skill whose `SKILL.md` is `uri`, listed or not, as it is now or as the
/// client keeps it (`Client.Options.cache`). A
/// server that serves none there answers with a failure (`Failed`).
pub fn get(client: *Client, io: Io, arena: Allocator, uri: []const u8, options: Client.CallOptions) GetError!Skill {
    if (client.extension(extension) == null) return error.NotDeclared;
    const result = try client.request(io, arena, Shelf.get_method, .{ .uri = uri }, options);
    const Got = struct { skill: Raw };
    const got = strand.json.parseLeaky(Got, arena, result, types.readOptions(client.jsonLimits())) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Protocol,
    };
    const skill = try readSkill(arena, got.skill.bytes, client.jsonLimits());
    if (!std.mem.eql(u8, skill.uri, uri)) return error.InvalidSkill;
    return skill;
}

pub const ReadError = Client.CallError || error{Unverified};

/// The bytes of the file `uri` of `skill`, on `arena`, checked against the
/// entry (`Skill.check`). A file the entry does not name is not asked for:
/// `Unverified`, as one whose bytes are others is. After it, `get` and `list`
/// ask the server, whatever the client keeps.
///
/// Of a skill made as it is read (`Skill.files` null) nothing vouches for
/// the bytes but the frontmatter of its `SKILL.md`; a host may refuse such
/// a skill before it reads any.
pub fn readFile(client: *Client, io: Io, arena: Allocator, skill: *const Skill, uri: []const u8, options: Client.CallOptions) ReadError![]const u8 {
    if (skill.files != null and skill.file(uri) == null) return error.Unverified;
    const read = try fetch(client, io, arena, uri, options);
    return checked(client, arena, skill, uri, read) catch |err| {
        // An answer kept from before the skill changed is asked for again.
        if (err != error.Unverified) return err;
        const cache = if (client.cache) |*held| held else return err;
        // The entry may be the older one: what gives it is the server's too.
        for ([_][]const u8{ "resources/read", Shelf.list_method, Shelf.get_method }) |method| cache.drop(io, method);
        return checked(client, arena, skill, uri, try fetch(client, io, arena, uri, options));
    };
}

fn checked(client: *const Client, arena: Allocator, skill: *const Skill, uri: []const u8, read: ?[]const u8) CheckError![]const u8 {
    const bytes = read orelse return error.Unverified;
    try skill.check(arena, uri, bytes, client.jsonLimits());
    return bytes;
}

/// What the server gives for `uri`, or null where that is something else.
fn fetch(client: *Client, io: Io, arena: Allocator, uri: []const u8, options: Client.CallOptions) Client.CallError!?[]const u8 {
    for (try client.readResource(io, arena, uri, options)) |contents| {
        if (!std.mem.eql(u8, contents.uri, uri)) continue;
        return contents.bytes(arena) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidContents => error.Protocol,
        };
    }
    return null;
}

/// What lies directly in the directory `uri` (no slash at its end) on the
/// server now, its own directories of the type `directory_mime_type`. Only a
/// server that declares it reads directories is asked. It adds nothing to
/// the entry of a skill, which alone says what the skill's files are.
pub fn directory(client: *Client, io: Io, arena: Allocator, uri: []const u8, options: Client.CallOptions) ListError![]const types.Resource {
    const declared = client.extension(extension) orelse return error.NotDeclared;
    const Settings = struct { directoryRead: bool = false };
    const settings = strand.json.parseLeaky(Settings, arena, declared.bytes, types.readOptions(client.jsonLimits())) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.NotDeclared,
    };
    if (!settings.directoryRead) return error.NotDeclared;
    var params: Io.Writer.Allocating = .init(arena);
    params.writer.writeAll("{\"uri\":") catch return error.OutOfMemory;
    wire.writeString(&params.writer, uri) catch return error.OutOfMemory;
    params.writer.writeByte('}') catch return error.OutOfMemory;
    return client.listAll(io, arena, types.Resource, .{
        .method = Shelf.directory_method,
        .field = "resources",
        .params = .{ .bytes = params.written() },
    }, options);
}
