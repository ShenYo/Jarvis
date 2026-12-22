#!/usr/bin/env bash
# Tests for scripts/dispatch-usage.py, run on fixture transcripts in a
# throwaway sandbox. Set SCRIPT_UNDER_TEST=<path> to run another copy of the
# script (how a mutant is checked).
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script=${SCRIPT_UNDER_TEST:-$repo/scripts/dispatch-usage.py}
# Remove the sandbox on exit unless JARVIS_TEST_KEEP=1: the guard checks the
# commands an agent runs, not what a test script does inside itself, so the
# cleanup trap does not step around it (#165, #167). Setting the traps before
# mktemp narrows the startup window but does not close it: a signal that lands
# inside mktemp can still leave the directory behind. A trapped signal clears
# its own trap and re-raises itself; bash then runs cleanup as the EXIT trap,
# and the run still dies by that signal.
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
root=$(mktemp -d "${TMPDIR:-/tmp}/dispatch-usage-test.XXXXXX") && [ -n "$root" ] || exit 1
echo "sandbox: $root"

fails=0
total=0
# expect <name> <status> <pattern>... -- <args>: run the script, check its exit
# status, and that stdout+stderr match each pattern (a leading ! must not).
expect() {
  local name=$1 want=$2; shift 2
  local patterns=()
  while [ "$1" != "--" ]; do patterns+=("$1"); shift; done
  shift
  local out status ok=1
  out=$(python3 -I "$script" "$@" 2>&1); status=$?
  total=$((total + 1))
  [ "$status" = "$want" ] || { ok=0; echo "  exit $status, wanted $want"; }
  for p in "${patterns[@]}"; do
    if [ "${p#!}" != "$p" ]; then
      grep -qF -- "${p#!}" <<<"$out" && { ok=0; echo "  unexpected: ${p#!}"; }
    else
      grep -qF -- "$p" <<<"$out" || { ok=0; echo "  missing: $p"; }
    fi
  done
  if [ "$ok" = 1 ]; then echo "ok   $name"; else echo "FAIL $name"; echo "$out" | sed 's/^/  | /'; fails=$((fails + 1)); fi
}

# usage <id> <model> <input> <write5m> <write1h> <read> <output> [sidechain]
usage() {
  printf '{"type":"assistant","isSidechain":%s,"message":{"id":"%s","model":"%s","usage":{"input_tokens":%s,"cache_creation_input_tokens":%s,"cache_creation":{"ephemeral_5m_input_tokens":%s,"ephemeral_1h_input_tokens":%s},"cache_read_input_tokens":%s,"output_tokens":%s}}}\n' \
    "${8:-false}" "$1" "$2" "$3" $(($4 + $5)) "$4" "$5" "$6" "$7"
}

session="$root/s1.jsonl"
mkdir -p "$root/s1/subagents"
{
  usage m1 claude-opus-5-5 1 100 0 1000 10
  usage m2 claude-opus-5-5 2 200 50 2000 20
  # A sidechain entry in the main file belongs to a sub-agent, not the main thread.
  usage x1 claude-opus-5-5 9000 9000 9000 9000 9000 true
  # Claude Code's own notices carry a synthetic model and do not count.
  usage n1 '<synthetic>' 7777 0 0 0 7777
  echo 'not json'
  printf '%s\n' '{"type":"user","toolUseResult":{"agentId":"aaa111","description":"Review PR #7 | round 1"}}'
} >"$session"
{
  # One request written in two entries: counted once, from the last.
  usage a1 claude-sonnet-5-5 3 300 0 3000 5 true
  usage a1 claude-sonnet-5-5 3 300 0 3000 30 true
  usage a2 claude-sonnet-5-5 4 400 0 4000 40 true
} >"$root/s1/subagents/agent-aaa111.jsonl"
# No 5m/1h breakdown: the whole cache write counts as 5-minute.
printf '%s\n' '{"type":"assistant","isSidechain":true,"message":{"id":"b1","model":"claude-haiku-5-5","usage":{"input_tokens":5,"cache_creation_input_tokens":500,"cache_read_input_tokens":5000,"output_tokens":50}}}' \
  >"$root/s1/subagents/agent-bbb222.jsonl"
# A headless run's transcript: no subagents directory.
usage h1 claude-opus-5-5 6 600 0 6000 60 >"$root/h1.jsonl"

expect "main thread skips sidechain, synthetic and broken lines" 0 \
  "| main s1 | claude-opus-5-5 | 2 | 3 | 300 | 50 | 3,000 | 30 |" "!9,000" "!7,777" -- "$session"
expect "duplicate request counted once, from its last entry" 0 \
  "| claude-sonnet-5-5 | 2 | 7 | 700 | 0 | 7,000 | 70 |" -- "$session"
expect "description from the Agent result, | made safe" 0 \
  "| agent aaa111 (Review PR #7 ? round 1) |" -- "$session"
expect "no breakdown counts as 5-minute write" 0 \
  "| agent bbb222 | claude-haiku-5-5 | 1 | 5 | 500 | 0 | 5,000 | 50 |" -- "$session"
expect "total row sums every row" 0 \
  "| total | - | 5 | 15 | 1,500 | 50 | 15,000 | 150 |" -- "$session"
expect "--agent shows only that sub-agent, agent- prefix accepted" 0 \
  "| agent bbb222 |" "!| main s1" "!aaa111" "!| total" -- --agent agent-bbb222 "$session"
expect "headless transcript is one row" 0 \
  "| main h1 | claude-opus-5-5 | 1 | 6 | 600 | 0 | 6,000 | 60 |" "!| total" -- "$root/h1.jsonl"
# Sub-agents that started their own sit flat beside them; meta.json names the parent.
nested="$root/n1.jsonl"
mkdir -p "$root/n1/subagents"
usage n-main claude-opus-5-5 1 0 0 0 1 >"$nested"
for a in top child grandchild other; do
  usage "$a" claude-opus-5-5 1 0 0 0 1 true >"$root/n1/subagents/agent-$a.jsonl"
done
printf '{"parentAgentId":"top","description":"child job"}' >"$root/n1/subagents/agent-child.meta.json"
printf '{"parentAgentId":"child"}' >"$root/n1/subagents/agent-grandchild.meta.json"
printf 'not json' >"$root/n1/subagents/agent-other.meta.json"
expect "--agent takes in the sub-agents it started, at any depth" 0 \
  "| agent top |" "| agent child (child job) |" "| agent grandchild |" \
  "| total | - | 3 | 3 | 0 | 0 | 0 | 3 |" "!agent other" -- --agent top "$nested"
expect "a nested sub-agent alone does not bring its parent" 0 \
  "| agent child (child job) |" "| agent grandchild |" "!agent top" -- --agent child "$nested"
expect "unknown agent exits 1" 1 "no sub-agent zzz" -- --agent zzz "$session"
expect "missing transcript exits 1" 1 "no transcript at" -- "$root/none.jsonl"
expect "no transcript given exits 2" 2 "Usage:" --
expect "unknown option exits 2" 2 "Usage:" -- --json "$session"

if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
