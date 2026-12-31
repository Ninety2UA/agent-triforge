#!/usr/bin/env bash
# scripts/lib/opencode.sh — the OpenCode lane (optional tier): invoke_opencode, the OPENCODE_PERMISSION deny set, the JSON-event-stream extractor
#
# Not standalone: sourced by scripts/invoke-external.sh (the loader), inside the
# same shell, after scripts/lib/common.sh. Every function keeps the name and
# contract it had when this code lived in invoke-external.sh; the split (review
# finding #15 on the v3.3.0 branch) is by lane, not by behavior.
if [ -z "${_TRIFORGE_SCRIPTS_DIR:-}" ]; then
  echo "scripts/lib/opencode.sh: not standalone — source scripts/invoke-external.sh" >&2
  return 2 2>/dev/null || exit 2
fi

# ---------------------------------------------------------------------------
# OpenCode invocation (optional tier — builder + reviewer on OpenRouter)
# ---------------------------------------------------------------------------
#
# OpenCode has a real `--agent <name>` flag (unlike Codex) that selects a
# markdown agent def from `.opencode/agents/` (project tier) or, via the
# session-start bootstrap, the plugin's `opencode-agents/`. Every call pins the
# model with -m "${OPENCODE_MODEL:-openrouter/z-ai/glm-5.4}" — OPENCODE_MODEL is
# the roster override hook; the shipped default is the OpenRouter GLM 5.4
# (D-023, OC-04 PASS 2026-09-11; preloaded in models.dev, no provider entry
# needed).
#
# Structured capture (probe OC-03): `--format json` streams SSE-style events
# (message.updated carries the message role via properties.info; message.part.updated
# carries a TextPart with the assistant's text; session.error carries failures —
# the opencode SDK event union). The assistant reply is the concatenation of its
# non-synthetic TextPart.text values; a python3 parser extracts it into
# OUTPUT_FILE (no literal backticks in the heredoc). On any parse failure the
# raw stream is preserved so nothing is lost.
#
# NEVER --auto: the lanes do not need it, and without it a call no rule allows
# is refused instead of approved (D-033). An explicit deny holds with and without
# it (OC-06, OC-06b on 1.19.6, 2026-12-31; the last matching rule wins, and the
# earlier FAIL rows came from a probe that put "*": "allow" after its deny).
# Defense-in-depth: every run also exports
# OPENCODE_PERMISSION (the same deny set as templates/.opencode/opencode.json —
# rm -rf, git push, sudo) unless the caller set its own. A reviewer
# is read-only twice: _OPENCODE_PERMISSION_READ and the agent definition's
# permission map (opencode-agents/reviewer.md); builder confinement is the lease worktree + _adapter_env
# allowlist (R35), never opencode.json denies.
#
# Effort (probe OC-05, unproven): a non-empty effort maps to --variant <effort>
# (provider-specific reasoning effort). Best-effort — if the first attempt fails
# with the variant set, the single KTD-9 retry drops it.
#
# Failure taxonomy (KTD-9): reuses _classify_invoke_failure exactly like the
# other helpers, plus two deterministic preflights of its own (missing binary;
# OpenRouter provider not connected) so a call that cannot succeed fails fast
# with the exact fix instead of a retry-storm.
#
# Shipped OPENCODE_PERMISSION deny set — mirrors templates/.opencode/opencode.json
# (D-033 defense-in-depth; the adapter stays off --auto regardless). The
# patterns are prefix globs on the command string, so the common bypass
# spellings are enumerated (rm -fr / -Rf / -r, `command sudo`, `doas`,
# `git -c … push`, `git -C … push`); a pattern set can never be complete —
# the enforced boundary stays the lease worktree + the no-push git config.
_OPENCODE_PERMISSION_DEFAULT='{"bash":{"*":"allow","rm -rf*":"deny","rm -fr*":"deny","rm -Rf*":"deny","rm -fR*":"deny","rm -r *":"deny","rm -R *":"deny","git push*":"deny","git -c * push*":"deny","git -C * push*":"deny","sudo*":"deny","command sudo*":"deny","doas *":"deny"}}'

# What a reviewer or analyst run gets instead. The agent's own permission map is
# not enough: given an agent it does not know, or one of mode "subagent",
# `opencode run --agent` prints one line and runs its default agent, which may
# edit files and run commands (OC-10; the shipped reviewer did until 4.4.1).
_OPENCODE_PERMISSION_READ='{"edit":"deny","bash":"deny","webfetch":"deny"}'

