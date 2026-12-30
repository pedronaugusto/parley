//! parley.process: an MCP server or a coding agent launched as a child
//! process, a client on its standard streams (conduit).
//!
//! `Agent.spawn` starts an agent that speaks ACP with a `parley.acp.Client` on
//! it, and ends it as a server is ended.
//!
//! `Child.spawn` starts the program on pipes and a `parley.Client` on them,
//! one message a line; `Child.close` (or `deinit`) ends it as stdio's
//! shutdown says: its input closed, a grace to exit, then asked to stop,
//! then killed, and what it started ended with it. One that exits by itself
//! ends the conversation, a grace later at most, though something it started
//! still holds its output. Its standard error is the caller's to choose: this
//! process's own, the null device, a file, or the latest bytes kept for a
//! diagnosis.
const std = @import("std");
const aegis = @import("aegis");
const conduit = @import("conduit");
const parley = @import("parley");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.parley);

/// How a server process ended.
pub const Term = conduit.Term;
/// Whether a server ended as one that did its job does: exited, status 0.
pub const succeeded = conduit.succeeded;
/// The status a server exited with, or `null` if a signal ended it.
pub const exitCode = conduit.exitCode;
/// Whether what the server starts outlives it.
pub const Descendants = conduit.Child.Descendants;

/// Where the server's standard error goes. stdio leaves it to the client:
/// a server may write anything there, logs as a rule.
pub const Stderr = union(enum) {
    /// This process's own: what the server logs is seen where this
    /// program's own is.
    inherit,
    /// The null device.
    ignore,
    /// A file the caller opened and keeps open until `spawn` returns, and closes.
    file: aegis.own.Unowned(Io.File),
    /// Read on a task of the child's own; the latest bytes up to this many
    /// are kept, for `Child.stderrTail` (a server that failed to start says
    /// why there).
    kept: aegis.units.Bytes(u32),
};

/// Which program the server is, how it is run, and how it is ended.
pub const Options = struct {
    /// The program and its arguments; a bare name is looked up in `PATH`.
    argv: []const []const u8,
    /// The server's working directory; `null` is this process's.
    cwd: ?[]const u8 = null,
    /// The server's environment; `null` is this process's. conduit's
    /// `environ.inherit` builds one with variables set or removed.
    environ: ?*const std.process.Environ.Map = null,
    stderr: Stderr = .inherit,
    /// The client on the server's streams.
    client: parley.Client.Options,
    /// How long the server has to exit once its input is closed, and again
    /// once it is asked to stop, before it is killed. Also how long what it
    /// wrote is still read once it has exited by itself, where something it
    /// started holds its output open: requests under way then fail `Closed`.
    grace: Io.Duration = .fromSeconds(2),
    /// `.contain`: what the server started ends with it (a server run by a
    /// launcher, `npx` or `uvx`, is the launcher's child).
    descendants: Descendants = .contain,
};

/// A server running as a child process, and the client that talks to it.
pub const Child = struct {
    gpa: Allocator,
    /// The client on the server's streams: `client.connect` first.
    client: parley.Client,
    /// Private: the process and its streams, and the channel over them.
    program: Program,
    channel: parley.stdio.Channel,

    pub const SpawnError = Program.StartError;

    /// Starts the server. The client is not connected: `client.connect`
    /// learns the server's era, and its first request starts the reading of
    /// the server's output.
    pub fn spawn(gpa: Allocator, io: Io, options: Options) SpawnError!*Child {
        const c = try gpa.create(Child);
        errdefer gpa.destroy(c);
        c.gpa = gpa;
        try c.program.start(gpa, io, .{
            .argv = options.argv,
            .cwd = options.cwd,
            .environ = options.environ,
            .stderr = options.stderr,
            .grace = options.grace,
            .descendants = options.descendants,
        });
        c.channel = .init(gpa, .fromFile(&c.program.reader), .fromFile(&c.program.writer));
        c.client = .init(gpa, c.channel.transport(), options.client);
        errdefer {
            c.channel.deinit(io);
            c.program.abandon(io);
            c.client.deinit();
        }
        try c.program.watch(io, &c.channel, parley.stdio.Channel.exited);
        return c;
    }

    pub const CloseError = Program.CloseError;

    /// Ends the server: its input closed (what is sent from now on fails
    /// `Closed`), `grace` for it to exit, then asked to stop and `grace`
    /// again, then killed. A message being written has the first grace to
    /// be read whole; where it is not, its server is asked to stop next, and
    /// its request fails `Closed`. Not a cancelation point: it finishes
    /// within twice the grace, or once more for each of its input and its
    /// kept standard error that something which outlived the server holds.
    /// Once is enough; `deinit` frees the child after.
    pub fn close(c: *Child, io: Io) CloseError!Term {
        return c.program.close(io, &c.channel, parley.stdio.Channel.end);
    }

    /// Frees the child, ending the server first if `close` did not.
    pub fn deinit(c: *Child, io: Io) void {
        // `close` is the call that reports how the server ended; one nobody
        // closed is told here only where ending it failed.
        if (!c.program.closed) if (c.close(io)) |_| {} else |err| log.warn("a server freed unclosed was not ended: {t}", .{err});
        // The server has ended: its output is at its end, or the reading is
        // stopped; then nothing borrows the streams the process closes.
        c.channel.deinit(io);
        c.program.deinit(io);
        c.client.deinit();
        c.gpa.destroy(c);
    }

    /// The latest bytes the server wrote to its standard error, up to
    /// `buffer.len`, when `Options.stderr` keeps them; empty otherwise.
    /// After `close`, all it wrote to its end.
    pub fn stderrTail(c: *Child, io: Io, buffer: []u8) []u8 {
        return c.program.tail(io, buffer);
    }

    /// The server's process id while it runs; null once it has exited.
    pub fn processId(c: *const Child) ?conduit.Child.Id {
        return c.program.process.processId();
    }
};

