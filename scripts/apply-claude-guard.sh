#!/usr/bin/env bash
# Merge the personal Claude Code guard into ~/.claude/settings.json.
#
# The guard is .agents/claude-guard/guard.json: permission deny and ask rules,
# auto-mode classifier rules, hook entries, and settings it sets or removes.
# The hooks themselves are installed under ~/.claude/hooks/: bash-guard.py as
# claude-guard.py, doctor-check.py, which says at the start of a session what
# scripts/doctor.sh --quick finds, as jarvis-doctor.py, session-notes.py, which
# tells the agent when to save its session notes, and holds an automatic compaction
# until it has, as jarvis-session-notes.py,
# shell-syntax.py, which tells it when a shell script it edited does not parse,
# as jarvis-shell-syntax.py, and review-round.py, which puts the round check in
# front of it when it dispatches a review round, as jarvis-review-round.py.
# The folder idle-compact, a Claude Code module that compacts an idle session, goes to
# ~/.claude/skills/jarvis-idle-compact, where every session loads it by itself.
# All are copied, never linked, so a Claude session keeps its guard on a
# machine where this repository is absent or broken.
#
# The settings file belongs to the person, not to this script. Rules the
# person wrote stay, including one that happens to equal a guard rule. The
# record ~/.claude/claude-guard.applied.json lists the entries the guard
# itself added, which is how a rule retired from guard.json, or a whole list
# it stops managing, leaves the settings on the next run instead of lingering.
#
# Usage: apply-claude-guard.sh [--check]
#   --check  change nothing; exit 0 when the settings already carry the guard,
#            1 when applying would change them or a hook path needs fixing by
#            hand, 2 on error.
set -euo pipefail

usage() { sed -n '/^# Usage:/,/2 on error/s/^# \{0,1\}//p' "$0"; }

check=0
case "${1-}" in
  "") ;;
  --check) check=1 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

die() { printf 'apply-claude-guard: %s\n' "$*" >&2; exit 2; }

command -v jq >/dev/null || die "jq is required"

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
guard="$here/.agents/claude-guard/guard.json"
claude_home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
settings="$claude_home/settings.json"
record="$claude_home/claude-guard.applied.json"
# Each hook file in this repository, and where its copy is installed.
hook_srcs=("$here/.agents/claude-guard/bash-guard.py" "$here/.agents/claude-guard/session-notes.py"
           "$here/.agents/claude-guard/shell-syntax.py" "$here/.agents/claude-guard/review-round.py"
           "$here/.agents/claude-guard/doctor-check.py")
hook_dsts=("$claude_home/hooks/claude-guard.py" "$claude_home/hooks/jarvis-session-notes.py"
           "$claude_home/hooks/jarvis-shell-syntax.py" "$claude_home/hooks/jarvis-review-round.py"
           "$claude_home/hooks/jarvis-doctor.py")

module_src="$here/.agents/claude-guard/idle-compact"
module="$claude_home/skills/jarvis-idle-compact"
# plugin.json last: without it the folder is no module, so half a copy does nothing.
module_files=(hooks/register.ts hooks/hooks.json .claude-plugin/plugin.json)

jq -e 'type == "object"' "$guard" >/dev/null 2>&1 || die "$guard is not a JSON object"
for src in "${hook_srcs[@]}" "${module_files[@]/#/$module_src/}"; do
  [ -f "$src" ] || die "$src is missing"
done

