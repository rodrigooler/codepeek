# codepeek

Code lookups for coding agents, in few bytes: definitions, source, outlines, callers, text search and
diff impact,
HTTP routes and search by meaning.

Install and set up in Claude Code, Codex or Antigravity: [docs/agents.md](docs/agents.md). Contributing:
[CONTRIBUTING.md](CONTRIBUTING.md).

```sh
./build.sh      # needs Blood 0.0.26 (blood toolchain install 0.0.26); writes bin/codepeek
./test.sh       # end-to-end, in temp dirs
codepeek overview [PATH]                  # one page to read before changing code (6 KB at most)
codepeek def NAME [PATH]                  # path:line-end kind name
codepeek show NAME [PATH]                 # source of each definition (300 lines in all); NAME may be "POST /x"
codepeek outline FILE                     # line-end kind name, nested
codepeek callers NAME [PATH] [--depth N]  # path:line enclosing_function
codepeek callees NAME [PATH]              # what NAME (or "METHOD /path") calls: line callee path:line
codepeek search PATTERN [PATH]            # git grep -E, each match with its enclosing symbol (60 matches)
codepeek impact [BASE] [--depth N]        # symbols changed since BASE (default HEAD) and their callers
codepeek routes [PATTERN]                 # METHOD /path  file:line  handler (600 rows)
codepeek ask "TEXT" [PATH]                # 10 definitions closest in meaning, Portuguese or English
codepeek task "DESCRIPTION" [PATH]        # 10 files a change is likely to edit, with symbols (3 KB at most)
```

Run it from any directory inside a git repo. It reads tracked and untracked files (ignored ones
excluded), so uncommitted edits count. Paths are relative to the current directory. There is nothing
to refresh by hand: the name index updates itself (see Cache).

The binary loads `grammars/*.bstb` from this checkout (path baked in at build): rebuild after moving it.

`PATH` is a substring of the file path in every command. `callers`, `search` and `impact` sum test
files up in one `tests (N): file (n)` line (listed in full when there is nothing else); `--no-tests`
drops them. `--` ends the flags, for a PATTERN starting with `-`.

An empty answer says why on stderr. Exit: 0 results, 1 nothing found, 2 bad usage or git/file error,
3 `ask` server unreachable. Parse errors are one line, only for files that can change the answer.

`callees` places each call like `callers` does: several targets through an interface are listed as
`implementations`, a member call matched on its name alone is `(by name)`, anything else is `not in repo`. A route
handler written inline stays `<inline>` in `routes`; `show` and `callees` take the route instead.

## Languages and limits

- **C** (`.c`, `.h`): a file that does not parse (about half of the Linux kernel) is token-scanned: a definition is
  `name(..) {` outside every brace, so `SYSCALL_DEFINEn` functions are listed under the macro's name, and a brace
  unbalanced across `#ifdef` shifts the rest of that file. Prototypes are not definitions. `def`, `show` and
  one-hop `callers` read only the C files holding the name.
- `.c`, `.h`, `.ts`, `.tsx`, `.js`, `.jsx`, `.mjs`, `.cjs`, `.rs`, `.res`, `.resi`, `.go`, `.java` (tree-sitter), `.blood` (token
  scanner), `.py`, `.sh`, `.bash`, `.zsh`, `.sql`, `*.mk`, `Makefile` (line extractors). `search` covers every text file git
  sees, except env files that are not examples. Calls never cross languages (JS, TS and TSX are one).
- **Go**: a bare call with several definitions goes to the one in the same directory. **Java**: `new X()` is a call of `X`.
- **Python**: blocks by indentation; `def` and `class` only (no module variables). Imports are not followed.
- **Shell**: `name() {` and `function name`; the first word of each command is a call. Functions written inside a quoted
  script are not seen. Scripts without an extension are not read.
- **SQL**: `CREATE TABLE|VIEW|FUNCTION|PROCEDURE|TRIGGER|INDEX|TYPE|SEQUENCE`; a use is a name before `(` or after
  FROM, JOIN, INTO, UPDATE, REFERENCES, ON, TABLE (CTE names included). Names compare as written. `callers` treats
  redefinitions of one name across migrations as one; `def` lists all.
- **Make**: targets are definitions; prerequisites and `$(MAKE) x` are calls. `%` and `$(..)` targets are skipped.
- **Text and config** (`.md`, `.json`, `.yaml`, `.toml`, `.ini`, env examples, `Dockerfile`): `outline` shows headings, top keys,
  tables or stages; `show` prints one by name or key path (`services.db`) when no code definition has the name; `search`
  names the enclosing heading or key path. Other `*.env` files and `.pgpass` are never read out.
