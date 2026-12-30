//! A program's side of a conversation with a coding agent: what the agent is
//! and offers, signing in, and the sessions it holds.
//!
//! `connect` begins to read the agent and learns what it offers; `open` and
//! `reopen` give a `Session`, which is read with `Session.next`. Any task may
//! make a call while others wait for theirs.
//!
//! A conversation ends in one of three ways, and `ended` says which
//! (`Client.End`): the program closed it, the agent is gone, or what it wrote
//! was no longer messages. Calls under way are then `Closed`, and each session
//! is read to its end. Silence ends nothing: a session is told of its own
//! (`Options.silence`).
//!
//! Version 1 of the protocol is spoken. A client must not move once it is
//! connected.
const Client = @This();

const std = @import("std");
const aegis = @import("aegis");
const Link = @import("Link.zig");
const Session = @import("Session.zig");
const types = @import("types.zig");
const v1 = @import("v1.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Raw = types.Raw;

pub const Limits = @import("Link.zig").Limits;
pub const Handlers = @import("Link.zig").Handlers;
pub const Can = @import("Link.zig").Can;
pub const Call = @import("Link.zig").Call;
pub const Diagnostics = @import("Link.zig").Diagnostics;
pub const CallError = @import("Link.zig").CallError;
pub const End = @import("Queue.zig").End;

pub const Options = struct {
    /// What the agent is told of the program, as long as the client lives.
    info: types.Implementation,
    shows: Shows = .{},
    /// What hears the agent beside its sessions.
    handlers: ?*Handlers = null,
    /// How long a call may take that says nothing of its own; also how long
    /// the agent has to take a prompt, a cancel or a decision's notice. A
    /// prompt's answer has no limit.
    timeout: Io.Duration = .fromSeconds(60),
    /// How long `open` waits that says nothing of its own: an agent may start
    /// its MCP servers first, or fetch one.
    opening: Io.Duration = .fromSeconds(300),
    /// How long the agent may say nothing in a session where it has a prompt
    /// to answer and waits for no permission, twice this at most, before that
    /// session is told (`Session.Event.What.silent`). What it says in another
    /// does not count. Null: nobody is told. One that runs a long build may
    /// well be silent for minutes.
    silence: ?Io.Duration = null,
    limits: Limits = .{},
    /// `_meta` of the capabilities, where extensions the protocol does not
    /// name are declared; an object.
    extensions: ?Raw = null,
    /// `_meta` of `initialize`.
    meta: ?Raw = null,
};

/// What the program shows, or does. An agent leaves out what is not declared
/// here.
pub const Shows = struct {
    /// Sessions the agent starts beside its own.
    subagents: bool = false,
    /// Several plans, each by its id.
    plans: bool = false,
    notices: bool = false,
    compaction: bool = false,
    /// Settings that are on or off.
    toggles: bool = false,
    /// It can run the agent's own program in a terminal to sign in.
    terminal_sign_in: bool = false,
};

/// What the agent said of itself.
pub const Agent = struct {
    version: types.Version,
    /// Its word for itself, not to be trusted for more than a name.
    info: ?types.Implementation,
    can: Can,
    /// The ways to sign in to it.
    sign_ins: []const types.SignIn,
    /// The members of its answer that did not read, and were passed over.
    skipped: []const []const u8,
    /// The answer as it came.
    raw: Raw,
};

options: Options,
/// Private: the conversation, which its sessions share.
link: Link,
/// Private: what `known` is kept on.
arena: std.heap.ArenaAllocator,
known: ?Agent = null,

/// Over the agent's output and its input. Nothing is read or written until
/// `connect`.
pub fn init(gpa: Allocator, in: aegis.io.ReadEnd, out: aegis.io.WriteEnd, options: Options) Client {
    return .{
        .options = options,
        .arena = .init(gpa),
        .link = .init(gpa, in, out, .{
            .timeout = options.timeout,
            .opening = options.opening,
            .silence = options.silence,
            .limits = options.limits,
            .handlers = options.handlers,
        }),
    };
}

/// Every session is freed first, every call has returned, and every request
/// `Handlers.method` took is settled.
pub fn deinit(c: *Client, io: Io) void {
    c.link.deinit(io);
    c.arena.deinit();
}

/// Ends the conversation here (`End.closed`): calls under way are `Closed`,
/// each session is read to its end, and what the agent still says is passed
/// over.
pub fn close(c: *Client, io: Io) void {
    c.link.finish(io, .closed);
}

/// The agent's process has exited, and its output is not at its end: something
/// it started may hold it. What it wrote is read for `grace`, not counting the
/// time the program holds the reading back, and then the conversation ends
/// (`End.gone`), if it has not by itself.
pub fn exited(c: *Client, io: Io, grace: Io.Duration) Io.Cancelable!void {
    return c.link.exited(io, aegis.units.clampSpan(grace));
}

/// Begins no message any more, before what it writes to is closed: it waits for
/// the one being written, `timeout` at most. False: it still is, to an agent
/// that does not read it. Not a cancelation point.
pub fn stopSending(c: *Client, io: Io, timeout: Io.Timeout) bool {
    return c.link.peer.stopSending(io, timeout);
}

/// How the conversation ended; null while it goes on. Calls that are `Closed`
/// while this is null met an agent that takes nothing any more; what it still
/// says is read.
pub fn ended(c: *Client, io: Io) ?End {
    return c.link.over(io);
}

/// Begins to read the agent and learns what it offers. Once; one that failed is
/// freed, and another made. `Protocol`: it speaks no version parley does.
pub fn connect(c: *Client, io: Io, how: Call) CallError!void {
    try c.link.start(io);
    const arena = c.arena.allocator();
    const bytes = try c.link.ask(io, arena, v1.agent.initialize.name, c.greeting(), how, .{});
    const answer = try c.link.readAnswer(struct {
        protocol_version: u64,

        pub const strand = .{ .rename_all = .camel_case };
    }, arena, bytes, how);
    if (answer.protocol_version != @backingInt(types.Version.v1)) return Link.wrong(how, error.Protocol, "the agent speaks none of the versions parley does");
    var skipped: types.Skipped = .{};
    const limits = c.link.readLimits();
    const said = v1.read(v1.Initialized, arena, bytes, limits, &skipped) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Malformed => Link.wrong(how, error.Protocol, "the answer to initialize does not read"),
    };
    const sign_ins = try said.signIns(arena, limits, &skipped);
    const can = offered(said.agent_capabilities orelse .{});
    c.link.can = can;
    c.known = .{
        .version = .v1,
        .info = said.agent_info,
        .can = can,
        .sign_ins = sign_ins,
        .skipped = skipped.names(),
        .raw = .{ .bytes = bytes },
    };
}

