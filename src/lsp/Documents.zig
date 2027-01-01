//! The documents a client has open, for a server that keeps no store of its
//! own: each one's text as the client's changes leave it. How many are open is
//! the client's to say, which started the server: nothing here bounds it. How
//! long one may be, `longest` says.
//!
//! One task uses it, or a lock is held.
const Documents = @This();

const std = @import("std");
const aegis = @import("aegis");
const types = @import("types.zig");
const text_positions = @import("text.zig");

const Allocator = std.mem.Allocator;

gpa: Allocator,
/// What a change's positions count in.
encoding: text_positions.Encoding,
/// The longest text kept. No message that is read is longer than
/// `Peer.Options.message`, but every change may add as much again. The default
/// is twice the longest message of `lsp.peer_options`: a text that could be
/// opened may grow as much again. Of a longer one the text is not known
/// (`Document.text`).
longest: aegis.units.Bytes(u32) = .literal("32MiB"),
/// Private: by its URI, which the document has.
open_ones: std.StringHashMapUnmanaged(*Document) = .empty,

pub const Document = struct {
    uri: []const u8,
    /// What language it is in, by the client's word for it.
    language: []const u8,
    /// The client's number for what the text is now. A change is taken
    /// whatever number it has, also one it had before: some clients do not
    /// count, and the order the changes come in is theirs.
    version: i32,
    /// Null where it is not known (`lose`), or is longer than
    /// `Documents.longest`, until a change gives it whole.
    text: ?[]const u8,
    /// Where each position is in `text`, by lookup; null where that is.
    lines: ?text_positions.Lines,

    /// Whether `text` may not be the client's letter for letter, which is only
    /// where half of a surrogate pair came or was left
    /// (`text.Lines.may_differ`): what is counted in it is right all the same,
    /// until a change gives it whole. True where it is not known.
    pub fn mayDiffer(document: *const Document) bool {
        return if (document.lines) |lines| lines.may_differ else true;
    }
};

pub fn init(gpa: Allocator, encoding: text_positions.Encoding) Documents {
    return .{ .gpa = gpa, .encoding = encoding };
}

pub fn deinit(d: *Documents) void {
    var all = d.open_ones.valueIterator();
    while (all.next()) |document| d.destroy(document.*);
    d.open_ones.deinit(d.gpa);
    d.* = undefined;
}

fn destroy(d: *Documents, document: *Document) void {
    d.gpa.free(document.uri);
    d.gpa.free(document.language);
    d.forget(document);
    d.gpa.destroy(document);
}

/// The document `uri`, valid until it is changed or closed; null where it is
/// not open.
pub fn get(d: *const Documents, uri: []const u8) ?*const Document {
    return d.open_ones.get(uri);
}

/// `textDocument/didOpen`. One open already is as this says from here on.
pub fn open(d: *Documents, params: types.DidOpenTextDocumentParams) Allocator.Error!*const Document {
    const item = params.text_document;
    const document = try d.gpa.create(Document);
    errdefer d.gpa.destroy(document);
    const uri = try d.gpa.dupe(u8, item.uri);
    errdefer d.gpa.free(uri);
    const language = try d.gpa.dupe(u8, item.language_id.text());
    errdefer d.gpa.free(language);
    const held: ?[]const u8 = if (d.isTooLong(item.text)) null else try d.gpa.dupe(u8, item.text);
    errdefer if (held) |text| d.gpa.free(text);
    var lines: ?text_positions.Lines = if (held) |text| try .init(d.gpa, text, d.encoding) else null;
    errdefer if (lines) |*known| known.deinit(d.gpa);
    try d.open_ones.ensureUnusedCapacity(d.gpa, 1);
    _ = d.close(uri);
    document.* = .{ .uri = uri, .language = language, .version = item.version, .text = held, .lines = lines };
    d.open_ones.putAssumeCapacityNoClobber(uri, document);
    return document;
}

/// `textDocument/didChange`. Null: it is not open, and nothing is changed.
/// After `OutOfMemory` its text is not known.
pub fn change(d: *Documents, params: types.DidChangeTextDocumentParams) Allocator.Error!?*const Document {
    const document = d.open_ones.get(params.text_document.uri) orelse return null;
    document.version = params.text_document.version;
    const before = if (document.lines) |*lines| lines else null;
    const after = text_positions.changedLines(d.gpa, before, params.content_changes, d.encoding) catch |err| {
        d.forget(document);
        return err;
    };
    d.forget(document);
    document.lines = after;
    document.text = if (after) |lines| lines.text else null;
    if (after) |lines| if (d.isTooLong(lines.text)) d.forget(document);
    return document;
}

fn isTooLong(d: *const Documents, text: []const u8) bool {
    const size: aegis.units.Bytes(usize) = .fromRaw(text.len);
    return size.compare(.fromRaw(d.longest.raw())) == .gt;
}

/// The document's text is not known any more: a change to it came that could
/// not be read. `version` is the change's, where it says one. False: it is not
/// open. Where nothing says which document it was of, `loseAll`; `lsp.loseNamed`
/// calls the one or the other.
pub fn lose(d: *Documents, uri: []const u8, version: ?i32) bool {
    const document = d.open_ones.get(uri) orelse return false;
    if (version) |given| document.version = given;
    d.forget(document);
    return true;
}

/// No document's text is known any more: a message came that could not be read,
/// and it may have been a change to any of them.
pub fn loseAll(d: *Documents) void {
    var all = d.open_ones.valueIterator();
    while (all.next()) |document| d.forget(document.*);
}

fn forget(d: *Documents, document: *Document) void {
    if (document.lines) |*lines| lines.deinit(d.gpa);
    if (document.text) |held| d.gpa.free(held);
    document.lines = null;
    document.text = null;
}

/// `textDocument/didClose`: what the file has on disk is its text again. False:
/// it was not open.
pub fn close(d: *Documents, uri: []const u8) bool {
    const taken = d.open_ones.fetchRemove(uri) orelse return false;
    d.destroy(taken.value);
    return true;
}
