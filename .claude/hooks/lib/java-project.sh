#!/usr/bin/env bash
# java-agent-kit: shared helpers, sourced by the hooks. Not meant to be executed directly.
#
# Written for bash 3.2 (the macOS default): no associative arrays, no mapfile, no ${var,,},
# no GNU-only flags. Deliberately no `set -u`: expanding an empty array breaks under it on bash < 4.4.

JK_JQ="${JK_JQ:-jq}"

jk_have_jq() { command -v "$JK_JQ" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------------------------
# Messages for the USER (never shown to Claude): hook JSON with a systemMessage on stdout.
# ---------------------------------------------------------------------------------------------
jk_warn() {
  if jk_have_jq; then
    "$JK_JQ" -nc --arg m "$1" '{systemMessage: $m}'
  else
    local m="${1//\\/\\\\}"
    m="${m//\"/\\\"}"
    printf '{"systemMessage":"%s"}\n' "$m"
  fi
}

# Same, but at most once a day per key, so a missing dependency doesn't nag on every tool call.
jk_warn_once() {
  local f
  f="$(jk_state_dir)/warned-$1"
  if [ -f "$f" ] && [ -z "$(find "$f" -mtime +0 2>/dev/null)" ]; then return 0; fi
  : > "$f" 2>/dev/null
  jk_warn "$2"
}

# ---------------------------------------------------------------------------------------------
# Per-user scratch state (dirty markers, retry counters). Lives in the temp dir, not in your repo.
# ---------------------------------------------------------------------------------------------
jk_state_dir() {
  local base="${TMPDIR:-/tmp}" d
  base="${base%/}"
  d="$base/java-agent-kit-$(id -u 2>/dev/null || echo 0)"
  mkdir -p "$d" 2>/dev/null && chmod 700 "$d" 2>/dev/null
  printf '%s\n' "$d"
}

jk_session_key() { printf '%s' "${1:-nosession}" | tr -c 'A-Za-z0-9_.-' '_'; }

# jk_fingerprint ROOT [SALT] -> one checksum over the names and contents of all Java and build files
# (the same kinds of file java-post-edit.sh watches). Build output is skipped, but a source package
# that happens to be called build, out or target is not.
jk_fingerprint() {
  local tool
  if command -v sha256sum >/dev/null 2>&1; then tool="sha256sum"
  elif command -v shasum >/dev/null 2>&1; then tool="shasum"
  else tool="cksum"; fi
  (
    cd "$1" 2>/dev/null || exit 1
    {
      printf '%s\n' "${2:-}"
      find . -type d \( -name .git -o -name .gradle -o -name node_modules \
          -o \( \( -name target -o -name build -o -name out \) ! -path '*/src/*' \) \) -prune \
        -o -type f \( -name '*.java' -o -name pom.xml -o -name '*.gradle' -o -name '*.gradle.kts' \
          -o -name gradle.properties -o -name libs.versions.toml \
          -o -path '*/src/main/resources/*' -o -path '*/src/test/resources/*' \) \
        -exec "$tool" {} + 2>/dev/null | LC_ALL=C sort
    } | "$tool" | awk '{ print $1 }'
  )
}

# jk_count_recent FILE CUTOFF_EPOCH -> number of timestamps in FILE at or after CUTOFF
jk_count_recent() {
  [ -f "$1" ] || { echo 0; return 0; }
  awk -v c="$2" '($1+0) >= c { n++ } END { print n+0 }' "$1"
}

# ---------------------------------------------------------------------------------------------
# Run a command with a time limit. Output goes to OUTFILE, stdin is closed.
# Returns the command's exit code, or 124 on timeout. Everything backgrounded here has its
# stdout/stderr redirected, otherwise Claude Code would wait for the hook's pipes to close.
# ---------------------------------------------------------------------------------------------
# jk_run_timeout SECONDS OUTFILE CMD [ARGS...]
jk_run_timeout() {
  local secs="$1" out="$2" tbin="" pid watcher rc=0
  shift 2
  if [ -z "${JK_NO_TIMEOUT_BIN:-}" ]; then
    if command -v timeout >/dev/null 2>&1; then tbin="timeout"
    elif command -v gtimeout >/dev/null 2>&1; then tbin="gtimeout"; fi
  fi
  if [ -n "$tbin" ]; then
    "$tbin" -k 10 "$secs" "$@" >"$out" 2>&1 </dev/null
    return $?
  fi
  # Fallback for stock macOS (no timeout binary): job control gives the command its own
  # process group, so the whole tree can be killed on expiry.
  set -m 2>/dev/null
  "$@" >"$out" 2>&1 </dev/null &
  pid=$!
  (
    sleep "$secs"
    kill -TERM -- "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
    sleep 5
    kill -KILL -- "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
  ) >/dev/null 2>&1 &
  watcher=$!
  wait "$pid" 2>/dev/null || rc=$?
  kill -- "-$watcher" 2>/dev/null || kill "$watcher" 2>/dev/null
  wait "$watcher" 2>/dev/null
  set +m 2>/dev/null
  case "$rc" in 143|137) rc=124;; esac
  return "$rc"
}

