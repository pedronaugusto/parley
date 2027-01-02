# parley's design

The design as built: how parley serves and speaks MCP, and why. The API and usage are in the README.

## Decisions

- **2026-07-28 is the core, stateless; the older revisions are a session layer above it.** 2025-11-25,
  2025-06-18, 2025-03-26 and 2024-11-05 are served by `compat.Session` (the `initialize` handshake); an
  `initialize` for another version is answered with 2025-11-25. Claude Code probes `server/discover` and falls
  back to `initialize`; Codex sends `initialize` 2025-06-18 only; SDK clients pinned to the two oldest still ship.
  A server that answered only the new revision would serve none of them.
- **No down-levelling.** Fields an older revision lacks (`structuredContent`, `outputSchema`, `title`,
  `resource_link`, `_meta`) go out as they are, as the TypeScript SDK does; elicitation stays gated on the
  client's declared capability. Batches exist only where the revision has them (2025-03-26, 2024-11-05), through
  one decoder bounded by the message limit and the in-flight cap.
- **One request, one response.** The core maps one decoded request to one response and the notifications that
  belong to it, and holds no connection state: the revision's own rule, and what makes the core testable without
  a transport and fast to fuzz.
- **One handler model for input: multi round-trip.** A handler that needs elicitation, sampling or roots returns
  "input required"; the 2026 core sends that as the result, and the session layer asks the client itself, gathers
  the answers and calls the handler again. Two ways of asking would be two code paths in every tool. The state a
  handler keeps across rounds is sealed by the server (keyed to the principal, the method, the request and an
  expiry), so a client can neither read nor change it; a bad one is `-32602`.
- **Schemas come from Zig types**, at comptime, from the same type policy that encodes and decodes them
  (strand's), so a tool's schema is true of what it reads. A hand-written schema is kept byte for byte. A
  typed tool's arguments decode into its parameter type; a decode failure is a tool execution error the model can
  correct, not a protocol error. Validation against a schema is a `Validator` the caller gives
  (`parley.validation` has strand_schema's); a remote `$ref` is never followed.
- **Modules over lazy dependencies.** `parley` needs std, aegis, strand and almanac; `parley.http` adds uplink,
  `parley.process` conduit, `parley.oauth` clearance and uplink, `parley.validation` strand_schema. `parley` is
  always declared; each module over it is made by a function of parley's `build.zig` (`http`, `process`, `oauth`,
  `validation`) on the first ask, and kept with the instance. Those functions alone ask for the lazy dependencies,
  so a stdio server fetches none of uplink, cloak, warp or reactor. A choice is the program's asks, never a build
  option: every project reaching parley builds the same one. `parley.http` exports the uplink its signatures use,
  so a program names that one without pinning it.
- **Io is the caller's.** Every blocking call takes `io`; parley stores none and runs no loop of its own. A
  request runs as a task in its connection's group (`io.concurrent`), so a long tool never blocks a
  cancellation, a ping or another request; one task at a time writes to a connection, a message whole. No `io.async`.
- **One change channel.** `subscriptions/listen` fans out list changes and resource updates; the legacy
  notifications and `resources/subscribe` are listeners on it. Pending changes coalesce (a flag per kind, a
  bounded set of URIs per listener), which is correct because each one means "fetch again", and a slow reader
  costs no queue.
- **One way in for what a server says unasked.** A transport hands every notification to the client, which reads
  it once (`notice`) and tells the one it names: the request its progress token is of, the subscription its id is
  of, else the client. Nothing queues on the way: progress keeps the newest report, a change is a flag, a log line
  is handed over as it is read.
- **A subscription is one object in both eras.** `Client.subscribe` keeps the same listener a server's streams
  are made of (`subscriptions.Listener`: a flag per list, a bit per watched name). Under 2026-07-28 the stream of
  a `subscriptions/listen` marks it; in a session the session's own notifications do, after `resources/subscribe`.
- **One form around a request, on both sides** (`Around`): a list of steps, each given what comes after it.
  `Server.Middleware` and `Client.Middleware` are that form over a server's request and a client's.
  Without steps the call goes straight on, and nothing is made for them.
- **Extensions stand on what any program can use.** A method of a program's own (`Server.addMethod`,
  `Client.request`), a declared extension (`Server.addExtension`, `Client.Options.extensions`) and paging
  (`Client.listAll`) are public, and `parley.skills` and `parley.apps` are written on them.
