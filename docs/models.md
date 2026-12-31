[← Agent Triforge](../README.md#documentation)

# Model and effort

Each role's CLI, model and effort come from `ops/roster.toml`. A field you leave unset inherits the shipped default (the role table in `scripts/lib/roster.sh` and the CLI registry in `scripts/lib/registry.sh`), so deleting the file is safe. `at-setup`'s role step edits it for you (`at-setup roles` jumps straight there), and a hand edit is checked when the roster loads.

<p align="center">
  <img src="images/roster.png" alt="ops/roster.toml: the lead, the five roles with their shipped CLI, model, effort and fallbacks, the required core trio and the optional members." width="90%">
</p>

| Role | CLI | Model | Effort | Fallbacks |
|---|---|---|---|---|
| builder | Claude | Claude Code's own default (the roster's `model` is empty) | `medium` | Codex → Antigravity |
| reviewer | Codex | `gpt-6.3-astra` | `medium` | Antigravity → Claude |
| tester | Codex | `gpt-6.3-astra` | `medium` | Claude |
| analyst | Antigravity | `Gemini Neon (High)` | `high` | Claude |
| documenter | Antigravity | `Gemini Neon (High)` | `high` | Claude |

How each CLI takes its model and effort:

- Antigravity always gets an explicit `--model`, because its own default changes with the plan and the release. The shipped pin is `Gemini Neon (High)`, the vendor's own default on paid plans. The suffix is agy's effort control, so a role's `effort` maps into it: `low` to (Low), `medium` to (Medium), `high` to (High), and `xhigh` and `max` to (XHigh) on Neon, Helium and Hydrogen, (High) elsewhere.
- agy renames and withdraws models: 1.6 calls the pin `Gemini Neon (High)` where 1.5 put a 4 before "Neon", and a free account lists no Neon. So before each call Triforge reads `agy models` and uses the spelling listed there. If the account lacks the model, the call runs the first one it lists of Helium (on every plan), Hydrogen, Carbon, Argon and Gemini 3.8 Flash, at the same level, and prints a NOTE. A listing that fails changes nothing. To pin another model outright, set a role's `model` to its name from `agy models`.
- Codex runs `gpt-6.3-astra` at `medium`. It needs Codex 0.177.0 or later. A role can pick another Codex model from the `/model` picker, for example `gpt-6.2-sol` (Codex 0.166.0 or later).
- Cursor runs a suffixed Grok id, `grok-4.7-xhigh`, never the Auto router. Its effort is the id's suffix (`low`, `medium`, `high`, `xhigh`).
- The claude builder lane runs Claude Code's own default model at `medium` effort. Claude personas and sub-agents follow the ladder below.
- The optional members' pins are OpenCode `openrouter/z-ai/glm-5.4`, Kimi `kimi-code/k3.1-pro`, Devin `swe-2-flash-medium` (the newest model a Devin Free account runs) and Grok Build `grok-4.7` (its effort rides in `--effort`).
- A role that sets only `effort` keeps its default CLI and model. Roster model overrides reach each CLI through its registry `model_env`.

The lead takes its model and effort from the `[lead]` table (`cli`, `model`, `effort`). Left out, a Codex lead runs `gpt-6.3-astra` at `high`, and a Claude Code lead runs your session's model and effort setting. `coordinate.sh` and the launch line `at-setup` prints add them as flags.

### Why these efforts

They come from a trial made for 4.4.0. Opus 5.6 and Fable 5.2 reviewed a small service with 13 planted flaws and a 1,400-line script with 12 more, checked a plan with 12, and built one module against 80 hidden tests. GPT-6.3 Astra did the two code reviews. At `medium`, Opus 5.6 and GPT-6.3 Astra already found every flaw, so a higher effort had nothing to add; on the longer review `max` took Opus seven times as long. Other roles, such as the tester, follow from that and were not measured. The runs were few and each task fit in one session, so raise a role's `effort` in the roster when your work is larger or harder than that, and compare before you keep it.

Claude personas and sub-agents follow one ladder: Opus 5.6 (Claude Code ≥ 2.1.354) at `high` for the never-downgrade tier, Opus 5.6 at `medium` for the rest, and Sonnet 5.6 at `high` for narrow, rubric-following tasks. `security-sentinel`, `plan-checker` and `findings-synthesizer` are never downgraded. Each persona's starting tier is in [`personas/manifest.toml`](../personas/manifest.toml). The ladder has one definition, `TRIFORGE_MODEL_LADDER` in [`scripts/lib/registry.sh`](../scripts/lib/registry.sh); `triforge_ladder` prints it, and `validate-versions.sh` fails when another file restates it.

## Assignment heuristic

Roles come from `ops/roster.toml` (`resolve_role <role>`). The defaults below are the shipped posture and restrict no one: any member can be the builder, and every build merges only after cross-review.

| Question | Role (default; roster-assignable) |
|---|---|
| Produces code? | builder role: default Claude, assignable to any member; built under a lease and cross-reviewed before merge |
| Evaluates existing code? | reviewer role ([Codex](https://github.com/openai/codex) + [Antigravity](https://antigravity.google/cli)) + [review personas](personas.md#review-specialists-6) in parallel |
| Runs/executes something? | tester role (default [Codex CLI](https://github.com/openai/codex)) |
| Produces documentation? | documenter role (default [Antigravity CLI](https://antigravity.google/cli)) |
| Touches shared interfaces? | builder implements under a lease → pinned non-author reviewer cross-reviews → tester validates |
| Ambiguous? | the lead takes it as builder, flags for parallel review |
