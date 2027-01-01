[← Agent Triforge](../README.md#documentation)

# Compatibility

Floors and most tested versions come from the newest capability probe record, the 2026-11 cycle, kept in the maintainer's own records. Reviews over ACP were run live for 4.5.0 (the section below). OpenCode and Cursor were last run live by their own commands on Linux for 4.4.1. 4.4.0 moved the pins without a new full record: the Claude, agy and Codex lanes were run live on them (a builder lease, a read persona on Claude and on Codex, a Codex reviewer, an agy analyst), and the rest is covered by the static self-tests. "The current record" always means the newest `ops/research/*-probe-record.md`. A CLI the probe host could not exercise says so in its row and why. The core trio is required, and the optional tier is enrolled through `at-setup`. This baseline supersedes the September 2026 one, as that one superseded July's (D-034).

| CLI | Tier | Floor (KTD-13) | Tested | READY probe |
|---|---|---|---|---|
| Claude Code (`claude`) | core | ≥ 2.1.277 (a claude worker: ≥ 2.1.325; a persona: a build with `--safe-mode`) | 2.1.358 | `claude --version` |
| Antigravity (`agy`) | core | ≥ 1.1.27 | 1.6.5 on Gemini Neon (High), with the agent text injected into the prompt; the Triforge agent pack last ran on 1.5.14 (a native `codebase-analyst` call answered and `architecture-reviewer` ran no shell command), and the expiry shapes were read on 1.5.0 | `agy --model "Gemini Neon (High)" -p "Respond with only: READY"` (an account without Neon: `"Gemini Helium (High)"`) |
| Codex (`codex`) | core | ≥ 0.177.0 | 0.180.0 on `gpt-6.3-astra`: a reviewer agent and a read persona ran live; the full rows last ran on 0.171.0 with the previous pin. `--disable plugins` also run on 0.153.0 | `codex exec "Respond with only: READY"` |
| OpenCode (`opencode`) | optional | ≥ 1.18.20, V1 line (V2 refused) | 1.19.6 (Linux, 2026-12-31) | `opencode run --format json -m openrouter/z-ai/glm-5.4 "…"` |
| Kimi Code (`kimi`) | optional | ≥ 0.33.0 | Not tested: 2.5.1 is on the probe host, whose plan refuses Kimi Code | `kimi -p "…"` |
| Cursor (`cursor-agent`; `agent` fallback) | optional | date-versioned | 2026.12.29 (Linux) | `cursor-agent -p --trust --model grok-4.7-xhigh "…"` |
| Devin CLI (`devin`) | optional | ≥ 3000.10.31 | 3000.11.234; the pin also answered on 3000.18.13 outside the lane | `devin --model swe-2-flash-medium --respect-workspace-trust false -p "…"` |
| Grok Build (`grok`) | optional | ≥ 1.0.34 (a builder on Linux ≥ 1.0.83) | 1.0.122 on Linux for the rows that need no sign-in (GRK-01 to GRK-04, GRK-12); not signed in there, so the headless rows last ran on 1.0.70 | `grok --model grok-4.7 -p "…"` |

Why these floors:

- Claude Code 2.1.277 is the first build that reads a root `AGENTS.md`, Triforge's only instruction file (D-037). A `CLAUDE.md` beside it hides it, under the default `instructionFiles` mode, `claude-md-or-agents-md`; a user-tier setting changes this. It includes the 2.1.267 fix that honors `effort:` frontmatter on pinned-default models.
- A claude worker needs 2.1.325, the build carrying the sandbox and permission fixes the lane leans on: from 2.1.323 Write and Edit no longer write into a path a `Read` deny rule covers (the lane denies credential paths with `Read` rules) and `-p` no longer runs Bash unsandboxed when a `--settings` file fails validation, 2.1.325 adds worktree sandbox fixes, the shell's startup files stay inside the sandbox from 2.1.309, a worktree entered by `--resume` is sandboxed from 2.1.314, and from 2.1.285 the repository settings that loosen the sandbox are ignored. It refuses to start on an older one unless `TRIFORGE_CLAUDE_SANDBOX=off` is set, and session start prints a `worker-floor` line on such a build.
- Every persona runs with Claude Code's `--safe-mode`, so `dispatch_persona` refuses a `claude` without the flag (rc 69) and prints the fix, `claude update`. The persona lane was tested on 2.1.289 and 2.1.291, and an exec persona, which runs Bash, also needs the 2.1.325 sandbox floor.
- agy 1.1.27 adds `denied_actions` to the JSON envelope that `invoke_antigravity` reads as its completion signal.
- Every Codex worker passes `--disable plugins`. The flag needs no higher floor: `codex exec --help` on 0.153.0 lists `--disable <FEATURE>`, and a run there stopped an enabled plugin's hook, while `-c plugins._default.enabled=false` did not (D-061, CDX-24).
- Codex 0.177.0 is the floor because it is the minimal client of `gpt-6.3-astra`, the shipped pin. A role pinned to an older model runs on an older Codex: `gpt-6.2-sol` from 0.166.0.
- From Codex 0.169.0, `codex exec` keeps project config, project hooks and project MCP servers off in an untrusted project, even with `--dangerously-bypass-hook-trust`, and ignores a runtime `-c` trust override (CDX-04, D-076). Triforge ships no project hooks; the project tier turns Codex memories off, which a project with no trust entry skips. A project explicitly marked `untrusted` also skips the root `AGENTS.md`, so a Codex lead or worker there does not see Triforge's pointer block. The trust entry is the user's to add (R18).
- OpenCode 1.18.20 answers subagent permission asks under `run`. On a host with OpenCode V2 the V1 lane refuses it (D-049), and every OC probe row reports `UNAVAILABLE` saying so: pin V1 with `npm i -g opencode-ai@1` (`@opencode/cli` and Homebrew Core track V2).
- Kimi 0.33.0 is the agent-core-v2 engine with `--agent-file`.
- Devin 3000.10.31 is the first build where a deny rule wins over an allow rule, which its per-run config relies on. Its versions jumped from 2026.x to 3000.x in July 2026.
- Grok Build 1.0.34 is the build the GRK probe rows passed on: `dontAsk` with deny rules, the workspace sandbox, streaming JSON, and the switches that stop it reading Claude Code's config.

## Reviews over ACP

What a [review by another provider's model](how-it-works.md#reviews-by-another-providers-model) needs besides its CLI. Without it, the same review runs by the CLI's own command.

| Needed | Range | Tested |
|---|---|---|
| Node.js with `npx` | ≥ 22.13 | 22.13.0 and 24.24.0 on Linux, 26.15.1 on macOS |
| `jq` | any current version | 1.7 on Linux, the version macOS ships |
| `acpx`, fetched by `npx` | 0.18.0 to 0.28.0 | all 22 releases in the range on Linux, both ends on macOS |
| `@agentclientprotocol/codex-acp`, fetched by `npx` | 2.14.1 to 2.18.0 | both ends |
| `@agentclientprotocol/claude-agent-acp`, fetched by `npx` | 0.100.0 to 0.120.1 | both ends |

`acpx` 0.18.0 is the floor because it stops approving requests that only look like a read. The ceiling moves when a newer release has passed `scripts/acpx-contract.sh`, which drives the real `acpx` against a stand-in agent.

What ran live, on Debian 13 and macOS, with the direct call ruled out:

| Reviewer | CLI version | Model that answered |
|---|---|---|
| Codex | 0.180.0 | `gpt-6.3-astra` |
| Claude Code, under a Codex lead | 2.1.358 | `claude-sonnet-5-6`, `claude-opus-5-6` |
| Antigravity | 1.6.7 | `gemini-4-neon` |
| OpenCode V1 | 1.19.6 (Linux only) | OpenCode reports none; `opencode/big-pickle` was asked for, not the shipped GLM pin |

Each one found a planted access flaw, wrote nothing, and was refused the files closed to it. The CLI itself must be recent enough for its rules: a Codex with permission profiles, a Claude Code with `--safe-mode`, an `agy` with an ACP server and `--settings`. Triforge checks for the feature, not for a version, and names what is missing.

Security fixes, recorded apart from the floors (a floor is the oldest build Triforge runs on; these are the builds to be on):

- agy 1.5.14: 1.5.3 to 1.5.14 fix six security issues, among them MCP custom headers forwarded to another host on a redirect (1.5.9), a sandbox proxy path bypass and ignored `mcp(...)` rules (1.5.8), and a `PreToolUse` `auto_approve` that skipped admin review (1.5.7). From 1.5.7 a headless session with no saved mode starts in Auto where the account has it, and from 1.5.14 Auto may read files outside the workspace without asking. The agy builder lane passes `--settings` with the same credential read denies the read lanes carry, and nothing else, so Auto still approves the builder's edits (D-077; on a Google AI Pro account, agy 1.5.14, the builder wrote in its worktree with the denies in place and an outside read was refused).
- Cursor 2026.11.17: older builds expose the access token or API key in the process list.
- Claude Code 2.1.325: the worker floor above.

The Gemini CLI floor was removed with the Antigravity migration, after Google's hosted service stopped serving consumer tiers on 2026-06-18; legacy Gemini users pin plugin `v2.4.3`. An absent or declined optional CLI is skipped silently, because every fallback chain ends at a core-trio member, which can't be disabled.