- **Authorization is clearance's.** parley holds MCP's binding (which resource, which scopes, the probe) over
  clearance's OAuth client; a server is a resource server with a verifier the caller supplies.
- **Every limit is finite**, an aegis quantity in `Options`, raised explicitly: one message limit that bounds
  every read, decode and answer either way (strand's limits derived from it), in-flight requests, listens, input
  requests, state size and lifetime, legacy sessions, timeouts, tasks.
- **ACP's types are one shape over its versions** (`parley.acp.types`), and share nothing with MCP's by force: its
  content has members MCP's has not, and its sets are open. Where two versions name one thing twice, the later name
  is used; where they mean different things, the type has both. A word or a kind nobody named yet is kept, and a
  field of an update says whether it was left out, null or given (`types.Patch`). A known kind with a body that does
  not read is an error, but for the members the protocol's schema marks as ones to do without: those are read as if
  they had been left out, and a marked list without the items that do not read, so that one bad capability does not
  cost a connection. `types.Skipped` has the names of what was passed over, and the bytes that were read have the
  rest. A version's own names and shapes are in one file (`acp/v1.zig`), which makes `types` of them and them of
  `types`. Its tests read every example of the protocol's pages, and hold each method, each record in it and each
  mark against the protocol's schema, both ways (`testdata/acp`). What an agent wrote is spelled out for a screen by
  `acp.show`, and what may hold a
  credential prints as its name.
- **An ACP client is one reading task and a queue for each session** (`acp/Link.zig`). The reader gives a message
  its place by reading whose it is, and `Session.next` reads the rest on the caller's task and arena, so the order of
  the wire is the order of the queue and a long update holds nobody up. All the state is under one lock, never held
  while anything waits, and never while an ask is taken: an answer is told under the asks' lock, and takes the state's
  after it. Unread bytes past `Limits.held` stop the reading, which stops the agent, unless something is waited for that
  only reading on brings: a call, or a session whose reader waits for a prompt's answer or its opening. A reader
  with something to read waits for that, not for more. Where the agent has to be read on past `Limits.most`, the session
  holding the most is given up, by name, once every task had time to say that it waits no more: so a session alone is
  not given up for the length of its past, however slowly it is read. A sign-in is no such call: a person in a browser
  may take an hour. An answer that changes a session (its opening, a setting) is taken where it is read, so what the
  agent says after it finds the change made.
- **A permission request is always settled**: by the program's decision, or as canceled by a cancel, by the end of the
  session's last prompt, by a session given up or freed, or by the end of the conversation. Each leaves the list of those
  that wait under the lock, once, and whoever took it out answers it, on the task that writes refusals, so that neither
  the reader nor a person's click waits for a slow agent. Where the conversation is over (`closed`, `gone`, `nonsense`)
  nobody is left to answer: it is dropped. A prompt's own requests are withdrawn before it is settled, so a program that
  reads one turn sees each of them end.
- **Silence is a session's, and told to it**: an agent that hangs in one goes on talking in another, and a build may be
  quiet for longer than any limit is right for. So each session counts what moves in it, the program hears once that
  nothing did, and only the program ends anything.
- **A session opened again is one at once**, whose first events are its past: `Client.reopen` returns when the request
  is sent, and the answer is an event, so a past of any length is read as it comes and nothing has to hold it whole. A
  new session has no past, and `Client.open` returns when it is open. Each such request is noted until its answer is
  read. Where the answer comes and nobody waits for it any more, the session it opened is closed, where the agent can.
- **A cancel** takes the session's own permission requests out, never those of a session it started, and marks its
  prompts, in one step under the lock, so that a decision after it is `Gone`; then the agent is told, with
  `session/cancel`; then the requests are answered as canceled. What becomes of a prompt turns on how far it is:

  | The prompt is | What a cancel does |
  | --- | --- |
  | listed, or being written | marks it: `session/cancel` goes out again right behind it, in the same turn to write, since the agent may have been told before it had the prompt |
  | sent | marks it: the agent is told, and answers it |
  | cut partway, out of time or its task canceled | nothing is left to mark. Canceled or not, the rest goes out before the next message, and `session/cancel` right behind it: every agent has that, and `$/cancel_request` is optional |
  | answered | nothing |

- **LSP is parts, not a framework** (`parley.lsp`). What a server knows and how it schedules its work are its own:
  one may answer on the task that reads, in order, or hand each `Peer.Incoming` to a task. `Lifecycle` and
  `Documents` are values it holds and asks, and do no input or output.
- **LSP's types are written from the protocol's model of itself** (`tools/lsp_types.zig`, from
  `testdata/lsp/metaModel.json`), every one, and `bay test` holds the file to it. A type has the protocol's name; a
  choice the protocol leaves unnamed has its type's and its member's (`HoverContents`). Members are in this
  language's case. One left out is null, and one that may be null besides is an optional of an optional. Sets of
  words and numbers are open. In a choice between records the one that asks for more is tried first, and the one that
  asks for less refuses a value with a member of the other's: an edit whose range does not read is no whole text. It
  does not where what the other asks for is of another kind in it: a code action's `command` is an object and a
  command's a string, so a code action may have an `arguments` of its own. The model is added to in one place: a
  `DocumentFilter` may be a string, which it calls deprecated and servers still send. The tests read and write back
  whatever the model allows, and the same with one value wrong, which is refused or kept.
- **LSP's types are read and written by one reader and one writer** (`described.zig`), which go over a description of
  a type: its members, their names, where each lies in memory and what it holds, made from the type when the program is
  compiled. With code of its own for each type, `InitializeParams` and what it holds took an optimised build two
  minutes of one core and 3.7 GB. A type of a program's own, and one of MCP's or ACP's, is
  read by code of its own as before, and may hold one of LSP's or stand in one (`lsp.With`). Limits, errors and what
  is kept are those of `strand.json` either way, and the tests hold one against the other. The bytes of a place become the
  value in `places.zig` alone, by steps that hold them to its size and alignment in a safe build.
- **An edit counted in a text nobody has is not applied**: after a change that could not be read a document's text is
  null until the client gives it whole. A guess would put the next edit in another place. A notification has nobody
  waiting to hear that it was lost, so `Peer.Handler.strayFn` hears of every message that names no request and was
  not read, whether or not the other side is told, and `lsp.loseNamed` and `Documents.loseAll` are what to do then.
- **A text has as many UTF-16 units as the client's.** An edit that begins or ends inside a surrogate pair leaves the
  other half, as U+FFFD: half a pair has no UTF-8. Two halves that one edit brings together are the character they
  are. A question about such a place is answered for the character. Halves that come together later are a character to
  the client, and here stay two: which half a U+FFFD was is not kept. So a text that had one says that it may differ
  (`Document.mayDiffer`, `text.Lines.may_differ`), from the edit that left it, or the text that came with it, until
  the client gives the text whole and without one. Every place in it is still where the client has it.
- **A position is looked up, not looked for**: a document keeps where about each kibibyte of it starts, with its line
  and character, and a change moves them. Each edit of a message looks at the blocks those are kept in, 64 to 128 to
  a block, and into the one or two it is in: of a text of 16 MiB at some hundred places, not at 16 thousand.
- **A document has a greatest length**, `Documents.longest`, 32 MiB unless it is set: a message has a bound, and a text
  that grows with each has none. A longer one is not kept, as one that was lost. How many documents are open nothing
  bounds: the client started the server, and says.
- **Nesting** is read to 128 deep, strand's bound for a message. A request or a notification is written no deeper, and
  its sender is told at once (`NotJson`): the other side would lose it. An answer is written to 512: an honest one
  may nest as deep as the program it is about, some readers take it, and a value that holds itself ends. A request
  too deep to read is refused under its id.
- **Not built:** ACP version 2, its agent side, files, terminals and elicitation for an agent, `session/fork` (all but
  the agent side reachable by `Client.request` and `Client.Handlers`); HTTP+SSE's client side, a legacy server's SSE resumability, 2025-11-25's experimental tasks
  (the tasks extension replaces them), network `$ref`, a WebSocket transport (no spec).

## How it behaves

**One request, one reply.** `Server.serve` answers a 2026-07-28 request from
what it carries: its `_meta` names the protocol version and the client's
capabilities (a request without them is refused, `-32602`; a version not
served, `-32022` with the versions that are), and nothing is kept between
requests. A request's notifications (progress, log lines when its `_meta` asks
for them) go to a sink the transport gives, the request's own stream. Every
result carries `resultType`; `server/discover`, the lists and `resources/read`
carry caching hints (`ttlMs`, `cacheScope`), set per list in `Server.Options`.
Lists are written in the order their items were added, a page at a time when
`page_size` is set, each item's JSON made once when it is added; a cursor into
a list that changed since is refused.