- **Accuracy** on files from `~/www`, parse errors 0: Go 375 files, definitions 99.2% recall / 98.1% precision and calls
  99.2/98.9 against `go/parser` (the gap is generated files with `//line`, generic calls); Java 500, definitions 99.96/100,
  calls 100/89.7 against javac (the extra ones are `new X()`); Python 600, definitions 100/100, calls 100/98.9 against `ast`;
  SQL 600, shell 500, Make 82 against a regex (1927/1927, 501/516 with the rest inside quoted scripts, 604/604).
- **JavaScript** is read with the TSX grammar. `require()` is not followed, so with several definitions of
  a name a CommonJS call is listed as ambiguous. Flow annotations do not parse (token-scan fallback).
  A JS file has no symbols and no routes (`search` still shows its lines) when its name holds `.min.` or
  `.bundle.`, its lines average over 200 bytes, or its first 300 bytes say `@generated`.
- **References.** A function passed as a value (`{ run: save }`, `map(save)`, `get(handler)`) is listed by
  `callers` with `ref` after it. A parameter or local of the same name hides it; in `.blood` the test is
  only the surrounding punctuation. With several definitions, a reference that cannot be placed is dropped.
- **No type checker.** A bare call goes to the definition its file holds or imports (relative paths, `@/` and `~/`
  as the nearest `src/`, workspace packages through `exports`, re-exports, aliases). In TS and JS a member call goes by
  its receiver: import, `new X()`, parameter, variable and field annotations, `this`, object variable name; library and
  builtin receivers are dropped; an interface method reaches every implementation. What stays open is listed under
  `ambiguous`, and an answer with nothing but that says `unsure` on stderr. A name's only definition can still collect
  unrelated member calls. In the other languages `x.save()` with several `save` is ambiguous. `PATH` may be `file:line`.
  `tsconfig` `paths` beyond `@/` and `~/` are not read. `.blood` namespaces are not resolved.
- Rust and ReScript: `use`, `open` and module aliases are not resolved. A qualified call (`Db.query`,
  `Store::open`) goes to the definition whose file or type has that name, else it is listed as ambiguous,
  so `Option.getOr` does not count for a local `getOr`. `.resi` and its `.res` are one definition.
- Rust: functions written inside a `macro_rules!` or item-macro body are not definitions. Calls in macro
  arguments (`assert_eq!`, `vec!`) are read from tokens; a bare name passed there is not a `ref`.
- A call inside an anonymous callback is attributed to the nearest named function or top-level `const`.
- `impact` reports new-side lines only: deleted symbols and files are not listed, `*.gen.*` is skipped.
- The token-scanner fallback for unparsed Rust and ReScript closes nested comments early.
- Some valid TS does not parse (upstream grammar gaps seen: a tagged template with type arguments,
  ``sql<T>`...` ``; `typeof import("x")` as a type argument; a decorator on a local class). The file is
  named on stderr and searched by the token scanner instead: approximate, the enclosing name is just
  the nearest top-level declaration, and method declarations can show up as calls.
- Blood: enum variant declarations with a payload can show up as calls.

## Secrets

Output goes into a model's context, so `search`, `show` and `outline` print `[redacted]` for: values of
keys named like password, secret, token, `*_key`, credential, dsn or connection string; passwords inside
URLs; private key blocks; known token prefixes (`sk-`, `ghp_`, `AKIA`, `eyJ`, ...). In code only string
literals are hidden; in config, shell and text files bare values too. It errs toward hiding.
Not caught: a secret under an unrelated name with no known prefix (an `INSERT` value list, a positional
argument), a plain `key:`, and a value on a different line from its name other than YAML `|` blocks and
`name:`/`value:` pairs. A search pattern that matches a hidden value still lists the line.

## Overview

Parts (packages from `package.json`, `Cargo.toml` and `package.blood`, else folders) with files, languages,
routes and test files; which part imports which; entry points (`package.json` scripts and `bin`, files
with a `main` function or a top-level `listen`, `serve` or `createRoot`); live tables per migrations
directory; the most called names; where tests are. Under PATH, a folder, the parts are one level finer.

- Imports are TS/JS imports between files. For Rust and Blood the edge is a manifest dependency, marked `*`.
  C `#include`, Rust `use`, Go and Python imports are not read.
- "Most called" matches names only: test calls, calls of an imported library name, a list of std and
  collection method names, and names with over 3 definitions or defining files are left out.
- Imports and call counts per blob are kept in `idx/<repo>/overview`; definitions come from the name index,
  so the first run in a repository builds it (kernel, 71k files, M-series: about 84 s, then 2.6 s, 640 MB).

## Routes

Read from tokens, on each run across the whole repo. Test files are left out.

- **Hono, Elysia, Express** (files that import them): `app.get("/x", h)`, `basePath`, `new Elysia({ prefix })`,
  `.group`, mounts by `.route` / `.use`, and `register*(router)` helpers. Express route tables
  (`{ method, path, handlers }`) are listed as written.