fn greeting(c: *const Client) v1.Initialize {
    const shows = c.options.shows;
    const there: v1.Done = .{};
    const in_session = shows.notices or shows.compaction or shows.toggles;
    return .{
        .protocol_version = @backingInt(types.Version.v1),
        .client_capabilities = .{
            .session = if (in_session) .{
                .notices = if (shows.notices) there else null,
                .compaction = if (shows.compaction) there else null,
                .config_options = if (shows.toggles) .{ .boolean = there } else null,
            } else null,
            .subagents = if (shows.subagents) there else null,
            .plan = if (shows.plans) there else null,
            .auth = if (shows.terminal_sign_in) .{ .terminal = true } else null,
            .meta = c.options.extensions,
        },
        .client_info = c.options.info,
        .meta = c.options.meta,
    };
}

fn offered(said: v1.AgentCan) Can {
    const sessions = said.session_capabilities orelse v1.AgentCan.Sessions{};
    const prompts = said.prompt_capabilities orelse v1.AgentCan.Prompts{};
    const servers = said.mcp_capabilities orelse v1.AgentCan.Servers{};
    const auth = said.auth orelse v1.AgentCan.Auth{};
    const prompt_modes = if (sessions.system_prompt) |prompt| prompt.mode else null;
    return .{
        .history = said.load_session orelse false,
        .reopen = sessions.reopen != null,
        .list = sessions.list != null,
        .close = sessions.close != null,
        .delete = sessions.delete != null,
        .rename = sessions.title != null,
        .settings = sessions.options != null,
        .directories = sessions.additional_directories != null,
        .system_prompt = sessions.system_prompt != null,
        .override = if (prompt_modes) |modes| modes.override != null else false,
        .images = prompts.image orelse false,
        .audio = prompts.audio orelse false,
        .embedded = prompts.embedded_context orelse false,
        .mcp_http = servers.http orelse false,
        .mcp_sse = servers.sse orelse false,
        .sign_out = auth.logout != null,
        .standing = auth.status != null,
    };
}

/// What the agent said of itself, once connected; as long as the client.
pub fn agent(c: *const Client) *const Agent {
    if (c.known) |*known| return known;
    aegis.assert.never("a client is connected before it is asked about its agent");
}

// Signing in.

/// Signs in by the way `id`, one of `Agent.sign_ins` that the agent sees to
/// itself: it may open a browser, and answers once the person is done, so
/// `Call.timeout` is null for no limit here. `Misconfigured`: that way is a
/// terminal's; the agent's program is run in one (`parley.process.signInCommand`)
/// and the agent started again after it. A program that does not read its
/// sessions meanwhile still holds the agent back, and hears the answer once it
/// does.
pub fn signIn(c: *Client, io: Io, id: []const u8, how: Call) CallError!void {
    const way = for (c.agent().sign_ins) |way| {
        if (std.mem.eql(u8, way.id, id)) break way;
    } else return Link.wrong(how, error.NotOffered, "the agent has no such way to sign in");
    if (way.how == .terminal) return Link.wrong(how, error.Misconfigured, "this way to sign in is a program to run in a terminal");
    try c.did(io, v1.agent.authenticate, .{ .method_id = id }, .{ .timeout = how.timeout orelse .max, .diagnostics = how.diagnostics }, .{ .reads_on = false });
}

pub fn signOut(c: *Client, io: Io, how: Call) CallError!void {
    try c.needs(.sign_out, how);
    try c.did(io, v1.agent.logout, .{}, how, .{});
}

