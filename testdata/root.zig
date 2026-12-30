//! parley's test data, each part with its licence beside it. It stays out of
//! src/ and of the package a project fetches (build.zig.zon's paths), and
//! reaches the tests as the development build's module `testdata`.

/// The file at `path` under testdata/, embedded: `file("acp/v1/schema.json")`.
pub fn file(comptime path: []const u8) @TypeOf(@embedFile(path)) {
    return @embedFile(path);
}
