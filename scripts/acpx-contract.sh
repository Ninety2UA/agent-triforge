#!/usr/bin/env bash
# scripts/acpx-contract.sh: does acpx behave the way scripts/lib/acp-peer.sh needs it to? It fetches real releases of
# acpx through npx and runs the worker's own code against the stub agent in scripts/fixtures/acp-stub-agent.mjs. No
# model is called and no CLI needs to be installed or signed in.
#
#   bash scripts/acpx-contract.sh                both ends of the range acp-peer.sh names
#   bash scripts/acpx-contract.sh --newest       those, and the newest release on npm when it is past the ceiling
#   bash scripts/acpx-contract.sh --all          every release in the range; run it before the ceiling moves
#   bash scripts/acpx-contract.sh 0.26.1 ...     these releases
#
# ACPX_CONTRACT_JOBS: releases at a time (4). Needs Node 22.13 or later, npx, jq and the npm registry. Exit 0: every
# check passed; 1: one failed; 2: something it needs is missing. The cases follow Compound Engineering's contract test
# (NOTICES.md).
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
WORKER="$HERE/lib/acp-peer.sh"
STUB="$HERE/fixtures/acp-stub-agent.mjs"

case "${1:-}" in
  -h|--help) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
esac

FAILED=0
PASSED=0
is() {   # <check> <got> <want>
  if [ "$2" = "$3" ]; then
    PASSED=$((PASSED + 1))
  else
    FAILED=$((FAILED + 1))
    printf 'FAIL acpx %s: %s: got "%s", want "%s"\n' "$VERSION" "$1" "$(printf '%s' "$2" | tr '\n' ' ' | cut -c1-300)" "$3"
  fi
}
has() {   # <check> <text> <part>
  case "$2" in
    *"$3"*) PASSED=$((PASSED + 1)) ;;
    *) is "$1" "$2" "...$3..." ;;
  esac
}

# review <case> <route> <model> <effort> <seconds> [VAR=value...]: one run of the worker in a folder of its own. Sets
# RC, RUN, OUTCOME and REASON. This folder's name and the stub CLIs' hold a space, a quote and a tab: acpx and the
# launchers of /bin/sh get both
review() {
  RUN="$D/$ODD/$1"
  local route=$2 model=$3 effort=$4 secs=$5
  shift 5
  mkdir -m 700 "$RUN"
  echo "Review the subject and reply." > "$RUN/prompt.md"
  echo '{}' > "$RUN/rules.json"
  echo 'Read,Grep' > "$RUN/tools"
  echo 'agent' > "$RUN/agent.md"
  printf '%s\0' -c contract=1 > "$RUN/codex.args"
  RC=0
  env "$@" /bin/bash "$D/lib/worker.sh" run "$route" "$RUN" "$D/repo" "$model" "$effort" "$secs" > /dev/null 2> "$RUN/worker.err" || RC=$?
  OUTCOME=$(sed -n 1p "$RUN/outcome" 2>/dev/null)
  REASON=$(sed -n 2p "$RUN/outcome" 2>/dev/null)
}
# lines of the stream that a jq filter picks
stream() { jq -R "fromjson? | $1" "$RUN/stream.jsonl" 2>/dev/null; }
# what still runs of this release's folder
left() { ps -A -o command= | grep -F "$D/" | grep -v grep | grep -c . || true; }

