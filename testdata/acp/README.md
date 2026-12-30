# Test data of the Agent Client Protocol

From https://github.com/agentclientprotocol/agent-client-protocol, commit
507bb6e52d209f2e923ac27493478d4661b2fb1b. Copyright 2025 Zed Industries, Inc.
and contributors, under the Apache License, Version 2.0 (`LICENSE` here, a
copy of the project's). The project has no NOTICE file.

- `v1/schema.json`: `schema/v1/schema.json`, unchanged.
- `v1/examples.jsonl`: every `json` block of the pages in `docs/protocol/v1`,
  changed in form alone: one to a line, without its white space, under
  `block`. Beside it stand the page it is on, the line it begins at, its name
  (the page's, and which of its blocks it is), and what it is an example of:
  the `params` or the `result` of the method `of`, a response's `error`, a
  `fragment` of the kind `of`, or an `extension`, a method the protocol does
  not define.

None of it is in the package a project fetches (`build.zig.zon`'s paths).
