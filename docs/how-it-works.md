[← Agent Triforge](../README.md#documentation)

# How it works under the hood

How the helper hands skills to each CLI, how a review reaches another provider's model, what keeps a long sprint going past a full context window, the constraints every sprint holds to, and which providers see your code. The [design document](agent-triforge.md) has the full design: phases, coordination modes, the shared `ops/` files and the security model.

## Portable skill injection

Skills are model-agnostic markdown files that any agent can consume, so the methodology an agent follows is decoupled from the model that executes it:

```bash
# All external-agent invocations go through the unified helper
source ${CLAUDE_PLUGIN_ROOT}/scripts/invoke-external.sh

# Antigravity via native agent definition (skill embedded in the agent body)
invoke_antigravity "codebase-analyst" \
  "Analyze the full codebase. Write findings to ops/ARCHITECTURE.md." \
  "$AGY_OUT" 600

# Codex via native agent definition (skill embedded in the agent body)
invoke_codex "test_writer" \
  "Write tests for changed files." \
  "$CODEX_OUT" 900
```

`TRIFORGE_AGY_MODE` (`injection` | `native` | `auto`; default `auto` since 4.0) governs how the helper routes Antigravity. The agent pack (`antigravity-agents/`) ships in agy's Markdown-agent format (`mainAgent`/`subagent`/`commandExecutionPolicy`, agy tool names), and session start reinstalls it whenever the plugin version changes. `native` passes `--agent <name>` when `agy agents` lists it, `auto` goes native only when it is listed, and `injection` prepends the agent body (with its embedded skill) to the prompt. The default became `auto` after the native round-trip (AGY-12) and the native-mode negative (AGY-16) passed in two consecutive probe records (D-042); a regression in either row reverts it. Codex definitions deploy as `.codex/triforge-agents.toml`, never under `.codex/agents/`, which Codex ≥ 0.147 sweeps as standalone role files.

## Reviews by another provider's model

In a review, [`at-review`](../skills/at-review/SKILL.md) hands the change to models of other providers than the lead's. Triforge reaches four of them over the [Agent Client Protocol](https://agentclientprotocol.com) (ACP), which editors use to talk to coding agents. It starts them through [`acpx`](https://www.npmjs.com/package/acpx), the way [Compound Engineering](https://github.com/EveryInc/compound-engineering-plugin) does, with part of its code ([notices](../NOTICES.md)).

Not every review goes over ACP:

| Review by | How it is reached |
|---|---|
| Codex, when Claude Code leads | ACP |
| Claude Code, when Codex leads | ACP |
| Antigravity | ACP |
| OpenCode V1 | ACP. If you set an effort for it, its own command, because its ACP server takes none |
| Kimi, Cursor, Devin, Grok Build | Their own command |
| The lead's own provider | Its own command or a sub-agent |
| The specialist personas (`--security`, `--perf` and the others) | `dispatch_persona` |

The pinned review of a built task and team mode's architecture review follow the same table.

Codebase analysis (Phase 0), research, tests, documentation and every builder keep their direct call too.

### What runs

You need Node 22.13 or later with `npx`, and `jq`. `npx` fetches the rest: `acpx` (0.18.0 to 0.28.0) and, for Codex and Claude Code, the adapter that speaks ACP for them (`codex-acp` 2.14.1 to 2.18.0, `claude-agent-acp` 0.100.0 to 0.120.1). It takes the newest version in the range. Your npm settings apply as they are: with a release-age policy such as `min-release-age`, npm picks an older version, and if none is old enough the review does not run over ACP.

The adapter starts the CLI you installed, under your own login and against your own limits. Triforge never handles a sign-in.

### Before anything is sent

Triforge checks Node, `npx`, `jq`, the CLI and the configuration files `acpx` would read. `at-setup` prints the result for every CLI, and a review prints it again before the first lane starts. Each call is then announced in one line that names the provider, the requested model and effort, and that the reviewed code goes there.

When ACP cannot start, nothing has been sent, and the CLI's own command gives the review instead. The review file says so in its first line: `transport=direct (acp not run: <reason>)`. With `fallback = "none"` the review does not run at all, which is what Compound Engineering does.

Three things stop a review and never lead to the direct call: an `acpx` configuration file, yours or the project's, with a setting Triforge does not accept for a reviewer, a settings file of the reviewer's CLI that cannot be read, and, for Claude Code, a checkout its direct call refuses too, such as your home folder. The message names the file or the folder. A prompt that was sent, or may have been sent, is not sent again by the direct call either: the review fails and says so. Only when the provider itself reports that it is overloaded or rate limited does Triforge try once more, over ACP and within the same time limit.

### What a reviewer can touch

A reviewer over ACP starts in a private, empty folder and gets your project's path in its prompt. The reviewed repository cannot change how a reviewer starts. Its instructions can still come from the project, as with the direct call: the project's own reviewer definitions in `.codex/triforge-agents.toml` and `.opencode/agents/` replace the ones Triforge ships, and the Codex file also sets the model and effort when the roster names none. What a reviewer can do depends on its CLI:

| Reviewer | Writing and commands | Files it cannot read |
|---|---|---|
| Codex | It has a shell, in Codex's read-only sandbox, which blocks every write | Your credential files. Its commands do not get Codex's own API keys either |
| Claude Code | It has three tools: one reads files, two search them | Your credential files, and what the project's own Claude Code settings close to it |
| Antigravity | Its agent definition has tools that read, and no other | Your credential files, and what your own Antigravity rules close to it |
| OpenCode V1 | Reading, searching and listing are allowed, everything else is denied, also when your own config allows it | Your credential files, `.env` files, what your own or the project's OpenCode config closes to it, and everything outside the project |

Credential files are `~/.ssh`, the cloud and Git logins, and the folders where the CLIs keep theirs.

By its own command a reviewer has the limits it had before 4.5.0. It starts in your project, where its CLI loads the project's settings.

All of these are the CLI's own rules. They are not a sandbox around the reviewer, so read-only is as strong as the CLI makes it. Two limits we know of: OpenCode decides by the path whether a file belongs to the project, and the operating system does not enforce that. And the MCP servers in your own Codex and OpenCode config still start, and your own Codex hooks still run, as they do with the direct call.

### What the review file records

The first line of each `ops/REVIEW_*.md` says how the review was reached: the transport, the adapter and `acpx` versions, the requested and the served model, the effort, and what the reviewer asked for and was refused. The served model is the one the CLI or its adapter reported. `unverified` means it reported none, which is always so for OpenCode. Another model than the one you asked for is marked `NOT THE MODEL REQUESTED`.

Codex's findings also come back as JSON. Over ACP its CLI does not enforce the shape, so Triforge checks it, and an answer that is not exactly that JSON fails the lane instead of passing as a review.

### Settings

Which CLI reviews, with which model and effort, stays in the role tables of `ops/roster.toml`. How the reviews run is set in `[peers]`:

```toml
[peers]
review = "on"          # off: no other provider's model reviews, the lead's own CLI does
                       # (and you review what the lead's own CLI built)
transport = "acp"      # direct: every review by the CLI's own command
fallback = "direct"    # none: a review that cannot run over ACP does not run at all
```

These are the defaults, so the table can be missing. `TRIFORGE_PEERS_REVIEW`, `TRIFORGE_PEERS_TRANSPORT` and `TRIFORGE_PEERS_FALLBACK` set one of them for a single run.

## Context Recovery

Five safeguards keep long sprints from dying to context limits:

<p align="center">
  <img src="images/context-recovery.png" alt="Context recovery: the coordinate.sh outer loop, the pre-compact snapshot, timeouts and the lead stop, and the ops/.sprint-complete gate the loop stops on." width="90%">
</p>

| Layer | Mechanism | Guards against |
|---|---|---|
| Completion gating | The `ops/.sprint-complete` sentinel, created only after verification passes, is the authoritative signal. Under a Claude Code lead [`coordinate.sh`](../scripts/coordinate.sh) leads every session prompt with the native `/goal` checklist and `at-ship` / `at-coordinate` print a copyable `/goal` line, but `/goal` is an assist (CC-03 went 0 of 3 on 2.1.318) and `ops/.sprint-complete` plus `coordinate.sh` decide completion. A Codex lead has no `/goal`, so its sessions complete on the sentinel alone | The lead declaring victory early |
| Outer loop | [`scripts/coordinate.sh`](../scripts/coordinate.sh) starts a fresh lead session per iteration with the lead's registry launch line and the `[lead]` model and effort, runs the git integrity check before each session, stops after one session on a login or quota failure, detects completion through the sentinel, and notifies you. A Codex lead's launch line needs `--allow-full-access` (otherwise it prints the line and exits 77), and under nohup, cron or CI the script exits 45. [Unattended runs](unattended-runs.md) walks through it | Context window filling up |
| PreCompact | [`pre-compact.sh`](../hooks/handlers/pre-compact.sh) checkpoints `STATE.md` before context compaction | State loss during mid-sprint compaction |
| Subprocess timeouts | Every Antigravity and Codex call runs under `timeout -k 10s`: SIGTERM at its limit, SIGKILL 10 s later. A review over ACP also stops the CLI behind the adapter when its time is up | Hung external agents blocking the pipeline |
| Lead stop | The lead stops a builder that keeps reverting its own work or edits outside its task (`lease_stop`) | Runaway builders |

## Key constraints

- `CONTRACTS.md` is never modified directly during review; changes are proposed in [`MEMORY.md`](../templates/ops/MEMORY.md) first.
- Any roster member is an eligible builder, and the single-writer rule is retired. Safety comes from per-task leases, worktree isolation and mandatory cross-review by a pinned non-author reviewer. No agent self-merges, and the lead promotes to the main branch only after the wave's integration check.
- Parallel reviews are safe because reviewers write to separate `ops/REVIEW_*.md` files.
- Every review lane ends with a Coverage line, and a lane that reports less than `Coverage: complete`, or omits the line, is a gap the cycle cannot converge on. The line is self-reported: nothing yet binds it to the reviewed snapshot.
- A task gets at most 3 review cycles before it escalates to you.
- Phase 0 can be skipped for small bug fixes, same-session continuations, or unchanged codebases (use [`at-quick`](../skills/at-quick/SKILL.md)).
- Completion requires creating the `ops/.sprint-complete` runtime marker only after the [verification checklist](../skills/verification-before-completion/SKILL.md) passes.

## Data egress and credentials

Each dispatched CLI sends its task prompt and the code context it is handed to that CLI's model provider. Under the shipped defaults, your code and task context reach Anthropic (Claude), Google (Antigravity, Gemini Neon) and OpenAI (Codex) for the core trio. Each optional member you enroll adds its provider: Zhipu / Z.ai for GLM, routed through the OpenRouter intermediary, which also sees the traffic; Moonshot for Kimi; xAI for Grok Build, and for Grok through Cursor; and Cognition for Devin (a model outside Cognition's SWE family also reaches that model's provider). Cognition may train on that data unless the account opts out, so `at-setup` records your consent before Devin joins the roster.

`ops/roster.toml` is the control surface: disable a member (`enabled = false`) or drop a provider's model from every role to take that provider out of the egress set. The core trio always stays enrolled; `review = "off"` under `[peers]` keeps reviews with the lead's own provider. Reviews over ACP send your code to the same providers as the direct call does. Besides them, `npx` asks the npm registry for the packages it starts, and sends it no code.

Credentials never live in the repo. Each adapter reads its own from the OS or vendor store: CLI logins, `OPENROUTER_API_KEY`, `CURSOR_API_KEY`, `kimi login` (OAuth or API key), the `devin auth login` token in `~/.local/share/devin/`, `grok login` or `XAI_API_KEY`. The lease environment allowlist scopes them per adapter, and captured output is scrubbed before it lands in `ops/`. Rotation follows each vendor's own token flow: revoke, log in again or set a new key, then rerun `at-setup`.
