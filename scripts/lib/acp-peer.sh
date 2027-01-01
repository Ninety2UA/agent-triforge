#!/bin/bash
# scripts/lib/acp-peer.sh: one review by another provider's model over the Agent Client Protocol (ACP). It starts acpx
# and the CLI's adapter through npx, sends one prompt, and reads the JSON stream for the outcome, the answer and the
# model that served it.
#
# A program, not a library: scripts/lib/acp.sh runs it with /bin/bash (3.2 and later), because the shell that loads
# the library may be zsh and the copied block below is bash.
#
#   acp-peer.sh check   <route> <repository>
#   acp-peer.sh prepare <route> <run-dir> <repository> [<asker>]
#   acp-peer.sh run     <route> <run-dir> <repository> <model> <effort> <seconds> [<asker>]
#   acp-peer.sh start   <adapter|-> <run-dir> <acpx argument>...
#
# check looks at acpx's config files, jq, Node, npx and the CLI and starts nothing. prepare also fetches the packages
# and prints their versions. run does one turn. start runs inside npx's environment (run and prepare call it).
# <asker> is the process that waits for the result: when it is gone, prepare and run stop what they started, remove
# <run-dir> and end with 98.
#
# <run-dir> is private, made by acp.sh, and holds prompt.md, and per route: codex.args (the permission profile, one
# argument per NUL), rules.json (claude, antigravity, opencode), tools (claude), agent.md (antigravity). This program
# adds work/ (npx's start folder and the peer's working folder: its own package.json and an empty git repository), the
# launchers, versions.json, stream.jsonl (and first.jsonl, first.log for a try that was repeated), stderr.log, and at
# the end answer.txt, denied.txt, record.json and outcome. outcome comes last: a run that leaves none was cut off and
# counts as sent.
#
# The block between the two acpx transport markers, and the parts of the run loop named below, come from Compound
# Engineering (MIT); see NOTICES.md. The block stays byte for byte as it is there: what Triforge does differently is
# a function of the same name defined after it.
set -uo pipefail
_TRIFORGE_SCRIPTS_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || exit 1
# shellcheck source=scripts/lib/common.sh
. "$_TRIFORGE_SCRIPTS_DIR/lib/common.sh" || exit 1   # _PY_PRELUDE, _READ_REGULAR_PY, _peer_dir_drop

log() { printf 'acp-peer: %s\n' "$*" >&2; }

# The CLI that a route runs, as acp.sh names it. The block below expects these two and log from its caller.
route_available() {
  case "$1" in
    codex|claude|opencode) command -v "$1" >/dev/null 2>&1 ;;
    antigravity) command -v agy >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
route_model() { printf '%s' "${PEER_MODEL:-auto}"; }

# Source: EveryInc/compound-engineering-plugin, commit 195be44f321edb746afe28c95407f4f1748d2c59, file
# skills/ce-code-review/scripts/cross-model-adversarial-review.sh. SELF-32 compares the digest of the block.
# --- acpx transport (keep byte-identical across migrated peer workers) -----
# Every route reaches its agent through acpx, which speaks the Agent Client
# Protocol and prints the JSON-RPC stream, so one parser covers every CLI.
# The calling worker supplies route_available, route_model, and log.
ACPX_VERSION="0.27.4"
# 0.18.0 fixes approve-reads allowing ambiguous destructive permission requests.
ACPX_MIN_VERSION="0.18.0"
ACPX_UNAVAILABLE=""   # pre-egress reason; ACPX_SCOPE says whether every route shares it
ACPX_SCOPE=""
ACPX_NPM_REFRESH=false

acpx_package_spec() {
  printf 'acpx@>=%s <=%s' "$ACPX_MIN_VERSION" "$ACPX_VERSION"
}

acpx_agent() {   # <route> -> acpx built-in agent name
  case "$1" in
    codex) printf 'codex' ;;
    claude) printf 'claude' ;;
    grok-cli) printf 'grok-build' ;;
    grok-cursor|cursor|composer) printf 'cursor' ;;
    opencode) printf 'opencode' ;;
    antigravity) printf 'antigravity' ;;
    pi) printf 'pi' ;;
    *) return 1 ;;
  esac
}

# Prefer the agy CLI's built-in `agy acp` server; fall back to the standalone
# agy_acp_server.par archive (plus its localharness_external helper) only when
# `agy` is absent and `agy_acp_server.par` is installed.
acpx_antigravity_legacy() {
  ! command -v agy >/dev/null 2>&1 && command -v agy_acp_server.par >/dev/null 2>&1
}

acpx_antigravity_helper() {
  local runtime
  if [ -n "${ANTIGRAVITY_HARNESS_PATH:-}" ]; then printf '%s' "$ANTIGRAVITY_HARNESS_PATH"; return 0; fi
  runtime="$(command -v agy_acp_server.par 2>/dev/null)" || return 1
  printf '%s/localharness_external' "$(dirname "$runtime")"
}

# Private GEMINI_HOME per Antigravity run so the user's global Gemini/Antigravity
# settings and skills are not loaded. Real HOME stays intact for npm's cache and
# the macOS keychain login. File-backed logins are copied in at 0600 (never
# symlinked, so concurrent refreshes cannot clobber the user's home):
# antigravity-acp/acp_token.json for legacy agy_acp_server.par, and
# antigravity-cli/{antigravity-oauth-token,cache/acp-auth-state.json} for agy.
acpx_antigravity_home() {   # <private-dir> -> GEMINI_HOME path
  local src="${GEMINI_HOME:-${HOME:-}/.gemini}"
  local home="$1/gemini-home"
  (umask 077; mkdir -p "$home/antigravity-acp") || return 1
  printf '{"auth":{"type":"oauth-personal"}}\n' > "$home/antigravity-acp/settings.json" || return 1
  if [ -f "$src/antigravity-acp/acp_token.json" ]; then
    (umask 077; cp "$src/antigravity-acp/acp_token.json" "$home/antigravity-acp/acp_token.json") || return 1
  fi
  if [ -f "$src/antigravity-cli/antigravity-oauth-token" ]; then
    (umask 077; mkdir -p "$home/antigravity-cli" && cp "$src/antigravity-cli/antigravity-oauth-token" "$home/antigravity-cli/antigravity-oauth-token") || return 1
  fi
  if [ -f "$src/antigravity-cli/cache/acp-auth-state.json" ]; then
    (umask 077; mkdir -p "$home/antigravity-cli/cache" && cp "$src/antigravity-cli/cache/acp-auth-state.json" "$home/antigravity-cli/cache/acp-auth-state.json") || return 1
  fi
  printf '%s' "$home"
}

# Wrapper for acpx `--agent <path>` so native `agy acp` receives `--gemini-dir`
# without whitespace-splitting hazards and strips `--uid=*` if passed.
acpx_agy_wrapper() {   # <private-dir> <gemini-home> -> wrapper path
  local real wrapper="$1/agy-acp"
  real="$(command -v agy)" || return 1
  {
    printf '#!/bin/sh\nn=$#\nwhile [ "$n" -gt 0 ]; do\n  a=$1; shift\n  case "$a" in --uid=*) ;; *) set -- "$@" "$a" ;; esac\n  n=$((n - 1))\ndone\n'
    printf 'exec %s acp --gemini-dir %s "$@"\n' "$(printf '%q' "$real")" "$(printf '%q' "$2")"
  } > "$wrapper" && chmod 700 "$wrapper" || return 1
  printf '%s' "$wrapper"
}

