//! `requestState`: what a handler keeps across the rounds of a multi
//! round-trip request, carried by the client and given back on its retry.
//! The client is not trusted with it (2026-07-28 MRTR, server requirements
//! 4 and 5): it is sealed with XChaCha20-Poly1305 under the server's key,
//! bound to who asked (the transport's principal), what was asked (the
//! method, the tool, prompt or resource it names, and its arguments) and an
//! expiry, so it can be neither read, changed, replayed on another request
//! nor kept past its time.
//!
//! Sealed: base64url of `version (1) | nonce (24) | ciphertext | tag (16)`,
//! the ciphertext holding `expiry ms (8, big-endian) | payload`.
const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("types.zig");

const Aead = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
const base64 = std.base64.url_safe_no_pad;
const Allocator = std.mem.Allocator;
const Io = std.Io;

const version: u8 = 2;
const overhead = 1 + Aead.nonce_length + 8 + Aead.tag_length;

/// The server's sealing key and how long a seal holds.
pub const Sealer = struct {
    key: aegis.Secret([Aead.key_length]u8),
    /// Private: clamped, so that added to the clock it does not overflow.
    ttl: Io.Duration,

    /// A sealer with a key drawn now: state sealed by one process opens only
    /// in it. A cluster that retries on another member gives every member
    /// one key, with `withKey`.
    pub fn init(io: Io, ttl: Io.Duration) Io.RandomSecureError!Sealer {
        var sealer: Sealer = .{ .key = .init(@splat(0)), .ttl = aegis.units.clampSpan(ttl) };
        errdefer sealer.deinit();
        try io.randomSecure(sealer.key.exposeMut());
        return sealer;
    }

    pub fn withKey(key: [Aead.key_length]u8, ttl: Io.Duration) Sealer {
        return .{ .key = .init(key), .ttl = aegis.units.clampSpan(ttl) };
    }

    pub fn deinit(s: *Sealer) void {
        s.key.deinit();
    }

    /// `payload` sealed for the request `binding` names, on `arena`.
    pub fn seal(s: *const Sealer, io: Io, arena: Allocator, binding: Binding, payload: []const u8) SealError![]const u8 {
        const expiry = Expiry.fromTimestampClamped(Io.Timestamp.now(io, .real).addDuration(s.ttl), .down);
        const raw = try arena.alloc(u8, overhead + payload.len);
        raw[0] = version;
        const nonce = raw[1..][0..Aead.nonce_length];
        try io.randomSecure(nonce);
        var plain_owner: aegis.SecretBytes = try .init(arena, 8 + payload.len);
        defer plain_owner.deinit(arena);
        plain_owner.resizeWithinCapacity(8 + payload.len) catch aegis.assert.never("a secret allocated to this length holds it");
        const plain = plain_owner.exposeMut();
        std.mem.writeInt(i64, plain[0..8], expiry.raw(), .big);
        @memcpy(plain[8..], payload);
        const sealed = raw[1 + Aead.nonce_length ..][0..plain.len];
        const tag = raw[raw.len - Aead.tag_length ..][0..Aead.tag_length];
        var ad: AssociatedData = .{};
        Aead.encrypt(sealed, tag, plain, ad.of(binding), nonce.*, s.key.expose().*);
        const text = try arena.alloc(u8, base64.Encoder.calcSize(raw.len));
        return base64.Encoder.encode(text, raw);
    }

    /// The payload `sealed` holds, when it was sealed by this key for this
    /// request and has not expired.
    pub fn open(s: *const Sealer, io: Io, arena: Allocator, binding: Binding, sealed: []const u8) OpenError![]const u8 {
        const plain = try s.decrypted(arena, binding, sealed);
        const expiry: Expiry = .fromRaw(std.mem.readInt(i64, plain[0..8], .big));
        const now = Expiry.fromTimestampClamped(Io.Timestamp.now(io, .real), .down);
        if (now.compare(expiry) != .lt) return error.Expired;
        return plain[8..];
    }

    /// `open` for state this process kept itself and gave to nobody: it
    /// does not expire.
    pub fn openKept(s: *const Sealer, arena: Allocator, binding: Binding, sealed: []const u8) OpenKeptError![]const u8 {
        return (try s.decrypted(arena, binding, sealed))[8..];
    }

    /// What `sealed` holds: eight bytes of expiry, then the payload.
    fn decrypted(s: *const Sealer, arena: Allocator, binding: Binding, sealed: []const u8) OpenKeptError![]const u8 {
        const len = base64.Decoder.calcSizeForSlice(sealed) catch return error.Tampered;
        if (len < overhead) return error.Tampered;
        const raw = try arena.alloc(u8, len);
        base64.Decoder.decode(raw, sealed) catch return error.Tampered;
        if (raw[0] != version) return error.Tampered;
        const nonce = raw[1..][0..Aead.nonce_length];
        const cipher = raw[1 + Aead.nonce_length .. raw.len - Aead.tag_length];
        const tag = raw[raw.len - Aead.tag_length ..][0..Aead.tag_length];
        const plain = try arena.alloc(u8, cipher.len);
        var ad: AssociatedData = .{};
        Aead.decrypt(plain, cipher, tag.*, ad.of(binding), nonce.*, s.key.expose().*) catch return error.Tampered;
        return plain;
    }
};