one() {   # <version> <folder>
  VERSION=$1 D=$2
  ODD=$(printf "a b'c\td")
  local bin="$D/$ODD/bin"
  mkdir -p "$D/home" "$D/npm" "$bin" "$D/repo" "$D/lib"
  ln -s "$HERE/lib/common.sh" "$D/lib/common.sh"
  cp "$STUB" "$D/stub.mjs"
  sed -e "s/^ACPX_VERSION=.*/ACPX_VERSION=\"$VERSION\"/" -e "s/^ACPX_MIN_VERSION=.*/ACPX_MIN_VERSION=\"$VERSION\"/" "$WORKER" > "$D/lib/worker.sh"
  # The stub agent behind a filter: no-session keeps back the answer to session/new, dies ends at the prompt
  cat > "$D/shim.mjs" <<'SHIM'
import { spawn } from "node:child_process"
import { createInterface } from "node:readline"
const [stub, how] = process.argv.slice(2)
const agent = spawn(process.execPath, [stub], { stdio: ["pipe", "pipe", "inherit"] })
createInterface({ input: process.stdin }).on("line", (line) => {
  agent.stdin.write(line + "\n")
  if (how === "dies" && line.includes('"session/prompt"')) { agent.kill("SIGKILL"); process.exit(1) }
}).on("close", () => agent.stdin.end())
createInterface({ input: agent.stdout }).on("line", (line) => {
  if (!(how === "no-session" && line.includes('"result":{"sessionId"'))) process.stdout.write(line + "\n")
})
SHIM
  # opencode and agy speak ACP themselves, so the stub agent stands in for them. codex and claude are started by
  # their adapters, the real ones here; they log how they were started and end
  printf '#!/bin/sh\nexec node "%s"\n' "$D/stub.mjs" > "$bin/opencode"
  printf '#!/bin/sh\n[ -z "${CONTRACT_AGENT:-}" ] || exec node "%s" "%s" "$CONTRACT_AGENT"\nexec node "%s"\n' "$D/shim.mjs" "$D/stub.mjs" "$D/stub.mjs" > "$bin/agy"
  printf '#!/bin/sh\necho "args $*" >> "%s.args"\nps -o command= -p "$PPID" >> "%s.by"\nexit 1\n' "$D/started" "$D/started" > "$bin/codex"
  cp "$bin/codex" "$bin/claude"
  chmod +x "$bin"/*
  export HOME="$D/home" npm_config_cache="$D/npm" PATH="$bin:$PATH"
  unset npm_config_package npm_config_call GEMINI_HOME

  # the packages, in one folder, and the two names acpx must know
  local out title
  mkdir -m 700 "$D/fetch"
  out=$(/bin/bash "$D/lib/worker.sh" prepare codex "$D/fetch" "$D/repo" 2>&1)
  has "prepare fetches acpx and the Codex adapter" "$out" "acpx $VERSION, codex-acp "
  case "$out" in "acpx $VERSION"*) ;; *) printf 'FAIL acpx %s: nothing else was run\n' "$VERSION"; return 1 ;; esac
  out=$(cd "$D/home" && npx -y --package "acpx@$VERSION" -- env -u npm_config_package acpx --help 2>/dev/null)
  for title in codex claude; do
    is "the built-in agent $title" "$(printf '%s\n' "$out" | grep -cE "^  $title( |\$)")" 1
  done

  review answer opencode "" "" 60
  is "an answer: outcome" "$RC $OUTCOME" "0 end_turn"
  is "an answer: text" "$(cat "$RUN/answer.txt")" "stub reply"
  is "an answer: no MCP server" "$(stream 'select(.method == "session/new") | .params.mcpServers' | jq -c .)" "[]"
  is "an answer: the folder it starts in" "$(stream 'select(.method == "session/new") | .params.cwd' | jq -r .)" "$RUN/work"
  is "an answer: the record" "$(jq -r '"\(.acpx) \(.outcome) \(.model_served)"' "$RUN/record.json")" "$VERSION end_turn unverified"

  review options antigravity stub-model-b high 60 ACP_STUB_MODE=models
  is "model and session options: outcome" "$RC $OUTCOME" "0 end_turn"
  is "model and session options: what the agent got" \
    "$(stream 'select(.method == "session/set_model" or .method == "session/set_config_option") | .params | "\(.modelId // (.configId + "=" + .value))"' | jq -r . | sort | paste -sd' ' -)" \
    "mode=default stub-model-b thought_level=high"

  review model antigravity stub-model-z "" 60 ACP_STUB_MODE=models
  is "a model the agent does not offer: nothing sent" "$RC $OUTCOME" "1 not-sent"
  has "a model the agent does not offer: reason" "$REASON" "stub-model-a, stub-model-b"

  # an option the agent refuses ends the run before the prompt
  mkdir -m 700 "$D/refused"
  echo x > "$D/refused/prompt.md"
  printf '#!/bin/sh\nexec node "%s" refuse-effort\n' "$D/stub.mjs" > "$D/refused/agent"
  chmod +x "$D/refused/agent"
  (cd "$D/refused" && npx -y --package "acpx@$VERSION" -- env -u npm_config_package acpx --cwd "$D/refused" --format json --timeout 20 --approve-reads \
    --non-interactive-permissions deny --max-turns 200 --agent "$D/refused/agent" exec --config-option mode=x --config-option reasoning_effort=high \
    --file "$D/refused/prompt.md") > "$D/refused/stream.jsonl" 2>/dev/null
  is "a refused option: exit" "$([ $? -ne 0 ] && echo failed)" failed
  sed '/^SELF=/,$d' "$D/lib/worker.sh" > "$D/lib/functions.sh"
  is "a refused option: nothing sent" "$(/bin/bash -c '. "$1"; acpx_outcome "$2"' x "$D/lib/functions.sh" "$D/refused/stream.jsonl")" not-sent
  is "a refused option: the agent was asked and said no" \
    "$(jq -nrR '[inputs | fromjson? | select(type == "object")] as $m | $m[] | select(.method == "session/set_config_option" and .params.configId == "reasoning_effort") | .id as $i
      | $m[] | select(.method == null and .id == $i) | .error.code' "$D/refused/stream.jsonl" 2>/dev/null)" -32602

  review edit opencode "" "" 60 ACP_STUB_MODE=permission
  is "an edit is refused and the turn goes on" "$RC $OUTCOME $(cat "$RUN/denied.txt")" "0 end_turn edit: Edit stub.txt"
  is "an edit is refused: what the agent got" "$(stream 'select(.method == null) | .result.outcome.optionId // empty' | jq -r .)" reject
  for title in "Truncate: build.log" "Delete README.md" "Run cat > output.txt"; do
    review "unclear-${title%%[ :]*}" opencode "" "" 60 ACP_STUB_MODE=permission-no-kind "ACP_STUB_PERMISSION_TITLE=$title"
    is "a request without a kind is refused: $title" "$(stream 'select(.method == null) | .result.outcome.optionId // empty' | jq -r .)" reject
  done

  review error opencode "" "" 60 ACP_STUB_MODE=error
  is "an agent's error" "$RC $OUTCOME" "1 error"
  has "an agent's error: reason" "$REASON" "stub agent failure"

  review late opencode "" "" 8 ACP_STUB_MODE=hang
  is "out of time" "$RC $OUTCOME" "1 timeout"
  review pending antigravity "" "" 60 CONTRACT_AGENT=no-session CROSS_MODEL_SESSION_START_SECS=6
  is "a session that never opens: nothing sent" "$RC $OUTCOME" "1 not-sent"
  has "a session that never opens: reason" "$REASON" "waiting for a Google sign-in"
  review gone antigravity "" "" 60 CONTRACT_AGENT=dies
  is "an agent that ends at the prompt: it was sent" "$RC $([ "$OUTCOME" = not-sent ] && echo not-sent || echo sent)" "1 sent"
  is "nothing left running" "$(left)" 0

  # a signal to the worker ends acpx and the agent, and leaves no outcome
  RUN="$D/signal"
  mkdir -m 700 "$RUN"
  echo x > "$RUN/prompt.md"; echo '{}' > "$RUN/rules.json"
  ACP_STUB_MODE=hang /bin/bash "$D/lib/worker.sh" run opencode "$RUN" "$D/repo" "" "" 60 > /dev/null 2>&1 &
  local pid=$! i=0
  while [ "$i" -lt 60 ] && ! grep -q '"session/prompt"' "$RUN/stream.jsonl" 2>/dev/null; do sleep 0.5; i=$((i + 1)); done
  kill -TERM "$pid"
  RC=0; wait "$pid" || RC=$?
  is "a signal" "$RC $([ -e "$RUN/outcome" ] && echo outcome || echo none) $(left)" "143 none 0"

  # acpx starts the adapter that was fetched with it, and the adapter starts the launcher the worker wrote
  for title in codex claude; do
    : > "$D/started.args"; : > "$D/started.by"
    review "adapter-$title" "$title" "" "" 60
    is "the $title adapter: nothing sent" "$OUTCOME" not-sent
    has "the $title adapter: fetched with acpx" "$(sed -n 1p "$D/started.by")" "$(cd "$D/npm" && pwd -P)/_npx/"
    case "$title" in
      codex) has "the $title adapter: launcher" "$(sed -n 1p "$D/started.args")" "args -c contract=1 " ;;
      claude) has "the $title adapter: launcher" "$(sed -n 1p "$D/started.args")" "args --safe-mode "
        is "the $title adapter: the tools the session gets" "$(grep -oE -- '--tools[= ][^ ]*' "$D/started.args" | paste -sd, -)" "--tools=Read,Grep" ;;
    esac
  done
  is "nothing left running at the end" "$(left)" 0
  echo "acpx $VERSION: $PASSED checks passed, $FAILED failed"
  [ "$FAILED" -eq 0 ]
}

if [ "${1:-}" = --one ]; then one "$2" "$3"; exit $?; fi

for TOOL in node npx npm jq; do
  command -v "$TOOL" > /dev/null 2>&1 || { echo "acpx-contract: $TOOL is not on PATH" >&2; exit 2; }
done
FLOOR=$(sed -n 's/^ACPX_MIN_VERSION="\(.*\)"$/\1/p' "$WORKER" | head -1)
CEILING=$(sed -n 's/^ACPX_VERSION="\(.*\)"$/\1/p' "$WORKER" | tail -1)
# <a> <= <b>, as version numbers
upto() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | head -1)" = "$1" ]; }
NEWEST=""
case "${1:-}" in
  "") LIST="$FLOOR $CEILING" ;;
  --newest)
    LIST="$FLOOR $CEILING"
    NEWEST=$(npm view acpx version) || { echo "acpx-contract: npm does not answer" >&2; exit 2; }
    upto "$NEWEST" "$CEILING" || LIST="$LIST $NEWEST"
    ;;
  --all)
    LIST=""
    for V in $(npm view acpx versions --json | jq -r '.[]' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$'); do
      if upto "$FLOOR" "$V" && upto "$V" "$CEILING"; then LIST="$LIST $V"; fi
    done
    [ -n "$LIST" ] || { echo "acpx-contract: npm lists no release between $FLOOR and $CEILING" >&2; exit 2; }
    ;;
  -*) echo "acpx-contract: unknown option $1 (see --help)" >&2; exit 2 ;;
  *) LIST="$*" ;;
esac

T=$(mktemp -d "${TMPDIR:-/tmp}/acpx-contract.XXXXXX") || exit 2
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
echo "acpx-contract: Node $(node -p process.versions.node), acpx $(printf '%s' "$LIST" | tr -s ' ' | sed 's/^ //; s/ /, /g')"
RUNNING=0
for V in $LIST; do
  /bin/bash "$HERE/acpx-contract.sh" --one "$V" "$T/$V" > "$T/$V.log" 2>&1 &
  RUNNING=$((RUNNING + 1))
  if [ "$RUNNING" -ge "${ACPX_CONTRACT_JOBS:-4}" ]; then wait; RUNNING=0; fi
done
wait
RC=0
for V in $LIST; do
  cat "$T/$V.log"
  grep -q "^acpx $V: [0-9]* checks passed, 0 failed$" "$T/$V.log" || RC=1
done
if [ "$RC" -eq 0 ] && [ -n "$NEWEST" ] && ! upto "$NEWEST" "$CEILING"; then
  echo "acpx-contract: acpx $NEWEST is past the ceiling $CEILING and passes, so the ceiling can move (run --all and the live rows first)"
fi
exit "$RC"