acpx_unavailable() {   # <shared|route> <reason>
  ACPX_SCOPE="$1"; ACPX_UNAVAILABLE="$2"
  return 1
}

# acpx lets ~/.acpx/config.json and <cwd>/.acpxrc.json replace a built-in
# agent's launch command; a route that would run something else is skipped.
# opencode launches the installed CLI by path, which no config entry overrides.
acpx_config_guard() {   # <route> <cwd>
  local agent file
  [ "$1" = opencode ] && return 0
  [ "$1" = antigravity ] && ! acpx_antigravity_legacy && return 0
  agent="$(acpx_agent "$1")" || return 1
  for file in "${HOME:-}/.acpx/config.json" "$2/.acpxrc.json"; do
    [ -e "$file" ] || continue
    if ! jq -e --arg a "$agent" '(.agents // {}) | keys | map(ascii_downcase) | index($a) == null' "$file" >/dev/null 2>&1; then
      acpx_unavailable route "$file overrides or cannot be checked for the '$agent' agent launch"
      return 1
    fi
  done
}

acpx_preflight() {   # <route> <cwd>; nothing is sent to a provider here
  local v major minor
  ACPX_UNAVAILABLE=""; ACPX_SCOPE=""
  command -v node >/dev/null 2>&1 || { acpx_unavailable shared "node not found; acpx needs Node 22.13 or newer"; return 1; }
  v="$(node -p 'process.versions.node' 2>/dev/null)"
  major="${v%%.*}"; minor="${v#*.}"; minor="${minor%%.*}"
  case "$major$minor" in ''|*[!0-9]*) acpx_unavailable shared "cannot read the Node version; acpx needs Node 22.13 or newer"; return 1 ;; esac
  if [ "$major" -lt 22 ] || { [ "$major" -eq 22 ] && [ "$minor" -lt 13 ]; }; then
    acpx_unavailable shared "Node $v is too old; acpx needs Node 22.13 or newer"
    return 1
  fi
  command -v npx >/dev/null 2>&1 || { acpx_unavailable shared "npx not found; acpx runs through npx"; return 1; }
  if [ "$1" = antigravity ]; then
    case "$(uname -s 2>/dev/null)" in
      MINGW*|MSYS*|CYGWIN*) acpx_unavailable route "the Antigravity route is not yet supported on native Windows"; return 1 ;;
    esac
    route_available "$1" || { acpx_unavailable route "Antigravity's ACP runtime (agy CLI or agy_acp_server.par) is not on PATH (run ce-setup for install links)"; return 1; }
    if acpx_antigravity_legacy; then
      [ -x "$(acpx_antigravity_helper)" ] || { acpx_unavailable route "Antigravity's localharness_external helper is not beside agy_acp_server.par or at ANTIGRAVITY_HARNESS_PATH; install both from the same release (run ce-setup for the link)"; return 1; }
    fi
  fi
  route_available "$1" || { acpx_unavailable route "the agent CLI for route '$1' is not installed"; return 1; }
  if [ "$1" = opencode ]; then
    case "$(uname -s 2>/dev/null)" in
      MINGW*|MSYS*|CYGWIN*) acpx_unavailable route "opencode launches through acpx's raw --agent command, which acpx rejects on native Windows"; return 1 ;;
    esac
  fi
  if [ "$1" = pi ]; then
    case "$(uname -s 2>/dev/null)" in
      MINGW*|MSYS*|CYGWIN*) acpx_unavailable route "pi launches through a POSIX sh wrapper, which pi-acp cannot start on native Windows"; return 1 ;;
    esac
  fi
  acpx_config_guard "$1" "$2"
}

# Claude's ACP adapter always loads project settings, so the launch goes
# through a wrapper that adds --safe-mode.
acpx_claude_wrapper() {   # <private-dir> -> wrapper path
  local real wrapper="$1/claude-safe-mode"
  real="$(command -v claude)" || return 1
  printf '#!/bin/sh\nexec %s --safe-mode "$@"\n' "$(printf '%q' "$real")" > "$wrapper" && chmod 700 "$wrapper" || return 1
  printf '%s' "$wrapper"
}

# Pi runs its tools without ACP permission requests, so acpx's permission flags
# do not bound it. pi-acp (0.0.33+) launches PI_ACP_PI_COMMAND instead of the pi
# on PATH; this wrapper ignores project-local Pi files and adds the worker's
# tool limits.
acpx_pi_wrapper() {   # <private-dir> [pi-arg...] -> wrapper path
  local real wrapper="$1/pi-launch" args="" arg
  shift
  real="$(command -v pi)" || return 1
  for arg in --no-approve "$@"; do args="$args $(printf '%q' "$arg")"; done
  printf '#!/bin/sh\nexec %s%s "$@"\n' "$(printf '%q' "$real")" "$args" > "$wrapper" && chmod 700 "$wrapper" || return 1
  printf '%s' "$wrapper"
}

acpx_npm_failure_reason() {
  if grep -qE 'No matching version found for .* with a date before ' "$1" 2>/dev/null; then
    printf '%s' "npm could not resolve $(acpx_package_spec) or a dependency before its date cutoff; check min-release-age/before policy or wait for the cooldown"
  else
    grep -m1 '^npm error' "$1" 2>/dev/null
  fi
}

# ETARGET is ambiguous: refresh metadata once while preserving npm's date policy.
# npm ignores prefer_online while prefer_offline is set, so refresh disables it.
acpx_npm_resolution_retryable() {   # <stderr-log> <stream-log>
  [ "$ACPX_NPM_REFRESH" = true ] && return 1
  grep -qE 'ETARGET|notarget|No matching version found' "$1" "$2" 2>/dev/null
}

# The codex and claude adapters are pointed at the installed CLIs so the pin
# bounds the transport version, not which models the agent can serve.
acpx_base_argv() {   # <route> <cwd> <mcp-config> <timeout-secs> <claude-wrapper> <gemini-home> <pi-wrapper>
  printf '%s\0' env
  # An ambient Google API key or cloud project would bill it instead of the
  # Antigravity subscription. env takes -u only before its first assignment.
  case "$1" in
    antigravity) printf '%s\0' -u GEMINI_API_KEY -u GOOGLE_API_KEY -u GOOGLE_APPLICATION_CREDENTIALS \
      -u GOOGLE_CLOUD_PROJECT -u GOOGLE_CLOUD_LOCATION -u GOOGLE_GENAI_USE_VERTEXAI -u AGY_LLM_GATEWAY_URL ;;
  esac
  if [ "$ACPX_NPM_REFRESH" = true ]; then
    printf '%s\0' npm_config_prefer_offline=false npm_config_fetch_retries=0 npm_config_prefer_online=true
  else
    printf '%s\0' npm_config_prefer_offline=true npm_config_fetch_retries=0
  fi
  case "$1" in
    # codex-acp ignores app-server CLI flags.
    codex) printf '%s\0' "CODEX_PATH=$(command -v codex)" 'CODEX_CONFIG={"features":{"plugins":false}}' ;;
    claude) printf '%s\0' "CLAUDE_CODE_EXECUTABLE=$5" ;;
    antigravity)
      printf '%s\0' "GEMINI_HOME=$6"
      if acpx_antigravity_legacy; then
        printf '%s\0' "ANTIGRAVITY_HARNESS_PATH=$(acpx_antigravity_helper)"
      fi ;;
    pi) printf '%s\0' "PI_ACP_PI_COMMAND=$7" ;;
  esac
  # Explicit --package avoids npx reusing a global binary that violates npm age policy.
  # npx also exports npm_config_package, which breaks the nested npx acpx uses
  # to launch the codex adapter when npm is not beside node (exit 127).
  printf '%s\0' npx -y --package "$(acpx_package_spec)" -- env -u npm_config_package acpx --cwd "$2" --format json --mcp-config "$3" --timeout "$4"
}