/// Whether the agent is signed in, and as whom, on `arena`.
pub fn standing(c: *Client, io: Io, arena: Allocator, how: Call) CallError!types.Standing {
    try c.needs(.standing, how);
    return c.link.call(io, arena, v1.agent.auth_status, .{}, how, .{});
}

// Sessions.

/// A new session in `place`, the program's to free (`Session.deinit`). What the
/// agent says of it from its first word waits in its queue. `SignInNeeded`: the
/// agent wants `signIn` first. `NotOffered`: it does not take something in
/// `place`, and nothing was sent. `TimedOut`, `Canceled`: one the agent opens
/// all the same is closed as soon as it says so, where it can (`Can.close`).
pub fn open(c: *Client, io: Io, place: Session.Place, how: Call) CallError!*Session {
    aegis.assert.invariant(c.known != null, "a client is connected before it opens a session");
    return Session.open(&c.link, io, place, how);
}

/// The session `id` again, of this conversation or of one before it, in the
/// `place` it had. `told`: the agent says its past over, which waits in the
/// queue ahead of `Event.What.opened`; one that has no way to (`Can.history`)
/// opens it without (`Session.is_past_told`). `NotOffered`: it has no way to
/// open one again. `Misconfigured`: it is open here.
///
/// This returns once the agent took the request, which `how` limits. Its past,
/// however long, is read with `Session.next` as it comes, up to
/// `Event.What.opened` or `Event.What.unopened`, which says why not; until then
/// the session takes no prompt and no setting. An opening has no limit of its
/// own: free the session to wait no more.
pub fn reopen(c: *Client, io: Io, id: []const u8, place: Session.Place, past: Session.Past, how: Call) CallError!*Session {
    aegis.assert.invariant(c.known != null, "a client is connected before it opens a session");
    return Session.reopen(&c.link, io, id, place, past, how);
}

/// What a session in `cwd` could be set to, on `arena`, with none opened: for
/// `Session.Place.settings`.
pub fn preview(c: *Client, io: Io, arena: Allocator, cwd: []const u8, how: Call) CallError![]const types.Setting {
    try c.needs(.settings, how);
    if (!std.Io.Dir.path.isAbsolute(cwd)) return Link.wrong(how, error.Misconfigured, "the working directory is not absolute");
    const said = try c.link.call(io, arena, v1.agent.options, .{ .cwd = cwd }, how, .{});
    var skipped: types.Skipped = .{};
    return v1.settings(arena, said.modes, said.config_options, c.link.readLimits(), &skipped, "configOptions");
}

/// The sessions the agent holds, those of the directory `cwd` or all, on
/// `arena`, every page of them. `Protocol`: a page led back to itself, or the
/// pages past `Limits.listed`.
pub fn list(c: *Client, io: Io, arena: Allocator, cwd: ?[]const u8, how: Call) CallError![]const types.Listed {
    try c.needs(.list, how);
    var all: std.ArrayList(types.Listed) = .empty;
    var cursor: ?[]const u8 = null;
    // Each page is asked for by the one before: more of them than sessions
    // allowed is an agent that goes round.
    for (0..c.options.limits.listed) |_| {
        const page = try c.link.call(io, arena, v1.agent.list, .{ .cwd = cwd, .cursor = cursor }, how, .{});
        if (page.sessions.len > c.options.limits.listed - all.items.len) return Link.wrong(how, error.Protocol, "the agent lists more sessions than are taken");
        try all.appendSlice(arena, page.sessions);
        const next = page.next_cursor orelse return all.items;
        if (cursor) |last| if (std.mem.eql(u8, last, next)) break;
        cursor = next;
    }
    return Link.wrong(how, error.Protocol, "the agent's list has no end");
}

/// Takes a session, open or not, out of the agent's list.
pub fn delete(c: *Client, io: Io, id: []const u8, how: Call) CallError!void {
    try c.needs(.delete, how);
    try c.did(io, v1.agent.delete, .{ .session_id = id }, how, .{});
}

// Anything else.

/// Any method by its name, for one parley does not know: its result, on
/// `arena`. `params` is written as JSON.
pub fn request(c: *Client, io: Io, arena: Allocator, method: []const u8, params: anytype, how: Call) CallError!Raw {
    return .{ .bytes = try c.link.ask(io, arena, method, params, how, .{}) };
}

/// Any notification by its name. `TimedOut`: the agent did not take it.
pub fn notify(c: *Client, io: Io, method: []const u8, params: anytype, how: Call) CallError!void {
    return c.link.tell(io, method, params, how);
}

/// A call whose answer says nothing.
fn did(c: *Client, io: Io, comptime method: v1.Method, params: method.Params, how: Call, manner: Link.Manner) CallError!void {
    var arena: std.heap.ArenaAllocator = .init(c.link.gpa);
    defer arena.deinit();
    _ = try c.link.call(io, arena.allocator(), method, params, how, manner);
}

fn needs(c: *const Client, comptime what: std.meta.FieldEnum(Can), how: Call) CallError!void {
    if (!@field(c.agent().can, @tagName(what))) return Link.wrong(how, error.NotOffered, "the agent does not offer " ++ @tagName(what));
}
