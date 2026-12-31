# .opencode/ — Triforge-shipped OpenCode project config

`opencode.json` declares the **OpenRouter provider expectation** (the shipped
default model is `openrouter/z-ai/glm-5.4`, preloaded in models.dev — the
`provider.models` entry is an expectation marker, not a requirement) and a
**minimal bash denylist** (`rm -rf`, `git push`, `sudo`) as defense-in-depth for
interactive/direct `opencode` use in this project. Connect the provider once
with `opencode auth login` (or export `OPENROUTER_API_KEY`) before OpenCode
build/review lanes can make live calls.

## Deny rules hold; the adapter still stays off `--auto`

OpenCode enforces an explicit `deny` under `opencode run`, with and without
`--auto` (OC-06 and OC-06b, live on 1.19.6, 2026-12-31). **The last matching
rule wins**, so keep `"*": "allow"` first and the denies after it; a `"*"` at the
end cancels every deny above it. Up to 4.4.0 this file said the denies were
ignored: the probe had its two rules in that wrong order.

The rules are patterns on the command text, so another spelling of the same
command can pass them. They stay a second line behind these:

- **Triforge never passes `--auto`.** `invoke_opencode` composes
  `opencode run --format json -m <model> [--agent <name>] "<prompt>"` and
  nothing more — see `scripts/invoke-external.sh`.
- **`OPENCODE_PERMISSION` is injected on every dispatch** as defense-in-depth:
  a JSON value in the same shape as this file's `permission` block, carrying
  the same deny rules (`rm -rf`, `git push`, `sudo`), so the rules ride with
  the process even when a project has customized or removed `opencode.json`.
- **A reviewer is read-only twice.** `opencode-agents/reviewer.md` denies `edit`,
  `bash` and `webfetch`, and `invoke_opencode` passes the same three denies in
  `OPENCODE_PERMISSION` for every review. The second one is needed: given an agent
  it can't start, OpenCode runs its default agent instead, with full rights. The
  denies in `opencode.json` catch the listed spellings only; do not rely on them
  alone.
- **Builder confinement is the lease worktree + the per-adapter environment
  allowlist (R35)**, not `opencode.json` denies. The builder pool runs each
  build with `cwd` set to an isolated git worktree under `_adapter_env opencode`
  (which allowlists only `OPENROUTER_API_KEY`), so a build cannot escape its
  worktree or read another provider's credentials regardless of these rules.

## Skills and commands

OpenCode discovers skills from `.agents/skills/` (Triforge's provisioned copy),
`.opencode/skill(s)/`, and `.claude/skills/`; `/<name>` in a prompt triggers the
native `skill` tool (probe OC-07). Commands live in `.opencode/command/*.md`
(the plural `commands/` also loads) and run headless with
`opencode run --command <name>`. Triforge's lead workflows (the `at-*` skills)
run only on the lead, so none is ported here.

To customize: edit `opencode.json` (models, providers, permissions) — it is
copied to `.opencode/opencode.json` at session start only if absent, so your
edits are preserved. Agent definitions live in `.opencode/agents/` (bootstrapped
from the plugin's `opencode-agents/`). Forward risk: OpenCode V2 (plural config
keys, ordered `permissions`) will change this file's shape when it ships — an
open watch.
