#!/usr/bin/env bash
# Install the personal guard and session-notes hooks as user-level agy hooks.
#
# Both agy CLI and Antigravity IDE share ~/.gemini/config/hooks.json.
# .agents/claude-guard/bash-guard.py (run with --agy) is installed as
# ~/.gemini/config/hooks/jarvis-guard.py for PreToolUse, and
# .agents/claude-guard/session-notes.py (run with --agy) is installed as
# ~/.gemini/config/hooks/jarvis-session-notes.py for SessionStart, and
# .agents/claude-guard/agy-idle.py as ~/.gemini/config/hooks/jarvis-agy-idle.py
# for Stop (saves and compacts an idle session on agy's shared server); all live inside the
# top-level named group "jarvis-guard" merged into ~/.gemini/config/hooks.json.
# The hooks are copied, never linked, so a session keeps them on a machine where
# this repository is absent or broken.
#
# hooks.json belongs to the person and to other tools (herdr and orca-status
# keep top-level groups there). Every top-level key other than "jarvis-guard"
# stays exactly as it is.
#
# The file is parsed with jq, which keeps only the last of a key that appears
# twice in one object.
#
# Usage: apply-agy-guard.sh [--check]
#   (none)   install or update the guard
#   --check  change nothing; exit 0 when the hooks and hooks.json already carry
#            the guard, 1 when applying would change something or a hook path
#            needs fixing by hand, 2 on error.
set -euo pipefail

usage() { sed -n '/^# Usage:/,/2 on error\./s/^# \{0,1\}//p' "$0"; }

check=0
for a in "$@"; do
  case "$a" in
    -h|--help) [ "$#" = 1 ] || { usage >&2; exit 2; }; usage; exit 0 ;;
    --check) [ "$check" = 0 ] || { usage >&2; exit 2; }; check=1 ;;
    *) usage >&2; exit 2 ;;
  esac
done

die() { printf 'apply-agy-guard: %s\n' "$*" >&2; exit 2; }

command -v jq >/dev/null || die "jq is required"

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
agy_home="$HOME/.gemini/config"
hooks_json="$agy_home/hooks.json"
hook_srcs=("$here/.agents/claude-guard/bash-guard.py" "$here/.agents/claude-guard/session-notes.py"
           "$here/.agents/claude-guard/agy-idle.py")
hook_dsts=("$agy_home/hooks/jarvis-guard.py" "$agy_home/hooks/jarvis-session-notes.py"
           "$agy_home/hooks/jarvis-agy-idle.py")
for src in "${hook_srcs[@]}"; do
  [ -f "$src" ] || die "$src is missing"
done

