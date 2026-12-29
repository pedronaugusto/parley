//! The Apps extension (`io.modelcontextprotocol/ui`, revision 2026-01-26):
//! views, HTML a server gives for a host to show beside a tool's results.
//! Here is what of it crosses MCP: the view as a resource, what it asks its
//! host for, the tool's link to it, and the policies a host builds from
//! what was asked. The bridge between a host and the frame it shows a view
//! in runs in a browser, over `postMessage`, and is the host's.
//!
//! A view is another party's code. It is shown in a sandboxed frame of an
//! origin of its own, under the policy `writeContentPolicy` writes, which
//! allows nothing the view did not declare.
const std = @import("std");
const strand = @import("strand");
const types = @import("types.zig");
const registry = @import("registry.zig");
const Call = @import("Call.zig");
const Server = @import("Server.zig");
const Client = @import("Client.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Limits = strand.core.Limits;
const Raw = strand.json.Raw;

/// The extension's identifier, as each side declares it.
pub const extension = "io.modelcontextprotocol/ui";
/// The revision of its specification this is.
pub const revision = "2026-01-26";
/// The type of a view: HTML, and all this revision has.
pub const mime_type = "text/html;profile=mcp-app";
/// What every view's URI begins with.
pub const scheme = "ui://";

/// What a client that shows views declares (`Client.Options.extensions`).
pub const client_extension: types.Extension = .{
    .name = extension,
    .settings = .{ .bytes = "{\"mimeTypes\":[\"" ++ mime_type ++ "\"]}" },
};

/// Whether the client that asked shows views: a tool of one that does not
/// still answers with content that stands by itself.
pub fn isShownTo(call: *const Call) Allocator.Error!bool {
    const declared = call.context.client.extension(extension, call.limits) orelse return false;
    const Settings = struct { mimeTypes: []const []const u8 = &.{} };
    const settings = strand.json.parseLeaky(Settings, call.arena, declared.bytes, types.readOptions(call.limits)) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        // What does not read declares nothing.
        else => false,
    };
    for (settings.mimeTypes) |given| if (std.mem.eql(u8, given, mime_type)) return true;
    return false;
}

/// The origins a view reaches: `https://api.example.com`,
/// `wss://*.example.com:8443`. One not named is not reached.
pub const Origins = struct {
    /// What it fetches from and opens sockets to.
    connect: []const []const u8 = &.{},
    /// Where its scripts, styles, images, fonts and media are.
    resource: []const []const u8 = &.{},
    /// What it frames.
    frame: []const []const u8 = &.{},
    /// What its document's base may be.
    base: []const []const u8 = &.{},
};

/// What a view asks its browser for. A host may give less: a view looks
/// whether it has it.
pub const Permissions = struct {
    camera: bool = false,
    microphone: bool = false,
    geolocation: bool = false,
    clipboard_write: bool = false,
};

/// What a view asks its host for.
pub const Wants = struct {
    origins: Origins = .{},
    permissions: Permissions = .{},
    /// The origin to show it at, as the host's own documents write one.
    domain: ?[]const u8 = null,
    /// A border and a background, or none; null leaves it to the host.
    border: ?bool = null,
};

/// `_meta.ui` of a view's contents, as written.
const WrittenWants = struct {
    csp: ?struct {
        connectDomains: ?[]const []const u8 = null,
        resourceDomains: ?[]const []const u8 = null,
        frameDomains: ?[]const []const u8 = null,
        baseUriDomains: ?[]const []const u8 = null,
    } = null,
    permissions: ?struct {
        camera: ?Raw = null,
        microphone: ?Raw = null,
        geolocation: ?Raw = null,
        clipboardWrite: ?Raw = null,
    } = null,
    domain: ?[]const u8 = null,
    prefersBorder: ?bool = null,

    fn of(wants: Wants) WrittenWants {
        const o = wants.origins;
        const p = wants.permissions;
        return .{
            .csp = if (o.connect.len + o.resource.len + o.frame.len + o.base.len == 0) null else .{
                .connectDomains = some(o.connect),
                .resourceDomains = some(o.resource),
                .frameDomains = some(o.frame),
                .baseUriDomains = some(o.base),
            },
            .permissions = if (!p.camera and !p.microphone and !p.geolocation and !p.clipboard_write) null else .{
                .camera = asked(p.camera),
                .microphone = asked(p.microphone),
                .geolocation = asked(p.geolocation),
                .clipboardWrite = asked(p.clipboard_write),
            },
            .domain = wants.domain,
            .prefersBorder = wants.border,
        };
    }

    fn some(origins: []const []const u8) ?[]const []const u8 {
        return if (origins.len == 0) null else origins;
    }

    fn asked(wanted: bool) ?Raw {
        return if (wanted) .{ .bytes = "{}" } else null;
    }

    fn read(written: WrittenWants) Wants {
        var wants: Wants = .{ .domain = written.domain, .border = written.prefersBorder };
        if (written.csp) |csp| wants.origins = .{
            .connect = csp.connectDomains orelse &.{},
            .resource = csp.resourceDomains orelse &.{},
            .frame = csp.frameDomains orelse &.{},
            .base = csp.baseUriDomains orelse &.{},
        };
        if (written.permissions) |p| wants.permissions = .{
            .camera = p.camera != null,
            .microphone = p.microphone != null,
            .geolocation = p.geolocation != null,
            .clipboard_write = p.clipboardWrite != null,
        };
        return wants;
    }
};

