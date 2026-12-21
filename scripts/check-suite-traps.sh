#!/usr/bin/env bash
# Check that every suite under tests/ that makes a sandbox sets its EXIT, HUP,
# INT and TERM traps before its first sandbox `mktemp`.
#
# A sandbox made before the traps exist is left behind by a signal that lands
# in between (#165, #167). The first sandbox is the first line of a suite that
# names mktemp, in any form; the cleanup pattern is `trap cleanup EXIT` and
# `for sig in HUP INT TERM; do trap ...`, both above it. Comment lines do not
# count. It checks the order of the lines, not what the traps do.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
dir=${1:-$repo/tests}
fail=0
seen=0

for suite in "$dir"/*.sh; do
  [ -e "$suite" ] || continue
  seen=1
  name=$(basename "$suite")
  verdict=$(awk '
    /^[[:space:]]*#/ { next }
    /^trap [^ ]+ EXIT/ { exit_trap = 1 }
    /^for [a-z]+ in HUP INT TERM; do trap / { sig_traps = 1 }
    /mktemp/ {
      if (exit_trap && sig_traps) print "ok"
      else print "MISSING line " NR ": " (exit_trap ? "" : "EXIT ") (sig_traps ? "" : "HUP/INT/TERM ") "trap not set before the first mktemp"
      found = 1; exit
    }
    END { if (!found) print "none" }
  ' "$suite")
  case "$verdict" in
    ok)   echo "ok        $name" ;;
    none) echo "ok        $name (makes no sandbox)" ;;
    *)    echo "TRAP      $name: $verdict"; fail=1 ;;
  esac
done
[ "$seen" = 1 ] || { echo "no suite found in $dir" >&2; exit 1; }
exit "$fail"
