#!/usr/bin/env bash
# scripts/lib/antigravity.sh — the Antigravity (agy) lane: invoke_antigravity, the JSON-envelope parser (KTD2/D-032) and the AGY_ERROR parser (D-043)
#
# Not standalone: sourced by scripts/invoke-external.sh (the loader), inside the
# same shell, after scripts/lib/common.sh. Every function keeps the name and
# contract it had when this code lived in invoke-external.sh; the split (review
# finding #15 on the v3.3.0 branch) is by lane, not by behavior.
if [ -z "${_TRIFORGE_SCRIPTS_DIR:-}" ]; then
  echo "scripts/lib/antigravity.sh: not standalone — source scripts/invoke-external.sh" >&2
  return 2 2>/dev/null || exit 2
fi

# _AGY_ID_PY — the ONE place agy's level suffix is decided (Python, spliced
# like _CURSOR_ID_PY): agy_model_at(model, effort) sets the suffix on a display
# name; agy_split(model) gives (family, level or ""). (XHigh) exists only for
# the families named here, in either spelling of the Gemini 4 names, and the
# 3.1 Pro line has no (Medium).
_AGY_ID_PY='
import re as _agy_re
AGY_XHIGH = ("Gemini Neon", "Gemini Helium", "Gemini Hydrogen")
AGY_LEVELS = {"low": "Low", "medium": "Medium", "xhigh": "XHigh", "max": "XHigh"}
def agy_split(model):
    m = _agy_re.match(r"^(.*?)\s*\((Low|Medium|High|XHigh)\)\s*$", model)
    return (m.group(1), m.group(2)) if m else (model, "")
def agy_model_at(model, effort):
    fam = agy_split(model)[0]
    level = AGY_LEVELS.get(effort, "High")
    if level == "XHigh" and _agy_re.sub(r"^Gemini 4 ", "Gemini ", fam) not in AGY_XHIGH:
        level = "High"
    if level == "Medium" and "3.1 Pro" in fam:
        level = "Low"
    return fam + " (" + level + ")"
'

# ---------------------------------------------------------------------------
# Antigravity invocation
# ---------------------------------------------------------------------------

# Mode resolution, in order:
#   native    — `agy agents` (agents from installed agy plugins; empty by
#               default) lists the name; select it with --agent. Workspace
#               .gemini/agents/ and .agents/agents/ are NOT discovered by agy
#               (probed 2026-07-17), so there is no project tier. On agy
#               1.1.3 (2026-07-17) installed plugin agents did not surface
#               headless (`agy agents` stayed empty and --agent silently
#               ignores unknown names); since the 2026-09-12 probe record
#               agy lists all four and AGY-12 round-trips them, so this is
#               the lane the default `auto` selects (probe rows
#               AGY-12/AGY-13/AGY-16 track it).
#   injection — ${_TRIFORGE_PLUGIN_ROOT}/antigravity-agents/agents/<name>.md
#               exists (agents/ subdir: antigravity-agents/ is a valid agy
#               plugin); its body (after frontmatter) is prefixed onto the
#               prompt.
#   raw       — neither found; warn with the available agents and run the
#               bare prompt (no system prompt applied).
#
# Every constructed agy command pins the model, because agy's own default
# changes with the plan and the release: --model "${AGY_MODEL:-Gemini Neon
# (High)}" on every path. agy 1.6 dropped the "4" from the display names it
# accepts (`Gemini 4 Neon (High)` exits 1 there, 1.5 accepts nothing else), and
# Neon needs a paid Google AI plan, so _agy_model_for_account
# (scripts/lib/common.sh) turns the pin into a name this agy lists. The
# "(Low)/(Medium)/(High)/(XHigh)" suffix is how agy encodes thinking effort (a
# dedicated --effort flag exists but is rejected for display names, AGY-11,
# KTD1), and AGY_MODEL is the override hook for the roster layer.
# Every command also passes --add-dir "$PWD": agy has no --cwd and otherwise
# runs shell commands in its own scratch dir (~/.gemini/antigravity-cli/scratch)
# instead of the project.
# _agy_lane_settings [read|build]: print the --settings JSON for a lane, or nothing
# on an agy without that flag (its help is the only record: its changelog never
# names it). Read live on agy 1.5.1, 2026-11-05: a headless permission prompt
# ends the turn at once with an empty response, so one write, command or read
# outside the workspace loses the whole run, while a deny rule hands the model
# a tool error and the turn goes on to its answer. So writes and commands are
# denied, and reads are allowed everywhere but the credential paths the other
# read-only lanes refuse (_CLAUDE_CRED_PATHS, _claude_config_cred), the reach a
# Codex read-only sandbox has. A deny beats an allow, a path rule covers what
# is under it, and "*" is the only wildcard agy reads in one. The session
# object is never saved. Whether it merges with the user tier or replaces it is
# not documented and cannot be read without writing that file, so the user's
# own rules are carried along: either way they all still hold.
# The build class (the agy builder lease, _lease_lane_argv) keeps only the
# credential denies: no allow, no write or command deny, so Auto still approves
# the builder's edits and safe commands in its worktree (D-077, re-tested live
# on agy 1.5.14, 2026-11-23: the builder wrote with the deny in place, and an
# outside read under $HOME was refused by the rule).
_agy_lane_settings() {
  local CLASS=${1:-read} HELP=""
  HELP=$(_run_with_timeout 10 agy --help 2>&1) || return 0
  case "$HELP" in *--settings*) : ;; *) return 0 ;; esac
  AS_CLASS="$CLASS" AS_CRED="$_CLAUDE_CRED_PATHS" AS_OWN="$(_claude_config_cred)" AS_HOME="${HOME:-}" python3 -c "${_PY_PRELUDE}"'
