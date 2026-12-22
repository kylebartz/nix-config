# Ghidra for agents (`bt ghidra`)

ReVa is Ghidra's MCP server. `bt ghidra` runs it headless on caprica, on demand, and calls its
tools from the shell. There is no MCP connection for it in your harness: use `bt ghidra call`.
It works the same against Kyle's Ghidra GUI when that has ReVa serving (same port, 8080).

## Running it

- `bt ghidra start <project.gpr|folder> <program> [--analyze]`: opens one program of a
  project and serves ReVa on `127.0.0.1:8080`, in a few seconds. `<program>` is its path in
  the project, e.g. `/CodeVein-Win64-Shipping.exe` (`list-project-files` shows them); a wrong
  one prints Ghidra's error. `--analyze` runs auto-analysis first: on a game binary that can
  take a long time (`--timeout`, default 600 s).
- `bt ghidra stop`: saves the program and stops. Always stop when done: it holds about
  0.5-1 GB for a small program, more for a game binary, and nothing while stopped.
- `bt ghidra status [--json]`: running? which project and program, memory used.
- `bt ghidra log [-n N] [-f]`: Ghidra's output (errors, analysis progress).

Projects live in the mod project's gitignored `local/` (e.g. `local/ghidra/CodeVein.gpr`).
To make one, import with Ghidra while no server holds the project:
`ghidra-analyzeHeadless <folder> <name> -import <file>` (creates the project and analyzes the
file). With a server running, `import-file` (below) adds files to its project instead.

One Ghidra per project at a time. `start` fails while Kyle's GUI has the project open, or while
something else (the GUI) already serves port 8080: then use that one with `bt ghidra call`, and
don't start or stop anything. Don't touch a server another session started for its work
(`status` shows what it serves); ask Kyle.

Changes (renames, types, comments) are saved to the program you started with. Other programs of
the project can be read through `programPath`, but edit only the one being served: for another,
stop and start with it.

## Calling tools

`bt ghidra call <tool> '<json arguments>'` prints the tool's result (JSON text) and exits 1 if
the tool reports an error. `bt ghidra tools` lists all ~85 tools; `bt ghidra tools -v` adds
descriptions and argument schemas: check it before using a tool not listed here. Every tool
takes `programPath`. Results are paginated or truncated by default (`maxCount`, `limit`): ask
for small pieces and page.

Finding your way:

| Tool                                     | Arguments (besides `programPath`)                                                  | Use                                  |
| ---------------------------------------- | ---------------------------------------------------------------------------------- | ------------------------------------ |
| `get-function-count`, `get-functions`    | `filterDefaultNames`, `startIndex`, `maxCount`                                     | list functions                       |
| `get-strings`                            | `regexPattern` or `searchString`, `includeReferencingFunctions`, `maxCount`        | strings, and who uses them           |
| `list-imports`, `find-import-references` | `libraryFilter`; `importName`                                                      | external APIs and their callers      |
| `get-symbols`                            | `filterDefaultNames`, `maxCount`                                                   | named symbols                        |
| `find-cross-references`                  | `location`, `direction` (`to`/`from`), `includeContext`, `limit`                   | xrefs to/from an address or symbol   |
| `get-call-tree`                          | `functionAddress`, `direction` (`callers`/`callees`), `maxDepth`                   | who calls what                       |
| `get-decompilation`                      | `functionNameOrAddress`, `offset`, `limit`, `includeCallers`, `includeDisassembly` | read C, 50 lines at a time           |
| `search-decompilation`                   | `pattern` (regex), `maxResults`                                                    | grep across decompiled code          |
| `read-memory`                            | `addressOrSymbol`, `length`, `format` (`hex`)                                      | raw bytes, e.g. to build a signature |

Writing down what you learn:

| Tool                                   | Arguments (besides `programPath`)                                 | Use                           |
| -------------------------------------- | ----------------------------------------------------------------- | ----------------------------- |
| `set-function-prototype`               | `location`, `signature` (C, includes the name)                    | rename a function and type it |
| `rename-variables`                     | `functionNameOrAddress`, `variableMappings` (`{"old":"new"}`)     | name locals and parameters    |
| `change-variable-datatypes`            | `functionNameOrAddress`, `datatypeMappings` (`{"var":"type"}`)    | type locals and parameters    |
| `parse-c-structure`, `apply-structure` | `cDefinition`; `structureName`, `addressOrSymbol`                 | define and apply structs      |
| `create-label`                         | `addressOrSymbol`, `labelName`                                    | name data or code addresses   |
| `set-comment`                          | `addressOrSymbol`, `comment`, `commentType` (`pre`/`eol`/`plate`) | notes in the listing          |

Project and analysis:

| Tool                                 | Arguments                                                              | Use                            |
| ------------------------------------ | ---------------------------------------------------------------------- | ------------------------------ |
| `list-project-files`                 | `folderPath` (`/`), `recursive`                                        | programs in the project        |
| `import-file`                        | `path` (absolute), `analyzeAfterImport`, `enableVersionControl: false` | add a file to the project      |
| `analyze-program`, `analysis-status` | `programPath`, `waitSeconds`; `jobId`                                  | (re)run auto-analysis as a job |

Examples:

```sh
bt ghidra call get-decompilation '{"programPath":"/Game.exe","functionNameOrAddress":"0x140123450","limit":40}'
bt ghidra call find-cross-references '{"programPath":"/Game.exe","location":"0x142a0b3c0","direction":"to","limit":20}'
bt ghidra call set-function-prototype '{"programPath":"/Game.exe","location":"0x140123450","signature":"void ProcessEvent(UObject *self, UFunction *fn, void *params)"}'
bt ghidra call rename-variables '{"programPath":"/Game.exe","functionNameOrAddress":"ProcessEvent","variableMappings":{"param_1":"self"}}'
```

Put long JSON in a file and pass `"$(cat args.json)"` instead of fighting shell quotes.

## Findings

The Ghidra database is a working copy: what you learn goes into the mod project's `research/`
as text (addresses, signatures, structs, reasoning), which is the source of truth and lets the
database be rebuilt. Name things in Ghidra as you go, then record them in `research/`.
