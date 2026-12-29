//! What a server offers, each kept as the JSON `*/list` writes for it, made
//! once when it is added, and the handler that serves it, its types erased.
//! A typed handler's schemas are derived from its types at compile time by
//! strand; a dynamic one gives its own.
const std = @import("std");
const strand = @import("strand");
const types = @import("types.zig");
const Call = @import("Call.zig");
const Validator = @import("Validator.zig");

const Allocator = std.mem.Allocator;
const Raw = strand.json.Raw;

/// What a tool returns: content for the model, structured content for a
/// program, and whether it is an error the model may correct.
pub const ToolResult = struct {
    /// A text block, written before `content`: the common answer, with
    /// nothing to allocate for it.
    text: ?[]const u8 = null,
    content: []const types.ContentBlock = &.{},
    /// One JSON value, matching the tool's output schema when it has one.
    structured: ?Raw = null,
    is_error: bool = false,
    /// The result's `_meta`, one JSON object: what a program or an
    /// extension reads beside the content. The server's identity is the
    /// server's to write.
    meta: ?Raw = null,

    pub fn ofText(s: []const u8) ToolResult {
        return .{ .text = s };
    }

    /// An execution error: the model reads `message` and may try again.
    pub fn failure(message: []const u8) ToolResult {
        return .{ .text = message, .is_error = true };
    }
};

/// How a tool is listed. Its schemas are its handler's types' unless given
/// here, as JSON, kept byte for byte (`$schema`, `$defs` and any 2020-12
/// keyword).
pub const ToolSpec = struct {
    name: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    annotations: ?types.ToolAnnotations = null,
    icons: ?[]const types.Icon = null,
    input_schema: ?[]const u8 = null,
    output_schema: ?[]const u8 = null,
    /// The tool's `_meta`, one JSON object.
    meta: ?[]const u8 = null,
    /// Whether a call may run as a task (the tasks extension).
    task: TaskSupport = .forbidden,
    /// Whether `tools/list` names the tool. False: a client that knows its
    /// name may call it, no list shows it, and no client is told that it was
    /// added or removed.
    listed: bool = true,
};

/// Whether a tool's calls may run as tasks: the handler decides per call
/// with `Call.runAsTask`, when the client declared the extension.
pub const TaskSupport = enum {
    /// Every call is answered as it is asked.
    forbidden,
    /// A call may run as a task.
    optional,
    /// A call must be able to run as a task: a client that did not declare
    /// the extension is refused (`-32021`) before the handler runs.
    required,
};

/// A handler whose types are erased: `arguments` is the call's arguments
/// object as written, or null. Its owner embeds it and recovers itself
/// with `@fieldParentPtr`.
pub const ToolHandler = struct {
    callFn: *const fn (h: *ToolHandler, call: *Call, arguments: ?[]const u8) Call.Error!ToolResult,

    pub fn call(h: *ToolHandler, c: *Call, arguments: ?[]const u8) Call.Error!ToolResult {
        return h.callFn(h, c, arguments);
    }
};

/// An entry's handler: a typed one the entry holds (`typedTool`,
/// `typedPrompt`), one bound to a context, which the entry owns
/// (`boundTool`, `boundPrompt`, `boundRead`), or one the application owns
/// and keeps.
pub fn Handling(comptime Handler: type) type {
    return union(enum) {
        typed: Handler,
        bound: Bound(Handler),
        dynamic: *Handler,

        /// The handler, where it stays: the entry's own, or the application's.
        pub fn handler(h: *@This()) *Handler {
            return switch (h.*) {
                .typed => |*own| own,
                .bound => |b| b.handler,
                .dynamic => |given| given,
            };
        }

        /// Frees what the entry owns of its handler.
        pub fn deinit(h: @This(), gpa: Allocator) void {
            switch (h) {
                .bound => |b| b.deinit(gpa),
                .typed, .dynamic => {},
            }
        }
    };
}