import json, os
home = os.environ["AS_HOME"].rstrip("/")
if not home:
    raise SystemExit(0)
if os.environ["AS_CLASS"] == "build":
    allow, deny = [], []
else:
    allow, deny = ["read_file(*)"], ["write_file(*)", "command(*)"]
for p in os.environ["AS_CRED"].split():
    deny.append("read_file(" + (home + p[1:] if p.startswith("~/") else p) + ")")
for own in [p for p in os.environ["AS_OWN"].split("\n") if p]:
    deny += ["read_file(" + own + ")", "read_file(" + os.path.realpath(own) + ")"]
try:
    with open(home + "/.gemini/antigravity-cli/settings.json", encoding="utf-8") as f:
        user = json.load(f).get("permissions") or {}
    allow += [r for r in user.get("allow") or [] if isinstance(r, str)]
    deny += [r for r in user.get("deny") or [] if isinstance(r, str)]
except (OSError, ValueError, AttributeError):
    pass
perms = {"deny": list(dict.fromkeys(deny))}
if allow:
    perms = {"allow": list(dict.fromkeys(allow)), "deny": perms["deny"]}
print(json.dumps({"permissions": perms}))
' 2>/dev/null || true
}

invoke_antigravity() {
  local AGENT_NAME=$1
  local PROMPT=$2
  local OUTPUT_FILE=${3:-"${TMPDIR:-/tmp}/antigravity_output_$$_$(date +%s).txt"}
  local TIMEOUT=${4:-600}
  local MODEL="${AGY_MODEL:-Gemini Neon (High)}"
  local FULL_PROMPT=""
  local MODE=""
  local EXIT_CODE=0

  INVOKE_FAILURE_CLASS="none"
  _INVOKE_FAILURE_REASON=""

  # Deterministic preflight (KTD-9): a missing binary can never succeed on
  # retry — fail fast with the exact fix instead of burning a timeout window.
  if ! command -v agy >/dev/null 2>&1; then
    echo "invoke_antigravity: ERROR \`agy\` (Antigravity CLI) not found on PATH — cannot invoke agent '${AGENT_NAME}'. Fix: install it (curl -fsSL https://antigravity.google/cli/install.sh | bash), then run \`agy\` interactively once to complete login. No retry (deterministic)." >&2
    INVOKE_FAILURE_CLASS="deterministic"
    return 127
  fi
  MODEL=$(_agy_model_for_account "$MODEL")

  # Mode switch (KTD10): TRIFORGE_AGY_MODE=injection|native|auto, default
  # auto since 4.0 (D-042: AGY-12, the native round-trip, and AGY-16, the
  # native-mode negative, passed in two consecutive probe records; a
  # regression in either reverts the default — native mode drops the injected
  # body, and a mistyped tool name in a definition can hang a reviewer).
  # `auto` selects native when `agy agents` lists the name, else injection;
  # `native` forces --agent and falls back to injection with a warning when
  # the name is not listed; `injection` never consults the listing. An
  # invalid value gets the default, auto, with a warning naming it: the value
  # says nothing about which mode was meant, so it routes as an unset one
  # does. The resolved mode is written to ${OUTPUT_FILE}.mode, followed by
  # the requested one in parentheses when they differ ("injection (auto)":
  # auto, the name not listed), so promoted ops/ files record both.
  local AGY_MODE_WANT="${TRIFORGE_AGY_MODE:-auto}"
  case "$AGY_MODE_WANT" in injection|native|auto) : ;; *)
    echo "invoke_antigravity: WARNING TRIFORGE_AGY_MODE='${AGY_MODE_WANT}' is not injection|native|auto — using auto" >&2
    AGY_MODE_WANT="auto" ;;
  esac
  local NATIVE_LISTING="" LISTED=0
  if [ "$AGY_MODE_WANT" != "injection" ]; then
    NATIVE_LISTING=$(_agy_agents_listing)
    if [ -n "$NATIVE_LISTING" ] && printf '%s\n' "$NATIVE_LISTING" | grep -qE "(^|[[:space:]])${AGENT_NAME}([[:space:]:,.]|$)"; then
      LISTED=1
    fi
  fi
  if [ "$LISTED" -eq 1 ]; then
    FULL_PROMPT="$PROMPT"
    MODE="native"
  elif [ -f "${_TRIFORGE_PLUGIN_ROOT}/antigravity-agents/agents/${AGENT_NAME}.md" ]; then
    [ "$AGY_MODE_WANT" = "native" ] && echo "invoke_antigravity: WARNING TRIFORGE_AGY_MODE=native but \`agy agents\` does not list '${AGENT_NAME}' — falling back to injection (reinstall the pack: agy plugin install ${_TRIFORGE_PLUGIN_ROOT}/antigravity-agents)" >&2
    local BODY
    BODY=$(awk '/^---[[:space:]]*$/{skip++; next} skip>=2{print}' "${_TRIFORGE_PLUGIN_ROOT}/antigravity-agents/agents/${AGENT_NAME}.md")
    FULL_PROMPT="${BODY}