acpx_agent_argv() {   # <route> [<agy-wrapper>]
  # The preflight refuses opencode when it is not installed; the bare name keeps
  # --emit-adapter output readable on a machine without it.
  if [ "$1" = opencode ]; then printf '%s\0' --agent "$(command -v opencode || printf opencode) acp" exec
  elif [ "$1" = antigravity ] && ! acpx_antigravity_legacy; then printf '%s\0' --agent "${2:-<agy-acp-wrapper>}" exec
  else printf '%s\0' "$(acpx_agent "$1")" exec; fi
}

# The run's outcome is the result of its own session/prompt request, matched by
# id because --model adds a session/set_model request before the prompt.
acpx_outcome() {   # <stream-log> -> end_turn | <other stopReason> | error | incomplete | not-sent
  local id outcome
  id="$(jq -R 'fromjson? | select(.method == "session/prompt") | .id' "$1" 2>/dev/null | tail -1)"
  [ -n "$id" ] || { printf 'not-sent'; return 0; }
  outcome="$(jq -rR --argjson id "$id" 'fromjson? | select(.method == null and .id == $id) | if .error then "error" else (.result.stopReason // "error") end' "$1" 2>/dev/null | tail -1)"
  printf '%s' "${outcome:-incomplete}"
}

# Antigravity holds session/new open while it waits for a browser sign-in it
# will never get, so a run without a usable login would otherwise sit out the
# whole idle cap. Nothing has been sent while the session is pending.
ACPX_SESSION_START_SECS="${CROSS_MODEL_SESSION_START_SECS:-60}"
acpx_session_state() {   # <stream-log> -> starting | pending | open
  local id
  jq -eR 'fromjson? | select(.result.protocolVersion? != null)' "$1" >/dev/null 2>&1 || { printf 'starting'; return 0; }
  id="$(jq -R 'fromjson? | select(.method == "session/new") | .id' "$1" 2>/dev/null | tail -1)"
  if [ -n "$id" ] && jq -eR --argjson id "$id" 'fromjson? | select(.method == null and .id == $id)' "$1" >/dev/null 2>&1; then
    printf 'open'
  else
    printf 'pending'
  fi
}

acpx_text() {   # <stream-log> <outfile>: the agent's reply text
  jq -jR 'fromjson? | select(.method == "session/update" and .params.update.sessionUpdate == "agent_message_chunk") | .params.update.content.text // empty' "$1" > "$2" 2>/dev/null
}

