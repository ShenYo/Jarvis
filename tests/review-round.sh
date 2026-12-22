#!/usr/bin/env bash
# Tests for .agents/claude-guard/review-round.py, run in a throwaway sandbox.
# Set HOOK=<path> to point the test at another copy of the hook (how a mutant
# is checked).
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
hook=${HOOK:-$repo/.agents/claude-guard/review-round.py}
loop_doc="$repo/docs/dispatch/review-loop.md"
root=
cleanup() {
  local rc=$?
  if [ -n "${root:-}" ]; then
    if [ "${JARVIS_TEST_KEEP:-0}" = 1 ]; then
      echo "kept sandbox: $root" >&2
    else
      chmod -R -- u+rwx "$root" 2>/dev/null || true
      if ! rm -rf -- "$root"; then
        echo "FAIL could not remove the sandbox $root" >&2
        [ "$rc" -eq 0 ] && exit 1
      fi
    fi
  fi
  return "$rc"
}
trap cleanup EXIT
for sig in HUP INT TERM; do trap "trap - $sig; kill -$sig \$\$" "$sig"; done
root=$(mktemp -d "${TMPDIR:-/tmp}/review-round-test.XXXXXX") && [ -n "$root" ] || exit 1

fails=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name, then a command that must succeed
  local name=$1; shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}

out=""; err=""; rc=0
run() { # JSON on stdin of the hook; sets out, err and rc
  out=$(printf '%s' "$1" | python3 -I "$hook" 2>"$root/err"); rc=$?
  err=$(cat "$root/err")
}
agent() { run "$(jq -nc --arg t "$1" '{hook_event_name:"PreToolUse",tool_name:"Agent",tool_input:{description:"review",prompt:$t,subagent_type:"general-purpose"}}')"; }
send() { run "$(jq -nc --arg t "$1" '{hook_event_name:"PreToolUse",tool_name:"SendMessage",tool_input:{to:"reviewer",summary:"next round",message:$t}}')"; }
field() { jq -r ".hookSpecificOutput.$1 // empty" <<<"$out" 2>/dev/null; }
silent() { test "$rc:$out:$err" = "0::"; }
# The last round: context only, no decision.
reminds() {
  test "$rc:$err" = "0:" && test "$(field hookEventName)" = PreToolUse && test -z "$(field permissionDecision)" &&
    [[ $(field additionalContext) == *"Round check: round $1 is the last"* ]]
}
# Over the limit: deny, and the reason asks for exactly the lines named.
denies() {
  test "$rc:$err" = "0:" && test "$(field hookEventName)" = PreToolUse && test "$(field permissionDecision)" = deny &&
    [[ $(field permissionDecisionReason) == *"Round check: round "* ]]
}
asks_for() { # exactly these labels, in the lines of the refusal
  local got
  got=$(field permissionDecisionReason | sed -nE 's/^(Round check [0-9]|Owner approval): <.*>$/\1/p' | tr '\n' ,)
  [ "$got" = "$1" ] || { echo "     asked for: $got" >&2; return 1; }
}
all_four="Round check 1,Round check 2,Round check 3,Owner approval,"

line() { printf 'Review the PR.\nClass: %s, round %s of %s; report as usual.\n' "$1" "$2" "$3"; }

# 1. Below the limit, or no line: nothing.
for t in "safety 1 3" "safety 2 3" "rules 1 2" "code 2 3" "code 0 3"; do
  read -r c n m <<<"$t"
  agent "$(line "$c" "$n" "$m")"; check "Agent, $c round $n of $m: silent" silent
  send "$(line "$c" "$n" "$m")"; check "SendMessage, $c round $n of $m: silent" silent
done
agent "Fix the bug in parser.py."; check "Agent, no Class line: silent" silent
send "Round 4 is done."; check "SendMessage, no Class line: silent" silent
agent 'Class: <safety | rules | code>, round <n> of <max>; see "How many rounds".'
check "the template's unfilled Class line: silent" silent

