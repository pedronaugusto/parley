# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.15.0] - 2027-01-02

### Breaking

- parley is on strand 0.21, strand-schema 0.6, uplink 0.19, clearance 0.12 and conduit 0.15: a program that uses one of them beside it moves to it.
- `Peer.initLines` is `Peer.initStream`: it writes lines or headers, as `Peer.Options.framing` says. Migration: the new name; lines are the default.
- `Peer.Handler.strayFn` hears of every message that does not read, or is longer than is read, and names no request, under `Peer.Stray.refused` too; it was told under `Peer.Stray.passed_over` alone. Migration: a handler with both set that counts what it hears counts the refused ones.
- `Peer.Line.Memory` is `none` or `bytes`, and `Peer.Line.Memory.reader` is gone: a message a handler is given (`Peer.Handler.batchFn`) is in bytes of its own. Migration: `Peer.Line.free` frees it as before.
- How deep a `Peer` writes a value: the result of an answer nested 129 to 512 deep is written, and was `NotJson`; the params of a request or a notification nested 128 deep are `NotJson`, and were sent, though with the message about them that is deeper than a peer reads. Migration: a program that counted on `NotJson` for an answer deeper than 128 looks for itself.
- `Peer.RunError` has `Unframed`, which comes of a stream of headers alone. Migration: a switch over every error of `Peer.run` names it.

### Added

- `parley.lsp`: the Language Server Protocol, version 3.18, for either side, in parts. `lsp.types` has every type and message of the protocol under its name, written from the protocol's own model by `bay lsp-types`; a word or a number a later version adds is kept. `lsp.peer_options` has a `Peer` speak it, and `lsp.ask`, `lsp.tell` and `lsp.read` do so with those types. `lsp.Lifecycle` says what a server may do before `initialize` and after `shutdown`; `lsp.Documents` keeps the open documents' texts as the client's changes leave them, each up to `lsp.Documents.longest`, and `Document.mayDiffer` says of one that had half of a surrogate pair that it may not be the client's letter for letter; `lsp.loseNamed` is for one that did not read; `lsp.text` turns positions into byte offsets and back in UTF-8, UTF-16 or UTF-32, and applies edits; `lsp.tokens` writes and reads semantic tokens; `lsp.uri` turns a file's URI into its path and back. `lsp.With` puts a server's own members among a type's.
- `Peer.Options.framing`: a message a line, or each after its length (`Content-Length`), read and written alike. A stream that does not say where a message ends is `Peer.RunError.Unframed`.
- `Peer.Options.invalid_unicode`: whether a message with half of a surrogate pair in it is refused or read, as some clients send one.
- `Peer.Cancel.member`: the member of the canceling notice that names the request, `requestId` unless it is said.
- `Peer.Out.headFn` and `Peer.Out.Headers`: what goes before each message of an `Out`, which is given the message's length, and the `Out` that writes it as `Content-Length`. `Peer.Out.longest_head` is the most of it.

### Changed

- Pins strand 0.21.0, strand-schema 0.6.0, uplink 0.19.0, clearance 0.12.0 and conduit 0.15.0; development on preflight 0.31.0 and shakedown 0.11.2.

### Fixed

- A request of the other side's nested deeper than is read is refused under its id. It was refused under none, and its sender waited.
- The id of a message longer than is read is found however much blank space is around it.
- A request of the other side's longer than is read, with the same id as one this side waits for, is refused under its id. It settled this side's as `too_long`, and was never answered.
- An answer longer than is read to a request nobody waits for any more is passed over, as a shorter one is. It was refused under its id, which may be that of a request of the other side's own.

## [0.14.0] - 2026-12-31

### Breaking

- parley is on strand 0.20, strand-schema 0.4, uplink 0.17 and clearance 0.10: a program that uses one of them beside it moves to it.
- `stdio.Out` is `Peer.Out`, its members as they were: `Peer.Out.beginFn`, `Peer.Out.endFn`, `Peer.Out.keepAliveFn`, `Peer.Out.resumes`, `Peer.Out.Error` and `Peer.Out.Lines` for `stdio.Out.beginFn`, `stdio.Out.endFn`, `stdio.Out.keepAliveFn`, `stdio.Out.resumes`, `stdio.Out.Error` and `stdio.Out.Lines`. `stdio.Connection.init` takes one. Migration: write `parley.Peer.Out` for `parley.stdio.Out`.
- `stdio.Outgoing` is gone, with its fields `stdio.Outgoing.cut`, `stdio.Outgoing.rest`, `stdio.Outgoing.sent`, `stdio.Outgoing.after` and `stdio.Outgoing.torn`. Nothing outside parley could write with one. Migration: a program that writes messages of its own over an `Out` makes a `Peer` on it, and calls `Peer.send`.
- Private fields of `stdio.Channel` and `stdio.Connection` changed. Gone: `stdio.Channel.lines`, `stdio.Channel.turn`, `stdio.Channel.messages`, `stdio.Channel.ended`, `stdio.Channel.waiting`, `stdio.Channel.asked`, `stdio.Connection.out`, `stdio.Connection.taking` and `stdio.Connection.jobs`. New, each set by `init` or its default: `stdio.Channel.peer`, `stdio.Channel.handler`, `stdio.Channel.client`, `stdio.Channel.output`, `stdio.Connection.peer`, `stdio.Connection.handler` and `stdio.Connection.streams`. Migration: none, for a program that makes them with `stdio.Channel.init` and `stdio.Connection.init`.
- `compat.Session.next_id`, a private field, is gone: the server's requests waiting for their answers are in the new `compat.Session.asks`, a `Peer.Asks`. Migration: none, for a program that makes its session with `compat.Session.init`.
- Private fields of `process.Child` changed. Gone: `process.Child.process`, `process.Child.reader`, `process.Child.writer`, `process.Child.read_buffer`, `process.Child.write_buffer`, `process.Child.grace`, `process.Child.descendants`, `process.Child.closed` and `process.Child.kept`. New: `process.Child.program`, a `process.Program`, which has them. Migration: none, for a program that makes its child with `process.Child.spawn` and uses its functions.

### Added

- `parley.Peer`: one end of a JSON-RPC conversation in which both sides ask, over lines or a framing of the program's own, for a protocol that is not MCP. `Peer.ask` waits for an answer and `Peer.begin` does not; `Peer.Incoming` is a request of the other side's, answered from any task; `Peer.Options` says how a request is canceled and how the `jsonrpc` member is read and written. `Peer.beginWithin`, `Peer.sendWithin` and `Peer.notifyWithin` give up on a side that does not read; `Peer.Incoming.answerLater` answers where the other side is read; `Peer.Handler.strayFn` hears the lines that are no messages; `Peer.Wait.heard` hears an answer where it is read, before the task that waits for it. An answer that is none (a result and an error, neither, no version) settles the request it names as `Peer.Answer.malformed`. `Peer.Ask.sentFn` has a message follow a request in the same turn to write, and `Peer.Ask.notice` is what tells the other side that one is given up, where the protocol has its own word for it; `Peer.notification` writes either. `Peer.Handler.endingFn` hears the end before the asks waiting do, and `Peer.Incoming.answerUnwaited` answers where a lock is held.
- `stdio.Options.last_writes` and `Peer.Options.last_writes`, 30 seconds: once the input has ended, how long the other side has to take a message being written, twice that at most. `stdio.serve` waited without end on a client that closed its input and read nothing; it now drops what is not written and returns. Requests still answered take as long as they do. `Peer.finish` is that wait, for a program with tasks of its own that answer.
- `parley.acp.types`: the data of the Agent Client Protocol (ACP), one shape over its versions 1 and 2. A word, a type of content or a kind of update nobody named yet is kept as it came; `types.Skipped` names what a reading passed over where the protocol says to do without it; `types.Patch` tells a field left out, null and given apart; servers, variables and ways to sign in print as their names, never with what may be a credential.
- `parley.acp.show`: an agent's text for a person's screen, with controls, bidirectional and zero-width characters, tags and bytes that are not UTF-8 spelled out; `show.hides` says whether there are any, and `show.host` which host a URL goes to.
- `parley.acp.Client`: a conversation with a coding agent over ACP version 1. `Client.connect` learns what the agent offers; `Client.open` and `Client.reopen` give a `Session`, the second with its past or without, by whichever of `session/load` and `session/resume` the agent has: it returns once the agent took the request, and the past, however long, is read with `Session.next` up to `Session.Event.What.opened`, or `unopened` with why not. `Client.Options.opening` is how long `Client.open` waits, and a session the agent opens after nobody waits for it is closed again; `Client.exited` ends a conversation whose agent's process has, for a program that starts one itself; `Client.list`, `Client.delete`, `Client.preview`, `Client.signIn`, `Client.signOut` and `Client.standing` are the rest of what it may offer, and `Client.request`, `Client.notify` and `Client.Handlers` carry a vendor's own methods. What the agent does not offer is `NotOffered` before anything is sent, and wanting to be signed in to is `SignInNeeded`. A conversation ends once, by name: `closed`, `gone` or `nonsense` (`Client.Limits.strays`).
- `parley.acp.Session`: `Session.prompt` or `Session.ask` sends, `Session.next` reads what the agent says in its order, `Session.decide` answers a permission request whenever the word comes, and `Session.cancel` answers those that wait and tells the agent: no decision goes out after it, and a prompt the agent has whole only later is canceled behind its last byte. A prompt cut partway is followed by its cancel too. A program that reads slowly holds the agent back (`Client.Limits.held`) and loses nothing; one session nobody reads does not stop another. A session in which the agent has a prompt to answer and says nothing for `Client.Options.silence` is told so, as `Session.Event.What.silent`, whatever it says in others; nothing is ended by it. What a program does not read or decide is bounded: the bytes unread, those of the permission requests that wait (`Client.Limits.held`), and the sessions one started whose events it is told (`Client.Limits.children`). `Session.set`, `Session.settings` and `Session.usage` are its settings and its use, by config option or by mode.
- `parley.process.Agent`: a coding agent launched as a child process, with a `parley.acp.Client` on its streams, ended as a server is, and `gone` within its `grace` once it exits by itself, though something it started holds its output. `Agent.ended` says how the conversation ended, with the latest of the agent's standard error, which is kept unless told otherwise. `process.signInCommand` is the program to run in a terminal for an agent that signs in there, and names the variables among the agent's own that decide which code runs or where it connects.
- `types.contentsBytes`: what `types.ResourceContents.bytes` gives, of a text or a blob alone.

### Changed

