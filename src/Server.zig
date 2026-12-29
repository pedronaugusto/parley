//! The core: what a server offers, and one request answered with one reply.
//! It holds no connection: everything it knows of a caller comes with the
//! request (`Context`), so the same server answers over stdio and HTTP, in
//! the 2026-07-28 revision and, through the session layer, the ones before.
const Server = @This();

const std = @import("std");
const aegis = @import("aegis");
const strand = @import("strand");
const types = @import("types.zig");
const wire = @import("wire.zig");
const meta = @import("meta.zig");
const notice = @import("notice.zig");
const state = @import("state.zig");
const registry = @import("registry.zig");
const template = @import("template.zig");
const cursor = @import("cursor.zig");
const subscriptions = @import("subscriptions.zig");
const tasks = @import("tasks.zig");
const Call = @import("Call.zig");
const Validator = @import("Validator.zig");
const Revision = @import("revision.zig").Revision;
const Context = @import("context.zig").Context;
const Sink = @import("context.zig").Sink;
const Around = @import("around.zig").Around;

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Raw = strand.json.Raw;
const Writer = std.Io.Writer;

gpa: Allocator,
options: Options,
/// Private: seals the state a handler keeps across rounds.
sealer: state.Sealer,
/// Private: `"io.modelcontextprotocol/serverInfo":{...}`, written in every
/// 2026-07-28 result's `_meta`.
identity: []const u8,
/// Private: what the server offers, and its lists' generations.
lists: aegis.BlockingGuarded(Lists) = .init(.{}),
/// Signaled, under `lists`, when the last call holding an entry of theirs
/// ends: what a remove waiting on it wakes to.
released: aegis.Condition = .init(),
completer: ?*Completer = null,
/// The open change streams.
hub: subscriptions.Hub = .{},
/// The tasks held, when the server serves the tasks extension. Whether it
/// does is asked of `options.tasks`: reading this optional whole would copy
/// its group while rounds change it.
task_table: ?tasks.Table = null,

pub const Options = struct {
    info: types.Implementation,
    instructions: ?[]const u8 = null,
    /// How long a client may keep each list and read, and who may share it.
    cache: Cache = .{},
    /// Items per list page; null lists everything on one page.
    page_size: ?u32 = null,
    request_state: RequestState = .{},
    limits: Limits = .{},
    /// What is offered whatever is registered: a server that adds its tools
    /// later still says it has tools. Null: offered when registered.
    offers: Offers = .{},
    /// Whether a request's log lines are sent (when it asks for them); off,
    /// a session's `logging/setLevel` is a method the server does not have.
    logging: bool = true,
    /// Whether every 2026-07-28 result names the server in its `_meta`.
    identify: bool = true,
    /// Decides per request what a client may see and use. Outlives the
    /// server.
    filter: ?*Filter = null,
    /// Serve the tasks extension (`io.modelcontextprotocol/tasks`): a tool
    /// call may run as a task the client polls. Null: not served.
    tasks: ?tasks.Options = null,
    /// Steps around every request the server answers, the first outermost:
    /// what times, records, refuses or changes requests. Those that open a
    /// connection (`server/discover`, `initialize`, `ping`) pass none. Each
    /// outlives the server.
    middleware: []const *Middleware.Step = &.{},
    /// What checks, before a handler runs, the arguments of a tool whose
    /// input schema was given (`addDynamicTool`, or `ToolSpec.input_schema`
    /// stricter than the tool's type), and the content of an accepted
    /// elicitation against its requested schema:
    /// `&parley.validation.json_schema`. Outlives the server. No default:
    /// every server states its choice. Null gives up both checks: a dynamic
    /// tool's handler gets arguments no schema checked, a typed tool's only
    /// what decoding its type checks, and an elicitation's content is taken
    /// unchecked.
    validator: ?*const Validator,
};

pub const Cache = struct {
    discover: Hint = .{},
    tools: Hint = .{},
    prompts: Hint = .{},
    resources: Hint = .{},
    templates: Hint = .{},
    /// A read is about the user who made it unless said otherwise.
    read: Hint = .{ .scope = .private },

    pub const Hint = types.CacheHint;
};

pub const RequestState = struct {
    /// The sealing key; null draws one when the server starts, so state
    /// sealed by one process opens only in it.
    key: ?[32]u8 = null,
    /// How long a client may keep state it was given before it retries with
    /// it. What a session keeps while its client is asked does not expire.
    ttl: Io.Duration = .fromSeconds(10 * 60),
};

pub const Limits = struct {
    /// The longest message, either way: what a transport reads (a longer
    /// one is refused unread), and what every read of a message and of a
    /// value within it allows (`wire.limitsFor`). A result past it is not
    /// written.
    message: aegis.units.Bytes(u32) = wire.default_message,
    /// Open `subscriptions/listen` streams and legacy session streams.
    listeners: u32 = 64,
    /// Resources one stream watches.
    watched: u32 = 256,
    /// Input requests in one input-required answer.
    input_requests: u32 = 16,
    /// A handler's state, before sealing.
    state: aegis.units.Bytes(u32) = .literal("64KiB"),
    /// Rounds a task's handler may run back to back keeping state and
    /// asking for nothing.
    quiet_rounds: u8 = 8,
};

/// strand's limits for every read and write of a message and of the values
/// within it: those of `options.limits.message`.
pub fn jsonLimits(s: *const Server) strand.core.Limits {
    return wire.limitsFor(s.options.limits.message);
}

pub const Offers = struct {
    tools: ?bool = null,
    resources: ?bool = null,
    prompts: ?bool = null,
};

/// A size in memory, as strand's limits give them.
const Bytes = aegis.units.Bytes(usize);

/// A request, as a step around it sees it.
pub const Asked = struct {
    request: wire.Request,
    /// Who asked, and what they can do.
    context: *const Context,
    /// Where the request's notifications go.
    sink: Sink,
};

/// What a program puts around the requests a server answers
/// (`Options.middleware`). A step sees each request once: a retry that
/// carries input is a request of its own. `subscriptions/listen` returns
/// when its stream ends.
pub const Middleware = Around(Asked, HandleError!Reply);

/// What a server keeps by name: the four lists clients see, and the methods
/// of the program's own, which no list shows.
pub const List = enum { tools, resources, templates, prompts, methods };

/// The lists, each field named as its `List`.
const Lists = struct {
    tools: std.ArrayList(*registry.Tool) = .empty,
    resources: std.ArrayList(*registry.Resource) = .empty,
    templates: std.ArrayList(*registry.Template) = .empty,
    prompts: std.ArrayList(*registry.Prompt) = .empty,
    methods: std.ArrayList(*registry.Method) = .empty,
    /// The extensions declared, each name and settings on the server's gpa.
    extensions: std.ArrayList(types.Extension) = .empty,
    /// Bumped when a list changes, so a cursor into an older list is
    /// refused rather than read against the new one.
    generations: std.EnumArray(List, u32) = .initFill(0),
};

/// What a request may see and use. Its owner embeds it and recovers itself
/// with `@fieldParentPtr`.
pub const Filter = struct {
    /// Whether the request may see and use the item of `list` named `name`
    /// (a tool, prompt or method name, a resource URI or template). A list a filter
    /// shapes is private to its caller. A URI to read or to watch is asked
    /// about as what answers it: the resource, else the first template it
    /// matches; one that is neither, as a resource.
    admitFn: *const fn (f: *Filter, request: *const Context, which: List, name: []const u8) bool,

    pub fn admit(f: *Filter, request: *const Context, which: List, name: []const u8) bool {
        return f.admitFn(f, request, which, name);
    }
};

/// Completes an argument of a prompt or a resource template. Its owner
/// embeds it and recovers itself with `@fieldParentPtr`.
pub const Completer = struct {
    completeFn: *const fn (c: *Completer, call: *Call, request: types.CompleteParams) Call.Error!types.Completion,

    pub fn complete(c: *Completer, call: *Call, request: types.CompleteParams) Call.Error!types.Completion {
        return c.completeFn(c, call, request);
    }
};

pub const InitError = Allocator.Error || Io.RandomSecureError;

pub fn init(gpa: Allocator, io: Io, options: Options) InitError!Server {
    var sealer = if (options.request_state.key) |key| state.Sealer.withKey(key, options.request_state.ttl) else try state.Sealer.init(io, options.request_state.ttl);
    errdefer sealer.deinit();
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    out.writer.writeAll("\"" ++ meta.server_info ++ "\":") catch return error.OutOfMemory;
    strand.json.write(&out.writer, options.info, types.writeOptions(wire.limitsFor(options.limits.message))) catch return error.OutOfMemory;
    return .{
        .gpa = gpa,
        .options = options,
        .sealer = sealer,
        .identity = try out.toOwnedSlice(),
        .task_table = if (options.tasks) |o| tasks.Table.init(gpa, o) else null,
    };
}

/// Stops the tasks' handlers first: every task ends with the server.
pub fn deinit(s: *Server, io: Io) void {
    if (s.task_table) |*t| t.deinit(io);
    const l = s.lists.teardown();
    for (l.tools.items) |t| s.freeEntry(t);
    for (l.resources.items) |r| s.freeEntry(r);
    for (l.templates.items) |t| s.freeEntry(t);
    for (l.prompts.items) |p| {
        freeNames(s.gpa, p.required);
        s.freeEntry(p);
    }
    for (l.methods.items) |m| s.freeEntry(m);
    for (l.extensions.items) |e| s.freeExtension(e);
    l.tools.deinit(s.gpa);
    l.resources.deinit(s.gpa);
    l.templates.deinit(s.gpa);
    l.prompts.deinit(s.gpa);
    l.methods.deinit(s.gpa);
    l.extensions.deinit(s.gpa);
    s.hub.deinit(s.gpa);
    s.gpa.free(s.identity);
    s.sealer.deinit();
}

fn freeEntry(s: *Server, entry: anytype) void {
    if (@TypeOf(entry) == *registry.Tool) {
        registry.freeHeaderParams(s.gpa, entry.headers);
        if (entry.input) |*input| input.release();
    }
    entry.handling.deinit(s.gpa);
    inline for (@typeInfo(@TypeOf(entry.*)).@"struct".field_names) |name| {
        const F = @FieldType(@TypeOf(entry.*), name);
        if (F == []const u8) s.gpa.free(@field(entry, name));
    }
    s.gpa.destroy(entry);
}

/// Ends every change stream, each with a `complete` result.
pub fn close(s: *Server, io: Io) void {
    s.hub.close(io);
}

// Registration. Each change to a list is a list change: the streams that
// asked are told.

/// `InvalidSchema`: a schema or a `_meta` given is not one JSON object, a
/// schema has a mark its revision does not allow, or a name or text cannot
/// be written as JSON.
/// `TasksNotServed`: a tool whose calls may run as tasks, on a server that
/// does not serve the tasks extension.
pub const AddError = Allocator.Error || Io.Cancelable || error{ Duplicate, InvalidSchema, TasksNotServed };

/// Adds a tool whose arguments and result are `handler`'s types: `fn
/// (*Call, Args) E!Out` or `fn (*Call) E!Out`. `Args` is a struct whose
/// schema is the input schema; `Out` is `ToolResult`, text (`[]const u8`),
/// `void`, or a struct written as structured content with its schema as the
/// output schema.
pub fn addTool(s: *Server, io: Io, spec: registry.ToolSpec, comptime handler: anytype) AddError!void {
    const S = registry.Signature(handler);
    return s.addToolWith(io, spec, spec.input_schema orelse registry.inputSchema(S.Args), spec.output_schema orelse registry.outputSchema(S.Out), .{ .typed = registry.typedTool(handler) });
}

/// Adds a tool as `addTool` does, whose handler is given `context` at every
/// call: `fn (Context, *Call, Args) E!Out` or `fn (Context, *Call) E!Out`.
/// One function serves several tools, each with a context of its own.
///
/// What `context` points to outlives the tool: until a `removeTool` from
/// outside any call returns true, or `deinit` returns. An answer holds none
/// of it: what the handler returns may be the context's own. Calls run at
/// once share it.
pub fn addToolFor(s: *Server, io: Io, spec: registry.ToolSpec, context: anytype, comptime handler: anytype) AddError!void {
    const S = registry.BoundSignature(handler);
    const bound = try registry.boundTool(s.gpa, handler, context);
    errdefer bound.deinit(s.gpa);
    return s.addToolWith(io, spec, spec.input_schema orelse registry.inputSchema(S.Args), spec.output_schema orelse registry.outputSchema(S.Out), .{ .bound = bound });
}

/// Adds a tool with a handler that takes its arguments as JSON; `spec`
/// must give its input schema, which every call's arguments are checked
/// against before the handler runs, where the server has a validator
/// (`Options.validator`).
pub fn addDynamicTool(s: *Server, io: Io, spec: registry.ToolSpec, handler: *registry.ToolHandler) AddError!void {
    return s.addToolWith(io, spec, spec.input_schema orelse return error.InvalidSchema, spec.output_schema, .{ .dynamic = handler });
}