# ---------------------------------------------------------------------------------------------
# Output cleanup
# ---------------------------------------------------------------------------------------------
jk_strip_ansi() { sed "s/$(printf '\033')\[[0-9;?]*[A-Za-z]//g"; }

# Drops the "Picked up JAVA_TOOL_OPTIONS ..." lines every JVM prints when those variables are set.
jk_noise_filter() { grep -v -E '^Picked up (_JAVA_OPTIONS|JAVA_TOOL_OPTIONS|JDK_JAVA_OPTIONS)'; }

# jk_summarize OUTFILE BUILD -> the part of a failed build's output that Claude needs
jk_summarize() {
  local f="$1" build="$2" t s
  t="$(mktemp "${TMPDIR:-/tmp}/jk-sum.XXXXXX" 2>/dev/null)" || { tail -n 40 "$f"; return 0; }
  jk_strip_ansi <"$f" | jk_noise_filter >"$t"
  case "$build" in
    maven)
      s="$(grep -E '^\[ERROR\]' "$t" \
        | grep -v -E 'Help 1|re-run Maven|Re-run Maven|For more information about the errors|^\[ERROR\][[:space:]]*$' \
        | head -n 60)";;
    gradle)
      s="$(grep -v -E '^[[:space:]]+at (org\.gradle|java\.|jdk\.|sun\.|org\.junit|org\.apache)|^$|^> Task .*(UP-TO-DATE|NO-SOURCE|FROM-CACHE)$|^Starting a Gradle Daemon|^\[Incubating\]|^\* Try:|^> (Run with|Check your code|Task :.* to see)|^\* Get more help|^BUILD FAILED|^[0-9]+ actionable tasks?:|^(Deprecated Gradle features|You can use|For more on this)' "$t" \
        | head -n 80)";;
    *) s="";;
  esac
  [ -n "$s" ] || s="$(tail -n 40 "$t")"
  rm -f "$t"
  printf '%s\n' "$s" | head -c 6000
}

# ---------------------------------------------------------------------------------------------
# Project and build-tool detection
# ---------------------------------------------------------------------------------------------
jk_root() {
  if [ -n "${CLAUDE_PROJECT_DIR:-}" ] && [ -d "$CLAUDE_PROJECT_DIR" ]; then
    printf '%s\n' "$CLAUDE_PROJECT_DIR"
  else
    git rev-parse --show-toplevel 2>/dev/null || pwd
  fi
}

jk__is_maven()  { [ -f "$1/pom.xml" ]; }
jk__is_gradle() {
  [ -f "$1/build.gradle" ] || [ -f "$1/build.gradle.kts" ] || [ -f "$1/settings.gradle" ] || [ -f "$1/settings.gradle.kts" ]
}
jk__has_build() { jk__is_maven "$1" || jk__is_gradle "$1"; }