- `http.SseEndpoint` answers a POST with 404 once its session's stream is known to be broken, whatever the POST carries; it was so only for a message whose own refusal could not be written. 202 says the session took the message, and that what it refused of it is written on the stream.
- A server over stdio or HTTP+SSE goes on reading while a refusal it made waits for a client that does not read: refusals go out on a task of their own, in the order they were made, each before any answer written after it.
- The conversation with a `process.Child` that exits by itself ends within `process.Options.grace`, and its requests fail with `error.Closed`; where something it started held its standard output, they waited for their timeouts. With `process.Options.descendants` as `.contain`, what the server started is ended as soon as it exits. `stdio.Channel.exited` is the same for a program that starts its server itself.
- `stdio.Channel` answers a request of the server's that is longer than the client reads, or that is no valid request, with a refusal under its id; it was passed over, and the server waited. One the server cancels before it is answered is not answered.
- Pins strand 0.20.0, strand-schema 0.4.0, uplink 0.17.0, clearance 0.10.0 and conduit 0.14.1; development on preflight
  0.28.0.

### Fixed

- A request over stdio whose answer is longer than `Client.Limits.message` ends at once with `error.Protocol`, and the log says why. The answer was passed over, and the request waited for its timeout. So does one whose answer is no JSON-RPC answer, as with both a result and an error; a server's own request in a session is taken as refused then.

## [0.13.0] - 2026-12-30

### Breaking

- `Client.callTool`, `Client.readResource`, `Client.getPrompt` and `Client.list` end in a `Client.CallOptions` in place of a `?*Client.Diagnostics`. Migration: write `.{}` for `null`, and `.{ .diagnostics = &why }` for `&why`.
- A client's transport is closed before the client is freed: `http.Transport.close`, as `stdio.Channel.deinit`, comes before `Client.deinit`, since the task that reads the session's stream hands the client what it reads, and its end. Migration: `defer client.deinit()` stands above `defer remote.close(io)`.
- `Client.Transport.VTable.notify` and `Client.Transport.notify` take the client after the `Io`: what is sent is in `client.revision`, as its requests are. Migration: a transport of a program's own gives its `notify` a parameter `client: *Client` there, and a call passes the client.
- A `Client.Transport` of a program's own hands a notification that belongs to no request to `Client.hear`, and calls `Client.disconnected` when the stream those come on ends. Migration: call both from the task that reads; without them, a session's subscriptions hear nothing and do not end.
- `Client.Handlers.elicit` is asked for forms alone. A server's request for a URL to be opened goes to `Client.Handlers.elicit_url`, and is refused as invalid params where that is null, as a form is where `elicit` is. Migration: a handler that took both is given to both.
- `Server.List` has a new member, `Server.List.methods`: a `Server.Filter` is asked about the methods a program adds. Migration: a switch over `Server.List` names it; a filter that admits by name answers for it.
- `Server.Cache.Hint` is `types.CacheHint`, with the fields it had (`Server.Cache.Hint.ttl`, `Server.Cache.Hint.scope`). Migration: none, but where its type's name is printed.
- `compat.canceledRequest` is gone. Migration: `notice.canceled(arena, params, limits)`, which takes the limits last.
- Fields a program does not set changed too. New, set by `Client.init`: `Client.cache`, `Client.discovery`, `Client.hub` and `Client.watching`. New with a default: `Client.Exchange.progress`, `Client.Exchange.subscription`, `Client.Exchange.reported`, `Client.hearing`, `Call.variables`, `registry.Resource.hidden`. `Server.lists` holds the methods and extensions too; `Server.hub` and `compat.Session.listener` have a listener without an id, whose changes are taken together; `stdio.Channel.waiting` holds the exchange of each request that waits. Migration: none, for a program that leaves them alone. A listener is private: `Listener.take` takes at once what `Listener.takeLists` and `Listener.takeChanged` took apart, and `Listener.id` is its stream's to keep. A literal of `Client` names `Client.cache` too. Migration: `Client.init` makes one.
- Pins uplink 0.16.0 and clearance 0.9.0: `parley.http` takes the `uplink.Client` and gives the `uplink.server.Handler` of that version, and `parley.oauth` takes what is clearance's. Migration: a program that names uplink or clearance itself moves its own pins to those versions with this one; what changes in them is in their own changelogs.

### Added