fn addToolWith(s: *Server, io: Io, spec: registry.ToolSpec, input: []const u8, output: ?[]const u8, handling: registry.Handling(registry.ToolHandler)) AddError!void {
    if (spec.task != .forbidden and s.options.tasks == null) return error.TasksNotServed;
    const tool = try s.gpa.create(registry.Tool);
    errdefer s.gpa.destroy(tool);
    const name = try s.gpa.dupe(u8, spec.name);
    errdefer s.gpa.free(name);
    const listed = try registry.listTool(s.gpa, s.jsonLimits(), spec, input, output);
    errdefer s.gpa.free(listed);
    const params = try registry.headerParams(s.gpa, input, s.jsonLimits());
    errdefer registry.freeHeaderParams(s.gpa, params);
    // A schema given, not derived from a type: decoding cannot check it.
    var compiled: ?Validator.Compiled = null;
    if (s.options.validator) |validator| if (spec.input_schema != null) {
        var scratch: std.heap.ArenaAllocator = .init(s.gpa);
        defer scratch.deinit();
        compiled = validator.compile(s.gpa, io, input, .refuse, scratch.allocator(), null) catch |err| return switch (err) {
            error.Refused => error.InvalidSchema,
            else => |e| e,
        };
    };
    errdefer if (compiled) |*c| c.release();
    tool.* = .{ .name = name, .listed = listed, .hidden = !spec.listed, .handling = handling, .headers = params, .task = spec.task, .input = compiled };
    try s.insert(io, .tools, tool, name);
}

/// The `x-mcp-header` marks of the tool named `name`, copied onto `arena`;
/// null when there is no such tool.
pub fn toolHeaders(s: *Server, io: Io, arena: Allocator, name: []const u8) (Allocator.Error || Io.Cancelable)!?[]const registry.HeaderParam {
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    for (held.value().tools.items) |t| if (std.mem.eql(u8, t.name, name)) {
        const out = try arena.alloc(registry.HeaderParam, t.headers.len);
        for (out, t.headers) |*o, h| {
            const path = try arena.alloc([]const u8, h.path.len);
            for (path, h.path) |*p, step| p.* = try arena.dupe(u8, step);
            o.* = .{ .name = try arena.dupe(u8, h.name), .path = path, .kind = h.kind };
        }
        return out;
    };
    return null;
}

/// What removing a tool, a resource, a template or a prompt can fail with.
pub const RemoveError = Io.Cancelable || error{
    /// More removes wait at once than the server's wait admits (65535).
    WaiterLimit,
};

/// Removes the tool named `name`; false when there is none. No new call
/// reaches the tool once it is unlinked, at the start; a call that found it
/// before, a task's round among them, may still run its handler, and the
/// tool is freed when the last of them ends.
///
/// Outside any call (`from` null), the remove returns only then: once it
/// returns, nothing runs the handler, and an application may free one it
/// owns. Canceled while it waits, it returns `Canceled` with the tool
/// already unlinked, and the last of those calls to end frees it.
///
/// From inside a call (`from` the asking call), it never waits, for its
/// own tool or any other: it unlinks the tool and returns, since a handler
/// waiting on another's calls could wait in a cycle (A's handler removing
/// B while B's removes A). A handler may remove its own tool; the tool is
/// freed when its call ends, and the handler may still be running when the
/// remove returns.
pub fn removeTool(s: *Server, io: Io, name: []const u8, from: ?*const Call) RemoveError!bool {
    return s.remove(io, .tools, name, from);
}

/// Adds a resource read by `handler`, which the application keeps until the
/// resource is removed (`removeResource`) or the server ends.
pub fn addResource(s: *Server, io: Io, spec: registry.ResourceSpec, handler: *registry.ReadHandler) AddError!void {
    return s.addResourceWith(io, spec, .{ .dynamic = handler });
}

/// Adds a resource read by `read`, which is given `context` at every read.
/// What `context` points to outlives the resource, as `addToolFor`'s
/// outlives its tool.
pub fn addResourceFor(s: *Server, io: Io, spec: registry.ResourceSpec, context: anytype, comptime read: fn (@TypeOf(context), *Call, []const u8) Call.Error!registry.ReadResult) AddError!void {
    const bound = try registry.boundRead(s.gpa, @TypeOf(context), context, read);
    errdefer bound.deinit(s.gpa);
    return s.addResourceWith(io, spec, .{ .bound = bound });
}

fn addResourceWith(s: *Server, io: Io, spec: registry.ResourceSpec, handling: registry.Handling(registry.ReadHandler)) AddError!void {
    const resource = try s.gpa.create(registry.Resource);
    errdefer s.gpa.destroy(resource);
    const uri = try s.gpa.dupe(u8, spec.uri);
    errdefer s.gpa.free(uri);
    const listed = try registry.listResource(s.gpa, s.jsonLimits(), spec);
    errdefer s.gpa.free(listed);
    resource.* = .{ .uri = uri, .listed = listed, .hidden = !spec.listed, .handling = handling };
    try s.insert(io, .resources, resource, uri);
}

/// Removes the resource `uri`, as `removeTool` removes a tool: from outside
/// any call it returns once no read runs its handler, and canceled leaves
/// the free to the last read; from inside a call it never waits.
pub fn removeResource(s: *Server, io: Io, uri: []const u8, from: ?*const Call) RemoveError!bool {
    return s.remove(io, .resources, uri, from);
}

/// Adds a resource template: a URI that matches it (RFC 6570, `{name}` a
/// segment, `{+name}` anything) is read by `handler`, which finds what each
/// expression stands for with `Call.variable`. The application keeps it until
/// the template is removed (`removeTemplate`) or the server ends.
pub fn addTemplate(s: *Server, io: Io, spec: registry.TemplateSpec, handler: *registry.ReadHandler) AddError!void {
    return s.addTemplateWith(io, spec, .{ .dynamic = handler });
}

/// Adds a resource template whose URIs are read by `read`, which is given
/// `context` at every read. What `context` points to outlives the template,
/// as `addToolFor`'s outlives its tool.
pub fn addTemplateFor(s: *Server, io: Io, spec: registry.TemplateSpec, context: anytype, comptime read: fn (@TypeOf(context), *Call, []const u8) Call.Error!registry.ReadResult) AddError!void {
    const bound = try registry.boundRead(s.gpa, @TypeOf(context), context, read);
    errdefer bound.deinit(s.gpa);
    return s.addTemplateWith(io, spec, .{ .bound = bound });
}

fn addTemplateWith(s: *Server, io: Io, spec: registry.TemplateSpec, handling: registry.Handling(registry.ReadHandler)) AddError!void {
    const added = try s.gpa.create(registry.Template);
    errdefer s.gpa.destroy(added);
    const pattern = try s.gpa.dupe(u8, spec.uri_template);
    errdefer s.gpa.free(pattern);
    const listed = try registry.listTemplate(s.gpa, s.jsonLimits(), spec);
    errdefer s.gpa.free(listed);
    added.* = .{ .uri_template = pattern, .listed = listed, .handling = handling };
    try s.insert(io, .templates, added, pattern);
}

/// Removes the template added as `uri_template`, as `removeResource` removes
/// a resource.
pub fn removeTemplate(s: *Server, io: Io, uri_template: []const u8, from: ?*const Call) RemoveError!bool {
    return s.remove(io, .templates, uri_template, from);
}

/// Adds a prompt whose arguments are `handler`'s argument struct (string
/// fields, required unless optional or defaulted).
pub fn addPrompt(s: *Server, io: Io, spec: registry.PromptSpec, comptime handler: anytype) AddError!void {
    const S = registry.Signature(handler);
    return s.addPromptWith(io, spec, spec.arguments orelse comptime registry.promptArguments(S.Args), .{ .typed = registry.typedPrompt(handler) });
}

/// Adds a prompt as `addPrompt` does, whose handler is given `context` at
/// every call: `fn (Context, *Call, Args) E!PromptResult` or `fn (Context,
/// *Call) E!PromptResult`. What `context` points to outlives the prompt, as
/// `addToolFor`'s outlives its tool.
pub fn addPromptFor(s: *Server, io: Io, spec: registry.PromptSpec, context: anytype, comptime handler: anytype) AddError!void {
    const S = registry.BoundSignature(handler);
    const bound = try registry.boundPrompt(s.gpa, handler, context);
    errdefer bound.deinit(s.gpa);
    return s.addPromptWith(io, spec, spec.arguments orelse comptime registry.promptArguments(S.Args), .{ .bound = bound });
}

/// Adds a prompt whose handler takes its arguments as JSON.
pub fn addDynamicPrompt(s: *Server, io: Io, spec: registry.PromptSpec, handler: *registry.PromptHandler) AddError!void {
    return s.addPromptWith(io, spec, spec.arguments orelse &.{}, .{ .dynamic = handler });
}

fn addPromptWith(s: *Server, io: Io, spec: registry.PromptSpec, arguments: []const types.PromptArgument, handling: registry.Handling(registry.PromptHandler)) AddError!void {
    const prompt = try s.gpa.create(registry.Prompt);
    errdefer s.gpa.destroy(prompt);
    const name = try s.gpa.dupe(u8, spec.name);
    errdefer s.gpa.free(name);
    const listed = try registry.listPrompt(s.gpa, s.jsonLimits(), spec, arguments);
    errdefer s.gpa.free(listed);
    const required = try requiredNames(s.gpa, arguments);
    errdefer freeNames(s.gpa, required);
    prompt.* = .{ .name = name, .listed = listed, .required = required, .handling = handling };
    try s.insert(io, .prompts, prompt, name);
}

/// The names of the arguments a call must give, each on `gpa`.
fn requiredNames(gpa: Allocator, arguments: []const types.PromptArgument) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    errdefer {
        for (names.items) |name| gpa.free(name);
        names.deinit(gpa);
    }
    try names.ensureTotalCapacity(gpa, arguments.len);
    for (arguments) |a| if (a.required orelse false) names.appendAssumeCapacity(try gpa.dupe(u8, a.name));
    return try names.toOwnedSlice(gpa);
}

fn freeNames(gpa: Allocator, names: []const []const u8) void {
    for (names) |name| gpa.free(name);
    gpa.free(names);
}

/// Removes the prompt named `name`, as `removeTool` removes a tool: from
/// outside any call it returns once no call runs its handler, and canceled
/// leaves the free to the last call; from inside a call it never waits.
pub fn removePrompt(s: *Server, io: Io, name: []const u8, from: ?*const Call) RemoveError!bool {
    return s.remove(io, .prompts, name, from);
}

/// Adds a method of the program's own, or of an extension's, whose params
/// and result are `handler`'s types: `fn (*Call, Params) E!Out` or `fn
/// (*Call) E!Out`. `Out` is a struct, `void`, or a `strand.json.Raw` that is
/// an object; the server writes the rest of the result (`resultType`, the
/// caching hint, its identity). A `resultType` the handler writes itself is
/// kept.
///
/// A name of the protocol's is `Duplicate`, whether the server serves it or
/// not. An error of the handler's own is answered as an internal error;
/// `NotFound` as invalid params.
pub fn addMethod(s: *Server, io: Io, spec: registry.MethodSpec, comptime handler: anytype) AddError!void {
    return s.addMethodWith(io, spec, .{ .typed = registry.typedMethod(handler) });
}

/// Adds a method as `addMethod` does, whose handler is given `context` at
/// every call. What `context` points to outlives the method, as
/// `addToolFor`'s outlives its tool.
pub fn addMethodFor(s: *Server, io: Io, spec: registry.MethodSpec, context: anytype, comptime handler: anytype) AddError!void {
    const bound = try registry.boundMethod(s.gpa, handler, context);
    errdefer bound.deinit(s.gpa);
    return s.addMethodWith(io, spec, .{ .bound = bound });
}

/// Adds a method whose handler takes its params as JSON, and answers in it.
pub fn addDynamicMethod(s: *Server, io: Io, spec: registry.MethodSpec, handler: *registry.MethodHandler) AddError!void {
    return s.addMethodWith(io, spec, .{ .dynamic = handler });
}

fn addMethodWith(s: *Server, io: Io, spec: registry.MethodSpec, handling: registry.Handling(registry.MethodHandler)) AddError!void {
    for (core_methods ++ session_methods ++ unserved_methods) |taken| if (std.mem.eql(u8, spec.name, taken)) return error.Duplicate;
    const method = try s.gpa.create(registry.Method);
    errdefer s.gpa.destroy(method);
    const name = try s.gpa.dupe(u8, spec.name);
    errdefer s.gpa.free(name);
    method.* = .{ .name = name, .cache = spec.cache, .handling = handling };
    try s.insert(io, .methods, method, name);
}

/// Removes the method named `name`, as `removeTool` removes a tool.
pub fn removeMethod(s: *Server, io: Io, name: []const u8, from: ?*const Call) RemoveError!bool {
    return s.remove(io, .methods, name, from);
}