/// A coding agent running as a child process that speaks ACP on its standard
/// streams, and the client that talks to it.
pub const Agent = struct {
    gpa: Allocator,
    /// The client on the agent's streams: `client.connect` first.
    client: parley.acp.Client,
    /// Private: the process and its streams.
    program: Program,

    /// Which program the agent is, how it is run, and how it is ended.
    pub const Options = struct {
        /// The program and its arguments, those that have it speak ACP among
        /// them; a bare name is looked up in `PATH`.
        argv: []const []const u8,
        /// The agent's own working directory; `null` is this process's. Each
        /// session says its own.
        cwd: ?[]const u8 = null,
        /// The agent's environment; `null` is this process's.
        environ: ?*const std.process.Environ.Map = null,
        /// Kept, so that an agent that ends can be asked why.
        stderr: Stderr = .{ .kept = .literal("64KiB") },
        /// The client on the agent's streams.
        client: parley.acp.Client.Options,
        /// As a server's (`parley.process.Options.grace`): an agent that
        /// exits by itself is `gone` so long after at most, not counting the
        /// time the program holds it back, whatever it started.
        grace: Io.Duration = .fromSeconds(2),
        /// `.contain`: what the agent started ends with it, the commands it
        /// runs among it.
        descendants: Descendants = .contain,
    };

    pub const SpawnError = Program.StartError;

    /// Starts the agent. The client is not connected: `client.connect` learns
    /// what the agent offers.
    pub fn spawn(gpa: Allocator, io: Io, options: Agent.Options) SpawnError!*Agent {
        const a = try gpa.create(Agent);
        errdefer gpa.destroy(a);
        a.gpa = gpa;
        try a.program.start(gpa, io, .{
            .argv = options.argv,
            .cwd = options.cwd,
            .environ = options.environ,
            .stderr = options.stderr,
            .grace = options.grace,
            .descendants = options.descendants,
        });
        a.client = .init(gpa, .fromFile(&a.program.reader), .fromFile(&a.program.writer), options.client);
        errdefer {
            a.client.deinit(io);
            a.program.abandon(io);
        }
        try a.program.watch(io, &a.client, parley.acp.Client.exited);
        return a;
    }

    pub const CloseError = Program.CloseError;

    /// Ends the conversation (`acp.Client.close`) and then the agent, as
    /// `Child.close` ends a server and in the same time. A turn under way is
    /// not canceled first: `Session.cancel` is, for an agent to stop its work
    /// in good order. Once is enough; `deinit` frees the agent after.
    pub fn close(a: *Agent, io: Io) CloseError!Term {
        a.client.close(io);
        return a.program.close(io, &a.client, parley.acp.Client.stopSending);
    }

    /// Frees the agent, ending it first if `close` did not. Its sessions are
    /// freed before.
    pub fn deinit(a: *Agent, io: Io) void {
        if (!a.program.closed) if (a.close(io)) |_| {} else |err| log.warn("an agent freed unclosed was not ended: {t}", .{err});
        // It stops the reading: then nothing borrows the streams.
        a.client.deinit(io);
        a.program.deinit(io);
        a.gpa.destroy(a);
    }

    /// How the conversation ended, and the latest the agent wrote to its
    /// standard error.
    pub const Ended = struct { how: parley.acp.Client.End, stderr: []const u8 };

    /// Why the agent is not there any more, its standard error's latest bytes
    /// in `buffer` where they are kept; null while the conversation goes on.
    /// One that is gone may have its last words on their way still: they are
    /// waited for, `Options.grace` at most.
    pub fn ended(a: *Agent, io: Io, buffer: []u8) Io.Cancelable!?Ended {
        const how = a.client.ended(io) orelse return null;
        if (how == .gone) try a.program.awaitLastWords(io);
        return .{ .how = how, .stderr = a.program.tail(io, buffer) };
    }

    /// The latest bytes the agent wrote to its standard error, up to
    /// `buffer.len`, when `Options.stderr` keeps them; empty otherwise.
    pub fn stderrTail(a: *Agent, io: Io, buffer: []u8) []u8 {
        return a.program.tail(io, buffer);
    }

    /// The agent's process id while it runs; null once it has exited.
    pub fn processId(a: *const Agent) ?conduit.Child.Id {
        return a.program.process.processId();
    }
};

