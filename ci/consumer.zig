//! A consumer imports `parley` alone and serves a tool over stdio, with only
//! that module's runtime dependencies.
const std = @import("std");
const parley = @import("parley");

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
    var server: parley.Server = try .init(init.gpa, init.io, .{ .info = .{ .name = "consumer", .version = "1" }, .validator = null });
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
}