/// A handler function and the context it is given at each call, on the
/// allocator that made it, their types erased.
pub fn Bound(comptime Handler: type) type {
    return struct {
        handler: *Handler,
        /// Private: frees the binding, whose types it knows.
        destroyFn: *const fn (h: *Handler, gpa: Allocator) void,

        pub fn deinit(b: @This(), gpa: Allocator) void {
            b.destroyFn(b.handler, gpa);
        }
    };
}

/// What a `Bound` handler is within: the handler, and the context beside it.
fn Binding(comptime Handler: type, comptime Context: type) type {
    return struct {
        handler: Handler,
        context: Context,

        const Self = @This();

        fn create(gpa: Allocator, handler: Handler, context: Context) Allocator.Error!Bound(Handler) {
            const b = try gpa.create(Self);
            b.* = .{ .handler = handler, .context = context };
            return .{ .handler = &b.handler, .destroyFn = destroy };
        }

        fn of(h: *Handler) *Self {
            return @alignCast(@fieldParentPtr("handler", h));
        }

        fn destroy(h: *Handler, gpa: Allocator) void {
            gpa.destroy(of(h));
        }
    };
}

/// The calls running an entry's handler, kept under the server's lock on
/// its lists: a remove waits for them, so it frees no handler a call runs.
pub const Use = struct {
    /// The calls that found the entry and run, or will run, its handler: a
    /// tool's call, a task's round, a prompt's get, a resource's read.
    calls: u32 = 0,
    /// Unlinked by a remove canceled while it waited: the last call to end
    /// frees the entry.
    orphaned: bool = false,
};

pub const Tool = struct {
    name: []const u8,
    /// The `Tool` object, as `tools/list` writes it.
    listed: []const u8,
    /// Whether every list leaves it out (`ToolSpec.listed` false).
    hidden: bool = false,
    handling: Handling(ToolHandler),
    /// The arguments its schema mirrors into `Mcp-Param-{name}` headers.
    headers: []const HeaderParam = &.{},
    task: TaskSupport = .forbidden,
    /// The input schema it was given (`ToolSpec.input_schema`), compiled:
    /// what a call's arguments are checked against before its handler
    /// runs. Null for a schema derived from the handler's type, which
    /// decoding checks, and on a server without a validator.
    input: ?Validator.Compiled = null,
    use: Use = .{},
};

/// An argument a tool's input schema marks with `x-mcp-header`: an HTTP
/// client sends its value as `Mcp-Param-{name}` too, and the server holds
/// the two to each other.
pub const HeaderParam = struct {
    /// The header's name after `Mcp-Param-`.
    name: []const u8,
    /// The argument's place: the property names from the root.
    path: []const []const u8,
    kind: Kind,

    pub const Kind = enum { string, integer, boolean };
};

