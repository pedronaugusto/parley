//! A scripted agent for the client's tests: it reads what the client writes,
//! line by line, and says what its script says, in the simulation.
const std = @import("std");
const strand = @import("strand");
const shakedown = @import("shakedown");
const Peer = @import("../Peer.zig");
const Pipe = @import("../Pipe.zig");
const Client = @import("Client.zig");
const Session = @import("Session.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;
const jsonrpc = strand.jsonrpc;

/// Runs `body` in the simulation, over as many orders as there are seeds.
pub fn simulated(comptime body: anytype) !void {
    for (0..64) |seed| {
        const sim = try shakedown.Sim.init(testing.allocator, .{ .watchdog = null, .seed = seed });
        defer sim.deinit();
        errdefer std.debug.print("seed {d}\n", .{seed});
        const outcome = sim.run(body, .{sim.io()});
        if (outcome == .failed) return outcome.failed;
        try testing.expect(outcome == .finished);
    }
}

pub const Setup = struct {
    client: Client.Options = .{ .info = .{ .name = "desk", .version = "1" } },
    /// The bytes on their way to the agent, and from it, that nobody has read.
    to: usize = 64 * 1024,
    from: usize = 64 * 1024,
};

/// Who sits before the client.
pub const Person = struct {
    io: Io,
    client: *Client,
    arena: Allocator,

    /// A session in `/work`, of which nothing else is asked.
    pub fn open(p: Person) !*Session {
        return p.client.open(p.io, .{ .cwd = "/work" }, .{});
    }
};

/// Plays `script` as the agent, against `person` with a client on it. Whatever
/// either fails with fails this.
pub fn play(io: Io, setup: Setup, comptime script: fn (*Agent) anyerror!void, comptime person: fn (Person) anyerror!void) !void {
    const gpa = testing.allocator;
    var arenas: [2]std.heap.ArenaAllocator = .{ .init(gpa), .init(gpa) };
    defer for (&arenas) |*arena| arena.deinit();
    const to = try gpa.alloc(u8, setup.to);
    defer gpa.free(to);
    const from = try gpa.alloc(u8, setup.from);
    defer gpa.free(from);
    var buffers: [2][16 * 1024]u8 = undefined;
    var agent: Agent = .{
        .io = io,
        .arena = arenas[0].allocator(),
        .in = .init(io, to, &buffers[0], &.{}),
        .out = .init(io, from, &buffers[1], &.{}),
    };
    const Part = struct {
        fn played(a: *Agent) ?anyerror {
            script(a) catch |err| return err;
            return null;
        }
    };
    var playing = try io.concurrent(Part.played, .{&agent});
    defer _ = playing.cancel(io);
    {
        var client: Client = .init(gpa, agent.out.readEnd(), agent.in.writeEnd(), setup.client);
        defer client.deinit(io);
        try person(.{ .io = io, .client = &client, .arena = arenas[1].allocator() });
    }
    agent.in.close();
    if (playing.await(io)) |err| return err;
}

pub const Agent = struct {
    io: Io,
    arena: Allocator,
    in: Pipe,
    out: Pipe,

    pub const Got = struct {
        /// Null for a notification.
        id: ?jsonrpc.Id,
        params: []const u8,

        /// `text` is somewhere in the params.
        pub fn has(got: Got, text: []const u8) !void {
            if (std.mem.find(u8, got.params, text) != null) return;
            std.debug.print("{s} is not in {s}\n", .{ text, got.params });
            return error.TestExpectedEqual;
        }
    };

    fn read(a: *Agent) !jsonrpc.Message {
        const line = try a.in.reader.takeDelimiter('\n') orelse return error.EndOfStream;
        return jsonrpc.decode(a.arena, try a.arena.dupe(u8, line), .{ .limits = Peer.limitsFor(.literal("16MiB")) });
    }

    /// The next thing the client says is `method`.
    pub fn expect(a: *Agent, method: []const u8) !Got {
        const got: struct { []const u8, Got } = switch (try a.read()) {
            .request => |r| .{ r.method, .{ .id = r.id, .params = r.params orelse "" } },
            .notification => |n| .{ n.method, .{ .id = null, .params = n.params orelse "" } },
            .result, .failure => return error.TestUnexpectedResult,
        };
        try testing.expectEqualStrings(method, got[0]);
        return got[1];
    }

    /// The next thing the client says is the answer to the agent's request
    /// `id`: its result as JSON, or the failure's code.
    pub fn expectAnswer(a: *Agent, id: []const u8, wanted: []const u8) !void {
        switch (try a.read()) {
            .result => |r| {
                try testing.expectEqualStrings(id, r.id.string);
                try testing.expectEqualStrings(wanted, r.result);
            },
            .failure => |f| {
                try testing.expectEqualStrings(id, f.id.?.string);
                try testing.expectEqualStrings(wanted, try a.print("{d}", .{@backingInt(f.code)}));
            },
            .request, .notification => return error.TestUnexpectedResult,
        }
    }

    pub fn print(a: *Agent, comptime format: []const u8, args: anytype) ![]const u8 {
        var out: Io.Writer.Allocating = .init(a.arena);
        try out.writer.print(format, args);
        return out.written();
    }

    /// A line, whatever it is.
    pub fn say(a: *Agent, line: []const u8) !void {
        try a.out.write(line);
        try a.out.write("\n");
    }

    pub fn answer(a: *Agent, got: Got, result: []const u8) !void {
        try a.say(try a.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{s}}}", .{ got.id.?.integer, result }));
    }

    pub fn refuse(a: *Agent, got: Got, code: i32, message: []const u8) !void {
        try a.say(try a.print("{{\"jsonrpc\":\"2.0\",\"id\":{d},\"error\":{{\"code\":{d},\"message\":\"{s}\"}}}}", .{ got.id.?.integer, code, message }));
    }

    pub fn tell(a: *Agent, method: []const u8, params: []const u8) !void {
        try a.say(try a.print("{{\"jsonrpc\":\"2.0\",\"method\":\"{s}\",\"params\":{s}}}", .{ method, params }));
    }

    pub fn ask(a: *Agent, id: []const u8, method: []const u8, params: []const u8) !void {
        try a.say(try a.print("{{\"jsonrpc\":\"2.0\",\"id\":\"{s}\",\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, params }));
    }

    pub fn update(a: *Agent, session: []const u8, said: []const u8) !void {
        try a.tell("session/update", try a.print("{{\"sessionId\":\"{s}\",\"update\":{s}}}", .{ session, said }));
    }

    /// A piece of the agent's message.
    pub fn speak(a: *Agent, session: []const u8, text: []const u8) !void {
        try a.update(session, try a.print("{{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{{\"type\":\"text\",\"text\":\"{s}\"}}}}", .{text}));
    }

    /// Asks to run something, which may be allowed (`yes`) or not (`no`).
    pub fn askLeave(a: *Agent, id: []const u8, session: []const u8) !void {
        try a.ask(id, "session/request_permission", try a.print(
            \\{{"sessionId":"{s}","toolCall":{{"toolCallId":"t1","title":"Run make"}},"options":[{{"optionId":"yes","name":"Yes","kind":"allow_once"}},{{"optionId":"no","name":"No","kind":"reject_once"}}]}}
        , .{session}));
    }

    /// Says hello, as an agent that offers `can`, an object.
    pub fn greet(a: *Agent, can: []const u8) !void {
        const hello = try a.expect("initialize");
        try hello.has("\"protocolVersion\":1");
        try hello.has("\"name\":\"desk\"");
        try a.answer(hello, try a.print("{{\"protocolVersion\":1,\"agentCapabilities\":{s},\"agentInfo\":{{\"name\":\"scripted\",\"version\":\"2\"}}}}", .{can}));
    }

    /// Opens the session `id`, asked to.
    pub fn openAs(a: *Agent, id: []const u8) !void {
        try a.answer(try a.expect("session/new"), try a.print("{{\"sessionId\":\"{s}\"}}", .{id}));
    }

    /// Ends the turn `prompt` began.
    pub fn stop(a: *Agent, prompt: Got, reason: []const u8) !void {
        try a.answer(prompt, try a.print("{{\"stopReason\":\"{s}\"}}", .{reason}));
    }

    /// Nothing more is said, as when the process is gone.
    pub fn die(a: *Agent) void {
        a.out.close();
    }

    /// Reads what the client still says, until it is gone.
    pub fn listen(a: *Agent) !void {
        while (true) _ = a.read() catch |err| switch (err) {
            error.EndOfStream => return,
            else => |e| return e,
        };
    }
};
