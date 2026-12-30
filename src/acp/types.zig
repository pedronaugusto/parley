//! The Agent Client Protocol's data, one shape over its versions.
//!
//! Where two versions say one thing under two names, the later name is used
//! here, and the version's own file reads its own spelling; where they say
//! different things, the type has both. Sets of words are open: a word the
//! protocol does not have yet is kept as `unknown`. A union with a kind the
//! protocol does not have yet keeps the whole record, or its kind where the
//! bytes are held beside it. A kind that is known with a body that does not
//! read is an error, and never taken for an unknown one.
//!
//! A member the protocol's schema marks as one to do without (`marks`) is no
//! such error: it is read as if it had been left out, or without the items
//! that do not read, and `Skipped` has its name.
//!
//! Dates, paths and URLs are text as it came, and are not checked.
const std = @import("std");
const strand = @import("strand");
const mcp = @import("../types.zig");
const fields = @import("fields.zig");

const jsonrpc = strand.jsonrpc;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// One JSON value, as it came.
pub const Raw = strand.json.Raw;

/// What a reading passed over, by name.
pub const Skipped = fields.Skipped;

/// A field of an update: left out, cleared (`null`), or given.
pub fn Patch(comptime T: type) type {
    return union(enum) {
        /// Left out: what was there stays.
        keep,
        /// Null: what was there goes.
        clear,
        set: T,

        const Self = @This();

        /// `old` with the patch on it.
        pub fn over(patch: Self, old: ?T) ?T {
            return switch (patch) {
                .keep => old,
                .clear => null,
                .set => |new| new,
            };
        }
        /// Whether nothing is said, and the field is left out where it is
        /// written: its `omit_if`.
        pub fn kept(patch: Self) bool {
            return patch == .keep;
        }

        pub const strand_nullable = true;
        pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Self {
            const given = try access.read(?T);
            return if (given) |new| .{ .set = new } else .clear;
        }
        pub fn strandSerialize(patch: Self, access: anytype) @TypeOf(access.*).Error!void {
            const given: ?T = switch (patch) {
                .keep, .clear => null,
                .set => |new| new,
            };
            try access.write(given);
        }
    };
}

/// The versions of the protocol parley knows.
pub const Version = enum(u16) { v1 = 1, v2 = 2 };

/// A client or an agent, by name.
pub const Implementation = struct {
    name: []const u8,
    version: []const u8,
    title: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const marks = .{ .title = .left_out };
    pub const strand = plain;
};

/// How most of the protocol's records are spelled: camelCase, and `_meta`.
const plain = .{ .rename_all = .camel_case, .fields = .{ .meta = fields.meta } };

// Content.

/// A block of a prompt, a message or a tool's output.
pub const Content = union(enum) {
    text: Text,
    image: Media,
    audio: Media,
    resource_link: Link,
    resource: Embedded,
    /// A type of block this package does not know, whole.
    other: Raw,

    pub const strand = .{ .tag = "type", .other = "other" };
};

pub const Text = struct {
    text: []const u8,
    annotations: ?Annotations = null,
    meta: ?Raw = null,

    pub const marks = .{ .annotations = .left_out };
    pub const strand = plain;
};

/// An image or a sound; `data` is base64.
pub const Media = struct {
    data: []const u8,
    mime_type: []const u8,
    /// Where an image is from; the protocol has none for a sound.
    uri: ?[]const u8 = null,
    annotations: ?Annotations = null,
    meta: ?Raw = null,

    pub const marks = .{ .uri = .left_out, .annotations = .left_out };
    pub const strand = plain;
};

/// A resource named, and not sent.
pub const Link = struct {
    name: []const u8,
    uri: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    icons: ?[]const Icon = null,
    mime_type: ?[]const u8 = null,
    size: ?i64 = null,
    annotations: ?Annotations = null,
    meta: ?Raw = null,

    pub const marks = .{ .title = .left_out, .description = .left_out, .mime_type = .left_out, .size = .left_out, .annotations = .left_out };
    pub const strand = plain;
};

/// A resource sent whole.
pub const Embedded = struct {
    resource: Resource,
    annotations: ?Annotations = null,
    meta: ?Raw = null,

    pub const marks = .{ .annotations = .left_out };
    pub const strand = .{ .fields = .{
        .resource = .{ .validate = Resource.isGiven },
        .meta = fields.meta,
    } };
};