/// The `x-mcp-header` marks of an input schema, on `gpa`, or
/// `error.InvalidSchema` for a mark 2026-07-28 does not allow: not a token,
/// two that differ only in case, on a property that is not a string, an
/// integer or a boolean, or reached other than through `properties`.
pub fn headerParams(gpa: Allocator, schema: []const u8, limits: strand.core.Limits) (Allocator.Error || error{InvalidSchema})![]const HeaderParam {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const root = strand.json.parseLeaky(strand.json.Value, arena.allocator(), schema, .{ .limits = limits }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidSchema,
    };
    var found: std.ArrayList(HeaderParam) = .empty;
    errdefer {
        for (found.items) |p| freeHeaderParam(gpa, p);
        found.deinit(gpa);
    }
    try collectHeaders(gpa, &found, root, &.{});
    if (!marksThroughProperties(root, .root)) return error.InvalidSchema;
    // Sorted, each beside its like: a schema may mark as many properties as
    // a message holds.
    const names = try arena.allocator().alloc([]const u8, found.items.len);
    for (names, found.items) |*n, p| n.* = try std.ascii.allocLowerString(arena.allocator(), p.name);
    std.mem.sortUnstable([]const u8, names, {}, lessThan);
    for (names[0..names.len -| 1], names[@min(names.len, 1)..]) |a, b| {
        if (std.mem.eql(u8, a, b)) return error.InvalidSchema;
    }
    return found.toOwnedSlice(gpa);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Frees what `headerParams` returned.
pub fn freeHeaderParams(gpa: Allocator, params: []const HeaderParam) void {
    for (params) |p| freeHeaderParam(gpa, p);
    gpa.free(params);
}

fn freeHeaderParam(gpa: Allocator, p: HeaderParam) void {
    gpa.free(p.name);
    freePath(gpa, p.path);
}

fn freePath(gpa: Allocator, path: []const []const u8) void {
    for (path) |step| gpa.free(step);
    gpa.free(path);
}

fn get(object: anytype, key: []const u8) ?strand.json.Value {
    for (object) |m| if (std.mem.eql(u8, m.key, key)) return m.value;
    return null;
}

fn collectHeaders(gpa: Allocator, found: *std.ArrayList(HeaderParam), schema: strand.json.Value, path: []const []const u8) (Allocator.Error || error{InvalidSchema})!void {
    if (schema != .object) return;
    const properties = get(schema.object, "properties") orelse return;
    if (properties != .object) return;
    for (properties.object) |p| {
        if (p.value != .object) continue;
        const here = try std.mem.concat(gpa, []const u8, &.{ path, &.{p.key} });
        defer gpa.free(here);
        if (get(p.value.object, "x-mcp-header")) |mark| {
            if (mark != .string or !token(mark.string)) return error.InvalidSchema;
            const t = get(p.value.object, "type") orelse return error.InvalidSchema;
            if (t != .string) return error.InvalidSchema;
            const kind = std.meta.stringToEnum(HeaderParam.Kind, t.string) orelse return error.InvalidSchema;
            try found.ensureUnusedCapacity(gpa, 1);
            const steps = try gpa.alloc([]const u8, here.len);
            var filled: usize = 0;
            errdefer {
                for (steps[0..filled]) |step| gpa.free(step);
                gpa.free(steps);
            }
            for (steps, here) |*step, name| {
                step.* = try gpa.dupe(u8, name);
                filled += 1;
            }
            found.appendAssumeCapacity(.{ .name = try gpa.dupe(u8, mark.string), .path = steps, .kind = kind });
        }
        try collectHeaders(gpa, found, p.value, here);
    }
}

/// How a schema is reached from the root: the root itself, `properties`
/// alone, or anything else on the way (`items`, `oneOf`, `$defs`).
const Reached = enum { root, properties, otherwise };

/// Whether every `x-mcp-header` in `schema`, `reached` so, is on a schema
/// reached through `properties` alone.
fn marksThroughProperties(schema: strand.json.Value, reached: Reached) bool {
    switch (schema) {
        .object => |object| {
            for (object) |m| {
                if (std.mem.eql(u8, m.key, "x-mcp-header") and reached != .properties) return false;
                if (std.mem.eql(u8, m.key, "properties")) {
                    const below: Reached = if (reached == .otherwise) .otherwise else .properties;
                    if (m.value == .object) for (m.value.object) |p| {
                        if (!marksThroughProperties(p.value, below)) return false;
                    };
                    continue;
                }
                if (!marksThroughProperties(m.value, .otherwise)) return false;
            }
            return true;
        },
        .array => |items| {
            for (items) |item| if (!marksThroughProperties(item, .otherwise)) return false;
            return true;
        },
        else => return true,
    }
}

/// RFC 9110's `1*tchar`.
fn token(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| {
        const ok = std.ascii.isAlphanumeric(c) or std.mem.findScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
        if (!ok) return false;
    }
    return true;
}

/// How a resource is listed to clients. `uri` is what they read it by, and
/// `name` what they call it.
pub const ResourceSpec = struct {
    uri: []const u8,
    name: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    mime_type: ?[]const u8 = null,
    size: ?u64 = null,
    annotations: ?types.Annotations = null,
    icons: ?[]const types.Icon = null,
    meta: ?[]const u8 = null,
    /// Whether `resources/list` names the resource. False: a client that
    /// knows its URI may read and watch it, no list shows it, and no client
    /// is told that it was added or removed.
    listed: bool = true,
};

/// How a family of resources is listed to clients: each URI that
/// `uri_template` (RFC 6570) matches is one of them.
pub const TemplateSpec = struct {
    uri_template: []const u8,
    name: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    mime_type: ?[]const u8 = null,
    annotations: ?types.Annotations = null,
    icons: ?[]const types.Icon = null,
    meta: ?[]const u8 = null,
};

/// What reading a resource gives: its contents, one or more.
pub const ReadResult = struct {
    contents: []const types.ResourceContents,
};

/// Reads a resource. Its owner embeds it and recovers itself with
/// `@fieldParentPtr`.
pub const ReadHandler = struct {
    /// `uri` is the URI asked for, which a template matched.
    readFn: *const fn (h: *ReadHandler, call: *Call, uri: []const u8) Call.Error!ReadResult,

    pub fn read(h: *ReadHandler, call: *Call, uri: []const u8) Call.Error!ReadResult {
        return h.readFn(h, call, uri);
    }
};

pub const Resource = struct {
    uri: []const u8,
    listed: []const u8,
    /// Whether every list leaves it out (`ResourceSpec.listed` false).
    hidden: bool = false,
    handling: Handling(ReadHandler),
    use: Use = .{},
};

pub const Template = struct {
    uri_template: []const u8,
    listed: []const u8,
    handling: Handling(ReadHandler),
    use: Use = .{},
};

/// How a prompt is listed to clients, and which arguments it takes.
pub const PromptSpec = struct {
    name: []const u8,
    title: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// Null: derived from a typed handler's argument struct.
    arguments: ?[]const types.PromptArgument = null,
    icons: ?[]const types.Icon = null,
    meta: ?[]const u8 = null,
};

/// What getting a prompt gives: the messages to put before the model.
pub const PromptResult = struct {
    description: ?[]const u8 = null,
    messages: []const types.PromptMessage,
};

/// Gets a prompt. Its owner embeds it and recovers itself with
/// `@fieldParentPtr`.
pub const PromptHandler = struct {
    /// `arguments` is the request's arguments object (names to strings), or null.
    getFn: *const fn (h: *PromptHandler, call: *Call, arguments: ?[]const u8) Call.Error!PromptResult,

    pub fn get(h: *PromptHandler, call: *Call, arguments: ?[]const u8) Call.Error!PromptResult {
        return h.getFn(h, call, arguments);
    }
};

pub const Prompt = struct {
    name: []const u8,
    listed: []const u8,
    /// The names of the arguments that must be given.
    required: []const []const u8,
    handling: Handling(PromptHandler),
    use: Use = .{},
};

/// A method of a program's own, or of an extension's.
pub const MethodSpec = struct {
    /// The method's name, as requests name it: `com.example/find`.
    name: []const u8,
    /// How long a 2026-07-28 client may keep an answer, and who may share
    /// it. Null: the answer says nothing of it.
    cache: ?types.CacheHint = null,
};

/// Answers a method of a program's own. Its owner embeds it and recovers
/// itself with `@fieldParentPtr`.
pub const MethodHandler = struct {
    /// `params` is the request's params object, without what is the
    /// protocol's in it (`_meta`, which `Call.context` has, and what a retry
    /// carries). The result is one JSON object.
    callFn: *const fn (h: *MethodHandler, call: *Call, params: []const u8) Call.Error!Raw,

    pub fn call(h: *MethodHandler, c: *Call, params: []const u8) Call.Error!Raw {
        return h.callFn(h, c, params);
    }
};

/// A method added (`Server.addMethod`).
pub const Method = struct {
    name: []const u8,
    cache: ?types.CacheHint,
    handling: Handling(MethodHandler),
    use: Use = .{},
};

/// `Tool` JSON for `spec`, on `gpa`.
pub fn listTool(gpa: Allocator, limits: strand.core.Limits, spec: ToolSpec, input_schema: []const u8, output_schema: ?[]const u8) (Allocator.Error || error{InvalidSchema})![]const u8 {
    try checkObject(input_schema, limits);
    if (output_schema) |s| try checkObject(s, limits);
    const Listed = struct {
        name: []const u8,
        title: ?[]const u8,
        description: ?[]const u8,
        inputSchema: Raw,
        outputSchema: ?Raw,
        annotations: ?types.ToolAnnotations,
        icons: ?[]const types.Icon,
        _meta: ?Raw,
    };
    return encode(gpa, limits, Listed{
        .name = spec.name,
        .title = spec.title,
        .description = spec.description,
        .inputSchema = .{ .bytes = input_schema },
        .outputSchema = if (output_schema) |s| .{ .bytes = s } else null,
        .annotations = spec.annotations,
        .icons = spec.icons,
        ._meta = try objectOf(spec.meta, limits),
    });
}

pub fn listResource(gpa: Allocator, limits: strand.core.Limits, spec: ResourceSpec) (Allocator.Error || error{InvalidSchema})![]const u8 {
    return encode(gpa, limits, types.Resource{
        .uri = spec.uri,
        .name = spec.name,
        .title = spec.title,
        .description = spec.description,
        .mime_type = spec.mime_type,
        .annotations = spec.annotations,
        .size = spec.size,
        .icons = spec.icons,
        .meta = try objectOf(spec.meta, limits),
    });
}

pub fn listTemplate(gpa: Allocator, limits: strand.core.Limits, spec: TemplateSpec) (Allocator.Error || error{InvalidSchema})![]const u8 {
    return encode(gpa, limits, types.ResourceTemplate{
        .uri_template = spec.uri_template,
        .name = spec.name,
        .title = spec.title,
        .description = spec.description,
        .mime_type = spec.mime_type,
        .annotations = spec.annotations,
        .icons = spec.icons,
        .meta = try objectOf(spec.meta, limits),
    });
}

pub fn listPrompt(gpa: Allocator, limits: strand.core.Limits, spec: PromptSpec, arguments: []const types.PromptArgument) (Allocator.Error || error{InvalidSchema})![]const u8 {
    return encode(gpa, limits, types.Prompt{
        .name = spec.name,
        .title = spec.title,
        .description = spec.description,
        .arguments = if (arguments.len == 0) null else arguments,
        .icons = spec.icons,
        .meta = try objectOf(spec.meta, limits),
    });
}

fn encode(gpa: Allocator, limits: strand.core.Limits, value: anytype) (Allocator.Error || error{InvalidSchema})![]const u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    strand.json.write(&out.writer, value, types.valueOptions(gpa, limits)) catch |err| return switch (err) {
        error.WriteFailed, error.OutOfMemory => error.OutOfMemory,
        // Text that is not UTF-8, or an entry past the server's limits.
        else => error.InvalidSchema,
    };
    return out.toOwnedSlice();
}

