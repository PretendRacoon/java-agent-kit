#!/usr/bin/env bash
# java-agent-kit: PreToolUse hook used by the java-test-writer subagent (see its frontmatter).
# Allows Edit/Write only on test sources, so a "write tests" job can never quietly change
# production code or the build file.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/java-project.sh
. "$HERE/lib/java-project.sh"

INPUT="$(cat)"
jk_have_jq || exit 0

FILE="$(printf '%s' "$INPUT" | "$JK_JQ" -r '.tool_input.file_path // empty' 2>/dev/null)"
[ -n "$FILE" ] || exit 0
FILE="${FILE//\\//}"

case "$FILE" in
  */src/test/*|*/src/it/*|*/src/integrationTest/*|*/src/functionalTest/*|*/src/testFixtures/*) exit 0;;
esac

echo "java-test-writer may only edit test sources (src/test/**, src/it/**, src/integrationTest/**). Blocked: $FILE. If production code or the build file needs a change, describe it in your report instead of making it." >&2
exit 2
