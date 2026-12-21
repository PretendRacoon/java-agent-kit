#!/usr/bin/env bash
# java-agent-kit: Stop / SubagentStop hook, the build gate.
#
# When Claude finishes a turn after editing Java or build files, run the project's real
# compile+test command. If it fails, block the stop and hand Claude the trimmed failure output.
#
# Safeguards:
#   - runs only if java-post-edit.sh marked this session dirty (no Java edits -> no build)
#   - at most JAVA_KIT_GATE_MAX_BLOCKS blocks (default 3) within 30 minutes, then it lets go
#   - build timeouts, a missing build tool, or a missing jq never block Claude; they only warn you
#
# Knobs (environment): JAVA_KIT_GATE=0 turns it off; JAVA_KIT_GATE_MODE=compile only compiles;
# JAVA_KIT_GATE_TIMEOUT (seconds, default 480); JAVA_KIT_VERIFY_CMD overrides the command;
# JAVA_KIT_BUILD_DIR points at a sub-directory that holds the build.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/java-project.sh
. "$HERE/lib/java-project.sh"

[ "${JAVA_KIT_GATE:-1}" = "0" ] && exit 0

INPUT="$(cat)"
if ! jk_have_jq; then
  jk_warn_once "nojq-gate" "java-agent-kit: jq is not installed, so the build gate is OFF. Install it: brew install jq (macOS), apt install jq (Linux), scoop install jq (Windows)."
  exit 0
fi

SESSION="$(printf '%s' "$INPUT" | "$JK_JQ" -r '.session_id // "nosession"' 2>/dev/null)"
KEY="$(jk_session_key "$SESSION")"
STATE="$(jk_state_dir)"
DIRTY="$STATE/$KEY.dirty"
BLOCKS="$STATE/$KEY.blocks"

[ -f "$DIRTY" ] || exit 0   # nothing Java-related changed since the last green run

jk_detect
jk_commands
if [ ! -d "$JK_DIR" ]; then
  rm -f "$DIRTY"
  jk_warn "java-agent-kit: build gate skipped, build directory '$JK_DIR' does not exist (check JAVA_KIT_BUILD_DIR)."
  exit 0
fi
if [ "$JK_BUILD" = "none" ] && [ -z "${JAVA_KIT_VERIFY_CMD:-}" ]; then
  rm -f "$DIRTY"
  jk_warn "java-agent-kit: build gate skipped, no pom.xml or Gradle build found under $JK_ROOT. Set JAVA_KIT_BUILD_DIR (for example backend) or JAVA_KIT_VERIFY_CMD."
  exit 0
fi

MAX="${JAVA_KIT_GATE_MAX_BLOCKS:-3}"
TIMEOUT="${JAVA_KIT_GATE_TIMEOUT:-480}"
NOW="$(date +%s)"

if [ "$(jk_count_recent "$BLOCKS" $((NOW - 1800)))" -ge "$MAX" ]; then
  rm -f "$BLOCKS" "$DIRTY"
  jk_warn "java-agent-kit: the build is still failing after $MAX attempts. Letting Claude stop so it cannot loop. Run '$JK_VERIFY_STR' yourself to see the failure."
  exit 0
fi

if [ "${JAVA_KIT_GATE_MODE:-test}" = "compile" ]; then
  CMD_STR="$JK_COMPILE_STR"; RUN=("${JK_COMPILE[@]}")
else
  CMD_STR="$JK_VERIFY_STR"; RUN=("${JK_VERIFY[@]}")
fi

OUT="$(mktemp "${TMPDIR:-/tmp}/jk-gate.XXXXXX" 2>/dev/null)" || exit 0
( cd "$JK_DIR" && jk_run_timeout "$TIMEOUT" "$OUT" "${RUN[@]}" )
RC=$?

case "$RC" in
  0)
    rm -f "$DIRTY" "$BLOCKS" "$OUT"
    exit 0;;
  124)
    rm -f "$DIRTY" "$OUT"
    jk_warn "java-agent-kit: '$CMD_STR' timed out after ${TIMEOUT}s, so the gate was skipped. Raise JAVA_KIT_GATE_TIMEOUT, set JAVA_KIT_GATE_MODE=compile, or point JAVA_KIT_VERIFY_CMD at a faster command."
    exit 0;;
  126|127)
    rm -f "$DIRTY" "$OUT"
    jk_warn "java-agent-kit: could not run '$CMD_STR' (exit $RC), so the gate was skipped. Is the build tool installed and on PATH?"
    exit 0;;
esac

echo "$NOW" >> "$BLOCKS"
N="$(jk_count_recent "$BLOCKS" $((NOW - 1800)))"
SUMMARY="$(jk_summarize "$OUT" "$JK_BUILD")"
rm -f "$OUT"

REASON="java-agent-kit build gate: \`$CMD_STR\` failed (exit $RC), attempt $N of $MAX. Fix the problems below, then finish. If a failure was already there before your changes, say so in your final message instead of changing unrelated code. Do not skip tests, add @Disabled, or weaken assertions to get to green.

$SUMMARY"

"$JK_JQ" -nc --arg r "$REASON" '{decision:"block", reason:$r}'
exit 0