/// A resource's contents: `text`, or `blob` in base64. One of them is there.
pub const Resource = struct {
    uri: []const u8,
    mime_type: ?[]const u8 = null,
    text: ?[]const u8 = null,
    blob: ?[]const u8 = null,
    meta: ?Raw = null,

    /// The text, or the bytes the blob stands for, on `arena`.
    /// `InvalidContents`: neither is there, or the blob is not base64.
    pub fn bytes(resource: Resource, arena: Allocator) mcp.ContentsError![]const u8 {
        return mcp.contentsBytes(arena, resource.text, resource.blob);
    }
    /// Whether there are any contents: a resource without is not read, and
    /// not written.
    pub fn isGiven(resource: Resource) bool {
        return resource.text != null or resource.blob != null;
    }

    pub const marks = .{ .mime_type = .left_out };
    pub const strand = plain;
};

pub const Annotations = struct {
    audience: ?[]const Role = null,
    last_modified: ?[]const u8 = null,
    priority: ?f64 = null,
    meta: ?Raw = null,

    pub const marks = .{ .audience = .items, .last_modified = .left_out, .priority = .left_out };
    pub const strand = plain;
};

pub const Role = union(enum) {
    user,
    assistant,
    unknown: []const u8,

    /// The word as the wire has it.
    pub const word = fields.Words(Role).word;
    pub const strandDeserialize = fields.Words(Role).read;
    pub const strandSerialize = fields.Words(Role).write;
};

pub const Icon = struct {
    src: []const u8,
    mime_type: ?[]const u8 = null,
    sizes: ?[]const []const u8 = null,
    theme: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain;
};

// Tools.

/// A tool call, or what changed of one: the first with an id begins it, and
/// a later one patches it.
pub const Tool = struct {
    id: []const u8,
    title: Patch([]const u8) = .keep,
    /// The tool's own name, where `title` is for a person.
    name: Patch([]const u8) = .keep,
    kind: Patch(ToolKind) = .keep,
    status: Patch(ToolStatus) = .keep,
    /// The whole of it, in place of what was there.
    content: Patch([]const ToolContent) = .keep,
    locations: Patch([]const Location) = .keep,
    raw_input: ?Raw = null,
    raw_output: ?Raw = null,
    /// Whether the client may cancel this call alone. It is not sent in
    /// version 1, which has no member for it.
    can_cancel: Patch(bool) = .keep,
    meta: ?Raw = null,
};

pub const ToolKind = union(enum) {
    read,
    edit,
    delete,
    move,
    search,
    execute,
    think,
    fetch,
    switch_mode,
    /// The protocol's own word for a tool of no other kind.
    other,
    unknown: []const u8,

    /// The word as the wire has it.
    pub const word = fields.Words(ToolKind).word;
    pub const strandDeserialize = fields.Words(ToolKind).read;
    pub const strandSerialize = fields.Words(ToolKind).write;
};

pub const ToolStatus = union(enum) {
    pending,
    in_progress,
    paused,
    completed,
    failed,
    cancelled,
    unknown: []const u8,

    /// The word as the wire has it.
    pub const word = fields.Words(ToolStatus).word;
    pub const strandDeserialize = fields.Words(ToolStatus).read;
    pub const strandSerialize = fields.Words(ToolStatus).write;
};

/// What a tool call shows.
pub const ToolContent = union(enum) {
    content: Block,
    diff: Diff,
    /// A terminal's output, live.
    terminal: TerminalRef,
    /// Another session, which the call started or works on.
    session: SessionRef,
    /// A type this package does not know, whole.
    other: Raw,

    pub const Block = struct {
        content: Content,
        meta: ?Raw = null,

        pub const strand = plain;
    };
    pub const TerminalRef = struct {
        terminal_id: []const u8,
        meta: ?Raw = null,

        pub const strand = plain;
    };
    pub const SessionRef = struct {
        session_id: []const u8,
        meta: ?Raw = null,

        pub const strand = plain;
    };
};