/// Whether `text` names an origin a policy may: `http`, `https`, `ws` or
/// `wss`, a host by its name or IPv4 address, `*.` before it for those under
/// it, and a port. Anything else could say more in a policy than it seems
/// to; an IPv6 address is none, as a policy's grammar has no place for one.
pub fn isOrigin(text: []const u8) bool {
    const rest = for ([_][]const u8{ "https://", "http://", "wss://", "ws://" }) |begins| {
        if (std.ascii.startsWithIgnoreCase(text, begins)) break text[begins.len..];
    } else return false;
    const colon = std.mem.findScalar(u8, rest, ':');
    if (colon) |at| {
        const port = rest[at + 1 ..];
        if (port.len == 0 or port.len > 5) return false;
        for (port) |c| if (!std.ascii.isDigit(c)) return false;
    }
    const named = rest[0 .. colon orelse rest.len];
    var labels = std.mem.splitScalar(u8, if (std.mem.startsWith(u8, named, "*.")) named[2..] else named, '.');
    while (labels.next()) |label| {
        if (label.len == 0) return false;
        for (label) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return false;
    }
    return true;
}

/// Whether `uri` is one a view has: `ui://`, then what names it, with no
/// space or control character.
fn isView(uri: []const u8) bool {
    if (uri.len == scheme.len or !std.mem.startsWith(u8, uri, scheme)) return false;
    for (uri) |c| if (c <= ' ' or c == std.ascii.control_code.del) return false;
    return true;
}

/// `InvalidView`: a view's URI is not `ui://` and a name, its type is
/// another, its HTML is not text, or an origin it declares is none
/// (`isOrigin`).
pub const ViewError = error{InvalidView};

/// A view a server gives.
pub const View = struct {
    /// `ui://weather/forecast`.
    uri: []const u8,
    name: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// The whole document.
    html: []const u8,
    wants: Wants = .{},
    /// Whether `resources/list` names it: hosts find it by its tool's link.
    listed: bool = false,
};

/// Adds `view` as a resource of `server`'s. Its HTML, and what `wants`
/// points to, outlive it: until a `Server.removeResource` of its URI from
/// outside any call, or the server's end.
pub fn addView(server: *Server, io: Io, view: View) (Server.AddError || ViewError)!void {
    if (!isView(view.uri) or !std.unicode.utf8ValidateSlice(view.html)) return error.InvalidView;
    const o = view.wants.origins;
    for ([_][]const []const u8{ o.connect, o.resource, o.frame, o.base }) |origins| {
        for (origins) |origin| if (!isOrigin(origin)) return error.InvalidView;
    }
    const served: Served = .{ .html = view.html, .wants = view.wants };
    return server.addResourceFor(io, .{
        .uri = view.uri,
        .name = view.name,
        .title = view.title,
        .description = view.description,
        .mime_type = mime_type,
        .listed = view.listed,
    }, served, Served.read);
}

const Served = struct {
    html: []const u8,
    wants: Wants,

    fn read(served: Served, call: *Call, uri: []const u8) Call.Error!registry.ReadResult {
        const contents = try call.arena.alloc(types.ResourceContents, 1);
        const meta = metaOf(call.arena, WrittenWants.of(served.wants), call.limits) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidView => error.HandlerFailed,
        };
        contents[0] = .{ .uri = uri, .mime_type = mime_type, .text = served.html, .meta = .{ .bytes = meta } };
        return .{ .contents = contents };
    }
};

/// A `_meta` object whose `ui` is `ui`, on `arena`.
fn metaOf(arena: Allocator, ui: anytype, limits: Limits) (Allocator.Error || ViewError)![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    strand.json.write(&out.writer, .{ .ui = ui }, types.valueOptions(arena, limits)) catch |err| return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        else => error.InvalidView,
    };
    return out.written();
}

/// What `ui` of the object `meta` is, or null where there is none.
fn uiOf(comptime T: type, arena: Allocator, meta: ?Raw, limits: Limits) (Allocator.Error || ViewError)!?T {
    const object = meta orelse return null;
    const object_read = strand.json.parseLeaky(struct { ui: ?T = null }, arena, object.bytes, types.readOptions(limits)) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidView,
    };
    return object_read.ui;
}

/// How a tool and a view go together, and who may call the tool.
pub const Link = struct {
    /// The URI of the view its results are shown in.
    view: ?[]const u8 = null,
    /// Whether the model is told of the tool and may call it.
    model: bool = true,
    /// Whether a view of the same server's may call it.
    app: bool = true,
};