# Write through links, to the end of the chain, so a settings file kept by a
# dotfiles manager stays where that manager put it.
hops=0
while [ -L "$settings" ]; do
  hops=$((hops + 1))
  [ "$hops" -le 40 ] || die "$settings: too many levels of links"
  target=$(readlink "$settings")
  case "$target" in /*) ;; *) target="$(dirname "$settings")/$target" ;; esac
  settings="$target"
done

if [ -e "$settings" ]; then
  jq -e 'type == "object"' "$settings" >/dev/null 2>&1 ||
    die "$settings is not a JSON object; fix it by hand first, nothing was changed"
  current=$(cat "$settings")
  read_sum=$(cksum <"$settings")
else
  current='{}'
  read_sum=absent
fi

if [ -e "$record" ]; then
  jq -e 'type == "object"' "$record" >/dev/null 2>&1 ||
    die "$record is not a JSON object; nothing was changed"
  previous=$(cat "$record")
else
  previous='{}'
fi

# For each list the guard manages, whether or not this revision still has it:
#   retire  entries the previous run added that the guard no longer has
#   keep    everything else already there, in its order
#   append  the guard's entries not already present
# An entry counts as the guard's only when the guard added it: one the person
# already had stays theirs, and is never retired. "$defaults" leads an
# autoMode list, where the classifier splices in its built-in rules.
#
# A record from before ownership was tracked is a copy of the guard it
# applied; every entry in it counts as the guard's.
result=$(jq -n \
  --argjson cur "$current" --argjson prev "$previous" --slurpfile g "$guard" '
  $g[0] as $new |
  def lists: [["permissions","deny"], ["permissions","ask"],
              ["autoMode","hard_deny"], ["autoMode","soft_deny"],
              ["hooks","PreToolUse"], ["hooks","UserPromptSubmit"],
              ["hooks","SessionStart"], ["hooks","PostToolUse"],
              ["hooks","PostToolBatch"], ["hooks","PreCompact"], ["hooks","Stop"],
              ["hooks","SessionEnd"]];
  def has_e($a; $e): ($a | index([$e])) != null;
  def owned_before($p):
    if ($prev | has("owned")) then ($prev.owned[$p | join(".")] // [])
    else (($prev | getpath($p)) // []) end;
  def step($p):
    (($cur | getpath($p)) // []) as $have |
    owned_before($p) as $old |
    (($new | getpath($p)) // []) as $want |
    ($old | map(select(. as $e | has_e($want; $e) | not))) as $retire |
    ($have | map(select(. as $e | (has_e($retire; $e) or has_e($want; $e)) | not))) as $kept |
    ($want | map(select(. != "$defaults" and (. as $e | (has_e($have; $e) | not) or has_e($old; $e))))) as $owned |
    { list: (if has_e($want; "$defaults")
             then ["$defaults"] + ($kept | map(select(. != "$defaults"))) + ($want | map(select(. != "$defaults")))
             else $kept + $want end),
      owned: $owned,
      either: (($old + $owned) | unique),
      touched: (($have | length) > 0 or ($want | length) > 0) };
  reduce lists[] as $p ({settings: $cur, owned: {}, either: {}};
    step($p) as $s |
    if $s.touched
    then .settings |= setpath($p; $s.list) | .owned[$p | join(".")] = $s.owned
         | .either[$p | join(".")] = $s.either
    else . end) |
  .settings |= (
    if $new.permissions.disableBypassPermissionsMode == null then .
    else .permissions.disableBypassPermissionsMode = $new.permissions.disableBypassPermissionsMode end |
    reduce (($new["$unset"] // [])[]) as $k (.; del(.[$k]))) |
  {settings, record: {version: 2, owned}, pending: {version: 2, owned: .either}}')
merged=$(jq '.settings' <<<"$result")
new_record=$(jq '.record' <<<"$result")
# Written before the settings and replaced after them: if the run stops in
# between, the next one still counts both the old and the new guard entries as
# the guard's, and retires whichever it no longer has.
pending_record=$(jq '.pending' <<<"$result")

record_same=0
if [ -e "$record" ] && [ "$(jq -S . <<<"$new_record")" = "$(jq -S . "$record")" ]; then
  record_same=1
fi

write_record() { # [content], default the final record
  local content=${1:-$new_record} tmp
  [ "$#" = 0 ] && [ "$record_same" = 1 ] && return 0
  mkdir -p "$(dirname "$record")"
  tmp=$(mktemp "$record.XXXXXX")
  jq . <<<"$content" >"$tmp"
  mv "$tmp" "$record"
}

# mkdir and mv follow every link above a hook, so its copy can land inside this
# checkout and go when the checkout does. Prints the directory it would land in,
# if that is the checkout or under it. /bin/pwd, not the shell's own: it gives
# the names as the disk has them, whatever case a link was written in.
in_checkout() { # destination
  local d top
  d=$(dirname "$1")
  while [ ! -d "$d" ]; do d=$(dirname "$d"); done
  d=$(cd -P "$d" 2>/dev/null && /bin/pwd -P) || return 1
  top=$(cd -P "$here" && /bin/pwd -P)
  case "$d/" in "$top"/*) printf '%s\n' "$d" ;; *) return 1 ;; esac
}

# The module is a convenience, the guard is not. So it is no part of the lists above: it
# is installed last, and whatever goes wrong with it is only said.
module_blocked() { # prints why the module cannot be here, a layout to respect, not drift
  local d f at
  for d in "$claude_home/skills" "$module" "$module/hooks" "$module/.claude-plugin"; do
    if [ ! -d "$d" ] && { [ -e "$d" ] || [ -L "$d" ]; }; then
      echo "$d is not a folder, or a link to nothing"
      return
    fi
  done
  for f in "${module_files[@]}"; do
    if at=$(in_checkout "$module/$f"); then echo "$module/$f resolves inside this checkout ($at)"; return; fi
  done
  return 1
}
module_current() { # file
  [ ! -L "$module/$1" ] && cmp -s "$module_src/$1" "$module/$1" 2>/dev/null
}
install_module() {
  local f why tmp
  if why=$(module_blocked); then
    echo "apply-claude-guard: idle-compact module left out: $why"
    return 0
  fi
  for f in "${module_files[@]}"; do
    module_current "$f" && continue
    tmp=
    if [ ! -d "$module/$f" ] && mkdir -p "$(dirname "$module/$f")" 2>/dev/null &&
       tmp=$(mktemp "$module/$f.XXXXXX" 2>/dev/null) && cp "$module_src/$f" "$tmp" && mv "$tmp" "$module/$f"; then
      echo "apply-claude-guard: wrote $module/$f"
    else
      [ -z "$tmp" ] || rm -f "$tmp"
      echo "apply-claude-guard: idle-compact module not installed: cannot write $module/$f. The guard is in place."
      return 0
    fi
  done
}

# Another tool that writes its own hook entry, as Orca does, moves it behind the
# guard's. Claude Code runs the hooks of an event in parallel, so their order is no drift.
comparable() { # settings JSON
  jq -S 'if (.hooks | type) == "object"
         then .hooks |= map_values(if type == "array" then sort else . end) else . end' <<<"$1"
}
settings_same=0
[ "$(comparable "$current")" = "$(comparable "$merged")" ] && settings_same=1
stale_hooks=()
for i in "${!hook_srcs[@]}"; do
  # A link is never current, even to an identical file: cmp follows it, and the
  # hook would be gone when its target moves. Nor is a copy inside this checkout.
  { [ ! -L "${hook_dsts[$i]}" ] && ! in_checkout "${hook_dsts[$i]}" >/dev/null &&
    cmp -s "${hook_srcs[$i]}" "${hook_dsts[$i]}" 2>/dev/null; } || stale_hooks+=("$i")
done

if [ "$check" = 1 ]; then
  module_stale=()
  if why=$(module_blocked); then
    echo "apply-claude-guard: idle-compact module left out: $why"
  else
    for f in "${module_files[@]}"; do module_current "$f" || module_stale+=("$f"); done
  fi
  if [ "$settings_same" = 1 ] && [ "${#stale_hooks[@]}" = 0 ] && [ "${#module_stale[@]}" = 0 ]; then
    echo "apply-claude-guard: $settings and the hooks in $claude_home/hooks already carry the guard"
    exit 0
  fi
  if [ "$settings_same" = 0 ]; then
    echo "apply-claude-guard: $settings differs from the guard:"
    diff <(comparable "$current") <(comparable "$merged") || true
  fi
  for i in ${stale_hooks[@]+"${stale_hooks[@]}"}; do
    if [ -d "${hook_dsts[$i]}" ]; then
      echo "apply-claude-guard: ${hook_dsts[$i]} is a directory, or a link to one, not a copy of ${hook_srcs[$i]}"
    elif at=$(in_checkout "${hook_dsts[$i]}"); then
      echo "apply-claude-guard: ${hook_dsts[$i]} resolves inside this checkout ($at)"
    elif [ -L "${hook_dsts[$i]}" ]; then
      echo "apply-claude-guard: ${hook_dsts[$i]} is a link, not a copy of ${hook_srcs[$i]}"
    else
      echo "apply-claude-guard: ${hook_dsts[$i]} differs from ${hook_srcs[$i]}"
    fi
  done
  for f in ${module_stale[@]+"${module_stale[@]}"}; do
    echo "apply-claude-guard: $module/$f differs from $module_src/$f"
  done
  exit 1
fi

# mv writes into a directory, or a link to one, instead of replacing it, and a
# copy inside this checkout goes with it: stop before anything is written.
for i in ${stale_hooks[@]+"${stale_hooks[@]}"}; do
  [ ! -d "${hook_dsts[$i]}" ] ||
    die "${hook_dsts[$i]} is a directory, or a link to one; move it away, then run this again. Nothing was written."
  if at=$(in_checkout "${hook_dsts[$i]}"); then
    die "${hook_dsts[$i]} resolves inside this checkout ($at); make its directory a real one outside the checkout, then run this again. Nothing was written."
  fi
done

# The hooks go in before the settings that name them: a guard hook entry whose
# file is missing blocks every Bash call, because it fails closed.
for i in ${stale_hooks[@]+"${stale_hooks[@]}"}; do
  dst=${hook_dsts[$i]}
  mkdir -p "$(dirname "$dst")"
  tmp=$(mktemp "$dst.XXXXXX")
  cp "${hook_srcs[$i]}" "$tmp"
  mv "$tmp" "$dst"
  echo "apply-claude-guard: wrote $dst"
done

if [ "$settings_same" = 1 ]; then
  echo "apply-claude-guard: $settings already carries the guard"
  write_record
  install_module
  exit 0
fi

mkdir -p "$(dirname "$settings")"
tmp=$(mktemp "$settings.XXXXXX")
jq . <<<"$merged" >"$tmp"
# Someone may have saved the file since it was read; writing now would drop
# their change.
if [ -e "$settings" ]; then now=$(cksum <"$settings") || now=unreadable; else now=absent; fi
if [ "$now" != "$read_sum" ]; then
  rm -f "$tmp"
  die "$settings changed while this ran; nothing was written, run it again"
fi
wrote="wrote $settings"
if [ -e "$settings" ]; then
  cp -p "$settings" "$settings.guard-backup"
  wrote="$wrote (previous copy: $settings.guard-backup)"
fi
write_record "$pending_record"
mv "$tmp" "$settings"
write_record "$new_record"
echo "apply-claude-guard: $wrote"
install_module