${PROMPT}"
    MODE="injection"
  else
    local AVAILABLE
    AVAILABLE=$(_list_antigravity_agents | paste -sd, - 2>/dev/null || echo "")
    echo "invoke_antigravity: WARNING agent '${AGENT_NAME}' not found in agy plugin agents or plugin antigravity-agents/ templates; falling through to raw prompt (no system prompt applied). Available agents: ${AVAILABLE:-<none>}" >&2
    FULL_PROMPT="$PROMPT"
    MODE="raw"
  fi

  # No --dangerously-skip-permissions, EVER: probed 2026-07-17 — it does NOT
  # respect deny rules (a denied command executed under it), so it would
  # defeat defense-in-depth exactly like the old Gemini YOLO flag did. Safety
  # comes from (1) each agent's tools allowlist and (2) the permission
  # system's normal prompts/policies. --sandbox is likewise NOT a confinement
  # mechanism (probe: an absolute-path write outside the workspace landed).
  # --print-timeout (go-duration; agy's default 0 waits for the turn) equals
  # our outer window, so either may fire first: the outer one ends in rc 124
  # (it won the one live race, 2026-11-05, agy's envelope then saying
  # interrupted), agy's in the expiry below. Both are class timeout and neither
  # retries (D-057).
  # --output-format json (D-032, KTD2): since agy 1.1.20/1.1.28 benign tool
  # errors exit 0, and a denied tool leaves status=SUCCESS with an EMPTY
  # response (lead probe 2026-09-11, agy 1.2.0:
  # {"status":"SUCCESS","response":"","denied_actions":[{"action":"read_url",...}]}).
  # A --print-timeout expiry exited 0 before agy 1.5.0; since then it exits 3
  # (read live 2026-11-05, agy 1.5.0): stderr `[agy] print timeout after 2s ...`
  # and `AGY_ERROR: {short_error, status: DEADLINE_EXCEEDED, retryable: false,
  # reason: print_timeout}`, stdout an envelope with status ERROR, the partial
  # response and finished_reason print_timeout. finished_reason (agy 1.4.11)
  # is omitted on a normal finish; a Ctrl-C and a bad model exit 1 with
  # interrupted and error (D-057).
  # The exit code alone is therefore not a completion signal: the envelope is.
  # stdout (the JSON) goes to ${OUTPUT_FILE}.raw and stderr (progress, the
  # "jetski:" line) to ${OUTPUT_FILE}.err; _agy_parse_envelope writes the prose
  # response to OUTPUT_FILE plus the .status / .denied sidecars that background
  # call sites read (they cannot see INVOKE_FAILURE_CLASS).
  local BASE_CMD=(agy --model "$MODEL" --add-dir "$PWD" --print-timeout "${TIMEOUT}s" --output-format json)
  # Every lane this helper runs is read-only: it returns its answer and the
  # caller saves it. A builder goes through the lease lane, never here.
  local LANE_SETTINGS=""
  LANE_SETTINGS=$(_agy_lane_settings)
  if [ -n "$LANE_SETTINGS" ]; then BASE_CMD+=(--settings "$LANE_SETTINGS"); fi
  local CMD=("${BASE_CMD[@]}")
  if [ "$MODE" = "native" ]; then
    CMD+=(--agent "$AGENT_NAME")
  fi
  local RAW="${OUTPUT_FILE}.raw" ERR="${OUTPUT_FILE}.err"
  rm -f "$OUTPUT_FILE" "$RAW" "$ERR" "${OUTPUT_FILE}.status" "${OUTPUT_FILE}.denied"
  if [ "$MODE" = "$AGY_MODE_WANT" ]; then
    printf '%s\n' "$MODE" > "${OUTPUT_FILE}.mode"
  else
    printf '%s (%s)\n' "$MODE" "$AGY_MODE_WANT" > "${OUTPUT_FILE}.mode"
  fi

  echo "invoke_antigravity: agent=${AGENT_NAME} mode=${MODE} model=${MODEL}" >&2

  _run_with_timeout "${TIMEOUT}" "${_HOST_SCRUB[@]}" "${CMD[@]}" -p "$FULL_PROMPT" < /dev/null > "$RAW" 2> "$ERR" || EXIT_CODE=$?

  # Envelope verdict on a clean exit: 0 usable prose; 11/13 empty (no denial /
  # non-SUCCESS status) -> retry once with the raw prompt; 10 denied+empty ->
  # deterministic (retry cannot lift a permission denial); 14 cut off ->
  # _agy_incomplete_class (D-057). A nonzero exit is classified by
  # _agy_failure_class: on exit 3, agy's AGY_ERROR line gives the reason and,
  # through its retryable field, the class (D-043), unless it was the
  # print-timeout expiry, which is class timeout (D-057).
  local PRC=0 AGY_REASON=""
  if [ "$EXIT_CODE" -eq 0 ]; then
    _agy_parse_envelope "$RAW" "$OUTPUT_FILE" || PRC=$?
    case "$PRC" in
      0|12) : ;;
      10) EXIT_CODE=1; INVOKE_FAILURE_CLASS="deterministic"; _INVOKE_FAILURE_REASON="denied"; AGY_REASON="denied" ;;
      11) EXIT_CODE=1; INVOKE_FAILURE_CLASS="retryable"; AGY_REASON="no-output" ;;
      13) EXIT_CODE=1; INVOKE_FAILURE_CLASS="retryable"; AGY_REASON="status" ;;
      14) EXIT_CODE=1; _agy_incomplete_class "$OUTPUT_FILE"; AGY_REASON=$(cat "${OUTPUT_FILE}.status" 2>/dev/null || true) ;;
      # Any other parser exit (an unguarded write failing inside the python
      # helper, an interpreter error) must never read as success: the output
      # file may be missing or stale. Same default the retry path carries.
      *)  EXIT_CODE=1; INVOKE_FAILURE_CLASS="deterministic"; _INVOKE_FAILURE_REASON="no-output"; AGY_REASON="parser-rc-${PRC}" ;;
    esac
  else
    _agy_failure_class "$EXIT_CODE" "$ERR" "$RAW" "$OUTPUT_FILE"
    AGY_REASON=$_AGY_ERR_REASON
  fi

  # KTD-9: classify before reacting — only retryable failures get the
  # retry-once-with-raw-prompt treatment.
  #
  # Per-CLI by design (KTD-1): the classify -> case -> report -> retry tail below
  # LOOKS duplicated across the six invoke_* helpers, but the only shared part is
  # the 3-arm control flow — every arm's CONTENT is CLI-specific. The
  # deterministic messages name each CLI's own login/install fix; the capture
  # file differs ($OUTPUT_FILE / $RAW / $ERR); and the retryable arm re-runs a
  # DIFFERENT command per CLI. The one genuinely-shared primitive,
  # _classify_invoke_failure, is already extracted. Folding the rest into one
  # helper would need ~6 parameters (label, per-reason messages, retry command
  # array, capture var), shrink no call site meaningfully, and risk subtle
  # per-CLI behavior drift — so it stays inline. (Reviewed as an advisory dedup
  # candidate 2026-07; left inline per KTD-1: per-CLI quirks resist a generic
  # abstraction.)
  if [ "$EXIT_CODE" -ne 0 ]; then
    case "$INVOKE_FAILURE_CLASS" in
      deterministic)
        case "$_INVOKE_FAILURE_REASON" in
          denied)
            # Empty response + denied_actions: the run did nothing usable. Name
            # the user-tier allow rule per denied action (Triforge never writes
            # that file — R18). An action the lane's session rules cover never
            # lands here on an agy with --settings; on an older agy a write or a
            # command can, and the same rule lifts it. A denial beside a response
            # rides the .denied sidecar into the promoted header.
            local DENIED_RULES
            DENIED_RULES=$(sed -E 's/^(.*)$/"\1(*)"/' "${OUTPUT_FILE}.denied" 2>/dev/null | paste -sd, - 2>/dev/null || true)
            echo "invoke_antigravity: agent=${AGENT_NAME} exit=${EXIT_CODE} denied — the run returned an empty response and agy denied: $(paste -sd, "${OUTPUT_FILE}.denied" 2>/dev/null). Fix (user tier, never automated): add permissions.allow: [${DENIED_RULES:-\"read_url(*)\"}] to ~/.gemini/antigravity-cli/settings.json, then re-run. No retry (deterministic)." >&2
            ;;
          auth)
            echo "invoke_antigravity: agent=${AGENT_NAME} exit=${EXIT_CODE} auth failure — agy is not logged in (output matched a credential/login pattern). Fix: run \`agy\` interactively once to complete login. No retry (deterministic)." >&2
            ;;
          binary-missing)
            echo "invoke_antigravity: agent=${AGENT_NAME} exit=${EXIT_CODE} — \`agy\` disappeared from PATH mid-run. Fix: install it (curl -fsSL https://antigravity.google/cli/install.sh | bash), then run \`agy\` interactively once to complete login. No retry (deterministic)." >&2
            ;;
          *)
            echo "invoke_antigravity: agent=${AGENT_NAME} exit=${EXIT_CODE} deterministic failure (${_INVOKE_FAILURE_REASON:-see error above}). No retry." >&2
            ;;
        esac
        # Denied leaves OUTPUT_FILE empty by contract (AE2: nothing is
        # promoted); every other deterministic failure surfaces the streams so
        # a captured-only caller never reads an empty file as "no findings".
        if [ "$_INVOKE_FAILURE_REASON" != "denied" ]; then
          cat "$ERR" "$RAW" > "$OUTPUT_FILE" 2>/dev/null || true
        fi
        return "$EXIT_CODE"
        ;;
      timeout)
        echo "invoke_antigravity: agent=${AGENT_NAME} timed out after ${TIMEOUT}s (exit=${EXIT_CODE}). Requeue policy belongs to the caller (lease layer), not this helper." >&2
        cat "$ERR" "$RAW" > "$OUTPUT_FILE" 2>/dev/null || true
        return "$EXIT_CODE"
        ;;
      retryable)
        echo "invoke_antigravity: agent=${AGENT_NAME} exit=${EXIT_CODE}${AGY_REASON:+ (${AGY_REASON})} (retryable), retrying with raw prompt" >&2
        EXIT_CODE=0
        _run_with_timeout "${TIMEOUT}" "${_HOST_SCRUB[@]}" "${BASE_CMD[@]}" -p "$PROMPT" < /dev/null > "${RAW}.retry" 2> "${ERR}.retry" || EXIT_CODE=$?
        if [ "$EXIT_CODE" -eq 0 ]; then
          mv "${RAW}.retry" "$RAW"; mv "${ERR}.retry" "$ERR" 2>/dev/null || true
          PRC=0
          _agy_parse_envelope "$RAW" "$OUTPUT_FILE" || PRC=$?
          case "$PRC" in
            0|12) INVOKE_FAILURE_CLASS="none"; _INVOKE_FAILURE_REASON="" ;;
            10) EXIT_CODE=1; INVOKE_FAILURE_CLASS="deterministic"; _INVOKE_FAILURE_REASON="denied"
                echo "invoke_antigravity: agent=${AGENT_NAME} retry denied — empty response, agy denied: $(paste -sd, "${OUTPUT_FILE}.denied" 2>/dev/null). Add the matching permissions.allow rule to ~/.gemini/antigravity-cli/settings.json (user tier)." >&2 ;;
            14) EXIT_CODE=1; _agy_incomplete_class "$OUTPUT_FILE"
                echo "invoke_antigravity: agent=${AGENT_NAME} retry was cut off too (status=$(cat "${OUTPUT_FILE}.status" 2>/dev/null)), class=${INVOKE_FAILURE_CLASS}. See ${RAW} / ${ERR}." >&2
                cat "$ERR" "$RAW" > "$OUTPUT_FILE" 2>/dev/null || true ;;
            *)  EXIT_CODE=1; INVOKE_FAILURE_CLASS="deterministic"; _INVOKE_FAILURE_REASON="no-output"
                echo "invoke_antigravity: agent=${AGENT_NAME} retry also returned an empty response (status=$(cat "${OUTPUT_FILE}.status" 2>/dev/null)) — no-output. See ${RAW} / ${ERR}." >&2
                # Leave the diagnostic in OUTPUT_FILE, like the first-pass branch: a
                # captured-only caller must never read an empty file as "no findings".
                cat "$ERR" "$RAW" > "$OUTPUT_FILE" 2>/dev/null || true ;;
          esac
        else
          _agy_failure_class "$EXIT_CODE" "${ERR}.retry" "${RAW}.retry" "$OUTPUT_FILE"
          echo "invoke_antigravity: agent=${AGENT_NAME} retry also failed, exit=${EXIT_CODE} class=${INVOKE_FAILURE_CLASS}${_AGY_ERR_REASON:+ (${_AGY_ERR_REASON})}" >&2
          cat "${ERR}.retry" "${RAW}.retry" > "$OUTPUT_FILE" 2>/dev/null || true
        fi
        ;;
    esac
  fi

  if [ "$EXIT_CODE" -eq 0 ]; then
    local DENIED_LIST
    DENIED_LIST=$(paste -sd, "${OUTPUT_FILE}.denied" 2>/dev/null || true)
    echo "invoke_antigravity: agent=${AGENT_NAME} mode=${MODE} status=$(cat "${OUTPUT_FILE}.status" 2>/dev/null || echo unknown) denied=${DENIED_LIST:-none} output=${OUTPUT_FILE}" >&2
  fi
  return $EXIT_CODE
}