/// A file's two texts, as version 1 has it, or a list of changes, as version
/// 2 does.
pub const Diff = union(enum) {
    texts: Texts,
    changes: Changes,

    /// One file before and after; no `old_text` for a new one.
    pub const Texts = struct {
        path: []const u8,
        old_text: ?[]const u8 = null,
        new_text: []const u8,
        meta: ?Raw = null,

        pub const marks = .{ .old_text = .left_out };
        pub const strand = plain;
    };
    pub const Changes = struct {
        changes: []const Change,
        patch: ?Patched = null,
        meta: ?Raw = null,

        pub const strand = plain;
    };
};

/// One file's change. `operation` as it came: add, delete, modify, move,
/// copy, or a later word; `old_path` where it has two.
pub const Change = struct {
    operation: []const u8,
    path: ?[]const u8 = null,
    old_path: ?[]const u8 = null,
    file_type: ?[]const u8 = null,
    mime_type: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain;
};

/// The changes as one text, in the format it names (`git_patch`).
pub const Patched = struct {
    format: []const u8,
    text: []const u8,
    meta: ?Raw = null,

    pub const strand = plain;
};

/// A place in a file; lines count from 1.
pub const Location = struct {
    path: []const u8,
    line: ?u32 = null,
    meta: ?Raw = null,

    pub const marks = .{ .line = .left_out };
    pub const strand = plain;
};

/// One of the answers a permission request offers.
pub const Option = struct {
    id: []const u8,
    name: []const u8,
    kind: Kind,
    meta: ?Raw = null,

    /// What choosing it means. An `unknown` one allows nothing.
    pub const Kind = union(enum) {
        allow_once,
        allow_always,
        reject_once,
        reject_always,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Kind).word;
        pub const strandDeserialize = fields.Words(Kind).read;
        pub const strandSerialize = fields.Words(Kind).write;
    };
    pub const strand = .{ .fields = .{ .id = .{ .name = "optionId" }, .meta = fields.meta } };
};

// What a session tells.

/// One thing an agent says in a session.
pub const Update = union(enum) {
    /// A whole message, or what changed of one.
    message: Message,
    /// A piece of a message, after the pieces before it.
    chunk: Chunk,
    tool: Tool,
    /// One more piece of a tool call's content.
    tool_chunk: ToolChunk,
    plan: Plan,
    plan_removed: PlanRemoved,
    info: Info,
    usage: Usage,
    notice: Notice,
    compaction: Compaction,
    compaction_chunk: CompactionChunk,
    /// A terminal of the agent's own, to show.
    terminal: Terminal,
    terminal_chunk: TerminalChunk,
    subagent: Subagent,
    /// A message between two sessions, as one of them has it.
    between_sessions: SessionMessage,
    between_sessions_chunk: SessionMessageChunk,
    /// A kind this package does not know, by its name; the bytes it came in
    /// have the rest.
    other: []const u8,
};

/// Whose words a message is. A `thought` is the agent's, before it answers.
pub const Speaker = enum { user, agent, thought };

pub const Chunk = struct {
    from: Speaker,
    /// Pieces with one id are one message. Version 1 may leave it out.
    message_id: ?[]const u8 = null,
    content: Content,
    meta: ?Raw = null,
};

pub const Message = struct {
    from: Speaker,
    message_id: []const u8,
    content: Patch([]const Content) = .keep,
    meta: ?Raw = null,
};

pub const ToolChunk = struct {
    /// The tool call's.
    id: []const u8,
    content: ToolContent,
    meta: ?Raw = null,
};

/// A plan, whole: it takes the place of the one with its id.
pub const Plan = struct {
    /// Null for the one plan a version 1 session has without a name.
    id: ?[]const u8 = null,
    what: What,
    /// The `_meta` of the update it came in.
    meta: ?Raw = null,
    /// The plan's own `_meta`, inside the update's. A plan without an id has
    /// the update's alone, and one of a type not known has its own in its
    /// bytes.
    own_meta: ?Raw = null,

    pub const What = union(enum) {
        items: []const PlanEntry,
        markdown: Markdown,
        /// A type of plan this package does not know, whole.
        other: Raw,
    };
    pub const Markdown = struct {
        content: []const u8,
        /// The file it is in.
        path: ?[]const u8 = null,
    };
};