# Model ids the adapter reports in the prompt result's _meta, or from
# configOptions[id=model].currentValue on native `agy acp` (which omits `_meta`
# and reports token totals in `result.usage`). Both are adapter-reported
# assertions, not cryptographic proof.
acpx_served_models() {   # <stream-log> [<route>] -> "<model> <tokens>" lines
  [ -s "$1" ] || return 0
  local meta
  meta="$(jq -rR 'fromjson? | select(.result.stopReason?) | .result._meta // {} |
    ((.quota.model_usage // [])[] | "\(.model) \(.token_count.totalTokens // 0)"),
    (.modelId // empty | "\(.) 0")' "$1" 2>/dev/null)" || true
  if [ -n "$meta" ]; then
    printf '%s\n' "$meta"
    return 0
  fi
  jq -Rrn --arg route "${2:-}" '
    [inputs | fromjson?] as $events |
    ($events | map(select(.result.stopReason?)) | last) as $end |
    if $end == null then empty
    elif ($route == "antigravity" or ($route == "" and ($events | any(.result.agentInfo.name? == "Antigravity ACP Server")))) then
      ([ $events[] |
         ((.result.configOptions? // []), (.params.update.configOptions? // []))[] |
         select(.id? == "model" and (.currentValue? | type) == "string" and (.currentValue | length) > 0) |
         .currentValue
       ] | last) as $m |
      if $m != null then "\($m) \($end.result.usage.totalTokens? // 0)" else empty end
    else empty end' "$1" 2>/dev/null || true
}

acpx_antigravity_signin_reason() {
  if acpx_antigravity_legacy; then
    printf 'transport unavailable (pre-egress, route): Antigravity is waiting for a Google sign-in; the agy CLI'\''s sign-in does not carry over, so sign the ACP runtime in once: put {"auth":{"type":"oauth-personal"}} in %s/antigravity-acp/settings.json, run npx -y --package '\''%s'\'' -- acpx antigravity exec ok in a terminal and finish the browser sign-in, then retry' "${GEMINI_HOME:-~/.gemini}" "$(acpx_package_spec)"
  else
    printf 'transport unavailable (pre-egress, route): Antigravity is waiting for a Google sign-in; run `agy login` (or `agy acp` once in an interactive terminal to finish the browser sign-in), then retry'
  fi
}

# Choose the single pre-egress fallback model when Antigravity reports that
# M_ANTIGRAVITY (gemini-4-neon) is not advertised. Keeps M_ANTIGRAVITY_FALLBACK
# whenever the runtime advertises it (or reports no list), and otherwise picks
# the highest-tier advertised non-orchestrator gemini-* model.
acpx_antigravity_fallback_model() {   # <stream-log> <preferred-fallback>
  local preferred="$2" chosen=""
  if [ -s "$1" ]; then
    chosen="$(jq -Rrn --arg pref "$preferred" '
      [inputs | fromjson?] as $events |
      ([
        ($events[] | ((.result.configOptions? // []), (.params.update.configOptions? // []))[] |
          select(.id? == "model") | (.options? // [])[] | .value? // empty),
        ($events[] | .error.message? // empty |
          capture("Available models:\\s*(?<list>[^\\n]+)")? | .list | sub("\\.\\s*$"; "") |
          split(",")[] | gsub("^\\s+|\\s+$"; ""))
      ] | map(select((type == "string") and startswith("gemini-"))) | unique) as $avail |
      if ($avail | length) == 0 or ($avail | index($pref)) != null then $pref
      else
        (["gemini-4-neon", "gemini-4-carbon", "gemini-helium", "gemini-4-hydrogen"] |
          map(select(. as $m | ($avail | index($m)) != null)) | first) //
        ($avail | map(select(contains("orchestrator") | not)) | first) //
        ($avail | first) // $pref
      end' "$1" 2>/dev/null)" || chosen=""
  fi
  printf '%s' "${chosen:-$preferred}"
}

# Bounded failure evidence from the stream. The stream echoes the outbound
# prompt, so only error messages and the stop reason are read from it.
acpx_failure_evidence() {   # <stream-log>
  local evidence
  evidence="$(jq -rR 'fromjson? | (.error.message? // empty), (.result.stopReason? // empty | select(. != "end_turn") | "stopReason=" + .)' "$1" 2>/dev/null | tr '\n' ' ')"
  evidence="${evidence% }"
  [ "${#evidence}" -gt 300 ] && evidence="${evidence:0:147} ... ${evidence: -147}"
  printf '%s' "$evidence"
}

# codex-acp streams a provider rejection (such as a model the account may not
# use) as reply text and still ends the turn with end_turn, so only the reply
# carries it. Bounded inside jq so a long reply never enters a bash string.
acpx_reply_evidence() {   # <stream-log>
  jq -nrR '[inputs | fromjson? | select(.method == "session/update" and .params.update.sessionUpdate == "agent_message_chunk") | .params.update.content.text // empty]
    | join("") | gsub("\\s+"; " ") | ltrimstr(" ") | rtrimstr(" ")
    | if length > 300 then .[0:147] + " ... " + .[-147:] else . end' "$1" 2>/dev/null
}

# The ids --model accepts. acpx reads the model config option first and the older
# availableModels list only without it; Antigravity suffixes the latter with an effort.
acpx_advertised_models() {   # <stream-log>
  jq -nrR '[inputs | fromjson? | .result] as $r
    | [$r[] | .configOptions[]? | select(.id == "model") | .options[]? | .value? // empty] as $accepted
    | (if ($accepted | length) > 0 then $accepted else [$r[] | .models.availableModels[]?.modelId] end)
    | map(sub("\\[.*$"; ""))
    | reduce .[] as $m ([]; if any(.[]; . == $m) then . else . + [$m] end)
    | join(", ") | if length > 300 then .[0:296] + " ..." else . end' "$1" 2>/dev/null
}

# Exit 5 is acpx's permission refusal. Paired with stopReason cancelled, the
# refusal ended the turn. Exit 5 with end_turn means the turn finished. A
# cancelled turn with any other exit is an interrupt.
acpx_permission_cancel_reason() {   # <stream-log> <exit-code>
  [ "$(acpx_outcome "$1")" = cancelled ] && [ "$2" = 5 ] || return 0
  printf '%s' "permission request cancelled the turn"
}

acpx_node_startup_line() {   # <stderr-log>
  local line=""
  line="$(grep -m1 -E '^Error ' "$1" 2>/dev/null)"
  [ -n "$line" ] || line="$(grep -m1 -E '^node:' "$1" 2>/dev/null)"
  printf '%s' "$line"
}
# --- end acpx transport -----------------------------------------------------

# --- what Triforge does differently ------------------------------------------

# acpx: the floor is the block's ACPX_MIN_VERSION, the ceiling is the newest release scripts/acpx-contract.sh --all
# passed on. An adapter's range ends where the live rows (ACP-01, ACP-02) passed.
ACPX_VERSION="0.28.0"
CODEX_ACP_RANGE=">=2.14.1 <=2.18.0"
CLAUDE_ACP_RANGE=">=0.100.0 <=0.120.1"

peer_adapter() {   # <route> -> the adapter's package name, nothing for a CLI that speaks ACP itself
  case "$1" in
    codex) printf '@agentclientprotocol/codex-acp' ;;
    claude) printf '@agentclientprotocol/claude-agent-acp' ;;
  esac
}
peer_adapter_spec() {   # <route>
  case "$1" in
    codex) printf '%s@%s' "$(peer_adapter codex)" "$CODEX_ACP_RANGE" ;;
    claude) printf '%s@%s' "$(peer_adapter claude)" "$CLAUDE_ACP_RANGE" ;;
  esac
}

# A word for a /bin/sh launcher, in single quotes.
peer_quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

PEER_REFUSED=false

# Refused on every route: an acpx config file, the user's or the repository's, with a setting a review does not accept,
# or one that cannot be read. Python reads it, so that a host without jq or Node gets the same answer.
acpx_config_guard() {   # <route> <repository>
  local agent file
  agent="$(acpx_agent "$1")" || return 1
  for file in "${HOME:-}/.acpx/config.json" "$2/.acpxrc.json"; do
    [ -e "$file" ] || [ -L "$file" ] || continue
    if ! python3 -I -c "${_READ_REGULAR_PY}"'
import json, re
path, agent = sys.argv[1:]
def no(what):
    raise ValueError(what)
raw = read_regular(path) if os.stat(path).st_size < 1048577 else no("too long")
d = json.loads(raw.decode("utf-8"), parse_constant=no)
names = [re.sub(r"^[\s\ufeff]+|[\s\ufeff]+$", "", k).lower() for k in (d.get("agents") or {}).keys()]
sys.exit(1 if agent in names or d.get("auth") or d.get("mcpServers") else 0)' "$file" "$agent" >/dev/null 2>&1; then
      PEER_REFUSED=true
      acpx_unavailable route "$file holds a setting a review over ACP does not accept (an agents entry for '$agent', auth or mcpServers), or cannot be read. Remove that setting, or set transport = \"direct\" under [peers] in ops/roster.toml"
      return 1
    fi
  done
}

# npm names no date when a release-age policy leaves a package no version at all.
acpx_npm_failure_reason() {   # <stderr-log>
  if grep -qE 'No matching version found for .* with a date before |No versions available for ' "$1" 2>/dev/null; then
    printf '%s' "npm could not resolve $(acpx_package_spec) or a dependency before its date cutoff; check min-release-age/before policy or wait for the cooldown"
  else
    grep -m1 '^npm error' "$1" 2>/dev/null
  fi
}

# The reply is the text of the agent's last message. An agent that says what it does before it answers sends that as
# a message of its own. A last message without an id is what came after the last one with an id.
acpx_text() {   # <stream-log> <outfile>
  jq -njR '[inputs | fromjson? | select(.method == "session/update" and .params.update.sessionUpdate == "agent_message_chunk") | .params.update] as $c
    | ($c | last | .messageId?) as $id
    | (if $id != null then [$c[] | select(.messageId == $id)]
       else $c[(([$c | to_entries[] | select(.value.messageId != null) | .key] | last) // -1) + 1:] end)[]
    | .content.text // empty' "$1" > "$2" 2>/dev/null
}

# Claude Code without the project's and the user's settings, with the tools of the read lane in place of the ones the
# adapter asks for, which are all of them, and with that lane's deny rules last, so they win. The adapter also asks
# `claude auth` through this launcher whether there is a sign-in, and that command takes none of these options.
# CLAUDE_CODE_DISABLE_ATTACHMENTS: an @path in the reviewed text attaches nothing.
acpx_claude_wrapper() {   # <private-dir> -> wrapper path
  local real wrapper="$1/claude-review"
  real="$(command -v claude)" && [ -s "$1/tools" ] || return 1
  {
    cat <<'EOF'
#!/bin/sh
n=$# drop=""
while [ "$n" -gt 0 ]; do
  a=$1; shift; n=$((n - 1))
  case "$a" in
    --tools) drop=1; continue ;;
    --tools=*) drop=""; continue ;;
    -*) drop="" ;;
    *) [ -z "$drop" ] || continue ;;
  esac
  set -- "$@" "$a"
done
EOF
    printf '[ "$1" != auth ] || exec %s --safe-mode "$@"\n' "$(peer_quote "$real")"
    printf 'CLAUDE_CODE_DISABLE_ATTACHMENTS=1 exec %s --safe-mode "$@" --tools=%s --settings %s\n' "$(peer_quote "$real")" \
      "$(peer_quote "$(cat "$1/tools")")" "$(peer_quote "$(cat "$1/rules.json")")"
  } > "$wrapper" && chmod 700 "$wrapper" || return 1
  printf '%s' "$wrapper"
}

# Codex with the read-only permission profile acp.sh wrote, which mode=permission-profile:<name> selects.
peer_codex_wrapper() {   # <private-dir> -> wrapper path
  local real wrapper="$1/codex-review" args="" arg
  real="$(command -v codex)" || return 1
  while IFS= read -r -d '' arg; do args="$args $(peer_quote "$arg")"; done < "$1/codex.args"
  [ -n "$args" ] || return 1
  printf '#!/bin/sh\nexec %s%s "$@" --disable plugins\n' "$(peer_quote "$real")" "$args" > "$wrapper" && chmod 700 "$wrapper" || return 1
  printf '%s' "$wrapper"
}

# A private settings folder for Antigravity: the rules, and the reviewer as an agent of a plugin, which gives the
# session that agent's tools and no other (acpx_agy_wrapper names it). Nothing of the sign-in is copied: on Linux it is
# two files, and the folder holds links to them, which agy reads in place; on macOS it is in the keychain. An agy that
# does not know GEMINI_HOME keeps them in ~/.gemini all the same.
acpx_antigravity_home() {   # <private-dir> -> GEMINI_HOME path
  local src home="$1/gemini-home" f found=""
  (umask 077; mkdir -p "$home/antigravity-cli" "$home/config/plugins/triforge-review/agents") || return 1
  cp "$1/rules.json" "$home/antigravity-cli/settings.json" || return 1
  cp "$1/agent.md" "$home/config/plugins/triforge-review/agents/triforge-review.md" || return 1
  printf '{"name":"triforge-review","version":"1.0.0","description":"The reviewer of this run"}\n' > "$home/config/plugins/triforge-review/plugin.json" || return 1
  for src in "${GEMINI_HOME:-${HOME:-}/.gemini}" "${HOME:-}/.gemini"; do
    for f in antigravity-oauth-token antigravity-oauth-token-unified antigravity-oauth-token-unified-session; do
      [ -f "$src/antigravity-cli/$f" ] || continue
      ln -s "$src/antigravity-cli/$f" "$home/antigravity-cli/$f" || return 1
      found=1
    done
    [ -z "$found" ] || break
  done
  printf '%s' "$home"
}
# agy's ACP server, without the --uid= that acpx may pass it.
acpx_agy_wrapper() {   # <private-dir> <gemini-home> -> wrapper path
  local real wrapper="$1/agy-review"
  real="$(command -v agy)" || return 1
  {
    printf '#!/bin/sh\nn=$#\nwhile [ "$n" -gt 0 ]; do\n  a=$1; shift; n=$((n - 1))\n  case "$a" in --uid=*) ;; *) set -- "$@" "$a" ;; esac\ndone\n'
    printf 'exec %s acp --gemini-dir %s --agent triforge-review "$@"\n' "$(peer_quote "$real")" "$(peer_quote "$2")"
  } > "$wrapper" && chmod 700 "$wrapper" || return 1
  printf '%s' "$wrapper"
}

# OpenCode applies the rules of the agent in use after the user's own, whatever those say, so the reviewer is an agent
# of its own (peer_argv names it). OPENCODE_PERMISSION holds the same rules for everything else OpenCode starts.
peer_opencode_agent() {   # <rules.json> -> OpenCode's config as JSON, nothing when there are no rules
  jq -c '{default_agent: "triforge-review", agent: {"triforge-review": {mode: "primary", permission: .}}}' "$1" 2>/dev/null
}

# acpx splits the command of --agent into words itself, and takes quotes.
acpx_agent_argv() {   # <route> <launcher>
  case "$1" in
    opencode) printf '%s\0' --agent "$(peer_quote "$(command -v opencode)") acp" exec ;;
    antigravity) printf '%s\0' --agent "$(peer_quote "$2")" exec ;;
    *) printf '%s\0' "$(acpx_agent "$1")" exec ;;
  esac
}

# npx gets acpx and the adapter together, and start checks that both are in one folder before acpx runs, so acpx never
# looks for the adapter anywhere else. --workspaces=false keeps npm's project to the folder it starts in.
acpx_base_argv() {   # <route> <cwd> <mcp-config> <timeout-secs> <launcher> <gemini-home>
  local adapter
  adapter="$(peer_adapter "$1")"
  printf '%s\0' env
  case "$1" in
    antigravity) printf '%s\0' -u GEMINI_API_KEY -u GOOGLE_API_KEY -u GOOGLE_APPLICATION_CREDENTIALS \
      -u GOOGLE_CLOUD_PROJECT -u GOOGLE_CLOUD_LOCATION -u GOOGLE_GENAI_USE_VERTEXAI -u AGY_LLM_GATEWAY_URL ;;
  esac
  if [ "$ACPX_NPM_REFRESH" = true ]; then
    printf '%s\0' npm_config_prefer_offline=false npm_config_fetch_retries=0 npm_config_prefer_online=true
  else
    printf '%s\0' npm_config_prefer_offline=true npm_config_fetch_retries=0
  fi
  case "$1" in
    codex) printf '%s\0' "CODEX_PATH=$5" 'CODEX_CONFIG={"features":{"plugins":false}}' ;;
    claude) printf '%s\0' "CLAUDE_CODE_EXECUTABLE=$5" ;;
    antigravity) printf '%s\0' "GEMINI_HOME=$6" ;;
    opencode) printf '%s\0' OPENCODE_DISABLE_PROJECT_CONFIG=1 "OPENCODE_PERMISSION=$(cat "$RUN/rules.json" 2>/dev/null)" \
      "OPENCODE_CONFIG_CONTENT=$(peer_opencode_agent "$RUN/rules.json")" ;;
  esac
  printf '%s\0' npx -y --workspaces=false --package "$(acpx_package_spec)"
  [ -z "$adapter" ] || printf '%s\0' --package "$(peer_adapter_spec "$1")"
  printf '%s\0' -- env -u npm_config_package -u NPM_CONFIG_PACKAGE /bin/bash "$SELF" start "${adapter:--}" "$RUN"
  [ -z "${4:-}" ] || printf '%s\0' --cwd "$2" --format json --mcp-config "$3" --timeout "$4"
}