/// The program to run in a terminal, for a way to sign in that is one
/// (`acp.types.SignIn.How.terminal`).
pub const SignInCommand = struct {
    /// The agent's own command line, and the way's arguments after it.
    argv: []const []const u8,
    /// Variables to set beside those it has.
    env: []const parley.acp.types.Pair,
    /// The names among `env` that decide which code runs, or where what it
    /// sends goes: an agent has no reason to set one to sign in, so a person
    /// is asked first.
    questionable: []const []const u8,
};

/// The command that signs in by `way`, on `arena`, for the agent that `argv`
/// starts. The program runs it where a person sees it and types, and starts the
/// agent again once it has exited. `NotTerminal`: `acp.Client.signIn` signs in
/// by this way, or it is of a type nobody named yet.
pub fn signInCommand(arena: Allocator, argv: []const []const u8, way: parley.acp.types.SignIn) error{ NotTerminal, OutOfMemory }!SignInCommand {
    const terminal = switch (way.how) {
        .terminal => |terminal| terminal,
        .agent, .other => return error.NotTerminal,
    };
    var questionable: std.ArrayList([]const u8) = .empty;
    for (terminal.env) |variable| if (isQuestionable(variable.name)) try questionable.append(arena, variable.name);
    return .{
        .argv = try std.mem.concat(arena, []const u8, &.{ argv, terminal.args }),
        .env = terminal.env,
        .questionable = questionable.items,
    };
}

/// Whether a variable decides which code a program runs or whom it talks to,
/// in any case, as Windows has them.
fn isQuestionable(name: []const u8) bool {
    const names = [_][]const u8{
        "PATH",         "ENV",                 "BASH_ENV",        "NODE_OPTIONS", "NODE_PATH",
        "PYTHONPATH",   "PYTHONHOME",          "PERL5LIB",        "RUBYOPT",      "JAVA_TOOL_OPTIONS",
        "HTTP_PROXY",   "HTTPS_PROXY",         "ALL_PROXY",       "NO_PROXY",     "SSL_CERT_FILE",
        "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS", "GIT_SSH_COMMAND",
    };
    for (names) |known| if (std.ascii.eqlIgnoreCase(name, known)) return true;
    for ([_][]const u8{ "LD_", "DYLD_" }) |prefix| if (std.ascii.startsWithIgnoreCase(name, prefix)) return true;
    return false;
}