- **axum**: `.route`, `.nest`, `.merge`; `on(...)`, `any(...)` and service values show as `ANY`.
- **NestJS**: `@Controller` plus method decorators. `setGlobalPrefix` is not applied.
- **Next.js**: app router `route.ts` only (no `pages/api`, no `export { h as GET }`).
- Not handled: TanStack Start server routes, paths that are not string literals (constants, templates with
  `${}`), prefixes set through a variable or a function parameter other than the above, and `.guard`
  callbacks. An unresolved mount leaves the path without its prefix, silently.
- `<inline>` is a handler written in place; open the printed line.

## Ask

One vector per definition (name, leading comment, first 12 lines, cut at 1600 bytes) from the
llama-server you run yourself (tested with EmbeddingGemma-300M) on a unix socket,
`~/.local/share/codepeek/embed.sock` (`CODEPEEK_EMBED_SOCK` overrides). A unix socket cannot leave the
machine. The first `ask` indexes, one request at a time, with progress on stderr; a stopped run resumes.
Vectors are cached per git blob, model and build, so worktrees share them and a rebuild of codepeek
re-indexes. Exit 3 when the server is down. Tests, `*.gen.*` and `.d.ts` are not indexed. Ranking is
meaning only: for a known identifier, `def` or `search` is better.

## Task

`codepeek task "DESCRIPTION"` takes a change in plain words, such as a commit subject or a ticket, and
prints up to 10 files to open, each with the signals that put it there, up to three symbols, their
direct callers (first five files) and test files of the same name. It sums, per file: words shared with
the path, with definition names and with the text; past commits (of the last 1000) whose message shares
words; how recently it changed; and, when the embedding server is up, closeness in meaning. It reads
only vectors `ask` already made, so run `ask` once first. Without the server it still answers.

Measured on 220 `feat`/`fix` commits of two private TypeScript repos (about 1,500 and 400 source
files), each run at the parent commit with the commit message as the query; weights were chosen on one
half, the other half (96 commits) is reported. Share of the files a commit modified found in the top
10: 62% for `task`, 41% for ranking files by the same embeddings alone, 37% for `ask` (its 10
definitions), 30% for counting grep matches. At least one of them was in the top 5 for 83%, 59%,
59% and 45%. Commit messages are written after the change, so real task descriptions will do worse,
and Portuguese task text against English code relies on the meaning signal.

## Cache

`~/.cache/codepeek/<build>/<lang>/`, one entry per git blob id, shared by every checkout and
worktree. `<build>` hashes the extractor sources and grammars, so a rebuild with changes starts fresh.
Nothing prunes old entries; deleting the directory is always safe. Files rewritten by git filters
(CRLF, LFS) are re-parsed on every run.

`<build>/idx/<repo>/*.seg` is an inverted index from name to blob, one per repository, shared by its
worktrees. `def`, `show`, `callers`, `callees`, `impact` and `routes` load only the files it names
(plus what their imports lead to); dirty and untracked files are always read from disk. A run indexes
the committed blobs no segment lists, so the first one in a repository parses everything (65 s and
1.5 GB on the Linux kernel). Segments are written atomically and checksummed: a damaged or missing
one is reported and rebuilt. `outline`, `search` and `ask` do not use it. Text and config files are read on each run.

## Sources

- `pkg/tree_sitter`: from Blood v0.0.26, tests removed, `scanner.blood` patched (TS/TSX enabled,
  `&` inside JSX text, no HTML-comment scanning). `parser.blood` builds the absent external scanner with
  `ext_scanner_none()`, and `table.blood` accepts an empty-token lex start state.
- `pkg/tree_sitter/scanner.blood` also ports the external scanners of tree-sitter-rust (`77a3747`) and
  tree-sitter-rescript (`d23cd68`).
- `grammars/go.bstb` (tree-sitter-go `2346a3a`) and `grammars/java.bstb` (tree-sitter-java `e10607b`): no external scanner.
- `grammars/*.bstb`: converted from the generated `parser.c` of tree-sitter-typescript, tree-sitter-rust,
  tree-sitter-rescript and tree-sitter-c (`d15369a`, no external scanner). Never run a grammar's build scripts. To
  regenerate, in a scratch directory with `dump.c`, `patch.h`, `stubs.c`, the grammar's `parser.c` and
  its `tree_sitter/` headers, append `#include "../patch.h"` to `tree_sitter/parser.h`, then
  `cc -w -DLANG=typescript -DLANG_NAME='"typescript"' dump.c stubs.c -o dump && ./dump > typescript.bstb`
  (for `tsx`, `rust`, `rescript`, `go` or `java`, replace `typescript` in the command and in `stubs.c`).

## Tables and migrations

`codepeek table NAME [PATH]` shows a table's current columns, indexes and constraints, the migrations that
changed it and the code that uses it. `codepeek migrations [PATH]` lists each file with its tables, `!`
risks and `?` statements it could not read. Files are read as text: no SQL runs and no database is
contacted. Order follows `atlas.sum` when present, otherwise the file number.

## License

[MIT](LICENSE). Vendored code and grammars: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
