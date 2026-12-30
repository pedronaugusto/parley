//! Version 1 of the Agent Client Protocol, as it is on the wire: each
//! method's name, its params and its result, both ways, and how each becomes
//! one of `types` and is made of one.
//!
//! A struct here has the schema's members under the schema's names, and no
//! more: what reads as one has every member the schema requires. A member it
//! does not know is passed over, and one it may leave out is null where it
//! was. `plain` makes the version-neutral type of a struct and `of` the
//! struct of one; where `types` has the wire's shape already, it is used as
//! it is.
const std = @import("std");
const strand = @import("strand");
const mcp = @import("../types.zig");
const types = @import("types.zig");
const fields = @import("fields.zig");

const json = strand.json;
const jsonrpc = strand.jsonrpc;
const Pairs = strand.core.Pairs([]const u8, []const u8);
const Allocator = std.mem.Allocator;
const Limits = strand.core.Limits;
const Raw = types.Raw;
const Patch = types.Patch;

/// `Malformed`: the bytes are not what the schema says of the type, or are
/// past the limits.
pub const ReadError = error{ Malformed, OutOfMemory };

/// `Unsayable`: version 1 has no words for it.
pub const SayError = error{ Unsayable, OutOfMemory };

/// A message's params, or a result, as a `T` on `arena`, which with `bytes`
/// outlives it. Null, for params left out, is read as `{}`.
pub fn read(comptime T: type, arena: Allocator, bytes: ?[]const u8, limits: Limits) ReadError!T {
    return json.parseLeaky(T, arena, bytes orelse "{}", mcp.readOptions(limits)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Malformed,
    };
}

/// A method: its name, and what its params and its result read as.
pub const Method = struct {
    name: []const u8,
    Params: type,
    /// Null for a notification.
    Result: ?type = null,
};

/// What an agent is asked, and told.
pub const agent = struct {
    pub const initialize: Method = .{ .name = "initialize", .Params = Initialize, .Result = Initialized };
    pub const authenticate: Method = .{ .name = "authenticate", .Params = Authenticate, .Result = Done };
    pub const logout: Method = .{ .name = "logout", .Params = Done, .Result = Done };
    pub const auth_status: Method = .{ .name = "auth/status", .Params = Done, .Result = types.Standing };
    pub const new: Method = .{ .name = "session/new", .Params = New, .Result = Opened };
    pub const load: Method = .{ .name = "session/load", .Params = Load, .Result = Reopened };
    pub const reopen: Method = .{ .name = "session/resume", .Params = Reopen, .Result = Reopened };
    pub const close: Method = .{ .name = "session/close", .Params = InSession, .Result = Done };
    pub const list: Method = .{ .name = "session/list", .Params = List, .Result = Listing };
    pub const delete: Method = .{ .name = "session/delete", .Params = InSession, .Result = Done };
    pub const options: Method = .{ .name = "session/options", .Params = Preview, .Result = Reopened };
    pub const set_title: Method = .{ .name = "session/set_title", .Params = SetTitle, .Result = Titled };
    pub const set_mode: Method = .{ .name = "session/set_mode", .Params = SetMode, .Result = Done };
    pub const set_option: Method = .{ .name = "session/set_config_option", .Params = SetOption, .Result = OptionsNow };
    pub const prompt: Method = .{ .name = "session/prompt", .Params = Prompt, .Result = Stopped };
    pub const cancel: Method = .{ .name = "session/cancel", .Params = InSession };
};

/// What a client is asked, and told.
pub const client = struct {
    pub const update: Method = .{ .name = "session/update", .Params = Updated };
    pub const permission: Method = .{ .name = "session/request_permission", .Params = AskPermission, .Result = Decided };
    pub const elicit: Method = .{ .name = "elicitation/create", .Params = Elicit, .Result = Elicited };
    pub const elicit_complete: Method = .{ .name = "elicitation/complete", .Params = ElicitComplete };
    pub const auth_status_update: Method = .{ .name = "auth/status_update", .Params = types.Standing };
    pub const read_file: Method = .{ .name = "fs/read_text_file", .Params = ReadFile, .Result = FileText };
    pub const write_file: Method = .{ .name = "fs/write_text_file", .Params = WriteFile, .Result = Done };
    pub const terminal_create: Method = .{ .name = "terminal/create", .Params = CreateTerminal, .Result = TerminalCreated };
    pub const terminal_output: Method = .{ .name = "terminal/output", .Params = OfTerminal, .Result = TerminalOutput };
    pub const terminal_wait: Method = .{ .name = "terminal/wait_for_exit", .Params = OfTerminal, .Result = Exit };
    pub const terminal_kill: Method = .{ .name = "terminal/kill", .Params = OfTerminal, .Result = Done };
    pub const terminal_release: Method = .{ .name = "terminal/release", .Params = OfTerminal, .Result = Done };
};

/// What either end is told.
pub const either = struct {
    pub const cancel_request: Method = .{ .name = "$/cancel_request", .Params = CancelRequest };
};

/// How the records are spelled: camelCase, and `_meta`.
const plain_names = .{ .rename_all = .camel_case, .fields = .{ .meta = .{ .name = "_meta" } } };

/// Nothing but `_meta`: the params or the result of a method that has none,
/// and a capability that is there.
pub const Done = struct {
    meta: ?Raw = null,

    pub const strand = plain_names;
};

// The beginning.

