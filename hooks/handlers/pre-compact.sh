#!/usr/bin/env bash
# PreCompact hook: Auto-checkpoint STATE.md before context compaction
# Hook: PreCompact (fires before Claude Code compacts the context window)
# Must complete quickly — compaction waits for this hook.
#
# ON_CRASH: ALLOW — a crash must never block compaction (R14/G7): a lost
#   checkpoint is recoverable from ops/TASKS.md + ops/leases.toml, a blocked
#   compaction is not. The EXIT trap below turns any unexpected non-zero status
#   (set -e / set -u, e.g. an unwritable ops/STATE.md) into a stderr notice +
#   exit 0, and every explicit exit path (the two early `|| exit 0` guards
#   below) is `exit 0`.
# Exit codes: 0 ok · 2 hook deny (never used by Triforge handlers) · 64 usage ·
#   66 no-input · 69 unavailable · 70 internal · 80 degraded (documented only —
#   Triforge handlers always return 0).
# Hook stdout must never look like JSON: no stdout line may start with `{`
#   (Claude Code ≥ 2.1.246 rejects hook stdout that parses as JSON — D-031c).
#   Audited 2026-09-11: this handler writes ops/STATE.md and prints nothing to
#   stdout.

# Worker marker (KTD9, R34): in a lease worker or persona (TRIFORGE_LEASE_WORKER
# set by _adapter_env) this hook does nothing and prints nothing — a worker's
# CLI may load the plugin's hooks, and they must not write state into its
# worktree.
if [ -n "${TRIFORGE_LEASE_WORKER:-}" ]; then
  exit 0
fi

set -euo pipefail

_pc_on_exit() {
  local RC=$?
  [ "$RC" -eq 0 ] && return 0
  echo "pre-compact: WARNING hook crashed (rc=${RC}) — checkpoint may be incomplete; compaction continues (ON_CRASH: ALLOW)" >&2
  exit 0
}
trap _pc_on_exit EXIT

# Only checkpoint if ops/ directory exists (we're in an active sprint)
[ -d "ops" ] || exit 0

# Only checkpoint if there are active tasks
[ -f "ops/TASKS.md" ] || exit 0

TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

# Check for active tasks (lines containing [ ] or [-]).
# `grep -c` already prints 0 on zero matches; `|| true` stops set -e without
# duplicating output. Using `|| echo "0"` would produce "0\n0" on zero matches.
# `[[:space:]]` not `\s` — BSD grep treats `\s` as a literal 's' (GNU-only).
PENDING=$(grep -c '^[[:space:]]*- \[ \]' ops/TASKS.md 2>/dev/null || true)
IN_PROGRESS=$(grep -c '^[[:space:]]*- \[-\]' ops/TASKS.md 2>/dev/null || true)
DONE=$(grep -c '^[[:space:]]*- \[x\]' ops/TASKS.md 2>/dev/null || true)
BLOCKED=$(grep -c '^[[:space:]]*- \[B\]' ops/TASKS.md 2>/dev/null || true)

# Read current phase from existing STATE.md if present. The canonical format
# (written by this same script below, and by the session-continuity skill) is a
# `## Current phase` heading with the value on the NEXT non-blank line — NOT
# `## Current phase: <value>` inline. Read the first non-blank line after the
# heading, tolerating both shapes, so a mid-sprint compaction preserves the
# real phase instead of overwriting it with "unknown".
CURRENT_PHASE="unknown"
if [ -f "ops/STATE.md" ]; then
  FOUND_PHASE=$(awk '
    /^## Current phase:[[:space:]]*[^[:space:]]/ { sub(/^## Current phase:[[:space:]]*/, ""); print; exit }
    /^## Current phase[[:space:]]*$/ { grab=1; next }
    grab && NF { print; exit }
  ' ops/STATE.md 2>/dev/null || true)
  [ -n "$FOUND_PHASE" ] && CURRENT_PHASE="$FOUND_PHASE"
fi

# Write minimal checkpoint (must be fast)
# printf, not a heredoc: bash 5.1+ writes a heredoc into a pipe, and on a host
# short of pipe memory that write never returns, which hangs the hook.
printf '%s\n' "# Session state
<!-- Auto-checkpoint before context compaction: $TIMESTAMP -->

## Current phase
$CURRENT_PHASE

## Task status snapshot
- Pending: $PENDING
- In progress: $IN_PROGRESS
- Done: $DONE
- Blocked: $BLOCKED

## Next actions
1. Resume from current phase after context compaction
2. Re-read ops/TASKS.md for task details
3. Re-read ops/MEMORY.md for architectural context" > "ops/STATE.md"

# Lease snapshot (KTD-4/U9): with an active ledger, a post-compaction resume
# must reconstruct wave state from ops/leases.toml instead of restarting the
# wave. Single tolerant python3 pass — a malformed ledger reports itself in
# the snapshot rather than breaking the checkpoint (must stay fast). It runs
# from the project root, so it starts with the lines of _PY_PRELUDE
# (scripts/lib/common.sh), inline as this hook loads no helper: the working
# directory leaves sys.path before tomllib is imported (SELF-27 compares them).
if [ -f "ops/leases.toml" ]; then
  LEASE_SNAPSHOT=$(python3 -c "
import os, sys
try:
    _tf_here = os.path.realpath(os.getcwd())
except OSError:
    _tf_here = None
sys.path[:] = [_p for _p in sys.path if os.path.isabs(_p) and os.path.realpath(_p) != _tf_here]
del _tf_here
import os, stat, sys
try:
    import tomllib
except ImportError:
    try:
        import tomli as tomllib
    except ImportError:
        print('- ledger present but no TOML parser available')
        sys.exit(0)
try:
    # opened O_NONBLOCK and checked regular: a FIFO planted at the ledger fails
    # here at once instead of blocking the checkpoint (Phase 3 round 5, G3; the
    # read_regular of scripts/lib/common.sh, inline: this hook loads no helper)
    fd = os.open('ops/leases.toml', os.O_RDONLY | getattr(os, 'O_NONBLOCK', 0))
    with os.fdopen(fd, 'rb') as f:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise OSError('not a regular file')
        data = tomllib.loads(f.read().decode('utf-8'))
except Exception as exc:
    print('- ledger present but unparseable: ' + str(exc))
    sys.exit(0)
leases = data.get('lease', {})
leases = leases if isinstance(leases, dict) else {}
NON_TERMINAL = ('leased', 'building', 'review', 'orphaned', 'requeued')
counts = {}
lines = []
for t in sorted(leases):
    r = leases[t]
    if not isinstance(r, dict):
        continue
    state = str(r.get('state', '?'))
    counts[state] = counts.get(state, 0) + 1
    if state in NON_TERMINAL:
        lines.append('- ' + str(t) + ': ' + str(r.get('builder_cli', '?')) + ' — ' + state)
print('Counts: ' + (', '.join(k + '=' + str(v) for k, v in sorted(counts.items())) if counts else 'none'))
for line in lines:
    print(line)
" 2>/dev/null || true)
  if [ -n "$LEASE_SNAPSHOT" ]; then
    {
      echo ""
      echo "## Lease snapshot"
      printf '%s\n' "$LEASE_SNAPSHOT"
      echo ""
      echo "Reconstruct from ops/leases.toml on resume: lease_heartbeat_check reclaims orphans; never redo merged leases."
    } >> "ops/STATE.md"
  fi
fi

exit 0