/// A `_meta` given, as it is written.
fn objectOf(given: ?[]const u8, limits: strand.core.Limits) error{InvalidSchema}!?Raw {
    const bytes = given orelse return null;
    try checkObject(bytes, limits);
    return .{ .bytes = bytes };
}

/// A schema, a `_meta`, or an extension's settings, given as JSON must be
/// one object.
pub fn checkObject(bytes: []const u8, limits: strand.core.Limits) error{InvalidSchema}!void {
    var members: strand.json.Members = undefined;
    members.init(bytes, .{ .limits = limits });
    _ = members.finish() catch return error.InvalidSchema;
}

// Typed handlers.

/// The input schema of a tool whose handler takes `Args`.
pub fn inputSchema(comptime Args: type) []const u8 {
    if (Args == void) return "{\"type\":\"object\",\"additionalProperties\":false}";
    if (@typeInfo(Args) != .@"struct" or @typeInfo(Args).@"struct".is_tuple)
        @compileError("a tool's arguments are a struct: MCP's input schema is an object");
    return comptime strand.json.schema.of(Args, .{ .dialect = false });
}

/// The output schema of a tool whose handler returns `Out`, or null when it
/// returns content rather than structured data.
pub fn outputSchema(comptime Out: type) ?[]const u8 {
    if (Out == ToolResult or Out == []const u8 or Out == void) return null;
    if (@typeInfo(Out) != .@"struct" or @typeInfo(Out).@"struct".is_tuple)
        @compileError("a tool's structured output is a struct: MCP's output schema is an object");
    return comptime strand.json.schema.of(Out, .{ .dialect = false, .direction = .encode });
}

