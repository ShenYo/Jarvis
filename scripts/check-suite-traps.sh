#!/usr/bin/env bash
# Check that every suite under tests/ that makes a sandbox sets its EXIT, HUP,
# INT and TERM traps before its first sandbox `mktemp`.
#
# A sandbox made before the traps exist is left behind by a signal that lands
# in between (#165, #167). The first sandbox is the first line of a suite that
# assigns the output of mktemp at the start of the line; the cleanup pattern
# is `trap cleanup EXIT` and `for sig in HUP INT TERM; do trap ...`, both
# above it. Comment lines do not count.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
dir=${1:-$repo/tests}
fail=0

for suite in "$dir"/*.sh; do
  [ -e "$suite" ] || continue
  name=$(basename "$suite")
  verdict=$(awk '
    /^[[:space:]]*#/ { next }
    /^trap [^ ]+ EXIT/ { exit_trap = 1 }
    /^for [a-z]+ in HUP INT TERM; do trap / { sig_traps = 1 }
    /^[A-Za-z_][A-Za-z_0-9]*=\$\(mktemp/ {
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
exit "$fail"
