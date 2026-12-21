#!/usr/bin/env bash
# java-agent-kit: PreToolUse hook for the Bash tool.
#
#   deny -> the command is blocked and Claude is told why
#   ask  -> Claude Code shows a confirmation prompt, even in auto-accept modes
#
# These rules catch accidents and sloppy agent behaviour. They are NOT a security boundary:
# a determined command can always be phrased in a way this list doesn't recognise. For real
# isolation use Claude Code's sandbox. Edit the rules below to taste; disable with JAVA_KIT_GUARD=0.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/java-project.sh
. "$HERE/lib/java-project.sh"

[ "${JAVA_KIT_GUARD:-1}" = "0" ] && exit 0

INPUT="$(cat)"
if ! jk_have_jq; then
  jk_warn_once "nojq-guard" "java-agent-kit: jq is not installed, so the Bash safety guard is OFF. Install it: brew install jq (macOS), apt install jq (Linux), scoop install jq (Windows)."
  exit 0
fi

CMD="$(printf '%s' "$INPUT" | "$JK_JQ" -r '.tool_input.command // empty' 2>/dev/null)"
[ -n "$CMD" ] || exit 0

DENY=""; ASK=""; JK_DEPTH=0
deny() { [ -n "$DENY" ] || DENY="$1"; }
ask()  { [ -n "$ASK" ]  || ASK="$1"; }

Q="'"; DQ='"'
unquote() { local a="$1"; a="${a#[$DQ$Q]}"; a="${a%[$DQ$Q]}"; printf '%s' "$a"; }

# Files that hold credentials. Reading or copying them through the shell is blocked.
is_secret_path() {
  case "$1" in
    .env|*/.env|.env.local|*/.env.local|.env.production|*/.env.production|.env.prod|*/.env.prod) return 0;;
    */.m2/settings.xml|*/.m2/settings-security.xml|*/.gradle/gradle.properties) return 0;;
    .ssh/*|*/.ssh/*|*/.aws/credentials|*/.aws/config|*/.netrc|*/.npmrc|*/.pypirc|*/.gnupg/*) return 0;;
    */.config/gcloud/*|*/.docker/config.json|*/.kube/config) return 0;;
    *.pem|*.key|*.p12|*.pfx|*.jks|*.keystore|*id_rsa|*id_ed25519) return 0;;
  esac
  return 1
}

# How dangerous is it to delete (or recursively chmod/chown) this path?  deny | ask | ok
path_danger() {
  local t="$1" re_abs='^/[A-Za-z0-9._-]+/?$' re_home='^(~|\$HOME|\$\{HOME\})/[^/]+/?$'
  case "$t" in
    "/"|"/*"|"/."|"/.."|"~"|"~/"|"~/*"|'$HOME'|'$HOME/'|'$HOME/*'|'${HOME}'|'${HOME}/'|'${HOME}/*'|"."|"./"|"./*"|".."|"../"|"*"|".git"|".git/"|".git/*")
      echo deny; return;;
    "src"|"src/"|"src/main"|"src/main/"|"src/test"|"src/test/"|"src/main/java"|"src/main/java/"|"src/test/java"|"src/test/java/")
      echo ask; return;;
  esac
  if [[ "$t" =~ $re_abs ]]; then echo deny; return; fi
  if [[ "$t" =~ $re_home ]]; then echo ask; return; fi
  echo ok
}