/// What a handler function takes and returns: `fn (*Call) E!Out` or
/// `fn (*Call, Args) E!Out`.
pub fn Signature(comptime handler: anytype) type {
    return SignatureAfter(handler, 0, "a handler is fn (*parley.Call) or fn (*parley.Call, Args)");
}

/// What a handler function given a context takes and returns:
/// `fn (Context, *Call) E!Out` or `fn (Context, *Call, Args) E!Out`.
pub fn BoundSignature(comptime handler: anytype) type {
    return SignatureAfter(handler, 1, "a handler given a context is fn (Context, *parley.Call) or fn (Context, *parley.Call, Args)");
}

/// The signature of a handler whose `*Call` comes after `before` parameters.
fn SignatureAfter(comptime handler: anytype, comptime before: usize, comptime form: []const u8) type {
    const info = @typeInfo(@TypeOf(handler)).@"fn";
    if (info.param_types.len <= before or info.param_types[before] != *Call or info.param_types.len > before + 2)
        @compileError(form);
    const R = info.return_type.?;
    if (@typeInfo(R) != .error_union) @compileError("a handler returns an error union: it may be canceled");
    return struct {
        /// The type of the context the handler is given, `void` for none.
        pub const Context = if (before == 0) void else info.param_types[0] orelse @compileError(form);
        pub const Args = if (info.param_types.len == before + 2) info.param_types[before + 1].? else void;
        pub const Out = @typeInfo(R).error_union.payload;
        pub const HandlerError = @typeInfo(R).error_union.error_set;
    };
}

