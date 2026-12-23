#!/usr/bin/env bash
# java-agent-kit installer.
#
#   ./install.sh /path/to/your/java/project               install (or upgrade) the kit
#   ./install.sh /path/to/your/java/project --dry-run     show what would happen, change nothing
#   ./install.sh /path/to/your/java/project --uninstall   remove the kit again
#
# Options:
#   --force          overwrite kit files you have modified (install) or remove them anyway (uninstall)
#   --dry-run        print the plan, write nothing
#   --no-claude-md   do not touch CLAUDE.md
#   --uninstall      remove the kit's files, settings entries and CLAUDE.md block
#   -h, --help       this text
#
# Existing files are never overwritten without --force. An existing .claude/settings.json is
# merged (your entries are kept, a timestamped backup is written) and needs jq.
# Runs on bash 3.2+ (the macOS default).

KIT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
KIT_SETTINGS="$KIT_DIR/.claude/settings.json"
START_MARK='<!-- java-agent-kit:start -->'
END_MARK='<!-- java-agent-kit:end -->'
HOOK_RE='\.claude/hooks/(guard-bash|java-post-edit|java-stop-gate)\.sh'

TARGET=""; FORCE=0; DRY=0; DO_MD=1; UNINSTALL=0
N_ADD=0; N_UPD=0; N_SAME=0; N_SKIP=0

usage() {
  cat <<'EOF'
Usage: ./install.sh TARGET_DIR [--force] [--dry-run] [--no-claude-md] [--uninstall]

  TARGET_DIR       the root of the Java project to install into
  --force          overwrite kit files you modified (or, with --uninstall, remove them anyway)
  --dry-run        show what would happen, change nothing
  --no-claude-md   do not create or change CLAUDE.md
  --uninstall      remove the kit's files, settings entries and CLAUDE.md block
EOF
}

note() { printf '  %-9s %s\n' "$1" "$2"; }
have_jq() { command -v jq >/dev/null 2>&1; }
kit_files() { (cd "$KIT_DIR" && find .claude -type f ! -name settings.json ! -name '.DS_Store' ! -name '*.bak*' | sort); }
tmpfile() { mktemp "${TMPDIR:-/tmp}/jak.XXXXXX"; }

# ---- arguments --------------------------------------------------------------------------------
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1;;
    --dry-run) DRY=1;;
    --no-claude-md) DO_MD=0;;
    --uninstall) UNINSTALL=1;;
    -h|--help) usage; exit 0;;
    -*) echo "Unknown option: $arg" >&2; usage >&2; exit 2;;
    *) if [ -z "$TARGET" ]; then TARGET="$arg"; else echo "Only one target directory is allowed." >&2; exit 2; fi;;
  esac
done
if [ -z "$TARGET" ]; then usage >&2; exit 2; fi
if [ ! -d "$TARGET" ]; then echo "Not a directory: $TARGET" >&2; exit 2; fi
TARGET="$(cd "$TARGET" && pwd)"
if [ "$TARGET" = "$KIT_DIR" ]; then
  echo "The target is the kit's own directory. Pass the path of your Java project instead." >&2
  exit 2
fi

