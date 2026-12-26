# shellcheck shell=bash
# Run the independent parts of one suite at the same time, each in a process of
# its own: the suite runs itself once per part, so every part repeats the setup
# and has its own sandbox. Sourced by a suite after it has set its traps and made
# $root:
#
#   run_parts <suite file> <summary function>
#
# There are as many parts as the highest N among the suite's `if in_part N; then`
# lines, so a section added there cannot be left out.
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

# Tell each part, not what it is running: a part waits for its current command,
# as the suite did before it had parts, and then removes its own sandbox. Killing
# the command as well let a `gh` it had started write there after the removal.
# Then print what no one has seen, so the log of a run that hung ends at the case.
stop_parts() {
  local pid
  for pid in ${part_pids[@]+"${part_pids[@]}"}; do kill -TERM "$pid" 2>/dev/null; done
  wait
  while [ "$shown" -lt "$count" ]; do
    shown=$((shown + 1))
    cat "$root/part$shown.out" 2>/dev/null
  done
}

run_parts() {
  [ -z "${JARVIS_TEST_PART:-}" ] || return 0
  local suite=$1 summary=$2 count shown=0 i rc c f sig
  count=$(sed -n 's/^if in_part \([0-9][0-9]*\); then.*/\1/p' "$suite" | sort -n | tail -n 1)
  [ -n "$count" ] || { echo "FAIL no part found in $suite"; exit 1; }
  part_pids=()
  for sig in HUP INT TERM; do trap "stop_parts; trap - $sig; kill -$sig \$\$" "$sig"; done
  # Job control keeps INT and QUIT from being ignored in a part, as they are in a
  # plain background job.
  set -m
  for ((i = 1; i <= count; i++)); do
    JARVIS_TEST_PART=$i JARVIS_TEST_RECORD="$root/part$i.done" "$BASH" "$suite" </dev/null >"$root/part$i.out" 2>&1 &
    part_pids[i]=$!
  done
  set +m
  total=0
  fails=0
  for ((i = 1; i <= count; i++)); do
    wait "${part_pids[i]}"; rc=$?
    cat "$root/part$i.out"
    shown=$i
    c='' f=''
    [ ! -f "$root/part$i.done" ] || read -r c f <"$root/part$i.done"
    case $c$f in *[!0-9]*) f= ;; esac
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