# Write through links, to the end of the chain, so a file kept by a dotfiles
# manager stays where that manager put it.
hops=0
while [ -L "$hooks_json" ]; do
  hops=$((hops + 1))
  [ "$hops" -le 40 ] || die "$hooks_json: too many levels of links"
  target=$(readlink "$hooks_json")
  case "$target" in /*) ;; *) target="$(dirname "$hooks_json")/$target" ;; esac
  hooks_json="$target"
done

# The file is read once, into a copy, and everything below (the parse, and the
# checksum the concurrent-change check compares against) is of those bytes.
# Setting the traps before mktemp narrows the startup window for the snapshot
# file (a signal inside mktemp can still leave it behind).
snapshot=
trap '[ -z "${snapshot:-}" ] || rm -f -- "$snapshot"' EXIT
for sig in HUP INT TERM; do trap "trap - $sig; kill -$sig \$\$" "$sig"; done
snapshot=$(mktemp "${TMPDIR:-/tmp}/apply-agy-guard.XXXXXX")
if [ -e "$hooks_json" ]; then
  cp "$hooks_json" "$snapshot"
  jq -s -e 'length == 1 and (.[0] | type) == "object"' "$snapshot" >/dev/null 2>&1 ||
    die "$hooks_json is not a single JSON object; fix it by hand first, nothing was changed"
  current=$(cat "$snapshot")
  read_sum=$(cksum <"$snapshot")
else
  current='{}'
  read_sum=absent
fi

# What agy runs. The interpreter is the one macOS ships, with -I so the
# working directory cannot plant a module. The timeout is 10 s: the guard's
# own budget is 6 s (see DEADLINE in bash-guard.py), and an 8 s watchdog
# emits deny before agy's timeout (from agy CLI 1.5.25 at the latest, user
# hooks fail open on error or timeout, so the watchdog is what keeps a slow
# lookup from letting the command through).
cmd='/bin/sh -c '\''py=/usr/bin/python3; [ -x "$py" ] || py=python3; exec "$py" -I "$HOME/.gemini/config/hooks/jarvis-guard.py" --agy'\'''
notes_cmd='/bin/sh -c '\''f="$HOME/.gemini/config/hooks/jarvis-session-notes.py"; [ -f "$f" ] || exit 0; py=/usr/bin/python3; [ -x "$py" ] || py=python3; exec "$py" -I "$f" --agy'\'''
# The idle hook looks at its parent process: exec keeps a shell that agy runs this in from
# staying in between.
idle_cmd='exec /bin/sh -c '\''f="$HOME/.gemini/config/hooks/jarvis-agy-idle.py"; [ -f "$f" ] || exit 0; py=/usr/bin/python3; [ -x "$py" ] || py=python3; exec "$py" -I "$f"'\'''
group=$(jq -n --arg c "$cmd" --arg n "$notes_cmd" --arg i "$idle_cmd" '{
  PreToolUse: [{matcher: "run_command", hooks: [{type: "command", command: $c, timeout: 10}]}],
  SessionStart: [{type: "command", command: $n, timeout: 10}],
  Stop: [{type: "command", command: $i, timeout: 10}]
}')

merged=$(jq --argjson g "$group" '.["jarvis-guard"] = $g' <<<"$current")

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

same=0
[ "$(jq -S . <<<"$current")" = "$(jq -S . <<<"$merged")" ] && same=1
stale_hooks=()
for i in "${!hook_srcs[@]}"; do
  # A link is never current, even to an identical file: cmp follows it, and the
  # hook would be gone when its target moves. Nor is a copy inside this checkout.
  { [ ! -L "${hook_dsts[$i]}" ] && ! in_checkout "${hook_dsts[$i]}" >/dev/null &&
    cmp -s "${hook_srcs[$i]}" "${hook_dsts[$i]}" 2>/dev/null; } || stale_hooks+=("$i")
done

if [ "$check" = 1 ]; then
  bad=0
  if [ "$same" = 1 ] && [ "${#stale_hooks[@]}" = 0 ]; then
    echo "apply-agy-guard: $hooks_json and the hooks in $agy_home/hooks already carry the guard"
  else
    bad=1
    if [ "$same" = 0 ]; then
      echo "apply-agy-guard: $hooks_json differs from the guard:"
      diff <(jq -S . <<<"$current") <(jq -S . <<<"$merged") || true
    fi
    for i in ${stale_hooks[@]+"${stale_hooks[@]}"}; do
      if [ -d "${hook_dsts[$i]}" ]; then
        echo "apply-agy-guard: ${hook_dsts[$i]} is a directory, or a link to one, not a copy of ${hook_srcs[$i]}"
      elif at=$(in_checkout "${hook_dsts[$i]}"); then
        echo "apply-agy-guard: ${hook_dsts[$i]} resolves inside this checkout ($at)"
      elif [ -L "${hook_dsts[$i]}" ]; then
        echo "apply-agy-guard: ${hook_dsts[$i]} is a link, not a copy of ${hook_srcs[$i]}"
      else
        echo "apply-agy-guard: ${hook_dsts[$i]} differs from ${hook_srcs[$i]}"
      fi
    done
  fi
  exit "$bad"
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

# The hooks go in before the entry that names them: on fail-open versions
# (from agy CLI 1.5.25 at the latest), a missing jarvis-guard.py leaves a
# window with no guard; on older versions that block on hook error, it would
# block every run_command.
for i in ${stale_hooks[@]+"${stale_hooks[@]}"}; do
  dst=${hook_dsts[$i]}
  mkdir -p "$(dirname "$dst")"
  tmp=$(mktemp "$dst.XXXXXX")
  cp "${hook_srcs[$i]}" "$tmp"
  mv "$tmp" "$dst"
  echo "apply-agy-guard: wrote $dst"
done

if [ "$same" = 1 ]; then
  echo "apply-agy-guard: $hooks_json already carries the guard"
else
  mkdir -p "$(dirname "$hooks_json")"
  tmp=$(mktemp "$hooks_json.XXXXXX")
  if [ -e "$hooks_json" ]; then
    cp -p "$hooks_json" "$tmp"
  else
    chmod "$(printf '%o' $((0666 & ~$(umask))))" "$tmp"
  fi
  jq . <<<"$merged" >"$tmp"
  if [ -e "$hooks_json" ]; then now=$(cksum <"$hooks_json"); else now=absent; fi
  if [ "$now" != "$read_sum" ]; then
    rm -f "$tmp"
    die "$hooks_json changed while this ran, so it was not written (the hook copies in $agy_home/hooks already were); run it again"
  fi
  wrote="wrote $hooks_json"
  if [ -e "$hooks_json" ]; then
    cp -p "$hooks_json" "$hooks_json.guard-backup"
    wrote="$wrote (previous copy: $hooks_json.guard-backup)"
  fi
  mv "$tmp" "$hooks_json"
  echo "apply-agy-guard: $wrote"
fi