/// Declares an extension among the server's capabilities, before clients
/// connect: one that did is not told. Its name has a prefix
/// (`com.example/search`) and its settings are one JSON object, else
/// `InvalidSchema`. The tasks extension is `Options.tasks`'s to declare.
pub fn addExtension(s: *Server, io: Io, extension: types.Extension) AddError!void {
    if (std.mem.eql(u8, extension.name, tasks.extension)) return error.Duplicate;
    if (!types.Extension.isIdentifier(extension.name)) return error.InvalidSchema;
    try registry.checkObject(extension.settings.bytes, s.jsonLimits());
    const name = try s.gpa.dupe(u8, extension.name);
    errdefer s.gpa.free(name);
    const settings = try s.gpa.dupe(u8, extension.settings.bytes);
    errdefer s.gpa.free(settings);
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    const extensions = &held.value().extensions;
    for (extensions.items) |e| if (std.mem.eql(u8, e.name, name)) return error.Duplicate;
    try extensions.append(s.gpa, .{ .name = name, .settings = .{ .bytes = settings } });
}

fn freeExtension(s: *Server, extension: types.Extension) void {
    s.gpa.free(extension.name);
    s.gpa.free(extension.settings.bytes);
}

/// Completes prompt and template arguments with `completer`, which
/// outlives the server.
pub fn setCompleter(s: *Server, completer: *Completer) void {
    s.completer = completer;
}

/// The resource `uri` changed: streams watching it are told.
pub fn resourceUpdated(s: *Server, io: Io, uri: []const u8) void {
    s.hub.changed(io, .resource, uri, .itself);
}

fn keyOf(entry: anytype) []const u8 {
    const E = @TypeOf(entry.*);
    if (@hasField(E, "uri_template")) return entry.uri_template;
    if (@hasField(E, "uri")) return entry.uri;
    return entry.name;
}

/// Whether a list may name `entry`: every one but those added unlisted.
fn isListed(entry: anytype) bool {
    return if (@hasField(@TypeOf(entry.*), "hidden")) !entry.hidden else true;
}

fn insert(s: *Server, io: Io, comptime which: List, entry: anytype, key: []const u8) AddError!void {
    // Read here: once the list holds the entry, a remove may free it.
    const listed = isListed(entry);
    {
        var held = try s.lists.acquire(io);
        defer held.deinit(io);
        const l = held.value();
        const items = &@field(l, @tagName(which));
        for (items.items) |e| if (std.mem.eql(u8, keyOf(e), key)) return error.Duplicate;
        try items.append(s.gpa, entry);
        l.generations.getPtr(which).* +%= 1;
    }
    if (listed) s.tellChanged(io, which);
}

/// Tells the streams that asked that a list clients see changed.
fn tellChanged(s: *Server, io: Io, which: List) void {
    s.hub.listChanged(io, changeOf(which) orelse return);
}

fn remove(s: *Server, io: Io, comptime which: List, key: []const u8, from: ?*const Call) RemoveError!bool {
    const Entry = std.meta.Elem(@FieldType(@FieldType(Lists, @tagName(which)), "items"));
    var listed = true;
    const unlinked: struct {
        entry: Entry,
        /// None run it, some do and are waited for, or some do and the last
        /// to end frees it.
        calls: enum { none, awaited, left },
    } = unlinked: {
        var held = try s.lists.acquire(io);
        defer held.deinit(io);
        const l = held.value();
        const items = &@field(l, @tagName(which));
        const index = for (items.items, 0..) |e, i| {
            if (std.mem.eql(u8, keyOf(e), key)) break i;
        } else return false;
        const entry = items.items[index];
        listed = isListed(entry);
        l.generations.getPtr(which).* +%= 1;
        // Order kept: a list is written in the order it was made.
        _ = items.orderedRemove(index);
        // No call finds it now; one that found it before may still run its
        // handler, which may be the entry's own.
        if (entry.use.calls == 0) break :unlinked .{ .entry = entry, .calls = .none };
        if (from == null) break :unlinked .{ .entry = entry, .calls = .awaited };
        // A call never waits on another's: the last holder frees it.
        entry.use.orphaned = true;
        break :unlinked .{ .entry = entry, .calls = .left };
    };
    const entry = unlinked.entry;
    // Told now, not once the last call ends: the lists are without it.
    if (listed) s.tellChanged(io, which);
    var failed: ?RemoveError = null;
    switch (unlinked.calls) {
        .none => {},
        .left => return true,
        .awaited => {
            var held = s.lists.acquireUncancelable(io);
            defer held.deinit(io);
            while (entry.use.calls != 0) held.wait(&s.released, io, .none) catch |err| {
                failed = switch (err) {
                    error.Canceled => error.Canceled,
                    error.WaiterLimit => error.WaiterLimit,
                    error.Timeout => unreachable, // unreachable: the wait has no timeout
                };
                // The last call may have ended before the wait had the lock
                // again, and left the entry to this remove: it is freed here.
                if (entry.use.calls == 0) break;
                entry.use.orphaned = true;
                return failed.?;
            };
        },
    }
    s.destroyEntry(which, entry);
    if (failed) |err| return err;
    return true;
}

/// Frees an entry no list holds and no call runs.
fn destroyEntry(s: *Server, comptime which: List, entry: anytype) void {
    if (which == .prompts) freeNames(s.gpa, entry.required);
    s.freeEntry(entry);
}

/// Takes a call's hold on `entry`, one a list holds or a held one:
/// removing it waits until `letGo`.
fn holdAgain(s: *Server, io: Io, entry: anytype) void {
    var held = s.lists.acquireUncancelable(io);
    defer held.deinit(io);
    entry.use.calls += 1;
}

/// Ends a call's hold on `entry`: the last wakes a remove waiting on it, or
/// frees it where a remove left it to the last.
fn letGo(s: *Server, io: Io, comptime which: List, entry: anytype) void {
    const orphaned = last: {
        var held = s.lists.acquireUncancelable(io);
        defer held.deinit(io);
        entry.use.calls -= 1;
        if (entry.use.calls != 0) return;
        s.released.broadcast(io);
        break :last entry.use.orphaned;
    };
    if (orphaned) s.destroyEntry(which, entry);
}

/// What clients are told when `which` changes: nothing of the methods.
fn changeOf(which: List) ?subscriptions.Kind {
    return switch (which) {
        .tools => .tools,
        .prompts => .prompts,
        .resources, .templates => .resources,
        .methods => null,
    };
}

// Answering.

/// What a request is answered with.
pub const Reply = union(enum) {
    /// The result object.
    result: Body,
    /// The handler needs input first. Under 2026-07-28 it is the result;
    /// under an earlier revision the session asks the client for it.
    input_required: InputRequired,
    failure: Failure,
};

/// A result object, as the transport writes it. Most are made whole. The
/// result of a tool whose handler has no context (`addTool`), which may be
/// as large as a message, is written from what the handler returned as the
/// transport writes it, so the answer holds no copy of it; one whose JSON
/// takes memory to check (an object of more than 128 members) is made whole.
pub const Body = union(enum) {
    /// The JSON, made whole.
    json: []const u8,
    /// Written from a handler's result, on the call's arena or the
    /// program's for good.
    content: *const Content,

    /// The body's bytes.
    pub fn len(b: Body) usize {
        return switch (b) {
            .json => |bytes| bytes.len,
            .content => |c| c.len,
        };
    }

    /// Writes the body: exactly `len` bytes.
    pub fn write(b: Body, w: *Writer) Writer.Error!void {
        switch (b) {
            .json => |bytes| try w.writeAll(bytes),
            // Written once already, to count it: only the writer can fail.
            .content => |c| c.write(w) catch return error.WriteFailed,
        }
    }

    /// The body made whole on `arena`: for what keeps a result past the
    /// memory it was made from (a context's, a task's round's), and for a
    /// test that reads one.
    pub fn whole(b: Body, arena: Allocator) Allocator.Error![]const u8 {
        return switch (b) {
            .json => |json| json,
            .content => |c| {
                const out = try arena.alloc(u8, c.len);
                var w: Writer = .fixed(out);
                c.write(&w) catch aegis.assert.never("a content's body was counted, and fits its length exactly");
                return out;
            },
        };
    }
};

/// A tool's result or a resource's contents as a result object: counted when
/// the reply is made (so one past the message limit is refused before a byte
/// goes out), then written by the transport, or whole where the reply is not
/// to hold what the handler returned (`owned`).
pub const Content = struct {
    /// Private: what writes it.
    server: *const Server,
    revision: Revision,
    of: Of,
    /// The bytes it is.
    len: usize = 0,

    pub const Of = union(enum) {
        /// With the server's identity when `identify`.
        tool: struct { result: registry.ToolResult, identify: bool },
        /// Under the read's caching hint, private when a filter decides.
        resource: struct { contents: []const types.ResourceContents, private: bool },
    };

    /// A body for `of`, counted: `TooLong` past the server's message limit.
    /// One that takes memory to write is made whole here: the transport's
    /// write has none.
    fn body(s: *const Server, arena: Allocator, revision: Revision, of: Of) BuildError!Body {
        const c = try arena.create(Content);
        c.* = .{ .server = s, .revision = revision, .of = of };
        var buffer: [256]u8 = undefined;
        var counter: Writer.Discarding = .init(&buffer);
        c.write(&counter.writer) catch |err| switch (err) {
            error.OutOfMemory => {
                var r: Result = .begin(s, arena, revision);
                try c.members(&r);
                return r.body();
            },
            else => |e| return e,
        };
        c.len = std.math.cast(usize, counter.fullCount()) orelse return error.TooLong;
        if (Bytes.fromRaw(c.len).compare(s.jsonLimits().output_bytes) == .gt) return error.TooLong;
        return .{ .content = c };
    }

    fn write(c: *const Content, w: *Writer) BuildError!void {
        var r: Result = .over(c.server, w, c.revision);
        return c.members(&r);
    }

    /// The whole object, into `r`.
    fn members(c: *const Content, r: *Result) BuildError!void {
        const s = c.server;
        switch (c.of) {
            .tool => |t| {
                if (t.result.text) |text| {
                    // The text block first, then the handler's own blocks.
                    try r.open("content");
                    try r.item(types.ContentBlock.ofText(text));
                    for (t.result.content) |block| try r.item(block);
                    try r.close();
                } else try r.field("content", t.result.content);
                if (t.result.structured) |value| try r.field("structuredContent", value);
                if (t.result.is_error) try r.field("isError", true);
                if (t.result.meta) |given| r.meta = given.bytes;
                if (t.identify) try r.end(s, null, false) else try r.endPlain();
            },
            .resource => |x| {
                try r.field("contents", x.contents);
                try r.end(s, s.options.cache.read, x.private);
            },
        }
    }
};

pub const InputRequired = struct {
    requests: []const Call.Pending,
    /// Sealed; null when the handler kept none.
    state: ?[]const u8,
};

pub const Failure = struct {
    code: wire.Code,
    message: []const u8,
    /// One JSON value, or null.
    data: ?[]const u8 = null,
    /// The request lacks what every request must carry: over HTTP, a 400.
    malformed: bool = false,
};

/// A reply as the message that answers its request.
pub const Answer = union(enum) {
    result: Body,
    failure: Failure,

    /// `id` is null only for a failure, of what named none that reads.
    pub fn write(answer: Answer, w: *Writer, id: ?wire.Id) Writer.Error!void {
        switch (answer) {
            .result => |body| {
                try wire.beginResult(w, id.?, .{});
                try body.write(w);
                try wire.endResult(w);
            },
            .failure => |f| try wire.writeFailure(w, .{ .id = id, .code = f.code, .message = f.message, .data = f.data }, .{}),
        }
    }

    /// The bytes `write` writes.
    pub fn len(answer: Answer, id: ?wire.Id) usize {
        var buffer: [256]u8 = undefined;
        var counter: Writer.Discarding = .init(&buffer);
        // A result's body was counted as it was made: what is around it is
        // counted here.
        const around: Answer = if (answer == .result) .{ .result = .{ .json = "" } } else answer;
        around.write(&counter.writer, id) catch aegis.assert.never("a writer that keeps nothing fails at nothing");
        const counted = std.math.cast(usize, counter.fullCount()) orelse std.math.maxInt(usize);
        return if (answer == .result) counted +| answer.result.len() else counted;
    }
};

/// `reply` as the message that answers it: input a handler asked for is
/// 2026-07-28's result, made on `arena`.
pub fn answerOf(s: *const Server, arena: Allocator, reply: Reply) Allocator.Error!Answer {
    return switch (reply) {
        .result => |body| .{ .result = body },
        .input_required => |ir| .{ .result = .{ .json = try s.inputRequiredJson(arena, ir) } },
        .failure => |f| .{ .failure = f },
    };
}

/// `Canceled`: the task answering the request was canceled, and nothing is
/// answered. `Closed`: there is nothing to answer: the stream the request
/// came on is gone (`Sink.SendError.Closed`), or a stream it opened was
/// ended by its client.
pub const HandleError = error{ Canceled, Closed, OutOfMemory };

/// Building an answer: `TooLong` when it is past the message limit,
/// `NotJson` when what the application gave cannot be written as JSON; both
/// `handle` answers as an internal error that says so.
const BuildError = HandleError || error{ TooLong, NotJson };

const too_long = "the answer is longer than the server's message limit";
const not_json = "the answer is not JSON: text in it is not UTF-8, or a raw value does not read";

/// Why strand refused to write a value of the application's.
fn unwritten(err: anytype) BuildError {
    return switch (err) {
        error.OutOfMemory, error.WriteFailed => error.OutOfMemory,
        // strand's limits are the message limit's (`wire.limitsFor`): a
        // value past one is an answer past it.
        error.InputLimit, error.OutputLimit, error.DepthLimit, error.ItemLimit, error.LengthLimit, error.AllocationLimit, error.WorkLimit => error.TooLong,
        else => error.NotJson,
    };
}