# 2. The last round the class allows: let through, with the check as context.
for t in "safety 3" "rules 2" "code 3"; do
  read -r c n <<<"$t"
  agent "$(line "$c" "$n" "$n")"; check "Agent, $c round $n, the last: context" reminds "$n"
  send "$(line "$c" "$n" "$n")"; check "SendMessage, $c round $n, the last: context" reminds "$n"
done
agent "$(line safety 3 3)"
questions() {
  local c; c=$(field additionalContext)
  [[ $c == *"1. What harm could remain"* && $c == *"2. How large is the fix"* &&
     $c == *"3. Does the fix change behaviour"* && $c == *"Recommend closing"* ]]
}
check "the context holds the three questions and the default" questions

# 3. A round over the limit: refused.
for t in "safety 4" "rules 3" "code 4" "safety 12"; do
  read -r c n <<<"$t"
  agent "$(line "$c" "$n" "$n")"; check "Agent, $c round $n: denied" denies
  check "Agent, $c round $n: asks for all four lines" asks_for "$all_four"
  send "$(line "$c" "$n" "$n")"; check "SendMessage, $c round $n: denied" denies
done

# The limit comes from the class, not from the <max> in the text.
agent "$(line safety 4 4)"; check "safety round 4 of 4: over the limit of 3" denies
agent "$(line rules 3 3)"; check "rules round 3 of 3: over the limit of 2" denies
agent "$(line rules 2 5)"; check "rules round 2 of 5: the last round all the same" reminds 2
agent "$(line code 3 9)"; check "code round 3 of 9: the last round all the same" reminds 3
agent "$(line safety 3 2)"; check "safety round 3 of 2: within the class limit" reminds 3

# Where the line stands.
agent "Give each blocker its scenario. Class: safety, round 4 of 3; say if another fits."
check "the line in the middle of a line: found" denies
agent "$(printf 'Class: safety,\nround 4 of 3')"; check "the line wrapped over two lines: found" denies
agent "$(printf 'Class:\nsafety, round\n4 of 3')"; check "the line wrapped after Class: and round: found" denies
agent "class: Safety, Round 4 of 3"; check "the line in another case: found" denies
agent "$(printf 'Class: safety, round 1 of 3 (earlier)\nClass: safety, round 4 of 3')"
check "two Class lines: the higher round counts" denies
agent "$(printf 'Class: safety, round 4 of 3\nClass: safety, round 1 of 3')"
check "two Class lines, higher first: the higher round counts" denies

