#!/usr/bin/env bash
# Behaviour tests for tests/lib/parts.sh, which decides whether a suite that
# runs in parts passed. Each case runs a small suite of three parts.
#
# PARTS_UNDER_TEST=<path> runs another copy of the helper, so a mutated copy can
# be shown to fail this test.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export LIB="${PARTS_UNDER_TEST:-$repo/tests/lib/parts.sh}"
root=
cleanup() {
  local rc=$?
  [ -z "${root:-}" ] || rm -rf -- "$root"
  return "$rc"
}
trap cleanup EXIT
for sig in HUP INT TERM; do trap "trap - $sig; kill -$sig \$\$" "$sig"; done
root=$(mktemp -d "${TMPDIR:-/tmp}/parts-test.XXXXXX") && [ -n "$root" ] || exit 1

fails=0
total=0
check() {
  local name=$1
  shift
  total=$((total + 1))
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; sed 's/^/     /' "$dir/out"; fails=$((fails + 1)); fi
}

suite() { # <name> <part 2's commands>; its own sandboxes go in <name>/tmp
  dir="$root/$1"
  mkdir -p "$dir/tmp"
  export DIR=$dir
  cat >"$dir/suite.sh" <<EOF
set -uo pipefail
root=
cleanup() { rm -rf -- "\$root"; }
trap cleanup EXIT
for sig in HUP INT TERM; do trap "trap - \$sig; kill -\$sig \\\$\\\$" "\$sig"; done
root=\$(mktemp -d "\$DIR/tmp/t.XXXXXX") || exit 1
. "\$LIB"
summary() { echo "\$fails of \$total failed"; [ "\$fails" -eq 0 ] || exit 1; }
run_parts "\$0" summary
total=1 fails=0
if in_part 1; then
  echo "ok   one"
fi
if in_part 2; then
  echo "ok   two"
  $2
fi
if in_part 3; then
  echo "ok   three"
  total=2
fi
part_done "\$total" "\$fails"
EOF
}
run() { bash "$dir/suite.sh" >"$dir/out" 2>&1; rc=$?; }
says() { grep -qxF -- "$1" "$dir/out"; }
refused() { [ "$rc" -eq 1 ] && says "$1" && says "$2" && says "ok   one" && says "ok   three"; }
lost="FAIL part 2 of 3 did not complete"

suite pass 'sleep 1'; run
check "every part passes: exit 0, outputs in order, totals added" \
  test "$rc $(tr '\n' ' ' <"$dir/out")" = "0 ok   one ok   two ok   three 0 of 4 failed "
suite failing 'echo "FAIL x"; fails=1'; run
check "a failed case fails the suite" refused "FAIL x" "1 of 4 failed"
suite early 'exit 0'; run
check "a part that exits 0 early fails the suite" refused "$lost (exit 0)" "1 of 5 failed"
suite killed 'kill -9 $$'; run
check "a part that is killed fails the suite" refused "$lost (exit 137)" "1 of 5 failed"
suite words 'echo "abc 0" >"$JARVIS_TEST_RECORD"; exit 0'; run
check "a record that is not two numbers fails the suite" refused "$lost (exit 0)" "1 of 5 failed"
suite short 'echo 1 >"$JARVIS_TEST_RECORD"; exit 0'; run
check "a record with one number fails the suite" refused "$lost (exit 0)" "1 of 5 failed"
suite disagree 'echo "1 0" >"$JARVIS_TEST_RECORD"; exit 1'; run
check "an exit status that disagrees with the record fails the suite" refused "$lost (exit 1)" "1 of 5 failed"
suite none :
sed 's/^if in_part .*/if false; then/' "$dir/suite.sh" >"$dir/none.sh" && mv "$dir/none.sh" "$dir/suite.sh"; run
no_parts() { [ "$rc" -eq 1 ] && says "FAIL no part found in $dir/suite.sh"; }
check "a suite whose sections are not found fails" no_parts
suite int 'trap "echo \"ok   got INT\"" INT; kill -INT $$'; run
gets_int() { [ "$rc" -eq 0 ] && says "ok   got INT"; }
check "INT is not ignored in a part" gets_int

# Interrupted while part 2 is busy: it finishes its command, nothing is left, and
# the log holds what each part had printed.
stopped() {
  [ "$rc" -eq "$1" ] && says "ok   two" && says "ok   three" && [ -e "$dir/finished" ] \
    && ! kill -0 "$(cat "$dir/pid")" 2>/dev/null && [ -z "$(ls -A "$dir/tmp")" ]
}
for s in HUP:129 INT:130 TERM:143; do
  suite "stop-${s%:*}" 'echo $$ >"$DIR/pid"; bash -c "touch \"\$DIR/busy\"; sleep 4; touch \"\$DIR/finished\""; sleep 60'
  # Job control, or the suite would start with INT ignored.
  set -m
  bash "$dir/suite.sh" >"$dir/out" 2>&1 &
  pid=$!
  set +m
  for ((i = 0; i < 100; i++)); do [ -e "$dir/busy" ] && break; sleep 0.1; done
  sleep 1
  kill "-${s%:*}" "$pid"
  wait "$pid"; rc=$?
  check "${s%:*}: every part stops after its current command, and its output is shown" stopped "${s#*:}"
done

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
