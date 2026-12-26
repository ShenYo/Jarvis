# shellcheck shell=bash
# Run the independent parts of one suite at the same time, each in a process of
# its own: the suite runs itself once per part, so every part repeats the setup
# and has its own sandbox. Sourced by a suite after it has set its traps and made
# $root:
#
#   run_parts <suite file> <number of parts> <summary function>
#
# In a part it returns, and the suite runs the sections guarded by `in_part N`,
# then ends with `part_done`. In the first process it does not return: it starts
# the parts, prints each one's whole output in order, sets `total` and `fails` to
# their sums and exits with the summary function's status.

in_part() { [ "${JARVIS_TEST_PART:-}" = "$1" ]; }

# part_done <cases> <failures>: the last thing a part does. The record says it got
# this far; without it the part counts as failed, whatever it exited with.
part_done() {
  printf '%s %s\n' "$1" "$2" >"$JARVIS_TEST_RECORD"
  if [ "$2" -gt 0 ]; then exit 1; fi
  exit 0
}

# Each part leads a process group, so this reaches what it started too. Wait for
# them: each removes its own sandbox on the way out.
stop_parts() {
  local pid
  for pid in ${part_pids[@]+"${part_pids[@]}"}; do kill -TERM -- "-$pid" 2>/dev/null; done
  wait
}

run_parts() {
  [ -z "${JARVIS_TEST_PART:-}" ] || return 0
  local suite=$1 count=$2 summary=$3 i rc c f sig
  part_pids=()
  for sig in HUP INT TERM; do trap "stop_parts; trap - $sig; kill -$sig \$\$" "$sig"; done
  # Job control gives each part its process group, and keeps INT and QUIT from
  # being ignored in it, as they are in a plain background job.
  set -m
  for ((i = 1; i <= count; i++)); do
    JARVIS_TEST_PART=$i JARVIS_TEST_RECORD="$root/part$i.done" bash "$suite" </dev/null >"$root/part$i.out" 2>&1 &
    part_pids[i]=$!
  done
  set +m
  total=0
  fails=0
  for ((i = 1; i <= count; i++)); do
    wait "${part_pids[i]}"; rc=$?
    cat "$root/part$i.out"
    c='' f=''
    [ ! -f "$root/part$i.done" ] || read -r c f <"$root/part$i.done"
    if [ -n "$f" ] && [ "$rc" = "$((f > 0))" ]; then
      total=$((total + c))
      fails=$((fails + f))
    else
      echo "FAIL part $i of $count did not complete (exit $rc)"
      total=$((total + $(grep -cE '^(ok |FAIL)' "$root/part$i.out") + 1))
      fails=$((fails + $(grep -c '^FAIL' "$root/part$i.out") + 1))
    fi
  done
  "$summary"
  exit
}