# OpenCode V2 guard (D-049). V2 (npm @opencode/cli, 2026-09-11) ships the same
# `opencode` binary but does not read OPENCODE_PERMISSION, so the deny set above
# would be silently dropped, and it defaults to a shared per-user background
# service that ignores the caller's env -i environment. Until the V2 port lands
# (deferred — its own sprint), every OpenCode entry point refuses a V2 binary:
# invoke_opencode, the lease opencode) arm (scripts/lib/lease.sh), and at-setup's
# enrollment preflight (roster_enroll_member). The fix is the V1 pin below —
# never the npm package `opencode2`, a third-party decoy.
_OPENCODE_V1_PIN='npm i -g opencode-ai@1'

# _opencode_v2_check [binary] — returns 0 only when the binary is confirmed V1.
# Sets _OPENCODE_VERSION to the first x.y[.z] token of `<binary> --version`
# (15 s, fail-closed timeout wrapper) and _OPENCODE_CHECK to v1 | v2 |
# unreadable. Fail-closed (D-049): a V2 major AND a version that cannot be read
# (timeout, crash, unexpected output) both return 1, because an unconfirmed
# binary may be V2, and V2 would run without the deny set.
_OPENCODE_VERSION=""
_OPENCODE_CHECK=""
_opencode_v2_check() {
  local BIN=${1:-opencode} MAJOR=""
  _OPENCODE_VERSION=$(_run_with_timeout 15 "$BIN" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -1 || true)
  MAJOR=${_OPENCODE_VERSION%%.*}
  case "$MAJOR" in
    ''|*[!0-9]*) _OPENCODE_CHECK="unreadable"; return 1 ;;
  esac
  if [ "$MAJOR" -ge 2 ]; then
    _OPENCODE_CHECK="v2"; return 1
  fi
  _OPENCODE_CHECK="v1"
  return 0
}

# _opencode_v2_reason — the one explanation of the refusal (version, why, the
# V1 pin); every entry point words its own prefix and next step around it.
_opencode_v2_reason() {
  if [ "$_OPENCODE_CHECK" = unreadable ]; then
    echo "OpenCode version could not be read (\`opencode --version\` timed out, failed, or printed no x.y version) — refused because Triforge cannot confirm V1, and V2 does not read OPENCODE_PERMISSION (Triforge's deny set would be silently dropped; D-049). Fix: make \`opencode --version\` print a 1.x version; if it is V2, pin OpenCode V1: ${_OPENCODE_V1_PIN}."
    return 0
  fi
  echo "OpenCode V2 detected (\`opencode --version\` = ${_OPENCODE_VERSION:-2.x}) — unsupported: V2 does not read OPENCODE_PERMISSION (Triforge's deny set would be silently dropped) and runs a shared background service outside the env -i boundary (D-049). Fix: pin OpenCode V1: ${_OPENCODE_V1_PIN}; \`@opencode/cli\` and Homebrew Core track V2 (the V2 port is deferred)."
}

# _opencode_v2_refusal <caller> — the dispatch-time refusal (stderr + OUTPUT_FILE
# for invoke_opencode, <out> for the lease arm).
_opencode_v2_refusal() {
  echo "${1:-opencode}: ERROR $(_opencode_v2_reason) No retry (deterministic)."
}