- `Server.addMethod`, `Server.addMethodFor`, `Server.addDynamicMethod` and `Server.removeMethod`: methods MCP does not have, typed as tools are, answered in either era. They may ask for input, and say how long an answer keeps (`MethodSpec.cache`).
- `Server.addExtension`: an extension declared, with its settings, in either era. `types.Extension.isIdentifier` says whether a name is one; `Server.addExtension` refuses another as `InvalidSchema`.
- `Server.Options.middleware`: steps around every request a server answers (`Server.Middleware`, the form a client's have).
- `parley.apps`: the Apps extension (`io.modelcontextprotocol/ui`, revision 2026-01-26). `apps.addView` and `apps.toolMeta` give a view and link a tool to it; `apps.read`, `apps.linkOf`, `apps.writeContentPolicy` and `apps.writeAllow` are a host's. The bridge between a host and its frame is not here.
- `types.ResourceContents.bytes`: a resource's text, or the bytes its blob stands for.
- `parley.skills`: the Skills extension (`io.modelcontextprotocol/skills`). Its specification is a beta, which `skills.revision` names, and `parley.skills` may change with it from one version to the next. `skills.Shelf` serves skills with their entries, digests and directories; `skills.list`, `skills.get`, `skills.readFile` and `skills.directory` are the client's, every file checked against its entry. An entry the client keeps goes with the first file that is not what it says.
- `Call.invalid`: a handler refuses its request's params, saying why.
- `Call.notify`: a notification of the program's own on the request's stream.
- `ToolResult.meta`: a tool result's `_meta`, written beside the server's identity.
- `ResourceSpec.listed`: a resource read and watched by its URI, in no list. True unless given.
- `Client.subscribe` and `Client.unsubscribe`: a `Subscription` hears that a list, a watched resource or a task changed, over `subscriptions/listen` (2026-07-28) or the session's own stream, and says why it ended.
- `Client.CallOptions.progress`: what hears how far a call is, on the task that makes it. `Client.Options.notices` hears the server's log lines, asked for with `Client.Options.log_level`, and notifications of its own.
- `Client.listTools`, `Client.listPrompts`, `Client.listResources`, `Client.listTemplates` and `Client.listAll`, which walk every page: a cursor given twice, more pages than `Client.Limits.pages` or more bytes than `Client.Limits.listing` is `EndlessList`.
- `Client.CallOptions.timeout`, and `Client.CallOptions.meta`, a caller's members of the request's `_meta`.
- `Client.complete`, `Client.ping`, `Client.request` and `Client.notify`.
- `Client.Options.cache`: the answers a 2026-07-28 server says are fresh, kept and given again (`Cache`); `Client.forget` drops them, and `http.Transport` does when it gets new credentials. A call with `_meta` members of its own, but for a trace context (`meta.trace`), asks the server. Off unless given.
- `Client.Options.middleware`: steps around every call a program makes (`around.Around`).
- `Client.Options.extensions`, the extensions a client declares; `Client.extension` and `Client.capabilities` read the server's.
- `Client.Handlers.elicit_url` answers a server that asks for a URL to be opened.
- `Client.known` and `Client.connectKnown`: a client that starts from a stored answer to `server/discover`.
- `Client.ToolOutcome.meta`: a tool result's `_meta`.
- `types.Tool`, a tool as listed.
- `Call.variable(name)`: what an expression of a resource template stands for in the URI being read. `parley.template` matches a URI and gives its variables without a server.
- `Loopback`: a client joined in memory to a server the program holds, over stdio's own two ends.
- `notice`: a server's notifications, read; `wire.notifications` names their methods, and `meta.reserved` and `meta.subjectOf` what the protocol means by a request's `_meta` keys and by its params.

### Changed

- `std.log.warn` says why where a client could not tell its server that a request is given up (`http.Transport`) or that a resource is watched no more: once for a client, and again only after the server has taken something it was sent. The call's own result is as before.
- Pins aegis 0.7.0, almanac 0.3.0, conduit 0.14.0, strand 0.19.0 and strand-schema 0.3.0.

### Fixed

- A list's change (`notifications/tools/list_changed`, `prompts` and `resources`) is told with an object for its params, as the protocol has it. It was told with an array, and on a `subscriptions/listen` stream as text that is no JSON, so a client that reads strictly heard of no change. `Call.notify` with `.{}` for its params sends `{}` too, and `types.writeObject` writes such a value.
- An expression `{#name}` of a resource template begins at the URI's `#`: `doc://{page}{#part}` takes `doc://intro#two` apart as `intro` and `two`, and does not match a URI with no `#`.
- A `_meta` given for a tool, a resource, a template or a prompt that is not one JSON object is `error.InvalidSchema`; other JSON was listed as it was given.
- `http.Transport` gives the connection of a refused request back whatever happens to the request: one that finds no memory for the server's challenge ends with `error.OutOfMemory`, and the next request has its connection.
- `stdio.Channel` goes on reading past a line from the server it has no memory for: the requests waiting then end with `error.OutOfMemory`, as any may be the one the line answered, and those after them are answered.
- `Client.connect`, `callTool`, `readResource` and `getPrompt` end with `error.OutOfMemory` where there is no memory to read what the server says, input it asks for and a task's status among it; `error.Protocol` and `error.Unsupported` are never said for want of memory.
- A server with no memory to read which revision a request on stdio is of, or the name or the argument an HTTP header repeats, ends it with `error.OutOfMemory`.
- A task whose next round finds no memory to start is told as `failed` to the clients that watch it, as every other end of a task is.
- A form that `Client.Handlers.elicit` accepts with no content is answered with the form's defaults.
- A call that ends with `error.OutOfMemory` as it records why it failed leaves the caller's `Client.Diagnostics` as they were, and `parley.validation` the `Validator.Failure` it was given.

## [0.12.0] - 2026-12-28

### Breaking

- Pins uplink 0.15.0 and clearance 0.8.0: `parley.http` takes the `uplink.Client` and gives the `uplink.server.Handler` of that version, and `parley.oauth` takes what is clearance's. Migration: a program that names uplink or clearance itself moves its own pins to those versions with this one; what changes in them is in their own changelogs.

### Changed

- The README opens its usage with a short whole program, `examples/stdio_server.zig`, which the tests run.
- Pins strand-schema 0.2.2 and conduit 0.13.2.

### Fixed

- A client whose answer to a session's request finds no memory for its POST logs that the event is passed over, as it does for the event itself; it said nothing.
- An endpoint's comment on a quiet stream that finds no memory for the stream's head is `error.OutOfMemory`, not `error.Closed`.
- A client whose connection ends for lack of memory while it reads an answer gets `error.OutOfMemory`, not `error.Closed`.

## [0.11.0] - 2026-12-26

### Breaking

- parley is on strand 0.18, strand-schema 0.2, conduit 0.13, uplink 0.14 and clearance 0.7: a program that uses one of them beside parley moves to it, and gives `uplink.Server.init` its handler before the options.
- `wire` is strand's `jsonrpc` with what is MCP's own beside it. `wire.writeRequest`, `wire.writeNotification`, `wire.writeResult` and `wire.writeFailure` take the message as `wire.decode` gives it, then `wire.WriteOptions`, which `wire.beginResult` takes too: `wire.writeResult(w, .{ .id = id, .result = result }, .{})`. `wire.Element.Read` is gone: an element's `read` is a union without a name, `.message` or `.refused` as before, and `.refused` holds a `wire.Diagnostics` (`wire.Element.Read.message`, `wire.Element.Read.refused`, `wire.Element.read`).
- `wire.Fault` is `wire.Diagnostics`, and `wire.DecodeOptions.fault` is `diagnostics`. `wire.DecodeOptions.limits` has strand's default limits: give it `wire.limitsFor` the message limit. `wire.DecodeOptions` has `version` as well: `.optional` reads a message without `jsonrpc`. A refusal's fields have the names they had (`wire.Fault.code`, `wire.Fault.id`, `wire.Fault.reason`).
- `wire.Code.header_mismatch`, `wire.Code.missing_required_client_capability`, `wire.Code.unsupported_protocol_version` and `wire.Code.resource_not_found` are constants of `wire`, compared with `==`: write `wire.header_mismatch` for `.header_mismatch`, in a `Server.Failure.code` and a `Client.Failure.code` too. `wire.Code` names JSON-RPC's own codes alone.
- `types.accept` is gone: `types.readOptions` says what an MCP value is read accepting too, `json.parseLeaky(T, arena, bytes, parley.types.readOptions(limits))`.
- A span is a `std.Io.Duration` wherever one is given: `Server.Duration`, `Client.Duration`, `process.Duration`, `state.Duration` and `tasks.Duration` are gone, and `.literal("60s")` is `.fromSeconds(60)`. Any span is taken: a negative one is zero, and one past the clock's range the longest there is. What parley writes in milliseconds (`ttlMs`, `pollIntervalMs`) is the largest number there is for a longer span. It is so in `process.Options.grace` and `process.Child.grace` of `parley.process`, whose `Duration` was conduit's, and wherever else a span is given or kept (`Client.Options.timeout`, `Client.Options.probe_timeout`, `Client.Exchange.timeout`, `Server.Cache.Hint.ttl`, `Server.RequestState.ttl`, `Sink.keep_alive`, `compat.Options.input_timeout`, `state.Sealer.init`, `state.Sealer.withKey`, `state.Sealer.ttl`, `tasks.Options.ttl`, `tasks.Options.poll_interval`, `tasks.write`, `http.Endpoint.Options.keep_alive`, `http.Endpoint.Options.session_idle`, `http.SseEndpoint.Options.keep_alive`).
- `Server.removeResource` takes the call it is made from, or null, and waits as `Server.removeTool` does: `removeResource(io, uri, null)` returns once no read runs the resource's handler.
- `Client.Transport.VTable.established` takes a `std.Io.Timeout`.
- `Client.Transport.VTable.notify` and `Client.Transport.notify` take a `std.Io.Timeout` after the message: a notification not taken by then is `TimedOut`. `.none` waits as before.
- `Client.Transport.VTable.listed` and, in `parley.http`, `http.Transport.listed` take `fresh`, whether the answer is the first page of a listing.
- `stdio.serve` takes the allocator before the `Io`: `serve(gpa, io, &server, in, out, .{})`.
- `stdio.Channel.start` and the field `stdio.Channel.client` are gone: the first request starts the reading of the server's output for the client that makes it, and is `ConcurrencyUnavailable` where the `Io` has no task to read on. A notification sent first starts none.
- `stdio.Channel.end` takes how long it waits for a message being written, and returns false where one still is; `stdio.Channel.endWithin` is gone.
- `stdio.Connection` has a field more, `resumes`, which `stdio.Connection.init` sets from its `Out`.
- `registry.Resource` and `registry.Template` hold their handler as a tool does, in `handling`, a `registry.Handling(registry.ReadHandler)`: write `resource.handling.handler()` for `registry.Resource.handler` and `registry.Template.handler`. `registry.Handling(Handler)` has a third case, `.bound`, a handler with its context, which a switch over it names.
- `Server.inputRequiredJson` fails with `OutOfMemory` alone.
- In `parley.http`, `http.Endpoint.Options.hosts` and `http.SseEndpoint.Options.hosts` are a `Hosts`, and `http.Endpoint.Options.loopback` and `http.SseEndpoint.Options.loopback` are gone: `.loopback` (the default), `.{ .named = &.{"mcp.example"} }`, `.{ .loopback_and = &.{...} }` or `.any`, which serves whatever host a request names. An empty list serves none: write `.any` where `loopback = false` stood alone. An `Origin` of this machine's is served where its hosts are.
- `http.Access` lets a request in before its body is read: `admitFn(access, io, arena, request)` returns an `http.Admission`, `.admitted` with an `http.Pass` on `arena` or `.refused`. What a message needs is asked of the pass, `Pass.needsFn(pass, arena, message)`, once for each message, each of a batch. `http.Endpoint.Access` is the same type: `http.Endpoint.Access.checkFn`, `http.Endpoint.Access.check` and `http.Endpoint.Verdict` are gone (`http.Endpoint.Verdict.admitted`, `http.Endpoint.Verdict.refused`).
- In `parley.oauth`, `oauth.Authorizer.Options.grant` has no default, and `oauth.Authorizer.Grant` is a union: `.{ .authorization_code = .{ .sign_in = &sign_in, .client_name = "..." } }`, `.client_credentials`, `.{ .enterprise = ... }` or `.{ .jwt_bearer = &source }`. The options that were a sign-in's are fields of `oauth.Authorizer.AuthorizationCode` under the names they had, and `oauth.Authorizer.Options` holds them no more (`oauth.Authorizer.Options.sign_in`, `oauth.Authorizer.Options.client_name`, `oauth.Authorizer.Options.redirect_uri`, `oauth.Authorizer.Options.application_type`, `oauth.Authorizer.Options.metadata_url`, `oauth.Authorizer.Options.offline`). `oauth.Authorizer.Options.enterprise` and `oauth.Authorizer.Options.assertion` are what `oauth.Authorizer.Grant.enterprise` and `oauth.Authorizer.Grant.jwt_bearer` hold, as `oauth.Authorizer.Grant.authorization_code` holds the sign-in; `oauth.Authorizer.Grant.client_credentials` holds nothing. A program that only refreshes gives a `SignIn` that answers `Declined`. `oauth.Authorizer.failure` never gives `NoSignIn` or `NotConfigured`: a grant holds what it needs.
- `oauth.Authorizer.Credentials` has `authentication`, `.none`, `.{ .secret = ... }` or `.{ .private_key_jwt = ... }`, in place of `oauth.Authorizer.Credentials.secret` and `oauth.Authorizer.Credentials.private_key_jwt`.
- An `oauth.TokenStore` of a program's own keeps a set's `client_id`, and its `loadFn` takes the allocator before the `Io`. Kept tokens that name no client are not refreshed: the user signs in.
- The modules `parley.http`, `parley.process`, `parley.oauth` and `parley.validation` are made when a build asks for them: `@import("parley").http(dependency) orelse return` in `build.zig`, and `process`, `oauth` and `validation` as well, in place of `dependency.module("parley.http")`. Each fetches what it needs on the first ask, and a program that uses `parley` alone fetches no uplink, conduit, clearance or strand_schema. The names a program imports are the same.
- `build.zig.build` returns `void`: it asks for no lazy dependency.
- The rest changed in its written type alone, and is used as before. Messages and ids are strand's types under `wire`'s names, here and wherever one is taken or given (`wire.Id`, `wire.Id.integer`, `wire.Id.string`, `wire.Id.eql`, `wire.Id.write`, `wire.Request`, `wire.Request.id`, `wire.Request.method`, `wire.Request.params`, `wire.Notification`, `wire.Notification.method`, `wire.Notification.params`, `wire.Result`, `wire.Result.id`, `wire.Result.result`, `wire.Failure`, `wire.Failure.id`, `wire.Failure.code`, `wire.Failure.message`, `wire.Failure.data`, `wire.Message`, `wire.Message.request`, `wire.Message.notification`, `wire.Message.result`, `wire.Message.failure`, `wire.Element`, `wire.Element.bytes`, `wire.Code.parse_error`, `wire.Code.invalid_request`, `wire.Code.method_not_found`, `wire.Code.invalid_params`, `wire.Code.internal_error`, `wire.DecodeError`, `wire.decodeBatch`, `wire.decodeFrame`, `wire.isBatch`, `wire.idFrom`, `wire.endResult`; `Call.id`, `Listener.id`, `Client.Exchange.id`, `Client.Exchange.inbound`, `Client.serveRequest`, `Server.handle`, `Server.serve`, `compat.Session.handle`, `compat.Session.serve`, `compat.Session.deliver`, `compat.canceledRequest`, and `oauth.Guard.Needs.scopes` and `oauth.Guard.Needs.scopesFn` of `parley.oauth`). `state.OpenError`, which `state.Sealer.open` fails with, is `state.OpenKeptError` and `Expired`, the errors it was; `registry.Signature(handler)` says the handler's `Context` too, `void` here (`registry.Signature(handler).Args`, `registry.Signature(handler).Out`, `registry.Signature(handler).HandlerError`); `tasks.Task.quiet_rounds` is a `u16`; and `http.Transport.marks` of `parley.http`, private, is a map by the tool's name.

### Added

- `Server.addToolFor`, `addPromptFor`, `addResourceFor` and `addTemplateFor` take a context the handler is given at every call: `addToolFor(io, .{ .name = "add" }, &counter, Counter.add)`, where `Counter.add` is `fn (*Counter, *Call, Args) E!Out`. The context outlives the entry.
- `Server.removeTemplate` removes a resource template, as `removeResource` removes a resource.
- `ToolSpec.listed = false` adds a tool that is called by its name and is in no list.
- `stdio.Out.resumes`: whether a message whose writing task was canceled can be written on by another task. An `Out` of a program's own that cannot says `false`.
- `wire.writeCancelled` writes the notice that a request is given up.
- `state.Sealer.openKept` opens state this process kept itself, which does not expire.
- `Server.Answer` is a reply as the message that answers its request, made by `Server.answerOf`; `compat.Answers` gathers a batch's.
- `parley.http` names `Hosts`, `Access`, `Admission`, `Pass`, `Refusal`, and `uplink`, the library its signatures take.
- `oauth.Authorizer.Options.exchange`, 30 seconds: how long a refresh may take, and so how long a cancel waits for one. On an `Io` with no task to spare, which can keep no timeout, a refresh is refused with `ConcurrencyUnavailable`: write `.exchange = null` there, for no limit but the timeout in `fetch`.

### Changed

- Pins aegis 0.6.0, almanac 0.2.0, strand 0.18.0, strand-schema 0.2.1, uplink 0.14.0, clearance 0.7.1 and conduit 0.13.0.
- Every name a module exports has a doc comment.
- A request without credentials is answered 401 whatever its body or method: an access is asked before either is looked at, by `http.Endpoint` and `http.SseEndpoint` alike. A POST to another principal's HTTP+SSE session is a 404 before its body is read.
- `oauth.Guard` checks a request's token once, and holds the scopes each message needs to what it granted. An element of a batch that is no message needs no scope.
- The last page of a list a `Server.Filter` shapes has no `nextCursor`, where what is left of the list is hidden.
- `stdio.serve` refuses a message longer than it reads under the request's own id, where it is a string or an integer of at most 128 bytes, and under null otherwise.
- A batch where one message is taken is refused with `a batch, where one message was asked for`.
- `oauth.Authorizer` refreshes kept tokens as the client they were given to, before it registers one: a second run refreshes as the client the first registered. Where the server refuses that, as it does a client it gave a secret, the authorizer registers and the user signs in.

### Fixed

- An endpoint may be stopped at any moment of its start: once its server is down, no task of it is left (uplink 0.14.0).
- `oauth.Authorizer` keeps the new refresh token when the request is canceled while the server answers a refresh: from the refresh's request until the new tokens are in use and saved, a cancel waits. The user does not sign in again.
- `oauth.Authorizer` keeps new tokens in use when the store fails to save them, and sends the request again with them. `Authorizer.failure` is then the store's error, until they are saved: by the next request, and while that fails by one request in 30 seconds, unless another program has saved its own there since.
- `oauth.Authorizer` reads the store again when the server refuses a refresh token, and uses the set another program that shares the store saved since. The user is asked to sign in only where there is none, and not while the store cannot be read: `Authorizer.failure` is then its error.
- `Client.callTool` and `Client.getPrompt` take their arguments as a `std.json.Value`, and `Call.log` its data. An object of more than 128 members is written wherever a program or a peer gives one: arguments, a tool's structured result, a schema, a `_meta`, an answer to what the server asked, a finished task's result and a log line's data. Arguments of either kind and every such object were `OutOfMemory`; such data did not compile.
- A resource's read holds the resource, or the template that matched, until it is answered: a remove of it from outside any call waits.
- An answer holds nothing of a handler's context: what a tool, a resource or an input request gives from it is copied before the call lets go of the entry, so once a remove has returned the context may be freed, whatever is still being written. A tool added with `addTool`, which has no context, is answered from what it returned as before.
- A task's `createdAt`, and the `ttl` it is kept for, count from `Call.runAsTask`, not from the call's arrival: a call that worked longer than that before it became a task answered with one its client could not find. The call answers with the task as it began, even where the task has ended and been let go since.
- The answers to a batch (2025-03-26 and 2024-11-05) are together no longer than the server's message limit, on every transport: an answer the others leave no room for is an error under its request's id, and a batch that asks for more answers than would fit even so is refused whole, over HTTP with 413. A batch was held to the limit as it came in, and its answers to none.
- A request a client cancels while it writes to a stream shared with others (progress of a batch over HTTP, anything over HTTP+SSE) is stopped once that message is out. Its handler was stopped in the write, after which the stream took nothing more, and the other requests' answers were lost.
- `oauth.Authorizer` registers its client again once the authorization server refuses it (`invalid_client`) or its secret has expired; it signed in as the dead client until the program was started anew.
- `oauth.Authorizer` without `Options.dpop` passes over DPoP-bound tokens an earlier run kept in its store, and gets new ones by its grant. It took them for the tokens in use and sent none, so every request was refused and no sign-in was ever begun.
- `Limits.quiet_rounds` and `compat.Options.max_rounds` may be 255: the count one past it overflowed.
- A handler's state no longer expires while a session's client is asked for input: `Server.Options.request_state.ttl` is how long a 2026-07-28 client may keep what it was given, and a client that took longer to answer than that failed the request. A session takes no `requestState` or `inputResponses` its client sends: its revisions have neither.
- A prompt's argument of the wrong type is refused by its name (`invalid arguments: ... at code`), as a tool's is; the message spoke of an input response nobody had asked for.
- `http.Transport` keeps the header marks of the last `tools/list` alone, of the tools that have any; it kept every tool a server ever listed, and searched them one by one for each tool of a page. Names are held to each other in a schema of any number of marks in little more than the time to read it.
- An entry of a `tools/list` answer that does not read is left out of what `Client.list` returns over HTTP.
- An `x-mcp-header` mark inside `items`, `oneOf` or `$defs` is refused also where it is on a property there (`error.InvalidSchema`); it was passed over, and the tool was listed with a mark nothing obeyed.
- `process.Child.close` waits for the end of a kept standard error one grace at most: where something the server started got away and held it (macOS observes what a process starts, and may miss it), it waited as long as that ran.
- `http.Endpoint` holds a marked integer argument to its `Mcp-Param-` header digit by digit: past 2^53 two numbers that differ were taken for one, and forms JSON does not write (`0x2A`) for a number.
- A `tasks/update` that fails, canceled or with no memory left, leaves its task waiting for the answers, which may be given again. It could take them and start nothing: the task read `working` until its time was up.
- `Server.removeTool`, `removeResource`, `removeTemplate` and `removePrompt` tell the clients that the list changed as soon as it has, not once the last call of what was removed ends. One canceled as that call ends frees the entry, which was lost.
- A session that has no memory left to ask its client for input keeps nothing of the request: the request's freed memory stayed among those waiting for an answer, and the client's next answer was looked for in it.
- A session of `http.Endpoint` is not idle while one of its requests is being answered, and is idle from when its last request or stream ended: a call that waited for the user longer than `session_idle` lost its session to the next client that opened one. Where there are `max_sessions`, one no request uses makes room first.
- `oauth.Authorizer` steps up at a server that takes bearer and DPoP-bound tokens: such a server challenges with both schemes and names the scope in the one the token came by, and only the `Bearer` one was read. The refusal stood as `Forbidden`.
- `oauth.Authorizer` refuses a registration for `tls_client_auth` or `self_signed_tls_client_auth`, with `NoAuthMethod` in `Authorizer.failure`: it has no certificate to authenticate with. A server that answered so with a secret too stopped the program.
- A request on a session over HTTP that times out or is canceled is told to the server (`notifications/cancelled`), as over stdio: in a session a closed response cancels nothing, and the tool went on running. The request ends a second later at most where the server does not take it.
- `Client.connect` on an `http.Transport` that had a session starts a new one: `initialize` names no session, and the old one's stream is ended. It named the old session, and a server that had ended it refused every try.
- `Client.connect` ends within `Client.Options.timeout` where a session server never takes `notifications/initialized`, over HTTP and stdio, and an answer to a request on the session's stream is given up on after as long. Either waited for as long as the server liked.
- A request over `http.Transport` holds one event of its answer's stream at a time, and none on the caller's arena, which kept every notification that came before the answer and a buffer of the message limit for each reopening.
- `Server.addTool` and `addDynamicTool` with no memory to read an input schema fail with `OutOfMemory`.

## [0.10.0] - 2026-12-22

### Breaking

- `parley.http` and `parley.oauth` are on uplink 0.12, whose `Client`, `Server` and `Handler` they take: a program that uses uplink beside parley moves to 0.12.1 with it.
- State sealed by an earlier version (`parley.state`) no longer opens, so a call waiting for input across the upgrade is refused with `-32602`, and its client starts it again. The state is bound to the call's arguments, as Fixed says below.
- What `stdio.Channel` and `stdio.Connection` keep of a message written in part is in their fields: `stdio.Channel.lines`, `turn` and `messages` where `stdio.Channel.writing` was, and `stdio.Connection.out` guards it with the `Out`. `stdio.Channel.init` and `stdio.Connection.init` set them, and take what they took.

### Changed

- Pins uplink 0.12.1, clearance 0.6.0 and strand-schema 0.1.2. An endpoint served over HTTP/2 has the server's `max_body` and `Timeouts` as one over HTTP/1.1 does.

### Fixed

- The state a handler keeps across rounds is bound to the call's arguments too, however the client spells them: a retry with others is `-32602`. `parley.state.Binding` gains `arguments`, which `parley.state.digest` makes.
- `Server.Filter` is asked about every URI a client watches, as `resources/read` asks: one it hides is left out of what `subscriptions/listen` acknowledges, and a session's `resources/subscribe` answers it as not found. A completion for a prompt, resource or template it hides has nothing to complete. `Server.mayRead` asks it.
- `Server.addPrompt` and `addDynamicPrompt` that fail (`Duplicate` among them) free the names of the prompt's required arguments.
- `Server.Options.logging = false` sends no log line, whatever level a request or a session asks for; a session's `logging/setLevel` is then a method the server does not have.
- What a handler gives that JSON cannot hold (text that is not UTF-8, a `Raw` that does not read), and a task's answer past the message limit, are internal errors that say so. A log line or progress message that cannot be written fails its call `HandlerFailed`.
- `Client.list` of `tools/list` that runs out of memory leaves the client whole, with the output schemas it had learned or the new ones, and says `OutOfMemory`.
- `process.Child.close` ends a server that reads nothing within its grace, a call still being written to it, which fails `Closed`. Added for it: `stdio.Channel.endWithin`.
- Over stdio a request's `timeout` covers its sending: a server that reads nothing times it out, and any behind it. A message is always written whole: one stopped partway by a cancel, a client's request or a server's log line, is finished by the next to write, and a request's cancel notice follows it.
- A URL elicitation asked on a session carries the `elicitationId` 2025-11-25 requires, one of its own for each.
- A session keeps nothing of an `initialize` it refuses.
- A session is the principal's who opened it (HTTP with an `Access`): its handlers and the server's filter see them in `Call.context.principal`, on Streamable HTTP and on HTTP+SSE. A request on the session from anyone else, its stream and its DELETE among them, is answered as one naming no session (404).
- A resource template matches every URI it describes: an expression ends where the rest of the template matches, so `file:///{name}.json` serves `file:///report.v2.json` and `repo://{+path}/meta` serves `repo://a/b/meta`.
- A tool's `structured` content and a client's `strand.json.Raw` arguments are checked and written on one line, as every other JSON value is, however they are laid out.
- Arguments that are not JSON within the client's limits fail the call (`Protocol`) with nothing sent.
- A tool call that runs as a task ends when the application does not give the input the task asks for: the task is canceled and the call fails, `Diagnostics.failure` saying why. A task that asks again under a key it used in an earlier round is answered again.
- The keys of a task's `inputRequests` are read however the server lays them out.
- A task's `lastUpdatedAt` is later at every change, two within one millisecond among them.
- `http.Endpoint` holds a session until its `initialize` is answered, and fails the request where it has no memory to keep the session.
- A tool call that runs as a task counts its rounds of input against `Client.Options.max_rounds`, leaves at least 10 ms between two polls whatever interval the server names, and cancels the task when the call is canceled or fails before the task has ended.
- A session's call over HTTP whose answer's event stream is reopened more than once holds one stream at a time, and frees each when it closes.
- The answers of a batch of more than one request read as the one JSON array they are, over stdio and HTTP+SSE. One there is no memory for leaves the others whole.
- `http.SseEndpoint` keeps nothing of a message its `Access` refuses.
- A Streamable HTTP session's GET stream is kept open by a comment every `keep_alive`, and ends when its client leaves, which may then open another. A session ended to make room for another ends its stream.
- `notifications/cancelled` on a Streamable HTTP session cancels the request it names, in a batch too: its handler sees `error.Canceled`, and its response ends with no answer. Added for it: `compat.Session.serve` and `cancel`, and `compat.canceledRequest`.
- `http.Endpoint` answers no more than `Options.max_in_flight` requests of a batch at once (64 by default); the others wait their turn.
- Over stdio the client reads the server's answers while the application answers a request of the server's (an elicitation the user is filling in). The server's requests are answered on tasks of their own, 64 at once; one past them is refused as busy.
- `oauth.Authorizer` refreshes tokens kept in `Options.store` that the server takes no more within the request that finds out, a run's first among them. `http.Transport.Authorization.Credentials` gains `kept`, which says so of any credentials.
- `Client.Options.timeout` covers a session's call over HTTP whole, the reopening of its event stream and the client's answers to what the server asks during it included, and so the wait a server asks for with `retry`.
- A request over HTTP whose time ends while its answer is read is `TimedOut`; `Client.connect` then opens a session with a server whose answer to `server/discover` never ends.
- A session client's `notifications/initialized` over HTTP carries `MCP-Protocol-Version`, as 2025-06-18 and later require, and `Client.connect` fails (`Refused`, `Unauthorized`) where the server does not take it.
- Over stdio and HTTP+SSE a message refused as it is taken (one that is not a valid request, one past `max_in_flight`) is refused by its own id, a string as a number.
- A connection over stdio or HTTP+SSE that runs out of memory, or is canceled, as it takes a message frees the message.
- A session whose client is gone (its input to a stdio server ended, its session over HTTP deleted) fails the requests still waiting for the client's input at once, so that `stdio.serve` returns.

## [0.9.1] - 2026-12-22

### Changed

- Pins almanac 0.1.1 and strand 0.16.1 and strand-schema 0.1.1 and uplink 0.11.3 and clearance 0.5.1 and conduit 0.11.3 and aegis 0.5.1.
- Development on preflight 0.23.1, the workflow generated for it; `site` in ci/preflight.json says what the package
  is in a release's `site.json`.
- Development on preflight 0.21.1, the workflow generated for it. ci/workflow.json gives the Linux release legs' measured seconds (`legs_seconds`, from the latest nightly) in place of `release_legs`, which preflight 0.21 refuses; each tier folds the legs into the fewest jobs they fit.

## [0.9.0] - 2026-12-20

### Breaking

- `types.readOptions` bounds a read and no more (its `limits`): what an MCP value is read accepting is `types.accept` (members a type does not name passed over), given beside it, as strand's JSON parses now take a comptime `json.Accept` before `json.ParseOptions`: `json.parseLeaky(T, arena, bytes, parley.types.accept, parley.types.readOptions(limits))`. A typed tool's arguments are read strictly, as before.
- Every duration in parley's API is its one duration type, aegis's milliseconds (`Client.Duration`, `Server.Duration` and the new `state.Duration`, one type), where five took std's `Io.Duration`: `Sink.keep_alive`, `state.Sealer.ttl` with `state.Sealer.init` and `state.Sealer.withKey`, `Client.Exchange.timeout`, and the `timeout` a transport's `Client.Transport.VTable.established` is given. Write `.literal("60s")` where `.fromSeconds(60)` was; a transport converts with `toIoDuration()` where it waits.
- `Client.RequestError` names why a request failed where it said `Closed`: `ConcurrencyUnavailable` (the `Io` has no task to keep the request's bounds, and nothing was sent), `Unreachable`, `HandshakeFailed`, `Protocol` and `Misconfigured`. The HTTP transport passes each of uplink's failures on by its meaning, where every one but a timeout was `Closed`, so a session client with no task for its stream is refused before anything is sent, on an uplink that refuses a dial it cannot bound. `Client.ConnectError`, and so `Client.connect`, take them too. An exhaustive switch over either needs the new arms. uplink is pinned at its main, 8ad9482, and clearance at its main, which names the refusal too.
- `Io` is taken per call, never kept: `stdio.Connection.init` takes none, and `stdio.Connection.deinit`, `stdio.Connection.finish`, `stdio.Connection.take` and `stdio.Connection.keepAlive` take `io`; `tasks.Table.init` takes none, and `tasks.Table.deinit`, `tasks.Table.lock`, `tasks.Table.create`, `tasks.Table.hold`, `tasks.Table.find` and `tasks.Table.sweep` take `io`; `Server.deinit` takes `io`, the one the server's task rounds ran on. `stdio.Connection.io` and `tasks.Table.io` are gone. Migration: pass the `Io` you passed to `init` to each of these calls.
- `Client.serveRequest` returns the named `Client.ServeRequestError` (`Canceled`, `OutOfMemory`), and `Client.Exchange.inbound` with it: an answer to the server's request that cannot be written for memory is `OutOfMemory`, where it became no answer and was never sent.
- `Client.Options.validator` and `Server.Options.validator` are required, with no default: every client and server states whether it validates against JSON Schema, `&parley.validation.json_schema` or `null`. Null gives up the checks (a client hands on a server's structured content whatever its output schema says, a server runs a dynamic tool's handler on arguments no schema checked and takes an elicitation's content unchecked); validation is never turned off by a line not written. Migration: add `.validator = &validation.json_schema` (with `const validation = @import("parley.validation");` and the module in the build) or `.validator = null` to each `Client.Options` and `Server.Options`. `Call.validator`, the server's, is a field a `Call` now requires beside `Call.arena`, `Call.context`, `Call.id`, `Call.io`, `Call.limits` and `Call.sink` (the server makes every call; a program that made one by hand sets it).
- The build options `http`, `process` and `oauth` are gone: `parley.http`, `parley.process`, `parley.oauth` and `parley.validation` are always declared, and uplink, conduit, clearance and strand_schema, lazy dependencies, are fetched with parley and compiled only in a program that imports the module over them. A library's option is a second instance of it for every distinct argument set, which Zig refuses in one program once two dependents differ. Migration: drop `.http`, `.process` and `.oauth` from `b.dependency("parley", ...)`. clearance is taken with its default options (clearance main c278fd1, where `clearance.oauth` is always declared).
- `Server.removeTool` and `Server.removePrompt` take `from`, the call asking when a handler removes one (null outside any call), and return `Server.RemoveError`: `Canceled` and `WaiterLimit`. `Server.removeResource` is unchanged.
- `http.Transport.Authorization`'s `credentials` takes the request's method and URL and returns `Credentials` (`authorization`, and a `dpop` proof), and its vtable gains `nonce`: what a DPoP-bound token needs per request.
- Every interface is embedded: its owner holds it as a field and recovers itself with `@fieldParentPtr`, where a `context: *anyopaque` was cast back. The interface's functions take a pointer to it, an option or a call takes that pointer, and the owner gives it from an accessor (`Stream.sink`, `Channel.transport`, `http.Transport.transport`, `oauth.Authorizer.authorization`, `oauth.Guard.access`). So it goes for `Sink` (its `Target`), `stdio.Out`, `Client.Transport`, `Client.Handlers` (`Client.Options.handlers` is `?*Handlers`), `http.Transport.Authorization`, `http.Endpoint.Access` (`access: ?*Access`), `oauth.Guard.Needs`, `oauth.Authorizer.TokenSource` and `SignIn` (the options hold pointers), `Server.Filter`, `Server.Completer` (`setCompleter(*Completer)`), `Call.TaskHook`, and `ToolHandler`, `ReadHandler` and `PromptHandler` (`addDynamicTool`, `addResource`, `addTemplate` and `addDynamicPrompt` take a pointer the server keeps; `typedTool` and `typedPrompt` give one that lives as long as the program). Each function is named for what it does with `Fn` after it (`sendFn`, `checkFn`, `callFn`), and a method of the same name calls it.
- The endpoints' uplink `Handler`s are embedded the same way, as uplink's `Server.init` takes `*Handler`.
- `Client.serveRequest` and `Client.Exchange.inbound` return `std.Io.Cancelable!Answer`: a handler that was canceled is `error.Canceled`, for the transport to return, where it became a JSON-RPC error sent back to the server.
- `stdio.Out.Error` is `error{ WriteFailed, Canceled }`, and `Out.beginFn` returns an `aegis.io.WriteEnd` (the writer, and why a write to it failed) where it returned the `*std.Io.Writer`. Migration: return `.causeless(writer)`, or `.init(writer, context, failureFn)` with your stream's recorded failure, and give a switch on `Out.Error` a `Canceled` arm.
- `stdio.serve` takes an `aegis.io.ReadEnd` and an `aegis.io.WriteEnd`, and so does `stdio.Channel.init` (`Channel.in` is a `ReadEnd`), where they took `*std.Io.Reader` and `*std.Io.Writer`: an end is the interface and what says why a read or write on it failed. Migration: pass `.fromFile(&reader)` and `.fromFile(&writer)` (or `.fromStream(…)` for a network stream) where `&reader.interface` and `&writer.interface` went, or `.causeless(&reader)` for an end that records no cause.
- `Server.HandleError` and `Call.Error` gain `Closed`: nothing to answer, because the stream the request came on is gone or a stream it opened was ended by its client. Handlers, `Server.notify`, `Call.progress`, `Call.log`, `subscriptions/listen` and the session layer said it with `Canceled`, and stdio's sink said `Canceled` for a request its client canceled; now `Canceled` from a handler always means its task was canceled. Migration: let a sink's `Closed` through (`try` does), and give a switch on either set a `Closed` arm that answers nothing.
- The declarations the two entries above change, by name. Every function that returns `Call.Error` or `Server.HandleError` returns `Closed` too: `Call.elicit`, `Call.input`, `Call.log`, `Call.progress`, `Call.roots`, `Call.runAsTask`, `Call.sample`, `Call.setState`, `Server.capabilitiesJson`, `Server.handle`, `Server.inputRequiredJson`, `Server.notify`, `Server.serve`, `compat.Session.handle` and `compat.Session.stream`; `registry.ownError` returns `Call.Error`. The embedded interfaces lose their `context` field and take the interface's pointer: `Sink` (`Sink.context`, `Sink.sendFn` and `Sink.keepAliveFn` are gone; a sink holds its `target`), `Call.TaskHook` (`Call.TaskHook.become` is `becomeFn`, `Call.TaskHook.context` is gone, and `Call.task` is a pointer), `Client.Transport` (`Client.Transport.context` is gone; `Client.Transport.request` and `Client.Transport.notify` take `*Transport`, as do `Client.Transport.VTable.request`, `Client.Transport.VTable.notify`, `Client.Transport.VTable.opened` and `Client.Transport.VTable.listed`; `Client.init` takes it and `Client.transport` is it), `Client.Handlers` (`Client.Handlers.context` is gone; `Client.Handlers.elicit`, `Client.Handlers.roots` and `Client.Handlers.sample` take `*Handlers`; `Client.Options.handlers` is `?*Handlers`), `ToolHandler`, `PromptHandler` and `ReadHandler`, also named `registry.ToolHandler`, `registry.PromptHandler` and `registry.ReadHandler` (`ToolHandler.context`, `PromptHandler.context`, `ReadHandler.context`, `registry.ToolHandler.context`, `registry.PromptHandler.context` and `registry.ReadHandler.context` are gone; `ToolHandler.call`, `PromptHandler.get`, `ReadHandler.read`, `registry.ToolHandler.call`, `registry.PromptHandler.get` and `registry.ReadHandler.read` are methods over `callFn`, `getFn` and `readFn`; `registry.Tool.handler` and `registry.Prompt.handler` are gone for `handling`, which a `registry.Tool` and a `registry.Prompt` require, and `registry.Resource.handler` and `registry.Template.handler` are pointers), `Server.Filter` (`Server.Filter.context` is gone, `Server.Filter.admit` is a method over `admitFn`, `Server.Options.filter` is a pointer), `Server.Completer` (`Server.Completer.context` is gone, `Server.Completer.complete` is a method over `completeFn`, `Server.completer` and `Server.setCompleter` take a pointer), and `Server.addDynamicTool`, `Server.addDynamicPrompt`, `Server.addResource` and `Server.addTemplate` take the handler's pointer. On `parley.http`: `http.Endpoint.Access` (`http.Endpoint.Access.context` is gone, `http.Endpoint.Access.check` is a method over `checkFn`, `http.Endpoint.Options.access` and `http.SseEndpoint.Options.access` are pointers), `http.Transport.Authorization` (`http.Transport.Authorization.context` is gone; `http.Transport.Authorization.credentials` and `http.Transport.Authorization.refused` are methods over `http.Transport.Authorization.VTable`, whose `http.Transport.Authorization.VTable.credentials` and `http.Transport.Authorization.VTable.refused` take `*Authorization`; `http.Transport.Options.authorization` is a pointer), and the accessors `http.Endpoint.handler`, `http.SseEndpoint.handler` and `http.Transport.transport`, which are methods where they were fields. On `parley.oauth`: `oauth.Authorizer.SignIn` and `oauth.Authorizer.TokenSource` (`oauth.Authorizer.SignIn.context` and `oauth.Authorizer.TokenSource.context` are gone; `oauth.Authorizer.SignIn.open` and `oauth.Authorizer.TokenSource.get` are methods over `openFn` and `getFn`; `oauth.Authorizer.Options.sign_in`, `oauth.Authorizer.Options.assertion`, `oauth.Authorizer.Options.store` and `oauth.Authorizer.Enterprise.subject` are pointers), `oauth.Guard.Needs` (`oauth.Guard.Needs.context` is gone, `oauth.Guard.Needs.scopes` is a method over `scopesFn`, `oauth.Guard.needs` is a pointer), and the accessors `oauth.Authorizer.authorization`, `oauth.Guard.access` and `oauth.ResourceMetadata.handler`. On stdio: `stdio.Out.context` and `stdio.Out.lines` are gone (`stdio.Out.Lines` embeds an `Out` for a writer), `stdio.Out.beginFn`, `stdio.Out.endFn` and `stdio.Out.keepAliveFn` take `*Out`, and `stdio.Connection.init` takes `*Out`; `stdio.Channel.in`, `stdio.Channel.init` and `stdio.serve` take aegis's stream ends, `stdio.Channel.out` is gone (a `stdio.Channel` holds its write end in its guarded `writing`), and `stdio.Channel.transport` is a method.
- A type's shared state is held by an aegis guard, which the type's methods take, where a public lock beside public fields was. Gone: `Server.lock`, `Server.tools`, `Server.resources`, `Server.templates`, `Server.prompts` and `Server.generations` (behind the guarded `Server.lists`); `Sink.End.mutex`, `Sink.End.ended` and `Sink.End.listener`; `compat.Session` (its fields: `compat.Session.mutex`, `compat.Session.arena`, `compat.Session.client`, `compat.Session.client_info`, `compat.Session.lifecycle`, `compat.Session.log_level` and `compat.Session.outgoing`), and `compat.Session.revision` is a method, as are `compat.Session.open` and `compat.Session.initialized`, which take the `Io` and answer under the guard; `stdio.Channel.mutex`, `stdio.Channel.write_mutex`, `stdio.Channel.closed` and `stdio.Channel.ended`, with `stdio.Channel.waiting` guarded; `stdio.Connection.jobs_mutex`, `stdio.Connection.take_mutex`, `stdio.Connection.write_mutex` and `stdio.Connection.ended`, with `stdio.Connection.jobs` and `stdio.Connection.out` guarded; `tasks.Table.mutex` and `tasks.Table.tasks`; `http.Endpoint.sessions_mutex` and `http.SseEndpoint.sessions_mutex`, with `http.Endpoint.sessions` and `http.SseEndpoint.sessions` guarded; `http.Transport.marks_mutex`, with `http.Transport.marks` guarded; and `oauth.Authorizer.mutex`, `oauth.Authorizer.active`, `oauth.Authorizer.issuer` and `oauth.Authorizer.registered`, with `oauth.Authorizer.failure` a method. `tasks.Table.answer`, `tasks.Table.ask`, `tasks.Table.cancelled`, `tasks.Table.complete`, `tasks.Table.fail`, `tasks.Table.find`, `tasks.Table.hold`, `tasks.Table.keepState` and `tasks.Table.sweep` take the table's `*Held`, from its guard.
- A time is an `aegis.units.Instant` (real time, milliseconds) where it was an `i64` of milliseconds: `tasks.Task.created`, `tasks.Task.updated`, `tasks.writeTime`, and the `now` that `tasks.Table.create` and the table's other methods take. A count is an `aegis.Atomic` of an `aegis.units.Count`: `Client.next_id`, `compat.Session.next_id`.
- `tasks.Task.cancel` is an `aegis.Signal(void)` where it was an `Io.Event`: set once, by the task's cancel. `process.Stderr.file` is an `aegis.own.Unowned(Io.File)`: the file is lent, never closed by the stderr it is, and read with `.get()`. `process.Child.kept` and `Server.Content.of` name their types, `process.Kept` and `Server.Content.Of`, now public.
- A task a transport starts and never reads the result of runs in an `std.Io.Group`, which ends it on `cancel` without a result to discard: `http.Transport.stream` and `stdio.Channel.reading` are `std.Io.Group`s where they were `?std.Io.Future`s, and `stdio.Connection.session_stream` is gone, the session's stream running in the connection's own `stdio.Connection.group`, which `finish` waits for and `deinit` cancels, as it does the requests.
- `build.zig.build` returns `error{LazyDependencyNeeded}!void`: it returns `error.LazyDependencyNeeded` once every lazy dependency the modules asked for is marked, as `std.Build.dependencyLazy` says, where it declared the modules without what was not fetched yet and returned `void`. A build that calls it directly `try`s it; the development build asks for its lazy dependencies with `dependency`, which ends the pass the same way.
- `tasks.Task.stop` is called under the table's lock, as every change to a task is: the first stop alone sets the task's cancel.
- `Client.CallError` gains `StructuredContentInvalid` and `OutputSchemaRefused` (a tool's result checked against its output schema, below), and so the errors of `Client.callTool`, `Client.list`, `Client.getPrompt` and `Client.readResource`, which return it.

### Changed

- Requires Zig 0.17.1 (`minimum_zig_version`), the family's Zig.
- Pins strand 0.16.0, conduit 0.11.0, uplink 0.11.0, strand-schema 0.1.0 and clearance 0.5.0, each on aegis 0.5.0; development on preflight 0.20.1 and shakedown 0.8.0, and the workflow generated for that preflight's ci, release and nightly tiers (its Windows links in one job).
- parley's own development holds it to the family's policy: `"policy": "family"` in ci/preflight.json, beside the hardened profile ci/workflow.json declares; the hardened and hardened-tsan legs pass.
- `wire.writeString` is strand's own string writer (`strand.json.writeString`, bad UTF-8 replaced), where parley kept a copy; the property tests write their JSON strings through it, off `std.json` (the family adoption pass).
- A task's times (`tasks.writeTime`) are written through almanac's calendar, a new dependency, in place of std's epoch arithmetic: an instant past almanac's last year, 9999, is written as its last instant, where std's arithmetic ran on unchecked.
- Family move, part B: pins aegis f52eabe, the one aegis of the family, and strand main cb3d74c, uplink main e3cd60c, clearance main 61767a3, conduit main 60ee9d6 and shakedown main c29751d, each on it; preflight ci-standard 158c176. uplink's `Method` constants are named in lower case (`.get`, `.post`, `.delete`); a session's event stream is read through the response's `readEnd`, where a canceled read is `error.Canceled` itself; a child's standard error file goes to conduit as the `aegis.own.Unowned` handle parley holds; the token store's `forget`, now cancelable, passes a cancel on.
- aegis 0.3: contracts are `assert.invariant` where `assert.pre` and `assert.post` were, and a listener waits on its ordered guard (`held.wait(&condition, io, deadline)`). Pins aegis breaking-0.3 (7bdb587), and strand, uplink, clearance, conduit and shakedown on it. A child's stderr, which conduit now lends as the `std.Io.File` itself, is read without `.get()`.
- Pins aegis 525f909, whose `io.ReadEnd` and `io.WriteEnd` are the stream ends `stdio` takes.
- Mixed operators are parenthesized where Zig master refuses them as ambiguous (`x catch … orelse y`): the parentheses say what Zig 0.17 already did, and nothing changes at runtime.
- An error with nowhere to go is logged (scope `parley`, as a warning) where it was dropped: a frame of a server's (`stdio.Channel`) or an event of a session's stream (`http.Transport`) passed over for want of memory, a session stream never read for want of memory, a server `process.Child.spawn` or `process.Child.deinit` could not end, and a read of a kept standard error that failed other than at its end.
- A claim the code makes where an error cannot come is checked in every build (`aegis.assert.never`), where `catch unreachable` was undefined behaviour in a fast build: a counted body that fits, a task's or a session's state checked under its lock, a signal set once under its lock, a secret allocated to its length.
- The process tests take the fixture server's path from their run, and the benchmark is its own fixture server
  (`parley-bench --fixture-server`), where both had the path compiled in and every check of either built the server
  first. The benchmark's memory rows read the same: medians of five runs 11,072 and 11,056 KiB at rest, 78,512 and
  78,576 KiB after a 64 MiB message, before and after, inside the spread of the runs.

### Fixed

- A server or client whose `Io` has no task to spare is served on Windows too: uplink and clearance pinned at their mains (bd2755e, da0f524), on reactor 768bbf4, which bounds a stream socket's read or write on the calling thread where `Io.Threaded` refuses a timed one. A batch whose request runs on its connection's own task, served on such an `Io`, failed on Windows with its request never read.

- Streamable HTTP: a cancel that lands while a `tools/call` request's `Mcp-Param-*` headers are checked against its arguments is returned, where it read as headers that agree and the call went on unchecked.
- A stdio request, or a legacy HTTP+SSE session, refused for memory says so (`OutOfMemory`), where it read as the in-flight or session bound reached.
- A tool or a prompt removed while a call ran its handler was freed under it: a typed handler lives in the entry, and a call held a pointer into it past the server's lock (`tools/call`, a task's round, `prompts/get`). A remove now unlinks the entry and frees it when the last call that found it ends. From outside any call it waits for that, so once it returns no call runs the handler and an application may free one it owns; canceled while it waits, it returns `Canceled` with the entry unlinked, and the last call to end frees it. From inside a call it never waits, for its own entry or another's, so two handlers removing each other's tools cannot wait in a cycle, and a handler may remove its own.
- HTTP+SSE: a POST arriving while its stream's `endpoint` event was still being flushed answered on the stream at the same time as the GET's flush (a data race ThreadSanitizer found); a POST now waits until that event is written.
- A cancel is returned as `error.Canceled` where it was taken for something else. A call canceled while the application answered the server's input sent the server an error and carried on to its next round; it now ends with the cancel, as does the stdio channel's reading and the HTTP transport's session stream. A call canceled while its answer's event stream was read came back `Closed`, and the session stream ended as if the server closed it. On the server side, `http.Endpoint` and `http.SseEndpoint` handlers whose task was canceled (a server stopping) returned as if done, so uplink ended the response as an empty 200 and kept reading the connection; they now return `error.Canceled`, and the connection ends unanswered.
- A request answered on the task that reads it (a session's handshake, log level and subscriptions always; any request when no task is free) took a cancel of that task for the request's own: `stdio.serve` read on, and `stdio.Connection.take` returned as if answered. Both now return `error.Canceled`, as they do when an answer or a batch's array is canceled while it waits for its turn on the stream. A batch request answered on an `http.Endpoint` connection's task, and a task's round run on the `tasks/update` request's task, likewise return the cancel where they answered as if done (the task ends cancelled). `http.Endpoint`'s and `http.SseEndpoint`'s streams return a cancel that lands as the response ends. `process.Child.spawn` reaps a half-started child with cancels held off, so the child is never left running and the cancel lands at the caller's next cancelation point.
- A canceled write to a stream parley was handed came back as the stream broken, and the cancel was spent. `stdio.Connection` asks its `Out` why a write failed: an HTTP+SSE POST answered on its own task (a session's handshake, log level, subscriptions) whose answer's write to the stream was canceled answered 202 as if it went out; it now returns `error.Canceled`, unanswered. `stdio.serve` asks its ends the same: an answer on its own task whose flush to stdout was canceled was taken for a broken stream and `serve` read on with the cancel spent, and a canceled read of stdin was `ReadFailed`; both now end `serve` with `error.Canceled`. A `stdio.Channel` write that was canceled (`process.Child`'s, to the server's input) came back `Closed`; it is `Canceled`, and the channel's reading returns it when it was answering a request of the server's.
- Out of memory is no longer taken for input that does not read: a `notifications/cancelled` the server could not read for want of memory (`stdio.Connection`), a `tools/list` entry, a marked argument or an event in a request's stream (`http.Transport`) now return `error.OutOfMemory`, where they were passed over as malformed.
- A task whose round's outcome could not be recorded for want of memory, and whose failure could not be either, stayed working until its time ran out; it now fails as out of memory, which needs no memory (`tasks.Table.failOutOfMemory`).
- An answer to a request of the server's that could not be copied for want of memory left its request to time out as refused (the session layer) or timed out (`stdio.Channel`); the request now fails with `error.OutOfMemory` at once.
- A `stdio.Channel` request canceled or timed out tells the server with `notifications/cancelled` written straight to its input, so a string id of any length is told, where one past 128 bytes was not; a cancel landing while it is told is returned as `error.Canceled`, where it was spent and `TimedOut` returned.
- An elicitation form's property whose name was over 256 bytes got no default filled; every property's does now.
- A request answered on `stdio.serve`'s own task whose handler had nothing to answer (a progress report to a stdout that is gone, a `subscriptions/listen` its client ended) ended `serve` with `error.Canceled`, as if its task were canceled; `serve` now reads on. `http.Endpoint` likewise returns without an answer for it, where it returned `Canceled`, and a canceled write of an event to a request's stream is `Canceled`, where it was the stream gone.


### Added

- `tasks.Table.failOutOfMemory`: fails a task as out of memory without allocating, its message and outcome constants the task marks as its own (`tasks.Task.failed_for_memory`), which nothing frees.
- JSON Schema validation on both sides, through a validator the application gives (`parley.Validator`, a pointer and its functions, as `std.mem.Allocator` is): `parley.validation.json_schema`, in the new module `parley.validation`, is strand_schema's (github.com/pedronaugusto/strand-schema 97cf747, a new lazy dependency, on strand main 7658e11, now parley's pin), every `format` asserted. The client checks a tool call's `structuredContent` against the `outputSchema` its `tools/list` gave (MCP: a client SHOULD): a result that is not valid, or has no structured content though the tool has an output schema, is `error.StructuredContentInvalid`, and an output schema that does not compile `error.OutputSchemaRefused`, each with why in `Diagnostics.schema`; a `pattern` strand_schema cannot run in linear time is left unchecked and named in `ToolOutcome.unchecked`; an error result is not checked. The server checks the arguments of a tool whose input schema it was given (`addDynamicTool`, or `ToolSpec.input_schema` stricter than a typed tool's type) before its handler runs, a refusal answered as an execution error (`invalid arguments: ...`), as an argument its type does not decode is; a given schema that does not compile is `AddError.InvalidSchema`. `Call.elicit` checks an accepted form's content against its `requestedSchema`: content it refuses is `InvalidInput`.
- DPoP (RFC 9449), MCP's `auth/dpop` and `auth/dpop-nonce`: `Authorizer.Options.dpop` asks for tokens bound to a key, with a proof on every token request and on every request a bound token goes on, and a nonce a token endpoint or MCP server asks for sent back. `oauth.Guard` takes DPoP tokens when its verifier does, answering with `DPoP-Nonce`.
## [0.8.1] - 2026-11-12

### Security

- Pins uplink 0.8.8, which refuses a tab in a URL and percent-encodes a target's bytes past ASCII: before it, the MCP endpoint URL a caller passes, and the protected-resource and authorization-server metadata URLs a server names, could put a tab onto the request line uplink sent. See uplink's advisory. Nothing else changes.

## [0.8.0] - 2026-10-28

### Breaking

- 2025-03-26 and 2024-11-05 are served through the session layer: `Revision` gains `@"2025-03-26"` and `@"2024-11-05"` (and `batches()`), `server/discover` and the version refusal name the five revisions served, and `Client.Options.revisions` offers all five by default. Nothing is down-levelled: fields the older revisions lack go out as they are.

### Added

- JSON-RPC batches where the revision has them (2025-03-26, 2024-11-05), read by one decoder (`wire.decodeBatch`; `wire.decodeFrame` for a frame that is one message or a batch; each `wire.Element` keeps the bytes it was written as): a session takes one on stdio and Streamable HTTP, refuses `initialize` inside one, and answers its requests as one array (Streamable HTTP: 202 when it holds no request, else one JSON array or one event stream). The client takes a server's batch and answers its requests as one array (`Client.Replies`); it sends none of its own.
- `parley.http.SseEndpoint`: 2024-11-05's HTTP+SSE transport on the server's side, behind the session layer. A GET opens a session and its stream, whose `endpoint` event names where to POST; each POST is answered 202, its answer sent on the stream.
- `stdio.Connection` and `stdio.Out`: the connection `serve` reads line by line, for a transport whose messages come and go in other frames (`take` one message, `finish`, `keepAlive`); HTTP+SSE is one.
- The fixture server serves HTTP+SSE at `/sse` beside `/mcp`.

## [0.7.0] - 2026-10-25

### Breaking

- `Client.Transport.VTable.opened` returns `Io.ConcurrentError!void`, and `Client.connect` returns its `ConcurrencyUnavailable`: an HTTP session whose `Io` gave no task for its GET stream connected without it, and missed every request and notification the server sent outside a request.
- `stdio.serve` returns `ConcurrencyUnavailable` when a session opens and the `Io` gives no task to send its list changes on, where it served on and the client never heard of them. Requests are still answered inline when no task is to be had.

## [0.6.0] - 2026-10-21

### Breaking

- Pins clearance 0.4.0, uplink 0.8.7, conduit 0.10.1 and aegis 0.1.14 (were 0.3.0, 0.8.2, 0.8.5 and 0.1.11): a build with parley moves to cloak 0.19's line through them, and `parley.oauth`'s signers take cloak 0.19's `PrivateKey`. A private JWK now signs a client's assertion (`clearance.jws.Signer.fromJwk`).

### Fixed

- The process tests failed on every macOS and Windows leg (`FileNotFound`): they were given the fixture server's path in the building runner's cache, which a runner replaying them has not. The fixture is named through preflight 0.13.0's `addTestProgram`, by its path from the package root, and replays with the tests; the benchmarks' fixture likewise, under its own name.
- The stdio test of a stream ended by its client's cancellation changed the tools before the server had read the cancellation, so the still open stream was told of the change first (6 of 15 runs in ReleaseFast under load): it now waits for the next request's answer, which follows the cancellation in reading order.

## [0.5.2] - 2026-10-17

### Added

- `Sink.end` (`Sink.End`): a transport ends a stream a request opened by an explicit act, never by canceling its task. stdio ends a `subscriptions/listen` stream when its client cancels it or the input ends, and the session's stream at the input's end, then waits for each to return; HTTP ends a `subscriptions/listen` stream when its client leaves, and a session's GET stream when the session is deleted (it ran on until the server closed). A lost cancellation can no longer hang a stream at shutdown.

## [0.5.1] - 2026-10-17

### Added

- `parley.oauth.Authorizer` grants `.enterprise` and `.jwt_bearer`. `.enterprise` is MCP's enterprise-managed authorization: the user's token at the enterprise's identity provider (`Options.enterprise`: its issuer, its token endpoint or discovery, the client there, the token as a `TokenSource` the application keeps) exchanged for an ID-JAG naming the authorization server, the client and the resource, which the authorization server redeems for the access token; no sign-in, and a step-up is a new exchange for the wider scope. `.jwt_bearer` presents a workload's identity token (`Options.assertion`) as the grant, with the client registered beforehand or none. Conformance: `auth/enterprise-managed-authorization` and `auth/wif-jwt-bearer` pass at both revisions (not scored); every scored client scenario is unchanged.
- A secret registered beforehand is also sent as `client_secret_jwt` where the server lists only that.

### Changed

- `parley.oauth` pins clearance 0.3.0.

## [0.5.0] - 2026-10-17

### Breaking

- `http.Transport.init` takes `Options`; its `authorization` gives each request its credentials and answers a 401 or 403 (`parley.oauth.Authorizer` is one). A refusal that stands is `Client.RequestError.Unauthorized`, which `Client.connect` returns instead of trying a session.
- `http.Endpoint.Options.principal` is `access`: an `Access` checks every request (POST, GET and DELETE) before anything else is read of it, and admits it for a principal or refuses it with a status, a `WWW-Authenticate` challenge and a body (`parley.oauth.Guard` is one).
- `Server.Reply.result` is a `Server.Body`, not bytes: a tool's result and a resource's contents are counted when the reply is made (one past the message limit is still refused before a byte goes out) and written from what the handler returned as the transport writes the answer (`Body.write`), so the answer holds no copy of them; every other result is `.json`. `Body.whole` makes one whole on an arena.

### Added

- `parley.oauth` (build option `oauth`, on by default with `http`; fetches clearance): MCP's authorization. `Authorizer`, a client's side: on a 401 or a 403 `insufficient_scope`, the resource's metadata (RFC 9728) from the challenge or its well-known locations, its `resource` held to the server's URL, the authorization server's metadata, the client as that server knows it (registered beforehand, a client ID metadata document, or registered now with RFC 7591 as a `native` or `web` application), the scope (the challenge's, else the resource's, what was granted before kept, `offline_access` where listed), and the tokens: kept ones, a refresh, a sign-in (the authorization code with PKCE, RFC 8707's resource, RFC 9207's `iss`), or the client's own credentials (`client_secret_basic`, `client_secret_post`, `private_key_jwt`); a token store between runs; a server that changes forgets what the old one issued. `Guard`, a server's side: an endpoint's `access` holding every request to a bearer token for this resource (a JWT against the authorization server's keys, or introspection) and the scopes it needs, 401 and 403 with the challenge. `ResourceMetadata`: the resource's metadata document and where it is served. Conformance: both client legs' `auth/*` scenarios pass (25 at 2026-07-28, 14 at 2025-11-25), and the client credentials ones (not scored).

### Changed

- A large message costs about its own size: stdio reads each line onto the allocator, not the request's arena (whose growth kept every size the line passed through), and HTTP its body; stdio and HTTP write an answer straight to the stream (as JSON of its declared length, or as the stream's last event through uplink's `wire.sse.EventWriter`) instead of framing a copy. A 64 MiB echo over stdio peaks at 82 MiB on macOS, from 297 MiB.
- Pins uplink 0.8.2 (`wire.sse.EventWriter`); `parley.oauth` pins clearance 0.2.3.

### Fixed

- A tool result or resource past one of strand's limits inside the message limit (a string longer than it) was answered "out of memory"; it is answered as past the message limit.

## [0.4.0] - 2026-10-17

### Breaking

- One message limit governs every read and write: `Server.Options.limits.message` (and `Client.Options.limits.message` on the client side), 16 MiB by default. The transports read it (`stdio.Options.max_message`, `http.Endpoint.Options.max_body` and `stdio.Channel`'s options are gone; `Channel.init` takes no options, `process.Options.channel` is gone), and every decode takes strand's limits from it through `wire.limitsFor`: the envelope, params, a tool's arguments, `_meta`, the client's reads of results. Before, a message within a raised limit was refused "past a limit" by strand's 16 MiB defaults inside it. An answer longer than the limit is answered with an internal error rather than written.
- `wire.DecodeOptions.limits` is required; `wire.idFrom`, `meta.read`, `types.ClientCapabilities.hasExtension`, `registry.headerParams`, `registry.list*`, `tasks.Table.answer` take the limits; `types.read_options` and `types.write_options` are `types.readOptions(limits)` and `types.writeOptions(limits)`; `Server.notify` is a method; `Client.Transport.VTable.listed` takes the client.

### Added

- `wire.limitsFor`, `wire.default_message`, `Server.jsonLimits`, `Client.jsonLimits`, `Client.Limits`; `Call.limits` for a handler that reads a value it is given.

### Fixed

- stdio refused a line exactly as long as its limit.

## [0.3.1] - 2026-10-17

### Changed

- Pins conduit 0.8.5 (`Child.memory`, which the benchmarks read a server's memory with) and, for development, shakedown 0.4.10 (latency rows).
- The benchmarks drive a server process as a client does, over stdio and Streamable HTTP, in both eras: cold start, `tools/list` of 100 tools with large schemas and an echo call (each request timed alone: p50 and p99), a `ping`, an echo and a cancellation beside a long call, and TM Dev Lab's MCP workload (50 clients at once, a session per call); `parley-bench memory` reads the server's memory at rest and after a large message. Any server that takes the fixture server's arguments is measured the same way: `parley-bench -- <server>`. The fixture server serves over HTTP too (`--port`), on a reactor runtime.

## [0.3.0] - 2026-10-17

### Breaking

- `parley.http` is on uplink 0.8.0, whose TLS options name cloak 0.14's types: a program that pins uplink pins 0.8.

### Changed

- Pins uplink 0.8.0 (`Request.gone`; cloak 0.14 under it).

### Added

- `parley.process` (a module of its own, on conduit, fetched only when built; `.process = false` leaves it out): `Child.spawn` launches an MCP server as a child process with a `parley.Client` on its standard streams; `Child.close` ends it as stdio's shutdown says (its input closed, a grace to exit, then asked to stop, then killed), and what the server started ends with it unless `Options.descendants` says otherwise; its standard error is this process's, the null device, a file, or its latest bytes kept (`Child.stderrTail`).
- `parley.http`: a 2026-07-28 request whose client closes its stream is canceled while its handler runs (the revision's cancellation over HTTP), not only at its next write: the handler runs beside uplink's `Request.gone`. The session era keeps a disconnect apart from a cancellation, as its revisions say.
- `stdio.Channel.end`: nothing more is written, so the stream under it can be closed while answers already asked for are read.

## [0.2.0] - 2026-10-17

### Breaking

- `registry.freeHeaderParams` frees the slice `headerParams` returned too; the caller freed it apart.
- `Server.AddError` has `TasksNotServed`: a tool that may run as a task, on a server without `Options.tasks`.

### Fixed

- `registry.headerParams` kept the marks it had found when it refused a schema: a client listing a server's tools lost memory with each input schema it refused.
- stdio: `logging/setLevel`, `resources/subscribe` and `resources/unsubscribe` are answered before the next line is read, so the requests after them find them applied (a tool's log line sent right after `logging/setLevel` could be dropped).

### Added

- The tasks extension (`io.modelcontextprotocol/tasks`), both sides. Server: `Options.tasks` (how many held, their time to live, the poll interval), `ToolSpec.task` (`forbidden`, `optional`, `required`), `Call.runAsTask` (the call answered with a task, the handler going on as it), `tasks/get`, `tasks/update` (input given, the handler run again with it), `tasks/cancel`, task statuses on `subscriptions/listen` (`taskIds`, `notifications/tasks`), `-32021` for a required-task tool or a task method asked by a client that did not declare it, `Mcp-Name` held to the task's id over HTTP. Client: `Options.tasks` declares it; a tool call answered with a task is polled to its end, its input given, and returned as if answered at once. The conformance server's task fixtures; the suite's ten tasks scenarios pass.
- `Server.Limits.quiet_rounds`: rounds a task's handler may run back to back asking for nothing.
- Properties, fuzzed, over the header values a peer sends (the Base64 sentinel) and over the `x-mcp-header` marks of any input schema.

## [0.1.0] - 2026-10-17

### Added

- `Server`, the core: a 2026-07-28 request answered from what it carries (`serve`: the `_meta` version, client capabilities and identity; `-32602` without them, `-32022` naming the versions served), one reply per request. `server/discover`; tools, resources, resource templates (RFC 6570) and prompts, listed in the order they were added, a page at a time with cursors refused once their list changed, with `ttlMs` and `cacheScope` set per list; `completion/complete`; progress and per-request log lines on the request's stream; `subscriptions/listen`, acknowledged, tagged, and fed by coalescing per-stream flags.
- Tools typed by their handlers: input and output JSON Schemas derived from the argument and result types at compile time (`strand.json.schema`), arguments decoded into them (a bad one an error the model reads), structured results; dynamic tools and prompts with schemas of their own, kept byte for byte.
- Input across rounds (multi round-trip requests): `Call.elicit`, `sample`, `roots`, `error.InputRequired`; the handler's state sealed with XChaCha20-Poly1305, bound to the principal, the method, the tool, prompt or resource and an expiry (`state.Sealer`); `-32021` naming a capability the client did not declare.
- `compat.Session`: the session revisions (2025-11-25 and 2025-06-18) above the core: `initialize`, `ping`, `logging/setLevel`, `resources/subscribe` and `unsubscribe`, input asked as the server's own requests, list changes and resource updates on the session's stream.
- `stdio.serve`: a server over stdio, one message a line, a task per request, `notifications/cancelled`, both eras.
- `Client`: era detection (`server/discover`, else `initialize`), requests with their `_meta`, input answered by the application's handlers and retried, a session server's requests answered, form defaults applied; `stdio.Channel`, its transport over a process's streams.
- `parley.http`, Streamable HTTP on uplink: `Endpoint` (Host and Origin checked, `MCP-Protocol-Version`, `Mcp-Method`, `Mcp-Name` and `x-mcp-header` arguments held to the body, JSON or an event stream, sessions with their GET stream and DELETE) and `Transport`, the client's side (the same headers sent, a session's stream read and resumed).
- `conformance/server.zig` and `conformance/client.zig`, what the official conformance suite drives.
- `wire`: JSON-RPC 2.0 as MCP speaks it. `decode` reads a message's envelope and tells a request, a notification, a result and an error apart, leaving `params` and `result` as their bytes; a refusal names its code and, when it could be read, the id. `writeRequest`, `writeNotification`, `writeResult` (and `beginResult`/`endResult` around a result written in place) and `writeFailure`.
- `Revision`: the protocol revisions parley speaks.

[Unreleased]: https://github.com/pedronaugusto/parley/compare/v0.15.0...HEAD
[0.15.0]: https://github.com/pedronaugusto/parley/compare/v0.14.0...v0.15.0
[0.14.0]: https://github.com/pedronaugusto/parley/compare/v0.13.0...v0.14.0
[0.13.0]: https://github.com/pedronaugusto/parley/compare/v0.12.0...v0.13.0
[0.8.1]: https://github.com/pedronaugusto/parley/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/pedronaugusto/parley/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/pedronaugusto/parley/compare/v0.5.1...v0.7.0
[0.5.1]: https://github.com/pedronaugusto/parley/compare/v0.5.0...v0.5.1
[0.5.0]: https://github.com/pedronaugusto/parley/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/pedronaugusto/parley/compare/v0.3.1...v0.4.0
[0.3.1]: https://github.com/pedronaugusto/parley/compare/v0.3.0...v0.3.1
[0.3.0]: https://github.com/pedronaugusto/parley/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/pedronaugusto/parley/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/pedronaugusto/parley/releases/tag/v0.1.0