# One command line per route. acpx approves reads and searches and refuses every other request; the launchers and
# rules above are what keeps a tool from running without a request.
peer_argv() {   # <route> <seconds>
  acpx_base_argv "$1" "$RUN/work" "$RUN/mcp.json" "$2" "$LAUNCHER" "$GEMINI_HOME_DIR"
  printf '%s\0' --approve-reads --non-interactive-permissions deny
  [ "$1" != claude ] || printf '%s\0' --max-turns 200
  [ -z "$PEER_MODEL" ] || printf '%s\0' --model "$PEER_MODEL"
  acpx_agent_argv "$1" "$LAUNCHER"
  case "$1" in
    codex) printf '%s\0' --config-option mode=permission-profile:triforge_persona
      [ -z "$PEER_EFFORT" ] || printf '%s\0' --config-option "reasoning_effort=$PEER_EFFORT" ;;
    claude) printf '%s\0' --config-option mode=default
      [ -z "$PEER_EFFORT" ] || printf '%s\0' --config-option "effort=$PEER_EFFORT" ;;
    antigravity) printf '%s\0' --config-option mode=default
      [ -z "$PEER_EFFORT" ] || printf '%s\0' --config-option "thought_level=$PEER_EFFORT" ;;
    opencode) printf '%s\0' --config-option mode=triforge-review ;;
  esac
  printf '%s\0' --file "$RUN/prompt.md"
}