/// Private to `Child` and `Agent`: a program on pipes, how it is ended, and its
/// standard error where it is kept. It stays where it is started.
pub const Program = struct {
    gpa: Allocator,
    process: conduit.Child,
    reader: Io.File.Reader,
    writer: Io.File.Writer,
    read_buffer: [64 * 1024]u8,
    write_buffer: [64 * 1024]u8,
    /// `Start.grace`, clamped: added to a clock it does not overflow.
    grace: Io.Duration,
    descendants: Descendants,
    closed: bool,
    /// The program's standard error, when kept.
    kept: ?Kept,
    /// The task that waits for the program to exit by itself.
    watching: Io.Group,

    pub const Start = struct {
        argv: []const []const u8,
        cwd: ?[]const u8,
        environ: ?*const std.process.Environ.Map,
        stderr: Stderr,
        grace: Io.Duration,
        descendants: Descendants,
    };
    pub const StartError = conduit.Child.SpawnError || Io.ConcurrentError;
    pub const CloseError = conduit.Child.KillWaitError;

    fn start(p: *Program, gpa: Allocator, io: Io, options: Start) StartError!void {
        p.process = try conduit.Child.spawn(gpa, io, .{
            .argv = options.argv,
            .cwd = options.cwd,
            .environ = options.environ,
            .descendants = options.descendants,
            .stdio = .{ .streams = .{
                .stdin = .pipe,
                .stdout = .pipe,
                .stderr = switch (options.stderr) {
                    .inherit => .inherit,
                    .ignore => .ignore,
                    .file => |f| .{ .file = f },
                    .kept => .pipe,
                },
            } },
        });
        errdefer {
            kill(&p.process, io);
            p.process.deinit(io);
        }
        p.gpa = gpa;
        p.grace = aegis.units.clampSpan(options.grace);
        p.descendants = options.descendants;
        p.closed = false;
        p.watching = .init;
        // unreachable: both pipes were asked for, and spawn made them
        p.reader = p.process.stdoutReader(io, &p.read_buffer) orelse unreachable;
        p.writer = p.process.stdinWriter(io, &p.write_buffer) orelse unreachable;
        p.kept = switch (options.stderr) {
            .kept => |limit| try Kept.init(gpa, limit.raw()),
            else => null,
        };
        errdefer if (p.kept) |*k| k.deinit(gpa);
        if (p.kept) |*k| k.task = try io.concurrent(drain, .{ p, io });
    }

    /// Ends a program whose spawn failed.
    fn kill(process: *conduit.Child, io: Io) void {
        // A cancel waits until the child is reaped (it is never left
        // running), and lands at the caller's next cancelation point; the
        // error that ended the spawn is the one returned.
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        // One ending the child is told here, where nothing else would say it.
        if (process.killWait(io, .zero)) |_| {} else |err| log.warn("a program that could not be given its client was not ended: {t}", .{err});
    }

    /// Ends and frees a program that was started, where its spawn failed after
    /// that.
    fn abandon(p: *Program, io: Io) void {
        p.closed = true;
        kill(&p.process, io);
        p.deinit(io);
    }

    /// Has `exited(listener, io, grace)` called once the program has exited by
    /// itself. Its output may not be at its end then: whatever it started and
    /// gave it to may hold it for as long as it runs.
    fn watch(p: *Program, io: Io, listener: anytype, comptime exited: fn (@TypeOf(listener), Io, Io.Duration) Io.Cancelable!void) Io.ConcurrentError!void {
        const Listener = @TypeOf(listener);
        const Watching = struct {
            fn run(program: *Program, on: Io, hears: Listener) Io.Cancelable!void {
                if (program.process.wait(on)) |_| {} else |err| switch (err) {
                    error.Canceled => return error.Canceled,
                    // It has exited: this process has its children reaped by
                    // the system or a handler of its own, and only how it
                    // ended is lost.
                    error.ReapedElsewhere => {},
                    // `Unexpected` may come before the end is known or after
                    // it, where what the program left could not be followed.
                    // `AccessDenied` is in std's set for a wait; conduit gives
                    // it for none.
                    error.AccessDenied, error.Unexpected => if (!hasExited(&program.process))
                        return log.warn("whether a program exited is not known: its conversation ends with its output", .{}),
                }
                return exited(hears, on, program.grace);
            }
        };
        return p.watching.concurrent(io, Watching.run, .{ p, io, listener });
    }

    /// Whether the program was seen to end, however much is known of it.
    fn hasExited(process: *const conduit.Child) bool {
        const term = process.result() catch |err| return switch (err) {
            error.ReapedElsewhere => true,
            error.Unexpected => false,
        };
        return term != null;
    }

    /// Ends the program, as `Child.close` says. `stop(sender, io, timeout)`
    /// begins no message any more, and says whether the one being written was
    /// taken in time.
    fn close(p: *Program, io: Io, sender: anytype, comptime stop: fn (@TypeOf(sender), Io, Io.Timeout) bool) CloseError!Term {
        aegis.assert.invariant(!p.closed, "a program is closed once");
        p.closed = true;
        const protection = io.swapCancelProtection(.blocked);
        defer _ = io.swapCancelProtection(protection);
        p.watching.cancel(io);
        const grace: Io.Timeout = .{ .duration = .{ .raw = p.grace, .clock = .awake } };
        const deadline = grace.toDeadline(io);
        const read = stop(sender, io, deadline);
        if (read) p.process.closeStdin(io);
        const exited = if (read) try p.process.waitTimeout(io, deadline) else null;
        const term = exited orelse try p.process.killWait(io, p.grace);
        try p.process.finish(io);
        // The program gone, a message written to it fails. Only one whose
        // pipe something that outlived the program holds does not: `deinit`
        // closes the input then.
        if (!read and stop(sender, io, grace)) p.process.closeStdin(io);
        // What it started ended with it: its standard error is at its end,
        // and what it wrote last is all kept. Where the system only
        // observes what a process starts (macOS), one may have got away and
        // hold it: the reading then stops after one more grace.
        if (p.kept) |*k| if (p.descendants == .contain) if (k.task) |*task| {
            const is_ended = if (k.ended.waitTimeout(io, grace)) |_| true else |err| switch (err) {
                error.Timeout => false,
                error.Canceled => aegis.assert.never("a close is not canceled: its cancels are blocked"),
            };
            if (is_ended) task.await(io) else task.cancel(io);
            k.task = null;
        };
        return term;
    }

    /// Nothing reads or writes its streams any more.
    fn deinit(p: *Program, io: Io) void {
        if (p.kept) |*k| {
            if (k.task) |*task| task.cancel(io);
            k.deinit(p.gpa);
        }
        p.process.deinit(io);
    }

    /// Waits until the kept standard error is at its end, `grace` at most.
    fn awaitLastWords(p: *Program, io: Io) Io.Cancelable!void {
        const k = &(p.kept orelse return);
        _ = k.ended.waitTimeout(io, .{ .duration = .{ .raw = p.grace, .clock = .awake } }) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            // Something the program started holds it: what came is all there is.
            error.Timeout => return,
        };
    }

    fn tail(p: *Program, io: Io, buffer: []u8) []u8 {
        const k = &(p.kept orelse return buffer[0..0]);
        return k.tail(io, buffer);
    }

    fn drain(p: *Program, io: Io) void {
        // unreachable: only a program whose standard error is kept is drained
        const k = &(p.kept orelse unreachable);
        defer aegis.assert.invariant(k.ended.set(io, {}), "the one reading of a standard error ends once");
        // unreachable: `.kept` asked for the pipe
        const file = p.process.stderrFile() orelse unreachable;
        var buffer: [4096]u8 = undefined;
        while (true) {
            const n = file.readStreaming(io, &.{&buffer}) catch |err| switch (err) {
                // The stream ends with the program, or `deinit` stops the
                // reading: what was written is kept until then.
                error.EndOfStream, error.Canceled => return,
                else => |e| {
                    log.warn("the program's standard error is read no more: {t}", .{e});
                    return;
                },
            };
            if (n == 0) return;
            k.append(io, buffer[0..n]);
        }
    }
};