**Input across rounds.** A handler that needs the user (an elicitation), the
client's model (sampling) or its roots asks through its `Call` and returns
`error.InputRequired`; the client is asked for everything recorded at once and
retries with the answers. What the handler keeps between rounds
(`Call.setState`) travels with the client sealed with XChaCha20-Poly1305 under
the server's key, bound to who asked, the method, the tool, prompt or
resource with the arguments given it (however they are spelled), and an
expiry: it can be neither read, changed nor replayed on another request. A
session keeps the state itself while its client is asked, however long that
takes, and takes none from the client. Asking a client for what it did not
declare is `-32021`, naming the capability.

**Tasks.** A server given `Options.tasks` serves the tasks extension
(`io.modelcontextprotocol/tasks`). A tool registered with `.task = .optional`
or `.required` may run as a task: its handler calls `Call.runAsTask`, the call
is answered with the task at once, and the handler goes on as it; the client
polls `tasks/get` for its status and outcome, gives the input it asks for with
`tasks/update` (the handler runs again with the answers, as a retry would) and
stops it with `tasks/cancel`. A `subscriptions/listen` stream that names tasks
carries their statuses. Input asked before `runAsTask` is the call's own
rounds. A task's id is 128 random bits and only the principal that made it
sees it; tasks are held up to `max`, each for `ttl` from when its call became
it. A client that did not declare the extension gets the call answered as
asked, or `-32021` for a tool that must run as a task.

