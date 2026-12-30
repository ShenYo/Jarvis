#!/usr/bin/env bash
# Bring a machine that already uses Jarvis up to date: pull main, run the setup steps again (bootstrap.sh
# changes only what is out of date) and check the result (doctor.sh).
#
# Run it in your own terminal, or let a Claude Code session run it with --agent. It can re-apply the guards
# that hold an agent back, so such a session (CLAUDECODE is set) must pass --agent, on which guard.json asks
# you however the command is spelled, and it installs only what origin/main holds.
#
# Usage: update.sh [--agent]
#   Exit: 0 up to date; 3 stopped at a person-only step (do it, then run again);
#         1 a step failed, the checkout is not on main or not what an agent may install, or doctor.sh found a
#         problem; 2 usage or internal error.
set -uo pipefail

usage() { sed -n '/^# Usage:/,/2 usage or internal error/s/^# \{0,1\}//p' "$0"; }

# A function, read whole before it runs: the pull may replace this file.
main() {
  case "${1-}" in
    ""|--agent) ;;
    -h|--help) usage; return 0 ;;
    *) usage >&2; return 2 ;;
  esac
  if [ -n "${CLAUDECODE:-}" ] && [ "${1-}" != --agent ]; then
    echo "update: from a Claude Code session, run: bash ~/.Jarvis/scripts/update.sh --agent (the owner is asked)" >&2
    return 2
  fi
  # The question is only asked once guard.json's rule for it is installed.
  if [ "${1-}" = --agent ] && ! jq -e '.permissions.ask | index("Bash(*update.sh*--agent*)")' \
    "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" >/dev/null 2>&1; then
    echo "update: the rule that asks the owner about --agent is not installed yet; the owner runs this once in their own terminal: bash ~/.Jarvis/scripts/update.sh" >&2
    return 1
  fi
  local here branch
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P) || return 2
  branch=$(git -C "$here" symbolic-ref --short -q HEAD)
  if [ "$branch" != main ]; then
    echo "update: $here is on '${branch:-a detached HEAD}', not main; switch to main, then run this again" >&2
    return 1
  fi
  if ! git -C "$here" pull --ff-only; then
    echo "update: could not pull; look at this checkout's local commits and edits before anything else" >&2
    return 1
  fi
  if [ -n "$(git -C "$here" rev-list -n 1 origin/main..HEAD)" ]; then
    echo "update: note: main has local commits that origin/main does not have" >&2
  fi
  # Orca edits its own Skills in place, so an edit to a Skill that main has does not count; a new Skill does.
  if [ "${1-}" = --agent ]; then
    local changed
    changed=$(git -C "$here" diff --name-only origin/main -- . ':(exclude).agents/skills' &&
      git -C "$here" diff --name-only --diff-filter=m origin/main -- .agents/skills &&
      git -C "$here" ls-files --others --exclude-standard) || return 2
    if [ -n "$changed" ]; then
      echo "update: an agent installs only what origin/main holds, and these files differ from it:" >&2
      printf '%s\n' "$changed" | sed 's/^/  /' >&2
      echo "update: nothing was installed; the owner can look at them and run this in their own terminal" >&2
      return 1
    fi
  fi
  bash "$here/scripts/bootstrap.sh"
  local rc=$?
  if [ "$rc" = 3 ]; then
    echo "update: after that step, run this again, not only bootstrap.sh: bash $here/scripts/update.sh${1:+ $1}" >&2
  fi
  [ "$rc" = 0 ] || return "$rc"
  bash "$here/scripts/doctor.sh" || return $?
  echo "update: done. Start new agent sessions, so that they load what changed."
}

main "$@"; exit