/// The latest bytes of a stream, up to a limit: a ring.
pub const Kept = struct {
    ring: aegis.BlockingGuarded(Ring),
    task: ?Io.Future(void) = null,
    /// Set once `task` reads no more.
    ended: aegis.Signal(void) = .{},

    const Ring = struct {
        bytes: []u8,
        /// Bytes ever written; the ring holds the last `bytes.len` of them.
        written: u64 = 0,
    };

    fn init(gpa: Allocator, limit: u32) Allocator.Error!Kept {
        return .{ .ring = .init(.{ .bytes = try gpa.alloc(u8, limit) }) };
    }

    fn deinit(k: *Kept, gpa: Allocator) void {
        gpa.free(k.ring.teardown().bytes);
    }

    fn append(k: *Kept, io: Io, bytes: []const u8) void {
        var held = k.ring.acquireUncancelable(io);
        defer held.deinit(io);
        const r = held.value();
        if (r.bytes.len == 0) return;
        const keep = bytes[bytes.len -| r.bytes.len..];
        r.written += bytes.len - keep.len;
        for (keep) |b| {
            r.bytes[@intCast(r.written % r.bytes.len)] = b;
            r.written += 1;
        }
    }

    fn tail(k: *Kept, io: Io, buffer: []u8) []u8 {
        var held = k.ring.acquireUncancelable(io);
        defer held.deinit(io);
        const r = held.value();
        const kept: usize = @intCast(@min(r.written, r.bytes.len));
        const n = @min(kept, buffer.len);
        for (buffer[0..n], 0..) |*b, i| {
            const at = r.written - n + i;
            b.* = r.bytes[@intCast(at % r.bytes.len)];
        }
        return buffer[0..n];
    }
};