**The session revisions.** An `initialize` without a 2026-07-28 `_meta` opens a
session (`compat.Session`): the process on stdio, an `Mcp-Session-Id` over
HTTP. The session holds what a modern request would carry, and answers what
only those revisions have: `ping`, `logging/setLevel`, `resources/subscribe`.
It is the principal's who opened it: its requests are theirs, and over HTTP a
request on it from anyone else finds no session.
Input a handler asks for goes to the client as the server's own requests
(`elicitation/create`, `sampling/createMessage`, `roots/list`), and the
handler is called again with the answers. A handler is the same in both eras.
An `initialize` for a version parley does not speak is answered with
2025-11-25. A session at 2025-03-26 or 2024-11-05 takes a JSON-RPC batch, read
by one decoder (`wire.decodeBatch`) and bounded as single messages are, no more
than `max_in_flight` of its requests answered at once:
`initialize` inside one is refused, and the answers to its requests go back as
one array (one line on stdio; over Streamable HTTP a 202 when it holds no
request, else one JSON array or one event stream). They are gathered into no
more than one message (`compat.Answers`): each request is promised room for a
refusal before the first runs, an answer the others leave no room for is that
refusal, and a batch without the room is refused whole. Nothing is
down-levelled for the older revisions: fields they lack go out as they are, as
the TypeScript SDK sends them.

