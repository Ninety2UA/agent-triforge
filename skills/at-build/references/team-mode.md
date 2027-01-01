# Agent-team mode (5 or more tasks, cross-dependent work, or `--team`)

1. Start the `team-lead` persona. Its manifest class is `agent-team`: under a lead whose `agent_teams` capability is set (Claude Code), the harness spawns it as a teammate, the one native spawn left and labeled unenforced (the Claude reference); under any other lead the lead takes the role itself (the Codex reference).
2. Team-lead reads `ops/TASKS.md` and groups the tasks into waves.
3. Team-lead assigns each task to a builder resolved from `ops/roster.toml`, dispatched under a lease, and pins a non-author reviewer per task.
4. Builders run confined in worktrees; the team-lead injects context and does all merges on the main tree (KTD-3).
5. Teammates can dispatch the external lanes for specific reviews or tests (replace `<scope>` with actual paths):

   ```bash
   set -euo pipefail
   ROOT=$(bash "$SKILL_DIR/scripts/locate-triforge.sh") || exit $?; source "$ROOT/scripts/invoke-external.sh"

   AGY_OUT="${TMPDIR:-/tmp}/antigravity_build_$$_$(date +%s).txt"
   TEST_OUT="${TMPDIR:-/tmp}/tests_build_$$_$(date +%s).txt"

   # Architecture review for build scope, by another provider's model (over ACP
   # where it can). rc 40: [peers] review = "off", so the block below gives it to
   # the architecture-strategist persona, which runs on the lead's own CLI.
   peer_review antigravity analyst "architecture-reviewer" \
     "Review <scope> for architecture. Return the whole review as your final response: the lead saves that response as ops/REVIEW_ANTIGRAVITY.md. Do not write a file and do not run a command." \
     "$AGY_OUT" 600 "${AGY_MODEL:-}" &
   AGY_PID=$!

   # Test writing for build scope, by the roster's tester role. rc 40: Claude Code
   # holds it, so spawn the sub-agent the DISPATCH_ROLE_CLAUDE line names.
   dispatch_role tester "test_writer" \
     "Write tests for <scope>." \
     "$TEST_OUT" 600 &
   TEST_PID=$!

   # Per-PID wait so a silent failure doesn't leave downstream agents staring at
   # an empty file and calling it "no findings".
   AGY_RC=0; TEST_RC=0
   wait $AGY_PID || AGY_RC=$?
   wait $TEST_PID || TEST_RC=$?
   if [ $AGY_RC -eq 40 ]; then
     AGY_RC=0
     echo "Review scope: <scope>" > "${AGY_OUT}.scope"
     dispatch_persona architecture-strategist "${AGY_OUT}.scope" "$AGY_OUT" --cli "$(resolve_lead | cut -f1)" \
       --brief "Review the files in the scope for architecture." || AGY_RC=$?
     echo "none (reviews by other providers are off; the lead's own CLI ran architecture-strategist)" > "${AGY_OUT}.transport"
   fi
   if [ $AGY_RC -ne 0 ] || { [ $TEST_RC -ne 0 ] && [ $TEST_RC -ne 40 ]; }; then
     echo "build: helper failed — antigravity=$AGY_RC tester=$TEST_RC" >&2
     echo "build: last stderr in $AGY_OUT / $TEST_OUT" >&2
     exit 1
   fi

   # Promotion guard (KTD2/D-032): promote output that is non-empty prose AND whose
   # status sidecar, where there is one, reads SUCCESS (a denied/empty run leaves
   # the file empty and returns non-zero — nothing is promoted, AE2). The header
   # (peer_header) says how the review was reached, by which model, and what was
   # denied, so a degraded run is attributable in the promoted file.
   if [ ! -f "ops/REVIEW_ANTIGRAVITY.md" ] && [ -s "$AGY_OUT" ] && { [ ! -f "${AGY_OUT}.status" ] || [ "$(cat "${AGY_OUT}.status")" = "SUCCESS" ]; }; then
     {
       echo "<!-- captured from architecture-reviewer output; $(peer_header "$AGY_OUT") -->"
       _scrub < "$AGY_OUT"
     } > ops/REVIEW_ANTIGRAVITY.md
   fi
   ```

   `$SKILL_DIR` is the directory this skill was loaded from (SKILL.md explains it); a teammate working elsewhere uses that same path, never one relative to its working directory.
6. Quality gates: tests and lint must pass, and a pinned non-author reviewer must approve, before a task merges (self-review refused, AE3).
7. The `integration-verifier` persona runs between waves against the integration branch, judging the build, test and lint output captured in the lead's checkout (the call, and its verdict read through `persona_verdict`, are in sub-agent mode); after the last wave, the lead promotes to the main branch once, honoring the `[promotion]` gate.
