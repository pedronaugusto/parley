//! A consumer imports `parley` and each module its build.zig makes when asked,
//! with only parley's runtime dependencies: a tool served over stdio, its
//! arguments checked by `parley.validation`, and what `parley.http`,
//! `parley.oauth` and `parley.process` give a client and a server.
const std = @import("std");
const parley = @import("parley");
const http = @import("parley.http");
const oauth = @import("parley.oauth");
const process = @import("parley.process");
const validation = @import("parley.validation");

const Counter = struct {
    total: u32 = 0,

    const Total = struct { total: u32 };

    fn add(c: *Counter, _: *parley.Call, args: struct { by: u32 }) error{}!Total {
        c.total += args.by;
        return .{ .total = c.total };
    }
};

pub fn main(init: std.process.Init) !void {
    var counter: Counter = .{};
    var server: parley.Server = try .init(init.gpa, init.io, .{ .info = .{ .name = "consumer", .version = "1" }, .validator = &validation.json_schema });
    defer server.deinit(init.io);
    try server.addToolFor(init.io, .{ .name = "add" }, &counter, Counter.add);

    var in: std.Io.Reader = .fixed(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add","arguments":{"by":2},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}
        \\
    );
    var out: std.Io.Writer.Allocating = .init(init.gpa);
    defer out.deinit();
    try parley.stdio.serve(init.gpa, init.io, &server, .causeless(&in), .causeless(&out.writer), .{});
    std.debug.assert(counter.total == 2);

    const answer = try parley.wire.decode(init.arena.allocator(), std.mem.trimEnd(u8, out.written(), "\n"), .{ .limits = parley.wire.limitsFor(parley.wire.default_message) });
    std.debug.assert(answer == .result);

    // The same server over HTTP, and a client that authorizes itself to one.
    var endpoint: http.Endpoint = .init(init.gpa, &server, .{});
    defer endpoint.deinit();
    _ = endpoint.handler();
    var web: http.uplink.Client = .init(init.gpa, .{});
    defer web.deinit(init.io);
    const url = "https://mcp.example/mcp";
    var authorizer: oauth.Authorizer = .init(init.gpa, &web, url, .{
        .grant = .client_credentials,
        .registered = &.{.{ .issuer = null, .client_id = "consumer" }},
    });
    defer authorizer.deinit();
    var remote: http.Transport = .init(init.gpa, &web, url, .{ .authorization = authorizer.authorization() });
    defer remote.deinit();
    _ = remote.transport();

    // A server launched as a child process: compiled, and none launched.
    _ = &process.Child.spawn;
    _ = &process.Child.deinit;
    // So is an agent that speaks ACP.
    _ = &process.Agent.spawn;
    _ = &process.Agent.deinit;
}
