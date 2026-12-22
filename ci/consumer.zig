//! A consumer imports the five modules and reaches every part with only
//! their runtime dependencies.
const std = @import("std");
const parley = @import("parley");
const wire_limits = parley.wire.limitsFor(parley.wire.default_message);
const http = @import("parley.http");
const process = @import("parley.process");
const oauth = @import("parley.oauth");
const validation = @import("parley.validation");

fn declined(_: *oauth.Authorizer.SignIn, _: std.Io, _: std.mem.Allocator, _: []const u8) oauth.Authorizer.SignInError![]const u8 {
    return error.Declined;
}

fn unavailable(_: *oauth.Authorizer.TokenSource, _: std.Io, _: std.mem.Allocator) oauth.Authorizer.SourceError![]const u8 {
    return error.Unavailable;
}

pub fn main(init: std.process.Init) !void {
    var buffer: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try parley.wire.writeResult(&w, .{ .id = .{ .integer = 1 }, .result = "{}" }, .{});
    const message = try parley.wire.decode(std.heap.page_allocator, w.buffered(), .{ .limits = wire_limits });
    std.debug.assert(message == .result);
    std.debug.assert(http.headers.plain("tools/call"));
    const options: process.Options = .{ .argv = &.{"server"}, .client = .{ .info = .{ .name = "c", .version = "1" }, .validator = &validation.json_schema } };
    std.debug.assert(options.descendants == .contain);
    var location: [128]u8 = undefined;
    var l: std.Io.Writer = .fixed(&location);
    try oauth.ResourceMetadata.location(&l, "https://mcp.example/mcp");
    std.debug.assert(std.mem.endsWith(u8, l.buffered(), "/.well-known/oauth-protected-resource/mcp"));

    // An authorizer for each grant, with what each needs.
    var web: http.uplink.Client = .init(init.gpa, .{});
    defer web.deinit(init.io);
    var sign_in: oauth.Authorizer.SignIn = .{ .openFn = declined };
    var source: oauth.Authorizer.TokenSource = .{ .getFn = unavailable };
    const grants = [_]oauth.Authorizer.Grant{
        .{ .authorization_code = .{ .sign_in = &sign_in, .client_name = "c" } },
        .client_credentials,
        .{ .enterprise = .{ .issuer = "https://idp.example", .client = .{ .issuer = null, .client_id = "c", .authentication = .{ .secret = "s" } }, .subject = &source } },
        .{ .jwt_bearer = &source },
    };
    for (grants) |grant| {
        var authorizer: oauth.Authorizer = .init(init.gpa, &web, "https://mcp.example/mcp", .{ .grant = grant });
        defer authorizer.deinit();
        std.debug.assert(authorizer.failure(init.io) == null);
    }
}