# _agy_parse_envelope <raw-json-file> <output-file> — parse agy's
# --output-format json envelope. Writes the prose `response` to <output-file>
# (only when non-empty), `status` to <output-file>.status (PARSE-FAIL when the
# stream is not JSON), and one denied action per line to <output-file>.denied
# (empty file when none). Return codes:
#    0  non-empty response (denials, if any, are listed in .denied)
#   10  empty response AND denied_actions present   -> deterministic (denied)
#   11  empty response, no denial, status SUCCESS   -> no-output
#   12  not JSON — raw stream copied to <output-file>, status PARSE-FAIL
#   13  empty response with a non-SUCCESS status (ERROR/CANCELED/INTERRUPTED/
#       INVALID/WAITING/RUNNING)
#   14  a non-empty finished_reason, whatever else the envelope says: the turn
#       did not finish. .status reads INCOMPLETE:<reason>, which no caller
#       takes for SUCCESS; a partial response still lands in <output-file>
#       (D-057). An envelope without the key (agy < 1.4.11, or a normal
#       finish) never returns 14.
# python3 reads its inputs from prefixed env vars (repo convention; no jq).
# The heredoc is the program, compiled and run after _PY_PRELUDE (common.sh):
# the lease lane parses from the builder's worktree, where python3 - would
# import a json.py planted there.
_agy_parse_envelope() {
  local RAW=$1 OUT=$2
  local PRC=0
  AGY_RAW="$RAW" AGY_OUT="$OUT" python3 -c "${_PY_PRELUDE}"'exec(compile(sys.stdin.read(), "<stdin>", "exec"))' <<'PYAGY' || PRC=$?
import json, os, re, sys
raw_path = os.environ["AGY_RAW"]; out = os.environ["AGY_OUT"]
try:
    raw = open(raw_path, "r", errors="replace").read()
except OSError:
    raw = ""
obj = None
text = raw.strip()
if text:
    try:
        obj = json.loads(text)
    except Exception:
        dec = json.JSONDecoder(); i = 0; n = len(text)
        while i < n:
            while i < n and text[i] != "{":
                i += 1
            if i >= n:
                break
            try:
                val, end = dec.raw_decode(text, i)
                if isinstance(val, dict) and ("status" in val or "response" in val):
                    obj = val
                i = end
            except Exception:
                i += 1
if not isinstance(obj, dict):
    with open(out, "w") as f:
        f.write(raw)
    with open(out + ".status", "w") as f:
        f.write("PARSE-FAIL\n")
    open(out + ".denied", "w").close()
    sys.exit(12)
status = str(obj.get("status") or "").strip() or "UNKNOWN"
fin = obj.get("finished_reason")
fin = "" if fin is None else str(fin).strip()
if fin:
    status = "INCOMPLETE:" + (re.sub(r"[^A-Za-z0-9_.:-]", "", fin)[:64] or "unknown")
resp = obj.get("response")
if not isinstance(resp, str):
    resp = "" if resp is None else json.dumps(resp)
denied = []
for d in obj.get("denied_actions") or []:
    if isinstance(d, dict):
        name = d.get("action") or d.get("display_name") or d.get("name")
    else:
        name = d
    if name:
        denied.append(str(name))
with open(out + ".status", "w") as f:
    f.write(status + "\n")
with open(out + ".denied", "w") as f:
    for d in denied:
        f.write(d + "\n")
if resp.strip():
    with open(out, "w") as f:
        f.write(resp.strip() + "\n")
    sys.exit(14 if fin else 0)
open(out, "w").close()
if fin:
    sys.exit(14)
if denied:
    sys.exit(10)
if status != "SUCCESS":
    sys.exit(13)
sys.exit(11)
PYAGY
  return $PRC
}