# ---- jq programs --------------------------------------------------------------------------------
# Merge: add the kit's permissions, env defaults and hook groups to an existing settings file.
# Your entries stay; kit entries are added only when missing, so running it twice changes nothing.
IFS= read -r -d '' MERGE_JQ <<'EOF'
def addunique($new): reduce ($new // [])[] as $x (.; if any(.[]; . == $x) then . else . + [$x] end);
def cmds: [(.hooks // [])[] | .command];
def has_cmd($c): any(.[]; cmds | any(.[]; . == $c));
$k[0] as $kit
| .permissions.allow = ((.permissions.allow // []) | addunique($kit.permissions.allow))
| .permissions.deny = ((.permissions.deny // []) | addunique($kit.permissions.deny))
| (if ($kit.permissions.ask // null) != null
     then .permissions.ask = ((.permissions.ask // []) | addunique($kit.permissions.ask))
     else . end)
| .env = (($kit.env // {}) + (.env // {}))
| reduce ($kit.hooks // {} | to_entries[]) as $e (.;
    .hooks[$e.key] = (
      reduce $e.value[] as $g ((.hooks[$e.key] // []);
        ($g | cmds) as $kc
        | . as $groups
        | if any($kc[]; . as $c | $groups | has_cmd($c)) then . else . + [$g] end)))
EOF

# Unmerge: remove exactly what the merge adds.
IFS= read -r -d '' UNMERGE_JQ <<'EOF'
def cmds: [(.hooks // [])[] | .command];
$k[0] as $kit
| (if (.permissions | type) == "object" then
     .permissions |= (
       (if (.allow | type) == "array" then .allow -= ($kit.permissions.allow // []) else . end)
       | (if (.deny | type) == "array" then .deny -= ($kit.permissions.deny // []) else . end)
       | (if (.ask | type) == "array" then .ask -= ($kit.permissions.ask // []) else . end)
       | with_entries(select(.value != [])))
   else . end)
| (if (.env | type) == "object" then
     .env |= with_entries(select(($kit.env[.key] // null) != .value))
   else . end)
| (if (.hooks | type) == "object" then
     .hooks |= (
       with_entries(.value |= (if type == "array"
         then map(select((cmds | any(.[]; (. // "") | test($re))) | not))
         else . end))
       | with_entries(select(.value != [])))
   else . end)
| with_entries(select(.value != {} and .value != []))
EOF

# ---- shared steps -------------------------------------------------------------------------------
backup_settings() {   # backup_settings FILE
  local bak="$1.bak-$(date +%Y%m%d%H%M%S)"
  if cp "$1" "$bak"; then note "backup" "${bak#"$TARGET"/}  (delete it once you have checked the result)"; fi
}

claude_md_block() {   # writes the marked block to stdout
  echo "$START_MARK"
  cat "$KIT_DIR/CLAUDE.md.template"
  echo "$END_MARK"
}

has_both_marks() { grep -qF "$START_MARK" "$1" && grep -qF "$END_MARK" "$1"; }
has_any_mark()   { grep -qF "$START_MARK" "$1" || grep -qF "$END_MARK" "$1"; }

# ---- install ------------------------------------------------------------------------------------
install_files() {
  local files f src dst
  files="$(kit_files)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    src="$KIT_DIR/$f"; dst="$TARGET/$f"
    if [ ! -e "$dst" ]; then
      note "add" "$f"; N_ADD=$((N_ADD+1))
      if [ "$DRY" = 0 ]; then mkdir -p "$(dirname "$dst")" && cp "$src" "$dst"; fi
    elif cmp -s "$src" "$dst"; then
      note "same" "$f"; N_SAME=$((N_SAME+1))
    elif [ "$FORCE" = 1 ]; then
      note "update" "$f"; N_UPD=$((N_UPD+1))
      [ "$DRY" = 1 ] || cp "$src" "$dst"
    else
      note "skip" "$f (differs from the kit; --force overwrites it)"; N_SKIP=$((N_SKIP+1))
    fi
  done <<< "$files"
  if [ "$DRY" = 0 ]; then
    chmod +x "$TARGET"/.claude/hooks/*.sh "$TARGET"/.claude/hooks/lib/*.sh 2>/dev/null
  fi
}

install_settings() {
  local dst="$TARGET/.claude/settings.json" tmp
  if [ ! -e "$dst" ]; then
    note "add" ".claude/settings.json"; N_ADD=$((N_ADD+1))
    if [ "$DRY" = 0 ]; then mkdir -p "$TARGET/.claude" && cp "$KIT_SETTINGS" "$dst"; fi
    return 0
  fi
  if ! have_jq; then
    note "skip" ".claude/settings.json exists and jq is not installed, so it cannot be merged. Install jq and run again, or merge it by hand (see README)."
    N_SKIP=$((N_SKIP+1)); return 0
  fi
  if ! jq -e . "$dst" >/dev/null 2>&1; then
    note "skip" ".claude/settings.json is not valid JSON. Left untouched; fix it and run again."
    N_SKIP=$((N_SKIP+1)); return 0
  fi
  tmp="$(tmpfile)" || return 1
  if ! jq --slurpfile k "$KIT_SETTINGS" "$MERGE_JQ" "$dst" > "$tmp" 2>/dev/null; then
    note "skip" ".claude/settings.json could not be merged (unexpected structure). Left untouched."
    N_SKIP=$((N_SKIP+1)); rm -f "$tmp"; return 0
  fi
  if [ "$(jq -S . "$tmp")" = "$(jq -S . "$dst")" ]; then
    note "same" ".claude/settings.json (already has the kit entries)"; N_SAME=$((N_SAME+1))
  else
    note "merge" ".claude/settings.json (kit entries added, yours kept)"; N_UPD=$((N_UPD+1))
    if [ "$DRY" = 0 ]; then backup_settings "$dst"; cp "$tmp" "$dst"; fi
  fi
  rm -f "$tmp"
}

install_claude_md() {
  local dst="$TARGET/CLAUDE.md" blk tmp
  if [ "$DO_MD" = 0 ]; then note "skip" "CLAUDE.md (--no-claude-md)"; return 0; fi
  blk="$(tmpfile)" || return 1
  claude_md_block > "$blk"
  if [ ! -e "$dst" ]; then
    note "add" "CLAUDE.md"; N_ADD=$((N_ADD+1))
    [ "$DRY" = 1 ] || cp "$blk" "$dst"
  elif has_both_marks "$dst"; then
    tmp="$(tmpfile)" || { rm -f "$blk"; return 1; }
    awk -v blockfile="$blk" -v s="$START_MARK" -v e="$END_MARK" '
      index($0, s) { while ((getline line < blockfile) > 0) print line; close(blockfile); skipping = 1; next }
      index($0, e) { skipping = 0; next }
      !skipping { print }
    ' "$dst" > "$tmp"
    if cmp -s "$tmp" "$dst"; then
      note "same" "CLAUDE.md (kit block is up to date)"; N_SAME=$((N_SAME+1))
    else
      note "update" "CLAUDE.md (kit block replaced, the rest untouched)"; N_UPD=$((N_UPD+1))
      [ "$DRY" = 1 ] || cp "$tmp" "$dst"
    fi
    rm -f "$tmp"
  elif has_any_mark "$dst"; then
    note "skip" "CLAUDE.md has only one java-agent-kit marker. Fix it by hand (both '$START_MARK' and '$END_MARK' are needed)."
    N_SKIP=$((N_SKIP+1))
  else
    note "append" "CLAUDE.md (kit rules added at the end, the rest untouched)"; N_UPD=$((N_UPD+1))
    if [ "$DRY" = 0 ]; then
      [ -z "$(tail -c1 "$dst")" ] || echo >> "$dst"
      printf '\n' >> "$dst"
      cat "$blk" >> "$dst"
    fi
  fi
  rm -f "$blk"
}

do_install() {
  local verb="Installing"
  [ "$DRY" = 1 ] && verb="Dry run: would install"
  echo "$verb java-agent-kit into $TARGET"
  install_files
  install_settings
  install_claude_md
  echo
  echo "$N_ADD added, $N_UPD changed, $N_SAME unchanged, $N_SKIP skipped."
  [ "$DRY" = 1 ] && { echo "Nothing was written (--dry-run)."; return 0; }
  echo
  echo "What the kit found in this project:"
  CLAUDE_PROJECT_DIR="$TARGET" bash "$TARGET/.claude/hooks/java-detect.sh" 2>&1 | sed 's/^/  /'
  if ! have_jq; then
    echo
    echo "WARNING: jq is not installed. The Bash guard and the build gate need it and stay OFF until you install it"
    echo "         (macOS: brew install jq, Debian/Ubuntu: apt install jq, Windows: scoop install jq)."
  fi
  cat <<EOF

Next:
  1. cd "$TARGET" && claude
  2. Accept the "trust this folder" prompt. Project hooks only run after you do.
  3. Type /hooks (3 hooks) and ask Claude "Which project subagents are loaded?" (4 subagents) to confirm everything is loaded.
  4. Commit .claude/ and CLAUDE.md so your team gets the same setup. Personal overrides go in .claude/settings.local.json.
  Undo at any time: bash "$KIT_DIR/install.sh" "$TARGET" --uninstall
EOF
}

# ---- uninstall ----------------------------------------------------------------------------------
do_uninstall() {
  local files f dst d tmp remaining blk
  local verb="Uninstalling"
  [ "$DRY" = 1 ] && verb="Dry run: would uninstall"
  echo "$verb java-agent-kit from $TARGET"

  files="$(kit_files)"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    dst="$TARGET/$f"
    [ -e "$dst" ] || continue
    if cmp -s "$KIT_DIR/$f" "$dst" || [ "$FORCE" = 1 ]; then
      note "remove" "$f"; N_UPD=$((N_UPD+1))
      [ "$DRY" = 1 ] || rm -f "$dst"
    else
      note "keep" "$f (you changed it; --force removes it anyway)"; N_SKIP=$((N_SKIP+1))
    fi
  done <<< "$files"
  if [ "$DRY" = 0 ]; then
    for d in .claude/skills/java-build .claude/skills .claude/hooks/lib .claude/hooks .claude/agents; do
      rmdir "$TARGET/$d" 2>/dev/null
    done
  fi

  dst="$TARGET/.claude/settings.json"
  if [ -e "$dst" ]; then
    if ! have_jq; then
      note "skip" ".claude/settings.json (jq missing: remove the kit's three hook entries and permission rules by hand)"
      N_SKIP=$((N_SKIP+1))
    elif ! jq -e . "$dst" >/dev/null 2>&1; then
      note "skip" ".claude/settings.json is not valid JSON. Left untouched."
      N_SKIP=$((N_SKIP+1))
    else
      tmp="$(tmpfile)"
      if ! jq --slurpfile k "$KIT_SETTINGS" --arg re "$HOOK_RE" "$UNMERGE_JQ" "$dst" > "$tmp" 2>/dev/null; then
        note "skip" ".claude/settings.json could not be processed. Left untouched."
        N_SKIP=$((N_SKIP+1))
      else
        remaining="$(jq -c 'del(."$schema")' "$tmp")"
        if [ "$remaining" = "{}" ]; then
          note "remove" ".claude/settings.json (nothing but kit entries was in it)"; N_UPD=$((N_UPD+1))
          [ "$DRY" = 1 ] || rm -f "$dst"
        elif [ "$(jq -S . "$tmp")" = "$(jq -S . "$dst")" ]; then
          note "same" ".claude/settings.json (no kit entries found)"
        else
          note "unmerge" ".claude/settings.json (kit entries removed, yours kept)"; N_UPD=$((N_UPD+1))
          if [ "$DRY" = 0 ]; then backup_settings "$dst"; cp "$tmp" "$dst"; fi
        fi
      fi
      rm -f "$tmp"
    fi
    [ "$DRY" = 1 ] || rmdir "$TARGET/.claude" 2>/dev/null
  fi

  dst="$TARGET/CLAUDE.md"
  if [ "$DO_MD" = 1 ] && [ -e "$dst" ] && has_both_marks "$dst"; then
    tmp="$(tmpfile)"
    # A blank line held back just before the block is the separator the installer added: drop it.
    awk -v s="$START_MARK" -v e="$END_MARK" '
      index($0, s) { skipping = 1; held = 0; next }
      index($0, e) { skipping = 0; next }
      skipping { next }
      {
        if (held) { print ""; held = 0 }
        if ($0 == "") { held = 1; next }
        print
      }
      END { if (held) print "" }
    ' "$dst" > "$tmp"
    if [ -z "$(tr -d '[:space:]' < "$tmp")" ]; then
      note "remove" "CLAUDE.md (it only held the kit block)"; N_UPD=$((N_UPD+1))
      [ "$DRY" = 1 ] || rm -f "$dst"
    else
      note "unmerge" "CLAUDE.md (kit block removed, the rest untouched)"; N_UPD=$((N_UPD+1))
      [ "$DRY" = 1 ] || cp "$tmp" "$dst"
    fi
    rm -f "$tmp"
  fi

  echo
  echo "$N_UPD removed or changed, $N_SKIP left in place."
  [ "$DRY" = 1 ] && echo "Nothing was written (--dry-run)."
  return 0
}

if [ "$UNINSTALL" = 1 ]; then do_uninstall; else do_install; fi