const WrittenLink = struct {
    resourceUri: ?[]const u8 = null,
    /// Null: both.
    visibility: ?[]const []const u8 = null,
};

/// The `_meta` that gives a tool `link` (`ToolSpec.meta`), on `arena`.
pub fn toolMeta(arena: Allocator, link: Link) (Allocator.Error || ViewError)![]const u8 {
    if (link.view) |uri| if (!isView(uri)) return error.InvalidView;
    const both = [_][]const u8{ "model", "app" };
    const visibility: ?[]const []const u8 = if (link.model and link.app) null else both[@intFromBool(!link.model) .. @as(usize, 1) + @intFromBool(link.app)];
    return metaOf(arena, WrittenLink{ .resourceUri = link.view, .visibility = visibility }, .{});
}

/// The link of a tool a server listed. A host tells its model of no tool
/// whose link leaves the model out, and refuses a view's call of one that
/// leaves views out. A link that does not read is `InvalidView`: whom such
/// a tool is for is not known.
pub fn linkOf(arena: Allocator, tool: *const types.Tool, limits: Limits) (Allocator.Error || ViewError)!Link {
    const written = try uiOf(WrittenLink, arena, tool.meta, limits) orelse return .{};
    if (written.resourceUri) |uri| if (!isView(uri)) return error.InvalidView;
    var link: Link = .{ .view = written.resourceUri };
    if (written.visibility) |to| {
        link.model = holds(to, "model");
        link.app = holds(to, "app");
    }
    return link;
}

fn holds(names: []const []const u8, name: []const u8) bool {
    for (names) |given| if (std.mem.eql(u8, given, name)) return true;
    return false;
}

/// A view as a host read it.
pub const Page = struct {
    html: []const u8,
    /// What it asks for. An origin that is none is still here, and in no
    /// policy written.
    wants: Wants,
};

pub const ReadError = Client.CallError || ViewError;

/// Reads the view `uri`, on `arena`: refused unless it is one, of the type
/// `mime_type`. `Client.Options.cache` keeps it as it does any read.
pub fn read(client: *Client, io: Io, arena: Allocator, uri: []const u8, options: Client.CallOptions) ReadError!Page {
    if (!isView(uri)) return error.InvalidView;
    const contents = for (try client.readResource(io, arena, uri, options)) |given| {
        if (std.mem.eql(u8, given.uri, uri)) break given;
    } else return error.InvalidView;
    if (!std.mem.eql(u8, contents.mime_type orelse "", mime_type)) return error.InvalidView;
    const html = contents.bytes(arena) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidContents => error.InvalidView,
    };
    if (!std.unicode.utf8ValidateSlice(html)) return error.InvalidView;
    const written = try uiOf(WrittenWants, arena, contents.meta, client.jsonLimits()) orelse WrittenWants{};
    return .{ .html = html, .wants = written.read() };
}

/// Writes the `Content-Security-Policy` a view of `origins` is shown under:
/// what it declared and no more, and the specification's closed default
/// where it declared nothing. What is no origin (`isOrigin`) is left out,
/// so a view's text cannot add to the policy.
pub fn writeContentPolicy(w: *Io.Writer, origins: Origins) Io.Writer.Error!void {
    try w.writeAll("default-src 'none'");
    try directive(w, "script-src 'self' 'unsafe-inline'", origins.resource);
    try directive(w, "style-src 'self' 'unsafe-inline'", origins.resource);
    try directive(w, "img-src 'self' data:", origins.resource);
    try directive(w, "media-src 'self' data:", origins.resource);
    if (anyOrigin(origins.resource)) try directive(w, "font-src 'self'", origins.resource);
    try directive(w, if (anyOrigin(origins.connect)) "connect-src 'self'" else "connect-src 'none'", origins.connect);
    try directive(w, if (anyOrigin(origins.frame)) "frame-src" else "frame-src 'none'", origins.frame);
    try directive(w, "object-src 'none'", &.{});
    try directive(w, if (anyOrigin(origins.base)) "base-uri" else "base-uri 'self'", origins.base);
}

fn directive(w: *Io.Writer, begins: []const u8, origins: []const []const u8) Io.Writer.Error!void {
    try w.print("; {s}", .{begins});
    for (origins) |origin| if (isOrigin(origin)) try w.print(" {s}", .{origin});
}

fn anyOrigin(origins: []const []const u8) bool {
    for (origins) |origin| if (isOrigin(origin)) return true;
    return false;
}

/// Writes the `allow` attribute of the frame a view is shown in: those of
/// `permissions` the host grants.
pub fn writeAllow(w: *Io.Writer, permissions: Permissions) Io.Writer.Error!void {
    var first = true;
    inline for (.{ "camera", "microphone", "geolocation", "clipboard_write" }, .{ "camera", "microphone", "geolocation", "clipboard-write" }) |field, feature| {
        if (@field(permissions, field)) {
            try w.writeAll(if (first) feature else "; " ++ feature);
            first = false;
        }
    }
}