pub const PlanEntry = struct {
    content: []const u8,
    priority: Priority,
    status: Status,
    meta: ?Raw = null,

    pub const Priority = union(enum) {
        high,
        medium,
        low,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Priority).word;
        pub const strandDeserialize = fields.Words(Priority).read;
        pub const strandSerialize = fields.Words(Priority).write;
    };
    pub const Status = union(enum) {
        pending,
        in_progress,
        completed,
        cancelled,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Status).word;
        pub const strandDeserialize = fields.Words(Status).read;
        pub const strandSerialize = fields.Words(Status).write;
    };
    pub const strand = plain;
};

pub const PlanRemoved = struct {
    id: []const u8,
    meta: ?Raw = null,

    pub const strand = .{ .fields = .{ .id = .{ .name = "planId" }, .meta = fields.meta } };
};

/// A session's title and the time of its last activity.
pub const Info = struct {
    title: Patch([]const u8) = .keep,
    updated_at: Patch([]const u8) = .keep,
    meta: ?Raw = null,

    pub const marks = .{ .title = .left_out, .updated_at = .left_out };
    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .title = .{ .omit_if = Patch([]const u8).kept },
        .updated_at = .{ .omit_if = Patch([]const u8).kept },
        .meta = fields.meta,
    } };
};

/// The tokens in the session's context, how many it can hold, and what the
/// session cost so far. Version 1 always gives `used` and `size`.
pub const Usage = struct {
    used: Patch(u64) = .keep,
    size: Patch(u64) = .keep,
    cost: Patch(Cost) = .keep,
    meta: ?Raw = null,

    pub const strand = .{ .fields = .{
        .used = .{ .omit_if = Patch(u64).kept },
        .size = .{ .omit_if = Patch(u64).kept },
        .cost = .{ .omit_if = Patch(Cost).kept },
        .meta = fields.meta,
    } };
};

/// `currency` is an ISO 4217 code, or a unit of the agent's own (`credits`).
pub const Cost = struct {
    amount: f64,
    currency: []const u8,
    meta: ?Raw = null,

    pub const strand = plain;
};

/// Something for the person to know that is no part of the conversation.
pub const Notice = struct {
    severity: Severity,
    title: []const u8,
    description: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const Severity = union(enum) {
        info,
        warning,
        @"error",
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Severity).word;
        pub const strandDeserialize = fields.Words(Severity).read;
        pub const strandSerialize = fields.Words(Severity).write;
    };
    pub const marks = .{ .description = .left_out };
    pub const strand = plain;
};

/// The agent put a summary in the place of its context, or is at it. Version
/// 1 always gives `status`.
pub const Compaction = struct {
    id: []const u8,
    status: Patch(Status) = .keep,
    summary: Patch([]const Content) = .keep,
    /// What went wrong, for a person.
    failure: Patch([]const u8) = .keep,
    meta: ?Raw = null,

    pub const Status = union(enum) {
        in_progress,
        completed,
        failed,
        cancelled,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(Status).word;
        pub const strandDeserialize = fields.Words(Status).read;
        pub const strandSerialize = fields.Words(Status).write;
    };
    pub const marks = .{ .summary = .items, .failure = .left_out };
    pub const strand = .{ .fields = .{
        .id = .{ .name = "compactionId" },
        .status = .{ .omit_if = Patch(Status).kept },
        .summary = .{ .omit_if = Patch([]const Content).kept },
        .failure = .{ .name = "error", .omit_if = Patch([]const u8).kept },
        .meta = fields.meta,
    } };
};

/// One more piece of a compaction's summary.
pub const CompactionChunk = struct {
    id: []const u8,
    content: Content,
    meta: ?Raw = null,

    pub const strand = .{ .fields = .{ .id = .{ .name = "compactionId" }, .meta = fields.meta } };
};

/// A terminal of the agent's own; version 2 alone shows one.
pub const Terminal = struct {
    id: []const u8,
    command: Patch([]const u8) = .keep,
    cwd: Patch([]const u8) = .keep,
    /// All it wrote so far, in base64.
    output: Patch([]const u8) = .keep,
    exit: Patch(Exit) = .keep,
    size: Patch(Size) = .keep,
    can_cancel: Patch(bool) = .keep,
    meta: ?Raw = null,

    pub const Size = struct { cols: u16, rows: u16 };
};