/// Answers a 2026-07-28 request: its context is read from its `_meta`, and
/// one that lacks what every request must carry, or names a version this
/// server does not speak, is refused. `principal` is who sent it, as the
/// transport authenticated them.
pub fn serve(s: *Server, io: Io, arena: Allocator, request: wire.Request, principal: ?[]const u8, sink: Sink) HandleError!Reply {
    const m = meta.read(arena, request.params, s.jsonLimits()) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return malformed("params or _meta are not what the schema says"),
    };
    if (m.raw == null) return malformed("the request has no _meta: every request carries its protocol version and client capabilities");
    const version = m.version orelse return malformed("_meta has no io.modelcontextprotocol/protocolVersion");
    const revision = Revision.named(version) orelse return try unsupported(arena, version);
    if (!revision.stateless()) return try unsupported(arena, version);
    const client = m.client_capabilities orelse return malformed("_meta has no io.modelcontextprotocol/clientCapabilities");
    const context: Context = .{
        .revision = revision,
        .client = client,
        .client_info = m.client_info,
        .log_level = s.logLevel(m.log_level),
        .progress_token = m.progress_token,
        .meta = m.raw,
        .principal = principal,
    };
    return s.handle(io, arena, request, &context, sink);
}

/// The level a request's log lines are sent at, `asked` for by its client:
/// none where the server sends none (`Options.logging`).
pub fn logLevel(s: *const Server, asked: ?types.LoggingLevel) ?types.LoggingLevel {
    return if (s.options.logging) asked else null;
}

/// `-32022`, naming the versions served and the one asked for.
pub fn unsupported(arena: Allocator, requested: []const u8) Allocator.Error!Reply {
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"supported\":[") catch return error.OutOfMemory;
    inline for (@typeInfo(Revision).@"enum".field_names, 0..) |name, i| {
        w.writeAll((if (i == 0) "" else ",") ++ "\"" ++ name ++ "\"") catch return error.OutOfMemory;
    }
    w.writeAll("],\"requested\":") catch return error.OutOfMemory;
    wire.writeString(w, requested) catch return error.OutOfMemory;
    w.writeByte('}') catch return error.OutOfMemory;
    return .{ .failure = .{ .code = wire.unsupported_protocol_version, .message = "Unsupported protocol version", .data = out.written() } };
}

/// `reply` with its result made whole on `arena`: it holds nothing of the
/// handler's own, so what the handler was given may be freed before the
/// transport writes it. Called while the call holds the entry.
fn owned(arena: Allocator, reply: Reply) Allocator.Error!Reply {
    return switch (reply) {
        .result => |body| .{ .result = .{ .json = try body.whole(arena) } },
        // Made on the call's arena, or the program's own text.
        .input_required, .failure => reply,
    };
}

fn malformed(message: []const u8) Reply {
    return .{ .failure = .{ .code = .invalid_params, .message = message, .malformed = true } };
}

fn failure(code: wire.Code, message: []const u8) Reply {
    return .{ .failure = .{ .code = code, .message = message } };
}

/// Answers `request` in `context`. The session layer calls it for a request
/// under an earlier revision, with the context its handshake gave. The
/// steps of `Options.middleware` are around it.
pub fn handle(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) HandleError!Reply {
    if (s.options.middleware.len == 0 or std.mem.eql(u8, request.method, "server/discover")) return s.respond(io, arena, request, context, sink);
    var innermost: Innermost = .{ .server = s };
    const steps: Middleware.Next = .{ .rest = s.options.middleware, .last = &innermost.last };
    return steps.run(io, arena, .{ .request = request, .context = context, .sink = sink });
}

/// What the last step goes on to: the server's own answer.
const Innermost = struct {
    last: Middleware.Last = .{ .runFn = run },
    server: *Server,

    fn run(last: *Middleware.Last, io: Io, arena: Allocator, asked: Asked) HandleError!Reply {
        const i: *Innermost = @alignCast(@fieldParentPtr("last", last));
        return i.server.respond(io, arena, asked.request, asked.context, asked.sink);
    }
};

fn respond(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) HandleError!Reply {
    return s.route(io, arena, request, context, sink) catch |err| switch (err) {
        error.TooLong => failure(.internal_error, too_long),
        error.NotJson => failure(.internal_error, not_json),
        error.Canceled, error.Closed, error.OutOfMemory => |e| e,
    };
}

/// The protocol's methods the core answers, as `route` numbers them.
const core_methods = [_][]const u8{
    "server/discover", "tools/list",   "tools/call",   "resources/list",      "resources/templates/list",
    "resources/read",  "prompts/list", "prompts/get",  "completion/complete", "subscriptions/listen",
    "tasks/get",       "tasks/update", "tasks/cancel",
};

/// Those a session answers itself (`compat.Session`).
const session_methods = [_][]const u8{ "initialize", "ping", "logging/setLevel", "resources/subscribe", "resources/unsubscribe" };

/// Those of 2025-11-25's tasks that no revision after it has.
const unserved_methods = [_][]const u8{ "tasks/list", "tasks/result" };

fn route(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const index = for (core_methods, 0..) |name, i| {
        if (std.mem.eql(u8, request.method, name)) break i;
    } else return s.callMethod(io, arena, request, context, sink);
    return switch (index) {
        0 => s.discover(io, arena, context),
        1 => s.listPage(io, arena, .tools, request.params, context),
        2 => s.callTool(io, arena, request, context, sink),
        3 => s.listPage(io, arena, .resources, request.params, context),
        4 => s.listPage(io, arena, .templates, request.params, context),
        5 => s.readResource(io, arena, request, context, sink),
        6 => s.listPage(io, arena, .prompts, request.params, context),
        7 => s.getPrompt(io, arena, request, context, sink),
        8 => s.complete(io, arena, request, context, sink),
        9 => if (context.revision.stateless()) s.listen(io, arena, request, context, sink) else failure(.method_not_found, "Method not found"),
        10 => s.taskRequest(io, arena, request, context, .get),
        11 => s.taskRequest(io, arena, request, context, .update),
        12 => s.taskRequest(io, arena, request, context, .cancel),
        else => unreachable,
    };
}

/// A result object being written: `resultType` first under 2026-07-28,
/// then the members, then the caching hints and the server's identity. It
/// is made whole on an arena (`begin`, then `json`) or written to a
/// transport's writer (`over`).
const Result = struct {
    /// Set when it is made whole: the writer `w` writes to.
    made: ?Writer.Allocating,
    /// The writer, when it is not made whole.
    target: ?*Writer,
    revision: Revision,
    /// The server's: no answer is longer than its message limit.
    limits: strand.core.Limits,
    /// What a value's write holds: the arena it is made whole on. With none,
    /// a value that needs memory is `OutOfMemory`.
    gpa: ?Allocator,
    /// Whether the object's brace is written, and whether a member is.
    opened: bool = false,
    members: bool = false,
    /// Whether an array is open (`open`), and whether it has an item.
    items: bool = false,
    /// The `_meta` the handler gave, one JSON object.
    meta: ?[]const u8 = null,
    /// Whether the handler's own members say what kind of result it is.
    kinded: bool = false,

    fn begin(s: *const Server, arena: Allocator, revision: Revision) Result {
        return .{ .made = .init(arena), .target = null, .revision = revision, .limits = s.jsonLimits(), .gpa = arena };
    }

    fn over(s: *const Server, target: *Writer, revision: Revision) Result {
        return .{ .made = null, .target = target, .revision = revision, .limits = s.jsonLimits(), .gpa = null };
    }

    fn w(r: *Result) *Writer {
        if (r.target) |t| return t;
        return &r.made.?.writer;
    }

    /// `"name":` and `value` as strand writes it, after the members before it.
    fn field(r: *Result, member: []const u8, v: anytype) BuildError!void {
        try r.name(member);
        try r.value(v);
    }

    /// `"name":[`: the items follow (`item`), then `close`.
    fn open(r: *Result, member: []const u8) BuildError!void {
        try r.name(member);
        r.w().writeByte('[') catch return error.OutOfMemory;
        r.items = false;
    }

    fn item(r: *Result, v: anytype) BuildError!void {
        if (r.items) r.w().writeByte(',') catch return error.OutOfMemory;
        r.items = true;
        try r.value(v);
    }

    fn close(r: *Result) BuildError!void {
        r.w().writeByte(']') catch return error.OutOfMemory;
    }

    fn name(r: *Result, member: []const u8) BuildError!void {
        r.separate() catch return error.OutOfMemory;
        wire.writeString(r.w(), member) catch return error.OutOfMemory;
        r.w().writeByte(':') catch return error.OutOfMemory;
    }

    fn value(r: *Result, v: anytype) BuildError!void {
        strand.json.write(r.w(), v, types.valueOptions(r.gpa, r.limits)) catch |err| return unwritten(err);
    }

    /// Before a member: the object's brace (and `resultType`), or a comma.
    fn separate(r: *Result) Writer.Error!void {
        if (!r.opened) {
            r.opened = true;
            try r.w().writeByte('{');
            if (r.saysKind()) try r.w().writeAll("\"resultType\":\"complete\"");
            r.members = r.saysKind();
        }
        if (r.members) try r.w().writeByte(',');
        r.members = true;
    }

    fn saysKind(r: *const Result) bool {
        return r.revision.stateless() and !r.kinded;
    }

    /// Writes the members of `object`, a handler's own result, but its
    /// `_meta`, kept to be written with the server's, and, `hinted`, those
    /// the caching hint says.
    fn splice(r: *Result, object: []const u8, hinted: bool) BuildError!void {
        r.kinded = has(object, "resultType", r.limits);
        var members: strand.json.Members = undefined;
        members.init(object, .{ .limits = r.limits });
        while (members.next() catch return error.NotJson) |m| {
            if (m.is("_meta")) {
                r.meta = m.value;
                continue;
            }
            if (hinted and (m.is("ttlMs") or m.is("cacheScope"))) continue;
            r.separate() catch return error.OutOfMemory;
            r.w().writeAll(object[m.start..m.valueEnd()]) catch return error.OutOfMemory;
        }
        _ = members.finish() catch return error.NotJson;
    }

    /// Ends the object as it is: a result inside another.
    fn endPlain(r: *Result) BuildError!void {
        return r.finish(null);
    }

    /// Ends the object, with the `_meta` its handler gave beside `identity`.
    fn finish(r: *Result, identity: ?[]const u8) BuildError!void {
        if (identity != null or r.meta != null) {
            r.separate() catch return error.OutOfMemory;
            r.w().writeAll("\"_meta\":{") catch return error.OutOfMemory;
            if (identity) |member| r.w().writeAll(member) catch return error.OutOfMemory;
            if (r.meta) |object| try r.others(object, identity != null);
            r.w().writeByte('}') catch return error.OutOfMemory;
        }
        if (!r.opened) {
            r.opened = true;
            r.w().writeByte('{') catch return error.OutOfMemory;
            if (r.saysKind()) r.w().writeAll("\"resultType\":\"complete\"") catch return error.OutOfMemory;
        }
        r.w().writeByte('}') catch return error.OutOfMemory;
    }

    /// The members of `object`, a handler's `_meta`, but the identity, which
    /// is the server's to say; after a member already written, or not.
    fn others(r: *Result, object: []const u8, after: bool) BuildError!void {
        var written = after;
        var members: strand.json.Members = undefined;
        members.init(object, .{ .limits = r.limits });
        while (members.next() catch return error.NotJson) |m| {
            if (m.is(meta.server_info)) continue;
            if (written) r.w().writeByte(',') catch return error.OutOfMemory;
            written = true;
            r.w().writeAll(object[m.start..m.valueEnd()]) catch return error.OutOfMemory;
        }
        _ = members.finish() catch return error.NotJson;
    }

    /// Ends the object: caching hints when `hint` is given (2026-07-28),
    /// the server's identity when it names itself.
    fn end(r: *Result, s: *const Server, hint: ?Cache.Hint, private: bool) BuildError!void {
        if (!r.revision.stateless()) return r.finish(null);
        if (hint) |h| {
            try r.field("ttlMs", types.milliseconds(h.ttl, .down));
            try r.field("cacheScope", if (private) types.CacheScope.private else h.scope);
        }
        return r.finish(if (s.options.identify) s.identity else null);
    }

    /// The object made whole (`begin`), ended: past the message limit, refused.
    fn body(r: *Result) BuildError!Body {
        const bytes = r.made.?.written();
        if (Bytes.fromRaw(bytes.len).compare(r.limits.output_bytes) == .gt) return error.TooLong;
        return .{ .json = bytes };
    }
};

/// The extensions the server serves itself, under 2026-07-28 alone.
const served_extensions = [_]types.Extension{.{ .name = tasks.extension }};