**Changes.** A tool, prompt, resource or template added or removed, or a
resource updated, is told to every open `subscriptions/listen` stream that
asked for it, and to every session's stream; a tool that is not listed is told
to none. A call holds what it runs: an entry removed while calls of it run is
told at once and freed when the last ends, which a remove from outside any call
waits for. A change never queues: each stream keeps a flag per list and a bit
per watched resource, so a slow reader costs the same however many changes it
misses.

**Limits.** One message limit, `Server.Options.limits.message` (16 MiB by
default; `Client.Options.limits.message` on the client), bounds every message
either way: what a transport reads (a longer line or body is refused unread),
every read of a value within it (strand's limits grow with it, so a raised
limit is never undercut by a default inside it), and every answer written (one
past it is answered as an internal error instead).

**A conversation.** `Peer` is one end of a JSON-RPC conversation in which both sides ask and both answer: it knows
nothing of MCP, and a program may put a protocol of its own on it. One task reads (`Peer.run`, or `Peer.take` for a
framing of the caller's), and hands on one message at a time in the order it came, an answer to the request it is of
among them; so what was told before an answer is heard before it. That task writes nothing: what it refuses is
written by a task made for it, and by the reader only where the `Io` has none to give. Everything else is written by
whoever sends it, whole, one message at a time; the rest of one whose task is canceled goes out before the next
message, and the notice that its request is given up right after it. A request of the other side's is its own memory
(`Peer.Incoming`), settled once from any task. What is too long to read is still told to the request it answers, or
refused under its own id. At the end of the input what was read is handed on first, then every request still waiting
is told, then the handler hears the end. `Peer.finish` waits for the answers still worked out, as long as they take;
a side that does not take a message being written for it within `Options.last_writes` (30 s, twice that at most) is
taken for gone, and nothing more is written.

Messages lie in the stream one a line, or each after a header with its length (`Options.framing`). One longer than
`Options.message` goes by unheld, by its length, and is refused under its id. Where a header has no length, nothing
after it can be found, and the reading ends as `Unframed`.

**stdio.** One message a line. Each request is a task of its own: a long tool
holds up nothing behind it, and `notifications/cancelled` cancels its task,
after which nothing more is written for it. A message stopped partway, its
task canceled, is finished by the next to write, so a line is always whole. A
client's request sends on a task of its own: its time covers the sending, and
a server that reads nothing holds up no caller past it. What a session server
asks the client is answered on tasks of their own too, 64 at once (one past them
is refused as busy), so the answers behind it are read meanwhile. The client's
first request starts the one task that reads the server. Each end (`stdio.Connection`, `stdio.Channel`) is a `Peer`. A line
past the message limit is refused under its request's id, where that is short enough to keep, and the next one read;
at the client, one that is an answer ends its request with `error.Protocol`. At the end of input the requests read are
answered (one that waits for its client's input as refused it) and the streams
ended; a client that reads none of it ends the serving within `Options.last_writes`, twice at most.

**Streamable HTTP.** One endpoint, POST. A request's `Host` must be this
machine's, or one `Options.hosts` names (any host is served only where `.any`
is written), and its `Origin` this machine's where its hosts are, or listed: a
page another site serves cannot reach a local server. An `Access` lets a
request in before its body is read, once; what it returns, a `Pass`, names the
principal, and is asked what each message needs beyond that. `MCP-Protocol-Version`, `Mcp-Method` and `Mcp-Name` are held to the
body (`-32020`, a 400), `Mcp-Name` read through the Base64 sentinel. An answer
is JSON, or an event stream once the request has something to say before its
result; a `subscriptions/listen` stream, and a session's, is kept open by a
comment every `keep_alive`. A client that closes its stream cancels the request at once:
its handler runs beside a wait for the client to leave, and sees
`error.Canceled`. A stream ends by an explicit act, never by canceling its
task: a `subscriptions/listen` stream when its client cancels it or leaves, or
stdio's input ends; a session's stream when the session is deleted, or ended to
make room, or its input ends, and over HTTP when its client leaves, which may
open another; every stream when the server closes, answered `complete`. A
session's GET stream and DELETE are served for the session revisions, where a
disconnect is not a cancellation: `notifications/cancelled` is, which stops the
request it names, and its response ends with no answer. An HTTP response takes
nothing after a write that was canceled, so a request that shares its stream
with others (in a batch, or on HTTP+SSE) is stopped between two messages, never
in one (`context.Gate`). A session with a request being answered, or its stream
open, is not idle.

**HTTP+SSE (2024-11-05).** The transport 2025-03-26 deprecated, served for the
clients that speak only it: `parley.http.SseEndpoint`, mounted at a path of
its own beside the endpoint. A GET opens a session and its event stream, whose
first event, `endpoint`, names where to POST (`?sessionId=`); each POST is
answered 202, and what answers it goes out on the stream. 202 promises that
the message was taken and that what was refused of it is written on the stream;
where that stream is broken the POST is 404. A session is
stdio's `Connection` with events for lines and POSTs for input, so it is
served, canceled (`notifications/cancelled`) and bounded as stdio's is, and it
ends with its stream. The host, origin and access checks are the endpoint's.

**The client.** `Client.connect` asks `server/discover` at 2026-07-28 (or the
versions `Options.revisions` names): an answer, or an error that names the
versions the server speaks, means a modern server, whose requests then carry
the version, the client's identity and capabilities in `_meta`; anything
else, or no answer within `probe_timeout`, means a session server, which is
opened with `initialize`. A call that comes back asking for input is answered
by the application's handlers (`Options.handlers`: forms, a model's answer,
roots) and retried with the answers and the server's state exactly as it came;
a session server's own requests reach the same handlers, and an accepted
form's fields the user left empty get the form's defaults. Over HTTP every
request carries the headers its revision asks for, a tool's `x-mcp-header`
arguments mirrored from its last `tools/list` (a tool whose marks break the
rules is left out of the list), a session's GET stream is read for what belongs
to no request, and a session stream the server closes is reopened with
`Last-Event-ID` after the `retry` it set, within the time the request has. A
request of a session's that is canceled or out of time is told to the server
(`notifications/cancelled`), which the end of a response does not do there. A
session server that answers
`initialize` at 2025-03-26 or 2024-11-05 is spoken to at it: a batch it sends
is taken, its requests in one answered together as one array, and the client
sends no batch of its own; the client never speaks HTTP+SSE. A tool call a server runs as a task
is polled to its end, its input given as it asks, and returned as if answered
at once (`Options.tasks`).

