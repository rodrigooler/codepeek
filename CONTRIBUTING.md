# Contributing

Issues and pull requests are welcome.

## Build and test

```sh
./build.sh   # Blood 0.0.26, pinned in workspace.blood: blood toolchain install 0.0.26
./test.sh                         # end-to-end, in temp dirs; must end with "failures: 0"
```

## Changes

- One thing per pull request, with [Conventional Commits](https://www.conventionalcommits.org) titles in English.
- A behavior change comes with a check in `test.sh` that fails without it.
- Output is read by agents and counts against their context: keep it short.
- Speed and memory matter: for a change on a hot path, include `/usr/bin/time` numbers before and after.
- Never add real secrets, private repository names or private code to fixtures, issues or examples.

## Where things are

`app/` is the CLI, `pkg/tree_sitter/` the vendored parser runtime, `grammars/` the parse tables.
A wrong or missing result is most useful as a small source file plus the command and the expected lines.