/// What the server offers, by what `l` holds now.
fn capabilities(s: *const Server, l: *const Lists) types.ServerCapabilities {
    const offered = struct {
        fn of(given: ?bool, have: bool) bool {
            return given orelse have;
        }
    }.of;
    return .{
        .tools = if (offered(s.options.offers.tools, l.tools.items.len != 0)) .{ .list_changed = true } else null,
        .resources = if (offered(s.options.offers.resources, l.resources.items.len + l.templates.items.len != 0)) .{ .subscribe = true, .list_changed = true } else null,
        .prompts = if (offered(s.options.offers.prompts, l.prompts.items.len != 0)) .{ .list_changed = true } else null,
        .completions = if (s.completer != null) .{} else null,
        .logging = if (s.options.logging) .{} else null,
    };
}

/// The server's capabilities as `initialize` writes them.
pub fn capabilitiesJson(s: *Server, io: Io, arena: Allocator) HandleError![]const u8 {
    var out: Writer.Allocating = .init(arena);
    strand.json.write(&out.writer, try s.declared(io, arena, &.{}), types.writeOptions(s.jsonLimits())) catch return error.OutOfMemory;
    return out.written();
}

/// What the server offers now, with the extensions it declares: `served` and
/// the program's.
fn declared(s: *Server, io: Io, arena: Allocator, served: []const types.Extension) (Allocator.Error || Io.Cancelable)!types.ServerCapabilities {
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    const l = held.value();
    var caps = s.capabilities(l);
    caps.extensions = try types.extensionsObject(arena, &.{ served, l.extensions.items });
    return caps;
}

/// What the server offers now.
fn capabilitiesNow(s: *Server, io: Io) Io.Cancelable!types.ServerCapabilities {
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    return s.capabilities(held.value());
}

fn discover(s: *Server, io: Io, arena: Allocator, context: *const Context) BuildError!Reply {
    var r: Result = .begin(s, arena, context.revision);
    const versions = comptime blk: {
        var names: []const []const u8 = &.{};
        for (@typeInfo(Revision).@"enum".field_names) |name| names = names ++ .{name};
        break :blk names;
    };
    try r.field("supportedVersions", versions);
    try r.field("capabilities", try s.declared(io, arena, if (s.options.tasks != null) &served_extensions else &.{}));
    if (s.options.instructions) |text| try r.field("instructions", text);
    try r.end(s, s.options.cache.discover, false);
    return .{ .result = try r.body() };
}

fn admitted(s: *const Server, context: *const Context, which: List, name: []const u8) bool {
    const f = s.options.filter orelse return true;
    return f.admit(context, which, name);
}

/// Whether the filter lets the request read `uri`, and so hear that it
/// changed.
pub fn mayRead(s: *Server, io: Io, context: *const Context, uri: []const u8) Io.Cancelable!bool {
    if (s.options.filter == null) return true;
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    const l = held.value();
    for (l.resources.items) |res| if (std.mem.eql(u8, res.uri, uri)) return s.admitted(context, .resources, uri);
    for (l.templates.items) |t| if (matches(t.uri_template, uri)) return s.admitted(context, .templates, t.uri_template);
    return s.admitted(context, .resources, uri);
}

/// Whether the filter lets the request complete a resource's `reference`: a
/// template, named as it was added, or a URI.
fn mayComplete(s: *Server, io: Io, context: *const Context, reference: []const u8) Io.Cancelable!bool {
    if (s.options.filter == null) return true;
    {
        var held = try s.lists.acquire(io);
        defer held.deinit(io);
        for (held.value().templates.items) |t| if (std.mem.eql(u8, t.uri_template, reference)) return s.admitted(context, .templates, reference);
    }
    return s.mayRead(io, context, reference);
}

fn parseParams(s: *const Server, comptime T: type, arena: Allocator, params: ?[]const u8) Allocator.Error!?T {
    return strand.json.parseLeaky(T, arena, params orelse "{}", types.readOptions(s.jsonLimits())) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// One page of a list. A cursor names the list's generation and an offset:
/// a cursor into a list that changed since is refused.
fn listPage(s: *Server, io: Io, arena: Allocator, comptime which: List, params: ?[]const u8, context: *const Context) BuildError!Reply {
    const p = try s.parseParams(types.PaginatedParams, arena, params) orelse return failure(.invalid_params, "params are not what the schema says");
    var held = s.lists.acquire(io) catch return error.Canceled;
    defer held.deinit(io);
    const l = held.value();
    const generation = l.generations.get(which);
    const start = switch (cursor.start(p.cursor, generation)) {
        .at => |offset| offset,
        .refused => |why| return failure(.invalid_params, why),
    };
    const items = @field(l, @tagName(which)).items;
    const name, const hint = switch (which) {
        .tools => .{ "tools", s.options.cache.tools },
        .resources => .{ "resources", s.options.cache.resources },
        .templates => .{ "resourceTemplates", s.options.cache.templates },
        .prompts => .{ "prompts", s.options.cache.prompts },
        .methods => comptime unreachable, // unreachable: no list shows the methods
    };
    var r: Result = .begin(s, arena, context.revision);
    r.separate() catch return error.OutOfMemory;
    r.w().print("\"{s}\":[", .{name}) catch return error.OutOfMemory;
    const size = s.options.page_size orelse std.math.maxInt(u32);
    var written: usize = 0;
    var i = @min(start, items.len);
    while (i < items.len and written < size) : (i += 1) {
        const item = items[i];
        if (!s.shown(context, which, item)) continue;
        if (written != 0) r.w().writeByte(',') catch return error.OutOfMemory;
        r.w().writeAll(item.listed) catch return error.OutOfMemory;
        written += 1;
    }
    r.w().writeByte(']') catch return error.OutOfMemory;
    // Another page is named only where it has an item.
    while (i < items.len and !s.shown(context, which, items[i])) i += 1;
    if (i < items.len) {
        try r.field("nextCursor", try cursor.write(arena, generation, i));
    }
    try r.end(s, hint, s.options.filter != null);
    return .{ .result = try r.body() };
}

/// Whether a list written for the request has `item`.
fn shown(s: *const Server, context: *const Context, comptime which: List, item: anytype) bool {
    return isListed(item) and s.admitted(context, which, keyOf(item));
}

/// The round a multi round-trip request is in: what the retry carried.
const Round = struct {
    responses: ?[]const u8,
    state: ?[]const u8,
};

/// What a request asks for, which the state its handler keeps is bound to.
const Named = struct {
    method: []const u8,
    /// The tool or prompt name, or the resource URI.
    subject: []const u8,
    arguments: ?[]const u8 = null,

    fn binding(n: Named, s: *const Server, arena: Allocator, principal: ?[]const u8) Allocator.Error!state.Binding {
        return .{
            .principal = principal,
            .method = n.method,
            .subject = n.subject,
            .arguments = if (n.arguments) |json| try state.digest(arena, json, s.jsonLimits()) else null,
        };
    }
};

/// Reads a retry's `inputResponses` and opens its `requestState`, bound to
/// what the request asks for.
fn round(s: *Server, io: Io, arena: Allocator, context: *const Context, named: Named, responses: ?Raw, sealed: ?[]const u8) BuildError!union(enum) { ok: Round, refused: Reply } {
    var result: Round = .{ .responses = null, .state = null };
    if (responses) |raw| {
        if (raw.bytes.len == 0 or raw.bytes[0] != '{') return .{ .refused = failure(.invalid_params, "inputResponses is not an object") };
        result.responses = raw.bytes;
    }
    if (sealed) |text| {
        const binding = try named.binding(s, arena, context.principal);
        // A session keeps its state itself while its client is asked
        // (`compat.Session`), which may take longer than a client may keep
        // what it was given.
        const opened: state.OpenError![]const u8 = if (context.revision.stateless()) s.sealer.open(io, arena, binding, text) else s.sealer.openKept(arena, binding, text);
        result.state = opened catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Tampered => return .{ .refused = failure(.invalid_params, "requestState is not one this server sealed for this request") },
            error.Expired => return .{ .refused = failure(.invalid_params, "requestState has expired: send the request again without it") },
        };
    }
    return .{ .ok = result };
}

fn newCall(s: *const Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink, r: Round) Call {
    return .{ .io = io, .arena = arena, .context = context, .id = request.id, .sink = sink, .limits = s.jsonLimits(), .validator = s.options.validator, .responses = r.responses, .state_in = r.state };
}

/// What a handler's failure is answered with, or the input it asked for.
fn outcome(s: *Server, io: Io, arena: Allocator, call: *Call, err: Call.Error, named: Named) BuildError!Reply {
    return switch (err) {
        error.Canceled => error.Canceled,
        error.Closed => error.Closed,
        error.OutOfMemory => error.OutOfMemory,
        error.InputRequired => s.inputRequired(io, arena, call, named),
        error.MissingCapability => missing(call.missing.?),
        error.InvalidInput => failure(.invalid_params, call.invalid_arguments orelse "an input response is not the answer to what was asked"),
        error.NotFound => failure(.invalid_params, "not found"),
        error.HandlerFailed => failure(.internal_error, "the handler failed"),
    };
}

fn inputRequired(s: *Server, io: Io, arena: Allocator, call: *Call, named: Named) BuildError!Reply {
    if (call.pending.items.len == 0 and call.state_out == null)
        return failure(.internal_error, "the handler asked for input without asking for any");
    if (call.pending.items.len > s.options.limits.input_requests) return failure(.internal_error, "the handler asked for more input than the server allows at once");
    // Written once here, where one that cannot be is refused: the transport
    // writes them in its own form, from a copy, as what the handler asked
    // with may be its context's, freed once the call lets go of it. Written
    // within the server's limits, it is copied within none: a copy counts
    // each byte of a text as an item, which is not what they count.
    const copied: strand.core.Limits = .sized(std.math.maxInt(usize));
    var buffer: [256]u8 = undefined;
    var tried: Writer.Discarding = .init(&buffer);
    const requests = try arena.alloc(Call.Pending, call.pending.items.len);
    for (requests, call.pending.items) |*asked, p| {
        strand.json.write(&tried.writer, p.request, types.valueOptions(arena, s.jsonLimits())) catch |err| return unwritten(err);
        asked.* = .{
            .key = try arena.dupe(u8, p.key),
            .request = strand.core.cloneLeaky(arena, p.request, copied) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InputLimit, error.DepthLimit, error.ItemLimit, error.LengthLimit, error.AllocationLimit, error.WorkLimit => error.TooLong,
                else => error.NotJson,
            },
        };
    }
    var sealed: ?[]const u8 = null;
    if (call.state_out) |payload| {
        const size: aegis.units.Bytes(u32) = .fromRaw(std.math.cast(u32, payload.len) orelse std.math.maxInt(u32));
        if (size.compare(s.options.limits.state) == .gt) return failure(.internal_error, "the handler's state is past the server's limit");
        sealed = s.sealer.seal(io, arena, try named.binding(s, arena, call.context.principal), payload) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            error.EntropyUnavailable => return failure(.internal_error, "no entropy to seal the request's state"),
        };
    }
    return .{ .input_required = .{ .requests = requests, .state = sealed } };
}

/// `-32021`, naming the capability as a `ClientCapabilities` object.
fn missing(kind: types.InputKind) Reply {
    const data = switch (kind) {
        .elicit_form => "{\"requiredCapabilities\":{\"elicitation\":{\"form\":{}}}}",
        .elicit_url => "{\"requiredCapabilities\":{\"elicitation\":{\"url\":{}}}}",
        .sample => "{\"requiredCapabilities\":{\"sampling\":{}}}",
        .roots => "{\"requiredCapabilities\":{\"roots\":{}}}",
    };
    return .{ .failure = .{ .code = wire.missing_required_client_capability, .message = "Missing required client capability", .data = data } };
}

/// The JSON of an input-required answer under 2026-07-28.
pub fn inputRequiredJson(s: *const Server, arena: Allocator, ir: InputRequired) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"resultType\":\"input_required\"") catch return error.OutOfMemory;
    if (ir.requests.len != 0) {
        w.writeAll(",\"inputRequests\":{") catch return error.OutOfMemory;
        for (ir.requests, 0..) |p, i| {
            if (i != 0) w.writeByte(',') catch return error.OutOfMemory;
            wire.writeString(w, p.key) catch return error.OutOfMemory;
            w.writeByte(':') catch return error.OutOfMemory;
            strand.json.write(w, p.request, types.valueOptions(arena, s.jsonLimits())) catch return error.OutOfMemory;
        }
        w.writeByte('}') catch return error.OutOfMemory;
    }
    if (ir.state) |sealed| {
        w.writeAll(",\"requestState\":") catch return error.OutOfMemory;
        wire.writeString(w, sealed) catch return error.OutOfMemory;
    }
    if (s.options.identify) w.print(",\"_meta\":{{{s}}}", .{s.identity}) catch return error.OutOfMemory;
    w.writeByte('}') catch return error.OutOfMemory;
    return out.written();
}