**What a call may carry.** Each of the client's calls takes `CallOptions`: where a failure's details go, a time of
its own, `_meta` members of the caller's (a trace context), and what hears its progress. The members the protocol
gives a request are the client's to write; a caller's `_meta` that names one is refused and nothing is sent.
Progress is reported on the task that made the call, while it waits, so what hears it lives no longer than the
call: a transport that reads on a task of its own keeps the newest report for it. A report that does not pass the
one before it is left out. Log lines name no request on stdio, so they go to the client (`Options.notices`), asked
for at one level (`Options.log_level`: in each request's `_meta`, or `logging/setLevel` in a session).

**Lists.** `listTools` and its siblings walk every page and return one slice. A cursor is the server's text and
is never read; an empty one is a cursor. The walk ends whatever the server does: a cursor given twice, more pages
than `Limits.pages` or more bytes than `Limits.listing` is `EndlessList`. A cursor the server refuses means the
list changed: the walk starts again from the first page, its pages still counted. `list` stays one page as it came,
for a program that pages itself.

**Changes, at the client.** `Client.subscribe` returns once the server says what it will send, and `next` waits
for what changed since it was last asked: which lists, which watched resources. Changes that pile up are told
once. A server that sends a kind not asked for, or anything before its acknowledgment, is passed over. The end is
certain: the server's answer or its `notifications/cancelled`, the transport's stream ending, or `unsubscribe`,
after each of which `next` gives what was pending and then null; parley opens no stream again by itself, since
what changed between is not known. A `subscriptions/listen` has no time limit of parley's: it is as long as its
subscription. Over HTTP the reads are the `uplink.Client`'s, so an `activity` timeout set there ends a stream
quieter than that, and the subscription says it was `lost`.

**Which task calls the client.** What a transport calls of a client, and from where:

| Call | From | Until |
|---|---|---|
| `Client.heard` | stdio's reading task; over HTTP the task of the request whose answer is read (`Exchange.inbound`) | the request is over, or the channel's `deinit` |
| `Client.hear` | the task that reads an HTTP session's GET stream | that stream ends, or `http.Transport.close` |
| `Client.disconnected` | the same reading task, as its last act; `connect`'s, where the output had ended by then | |
| `stdio.Channel.deinit`, `http.Transport.close` | the owner, every call returned and every subscription ended | the reading task has ended |
| `Client.deinit` | the owner, after that | |

`hear`, `heard` and `disconnected` may run at once with each other and with any call: what they touch (the
subscriptions, the kept answers) is behind locks, and a program's `Notices` are called outside them. `deinit` takes
no lock: nothing may be left to call the client, which is why the transport is closed first.

**Answers a client may keep.** Nothing is kept unless `Options.cache` gives it room. Then a 2026-07-28 answer that
says how long it is fresh (`ttlMs`) is kept that long (`Cache.Limits.longest` at most), by its method and params,
for this client alone, so a private one is never shared. A notification of a change drops what it names, a
resource's update what lies under it too; an answer asked for before a drop is not kept after it; one that took
rounds of input is never kept. An answer is of what was asked: a call with `_meta` members of the caller's is
neither answered from what is kept nor kept, but for a trace context, which no answer depends on. New credentials
over HTTP may be another user's, so what the old ones were answered is let go. The least recently used goes first when the room is full.

**Around a request.** A server's steps see every request the core answers, in both eras, with its context and
where its notifications go; a client's see each call a program makes, once, whatever rounds and polls it takes,
the kept answers behind them. What opens a connection (`server/discover`, `initialize`, `ping`) passes none. A step
may answer without going on, change what it hands on, or look at what comes back. `subscriptions/listen` returns
to a server's steps when its stream ends.

**Methods and extensions of a program's own.** `Server.addMethod` serves a method parley does not have, typed as a
tool is; the protocol's own names cannot be taken. The handler gets its params without what is the protocol's
(`_meta`, a retry's answers and state), may ask for input as any handler may, and its result is written with
`resultType`, the method's caching hint and the server's identity. A `Filter` is asked about it as about a tool.
`Client.request` sends any method. What each side declares is an identifier and one JSON object of settings, read
back with `extension`.

**Template variables.** Matching a template finds what each expression stands for in the same pass, and a read
sees them with `Call.variable`. A `{name}` value is percent-decoded; a `{+name}` or `{#name}` one stays as written,
since its expansion does not say which escapes are its own. A decoded value may hold a `/` or `..`: it is a
client's text, to be checked before it names a file.

**Both sides in one process.** `Loopback` joins a client to a server the program holds, by two byte streams in
memory with stdio's own two ends on them. Messages are encoded, bounded, canceled and answered as over any stdio
stream: a shortcut around the encoding would be a transport nobody ships, tested in place of the one they do.

**Apps** (`io.modelcontextprotocol/ui`, revision 2026-01-26, stable). `parley.apps` has the data that crosses MCP:
the `ui://` resource with its `text/html;profile=mcp-app` type, what it asks for (`_meta.ui`), a tool's link to it and
who may call the tool, and the content security policy a host builds from it, the closed one where nothing is
asked for. The bridge between a host and its frame is `postMessage` in a browser, which parley does not run.

**Skills** (`io.modelcontextprotocol/skills`, revision beta, named so in `skills.revision`). `parley.skills.Shelf` serves
skills as resources with a manifest that names every file by its size and SHA-256, one page never splitting a
skill, and directories read where asked for. The client lists them, and reads a file only through its manifest:
one the manifest does not name, or whose bytes are not what it says, is refused. A skill made as it is read
("dynamic") is a client's to read, held to its frontmatter alone; a shelf, whose files are fixed, serves none. The wire identifiers are the
specifications' own and carry no version, so the revision built is a constant beside them.

The specification is a beta. `parley.skills` follows it and may change where it does, so nothing else of parley
is built on it, and its types are its own.

A skill's URI and a file's name one place: no empty segment, `.` or `..`, and no slash, backslash or control
character once decoded. A server's entry that says otherwise is no skill, so a host that writes files where their
URIs say stays in the skill's directory. When a file is not what its entry says, the entries kept are let go with
it: the server may have changed both.

**Where this differs from the SDKs of TypeScript, Python and Rust.**

- A call has one time limit, `CallOptions.timeout`. TypeScript's can start again with each progress report
  (`resetTimeoutOnProgress`), under a second limit. Here a caller gives a long call the time it may take, and
  cancels its task to end it sooner: one limit, which no server can move.
- A change is heard by waiting (`Subscription.next`), not in a callback on the reading task: the program fetches
  the list again on a task of its own, where it may call the server.
- Log lines and notifications of a program's own are heard in callbacks (`Notices`), as in all three: there is
  nothing to fetch, and no line waits in a queue.
- The walk of every page has limits of the client's; a server that names page after page does not hold it.
- `Loopback` writes and reads every message as stdio does, where an in-memory transport may hand over its objects.
- An HTTP session's GET stream that ends is not opened again: what was sent between is not known, so the
  subscriptions say `lost`, and the program connects anew and fetches again.
- A task reports its state and its result, and no progress or log lines: the tasks extension has none for a task.

**Authorization.** `parley.oauth.Authorizer` is a client's side, given to
the HTTP transport as its `authorization`. The first request goes without a
token; a 401 (or a 403 asking for more scope) starts what MCP lays out: the
resource's metadata from the challenge's `resource_metadata` or its
well-known locations (its `resource` held to the server's URL), its
authorization server's metadata, the client as that server knows it
(registered beforehand, a client ID metadata document's URL where the server
takes one, else registered now as a native or web application, and again once
the server refuses that client or its secret expires), the scope
(what the challenge names, else what the resource lists, what was granted
before kept, `offline_access` where the server lists it), then tokens: kept
ones, a refresh, or a sign-in with PKCE naming the resource, the application
opening the URL. Without a user at the keyboard: the client's own
credentials; MCP's enterprise-managed authorization, the user's token at the
enterprise's identity provider exchanged there for an ID-JAG that the
authorization server redeems; or a workload's identity token from its
platform as the grant. The request is sent again, once, and once more where the
tokens were kept from an earlier run and the server takes them no more: they are
what the refresh starts from. Tokens are refreshed as the client they were
given to, and no other: kept ones whose client was registered in an earlier run
as that client, public, since its secret is not kept; where the server refuses
that, the client registers and the user signs in. Kept ones bound to a DPoP key
are passed over by an authorizer without one. Programs may share a store:
where the server refuses a refresh token the store is read again, and the set
another program saved there since is used, and refreshed in its turn, before
anyone is asked to sign in. A refresh token sent is spent
and its answer holds the next one, so from the request until the new tokens are
in use and saved a cancel waits, `Options.exchange` and the store's own time at
most (the server's own where `exchange` is null); new tokens the store fails to
save stay in use, with the store's error in `Authorizer.failure`, and are saved
by the next request, or while that fails by one request in 30 seconds, so a
store that keeps failing holds up no others; what another program saved in
their place stays. What a grant needs is in the grant (`Authorizer.Grant`), so
none is without it. A server that changes is a
new start: nothing the old one issued goes to it. `parley.oauth.Guard` is a
server's side, an endpoint's `access`: every request held to a bearer token
for this resource (a JWT checked against the authorization server's keys, or
introspection), checked once and before the body is read, with the scopes its
message needs, a 401 or 403 naming where the
resource's metadata is, which `ResourceMetadata` serves. The OAuth itself is
clearance's.
