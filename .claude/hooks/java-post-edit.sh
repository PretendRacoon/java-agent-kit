#!/usr/bin/env bash
# java-agent-kit: PostToolUse hook for Edit|Write|MultiEdit.
#
#  1. Remembers that Java or build files changed, so the Stop hook knows it has to verify.
#  2. Runs a parse-only javac check on the edited .java file (needs no classpath, ~1s), so a
#     syntax slip is fixed right away instead of at the end. Disable with JAVA_KIT_SYNTAX_CHECK=0.
#
# Exit 2 sends javac's complaint to Claude (the edit has already happened).

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/java-project.sh
. "$HERE/lib/java-project.sh"

INPUT="$(cat)"
jk_have_jq || exit 0

FILE="$(printf '%s' "$INPUT" | "$JK_JQ" -r '.tool_input.file_path // empty' 2>/dev/null)"
[ -n "$FILE" ] || exit 0
SESSION="$(printf '%s' "$INPUT" | "$JK_JQ" -r '.session_id // "nosession"' 2>/dev/null)"
FILE="${FILE//\\//}"   # Windows paths

case "$FILE" in
  *.java|pom.xml|*/pom.xml|*.gradle|*.gradle.kts|gradle.properties|*/gradle.properties|*/libs.versions.toml|*/src/main/resources/*|*/src/test/resources/*) ;;
  *) exit 0 ;;
esac

STATE="$(jk_state_dir)"
: > "$STATE/$(jk_session_key "$SESSION").dirty" 2>/dev/null
find "$STATE" -type f -mtime +2 -exec rm -f {} + 2>/dev/null   # tidy up after old sessions

# ---- syntax check (only .java) -------------------------------------------------------------
case "$FILE" in *.java) ;; *) exit 0;; esac
[ "${JAVA_KIT_SYNTAX_CHECK:-1}" = "0" ] && exit 0
[ -f "$FILE" ] || exit 0
command -v javac >/dev/null 2>&1 || exit 0

WORK="$(mktemp -d "${TMPDIR:-/tmp}/jk-javac.XXXXXX" 2>/dev/null)" || exit 0
mkdir -p "$WORK/classes"
# The two should-stop options make javac stop after parsing: syntax errors are reported, but
# unresolved imports and symbols are not (there is no classpath here).
jk_run_timeout 20 "$WORK/out.txt" javac -proc:none -Xlint:none \
  -XDshould-stop.ifError=PARSE -XDshould-stop.ifNoError=PARSE -d "$WORK/classes" "$FILE"
RC=$?
OUT="$(jk_noise_filter < "$WORK/out.txt" | head -n 30)"
rm -rf "$WORK"

{ [ "$RC" -ne 0 ] && [ "$RC" -ne 124 ]; } || exit 0
[ -n "$OUT" ] || exit 0
# A javac older than the project's language level can't parse newer syntax. That is this tool's
# limit, not a bug in the code, so stay quiet.
case "$OUT" in
  *"not supported in -source"*|*"preview feature"*|*"enable-preview"*|*"use -source"*) exit 0;;
esac

printf 'javac found syntax errors in %s:\n%s\n\nFix the syntax before doing anything else.\n' "$FILE" "$OUT" >&2
exit 2