# _agy_incomplete_class <output-file>: the class of a run whose <output-file>
# .status reads INCOMPLETE:<reason> (D-057).
_agy_incomplete_class() {
  local R
  R=$(cat "${1}.status" 2>/dev/null || true)
  R=${R#INCOMPLETE:}
  case "$R" in
    print_timeout) INVOKE_FAILURE_CLASS="timeout"; _INVOKE_FAILURE_REASON="print_timeout" ;;
    error) INVOKE_FAILURE_CLASS="retryable"; _INVOKE_FAILURE_REASON="" ;;
    *) INVOKE_FAILURE_CLASS="deterministic"; _INVOKE_FAILURE_REASON=$R ;;
  esac
}

# _agy_failure_class <exit> <stderr-file> <stdout-file> <output-file>: classify
# a nonzero agy exit (KTD-9): _classify_invoke_failure over its stderr, then
# over its stdout while that says retryable; then, on exit 3, agy's own verdict,
# the AGY_ERROR line (_agy_error_reason, D-043): its reason replaces
# _INVOKE_FAILURE_REASON and its retryable field sets the class (true:
# retryable, false: deterministic; any other value keeps the text verdict).
# The field wins over the text patterns: a status like RESOURCE_EXHAUSTED
# matches none of them, and an id could match one by chance.
# A print-timeout expiry (exit 3 with the stderr line `[agy] print timeout
# after` or an AGY_ERROR naming it) is class timeout, reason print_timeout,
# whatever its retryable field says: a retry would spend a second full window
# on a turn that already outran one (D-057).
# Then the stdout envelope: a finished_reason maps as _agy_incomplete_class
# does (error keeps the verdict so far; rc 124 or 137 stays our own timeout, even
# as agy's envelope calls our TERM interrupted).
# Last, <output-file>.status is written, because the callers' promotion guard
# accepts a MISSING sidecar (a non-agy lane writes none) and <output-file> is
# about to hold the failure's streams: INCOMPLETE:<reason> for a finished_reason
# or an expiry, else EXIT-<exit> (our own timeout included), replacing any
# SUCCESS an earlier run left. The parser's <output-file> is scratch here: every
# caller overwrites it next.
# _AGY_ERR_REASON is empty unless a line was parsed. invoke_antigravity and
# the lease lane's agy arm (_lease_builder_run, lease-wait.sh) both call it.
_agy_failure_class() {
  local RC=$1 PRC=0
  _AGY_ERR_REASON=""
  _AGY_ERR_RETRYABLE=""
  _AGY_ERR_EXPIRY=""
  _classify_invoke_failure "$RC" "$2"
  if [ "$INVOKE_FAILURE_CLASS" = "retryable" ] && [ -n "${3:-}" ]; then
    _classify_invoke_failure "$RC" "$3"
  fi
  if [ "$RC" -eq 3 ]; then
    if _agy_error_reason "$2" "${3:-}"; then
      _INVOKE_FAILURE_REASON=$_AGY_ERR_REASON
      case "$_AGY_ERR_RETRYABLE" in
        true) INVOKE_FAILURE_CLASS="retryable" ;;
        false) INVOKE_FAILURE_CLASS="deterministic" ;;
      esac
    fi
    if [ "$_AGY_ERR_EXPIRY" = 1 ] || { [ -f "$2" ] && grep -q '^\[agy\] print timeout after' "$2" 2>/dev/null; }; then
      INVOKE_FAILURE_CLASS="timeout"
      _INVOKE_FAILURE_REASON="print_timeout"
    fi
  fi
  _agy_parse_envelope "${3:-}" "$4" || PRC=$?
  if [ "$PRC" -eq 14 ] && [ "$INVOKE_FAILURE_CLASS" != "timeout" ]; then
    if [ "$(cat "${4}.status" 2>/dev/null)" != "INCOMPLETE:error" ]; then
      _agy_incomplete_class "$4"
    fi
  elif [ "$_INVOKE_FAILURE_REASON" = "print_timeout" ]; then
    printf 'INCOMPLETE:print_timeout\n' > "${4}.status" 2>/dev/null || true
  else
    printf 'EXIT-%s\n' "$RC" > "${4}.status" 2>/dev/null || true
  fi
  return 0
}