fn callTool(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const p = try s.parseParams(types.CallToolParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says");
    if (p.arguments) |a| if (a.bytes[0] != '{') return failure(.invalid_params, "arguments is not an object");
    const tool = found: {
        var held = s.lists.acquire(io) catch return error.Canceled;
        defer held.deinit(io);
        for (held.value().tools.items) |t| if (std.mem.eql(u8, t.name, p.name)) {
            // Held past the lock: removing the tool waits for this call.
            t.use.calls += 1;
            break :found t;
        };
        break :found null;
    } orelse return try unknown(arena, "Unknown tool: ", p.name);
    defer s.letGo(io, .tools, tool);
    const handler = tool.handling.handler();
    const task_support = tool.task;
    const input: ?*const Validator.Compiled = if (tool.input) |*i| i else null;
    if (!s.admitted(context, .tools, p.name)) return try unknown(arena, "Unknown tool: ", p.name);
    if (input) |schema| {
        // Arguments the given schema refuses are an execution error, as
        // arguments a type does not decode are: the model may correct them.
        switch (Validator.check(schema, io, arena, if (p.arguments) |a| a.bytes else "{}") catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Canceled => error.Canceled,
        }) {
            .valid => {},
            .invalid => |refused| {
                const message = try std.mem.concat(arena, u8, &.{ "invalid arguments: ", try Validator.describe(arena, refused) });
                return .{ .result = try Content.body(s, arena, context.revision, .{ .tool = .{ .result = .failure(message), .identify = true } }) };
            },
        }
    }
    const tasks_declared = s.options.tasks != null and context.revision.stateless() and context.client.hasExtension(tasks.extension, s.jsonLimits());
    // A tool that cannot answer but as a task, asked by a client that
    // cannot take one (tasks extension: required capabilities).
    if (task_support == .required and !tasks_declared) return missingTasks();
    const named: Named = .{ .method = request.method, .subject = p.name, .arguments = if (p.arguments) |a| a.bytes else null };
    const r = switch (try s.round(io, arena, context, named, p.input_responses, p.request_state)) {
        .ok => |r| r,
        .refused => |reply| return reply,
    };
    if (task_support != .forbidden and tasks_declared) return s.callAsTask(io, arena, request, context, sink, tool, named, r);
    var call = s.newCall(io, arena, request, context, sink, r);
    const returned = handler.call(&call, named.arguments);
    const reply = try s.answerTool(io, arena, &call, returned, named, context.revision);
    return switch (tool.handling) {
        .typed => reply,
        .bound, .dynamic => owned(arena, reply),
    };
}

/// A tool call's answer: its result, the input it asks for, or its failure.
fn answerTool(s: *Server, io: Io, arena: Allocator, call: *Call, returned: Call.Error!registry.ToolResult, named: Named, revision: Revision) BuildError!Reply {
    const result = returned catch |err| return s.outcome(io, arena, call, err, named);
    return .{ .result = try Content.body(s, arena, revision, .{ .tool = .{ .result = result, .identify = true } }) };
}

// Tasks: a call that may run as one runs its handler on a task of the
// server's (a round), which the call waits on until the handler becomes a
// task (`Call.runAsTask`: the call answers with it) or answers (the call
// answers as it was asked). A task waiting for input runs another round
// once the client gave it all.

/// `-32021` for a client that did not declare the tasks extension.
fn missingTasks() Reply {
    return .{ .failure = .{
        .code = wire.missing_required_client_capability,
        .message = "Missing required client capability",
        .data = "{\"requiredCapabilities\":{\"extensions\":{\"" ++ tasks.extension ++ "\":{}}}}",
    } };
}

/// Who holds a round: the round itself, and the call waiting on it.
const Holders = aegis.units.Count(enum { holders }, u8);

/// What the call waiting on a round is told: its task now runs the round, or the handler's outcome.
const Decided = union(enum) {
    /// The task as the call answers with it, on the round's arena: once held,
    /// a task may end and be let go before the call reads it.
    detached: []const u8,
    done: Call.Error!registry.ToolResult,
};

/// One round of a task's handler.
const Run = struct {
    server: *Server,
    task: *tasks.Task,
    /// The tool whose handler the round runs, held until the round is freed:
    /// removing it waits for the round.
    tool: *registry.Tool,
    handler: *registry.ToolHandler,
    arena: std.heap.ArenaAllocator,
    context: Context,
    call: Call,
    arguments: ?[]const u8,
    /// The call waits on the round until the handler runs as a task.
    attached: bool,
    /// Whether the handler may run as a task: not when the round runs on
    /// the call's own task (no task was free).
    may_detach: bool = true,
    /// Set once the waiting call has its answer: the task, or the handler's outcome.
    decided: aegis.Signal(Decided) = .{},
    /// Who holds the round: the round itself, and the call waiting on it.
    /// The last to let go frees it.
    holders: aegis.Atomic(Holders),
    /// How the call becomes a task: the call's `task`.
    hook: Call.TaskHook = .{ .becomeFn = become },

    /// A round over `task`'s call, with the answers and state given.
    fn create(s: *Server, io: Io, task: *tasks.Task, tool: *registry.Tool, attached: bool, id: wire.Id, sink: Sink, responses: ?[]const u8, state_in: ?[]const u8) Allocator.Error!*Run {
        const run = try s.gpa.create(Run);
        errdefer s.gpa.destroy(run);
        run.* = .{
            .server = s,
            .task = task,
            .tool = tool,
            .handler = tool.handling.handler(),
            .arena = .init(s.gpa),
            .context = undefined,
            .call = undefined,
            .arguments = null,
            .attached = attached,
            .holders = .init(.fromRaw(if (attached) 2 else 1)),
        };
        errdefer run.arena.deinit();
        const a = run.arena.allocator();
        // The params were read once already, when the call came.
        const m = meta.read(a, task.params, s.jsonLimits()) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Malformed => unreachable, // unreachable: `serve` read these params before the task was made
        };
        const p = (try s.parseParams(types.CallToolParams, a, task.params)) orelse unreachable; // unreachable: `callTool` parsed these params before the task was made
        run.arguments = if (p.arguments) |args| args.bytes else null;
        run.context = .{
            .revision = .@"2026-07-28",
            .client = m.client_capabilities orelse .{},
            .client_info = m.client_info,
            // A task carries no progress or log lines.
            .log_level = if (attached) s.logLevel(m.log_level) else null,
            .progress_token = if (attached) m.progress_token else null,
            .meta = m.raw,
            .principal = task.principal,
        };
        const owned_id: wire.Id = switch (id) {
            .integer => id,
            .string => |text| .{ .string = try a.dupe(u8, text) },
        };
        run.call = .{
            .io = io,
            .arena = a,
            .context = &run.context,
            .id = owned_id,
            .sink = sink,
            .limits = s.jsonLimits(),
            .validator = s.options.validator,
            .responses = if (responses) |r| try a.dupe(u8, r) else null,
            .state_in = if (state_in) |st| try a.dupe(u8, st) else null,
            .task = &run.hook,
        };
        // Last, past every failure: the round's hold, let go when it is freed.
        s.holdAgain(io, tool);
        return run;
    }

    /// Lets go of the round; the last holder frees it.
    fn release(run: *Run) void {
        if (!run.holders.fetchSubWrapping(.fromRaw(1), .acq_rel).eql(.fromRaw(1))) return;
        run.server.letGo(run.call.io, .tools, run.tool);
        const gpa = run.server.gpa;
        run.arena.deinit();
        gpa.destroy(run);
    }
};

fn callAsTask(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink, tool: *registry.Tool, named: Named, r: Round) BuildError!Reply {
    const table = &s.task_table.?;
    const task = table.create(io, context.principal, request.params orelse "{}", tasks.now(io)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Canceled => return error.Canceled,
        error.EntropyUnavailable => return failure(.internal_error, "no entropy for a task's id"),
    };
    const run = Run.create(s, io, task, tool, true, request.id, sink, r.responses, r.state) catch |err| {
        table.destroy(task);
        return err;
    };
    defer run.release();
    table.group.concurrent(io, runRound, .{run}) catch {
        // No task to run it on: answered here, as it was asked.
        run.may_detach = false;
        runRound(run) catch |err| {
            // This request's task was canceled while the round ran on it.
            table.destroy(task);
            return err;
        };
    };
    const decided = run.decided.wait(io) catch {
        // The call was canceled: its handler stops, unless it runs as a
        // task already.
        const attached = attached: {
            var held = table.lock(io);
            defer held.deinit(io);
            if (run.attached) task.stop(io);
            break :attached run.attached;
        };
        if (attached) {
            _ = run.decided.waitUncancelable(io);
            table.destroy(task);
        }
        return error.Canceled;
    };
    const answered = switch (decided.*) {
        .done => |done| done,
        .detached => |created| return .{ .result = .{ .json = try arena.dupe(u8, created) } },
    };
    // Answered as asked: the reply is written on the call's arena before the
    // round's goes.
    defer table.destroy(task);
    const reply = try s.answerTool(io, arena, &run.call, answered, named, context.revision);
    return switch (reply) {
        .input_required => |ir| .{ .result = .{ .json = try s.inputRequiredJson(arena, ir) } },
        // What the handler returned is on the round's arena.
        .result, .failure => owned(arena, reply),
    };
}

/// The server's identity as `_meta` members, or null when it names none.
fn identityMembers(s: *const Server) ?[]const u8 {
    return if (s.options.identify) s.identity else null;
}

/// `Call.runAsTask` for a round: the task is held, and the waiting call
/// answers with it.
fn become(hook: *Call.TaskHook) Call.Error!bool {
    const run: *Run = @alignCast(@fieldParentPtr("hook", hook));
    const io = run.call.io;
    if (!run.attached) return true;
    if (!run.may_detach) return false;
    const s = run.server;
    const table = &s.task_table.?;
    var created: Writer.Allocating = .init(run.arena.allocator());
    {
        var held = table.lock(io);
        defer held.deinit(io);
        // A call canceled while it waited takes its task with it.
        if (run.task.stopping()) return error.Canceled;
        // The task begins here, however long the call has worked. Written
        // before it is held, so a task held is one its call answers with.
        const at = tasks.now(io);
        run.task.begin(at);
        tasks.write(&created.writer, run.task, .created, table.options.ttl, table.options.poll_interval, s.identityMembers()) catch return error.OutOfMemory;
        if (!try table.hold(io, held.value(), run.task, at)) return false;
        run.task.running = true;
        run.attached = false;
    }
    // From here the request is answered: nothing more goes on its stream.
    run.call.sink = .none;
    // One side decides: the round's end only while the call is attached, and here only once this
    // detached it, both under the table's lock.
    aegis.assert.invariant(run.decided.set(io, .{ .detached = created.written() }), "a round is decided once: here, once this detached it, or at its end while attached");
    return true;
}

const Outcome = union(enum) {
    done: Call.Error!registry.ToolResult,
    canceled: Io.Cancelable!void,
};

/// Runs the round's handler until it returns or its task is canceled, then
/// records what came of it. `Canceled`: the task running the round was
/// canceled (recorded as the task's cancellation, as `tasks/cancel` is);
/// on a request's own task, the request returns it.
fn runRound(run: *Run) Io.Cancelable!void {
    var stopped = false;
    const returned = answerRound(run, &stopped);
    try run.server.recordRound(run, returned);
    if (stopped) return error.Canceled;
}

/// What the round's handler returned; `stopped` set when the task running
/// the round was canceled, which the handler's `Canceled` alone does not
/// tell from `tasks/cancel`.
fn answerRound(run: *Run, stopped: *bool) Call.Error!registry.ToolResult {
    const io = run.call.io;
    var buffer: [2]Outcome = undefined;
    var select: Io.Select(Outcome) = .init(io, &buffer);
    // Both tasks end before the round's memory goes; what they return is
    // on the round's arena.
    defer select.cancelDiscard();
    select.concurrent(.done, callHandler, .{run}) catch {
        // No task to spare: the handler runs here, and a cancel it meets
        // that `tasks/cancel` did not ask for is this task's.
        const result = callHandler(run);
        if (result) |_| {} else |err| {
            if (err == error.Canceled and !run.task.stopping()) stopped.* = true;
        }
        return result;
    };
    select.concurrent(.canceled, waitCancel, .{ &run.task.cancel, io }) catch {
        const first = select.await() catch {
            stopped.* = true;
            return error.Canceled;
        };
        return first.done;
    };
    const first = select.await() catch {
        stopped.* = true;
        return error.Canceled;
    };
    return switch (first) {
        .done => |result| result,
        .canceled => error.Canceled,
    };
}

fn callHandler(run: *Run) Call.Error!registry.ToolResult {
    return run.handler.call(&run.call, run.arguments);
}

fn waitCancel(cancel: *const aegis.Signal(void), io: Io) Io.Cancelable!void {
    _ = try cancel.wait(io);
}

/// What came of a round: the waiting call's answer, or the task's next
/// status, and the next round when the handler asked for nothing.
/// `Canceled`: that next round ran on this task, and the task was canceled.
fn recordRound(s: *Server, run: *Run, returned: Call.Error!registry.ToolResult) Io.Cancelable!void {
    const table = &s.task_table.?;
    const io = run.call.io;
    const task = run.task;
    const Next = struct { again: bool, state: ?[]const u8, id: tasks.Id };
    const next: ?Next = recorded: {
        var held = table.lock(io);
        defer held.deinit(io);
        if (run.attached) break :recorded null;
        const again = s.recordOutcome(table, held.value(), run, returned) catch blk: {
            table.failOutOfMemory(held.value(), task, tasks.now(io));
            break :blk false;
        };
        task.running = again;
        // Copied: a task no round runs may be let go once the lock is.
        break :recorded .{ .again = again, .state = task.state, .id = task.id };
    };
    // Attached: the waiting call answers with the outcome.
    const n = next orelse {
        aegis.assert.invariant(run.decided.set(io, .{ .done = returned }), "a round is decided once: attached, its end decides, never `become`");
        run.release();
        return;
    };
    s.hub.changed(io, .task, &n.id, .itself);
    // Let go after the next round holds the tool: between, a remove could free it.
    defer run.release();
    if (n.again) try s.startRound(io, task, run.tool, null, n.state);
}

