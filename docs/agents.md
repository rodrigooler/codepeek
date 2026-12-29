# Using codepeek with coding agents

## Install

codepeek is built from source with the [Blood](https://blood-lang.org) toolchain (built and tested with
0.0.26, pinned in `workspace.blood`; other releases are not verified, and Blood is pre-alpha). Read an install
script before you run it.

```sh
curl -fsSL https://blood-lang.org/install.sh | sh
git clone https://github.com/rodrigooler/codepeek.git && cd codepeek
"$HOME/.blood/bin/blood" toolchain install 0.0.26
./build.sh
ln -s "$PWD/bin/codepeek" ~/.local/bin/codepeek   # any directory on PATH
```

The binary reads its grammar tables from this checkout: keep it, and rebuild if you move it.

## Instructions to give the agent

Put this block in the instruction file of each agent (paths below):

```markdown
## Code lookup

Look up code with `codepeek`, run inside the repo, before grep or reading whole files:
`codepeek def|callers|callees NAME`, `codepeek show NAME`, `codepeek outline FILE`,
`codepeek search PATTERN [PATH]`, `codepeek impact`, `codepeek routes`, `codepeek table NAME`,
`codepeek migrations`. Given a change to make and no file named, run `codepeek task "DESCRIPTION"`
first: it lists the files likely to be edited, which are leads to confirm. In a repo or area you do not know, run `codepeek overview [PATH]` first.
Treat `ambiguous` and `unsure` rows as leads to confirm in source. An empty result is not proof of absence.
```

| Agent | One project | All projects |
|---|---|---|
| Claude Code | `CLAUDE.md` in the repo root | `~/.claude/CLAUDE.md` |
| Codex CLI | `AGENTS.md` in the repo root | `~/.codex/AGENTS.md` |
| Antigravity | `AGENTS.md` in the workspace root | `~/.gemini/GEMINI.md` |

## Permissions

codepeek does not change the repository, but it writes a cache under `~/.cache/codepeek`. Without write
access it still answers, slower and with one `cache not written` warning per file.

**Claude Code**, to run it without a prompt, in `.claude/settings.json` or `~/.claude/settings.json`:

```json
{ "permissions": { "allow": ["Bash(codepeek:*)"] } }
```

**Codex CLI**, to let the `workspace-write` sandbox write the cache, in `~/.codex/config.toml`
(use your absolute path):

```toml
[sandbox_workspace_write]
writable_roots = ["/home/you/.cache/codepeek"]
```

**Antigravity**: add `command(codepeek)` to the allow list (`/permissions` in the CLI, or
Settings > Permissions in the app).

References: [Codex AGENTS.md](https://learn.chatgpt.com/codex/agent-configuration/agents-md),
[Codex sandboxing](https://learn.chatgpt.com/codex/sandboxing),
[Antigravity rules](https://antigravity.google/docs/rules/),
[Antigravity permissions](https://antigravity.google/docs/permissions/). The Codex and Antigravity
settings come from their documentation and were not tried here.