peer_folders() {
  (umask 077; mkdir -p "$RUN/work") || return 1
  printf '{"private":true}\n' > "$RUN/work/package.json" && printf '{"mcpServers":[]}\n' > "$RUN/mcp.json" || return 1
  [ -e "$RUN/work/.git" ] || git init -q --template= "$RUN/work" >/dev/null 2>&1 || return 1
}

# --- one run ------------------------------------------------------------------
# peer_alive, reap and the loop in peer_run follow Compound Engineering's worker: the peer gets a process group of its
# own, which is stopped when it says nothing for too long, runs over its time, or never opens a session. Triforge also
# stops it when nobody waits for it any more (peer_asked).

IDLE_SECS=480
# A CLI may start the user's MCP servers before it opens the session. Antigravity without a sign-in is found sooner.
PEER_SESSION_SECS=180
RETRY_DELAY_SECS=5
ACTIVE_PEER_PID=""
ASKERS=""
PEER_EXIT=0
PEER_STOPPED=""

# A zombie has ended. Without ps, kill alone says it.
peer_alive() {
  kill -0 "$1" 2>/dev/null || return 1
  case "$(ps -o state= -p "$1" 2>/dev/null)" in *Z*) return 1 ;; esac
}

reap() {
  local pid="$1" i
  kill -TERM -- -"$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null || true
  for i in 1 2 3 4 5; do
    peer_alive "$pid" || break
    sleep 1
  done
  kill -KILL -- -"$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null || true
}

# The shells that wait for this review or this fetch may be stopped without a word to the processes they started. Then
# nobody reads the answer and nobody removes the folder, which holds the prompt.
peer_asked() {
  local pid
  for pid in $ASKERS; do
    peer_alive "$pid" && continue
    [ -z "$ACTIVE_PEER_PID" ] || reap "$ACTIVE_PEER_PID"
    _peer_dir_drop "$RUN"
    exit 98
  done
}

# A signal to this worker. The shells that wait may have got it too and be a moment later to go.
peer_signal() {   # <exit code>
  local i
  trap '' TERM HUP INT
  [ -z "$ACTIVE_PEER_PID" ] || reap "$ACTIVE_PEER_PID"
  ACTIVE_PEER_PID=""
  for i in 1 2 3 4 5; do peer_asked; sleep 0.2; done
  exit "$1"
}

# Two npx runs against one cold cache break each other, so one of this user fetches at a time. The command keeps the
# lock until it has ended, and one that waits here is stopped like one that fetches.
PEER_LOCK_PY="${_PY_PRELUDE}"'
import fcntl
try:
    fd = os.open(sys.argv[1], os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    fcntl.flock(fd, fcntl.LOCK_EX)
    os.set_inheritable(fd, True)
except OSError:
    pass
os.execvp(sys.argv[2], sys.argv[2:])
'

# The command on standard input, one argument per NUL, in the folder work and in a process group of its own; its
# output goes to $STREAM and $ERRLOG. Sets ACTIVE_PEER_PID.
peer_launch() {
  local cmd=() tok
  while IFS= read -r -d '' tok; do cmd+=("$tok"); done
  set -m
  ( cd "$RUN/work" && exec "${cmd[@]}" ) < /dev/null > "$STREAM" 2> "$ERRLOG" &
  ACTIVE_PEER_PID=$!
  set +m
}

peer_run() {   # <route> <seconds>; fills $STREAM and $ERRLOG, sets PEER_EXIT and PEER_STOPPED
  local pid start now size last=-1 changed opened=false state
  PEER_STOPPED=""
  rm -f "$RUN/started"
  peer_launch < <(peer_argv "$1" "$2")
  pid=$ACTIVE_PEER_PID
  start="$(date +%s)"; changed="$start"
  while peer_alive "$pid"; do
    peer_asked
    now="$(date +%s)"; size="$(wc -c < "$STREAM" 2>/dev/null || echo 0)"
    [ "$size" = "$last" ] || { last="$size"; changed="$now"; }
    if [ $(( now - start )) -ge "$2" ]; then PEER_STOPPED=timeout; reap "$pid"; break; fi
    if [ $(( now - changed )) -ge "$IDLE_SECS" ]; then PEER_STOPPED=idle; reap "$pid"; break; fi
    if [ "$opened" = false ] && [ $(( now - start )) -ge "$ACPX_SESSION_START_SECS" ]; then
      state="$(acpx_session_state "$STREAM")"
      if [ "$state" = open ]; then opened=true
      elif [ "$state" = pending ] && [ "$1" = antigravity ]; then PEER_STOPPED=no-login
      elif [ $(( now - start )) -ge "$PEER_SESSION_SECS" ]; then PEER_STOPPED=no-session; fi
      if [ -n "$PEER_STOPPED" ]; then reap "$pid"; break; fi
    fi
    sleep 1
  done
  wait "$pid" 2>/dev/null
  PEER_EXIT=$?
  reap "$pid"
  ACTIVE_PEER_PID=""
}

# 0 when the stream is whole: from its first JSON-RPC record on, every line is a JSON object. The block's readers skip
# a line they cannot read, and a skipped line may be the prompt, or a part of the answer.
peer_stream_whole() {
  jq -enR '[inputs | select(test("\\S")) | (fromjson? // null) | if type == "object" then (if .jsonrpc? == "2.0" then 2 else 1 end) else 0 end]
    | index(2) as $first | $first != null and (.[$first:] | all(. > 0))' "$STREAM" >/dev/null 2>&1
}

# What happened: end_turn, another stop reason, error, incomplete, unreadable, or not-sent. The block answers not-sent
# for any stream that shows no prompt, an empty or broken one included. Here that needs proof, since a review that
# counts as not sent may run again by another call: acpx never started, or it refused its own arguments, or the
# stream is whole and acpx either ended by itself or had no session open. An answer counts only from a whole stream.
peer_outcome() {
  local outcome
  outcome="$(acpx_outcome "$STREAM")"
  case "$outcome" in
    not-sent) [ -e "$RUN/started" ] || { printf 'not-sent'; return 0; } ;;
    end_turn) ;;
    *) printf '%s' "$outcome"; return 0 ;;
  esac
  if ! peer_stream_whole; then
    if [ "$PEER_EXIT" = 2 ] && [ -z "$PEER_STOPPED" ] && [ ! -s "$STREAM" ]; then printf 'not-sent'; else printf 'unreadable'; fi
    return 0
  fi
  if [ "$outcome" = not-sent ] && { [ -n "$PEER_STOPPED" ] || [ "$PEER_EXIT" -gt 128 ]; } && [ "$(acpx_session_state "$STREAM")" = open ]; then
    outcome=unreadable
  fi
  printf '%s' "$outcome"
}

