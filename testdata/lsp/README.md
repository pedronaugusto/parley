# The Language Server Protocol's model

From https://github.com/microsoft/vscode-languageserver-node, commit
8c3cad4a1460f9d874e698b595f8875dc3ebd80c. Copyright Microsoft Corporation,
under the MIT License (`LICENSE` here, a copy of the project's).

- `metaModel.json`: `protocol/metaModel.json`, unchanged: every type and
  message of version 3.18 of the protocol. `src/lsp/types.zig` is written from
  it (`bay lsp-types`), and `bay check-lsp-types` holds the two together.

None of it is in the package a project fetches (`build.zig.zon`'s paths).