/// How a program ended: its code, or the signal that ended it.
pub const Exit = struct {
    code: ?i64 = null,
    signal: ?[]const u8 = null,
};

pub const TerminalChunk = struct {
    id: []const u8,
    /// Base64, as it came.
    data: []const u8,
    meta: ?Raw = null,

    pub const strand = .{ .fields = .{ .id = .{ .name = "terminalId" }, .meta = fields.meta } };
};

/// A session this one started, or what changed of it.
pub const Subagent = struct {
    session_id: []const u8,
    title: Patch([]const u8) = .keep,
    description: Patch([]const u8) = .keep,
    capabilities: Patch(Can) = .keep,
    /// What it is doing, as the agent wrote it: an object.
    state: Patch(Raw) = .keep,
    cwd: Patch([]const u8) = .keep,
    additional_directories: Patch([]const []const u8) = .keep,
    meta: ?Raw = null,

    /// What a client may do with it.
    pub const Can = struct {
        /// Cancel it, where this is there.
        cancel: ?Capability = null,
        meta: ?Raw = null,

        pub const marks = .{ .cancel = .left_out };
        pub const strand = plain;
    };

    /// Whether the client may cancel it.
    pub fn canCancel(subagent: Subagent) Patch(bool) {
        return switch (subagent.capabilities) {
            .keep => .keep,
            .clear => .clear,
            .set => |can| .{ .set = can.cancel != null },
        };
    }
    /// Whether the state is an object, or is not given.
    pub fn isState(state: Patch(Raw)) bool {
        return state != .set or fields.isObject(state.set);
    }

    pub const marks = .{ .title = .left_out, .description = .left_out, .capabilities = .left_out, .state = .object };
    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .title = .{ .omit_if = Patch([]const u8).kept },
        .description = .{ .omit_if = Patch([]const u8).kept },
        .capabilities = .{ .omit_if = Patch(Can).kept },
        .state = .{ .omit_if = Patch(Raw).kept, .validate = isState },
        .cwd = .{ .omit_if = Patch([]const u8).kept },
        .additional_directories = .{ .omit_if = Patch([]const []const u8).kept },
        .meta = fields.meta,
    } };
};

/// A capability that is there: nothing but `_meta`.
pub const Capability = struct {
    meta: ?Raw = null,

    pub const strand = plain;
};

/// A message from one session to another, or what changed of one. In the
/// sender's session `recipient_message_id` names the other view of it, and
/// in the recipient's `sender_message_id` does.
pub const SessionMessage = struct {
    message_id: []const u8,
    sender_session_id: Patch([]const u8) = .keep,
    recipient_session_id: Patch([]const u8) = .keep,
    sender_message_id: Patch([]const u8) = .keep,
    recipient_message_id: Patch([]const u8) = .keep,
    content: Patch([]const Content) = .keep,
    meta: ?Raw = null,

    pub const marks = .{ .sender_session_id = .left_out, .recipient_session_id = .left_out, .sender_message_id = .left_out, .recipient_message_id = .left_out, .content = .items };
    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .sender_session_id = .{ .omit_if = Patch([]const u8).kept },
        .recipient_session_id = .{ .omit_if = Patch([]const u8).kept },
        .sender_message_id = .{ .omit_if = Patch([]const u8).kept },
        .recipient_message_id = .{ .omit_if = Patch([]const u8).kept },
        .content = .{ .omit_if = Patch([]const Content).kept },
        .meta = fields.meta,
    } };
};

/// One more piece of a message between sessions.
pub const SessionMessageChunk = struct {
    id: []const u8,
    content: Content,
    meta: ?Raw = null,

    pub const strand = .{ .fields = .{ .id = .{ .name = "messageId" }, .meta = fields.meta } };
};

/// Work that goes on while a session is idle (version 2).
pub const Background = union(enum) {
    terminal: ToolContent.TerminalRef,
    tool_call: ToolRef,
    subagent: ToolContent.SessionRef,
    /// A type this package does not know, whole.
    other: Raw,

    pub const ToolRef = struct {
        tool_call_id: []const u8,
        meta: ?Raw = null,

        pub const strand = plain;
    };
};