# Sets JK_ROOT (project root) and JK_DIR (the directory that holds the build file).
# Honors JAVA_KIT_BUILD_DIR. In a monorepo, picks the build directory if there is exactly one
# within two levels of the root.
jk_find_dir() {
  local lvl d found count
  JK_ROOT="$(jk_root)"
  JK_DIR="$JK_ROOT"
  if [ -n "${JAVA_KIT_BUILD_DIR:-}" ]; then
    JK_DIR="$JK_ROOT/${JAVA_KIT_BUILD_DIR#/}"
    return 0
  fi
  jk__has_build "$JK_ROOT" && return 0
  # Monorepo: look one level down first (backend/, server/ ...); only if nothing is there, one
  # level deeper. Several candidates on the same level means "ambiguous", so JK_DIR stays at the
  # root and the caller reports that no build was found.
  for lvl in 1 2; do
    found=""; count=0
    if [ "$lvl" = 1 ]; then set -- "$JK_ROOT"/*/; else set -- "$JK_ROOT"/*/*/; fi
    for d in "$@"; do
      [ -d "$d" ] || continue
      d="${d%/}"
      case "/${d#"$JK_ROOT"/}/" in */node_modules/*|*/.git/*|*/target/*|*/build/*|*/out/*|*/.gradle/*) continue;; esac
      if jk__has_build "$d"; then found="$d"; count=$((count+1)); fi
    done
    if [ "$count" -eq 1 ]; then JK_DIR="$found"; return 0; fi
    [ "$count" -gt 1 ] && return 0
  done
  return 0
}

# Sets JK_BUILD (maven|gradle|none), JK_TOOL (printable), JK_TOOL_CMD (array), JK_WRAPPER (yes|no).
jk_detect() {
  local maven=0 gradle=0
  jk_find_dir
  JK_BUILD="none"; JK_TOOL=""; JK_TOOL_CMD=(); JK_WRAPPER="no"
  jk__is_maven "$JK_DIR" && maven=1
  jk__is_gradle "$JK_DIR" && gradle=1
  if [ "$maven" = 1 ] && [ "$gradle" = 1 ]; then
    # Both present: whichever has a wrapper wins; Maven wins a tie.
    if [ -f "$JK_DIR/mvnw" ]; then gradle=0
    elif [ -f "$JK_DIR/gradlew" ]; then maven=0
    else gradle=0; fi
  fi
  if [ "$maven" = 1 ]; then
    JK_BUILD="maven"
    if [ -f "$JK_DIR/mvnw" ]; then
      JK_TOOL="./mvnw"; JK_WRAPPER="yes"
      if [ -x "$JK_DIR/mvnw" ]; then JK_TOOL_CMD=(./mvnw); else JK_TOOL_CMD=(sh ./mvnw); fi
    else
      JK_TOOL="mvn"; JK_TOOL_CMD=(mvn)
    fi
  elif [ "$gradle" = 1 ]; then
    JK_BUILD="gradle"
    if [ -f "$JK_DIR/gradlew" ]; then
      JK_TOOL="./gradlew"; JK_WRAPPER="yes"
      if [ -x "$JK_DIR/gradlew" ]; then JK_TOOL_CMD=(./gradlew); else JK_TOOL_CMD=(sh ./gradlew); fi
    else
      JK_TOOL="gradle"; JK_TOOL_CMD=(gradle)
    fi
  fi
}

# Sets JK_VERIFY / JK_COMPILE (arrays) and JK_VERIFY_STR / JK_COMPILE_STR (printable).
# JAVA_KIT_VERIFY_CMD overrides both with your own command.
jk_commands() {
  JK_VERIFY=(); JK_COMPILE=(); JK_VERIFY_STR=""; JK_COMPILE_STR=""
  if [ -n "${JAVA_KIT_VERIFY_CMD:-}" ]; then
    JK_VERIFY=(bash -c "$JAVA_KIT_VERIFY_CMD"); JK_VERIFY_STR="$JAVA_KIT_VERIFY_CMD"
    JK_COMPILE=(bash -c "$JAVA_KIT_VERIFY_CMD"); JK_COMPILE_STR="$JAVA_KIT_VERIFY_CMD"
    return 0
  fi
  case "$JK_BUILD" in
    maven)
      JK_VERIFY=("${JK_TOOL_CMD[@]}" -q -B test);          JK_VERIFY_STR="$JK_TOOL -q -B test"
      JK_COMPILE=("${JK_TOOL_CMD[@]}" -q -B test-compile); JK_COMPILE_STR="$JK_TOOL -q -B test-compile";;
    gradle)
      JK_VERIFY=("${JK_TOOL_CMD[@]}" --console=plain test);             JK_VERIFY_STR="$JK_TOOL --console=plain test"
      JK_COMPILE=("${JK_TOOL_CMD[@]}" --console=plain compileTestJava); JK_COMPILE_STR="$JK_TOOL --console=plain compileTestJava";;
  esac
}