# The answers and the approval.
base="$(line safety 4 3)"
one="Round check 1: nothing ordinary use reaches"
two="Round check 2: 4 lines, each with a test"
three="Round check 3: no"
own="Owner approval: \"run round 4\", today"
with() { printf '%s\n' "$base" "$@"; }
agent "$(with "$one" "$two" "$three" "$own")"; check "Agent, over the limit with all four: silent" silent
send "$(with "$one" "$two" "$three" "$own")"; check "SendMessage, over the limit with all four: silent" silent
agent "$(with "$two" "$three" "$own")"; check "answer 1 missing: asks for it alone" asks_for "Round check 1,"
agent "$(with "$one" "$three" "$own")"; check "answer 2 missing: asks for it alone" asks_for "Round check 2,"
agent "$(with "$one" "$two" "$own")"; check "answer 3 missing: asks for it alone" asks_for "Round check 3,"
agent "$(with "$one" "$two" "$three")"; check "approval missing: asks for it alone" asks_for "Owner approval,"
agent "$(with "Round check 1:" "$two" "$three" "$own")"; check "an empty answer does not count" asks_for "Round check 1,"
agent "$(with "Round check 1:   " "$two" "$three" "$own")"; check "an answer of spaces does not count" asks_for "Round check 1,"
agent "$(with "$one" "Round check 2: <size of the fix>" "$three" "$own")"
check "an unfilled <placeholder> does not count" asks_for "Round check 2,"
agent "$(with "$one" "$two" "Round check 3: \`<behaviour changed>\`." "$own")"
check "a placeholder in backticks, with a full stop, does not count" asks_for "Round check 3,"
agent "$(with "$one" "$two" "$three" "Owner approval: <who>, <when>")"
check "two placeholders do not count" asks_for "Owner approval,"
agent "$(with "**Round check 1:** <harm>" "$two" "$three" "$own")"
check "a bold label with a placeholder does not count" asks_for "Round check 1,"
agent "$(with "Round check 1: a \`<<EOF\` word stays unread" "$two" "$three" "$own")"
check "an answer that only holds a < counts" silent
agent "$(with "- $one" "**Round check 2:** small, tested" "> **Round check 3**: no" "  owner approval: yes, today")"
check "list, bold, quote, indented and lower-case labels count" silent
agent "$(with "Round check 1:" "nothing" "$two" "$three" "$own")"
check "an answer on the next line does not count" asks_for "Round check 1,"
agent "$(with "Answer Round check 1: nothing" "$two" "$three" "$own")"
check "a label in the middle of a line does not count" asks_for "Round check 1,"
agent "$(with "Round check 1: <harm>" "$one" "$two" "$three" "$own")"
check "a filled line counts beside an unfilled one" silent

# The refusal says what to add, and pasting it back unfilled is not enough.
agent "$base"; reason=$(field permissionDecisionReason)
agent "$(with "$reason")"; check "the refusal pasted back unfilled: still denied" asks_for "$all_four"
agent "$(with "$(sed 's/<[^<>]*>/done/' <<<"$reason")")"; check "the refusal's lines filled in: accepted" silent

# The form as the review loop writes it: unfilled it is refused, filled it passes.
form=$(awk '/^ *```text$/ { f = 1; b = ""; next } /^ *```$/ { if (f && b ~ /Round check 1:/) printf "%s", b; f = 0 }
            f { b = b $0 "\n" }' "$loop_doc")
check "review-loop.md holds the four lines" test "$(grep -cE '^ *(Round check [123]|Owner approval): <' <<<"$form")" = 4
agent "$(with "$form")"; check "the documented form, unfilled: denied for all four" asks_for "$all_four"
agent "$(with "$(sed 's/<[^<>]*>/done/' <<<"$form")")"; check "the documented form, filled: accepted" silent

# Which field, which tool.
run "$(jq -nc --arg t "$(line safety 4 3)" '{tool_name:"Agent",tool_input:{description:$t,message:$t,prompt:"go"}}')"
check "Agent: only the prompt is read" silent
run "$(jq -nc --arg t "$(line safety 4 3)" '{tool_name:"SendMessage",tool_input:{summary:$t,prompt:$t,message:"go"}}')"
check "SendMessage: only the message is read" silent
run "$(jq -nc --arg t "$(line safety 4 3)" '{tool_name:"Bash",tool_input:{command:$t,prompt:$t,message:$t}}')"
check "another tool: silent" silent

# Malformed input: the hook advises, so it says nothing and exits 0.
for bad in '' 'not json' '[]' '"text"' '{}' '{"tool_name":"Agent"}' '{"tool_name":"Agent","tool_input":null}' \
           '{"tool_name":"Agent","tool_input":{}}' '{"tool_name":"Agent","tool_input":{"prompt":7}}' \
           '{"tool_name":["Agent"],"tool_input":{"prompt":"x"}}' \
           '{"tool_name":"SendMessage","tool_input":{"message":{"type":"shutdown_request"}}}'; do
  run "$bad"
  check "malformed input ${bad:-(empty)}: silent, exit 0" silent
done
printf '{"tool_name":"Agent","tool_input":{"prompt":"caf\351"}}' >"$root/latin1.json"
out=$(python3 -I "$hook" <"$root/latin1.json" 2>"$root/err"); rc=$?; err=$(cat "$root/err")
check "input that is not UTF-8: silent, exit 0" silent

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all passed"