/// Why the agent stopped.
pub const Stop = union(enum) {
    end_turn,
    max_tokens,
    max_turn_requests,
    refusal,
    cancelled,
    /// An error, and what the agent said of it.
    failed: ?Failure,
    /// It gave no reason.
    unsaid,
    unknown: []const u8,
};

/// An error, as JSON-RPC has one.
pub const Failure = struct {
    code: jsonrpc.Code,
    message: []const u8,
    data: ?Raw = null,

    pub const marks = .{ .data = .left_out };
    pub const strand = .{ .fields = .{ .code = .{ .codec = fields.Code } } };
};

// Settings and commands.

/// What a session is set to, and the commands it takes.
pub const Settings = struct {
    settings: []const Setting = &.{},
    commands: []const Command = &.{},
};

/// A setting of a session: its model, its mode, its effort.
pub const Setting = struct {
    id: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    category: ?Category = null,
    value: Now,
    meta: ?Raw = null,

    /// What it is set to, and what it can be.
    pub const Now = union(enum) {
        choice: Choices,
        toggle: bool,
        /// A type of setting this package does not know, the whole setting.
        other: Raw,
    };
    pub const Choices = struct {
        current: []const u8,
        /// Choices in no group are in one without an id or a name.
        groups: []const Group,
    };
};

/// What a setting is about, for a screen to put it in its place.
pub const Category = union(enum) {
    mode,
    model,
    model_config,
    speed,
    thought_level,
    unknown: []const u8,

    /// The word as the wire has it.
    pub const word = fields.Words(Category).word;
    pub const strandDeserialize = fields.Words(Category).read;
    pub const strandSerialize = fields.Words(Category).write;
};

pub const Group = struct {
    id: ?[]const u8 = null,
    name: ?[]const u8 = null,
    choices: []const Choice,
    meta: ?Raw = null,
};

pub const Choice = struct {
    value: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const marks = .{ .description = .left_out };
    pub const strand = plain;
};

/// A setting and the value to give it.
pub const Chosen = struct {
    id: []const u8,
    value: Value,
    meta: ?Raw = null,
};

pub const Value = union(enum) {
    /// One of a setting's choices, by its `Choice.value`.
    choice: []const u8,
    toggle: bool,

    pub fn strandDeserialize(access: anytype) @TypeOf(access.*).Error!Value {
        return switch (try access.peek()) {
            .text => .{ .choice = try access.read([]const u8) },
            .boolean => .{ .toggle = try access.read(bool) },
            else => error.UnexpectedType,
        };
    }
    pub fn strandSerialize(value: Value, access: anytype) @TypeOf(access.*).Error!void {
        switch (value) {
            .choice => |text| try access.write(text),
            .toggle => |on| try access.write(on),
        }
    }
};

/// A slash command.
pub const Command = struct {
    name: []const u8,
    description: []const u8,
    /// The words it takes after it; null where it takes none.
    input: ?Input = null,
    meta: ?Raw = null,

    pub const Input = struct {
        /// What to write there, shown until something is.
        hint: []const u8,
        meta: ?Raw = null,

        pub const strand = plain;
    };
    pub const marks = .{ .input = .left_out };
    pub const strand = plain;
};

/// What a permission request is about to run (version 2).
pub const Execution = struct {
    command: []const u8,
    cwd: []const u8,
    tool_call_id: ?[]const u8 = null,
    terminal_id: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const strand = plain;
};

// Opening a session.

/// Instructions beside the agent's own, or in their place.
pub const SystemPrompt = struct {
    mode: Mode,
    content: []const Content,
    meta: ?Raw = null,

    /// Closed: an agent refuses a mode it does not know, and never takes it
    /// for one it does.
    pub const Mode = enum { append, override };
    pub const strand = plain;
};

/// A name and its value: a variable of an environment, or a header. The value
/// may be a credential, so `format` writes the name alone.
pub const Pair = struct {
    name: []const u8,
    value: []const u8,
    meta: ?Raw = null,

    pub const strand = plain;
    pub fn format(pair: Pair, w: *Writer) Writer.Error!void {
        try w.print("{q}", .{pair.name});
    }
};