/// `handler` as a `ToolHandler`: its arguments decoded with strand (a
/// decode failure is an execution error naming the field, which the model
/// can correct), its result turned into a `ToolResult`, and any error of its
/// own an execution error naming it.
pub fn typedTool(comptime handler: anytype) ToolHandler {
    const Erased = struct {
        fn call(_: *ToolHandler, c: *Call, arguments: ?[]const u8) Call.Error!ToolResult {
            return callTool(handler, Signature(handler).Args, .{}, c, arguments);
        }
    };
    return .{ .callFn = Erased.call };
}

/// `handler` bound to `context`, as `typedTool` makes one that takes none.
pub fn boundTool(gpa: Allocator, comptime handler: anytype, context: BoundSignature(handler).Context) Allocator.Error!Bound(ToolHandler) {
    const S = BoundSignature(handler);
    const B = Binding(ToolHandler, S.Context);
    const Erased = struct {
        fn call(h: *ToolHandler, c: *Call, arguments: ?[]const u8) Call.Error!ToolResult {
            return callTool(handler, S.Args, .{B.of(h).context}, c, arguments);
        }
    };
    return B.create(gpa, .{ .callFn = Erased.call }, context);
}

/// Calls a tool's `handler` with what comes `before` the call (its context,
/// or nothing), the call, and its arguments decoded.
fn callTool(comptime handler: anytype, comptime Args: type, before: anytype, c: *Call, arguments: ?[]const u8) Call.Error!ToolResult {
    const out = if (Args == void)
        @call(.auto, handler, before ++ .{c})
    else blk: {
        var diagnostics: strand.core.Diagnostics = .{};
        // A tool's arguments are read strictly: a member its type
        // does not name is refused.
        const args = strand.json.parseLeaky(Args, c.arena, arguments orelse "{}", .{ .limits = c.limits, .diagnostics = &diagnostics }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .failure(try invalidArguments(c.arena, err, &diagnostics)),
        };
        break :blk @call(.auto, handler, before ++ .{ c, args });
    };
    const value = out catch |err| return handlerError(err);
    return toolResult(c.arena, c.limits, value);
}