# _oc_extract_text <raw-stream-file> <output-file> — extract the assistant's final
# text from a opencode JSON event stream (`opencode run --format json`) into <output-file>; exits nonzero (writing nothing)
# when no text is found so the caller can preserve the raw stream. Shared by
# the foreground invoke_* helper and the lease lane (lease_dispatch), whose
# builders answer in the same stream shape — the typed `Status:` report
# (KTD11) is only parseable from the extracted prose.
_oc_extract_text() {
  OC_RAW="$1" OC_OUT="$2" python3 -c "${_PY_PRELUDE}"'
import json, os, sys
raw = open(os.environ["OC_RAW"], "r", errors="replace").read()

def iter_events(text):
    text = text.strip()
    if not text:
        return
    try:
        obj = json.loads(text)
        if isinstance(obj, list):
            for e in obj:
                yield e
            return
        if isinstance(obj, dict):
            yield obj
            return
    except Exception:
        pass
    ok = False
    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            yield json.loads(line)
            ok = True
        except Exception:
            continue
    if ok:
        return
    dec = json.JSONDecoder()
    i, n = 0, len(text)
    while i < n:
        while i < n and text[i] not in "{[":
            i += 1
        if i >= n:
            break
        try:
            val, end = dec.raw_decode(text, i)
            yield val
            i = end
        except Exception:
            i += 1

roles = {}
parts = {}
order = 0
for ev in iter_events(raw):
    if not isinstance(ev, dict):
        continue
    props = ev.get("properties") if isinstance(ev.get("properties"), dict) else ev
    info = props.get("info") if isinstance(props, dict) else None
    if isinstance(info, dict) and info.get("id") is not None:
        roles[info.get("id")] = info.get("role")
    part = props.get("part") if isinstance(props, dict) else None
    if not isinstance(part, dict) and ev.get("type") == "text" and "text" in ev:
        part = ev
    if isinstance(part, dict) and part.get("type") == "text" and isinstance(part.get("text"), str):
        pid = part.get("id") or ("_%d" % order)
        prev = parts.get(pid)
        o = prev[0] if prev else order
        parts[pid] = (o, part.get("text"), part.get("messageID"), bool(part.get("synthetic")))
        if not prev:
            order += 1

def collect(pred):
    return "".join(t for (_, t, mid, syn) in
                   sorted(parts.values(), key=lambda x: x[0]) if pred(mid, syn))

text = collect(lambda mid, syn: roles.get(mid) == "assistant" and not syn)
if not text.strip():
    text = collect(lambda mid, syn: roles.get(mid) == "assistant")
if not text.strip():
    text = collect(lambda mid, syn: not syn)
if not text.strip():
    text = collect(lambda mid, syn: True)

if not text.strip():
    sys.stderr.write("no assistant text part found in opencode JSON stream\n")
    sys.exit(3)

with open(os.environ["OC_OUT"], "w") as f:
    f.write(text.strip() + "\n")
' 2>/dev/null
}