# _agy_error_reason <file>... — the one parser of the line agy >= 1.2.6
# prints on stderr when it exits 3: `AGY_ERROR: {status, code, retryable,
# id}` (D-043). The last such line in the files whose JSON parses sets
# _AGY_ERR_REASON, "agy-error <status> code=<code> retryable=<retryable>
# id=<id>" (each value cut to 64 characters of [A-Za-z0-9_.:-], ? when
# absent), _AGY_ERR_RETRYABLE: true or false for a JSON boolean, empty for
# anything else, and _AGY_ERR_EXPIRY: 1 when the line names the print-timeout
# expiry (agy 1.5.0: reason print_timeout, short_error `print timeout after
# ...`), else empty. rc 1, all empty, when no file holds one; a missing or
# empty file name is skipped. The files are read through read_regular after
# the prelude: the lease lane parses from the builder's worktree, after the
# builder ran.
_agy_error_reason() {
  local OUT TAB
  TAB=$(printf '\t')
  _AGY_ERR_REASON=""
  _AGY_ERR_RETRYABLE=""
  _AGY_ERR_EXPIRY=""
  OUT=$(python3 -c "${_READ_REGULAR_PY}"'
import json, re, sys
found = None
for p in sys.argv[1:]:
    if not p:
        continue
    try:
        text = read_regular(p).decode("utf-8", "replace")
    except OSError:
        continue
    for line in text.splitlines():
        i = line.find("AGY_ERROR:")
        if i < 0:
            continue
        try:
            obj = json.JSONDecoder().raw_decode(line[i + len("AGY_ERROR:"):].strip())[0]
        except ValueError:
            continue
        if isinstance(obj, dict):
            found = obj
if found is None:
    sys.exit(1)
def clean(v):
    if isinstance(v, bool):
        v = "true" if v else "false"
    return re.sub(r"[^A-Za-z0-9_.:-]", "", "" if v is None else str(v))[:64] or "?"
r = found.get("retryable")
print("agy-error " + clean(found.get("status")) + " code=" + clean(found.get("code")) + " retryable=" + clean(r)
      + " id=" + clean(found.get("id")) + "\t" + (clean(r) if isinstance(r, bool) else "")
      + "\t" + ("1" if found.get("reason") == "print_timeout" or "print timeout" in str(found.get("short_error") or "") else ""))
' "$@" 2>/dev/null) || return 1
  if [ -z "$OUT" ]; then return 1; fi
  _AGY_ERR_REASON=${OUT%%"$TAB"*}
  OUT=${OUT#*"$TAB"}
  _AGY_ERR_RETRYABLE=${OUT%%"$TAB"*}
  _AGY_ERR_EXPIRY=${OUT#*"$TAB"}
}