pub const SealError = Allocator.Error || Io.RandomSecureError;

/// When sealed state stops opening: milliseconds on the real clock, as the
/// sealed bytes carry it.
const Expiry = aegis.units.Instant(.real, .millisecond, i64);

/// `Tampered`: not sealed by this key for this request (changed, forged, or
/// from another request or principal). `Expired`: sealed, but too long ago.
pub const OpenError = OpenKeptError || error{Expired};

/// `OpenError`, for state that does not expire.
pub const OpenKeptError = error{ Tampered, OutOfMemory };

/// What a seal is bound to.
pub const Binding = struct {
    /// Who asked, as the transport authenticated them; null when it did not.
    principal: ?[]const u8,
    /// The request's method.
    method: []const u8,
    /// The tool or prompt name, or the resource URI.
    subject: []const u8,
    /// The request's arguments, as `digest` reads them; null when it has
    /// none.
    arguments: ?Digest = null,
};

const Sha256 = std.crypto.hash.sha2.Sha256;

/// What a request's arguments are, in the space of a hash.
pub const Digest = [Sha256.digest_length]u8;

/// The digest of `arguments`, a JSON value read within `limits`: the same
/// however it is spelled, its members' order, its escapes and its whitespace
/// apart, since a client that retries may write it anew. A number is its
/// text.
pub fn digest(arena: Allocator, arguments: []const u8, limits: strand.core.Limits) Allocator.Error!Digest {
    var h: Sha256 = .init(.{});
    if (strand.json.parseLeaky(strand.json.Value, arena, arguments, types.readOptions(limits))) |value| {
        try addValue(arena, &h, value);
    } else |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // What does not read is its text.
        else => addPart(&h, '?', arguments),
    }
    return h.finalResult();
}

/// A member of a JSON object, by its key.
const Member = std.meta.Elem(@FieldType(strand.json.Value, "object"));

fn addValue(arena: Allocator, h: *Sha256, value: strand.json.Value) Allocator.Error!void {
    switch (value) {
        .null_value => addPart(h, 'n', ""),
        .boolean => |b| addPart(h, 'b', if (b) "1" else "0"),
        .number => |text| addPart(h, '0', text),
        .string => |text| addPart(h, '"', text),
        .array => |items| {
            addLen(h, '[', items.len);
            for (items) |item| try addValue(arena, h, item);
        },
        .object => |members| {
            const sorted = try arena.dupe(Member, members);
            std.mem.sort(Member, sorted, {}, struct {
                fn less(_: void, a: Member, b: Member) bool {
                    return std.mem.lessThan(u8, a.key, b.key);
                }
            }.less);
            addLen(h, '{', sorted.len);
            for (sorted) |member| {
                addPart(h, '"', member.key);
                try addValue(arena, h, member.value);
            }
        },
    }
}

/// `part` after its kind and its length, so no two sequences of parts are
/// the same bytes.
fn addPart(h: *Sha256, kind: u8, part: []const u8) void {
    addLen(h, kind, part.len);
    h.update(part);
}

fn addLen(h: *Sha256, kind: u8, len: usize) void {
    var head: [9]u8 = undefined;
    head[0] = kind;
    std.mem.writeInt(u64, head[1..9], len, .big);
    h.update(&head);
}

/// The binding as one byte string, each part length-prefixed so no two
/// bindings spell the same bytes.
const AssociatedData = struct {
    hash: [32]u8 = undefined,

    fn of(ad: *AssociatedData, b: Binding) []const u8 {
        var h: Sha256 = .init(.{});
        const arguments: ?[]const u8 = if (b.arguments) |*hash| hash else null;
        for ([_]?[]const u8{ b.principal, b.method, b.subject, arguments }) |part| addPart(&h, if (part == null) 0 else 1, part orelse "");
        h.final(&ad.hash);
        return &ad.hash;
    }
};