peer_not_sent_reason() {
  local reason refused
  case "$PEER_STOPPED" in
    no-login) printf 'Antigravity is waiting for a Google sign-in: run agy once in a terminal and finish it'; return 0 ;;
    no-session) printf 'no session opened within %ss' "$PEER_SESSION_SECS"; return 0 ;;
    timeout) printf 'the time ran out before the prompt was sent'; return 0 ;;
  esac
  if [ -s "$RUN/start.err" ]; then head -c 300 "$RUN/start.err"; return 0; fi
  reason="$(acpx_npm_failure_reason "$ERRLOG")"
  [ -n "$reason" ] || reason="$(acpx_node_startup_line "$ERRLOG")"
  [ -n "$reason" ] || reason="$(acpx_npm_failure_reason "$STREAM")"
  [ -n "$reason" ] || reason="$(acpx_failure_evidence "$STREAM")"
  [ -n "$reason" ] || reason="$(grep -m1 . "$ERRLOG" 2>/dev/null)"
  refused="$(jq -nrR '[inputs | fromjson?] as $m
    | first($m[] | select(.method == "session/set_config_option") as $req
        | select(any($m[]; .method == null and .id == $req.id and .error != null))
        | "\($req.params.configId)=\($req.params.value)") // empty' "$STREAM" 2>/dev/null)"
  [ -z "$refused" ] || reason="${reason:-session option refused} (the adapter refused $refused)"
  printf '%s' "${reason:-acpx exited $PEER_EXIT before sending the prompt}" | tr '\n\t' '  ' | cut -c1-300
}

# An overload or a rate limit that the provider reports for this prompt: the error of the prompt's own request, by its
# kind or by words that name one. A bare number is not enough, and an account's used-up quota is not one.
peer_overloaded() {
  jq -nR '[inputs | fromjson? | select(type == "object")] as $m
    | ([$m[] | select(.method == "session/prompt") | .id] | last) as $id
    | ([$m[] | select($id != null and .method == null and .id == $id) | .error | objects] | last) as $e
    | $e != null and ((($e.data | objects | .errorKind) // "") == "overloaded"
        or ([$e.message, $e.data.message?, ($e.data | strings)] | map(strings) | join(" ") | ascii_downcase
          | test("overload|rate.?limit|too many requests|\\b(http|status|code|api error)[ :=]*(429|503|529)\\b") and (test("usage limit|quota|billing|credit") | not)))' \
    "$STREAM" 2>/dev/null | grep -qx true
}

# The model the adapter reports, or "unverified". Claude also reports its small helper model, so the one of the
# requested family is taken when it is there, else the one with the most tokens.
peer_served() {   # <route>
  local family="${PEER_MODEL%%\[*}" m tokens most=-1 heaviest=""
  case "$family" in fable|opus|sonnet|haiku) family="claude-$family" ;; esac
  while read -r m tokens; do
    [ -n "$m" ] || continue
    case "$m" in "$family"|"$family"-*|"$family"\[*) [ -z "$family" ] || { printf '%s' "$m"; return 0; } ;; esac
    if [ "${tokens:-0}" -gt "$most" ]; then most="${tokens:-0}"; heaviest="$m"; fi
  done < <(acpx_served_models "$STREAM" "$1")
  printf '%s' "${heaviest:-unverified}"
}