/// Records `returned` on the run's task (the caller holds the table's lock):
/// true when the handler is to run again at once.
fn recordOutcome(s: *Server, table: *tasks.Table, h: *tasks.Table.Held, run: *Run, returned: Call.Error!registry.ToolResult) Allocator.Error!bool {
    const io = run.call.io;
    const task = run.task;
    const at = tasks.now(io);
    const a = run.arena.allocator();
    const result = returned catch |err| switch (err) {
        error.Canceled => {
            try table.cancelled(h, task, at, "The task was cancelled");
            return false;
        },
        // A task's round sends nothing on a stream (its sink is none): a
        // handler that says its stream is gone ends the task failed.
        error.Closed => {
            try table.fail(h, task, at, "{\"code\":-32603,\"message\":\"the handler's stream is gone\"}", "the handler's stream is gone");
            return false;
        },
        error.InputRequired => {
            const call = &run.call;
            if (task.stopping()) {
                try table.cancelled(h, task, at, "The task was cancelled");
                return false;
            }
            if (call.state_out) |payload| {
                const size: aegis.units.Bytes(u32) = .fromRaw(std.math.cast(u32, payload.len) orelse std.math.maxInt(u32));
                if (size.compare(s.options.limits.state) == .gt) {
                    try table.fail(h, task, at, "{\"code\":-32603,\"message\":\"the handler's state is past the server's limit\"}", "the handler's state is past the server's limit");
                    return false;
                }
            }
            if (call.pending.items.len == 0) {
                // State kept and nothing asked: the handler runs again, a
                // few times at most.
                task.quiet_rounds += 1;
                if (task.quiet_rounds > s.options.limits.quiet_rounds) {
                    try table.fail(h, task, at, "{\"code\":-32603,\"message\":\"the handler kept asking for nothing\"}", "the handler kept asking for nothing");
                    return false;
                }
                try table.keepState(h, task, call.state_out);
                return true;
            }
            if (call.pending.items.len > s.options.limits.input_requests) {
                try table.fail(h, task, at, "{\"code\":-32603,\"message\":\"the handler asked for more input than the server allows at once\"}", "the handler asked for more input than the server allows at once");
                return false;
            }
            task.quiet_rounds = 0;
            const asked = try a.alloc(tasks.Asked, call.pending.items.len);
            for (asked, call.pending.items) |*x, pending| {
                var out: Writer.Allocating = .init(a);
                strand.json.write(&out.writer, pending.request, types.valueOptions(a, s.jsonLimits())) catch |failed| {
                    try failUnwritten(table, h, task, at, unwritten(failed));
                    return false;
                };
                x.* = .{ .key = pending.key, .request = out.written() };
            }
            try table.ask(h, task, at, asked, call.state_out);
            return false;
        },
        else => |e| {
            const reply = s.outcome(io, a, &run.call, e, .{ .method = "tools/call", .subject = "" }) catch |failed| switch (failed) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TooLong => failure(.internal_error, too_long),
                error.NotJson => failure(.internal_error, not_json),
                error.Canceled => unreachable, // unreachable: only `error.InputRequired` waits, handled above
                error.Closed => unreachable, // unreachable: `error.Closed` is handled above
            };
            const f = reply.failure;
            var out: Writer.Allocating = .init(a);
            const w = &out.writer;
            w.print("{{\"code\":{d},\"message\":", .{@backingInt(f.code)}) catch return error.OutOfMemory;
            wire.writeString(w, f.message) catch return error.OutOfMemory;
            if (f.data) |data| w.print(",\"data\":{s}", .{data}) catch return error.OutOfMemory;
            w.writeByte('}') catch return error.OutOfMemory;
            try table.fail(h, task, at, out.written(), f.message);
            return false;
        },
    };
    const body = Content.body(s, a, .@"2026-07-28", .{ .tool = .{ .result = result, .identify = false } }) catch |err| {
        try failUnwritten(table, h, task, at, err);
        return false;
    };
    try table.complete(h, task, at, try body.whole(a));
    return false;
}

/// Ends `task` failed, what its handler gave having not been written for
/// `err`; `OutOfMemory` is the caller's.
fn failUnwritten(table: *tasks.Table, h: *tasks.Table.Held, task: *tasks.Task, at: tasks.Instant, err: BuildError) Allocator.Error!void {
    switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TooLong => try table.fail(h, task, at, "{\"code\":-32603,\"message\":\"" ++ too_long ++ "\"}", too_long),
        error.NotJson => try table.fail(h, task, at, "{\"code\":-32603,\"message\":\"" ++ not_json ++ "\"}", not_json),
        error.Canceled, error.Closed => unreachable, // unreachable: writing a value waits on nothing and has no stream
    }
}

/// Starts a round of `task`'s handler with `responses` (its `inputResponses`)
/// and `state`; one that cannot start ends the task failed, as those who
/// watch it are told. `Canceled`: no task was free, the round ran on this
/// one, and this one was canceled.
fn startRound(s: *Server, io: Io, task: *tasks.Task, tool: *registry.Tool, responses: ?[]const u8, state_in: ?[]const u8) Io.Cancelable!void {
    const table = &s.task_table.?;
    const run = Run.create(s, io, task, tool, false, .{ .string = &task.id }, .none, responses, state_in) catch {
        const id = ended: {
            var held = table.lock(io);
            defer held.deinit(io);
            table.failOutOfMemory(held.value(), task, tasks.now(io));
            task.running = false;
            // Copied: a task no round runs may be let go once the lock is.
            break :ended task.id;
        };
        return s.hub.changed(io, .task, &id, .itself);
    };
    table.group.concurrent(io, runRound, .{run}) catch return runRound(run);
}

const TaskMethod = enum { get, update, cancel };