/// An MCP server for the agent to use. What it is started with may hold
/// credentials, in its arguments and URL too: `format` writes its kind and
/// its name.
pub const McpServer = union(enum) {
    stdio: Program,
    http: Remote,
    /// Version 1 alone has it.
    sse: Remote,

    pub const Program = struct {
        name: []const u8,
        command: []const u8,
        args: []const []const u8 = &.{},
        env: []const Pair = &.{},
        meta: ?Raw = null,
    };
    pub const Remote = struct {
        name: []const u8,
        url: []const u8,
        headers: []const Pair = &.{},
        meta: ?Raw = null,
    };

    pub fn format(server: McpServer, w: *Writer) Writer.Error!void {
        const name = switch (server) {
            .stdio => |program| program.name,
            .http, .sse => |remote| remote.name,
        };
        try w.print("{t} {q}", .{ server, name });
    }
};

/// A session as an agent lists it.
pub const Listed = struct {
    id: []const u8,
    cwd: []const u8,
    additional_directories: []const []const u8 = &.{},
    title: ?[]const u8 = null,
    updated_at: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const marks = .{ .additional_directories = .items, .title = .left_out, .updated_at = .left_out };
    pub const strand = .{ .rename_all = .camel_case, .fields = .{
        .id = .{ .name = "sessionId" },
        .additional_directories = .{ .codec = fields.List([]const u8), .omit_if = fields.List([]const u8).none },
        .meta = fields.meta,
    } };
};

// Signing in.

/// A way to sign in. A terminal's variables may be credentials: `format`
/// writes the kind and the id.
pub const SignIn = struct {
    id: []const u8,
    name: []const u8,
    description: ?[]const u8 = null,
    how: How,
    meta: ?Raw = null,

    pub const How = union(enum) {
        /// The agent sees to it when it is asked to.
        agent,
        terminal: InTerminal,
        /// A type this package does not know, the whole method.
        other: Raw,
    };
    /// The agent's own program, run in a terminal with these besides.
    pub const InTerminal = struct {
        args: []const []const u8 = &.{},
        env: []const Pair = &.{},
    };

    pub fn format(way: SignIn, w: *Writer) Writer.Error!void {
        try w.print("{t} {q}", .{ way.how, way.id });
    }
};

/// Whether the agent is signed in, and with what.
pub const Standing = struct {
    state: State,
    accounts: []const Account = &.{},
    meta: ?Raw = null,

    /// The protocol has a word `unknown` of its own, for an agent that cannot
    /// tell: it is kept as any word that is not one of the three.
    pub const State = union(enum) {
        authenticated,
        unauthenticated,
        not_required,
        unknown: []const u8,

        /// The word as the wire has it.
        pub const word = fields.Words(State).word;
        pub const strandDeserialize = fields.Words(State).read;
        pub const strandSerialize = fields.Words(State).write;
    };
    pub const marks = .{ .accounts = .items };
    pub const strand = .{ .fields = .{
        .accounts = .{ .codec = fields.List(Account), .omit_if = fields.List(Account).none },
        .meta = fields.meta,
    } };
};

pub const Account = struct {
    label: []const u8,
    description: ?[]const u8 = null,
    /// Whether the agent uses it now; null where it does not say.
    active: ?bool = null,
    name: ?[]const u8 = null,
    email: ?[]const u8 = null,
    organization: ?[]const u8 = null,
    meta: ?Raw = null,

    pub const marks = .{ .description = .left_out, .active = .left_out, .name = .left_out, .email = .left_out, .organization = .left_out };
    pub const strand = plain;
};

// Asking the person.

/// A form to fill or a URL to open, which the agent asks the person for.
pub const Elicit = struct {
    message: []const u8,
    scope: Scope,
    what: What,
    meta: ?Raw = null,

    pub const Scope = union(enum) {
        session: InSession,
        /// A request of the client's, outside a session, by its id.
        request: jsonrpc.Id,
    };
    pub const InSession = struct {
        session_id: []const u8,
        tool_call_id: ?[]const u8 = null,
    };
    pub const What = union(enum) {
        /// The form's JSON Schema, as the agent wrote it.
        form: Raw,
        url: Url,
        /// A mode this package does not know, by its name: it is not shown as
        /// one of the others.
        other: []const u8,
    };
    pub const Url = struct {
        /// Names it when the agent says it is done.
        id: []const u8,
        url: []const u8,
    };
};