# invoke_opencode <agent-name> <prompt> [output-file] [timeout-seconds] [effort]
invoke_opencode() {
  local AGENT_NAME=$1
  local PROMPT=$2
  local OUTPUT_FILE=${3:-"${TMPDIR:-/tmp}/opencode_output_$$_$(date +%s).txt"}
  local TIMEOUT=${4:-600}
  local EFFORT=${5:-${OPENCODE_EFFORT:-}}
  local MODEL="${OPENCODE_MODEL:-openrouter/z-ai/glm-5.4}"
  local MODE="" EXIT_CODE=0
  local RAW="${OUTPUT_FILE}.raw"
  local OC_PERM="${OPENCODE_PERMISSION:-$_OPENCODE_PERMISSION_DEFAULT}"
  # A reviewer or analyst reads only, whatever the caller's environment sets and
  # whichever agent OpenCode ends up running
  case "$AGENT_NAME" in reviewer|analyst) OC_PERM=$_OPENCODE_PERMISSION_READ ;; esac

  INVOKE_FAILURE_CLASS="none"
  _INVOKE_FAILURE_REASON=""

  # Deterministic preflight 1 (KTD-9): a missing binary can never succeed on
  # retry — fail fast with the exact fix instead of burning a timeout window.
  if ! command -v opencode >/dev/null 2>&1; then
    echo "invoke_opencode: ERROR \`opencode\` (OpenCode CLI) not found on PATH — cannot invoke agent '${AGENT_NAME}'. Fix: install it (curl -fsSL https://opencode.ai/install | bash). No retry (deterministic)." >&2
    # Write the guidance to OUTPUT_FILE too: a caller (e.g. a review fan-out)
    # that only reads the file must not mistake an empty file for "no findings"
    # (the exact trap AGENTS.md warns about).
    echo "invoke_opencode: opencode CLI not on PATH — install: curl -fsSL https://opencode.ai/install | bash" > "$OUTPUT_FILE" 2>/dev/null || true
    INVOKE_FAILURE_CLASS="deterministic"
    _INVOKE_FAILURE_REASON="binary-missing"
    return 127
  fi

  # Deterministic preflight 1b (KTD-9, D-049): an OpenCode V2 binary, or one
  # whose version can't be read, would run without the deny set (or might) —
  # refuse before any model call. Same shape as the auth
  # preflight: deterministic class, rc 1, guidance in OUTPUT_FILE too.
  if ! _opencode_v2_check opencode; then
    _opencode_v2_refusal invoke_opencode >&2
    _opencode_v2_refusal invoke_opencode > "$OUTPUT_FILE" 2>/dev/null || true
    INVOKE_FAILURE_CLASS="deterministic"
    if [ "$_OPENCODE_CHECK" = unreadable ]; then
      _INVOKE_FAILURE_REASON="unreadable-version"
    else
      _INVOKE_FAILURE_REASON="unsupported-version"
    fi
    return 1
  fi

  # Deterministic preflight 2 (KTD-9): an openrouter/* model needs a connected
  # OpenRouter provider — either OPENROUTER_API_KEY, or a credential from
  # `opencode auth login`. Probes OC-02/OC-04: the call fails hard when it is
  # not connected, and that failure is deterministic. Detect it up front
  # (mirrors roster_member_auth) and fail fast with the exact fix rather than
  # running + retrying a call we know cannot succeed. Only openrouter is
  # preflighted (its fix string is known); a working override
  # (OPENCODE_MODEL=<connected-provider>/<model>) skips this entirely.
  case "$MODEL" in
    openrouter/*)
      if [ -z "${OPENROUTER_API_KEY:-}" ] && ! _run_with_timeout 15 opencode auth list 2>/dev/null | grep -qi 'openrouter'; then
        echo "invoke_opencode: ERROR agent='${AGENT_NAME}' model='${MODEL}' — the OpenRouter provider is not connected (no OPENROUTER_API_KEY, and \`opencode auth list\` does not name it). Fix: set OPENROUTER_API_KEY or run: opencode auth login. No retry (deterministic)." >&2
        # Guidance to OUTPUT_FILE too (see binary-missing note above) so a
        # captured-only caller does not read the empty file as "no findings".
        echo "invoke_opencode: OpenRouter provider not connected for model '${MODEL}' — set OPENROUTER_API_KEY or run: opencode auth login" > "$OUTPUT_FILE" 2>/dev/null || true
        INVOKE_FAILURE_CLASS="deterministic"
        _INVOKE_FAILURE_REASON="auth"
        return 1
      fi
      ;;
  esac

  # Agent resolution: project .opencode/agents/<name>.md first, then the plugin
  # opencode-agents/<name>.md -> --agent <name>; else raw with a warning naming
  # the available agents. An empty AGENT_NAME is a deliberate raw run (used by
  # the READY plumbing probe and lease_dispatch's direct builder command).
  local BASE=(env "OPENCODE_PERMISSION=${OC_PERM}" opencode run --format json -m "$MODEL")
  local CMD=("${BASE[@]}")
  if [ -n "$AGENT_NAME" ] && { [ -f ".opencode/agents/${AGENT_NAME}.md" ] || { [ -f "${_TRIFORGE_PLUGIN_ROOT}/opencode-agents/${AGENT_NAME}.md" ]; }; }; then
    CMD+=(--agent "$AGENT_NAME")
    MODE="agent"
  elif [ -n "$AGENT_NAME" ]; then
    local AVAILABLE
    AVAILABLE=$(_list_opencode_agents | paste -sd, - 2>/dev/null || echo "")
    echo "invoke_opencode: WARNING agent '${AGENT_NAME}' not found in .opencode/agents/ or plugin opencode-agents/; falling through to raw prompt (no agent applied). Available agents: ${AVAILABLE:-<none>}" >&2
    MODE="raw"
  else
    MODE="raw"
  fi

  # Effort -> --variant (OC-05 best-effort); first attempt only.
  local ATTEMPT=("${CMD[@]}")
  [ -n "$EFFORT" ] && ATTEMPT+=(--variant "$EFFORT")

  echo "invoke_opencode: agent=${AGENT_NAME:-<none>} mode=${MODE} model=${MODEL} effort=${EFFORT:-none}" >&2

  # No --auto, ever (D-033).
  _run_with_timeout "${TIMEOUT}" "${_HOST_SCRUB[@]}" "${ATTEMPT[@]}" "$PROMPT" > "$RAW" 2>&1 || EXIT_CODE=$?

  if [ "$EXIT_CODE" -ne 0 ]; then
    _classify_invoke_failure "$EXIT_CODE" "$RAW"
    # OpenCode surfaces an OpenRouter provider/auth failure as a
    # ProviderAuthError / session.error in the JSON stream (or a plain
    # "provider not found") that the shared classifier cannot recognize —
    # promote those to deterministic auth so we do not retry a doomed call.
    if [ "$INVOKE_FAILURE_CLASS" = "retryable" ] && grep -qiE 'provider not found|ProviderAuthError|OPENROUTER_API_KEY|no such provider' "$RAW" 2>/dev/null; then
      INVOKE_FAILURE_CLASS="deterministic"
      _INVOKE_FAILURE_REASON="auth"
    fi
    case "$INVOKE_FAILURE_CLASS" in
      deterministic)
        case "$_INVOKE_FAILURE_REASON" in
          auth)
            echo "invoke_opencode: agent=${AGENT_NAME} exit=${EXIT_CODE} auth failure — the OpenRouter provider is not connected. Fix: set OPENROUTER_API_KEY or run: opencode auth login. No retry (deterministic)." >&2
            ;;
          binary-missing)
            echo "invoke_opencode: agent=${AGENT_NAME} exit=${EXIT_CODE} — \`opencode\` disappeared from PATH mid-run. Fix: install it (curl -fsSL https://opencode.ai/install | bash). No retry (deterministic)." >&2
            ;;
          *)
            echo "invoke_opencode: agent=${AGENT_NAME} exit=${EXIT_CODE} deterministic failure (${_INVOKE_FAILURE_REASON:-see error above}). No retry." >&2
            ;;
        esac
        cp "$RAW" "$OUTPUT_FILE" 2>/dev/null || true
        rm -f "$RAW"
        return "$EXIT_CODE"
        ;;
      timeout)
        echo "invoke_opencode: agent=${AGENT_NAME} timed out after ${TIMEOUT}s (exit=${EXIT_CODE}). Requeue policy belongs to the caller (lease layer), not this helper." >&2
        cp "$RAW" "$OUTPUT_FILE" 2>/dev/null || true
        rm -f "$RAW"
        return "$EXIT_CODE"
        ;;
      retryable)
        # Single retry: raw prompt, no --agent, and — per OC-05 — no --variant.
        echo "invoke_opencode: agent=${AGENT_NAME} exit=${EXIT_CODE} (retryable), retrying once with raw prompt${EFFORT:+ (dropping --variant ${EFFORT})}" >&2
        EXIT_CODE=0
        _run_with_timeout "${TIMEOUT}" "${_HOST_SCRUB[@]}" "${BASE[@]}" "$PROMPT" > "${RAW}.retry" 2>&1 || EXIT_CODE=$?
        if [ "$EXIT_CODE" -eq 0 ]; then
          mv "${RAW}.retry" "$RAW"
          INVOKE_FAILURE_CLASS="none"
        else
          _classify_invoke_failure "$EXIT_CODE" "${RAW}.retry"
          echo "invoke_opencode: agent=${AGENT_NAME} retry also failed, exit=${EXIT_CODE} class=${INVOKE_FAILURE_CLASS}" >&2
          cp "${RAW}.retry" "$OUTPUT_FILE" 2>/dev/null || true
          rm -f "$RAW" "${RAW}.retry"
          return "$EXIT_CODE"
        fi
        ;;
    esac
  fi

  # Structured capture (success path): extract the assistant's final text from
  # the JSON event stream into OUTPUT_FILE. Parser keeps the latest text per
  # part id (message.part.updated carries the full part text as it grows),
  # concatenates the assistant's non-synthetic text parts in order, and exits
  # nonzero when it finds none — in which case the raw stream is preserved.
  if _oc_extract_text "$RAW" "$OUTPUT_FILE"; then
    :
  else
    echo "invoke_opencode: WARNING could not extract assistant text from opencode JSON stream — preserving raw stream in ${OUTPUT_FILE}" >&2
    cp "$RAW" "$OUTPUT_FILE" 2>/dev/null || true
  fi
  rm -f "$RAW" "${RAW}.retry"
  return $EXIT_CODE
}

# List known OpenCode agent names: project .opencode/agents/ plus the plugin
# opencode-agents/ templates (basename without .md), deduped.
_list_opencode_agents() {
  {
    if [ -d ".opencode/agents" ]; then
      for f in .opencode/agents/*.md; do
        [ -f "$f" ] && basename "$f" .md
      done 2>/dev/null
    fi
    if [ -d "${_TRIFORGE_PLUGIN_ROOT}/opencode-agents" ]; then
      for f in "${_TRIFORGE_PLUGIN_ROOT}/opencode-agents"/*.md; do
        [ -f "$f" ] && basename "$f" .md
      done 2>/dev/null
    fi
  } | sort -u
}