/// `tasks/get`, `tasks/update` and `tasks/cancel`, for a client that
/// declared the extension.
fn taskRequest(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, method: TaskMethod) BuildError!Reply {
    const table = if (s.task_table) |*t| t else return failure(.method_not_found, "Method not found");
    if (!context.revision.stateless()) return failure(.method_not_found, "Method not found");
    if (!context.client.hasExtension(tasks.extension, s.jsonLimits())) return missingTasks();
    const task_id = switch (method) {
        .get, .cancel => (try s.parseParams(types.TaskParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says")).task_id,
        .update => (try s.parseParams(types.UpdateTaskParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says")).task_id,
    };
    var next: ?[]const u8 = null;
    var changed = false;
    // Held from the lookup until the round holds it too.
    var tool: ?*registry.Tool = null;
    defer if (tool) |t| s.letGo(io, .tools, t);
    var task: *tasks.Task = undefined;
    var id: tasks.Id = undefined;
    {
        var held = table.lock(io);
        defer held.deinit(io);
        const h = held.value();
        task = table.find(io, h, task_id, context.principal, tasks.now(io)) orelse return failure(.invalid_params, "Failed to retrieve task: Task not found");
        // Copied: a task no round runs may be let go once the lock is.
        id = task.id;
        switch (method) {
            .get => {
                var out: Writer.Allocating = .init(arena);
                tasks.write(&out.writer, task, .polled, table.options.ttl, table.options.poll_interval, s.identityMembers()) catch return error.OutOfMemory;
                return .{ .result = .{ .json = out.written() } };
            },
            .update => {
                const p = (try s.parseParams(types.UpdateTaskParams, arena, request.params)).?;
                if (p.input_responses.bytes[0] != '{') return failure(.invalid_params, "inputResponses is not an object");
                // Before the answers are taken: where it cannot be looked
                // up, the task still waits for them.
                if (task.status() == .input_required) tool = try s.toolOf(io, task);
                next = table.answer(h, task, tasks.now(io), arena, p.input_responses.bytes, s.jsonLimits()) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Invalid => return failure(.invalid_params, "inputResponses is not an object"),
                };
                if (next != null) {
                    if (tool == null) {
                        // Its answers are taken: it ends, whatever memory there is.
                        table.fail(h, task, tasks.now(io), "{\"code\":-32602,\"message\":\"the task's tool is gone\"}", "the task's tool is gone") catch
                            table.failOutOfMemory(h, task, tasks.now(io));
                        next = null;
                    } else task.running = true;
                    changed = true;
                }
            },
            .cancel => if (!task.lifecycle.isTerminal()) {
                if (task.running) {
                    // The round sees it and ends the task cancelled.
                    task.stop(io);
                } else {
                    try table.cancelled(h, task, tasks.now(io), "The task was cancelled");
                    changed = true;
                }
            },
        }
    }
    if (changed) s.hub.changed(io, .task, &id, .itself);
    if (next) |responses| try s.startRound(io, task, tool.?, responses, task.state);
    var out: Result = .begin(s, arena, context.revision);
    try out.end(s, null, false);
    return .{ .result = try out.body() };
}

/// The task `id` as `form` writes it, or null when it is not held.
fn taskJson(s: *Server, io: Io, arena: Allocator, id: []const u8, principal: ?[]const u8, form: tasks.Form) Allocator.Error!?[]const u8 {
    const table = &s.task_table.?;
    var held = table.lock(io);
    defer held.deinit(io);
    const task = table.find(io, held.value(), id, principal, tasks.now(io)) orelse return null;
    var out: Writer.Allocating = .init(arena);
    tasks.write(&out.writer, task, form, table.options.ttl, table.options.poll_interval, s.identityMembers()) catch return error.OutOfMemory;
    return out.written();
}

/// The tool `task` calls, held (`letGo`), or null when it is gone.
fn toolOf(s: *Server, io: Io, task: *const tasks.Task) (Allocator.Error || Io.Cancelable)!?*registry.Tool {
    var scratch: std.heap.ArenaAllocator = .init(s.gpa);
    defer scratch.deinit();
    const p = (try s.parseParams(types.CallToolParams, scratch.allocator(), task.params)) orelse return null;
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    for (held.value().tools.items) |t| if (std.mem.eql(u8, t.name, p.name)) {
        t.use.calls += 1;
        return t;
    };
    return null;
}

fn unknown(arena: Allocator, comptime what: []const u8, name: []const u8) Allocator.Error!Reply {
    return failure(.invalid_params, try std.mem.concat(arena, u8, &.{ what, name }));
}

/// What reads a URI: the resource, or a template it matches.
const Reader = union(enum) {
    resource: *registry.Resource,
    template: *registry.Template,

    fn handler(r: Reader) *registry.ReadHandler {
        return switch (r) {
            inline else => |entry| entry.handling.handler(),
        };
    }

    fn release(r: Reader, s: *Server, io: Io) void {
        switch (r) {
            .resource => |entry| s.letGo(io, .resources, entry),
            .template => |entry| s.letGo(io, .templates, entry),
        }
    }
};

/// What reads `uri` for the request, held (`Reader.release`), or null when
/// nothing does.
fn readerOf(s: *Server, io: Io, context: *const Context, uri: []const u8) Io.Cancelable!?Reader {
    var held = try s.lists.acquire(io);
    defer held.deinit(io);
    const l = held.value();
    // Held past the lock: removing what is found waits for this read.
    for (l.resources.items) |res| if (std.mem.eql(u8, res.uri, uri)) {
        if (!s.admitted(context, .resources, res.uri)) return null;
        res.use.calls += 1;
        return .{ .resource = res };
    };
    for (l.templates.items) |t| if (matches(t.uri_template, uri)) {
        if (!s.admitted(context, .templates, t.uri_template)) return null;
        t.use.calls += 1;
        return .{ .template = t };
    };
    return null;
}

fn readResource(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const p = try s.parseParams(types.ReadResourceParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says");
    const reader = try s.readerOf(io, context, p.uri) orelse return try notFound(arena, context.revision, p.uri);
    defer reader.release(s, io);
    const named: Named = .{ .method = request.method, .subject = p.uri };
    const r = switch (try s.round(io, arena, context, named, p.input_responses, p.request_state)) {
        .ok => |r| r,
        .refused => |reply| return reply,
    };
    var call = s.newCall(io, arena, request, context, sink, r);
    switch (reader) {
        .resource => {},
        // Matched as it was found, and held since: it matches still.
        .template => |t| call.variables = try template.variables(arena, t.uri_template, p.uri) orelse &.{},
    }
    const result = reader.handler().read(&call, p.uri) catch |err| switch (err) {
        error.NotFound => return try notFound(arena, context.revision, p.uri),
        else => |e| return s.outcome(io, arena, &call, e, named),
    };
    // An empty list would read as a resource with nothing in it (2026-07-28
    // resources: MUST NOT for one that does not exist).
    if (result.contents.len == 0) return try notFound(arena, context.revision, p.uri);
    return owned(arena, .{ .result = try Content.body(s, arena, context.revision, .{ .resource = .{ .contents = result.contents, .private = s.options.filter != null } }) });
}

/// A resource that does not exist: `-32602` under 2026-07-28, `-32002`
/// before it, naming the URI.
fn notFound(arena: Allocator, revision: Revision, uri: []const u8) Allocator.Error!Reply {
    var out: Writer.Allocating = .init(arena);
    out.writer.writeAll("{\"uri\":") catch return error.OutOfMemory;
    wire.writeString(&out.writer, uri) catch return error.OutOfMemory;
    out.writer.writeByte('}') catch return error.OutOfMemory;
    return .{ .failure = .{
        .code = if (revision.stateless()) .invalid_params else wire.resource_not_found,
        .message = "Resource not found",
        .data = out.written(),
    } };
}

/// Whether `uri` matches the RFC 6570 template `pattern`: literal text
/// matches itself, `{name}` one or more characters but `/`, `{+name}` and
/// `{#name}` one or more of any.
pub const matches = template.matches;

fn getPrompt(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const p = try s.parseParams(types.GetPromptParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says");
    const prompt = found: {
        var held = s.lists.acquire(io) catch return error.Canceled;
        defer held.deinit(io);
        for (held.value().prompts.items) |item| if (std.mem.eql(u8, item.name, p.name)) {
            // Held past the lock: removing the prompt waits for this call.
            item.use.calls += 1;
            break :found item;
        };
        break :found null;
    } orelse return try unknown(arena, "Unknown prompt: ", p.name);
    defer s.letGo(io, .prompts, prompt);
    if (!s.admitted(context, .prompts, p.name)) return try unknown(arena, "Unknown prompt: ", p.name);
    const handler = prompt.handling.handler();
    const required = prompt.required;
    for (required) |name| {
        const given = if (p.arguments) |a| has(a.bytes, name, s.jsonLimits()) else false;
        if (!given) return failure(.invalid_params, try std.mem.concat(arena, u8, &.{ "Missing required argument: ", name }));
    }
    const named: Named = .{ .method = request.method, .subject = p.name, .arguments = if (p.arguments) |a| a.bytes else null };
    const r = switch (try s.round(io, arena, context, named, p.input_responses, p.request_state)) {
        .ok => |r| r,
        .refused => |reply| return reply,
    };
    var call = s.newCall(io, arena, request, context, sink, r);
    const result = handler.get(&call, named.arguments) catch |err|
        return s.outcome(io, arena, &call, err, named);
    var out: Result = .begin(s, arena, context.revision);
    if (result.description) |d| try out.field("description", d);
    try out.field("messages", result.messages);
    try out.end(s, null, false);
    return .{ .result = try out.body() };
}

/// The params of a method of the program's own: what is its handler's, and
/// what a retry carried.
const Parted = struct {
    own: []const u8,
    responses: ?Raw = null,
    state: ?[]const u8 = null,
};

/// `params` parted, or null where they are not what a request carries.
fn part(s: *const Server, arena: Allocator, params: ?[]const u8) Allocator.Error!?Parted {
    const object = params orelse return .{ .own = "{}" };
    var parted: Parted = .{ .own = "" };
    var out: Writer.Allocating = try .initCapacity(arena, object.len);
    const w = &out.writer;
    w.writeByte('{') catch return error.OutOfMemory;
    var first = true;
    var members: strand.json.Members = undefined;
    members.init(object, .{ .limits = s.jsonLimits() });
    while (members.next() catch return null) |m| {
        if (m.is("_meta")) continue;
        if (m.is("inputResponses")) {
            parted.responses = .{ .bytes = m.value };
            continue;
        }
        if (m.is("requestState")) {
            parted.state = strand.json.parseLeaky([]const u8, arena, m.value, types.readOptions(s.jsonLimits())) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return null,
            };
            continue;
        }
        if (!first) w.writeByte(',') catch return error.OutOfMemory;
        first = false;
        w.writeAll(object[m.start..m.valueEnd()]) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    parted.own = out.written();
    return parted;
}

/// A method the protocol does not have: the program's own, if it added it.
fn callMethod(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const method = found: {
        var held = s.lists.acquire(io) catch return error.Canceled;
        defer held.deinit(io);
        for (held.value().methods.items) |item| if (std.mem.eql(u8, item.name, request.method)) {
            // Held past the lock: removing the method waits for this call.
            item.use.calls += 1;
            break :found item;
        };
        break :found null;
    } orelse return failure(.method_not_found, "Method not found");
    defer s.letGo(io, .methods, method);
    if (!s.admitted(context, .methods, request.method)) return failure(.method_not_found, "Method not found");
    const parted = try s.part(arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says");
    const named: Named = .{ .method = request.method, .subject = "", .arguments = parted.own };
    const r = switch (try s.round(io, arena, context, named, parted.responses, parted.state)) {
        .ok => |r| r,
        .refused => |reply| return reply,
    };
    var call = s.newCall(io, arena, request, context, sink, r);
    const result = method.handling.handler().call(&call, parted.own) catch |err| return s.outcome(io, arena, &call, err, named);
    var out: Result = .begin(s, arena, context.revision);
    try out.splice(result.bytes, method.cache != null and context.revision.stateless());
    try out.end(s, method.cache, s.options.filter != null);
    return .{ .result = try out.body() };
}

fn has(object: []const u8, name: []const u8, limits: strand.core.Limits) bool {
    var members: strand.json.Members = undefined;
    members.init(object, .{ .limits = limits });
    while (members.next() catch return false) |m| if (m.is(name)) return !std.mem.eql(u8, m.value, "null");
    return false;
}

fn complete(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const completer = s.completer orelse return failure(.method_not_found, "Method not found");
    const p = try s.parseParams(types.CompleteParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says");
    const admits = switch (p.ref) {
        .prompt => |prompt| s.admitted(context, .prompts, prompt.name),
        .resource => |resource| try s.mayComplete(io, context, resource.uri),
    };
    if (!admits) return failure(.invalid_params, "nothing to complete there");
    var call = s.newCall(io, arena, request, context, sink, .{ .responses = null, .state = null });
    const completion: types.Completion = completer.complete(&call, p) catch |err| switch (err) {
        error.NotFound => return failure(.invalid_params, "nothing to complete there"),
        else => |e| return s.outcome(io, arena, &call, e, .{ .method = request.method, .subject = "" }),
    };
    var out: Result = .begin(s, arena, context.revision);
    // At most 100 values in one answer (2025-11-25 completion: MUST NOT exceed).
    const capped = completion.values.len > 100;
    try out.field("completion", types.Completion{
        .values = if (capped) completion.values[0..100] else completion.values,
        .total = if (capped) completion.total orelse completion.values.len else completion.total,
        .has_more = if (capped) true else completion.has_more,
    });
    try out.end(s, null, false);
    return .{ .result = try out.body() };
}

/// `subscriptions/listen`: acknowledges what it will send, then sends each
/// change as it comes, until the transport ends the stream (`Sink.end`: the
/// client canceled the request or left; nothing is answered) or the server
/// closes (answered `complete`).
fn listen(s: *Server, io: Io, arena: Allocator, request: wire.Request, context: *const Context, sink: Sink) BuildError!Reply {
    const p = try s.parseParams(types.ListenParams, arena, request.params) orelse return failure(.invalid_params, "params are not what the schema says");
    const caps = try s.capabilitiesNow(io);
    var listener: subscriptions.Listener = .{ .lists = .empty };
    defer listener.deinit(s.gpa);
    var agreed: types.SubscriptionFilter = .{};
    if ((p.notifications.tools_list_changed orelse false) and caps.tools != null) {
        listener.lists.insert(.tools);
        agreed.tools_list_changed = true;
    }
    if ((p.notifications.prompts_list_changed orelse false) and caps.prompts != null) {
        listener.lists.insert(.prompts);
        agreed.prompts_list_changed = true;
    }
    if ((p.notifications.resources_list_changed orelse false) and caps.resources != null) {
        listener.lists.insert(.resources);
        agreed.resources_list_changed = true;
    }
    if (p.notifications.resource_subscriptions) |uris| if (caps.resources != null) {
        var held: std.ArrayList([]const u8) = .empty;
        for (uris) |uri| {
            if (!try s.mayRead(io, context, uri)) continue;
            listener.watch(io, s.gpa, .resource, uri, s.options.limits.watched) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                error.TooMany => return failure(.invalid_params, "more resources than one stream may watch"),
            };
            try held.append(arena, uri);
        }
        agreed.resource_subscriptions = held.items;
    };
    if (p.notifications.task_ids) |ids| if (s.task_table) |*table| {
        // Task statuses go only to a client that declared the extension
        // (tasks extension: status notifications).
        if (!context.client.hasExtension(tasks.extension, s.jsonLimits())) return missingTasks();
        var held: std.ArrayList([]const u8) = .empty;
        for (ids) |id| {
            const known = known: {
                var guard = table.lock(io);
                defer guard.deinit(io);
                break :known table.find(io, guard.value(), id, context.principal, tasks.now(io)) != null;
            };
            if (!known) continue;
            listener.watch(io, s.gpa, .task, id, s.options.limits.watched) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                error.TooMany => return failure(.invalid_params, "more tasks than one stream may watch"),
            };
            try held.append(arena, id);
        }
        agreed.task_ids = held.items;
    };
    s.hub.add(io, s.gpa, &listener, s.options.limits.listeners) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Canceled => return error.Canceled,
        error.TooMany => return failure(.internal_error, "too many open streams"),
    };
    defer s.hub.remove(io, &listener);
    // Ended before it started: the client canceled it, or its input ended.
    if (sink.end) |end| if (!end.attach(io, &listener)) return error.Closed;
    defer if (sink.end) |end| end.detach(io);

    const tag = try subscriptionMeta(arena, request.id);
    try s.notify(io, arena, sink, wire.notifications.acknowledged, .{ .notifications = agreed }, tag);
    var seen: u32 = 0;
    while (true) {
        const timeout: Io.Timeout = if (sink.keep_alive) |every| .{ .duration = .{ .raw = aegis.units.clampSpan(every), .clock = .awake } } else .none;
        seen = (listener.wait(io, seen, timeout) catch return error.Canceled) orelse {
            // Quiet for a while: a comment keeps the stream open, and a
            // stream the client left fails to take it.
            try sink.keepAlive(io);
            continue;
        };
        // Ended by its client: nothing more is written, and nothing answered.
        if (listener.ended(io)) return error.Closed;
        var turn: std.heap.ArenaAllocator = .init(s.gpa);
        defer turn.deinit();
        try s.notifyChanges(io, turn.allocator(), &listener, context, sink, tag);
        if (listener.closed(io)) break;
    }
    var out: Writer.Allocating = .init(arena);
    out.writer.print("{{\"resultType\":\"complete\",\"_meta\":{{{s}}}}}", .{tag}) catch return error.OutOfMemory;
    return .{ .result = .{ .json = out.written() } };
}

/// Writes what `listener` has pending, a notification each, `tag` in each
/// one's `_meta` as `notify` takes it.
pub fn notifyChanges(s: *Server, io: Io, arena: Allocator, listener: *subscriptions.Listener, context: *const Context, sink: Sink, tag: []const u8) HandleError!void {
    const taken = try listener.take(io, arena) orelse return;
    for ([_]subscriptions.Kind{ .tools, .prompts, .resources }) |kind| {
        if (taken.lists.contains(kind)) try s.notify(io, arena, sink, notice.listChanged(kind), .{}, tag);
    }
    for (taken.resources) |uri| try s.notify(io, arena, sink, wire.notifications.updated, .{ .uri = uri }, tag);
    for (taken.tasks) |id| if (try s.taskJson(io, arena, id, context.principal, .notified)) |json| {
        try s.notify(io, arena, sink, wire.notifications.task, Raw{ .bytes = json }, tag);
    };
}

/// `"io.modelcontextprotocol/subscriptionId":<id>`.
fn subscriptionMeta(arena: Allocator, id: wire.Id) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    out.writer.writeAll("\"" ++ meta.subscription_id ++ "\":") catch return error.OutOfMemory;
    id.write(&out.writer) catch return error.OutOfMemory;
    return out.written();
}

/// Sends a notification whose params are `params` plus `_meta` holding
/// `tag` (members, without braces) when it is not empty. `Closed`: the
/// stream is gone, and nothing is answered.
pub fn notify(s: *const Server, io: Io, arena: Allocator, sink: Sink, method: []const u8, params: anytype, tag: []const u8) HandleError!void {
    var out: Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.writeAll("{\"jsonrpc\":\"2.0\",\"method\":") catch return error.OutOfMemory;
    wire.writeString(w, method) catch return error.OutOfMemory;
    w.writeAll(",\"params\":") catch return error.OutOfMemory;
    const at = out.written().len;
    types.writeObject(w, params, types.valueOptions(arena, s.jsonLimits())) catch return error.OutOfMemory;
    if (tag.len != 0) {
        // Into the params object, before its closing brace.
        const empty = out.written().len - at == 2;
        out.shrinkRetainingCapacity(out.written().len - 1);
        if (!empty) w.writeByte(',') catch return error.OutOfMemory;
        w.print("\"_meta\":{{{s}}}}}", .{tag}) catch return error.OutOfMemory;
    }
    w.writeByte('}') catch return error.OutOfMemory;
    try sink.send(io, out.written());
}
