#!/usr/bin/env bash
# Bring a machine that already uses Jarvis up to date: pull main, run the setup steps again (bootstrap.sh
# changes only what is out of date) and check the result (doctor.sh).
#
# Run it in your own terminal, or let a Claude Code session run it: guard.json asks you each time. It can
# re-apply the guards that hold an agent back, so from such a session (CLAUDECODE is set) it installs only
# what origin/main holds, and stops at any local change outside the Skills.
#
# Usage: update.sh
#   Exit: 0 up to date; 3 stopped at a person-only step (do it, then run again);
#         1 a step failed, the checkout is not on main or not what an agent may install, or doctor.sh found a
#         problem; 2 usage or internal error.
set -uo pipefail

usage() { sed -n '/^# Usage:/,/2 usage or internal error/s/^# \{0,1\}//p' "$0"; }

# A function, read whole before it runs: the pull may replace this file.
main() {
  case "${1-}" in
    "") ;;
    -h|--help) usage; return 0 ;;
    *) usage >&2; return 2 ;;
  esac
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
  # Skills are linked, not installed, and Orca edits its own there, so .agents/skills does not count.
  if [ -n "${CLAUDECODE:-}" ]; then
    local changed
    changed=$(git -C "$here" diff --name-only origin/main -- . ':(exclude).agents/skills' &&
      git -C "$here" ls-files --others --exclude-standard -- . ':(exclude).agents/skills') || return 2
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
    echo "update: after that step, run this again, not only bootstrap.sh: bash $here/scripts/update.sh" >&2
  fi
  [ "$rc" = 0 ] || return "$rc"
  bash "$here/scripts/doctor.sh" || return $?
  echo "update: done. Start new agent sessions, so that they load what changed."
}

main "$@"; exit