fn invalidArguments(arena: Allocator, err: anyerror, diagnostics: *const strand.core.Diagnostics) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    w.print("invalid arguments: {s}", .{@errorName(err)}) catch return error.OutOfMemory;
    const steps = diagnostics.path.frames();
    if (steps.len != 0) {
        w.writeAll(" at ") catch return error.OutOfMemory;
        for (steps, 0..) |step, i| switch (step.kind) {
            .field => w.print("{s}{s}", .{ if (i == 0) "" else ".", step.name.view() }) catch return error.OutOfMemory,
            .index => w.print("[{d}]", .{step.index}) catch return error.OutOfMemory,
        };
    }
    return out.written();
}

/// A handler's error: the core's pass through; its own become an
/// execution error naming them.
fn handlerError(err: anyerror) Call.Error!ToolResult {
    inline for (@typeInfo(Call.Error).error_set.error_names.?) |name| if (err == @field(Call.Error, name)) return @field(Call.Error, name);
    return .failure(@errorName(err));
}

fn toolResult(arena: Allocator, limits: strand.core.Limits, value: anytype) Call.Error!ToolResult {
    const Out = @TypeOf(value);
    if (Out == ToolResult) return value;
    if (Out == void) return .{};
    if (Out == []const u8) return .ofText(value);
    // Structured: the value, and the same JSON as text for a client that
    // reads only content (2025-06-18 tools: SHOULD).
    var out: std.Io.Writer.Allocating = .init(arena);
    strand.json.write(&out.writer, value, types.valueOptions(arena, limits)) catch |err| return switch (err) {
        error.WriteFailed, error.OutOfMemory => error.OutOfMemory,
        else => .failure(@errorName(err)),
    };
    return .{ .text = out.written(), .structured = .{ .bytes = out.written() } };
}

/// The arguments of a prompt whose handler takes `Args`: each field a
/// string, required unless it is optional or has a default.
pub fn promptArguments(comptime Args: type) []const types.PromptArgument {
    if (Args == void) return &.{};
    comptime {
        const info = @typeInfo(Args).@"struct";
        var out: [info.field_names.len]types.PromptArgument = undefined;
        for (info.field_names, info.field_types, info.field_attrs, 0..) |name, F, attrs, i| {
            if (F != []const u8 and F != ?[]const u8) @compileError("a prompt's arguments are strings: " ++ name);
            out[i] = .{ .name = name, .required = if (F == []const u8 and attrs.default_value_ptr == null) true else null };
        }
        const final = out;
        return &final;
    }
}

/// `handler` as a `PromptHandler`, its arguments decoded with strand.
pub fn typedPrompt(comptime handler: anytype) PromptHandler {
    const Erased = struct {
        fn get(_: *PromptHandler, c: *Call, arguments: ?[]const u8) Call.Error!PromptResult {
            return getPrompt(handler, Signature(handler).Args, .{}, c, arguments);
        }
    };
    return .{ .getFn = Erased.get };
}

/// `handler` bound to `context`, as `typedPrompt` makes one that takes none.
pub fn boundPrompt(gpa: Allocator, comptime handler: anytype, context: BoundSignature(handler).Context) Allocator.Error!Bound(PromptHandler) {
    const S = BoundSignature(handler);
    const B = Binding(PromptHandler, S.Context);
    const Erased = struct {
        fn get(h: *PromptHandler, c: *Call, arguments: ?[]const u8) Call.Error!PromptResult {
            return getPrompt(handler, S.Args, .{B.of(h).context}, c, arguments);
        }
    };
    return B.create(gpa, .{ .getFn = Erased.get }, context);
}

