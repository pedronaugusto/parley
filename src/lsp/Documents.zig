//! The documents a client has open, for a server that keeps no store of its
//! own: each one's text as the client's changes leave it.
//!
//! One task uses it, or a lock is held.
const Documents = @This();

const std = @import("std");
const types = @import("types.zig");
const text = @import("text.zig");

const Allocator = std.mem.Allocator;

gpa: Allocator,
/// What a change's positions count in.
encoding: text.Encoding,
/// Private: by its URI, which the document has.
open_ones: std.StringHashMapUnmanaged(*Document) = .empty,

pub const Document = struct {
    uri: []const u8,
    /// What language it is in, by the client's word for it.
    language: []const u8,
    version: i32,
    /// Null where it is not known (`lose`), until a change gives it whole.
    text: ?[]const u8,
};

pub fn init(gpa: Allocator, encoding: text.Encoding) Documents {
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
    if (document.text) |held| d.gpa.free(held);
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
    const held = try d.gpa.dupe(u8, item.text);
    errdefer d.gpa.free(held);
    try d.open_ones.ensureUnusedCapacity(d.gpa, 1);
    _ = d.close(uri);
    document.* = .{ .uri = uri, .language = language, .version = item.version, .text = held };
    d.open_ones.putAssumeCapacityNoClobber(uri, document);
    return document;
}

/// `textDocument/didChange`. Null: it is not open, and nothing is changed.
/// After `OutOfMemory` its text is not known.
pub fn change(d: *Documents, params: types.DidChangeTextDocumentParams) Allocator.Error!?*const Document {
    const document = d.open_ones.get(params.text_document.uri) orelse return null;
    document.version = params.text_document.version;
    const after = text.changed(d.gpa, document.text, params.content_changes, d.encoding) catch |err| {
        d.forget(document);
        return err;
    };
    d.forget(document);
    document.text = after;
    return document;
}

/// The document's text is not known any more: a change to it came that could
/// not be read. `version` is the change's, where it says one. False: it is not
/// open.
pub fn lose(d: *Documents, uri: []const u8, version: ?i32) bool {
    const document = d.open_ones.get(uri) orelse return false;
    if (version) |given| document.version = given;
    d.forget(document);
    return true;
}

fn forget(d: *Documents, document: *Document) void {
    if (document.text) |held| d.gpa.free(held);
    document.text = null;
}

/// `textDocument/didClose`: what the file has on disk is its text again. False:
/// it was not open.
pub fn close(d: *Documents, uri: []const u8) bool {
    const taken = d.open_ones.fetchRemove(uri) orelse return false;
    d.destroy(taken.value);
    return true;
}