pub const Initialize = struct {
    protocol_version: u16,
    client_capabilities: ?ClientCan = null,
    client_info: ?types.Implementation = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// A capability that is absent is one the client does not have.
pub const ClientCan = struct {
    fs: ?Files = null,
    terminal: ?bool = null,
    session: ?Session = null,
    subagents: ?Done = null,
    plan: ?Done = null,
    auth: ?Auth = null,
    elicitation: ?Elicitation = null,
    meta: ?Raw = null,

    pub const Files = struct {
        read_text_file: ?bool = null,
        write_text_file: ?bool = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Session = struct {
        compaction: ?Done = null,
        config_options: ?ConfigOptions = null,
        notices: ?Done = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const ConfigOptions = struct {
        boolean: ?Done = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Auth = struct {
        terminal: ?bool = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Elicitation = struct {
        form: ?Done = null,
        url: ?Done = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const strand = plain_names;
};

pub const Initialized = struct {
    protocol_version: u16,
    agent_capabilities: ?AgentCan = null,
    /// Each as the agent wrote it, for `signIns`.
    auth_methods: ?[]const Raw = null,
    agent_info: ?types.Implementation = null,
    meta: ?Raw = null,

    /// The ways to sign in, on `arena`.
    pub fn signIns(answer: Initialized, arena: Allocator, limits: Limits) ReadError![]const types.SignIn {
        const written = answer.auth_methods orelse return &.{};
        const out = try arena.alloc(types.SignIn, written.len);
        for (out, written) |*to, from| to.* = try signIn(arena, from, limits);
        return out;
    }
    pub const strand = plain_names;
};

/// A capability that is absent is one the agent does not have.
pub const AgentCan = struct {
    load_session: ?bool = null,
    prompt_capabilities: ?Prompts = null,
    mcp_capabilities: ?Servers = null,
    session_capabilities: ?Sessions = null,
    auth: ?Auth = null,
    meta: ?Raw = null,

    /// What a prompt may hold beside text and links.
    pub const Prompts = struct {
        image: ?bool = null,
        audio: ?bool = null,
        embedded_context: ?bool = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Servers = struct {
        http: ?bool = null,
        sse: ?bool = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Sessions = struct {
        list: ?Done = null,
        delete: ?Done = null,
        additional_directories: ?Done = null,
        system_prompt: ?SystemPrompts = null,
        options: ?Done = null,
        title: ?Done = null,
        /// `resume` on the wire, a keyword here.
        reopen: ?Done = null,
        close: ?Done = null,
        meta: ?Raw = null,

        pub const strand = .{ .rename_all = .camel_case, .fields = .{
            .reopen = .{ .name = "resume" },
            .meta = .{ .name = "_meta" },
        } };
    };
    pub const SystemPrompts = struct {
        mode: ?PromptModes = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const PromptModes = struct {
        override: ?Done = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Auth = struct {
        status: ?Done = null,
        logout: ?Done = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const strand = plain_names;
};

/// A way to sign in, as the wire has it. Its variables are a map there, and
/// an agent's own way has no `type`.
pub const AuthMethod = struct {
    id: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    kind: ?[]const u8 = null,
    args: ?[]const []const u8 = null,
    env: ?Pairs = null,
    meta: ?Raw = null,

    pub const strand = .{ .fields = .{ .kind = .{ .name = "type" }, .meta = .{ .name = "_meta" } } };
};

/// The ways to sign in as `Initialized.auth_methods` has them, on `arena`.
/// `Unsayable`: one holds text that is not UTF-8, names a variable twice, or
/// is past the limits.
pub fn authMethods(arena: Allocator, ways: []const types.SignIn, limits: Limits) SayError![]const Raw {
    const out = try arena.alloc(Raw, ways.len);
    for (out, ways) |*to, way| to.* = switch (way.how) {
        .agent => try writtenMethod(arena, way, null, limits),
        .terminal => |terminal| try writtenMethod(arena, way, terminal, limits),
        .other => |raw| raw,
    };
    return out;
}

fn writtenMethod(arena: Allocator, way: types.SignIn, terminal: ?types.SignIn.InTerminal, limits: Limits) SayError!Raw {
    var method: AuthMethod = .{ .id = way.id, .name = way.name, .description = way.description, .meta = way.meta };
    if (terminal) |in_terminal| {
        const variables = try arena.alloc(strand.core.Pair([]const u8, []const u8), in_terminal.env.len);
        for (variables, in_terminal.env) |*to, from| to.* = .{ .key = from.name, .value = from.value };
        method.kind = "terminal";
        method.args = in_terminal.args;
        method.env = .{ .items = variables };
    }
    return Raw.encode(arena, method, mcp.valueOptions(arena, limits)) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Unsayable,
    };
}

/// One of `Initialized.auth_methods`: the agent's own way where it has no
/// `type`, and the whole method where the type is not known.
fn signIn(arena: Allocator, written: Raw, limits: Limits) ReadError!types.SignIn {
    const method = try read(AuthMethod, arena, written.bytes, limits);
    const kind = method.kind orelse "agent";
    return .{
        .id = method.id,
        .name = method.name,
        .description = method.description,
        .meta = method.meta,
        .how = if (std.mem.eql(u8, kind, "agent"))
            .agent
        else if (std.mem.eql(u8, kind, "terminal"))
            .{ .terminal = .{
                .args = method.args orelse &.{},
                .env = try variablesOf(arena, method.env),
            } }
        else
            .{ .other = written },
    };
}

fn variablesOf(arena: Allocator, env: ?Pairs) Allocator.Error![]const types.Pair {
    const variables = env orelse return &.{};
    const out = try arena.alloc(types.Pair, variables.items.len);
    for (out, variables.items) |*to, from| to.* = .{ .name = from.key, .value = from.value };
    return out;
}

pub const Authenticate = struct {
    method_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

// Sessions.

pub const New = struct {
    cwd: []const u8,
    additional_directories: ?[]const []const u8 = null,
    mcp_servers: []const McpServer,
    system_prompt: ?types.SystemPrompt = null,
    config_options: ?[]const Chosen = null,
    meta: ?Raw = null,

    pub const strand = opening;
};

/// Opens a session again, its history told before the answer.
pub const Load = struct {
    session_id: []const u8,
    cwd: []const u8,
    additional_directories: ?[]const []const u8 = null,
    mcp_servers: []const McpServer,
    system_prompt: ?types.SystemPrompt = null,
    config_options: ?[]const Chosen = null,
    meta: ?Raw = null,

    pub const strand = opening;
};

/// `mcpServers` has to be there, though it may be null.
const opening = .{ .rename_all = .camel_case, .fields = .{
    .mcp_servers = .{ .codec = fields.List(McpServer) },
    .meta = .{ .name = "_meta" },
} };

/// Opens a session again without its history.
pub const Reopen = struct {
    session_id: []const u8,
    cwd: []const u8,
    additional_directories: ?[]const []const u8 = null,
    mcp_servers: ?[]const McpServer = null,
    system_prompt: ?types.SystemPrompt = null,
    config_options: ?[]const Chosen = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Opened = struct {
    session_id: []const u8,
    modes: ?Modes = null,
    config_options: ?[]const ConfigOption = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Reopened = struct {
    modes: ?Modes = null,
    config_options: ?[]const ConfigOption = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const InSession = struct {
    session_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const List = struct {
    cwd: ?[]const u8 = null,
    cursor: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Listing = struct {
    sessions: []const types.Listed,
    next_cursor: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// Asks for the settings a session in a place would have.
pub const Preview = struct {
    cwd: []const u8,
    additional_directories: ?[]const []const u8 = null,
    session_id: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const SetTitle = struct {
    session_id: []const u8,
    title: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Titled = struct {
    title: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// An MCP server as the wire has it: one that is a program has no `type`.
pub const McpServer = struct {
    kind: ?[]const u8 = null,
    name: []const u8,
    command: ?[]const u8 = null,
    args: ?[]const []const u8 = null,
    env: ?[]const types.Pair = null,
    url: ?[]const u8 = null,
    headers: ?[]const types.Pair = null,
    meta: ?Raw = null,

    pub fn plain(server: McpServer) error{Malformed}!types.McpServer {
        const kind = server.kind orelse return .{ .stdio = .{
            .name = server.name,
            .command = server.command orelse return error.Malformed,
            .args = server.args orelse &.{},
            .env = server.env orelse &.{},
        } };
        const remote: types.McpServer.Remote = .{
            .name = server.name,
            .url = server.url orelse return error.Malformed,
            .headers = server.headers orelse &.{},
        };
        if (std.mem.eql(u8, kind, "http")) return .{ .http = remote };
        if (std.mem.eql(u8, kind, "sse")) return .{ .sse = remote };
        return error.Malformed;
    }
    pub fn of(server: types.McpServer) McpServer {
        return switch (server) {
            .stdio => |program| .{ .name = program.name, .command = program.command, .args = program.args, .env = program.env },
            .http => |remote| .{ .kind = "http", .name = remote.name, .url = remote.url, .headers = remote.headers },
            .sse => |remote| .{ .kind = "sse", .name = remote.name, .url = remote.url, .headers = remote.headers },
        };
    }
    /// What it is started with may be credentials: `format` writes its name.
    pub fn format(server: McpServer, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{q}", .{server.name});
    }
    pub const strand = .{ .fields = .{ .kind = .{ .name = "type" }, .meta = .{ .name = "_meta" } } };
};

// Settings.

/// The modes of a session: what version 1 had before it had config options.
pub const Modes = struct {
    current_mode_id: []const u8,
    available_modes: []const Mode,
    meta: ?Raw = null,

    /// The modes as one setting, of category `mode` and with the id `mode`.
    pub fn plain(modes: Modes, arena: Allocator) Allocator.Error!types.Setting {
        const choices = try arena.alloc(types.Choice, modes.available_modes.len);
        for (choices, modes.available_modes) |*to, from| {
            to.* = .{ .value = from.id, .name = from.name, .description = from.description, .meta = from.meta };
        }
        return .{
            .id = "mode",
            .name = "Mode",
            .category = .mode,
            .value = .{ .choice = .{ .current = modes.current_mode_id, .groups = try arena.dupe(types.Group, &.{.{ .choices = choices }}) } },
            .meta = modes.meta,
        };
    }
    pub const strand = plain_names;
};

pub const Mode = struct {
    id: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// The settings an answer gives, on `arena`: its config options, or, where
/// there are none, its modes as one setting.
pub fn settings(arena: Allocator, modes: ?Modes, options: ?[]const ConfigOption, limits: Limits) ReadError![]const types.Setting {
    const given: []const ConfigOption = options orelse &.{};
    if (given.len == 0) {
        const only = modes orelse return &.{};
        return arena.dupe(types.Setting, &.{try only.plain(arena)});
    }
    const out = try arena.alloc(types.Setting, given.len);
    for (out, given) |*to, from| to.* = try from.plain(arena, limits);
    return out;
}

/// Settings as config options, on `arena`.
pub fn configOptions(arena: Allocator, given: []const types.Setting) Allocator.Error![]const ConfigOption {
    const out = try arena.alloc(ConfigOption, given.len);
    for (out, given) |*to, from| to.* = try .of(arena, from);
    return out;
}

pub const ConfigOption = union(enum) {
    select: Select,
    boolean: Toggle,
    other: Raw,

    pub const Select = struct {
        id: []const u8,
        name: []const u8,
        description: ?[]const u8 = null,
        category: ?types.Category = null,
        current_value: []const u8,
        options: []const Entry,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Toggle = struct {
        id: []const u8,
        name: []const u8,
        description: ?[]const u8 = null,
        category: ?types.Category = null,
        current_value: bool,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    /// What every type of option has.
    const Named = struct {
        id: []const u8,
        name: []const u8,
        description: ?[]const u8 = null,
        category: ?types.Category = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };

    pub fn plain(option: ConfigOption, arena: Allocator, limits: Limits) ReadError!types.Setting {
        return switch (option) {
            .select => |select| .{
                .id = select.id,
                .name = select.name,
                .description = select.description,
                .category = select.category,
                .value = .{ .choice = .{ .current = select.current_value, .groups = try groupsOf(arena, select.options) } },
                .meta = select.meta,
            },
            .boolean => |toggle| .{
                .id = toggle.id,
                .name = toggle.name,
                .description = toggle.description,
                .category = toggle.category,
                .value = .{ .toggle = toggle.current_value },
                .meta = toggle.meta,
            },
            .other => |raw| other: {
                const named = try read(Named, arena, raw.bytes, limits);
                break :other .{
                    .id = named.id,
                    .name = named.name,
                    .description = named.description,
                    .category = named.category,
                    .value = .{ .other = raw },
                    .meta = named.meta,
                };
            },
        };
    }
    pub fn of(arena: Allocator, setting: types.Setting) Allocator.Error!ConfigOption {
        return switch (setting.value) {
            .choice => |choice| .{ .select = .{
                .id = setting.id,
                .name = setting.name,
                .description = setting.description,
                .category = setting.category,
                .current_value = choice.current,
                .options = try entriesOf(arena, choice.groups),
                .meta = setting.meta,
            } },
            .toggle => |on| .{ .boolean = .{
                .id = setting.id,
                .name = setting.name,
                .description = setting.description,
                .category = setting.category,
                .current_value = on,
                .meta = setting.meta,
            } },
            .other => |raw| .{ .other = raw },
        };
    }
    pub const strand = .{ .tag = "type", .other = "other" };
};

/// One item of a select's `options`: a choice (`value`), or a group of them
/// (`group` and `options`).
pub const Entry = struct {
    value: ?[]const u8 = null,
    group: ?[]const u8 = null,
    name: []const u8,
    description: ?[]const u8 = null,
    options: ?[]const types.Choice = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// Groups as they are; the choices in none, those that stand together, as a
/// group without an id.
fn groupsOf(arena: Allocator, entries: []const Entry) ReadError![]const types.Group {
    var out: std.ArrayList(types.Group) = .empty;
    var i: usize = 0;
    while (i < entries.len) {
        if (entries[i].group) |id| {
            const choices = entries[i].options orelse return error.Malformed;
            try out.append(arena, .{ .id = id, .name = entries[i].name, .choices = choices, .meta = entries[i].meta });
            i += 1;
            continue;
        }
        const end = for (entries[i..], i..) |entry, at| {
            if (entry.group != null) break at;
        } else entries.len;
        const choices = try arena.alloc(types.Choice, end - i);
        for (choices, entries[i..end]) |*to, from| to.* = .{
            .value = from.value orelse return error.Malformed,
            .name = from.name,
            .description = from.description,
            .meta = from.meta,
        };
        try out.append(arena, .{ .choices = choices });
        i = end;
    }
    return out.items;
}

fn entriesOf(arena: Allocator, groups: []const types.Group) Allocator.Error![]const Entry {
    var out: std.ArrayList(Entry) = .empty;
    for (groups) |group| {
        if (group.id) |id| {
            try out.append(arena, .{ .group = id, .name = group.name orelse id, .options = group.choices, .meta = group.meta });
        } else for (group.choices) |choice| {
            try out.append(arena, .{ .value = choice.value, .name = choice.name, .description = choice.description, .meta = choice.meta });
        }
    }
    return out.items;
}

/// A setting's new value: a choice has no `type`, a switch has `boolean`.
pub const Chosen = struct {
    config_id: []const u8,
    kind: ?[]const u8 = null,
    value: types.Value,
    meta: ?Raw = null,

    pub fn plain(chosen: Chosen) error{Malformed}!types.Chosen {
        return .{ .id = chosen.config_id, .value = try valueOf(chosen.kind, chosen.value) };
    }
    pub fn of(chosen: types.Chosen) Chosen {
        return .{ .config_id = chosen.id, .kind = kindOf(chosen.value), .value = chosen.value };
    }
    pub const strand = choosing;
};

pub const SetOption = struct {
    session_id: []const u8,
    config_id: []const u8,
    kind: ?[]const u8 = null,
    value: types.Value,
    meta: ?Raw = null,

    pub fn plain(set: SetOption) error{Malformed}!types.Chosen {
        return .{ .id = set.config_id, .value = try valueOf(set.kind, set.value) };
    }
    pub fn of(session_id: []const u8, chosen: types.Chosen) SetOption {
        return .{ .session_id = session_id, .config_id = chosen.id, .kind = kindOf(chosen.value), .value = chosen.value };
    }
    pub const strand = choosing;
};

const choosing = .{ .rename_all = .camel_case, .fields = .{ .kind = .{ .name = "type" }, .meta = .{ .name = "_meta" } } };

fn kindOf(value: types.Value) ?[]const u8 {
    return switch (value) {
        .choice => null,
        .toggle => "boolean",
    };
}

/// `value`, where it is what its `type` says: the schema takes a text under
/// any other type than `boolean` as a choice.
fn valueOf(kind: ?[]const u8, value: types.Value) error{Malformed}!types.Value {
    const is_boolean = if (kind) |word| std.mem.eql(u8, word, "boolean") else false;
    return if (is_boolean == (value == .toggle)) value else error.Malformed;
}

pub const OptionsNow = struct {
    config_options: []const ConfigOption,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const SetMode = struct {
    session_id: []const u8,
    mode_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Command = struct {
    name: []const u8,
    description: []const u8,
    input: ?Input = null,
    meta: ?Raw = null,

    pub const Input = struct {
        hint: []const u8,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };

    pub fn plain(command: Command) types.Command {
        return .{ .name = command.name, .description = command.description, .hint = if (command.input) |input| input.hint else null, .meta = command.meta };
    }
    pub fn of(command: types.Command) Command {
        return .{ .name = command.name, .description = command.description, .input = if (command.hint) |hint| .{ .hint = hint } else null, .meta = command.meta };
    }
    pub const strand = plain_names;
};

// A turn.

pub const Prompt = struct {
    session_id: []const u8,
    prompt: []const types.Content,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Stopped = struct {
    stop_reason: Reason,
    meta: ?Raw = null,

    pub const Reason = union(enum) {
        end_turn,
        max_tokens,
        max_turn_requests,
        refusal,
        cancelled,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Reason).word;
        pub const strandDeserialize = fields.Words(Reason).read;
        pub const strandSerialize = fields.Words(Reason).write;

        pub fn plain(reason: Reason) types.Stop {
            return switch (reason) {
                .end_turn => .end_turn,
                .max_tokens => .max_tokens,
                .max_turn_requests => .max_turn_requests,
                .refusal => .refusal,
                .cancelled => .cancelled,
                .unknown => |text| .{ .unknown = text },
            };
        }
        /// `Unsayable` for an error, which is the prompt's answer here and no
        /// reason, and for a stop without one.
        pub fn of(stop: types.Stop) error{Unsayable}!Reason {
            return switch (stop) {
                .end_turn => .end_turn,
                .max_tokens => .max_tokens,
                .max_turn_requests => .max_turn_requests,
                .refusal => .refusal,
                .cancelled => .cancelled,
                .unknown => |text| .{ .unknown = text },
                .failed, .unsaid => error.Unsayable,
            };
        }
    };
    pub const strand = plain_names;
};

/// A request given up, by its id.
pub const CancelRequest = struct {
    request_id: jsonrpc.Id,
    meta: ?Raw = null,

    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .request_id = .{ .codec = fields.Id },
        .meta = .{ .name = "_meta" },
    } };
};

pub const Updated = struct {
    session_id: []const u8,
    update: Update,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// What `session/update` says. The kinds of `types.Update`, and the three
/// that say what the session is set to.
pub const Said = union(enum) {
    update: types.Update,
    commands: []const types.Command,
    /// The mode the session is in now.
    mode: []const u8,
    settings: []const types.Setting,
};

pub const Update = union(enum) {
    user_message_chunk: Chunk,
    agent_message_chunk: Chunk,
    agent_thought_chunk: Chunk,
    tool_call: Tool,
    tool_call_update: Tool,
    plan: Entries,
    plan_update: Plan,
    plan_removed: types.PlanRemoved,
    available_commands_update: Commands,
    current_mode_update: ModeNow,
    config_option_update: OptionsNow,
    session_info_update: types.Info,
    usage_update: Usage,
    notice: types.Notice,
    compaction_update: types.Compaction,
    compaction_summary_chunk: types.CompactionChunk,
    subagent_update: Subagent,
    session_message: types.SessionMessage,
    session_message_chunk: types.SessionMessageChunk,
    /// A kind this package does not know, whole.
    other: Raw,

    pub const strand = .{ .tag = "sessionUpdate", .other = "other" };

    pub fn plain(update: Update, arena: Allocator, limits: Limits) ReadError!Said {
        return switch (update) {
            .user_message_chunk => |chunk| .{ .update = .{ .chunk = chunk.plain(.user) } },
            .agent_message_chunk => |chunk| .{ .update = .{ .chunk = chunk.plain(.agent) } },
            .agent_thought_chunk => |chunk| .{ .update = .{ .chunk = chunk.plain(.thought) } },
            // The first of a tool call has a title.
            .tool_call => |tool| if (tool.title == null) error.Malformed else .{ .update = .{ .tool = try tool.plain(arena) } },
            .tool_call_update => |tool| .{ .update = .{ .tool = try tool.plain(arena) } },
            .plan => |plan| .{ .update = .{ .plan = .{ .what = .{ .items = plan.entries }, .meta = plan.meta } } },
            .plan_update => |plan| .{ .update = .{ .plan = try plan.plain(arena, limits) } },
            .plan_removed => |plan| .{ .update = .{ .plan_removed = plan } },
            .available_commands_update => |now| .{ .commands = try now.plain(arena) },
            .current_mode_update => |now| .{ .mode = now.current_mode_id },
            .config_option_update => |now| .{ .settings = try settings(arena, null, now.config_options, limits) },
            .session_info_update => |info| .{ .update = .{ .info = info } },
            .usage_update => |usage| .{ .update = .{ .usage = usage.plain() } },
            .notice => |notice| .{ .update = .{ .notice = notice } },
            .compaction_update => |compaction| if (compaction.status == .set) .{ .update = .{ .compaction = compaction } } else error.Malformed,
            .compaction_summary_chunk => |chunk| .{ .update = .{ .compaction_chunk = chunk } },
            .subagent_update => |subagent| .{ .update = .{ .subagent = subagent.plain() } },
            .session_message => |message| .{ .update = .{ .between_sessions = message } },
            .session_message_chunk => |chunk| .{ .update = .{ .between_sessions_chunk = chunk } },
            .other => |raw| .{ .update = .{ .other = (try read(Kind, arena, raw.bytes, limits)).session_update } },
        };
    }

    /// `update` as version 1 says it, on `arena`. `begins`: whether a tool
    /// call is the first its client hears of, which is a kind of its own here
    /// and has a title.
    ///
    /// `Unsayable`: a kind only version 2 has, one given by its name alone, a
    /// tool call's text or word cleared (null leaves it as it was here), and
    /// a member left out that version 1 always gives. What version 1 has no
    /// member for, whether a tool call can be canceled, is left out.
    pub fn of(arena: Allocator, update: types.Update, begins: bool) SayError!Update {
        return switch (update) {
            .chunk => |chunk| switch (chunk.from) {
                .user => .{ .user_message_chunk = .of(chunk) },
                .agent => .{ .agent_message_chunk = .of(chunk) },
                .thought => .{ .agent_thought_chunk = .of(chunk) },
            },
            .tool => |tool| if (!begins)
                .{ .tool_call_update = try .of(arena, tool) }
            else if (tool.title != .set)
                error.Unsayable
            else
                .{ .tool_call = try .of(arena, tool) },
            .plan => |plan| try ofPlan(plan),
            .plan_removed => |plan| .{ .plan_removed = plan },
            .info => |info| .{ .session_info_update = info },
            .usage => |usage| .{ .usage_update = try .of(usage) },
            .notice => |notice| .{ .notice = notice },
            .compaction => |compaction| if (compaction.status == .set) .{ .compaction_update = compaction } else error.Unsayable,
            .compaction_chunk => |chunk| .{ .compaction_summary_chunk = chunk },
            .subagent => |subagent| .{ .subagent_update = .of(subagent) },
            .between_sessions => |message| .{ .session_message = message },
            .between_sessions_chunk => |chunk| .{ .session_message_chunk = chunk },
            .message, .tool_chunk, .terminal, .terminal_chunk, .other => error.Unsayable,
        };
    }

    fn ofPlan(plan: types.Plan) error{Unsayable}!Update {
        const id = plan.id orelse return switch (plan.what) {
            .items => |entries| .{ .plan = .{ .entries = entries, .meta = plan.meta } },
            .markdown => error.Unsayable,
            .other => |raw| .{ .plan_update = .{ .plan = .{ .other = raw }, .meta = plan.meta } },
        };
        return .{ .plan_update = .{ .plan = switch (plan.what) {
            .items => |entries| .{ .items = .{ .plan_id = id, .entries = entries } },
            .markdown => |text| .{ .markdown = .{ .plan_id = id, .content = text.content, .path = text.path } },
            .other => |raw| .{ .other = raw },
        }, .meta = plan.meta } };
    }
};

/// A record's kind, of any.
const Kind = struct {
    session_update: []const u8,

    pub const strand = .{ .rename_all = .camel_case };
};

pub const Chunk = struct {
    content: types.Content,
    message_id: ?[]const u8 = null,
    meta: ?Raw = null,

    pub fn plain(chunk: Chunk, from: types.Speaker) types.Chunk {
        return .{ .from = from, .message_id = chunk.message_id, .content = chunk.content, .meta = chunk.meta };
    }
    pub fn of(chunk: types.Chunk) Chunk {
        return .{ .content = chunk.content, .message_id = chunk.message_id, .meta = chunk.meta };
    }
    pub const strand = plain_names;
};

/// A tool call, or what changed of one: null says nothing of a member,
/// either way.
pub const Tool = struct {
    tool_call_id: []const u8,
    title: ?[]const u8 = null,
    name: ?[]const u8 = null,
    kind: ?types.ToolKind = null,
    status: ?types.ToolStatus = null,
    content: ?[]const ToolContent = null,
    locations: ?[]const types.Location = null,
    raw_input: ?Raw = null,
    raw_output: ?Raw = null,
    meta: ?Raw = null,

    pub fn plain(tool: Tool, arena: Allocator) Allocator.Error!types.Tool {
        return .{
            .id = tool.tool_call_id,
            .title = patchOf([]const u8, tool.title),
            .name = patchOf([]const u8, tool.name),
            .kind = patchOf(types.ToolKind, tool.kind),
            .status = patchOf(types.ToolStatus, tool.status),
            .content = if (tool.content) |content| .{ .set = try contentsOf(arena, content) } else .keep,
            .locations = patchOf([]const types.Location, tool.locations),
            .raw_input = tool.raw_input,
            .raw_output = tool.raw_output,
            .meta = tool.meta,
        };
    }
    /// A list cleared is one that is empty.
    pub fn of(arena: Allocator, tool: types.Tool) SayError!Tool {
        return .{
            .tool_call_id = tool.id,
            .title = try unpatched([]const u8, tool.title),
            .name = try unpatched([]const u8, tool.name),
            .kind = try unpatched(types.ToolKind, tool.kind),
            .status = try unpatched(types.ToolStatus, tool.status),
            .content = switch (tool.content) {
                .keep => null,
                .clear => &.{},
                .set => |content| try wireContents(arena, content),
            },
            .locations = switch (tool.locations) {
                .keep => null,
                .clear => &.{},
                .set => |locations| locations,
            },
            .raw_input = tool.raw_input,
            .raw_output = tool.raw_output,
            .meta = tool.meta,
        };
    }
    pub const strand = plain_names;
};

fn patchOf(comptime T: type, value: ?T) Patch(T) {
    return if (value) |new| .{ .set = new } else .keep;
}

fn unpatched(comptime T: type, patch: Patch(T)) error{Unsayable}!?T {
    return switch (patch) {
        .keep => null,
        .clear => error.Unsayable,
        .set => |new| new,
    };
}

pub const ToolContent = union(enum) {
    content: types.ToolContent.Block,
    diff: types.Diff.Texts,
    terminal: types.ToolContent.TerminalRef,
    session: types.ToolContent.SessionRef,
    other: Raw,

    pub fn plain(content: ToolContent) types.ToolContent {
        return switch (content) {
            .content => |block| .{ .content = block },
            .diff => |diff| .{ .diff = .{ .texts = diff } },
            .terminal => |terminal| .{ .terminal = terminal },
            .session => |session| .{ .session = session },
            .other => |raw| .{ .other = raw },
        };
    }
    /// `Unsayable` for a diff in version 2's form.
    pub fn of(content: types.ToolContent) error{Unsayable}!ToolContent {
        return switch (content) {
            .content => |block| .{ .content = block },
            .diff => |diff| switch (diff) {
                .texts => |texts| .{ .diff = texts },
                .changes => error.Unsayable,
            },
            .terminal => |terminal| .{ .terminal = terminal },
            .session => |session| .{ .session = session },
            .other => |raw| .{ .other = raw },
        };
    }
    pub const strand = .{ .tag = "type", .other = "other" };
};

fn contentsOf(arena: Allocator, contents: []const ToolContent) Allocator.Error![]const types.ToolContent {
    const out = try arena.alloc(types.ToolContent, contents.len);
    for (out, contents) |*to, from| to.* = from.plain();
    return out;
}

fn wireContents(arena: Allocator, contents: []const types.ToolContent) SayError![]const ToolContent {
    const out = try arena.alloc(ToolContent, contents.len);
    for (out, contents) |*to, from| to.* = try .of(from);
    return out;
}

/// The one plan of a session without named ones, whole.
pub const Entries = struct {
    entries: []const types.PlanEntry,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Plan = struct {
    plan: Body,
    meta: ?Raw = null,

    pub const Body = union(enum) {
        items: Items,
        markdown: Markdown,
        other: Raw,

        pub const strand = .{ .tag = "type", .other = "other" };
    };
    pub const Items = struct {
        plan_id: []const u8,
        entries: []const types.PlanEntry,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const Markdown = struct {
        plan_id: []const u8,
        content: []const u8,
        path: ?[]const u8 = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    /// What every type of plan has.
    const Named = struct {
        plan_id: []const u8,

        pub const strand = .{ .rename_all = .camel_case };
    };

    pub fn plain(plan: Plan, arena: Allocator, limits: Limits) ReadError!types.Plan {
        return switch (plan.plan) {
            .items => |items| .{ .id = items.plan_id, .what = .{ .items = items.entries }, .meta = plan.meta orelse items.meta },
            .markdown => |text| .{ .id = text.plan_id, .what = .{ .markdown = .{ .content = text.content, .path = text.path } }, .meta = plan.meta orelse text.meta },
            .other => |raw| .{ .id = (try read(Named, arena, raw.bytes, limits)).plan_id, .what = .{ .other = raw }, .meta = plan.meta },
        };
    }
    pub const strand = plain_names;
};

pub const Commands = struct {
    available_commands: []const Command,
    meta: ?Raw = null,

    pub fn plain(now: Commands, arena: Allocator) Allocator.Error![]const types.Command {
        const out = try arena.alloc(types.Command, now.available_commands.len);
        for (out, now.available_commands) |*to, from| to.* = from.plain();
        return out;
    }
    pub fn of(arena: Allocator, commands: []const types.Command) Allocator.Error!Commands {
        const out = try arena.alloc(Command, commands.len);
        for (out, commands) |*to, from| to.* = .of(from);
        return .{ .available_commands = out };
    }
    pub const strand = plain_names;
};

pub const ModeNow = struct {
    current_mode_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Usage = struct {
    used: u64,
    size: u64,
    cost: Patch(types.Cost) = .keep,
    meta: ?Raw = null,

    pub fn plain(usage: Usage) types.Usage {
        return .{ .used = .{ .set = usage.used }, .size = .{ .set = usage.size }, .cost = usage.cost, .meta = usage.meta };
    }
    pub fn of(usage: types.Usage) error{Unsayable}!Usage {
        if (usage.used != .set or usage.size != .set) return error.Unsayable;
        return .{ .used = usage.used.set, .size = usage.size.set, .cost = usage.cost, .meta = usage.meta };
    }
    pub const strand = .{ .fields = .{
        .cost = .{ .omit_if = Patch(types.Cost).kept },
        .meta = .{ .name = "_meta" },
    } };
};

pub const Subagent = struct {
    session_id: []const u8,
    title: Patch([]const u8) = .keep,
    description: Patch([]const u8) = .keep,
    capabilities: Patch(Can) = .keep,
    state: Patch(Raw) = .keep,
    cwd: Patch([]const u8) = .keep,
    additional_directories: Patch([]const []const u8) = .keep,
    meta: ?Raw = null,

    pub const Can = struct {
        cancel: ?Done = null,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };

    pub fn plain(subagent: Subagent) types.Subagent {
        return .{
            .session_id = subagent.session_id,
            .title = subagent.title,
            .description = subagent.description,
            .can_cancel = switch (subagent.capabilities) {
                .keep => .keep,
                .clear => .clear,
                .set => |can| .{ .set = can.cancel != null },
            },
            .state = subagent.state,
            .cwd = subagent.cwd,
            .additional_directories = subagent.additional_directories,
            .meta = subagent.meta,
        };
    }
    pub fn of(subagent: types.Subagent) Subagent {
        return .{
            .session_id = subagent.session_id,
            .title = subagent.title,
            .description = subagent.description,
            .capabilities = switch (subagent.can_cancel) {
                .keep => .keep,
                .clear => .clear,
                .set => |can| .{ .set = .{ .cancel = if (can) .{} else null } },
            },
            .state = subagent.state,
            .cwd = subagent.cwd,
            .additional_directories = subagent.additional_directories,
            .meta = subagent.meta,
        };
    }
    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .title = .{ .omit_if = Patch([]const u8).kept },
        .description = .{ .omit_if = Patch([]const u8).kept },
        .capabilities = .{ .omit_if = Patch(Can).kept },
        .state = .{ .omit_if = Patch(Raw).kept },
        .cwd = .{ .omit_if = Patch([]const u8).kept },
        .additional_directories = .{ .omit_if = Patch([]const []const u8).kept },
        .meta = .{ .name = "_meta" },
    } };
};

// Asking the client.

pub const AskPermission = struct {
    session_id: []const u8,
    tool_call: Tool,
    options: []const types.Option,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Decided = struct {
    outcome: Outcome,
    meta: ?Raw = null,

    /// Closed: a decision that is not known is none.
    pub const Outcome = union(enum) {
        cancelled,
        selected: Selected,

        pub const strand = .{ .tag = "outcome" };
    };
    pub const Selected = struct {
        option_id: []const u8,
        meta: ?Raw = null,

        pub const strand = plain_names;
    };
    pub const strand = plain_names;
};

pub const Elicit = struct {
    mode: []const u8,
    message: []const u8,
    session_id: ?[]const u8 = null,
    tool_call_id: ?[]const u8 = null,
    request_id: ?RequestId = null,
    requested_schema: ?Raw = null,
    elicitation_id: ?[]const u8 = null,
    url: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const RequestId = struct {
        id: jsonrpc.Id,

        pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!RequestId {
            return .{ .id = try fields.Id.decode(access) };
        }
        pub fn strandSerialize(request: RequestId, access: anytype) @TypeOf(access.*).Error!void {
            try fields.Id.encode(request.id, access);
        }
    };

    pub fn plain(asked: Elicit) error{Malformed}!types.Elicit {
        return .{
            .message = asked.message,
            .scope = if (asked.session_id) |session_id|
                .{ .session = .{ .session_id = session_id, .tool_call_id = asked.tool_call_id } }
            else if (asked.request_id) |request|
                .{ .request = request.id }
            else
                return error.Malformed,
            .what = if (std.mem.eql(u8, asked.mode, "form"))
                .{ .form = asked.requested_schema orelse return error.Malformed }
            else if (std.mem.eql(u8, asked.mode, "url"))
                .{ .url = .{ .id = asked.elicitation_id orelse return error.Malformed, .url = asked.url orelse return error.Malformed } }
            else
                .{ .other = asked.mode },
            .meta = asked.meta,
        };
    }
    /// `Unsayable` for a mode given by its name alone.
    pub fn of(asked: types.Elicit) error{Unsayable}!Elicit {
        var out: Elicit = switch (asked.what) {
            .form => |schema| .{ .mode = "form", .message = asked.message, .requested_schema = schema },
            .url => |url| .{ .mode = "url", .message = asked.message, .elicitation_id = url.id, .url = url.url },
            .other => return error.Unsayable,
        };
        out.meta = asked.meta;
        switch (asked.scope) {
            .session => |session| {
                out.session_id = session.session_id;
                out.tool_call_id = session.tool_call_id;
            },
            .request => |id| out.request_id = .{ .id = id },
        }
        return out;
    }
    pub const strand = plain_names;
};

pub const Elicited = struct {
    action: Action,
    /// What the form was filled with; said of `accept` alone.
    content: ?Raw = null,
    meta: ?Raw = null,

    pub const Action = union(enum) {
        accept,
        decline,
        cancel,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Action).word;
        pub const strandDeserialize = fields.Words(Action).read;
        pub const strandSerialize = fields.Words(Action).write;
    };
    pub const strand = plain_names;
};

pub const ElicitComplete = struct {
    elicitation_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// `line` counts from 1; `limit` is a number of lines.
pub const ReadFile = struct {
    session_id: []const u8,
    path: []const u8,
    line: ?u32 = null,
    limit: ?u32 = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const FileText = struct {
    content: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const WriteFile = struct {
    session_id: []const u8,
    path: []const u8,
    content: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

/// The variables may be credentials: `format` writes the command alone.
pub const CreateTerminal = struct {
    session_id: []const u8,
    command: []const u8,
    args: ?[]const []const u8 = null,
    env: ?[]const types.Pair = null,
    cwd: ?[]const u8 = null,
    /// The bytes of output to keep, the latest of them.
    output_byte_limit: ?u64 = null,
    meta: ?Raw = null,

    pub fn format(asked: CreateTerminal, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{q}", .{asked.command});
    }
    pub const strand = plain_names;
};

pub const TerminalCreated = struct {
    terminal_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const OfTerminal = struct {
    session_id: []const u8,
    terminal_id: []const u8,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const TerminalOutput = struct {
    output: []const u8,
    truncated: bool,
    /// Null while it runs.
    exit_status: ?Exit = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};

pub const Exit = struct {
    exit_code: ?u32 = null,
    signal: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain_names;
};