/// Calls a prompt's `handler` as `callTool` calls a tool's.
fn getPrompt(comptime handler: anytype, comptime Args: type, before: anytype, c: *Call, arguments: ?[]const u8) Call.Error!PromptResult {
    const out = if (Args == void) @call(.auto, handler, before ++ .{c}) else @call(.auto, handler, before ++ .{ c, try decoded(Args, c, arguments orelse "{}") });
    return out catch |err| ownError(err);
}

/// `object` as an `Args`, a member its type does not name passed over: one
/// that does not read is the request's fault, answered as invalid params.
fn decoded(comptime Args: type, c: *Call, object: []const u8) Call.Error!Args {
    var diagnostics: strand.core.Diagnostics = .{};
    var options = types.readOptions(c.limits);
    options.diagnostics = &diagnostics;
    return strand.json.parseLeaky(Args, c.arena, object, options) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => c.invalid(try invalidArguments(c.arena, err, &diagnostics)),
    };
}

/// `handler` as a `MethodHandler`: its params decoded and its result written
/// with strand.
pub fn typedMethod(comptime handler: anytype) MethodHandler {
    const Erased = struct {
        fn call(_: *MethodHandler, c: *Call, params: []const u8) Call.Error!Raw {
            return callMethod(handler, Signature(handler).Args, .{}, c, params);
        }
    };
    return .{ .callFn = Erased.call };
}

/// `handler` bound to `context`, as `typedMethod` makes one that takes none.
pub fn boundMethod(gpa: Allocator, comptime handler: anytype, context: BoundSignature(handler).Context) Allocator.Error!Bound(MethodHandler) {
    const S = BoundSignature(handler);
    const B = Binding(MethodHandler, S.Context);
    const Erased = struct {
        fn call(h: *MethodHandler, c: *Call, params: []const u8) Call.Error!Raw {
            return callMethod(handler, S.Args, .{B.of(h).context}, c, params);
        }
    };
    return B.create(gpa, .{ .callFn = Erased.call }, context);
}

/// Calls a method's `handler` as `callTool` calls a tool's. What it returns
/// is the result object.
fn callMethod(comptime handler: anytype, comptime Args: type, before: anytype, c: *Call, params: []const u8) Call.Error!Raw {
    const out = if (Args == void) @call(.auto, handler, before ++ .{c}) else @call(.auto, handler, before ++ .{ c, try decoded(Args, c, params) });
    const value = out catch |err| return ownError(err);
    const Out = @TypeOf(value);
    if (Out == void) return .{ .bytes = "{}" };
    if (Out == Raw) return value;
    if (@typeInfo(Out) != .@"struct" or @typeInfo(Out).@"struct".is_tuple)
        @compileError("a method returns a struct, void or a strand.json.Raw: MCP's results are objects");
    var written: std.Io.Writer.Allocating = .init(c.arena);
    strand.json.write(&written.writer, value, types.valueOptions(c.arena, c.limits)) catch |err| return switch (err) {
        error.WriteFailed, error.OutOfMemory => error.OutOfMemory,
        else => error.HandlerFailed,
    };
    return .{ .bytes = written.written() };
}

/// `read` bound to `context`: what reads a resource, or a template's.
pub fn boundRead(gpa: Allocator, comptime Context: type, context: Context, comptime read: fn (Context, *Call, []const u8) Call.Error!ReadResult) Allocator.Error!Bound(ReadHandler) {
    const B = Binding(ReadHandler, Context);
    const Erased = struct {
        fn readBound(h: *ReadHandler, c: *Call, uri: []const u8) Call.Error!ReadResult {
            return read(B.of(h).context, c, uri);
        }
    };
    return B.create(gpa, .{ .readFn = Erased.readBound }, context);
}

/// A handler's error: the core's pass through; any of its own is
/// `HandlerFailed`, answered as an internal error.
pub fn ownError(err: anyerror) Call.Error {
    inline for (@typeInfo(Call.Error).error_set.error_names.?) |name| if (err == @field(Call.Error, name)) return @field(Call.Error, name);
    return error.HandlerFailed;
}