# What the peer asked for and did not get, one line each: acpx chose no option that allows it, or never answered, or a
# rule made the call fail. acpx's answer is found by the request's id and its form, because both sides count their own
# requests.
peer_denied() {
  jq -nrR --arg root "$PEER_ROOT/" '[inputs | fromjson? | select(type == "object")] as $m
    | def name: "\(.kind // "tool"): \(.title // .toolCallId // "unnamed")" | split($root) | join("") | gsub("[[:cntrl:]]"; " ") | .[0:200];
      ($m[] | select(.method == "session/request_permission") | . as $ask
        | ([$m[] | select(.method == null and .id == $ask.id and .result.outcome? != null) | .result.outcome.optionId] | last) as $chosen
        | select(any($ask.params.options[]?; .optionId == $chosen and ((.kind // "") | startswith("allow"))) | not)
        | $ask.params.toolCall | name),
      ([$m[] | select(.method == "session/update") | .params.update | select(.sessionUpdate == "tool_call" or .sessionUpdate == "tool_call_update")]
        | group_by(.toolCallId)[]
        | select(any(.[]; .status == "failed" and (.content | tostring | test("denied|not allowed|rule which prevents"; "i"))))
        | (map(.locations[0]?.path // empty) | last // "") as $at
        | {toolCallId: .[0].toolCallId, kind: (map(.kind // empty) | last), title: (map(.title // empty) | last)}
        | if $at != "" and ((.title // "") | contains($at) | not) then .title = "\(.title // "") \($at)" else . end | name)' "$STREAM" 2>/dev/null | sort -u
}

peer_finish() {   # <route> <outcome> <reason>
  local served=unverified
  : > "$RUN/answer.txt"; : > "$RUN/denied.txt"
  if [ -s "$STREAM" ]; then
    acpx_text "$STREAM" "$RUN/answer.txt"
    served="$(peer_served "$1")"
    peer_denied > "$RUN/denied.txt"
  fi
  [ -s "$RUN/versions.json" ] || printf '{}\n' > "$RUN/versions.json"
  jq -n --slurpfile v "$RUN/versions.json" --arg route "$1" --arg adapter "$(peer_adapter "$1")" --arg model "$PEER_MODEL" \
    --arg effort "$PEER_EFFORT" --arg served "$served" --arg outcome "$2" --arg reason "$3" \
    '{transport: "acp", route: $route, acpx: ($v[0].acpx // null), adapter: (if $adapter == "" then "built into the CLI" else $adapter end),
      adapter_version: ($v[0].adapter // null), model_requested: (if $model == "" then "default" else $model end),
      model_served: $served, effort_requested: (if $effort == "" then "default" else $effort end), outcome: $outcome, reason: $reason}' \
    > "$RUN/record.json" 2>/dev/null
  printf '%s\n%s\n' "$2" "$3" > "$RUN/outcome.tmp" && mv "$RUN/outcome.tmp" "$RUN/outcome"
}

peer_preflight() {   # <route> <repository>
  # first, so that a refused file is refused on a host where ACP could not start anyway
  acpx_config_guard "$1" "$2" || return 1
  command -v jq >/dev/null 2>&1 || { acpx_unavailable shared "jq not found; it reads the reviewer's answer"; return 1; }
  acpx_preflight "$1" "$2"
}

peer_unready() {   # print why, and end with 69 for a config file the guard refused, else 1
  printf '%s\n' "$ACPX_UNAVAILABLE"
  [ "$PEER_REFUSED" = true ] && exit 69
  exit 1
}

SELF="$(cd "$(dirname "$0")" && pwd -P)/$(basename "$0")"
LAUNCHER=""
GEMINI_HOME_DIR=""
PEER_MODEL=""
PEER_EFFORT=""
PEER_ROOT=""
MODE="${1:-}"
case "$MODE" in
  prepare|run)
    trap 'peer_signal 143' TERM
    trap 'peer_signal 130' INT
    trap 'peer_signal 129' HUP
    ;;
esac

case "$MODE" in
  start)
    # Inside npx's environment: the folder npx made comes first on PATH.
    RUN="$3" ADAPTER="$2"; shift 3
    BIN="$(command -v acpx)" && ROOT="$(cd "$(dirname "$BIN")/.." && pwd -P)" && [ -f "$ROOT/acpx/package.json" ] \
      || { echo "npx did not install acpx" > "$RUN/start.err"; exit 97; }
    if [ "$ADAPTER" != - ] && [ ! -f "$ROOT/$ADAPTER/package.json" ]; then
      echo "npx did not install $ADAPTER beside acpx" > "$RUN/start.err"; exit 97
    fi
    { cat "$ROOT/acpx/package.json"; [ "$ADAPTER" = - ] || cat "$ROOT/$ADAPTER/package.json"; } \
      | jq -s '{acpx: .[0].version, adapter: (.[1].version // null)}' > "$RUN/versions.json" || exit 97
    [ "$#" -gt 0 ] || exit 0
    : > "$RUN/started"
    exec acpx "$@"
    ;;
  check)
    peer_preflight "$2" "$3" || peer_unready
    exit 0
    ;;
  prepare)
    ROUTE="$2" RUN="$3" ASKERS="${5:-}"
    peer_preflight "$ROUTE" "$4" || peer_unready
    peer_folders || { echo "could not make the private working folder"; exit 1; }
    STREAM="$RUN/prepare.out" ERRLOG="$RUN/prepare.err"
    for TRY in 1 2; do
      peer_launch < <(printf '%s\0' python3 -I -c "$PEER_LOCK_PY" "${TMPDIR:-/tmp}/triforge-peer-npx.$(id -u).lock"
        acpx_base_argv "$ROUTE" "$RUN/work" "$RUN/mcp.json" "" "" "")
      while peer_alive "$ACTIVE_PEER_PID"; do peer_asked; sleep 0.2; done
      PEER_EXIT=0
      wait "$ACTIVE_PEER_PID" 2>/dev/null || PEER_EXIT=$?
      reap "$ACTIVE_PEER_PID"
      ACTIVE_PEER_PID=""
      [ "$PEER_EXIT" -ne 0 ] || break
      acpx_npm_resolution_retryable "$ERRLOG" "$STREAM" || break
      ACPX_NPM_REFRESH=true
    done
    if [ "$PEER_EXIT" -ne 0 ]; then peer_not_sent_reason; echo; exit 1; fi
    jq -r --arg a "$(peer_adapter "$ROUTE")" '"acpx \(.acpx)" + (if .adapter then ", \($a | sub("^.*/"; "")) \(.adapter)" else "" end)' "$RUN/versions.json"
    exit 0
    ;;
  run)
    ROUTE="$2" RUN="$3" PEER_ROOT="$4" PEER_MODEL="$5" PEER_EFFORT="$6" SECS="$7" ASKERS="${8:-}"
    STREAM="$RUN/stream.jsonl" ERRLOG="$RUN/stderr.log"
    : > "$STREAM"; : > "$ERRLOG"
    DEADLINE=$(( $(date +%s) + SECS ))
    if ! peer_preflight "$ROUTE" "$4"; then
      if [ "$PEER_REFUSED" = true ]; then peer_finish "$ROUTE" refused "$ACPX_UNAVAILABLE"; exit 69; fi
      peer_finish "$ROUTE" not-sent "$ACPX_UNAVAILABLE"; exit 1
    fi
    PREPARED=true
    peer_folders || PREPARED=false
    case "$ROUTE" in
      codex) LAUNCHER="$(peer_codex_wrapper "$RUN")" || PREPARED=false ;;
      claude) LAUNCHER="$(acpx_claude_wrapper "$RUN")" || PREPARED=false ;;
      antigravity) { GEMINI_HOME_DIR="$(acpx_antigravity_home "$RUN")" && LAUNCHER="$(acpx_agy_wrapper "$RUN" "$GEMINI_HOME_DIR")"; } || PREPARED=false ;;
    esac
    [ "$PREPARED" = true ] || { peer_finish "$ROUTE" not-sent "could not write the reviewer's private folder or launcher"; exit 1; }
    OVERLOADS=0 OUTCOME=not-sent PEER_STOPPED=timeout
    while :; do
      LEFT=$(( DEADLINE - $(date +%s) ))
      [ "$LEFT" -gt 0 ] || break
      peer_run "$ROUTE" "$LEFT"
      OUTCOME="$(peer_outcome)"
      if [ "$OUTCOME" = not-sent ] && acpx_npm_resolution_retryable "$ERRLOG" "$STREAM"; then
        ACPX_NPM_REFRESH=true
        log "npm could not resolve a package; one more try with fresh metadata (nothing was sent, npm's policy is unchanged)"
        continue
      fi
      if [ "$OUTCOME" = error ] && [ "$OVERLOADS" -eq 0 ] && peer_overloaded && [ $(( DEADLINE - $(date +%s) )) -gt "$RETRY_DELAY_SECS" ]; then
        OVERLOADS=1
        log "the provider is overloaded; one more try on the same route in ${RETRY_DELAY_SECS}s"
        mv "$STREAM" "$RUN/first.jsonl"; mv "$ERRLOG" "$RUN/first.log"
        sleep "$RETRY_DELAY_SECS"
        continue
      fi
      break
    done
    REASON=""
    case "$OUTCOME" in
      end_turn) ;;
      not-sent)
        REASON="$(peer_not_sent_reason)"
        # the first try did send the prompt, so the review as a whole did
        [ "$OVERLOADS" -eq 0 ] || OUTCOME=error REASON="the provider was overloaded, and the second try did not start: $REASON"
        ;;
      *)
        REASON="$(acpx_permission_cancel_reason "$STREAM" "$PEER_EXIT")"
        [ -n "$REASON" ] || REASON="$(acpx_failure_evidence "$STREAM")"
        [ "$OUTCOME" != unreadable ] || REASON="a part of the stream cannot be read, so the answer may not be whole${REASON:+ ($REASON)}"
        case "$PEER_STOPPED" in
          timeout) OUTCOME=timeout REASON="stopped after ${SECS}s" ;;
          idle) OUTCOME=timeout REASON="stopped after ${IDLE_SECS}s without a sign of life" ;;
        esac
        [ -n "$REASON" ] || REASON="acpx exited $PEER_EXIT"
        ;;
    esac
    peer_finish "$ROUTE" "$OUTCOME" "$REASON"
    peer_asked
    [ "$OUTCOME" = end_turn ] && exit 0
    exit 1
    ;;
  *)
    echo "usage: acp-peer.sh check|prepare|run|start (see the header)" >&2
    exit 64
    ;;
esac