check_segment() {
  local seg="$1" n i w prog wrapped=0 a t lvl j sub x na k inner limit
  local -a words args rest
  set -f; words=( $seg ); set +f
  n=${#words[@]}
  [ "$n" -gt 0 ] || return 0

  # Skip VAR=value assignments and transparent wrappers to find the real program.
  i=0
  while [ "$i" -lt "$n" ]; do
    w="${words[$i]}"
    case "$w" in
      sudo|doas) ask "Runs with elevated privileges ($w). Confirm before running."; wrapped=1; i=$((i+1));;
      command|exec|time|nohup|nice|env|builtin|stdbuf|timeout|xargs) wrapped=1; i=$((i+1));;
      [A-Za-z_]*=*) i=$((i+1));;
      -u|-g) if [ "$wrapped" = 1 ]; then i=$((i+2)); else break; fi;;
      -*|[0-9]*) if [ "$wrapped" = 1 ]; then i=$((i+1)); else break; fi;;
      *) break;;
    esac
  done
  [ "$i" -lt "$n" ] || return 0
  prog="${words[$i]##*/}"
  args=( "${words[@]:$((i+1))}" )
  na=${#args[@]}

  case "$prog" in

    bash|sh|zsh|dash|ksh|eval)
      # Look inside `bash -c "<string>"` and `eval <string>`.
      inner=""
      if [ "$prog" = eval ]; then
        inner="${args[*]}"
      else
        k=0
        while [ "$k" -lt "$na" ]; do
          case "${args[$k]}" in -c|-lc|-ic|-cl|-ec|-xc) inner="${args[*]:$((k+1))}"; break;; esac
          k=$((k+1))
        done
      fi
      [ -n "$inner" ] && scan_string "$(unquote "$inner")"
      ;;

    rm|chmod|chown|chgrp)
      local recursive=0 skipfirst=0
      [ "$prog" = rm ] || skipfirst=1
      for a in "${args[@]}"; do
        case "$a" in
          --recursive) recursive=1;;
          --*) ;;
          -*) if [ "$prog" = rm ]; then case "$a" in *[rR]*) recursive=1;; esac
              else case "$a" in *R*) recursive=1;; esac; fi;;
        esac
      done
      if [ "$recursive" = 1 ]; then
        for a in "${args[@]}"; do
          case "$a" in -*) continue;; esac
          if [ "$skipfirst" = 1 ]; then skipfirst=0; continue; fi
          t="$(unquote "$a")"
          lvl="$(path_danger "$t")"
          # chmod/chown -R on the project itself is routine; only the catastrophic targets count.
          if [ "$prog" != rm ]; then
            case "$t" in "."|"./"|"./*"|".."|"../"|"*"|".git"|".git/"|".git/*"|src*) lvl=ok;; esac
          fi
          [ "$lvl" = deny ] && deny "Recursive $prog on '$t' is blocked (too broad and irreversible)."
          [ "$lvl" = ask ]  && ask  "Recursive $prog on '$t' removes a lot. Confirm first."
        done
      fi
      ;;

    git)
      j=0; sub=""
      while [ "$j" -lt "$na" ]; do
        x="${args[$j]}"
        case "$x" in
          -C|-c|--git-dir|--work-tree|--namespace) j=$((j+2));;
          -*) j=$((j+1));;
          *) sub="$x"; break;;
        esac
      done
      rest=( "${args[@]:$((j+1))}" )
      case "$sub" in
        push)
          local hard=0 lease=0 del=0 y
          for y in "${rest[@]}"; do
            case "$y" in
              --force-with-lease|--force-with-lease=*|--force-if-includes) lease=1;;
              --force|--mirror) hard=1;;
              --delete) del=1;;
              --*) ;;
              -*) case "$y" in *f*) hard=1;; esac; case "$y" in *d*) del=1;; esac;;
              +*) hard=1;;
              :*) del=1;;
            esac
          done
          [ "$hard" = 1 ]  && deny "Force-push is blocked. Use a normal push, or ask the user to force-push themselves."
          [ "$lease" = 1 ] && ask  "Force-push (with lease) rewrites remote history. Confirm the branch first."
          [ "$del" = 1 ]   && ask  "This deletes a remote branch or tag. Confirm first."
          ;;
        reset)
          for y in "${rest[@]}"; do [ "$y" = "--hard" ] && ask "git reset --hard throws away uncommitted work. Confirm first."; done;;
        clean)
          local force=0 dry=0
          for y in "${rest[@]}"; do
            case "$y" in
              --force) force=1;;
              --dry-run) dry=1;;
              --*) ;;
              -*) case "$y" in *f*) force=1;; esac; case "$y" in *n*) dry=1;; esac;;
            esac
          done
          [ "$force" = 1 ] && [ "$dry" = 0 ] && ask "git clean -f deletes untracked files for good. Confirm first.";;
        checkout|restore)
          local staged=0 worktree=0 dot=0
          for y in "${rest[@]}"; do
            case "$y" in --staged|-S) staged=1;; --worktree|-W) worktree=1;; .) dot=1;; esac
          done
          [ "$dot" = 1 ] && { [ "$staged" = 0 ] || [ "$worktree" = 1 ]; } && ask "This discards all uncommitted changes in the working tree. Confirm first.";;
        branch)
          for y in "${rest[@]}"; do [ "$y" = "-D" ] && ask "git branch -D deletes a branch even if unmerged. Confirm first."; done;;
        stash)
          for y in "${rest[@]}"; do case "$y" in drop|clear) ask "Dropping stashes loses work. Confirm first.";; esac; done;;
        filter-branch|filter-repo)
          ask "Rewriting repository history. Confirm first.";;
        reflog)
          for y in "${rest[@]}"; do case "$y" in expire|delete) ask "This erases the reflog safety net. Confirm first.";; esac; done;;
      esac
      ;;

    mvn|mvnw|mvnd)
      local skip=0
      for a in "${args[@]}"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case "$a" in
          -P|-pl|-f|-s|-gs|-T|-rf|-l|-b|-t) skip=1; continue;;
          -*) continue;;
        esac
        case "$a" in
          deploy|deploy:*|release:*|gpg:sign|gpg:sign-and-deploy-file|*:deploy|*:release|nexus-staging:*|central-publishing:*|jreleaser:*)
            deny "Publishing or releasing ('$a') is blocked. Releases are done by a human, not by the agent.";;
        esac
      done
      ;;

    gradle|gradlew)
      local skip=0
      for a in "${args[@]}"; do
        if [ "$skip" = 1 ]; then skip=0; continue; fi
        case "$a" in
          -p|--project-dir|-b|--build-file|-c|--settings-file|-g|--gradle-user-home|-I|--init-script|--tests|-P) skip=1; continue;;
          -*) continue;;
        esac
        t="${a##*:}"
        case "$t" in
          publish*ToMavenLocal) ;;
          publish*|uploadArchives|closeAndRelease*|release)
            deny "Publishing or releasing ('$a') is blocked. Releases are done by a human, not by the agent.";;
        esac
      done
      ;;

    dd)
      for a in "${args[@]}"; do case "$a" in of=/dev/*) deny "Writing to a raw device is blocked.";; esac; done;;

    mkfs|mkfs.*|fdisk|parted|shutdown|reboot|halt|poweroff)
      deny "System-level command '$prog' is blocked.";;

    find)
      for a in "${args[@]}"; do [ "$a" = "-delete" ] && ask "find -delete removes files in bulk. Confirm first."; done;;

    cat|less|more|head|tail|bat|batcat|tac|nl|grep|egrep|fgrep|rg|ag|sed|awk|cut|sort|uniq|base64|xxd|od|strings|cp|mv|scp|rsync|zip|tar|gzip|openssl|curl|wget|http|nc|ncat)
      # For cp/mv/scp/rsync the last argument is the destination: creating a .env from an example is fine.
      limit=$na
      case "$prog" in cp|mv|scp|rsync) limit=$((na-1));; esac
      k=0
      while [ "$k" -lt "$limit" ]; do
        t="$(unquote "${args[$k]}")"; t="${t##*@}"; t="$(unquote "$t")"
        if is_secret_path "$t"; then
          deny "Reading or copying the credential file '$t' through the shell is blocked. Ask the user to provide the value another way."
        fi
        k=$((k+1))
      done
      ;;
  esac
}

# Splits a command line on ; | & ( ) and backticks, then checks every piece on its own.
scan_string() {
  local s="$1" line parts
  local seps=';|&()`'
  JK_DEPTH=$((JK_DEPTH+1))
  if [ "$JK_DEPTH" -le 3 ]; then
    parts="$(printf '%s\n' "$s" | tr "$seps" '\n\n\n\n\n\n')"
    while IFS= read -r line; do
      check_segment "$line"
    done <<< "$parts"
  fi
  JK_DEPTH=$((JK_DEPTH-1))
}

# ---- whole-command patterns ----------------------------------------------------------------
if printf '%s' "$CMD" | grep -Eq '(curl|wget)[^|;&]*\|[[:space:]]*(sudo[[:space:]]+)?(env[[:space:]]+)?(ba|z|da|k)?sh([[:space:]]|$)'; then
  deny "Piping a download straight into a shell is blocked. Download the script, read it, then run it."
fi
if printf '%s' "$CMD" | grep -Eq ':\(\)[[:space:]]*\{'; then
  deny "Fork bomb pattern."
fi

scan_string "$CMD"

emit() {
  "$JK_JQ" -nc --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:$d,permissionDecisionReason:$r}}'
}

if [ -n "$DENY" ]; then
  emit deny "java-agent-kit guard blocked this command: $DENY Do not retry it in another form. Tell the user what you were trying to do and let them decide. (Rules live in .claude/hooks/guard-bash.sh.)"
  exit 0
fi
if [ -n "$ASK" ]; then
  emit ask "java-agent-kit guard: $ASK"
  exit 0
fi
exit 0
