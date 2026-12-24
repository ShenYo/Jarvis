#!/usr/bin/env bash
# The guard cases shared with Friday, tried on the Jarvis hook, and the checks
# that the runner itself fails when it should (tests/guard-corpus.py).
#
# It needs no Friday checkout and no network. The Friday runner is exercised
# here against a stand-in repository made below; to try the real hooks, run
#   python3 tests/guard-corpus.py friday <Friday checkout> <tag>
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

# Hermetic: an inherited GIT_DIR (a run from a Git hook) would send the stand-in
# repository's commits to the real one, and the user's Git configuration would
# reach them.
for v in $(compgen -e | grep -E '^(GIT_CONFIG_|GIT_AUTHOR_|GIT_COMMITTER_)'); do unset "$v"; done
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
run="$repo/tests/guard-corpus.py"
py=$(command -v /usr/bin/python3 || command -v python3)
root=
cleanup() {
  local rc=$?
  cd / 2>/dev/null || true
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
root=$(mktemp -d "${TMPDIR:-/tmp}/guard-corpus-test.XXXXXX") && [ -n "$root" ] || exit 1

fails=0
passed=0
ok() { passed=$((passed + 1)); printf 'ok   %s\n' "$1"; }
no() { fails=$((fails + 1)); printf 'FAIL %s\n' "$1"; }

# must_fail <label> <text the output must hold> <command...>
must_fail() {
  local label=$1 want=$2 out rc
  shift 2
  out=$("$@" 2>&1); rc=$?
  if [ "$rc" -ne 0 ] && [[ $out == *"$want"* ]]; then
    ok "$label"
  else
    no "$label (exit $rc, wanted '$want'): $out"
  fi
}

echo "== the corpus on the Jarvis hook"
if "$py" "$run" jarvis; then ok "every Jarvis answer is the expected one"; else no "the Jarvis hook disagrees with the cases"; fi
if "$py" "$run" table --check; then ok "the differences table matches the cases"; else no "the differences table is out of date"; fi

echo "== a case file that is wrong fails, naming the case"
good='{"id": "a", "command": "git status", "jarvis": "allow", "friday": "allow"}'
bad() { # <label> <expected text> <line...>
  local label=$1 want=$2
  shift 2
  printf '%s\n' "$@" >"$root/cases.jsonl"
  must_fail "$label" "$want" "$py" "$run" --cases "$root/cases.jsonl" jarvis
}
bad "a wrong expected outcome" "FAIL a [jarvis]: expected block, got allow" \
  '{"id": "a", "command": "git status", "jarvis": "block", "friday": "block"}'
bad "a guard that starts to block an instruction-only case" "FAIL a [jarvis]: expected allow, got block" \
  '{"id": "a", "command": "git reset --hard", "jarvis": "instruction-only", "friday": "instruction-only"}'
bad "differing outcomes without a reason" "case a: the outcomes differ and no reason is given" \
  '{"id": "a", "command": "git status", "jarvis": "allow", "friday": "block"}'
bad "an id used twice" "case a: this id is used twice" "$good" "$good"
bad "a missing field" "case a: missing field: friday" \
  '{"id": "a", "command": "git status", "jarvis": "allow"}'
bad "an unknown field" "case a: unknown field: expect" \
  '{"id": "a", "command": "git status", "jarvis": "allow", "friday": "allow", "expect": "allow"}'
bad "a field written twice" "field written twice: jarvis" \
  '{"id": "a", "command": "git status", "jarvis": "block", "jarvis": "allow", "friday": "allow"}'
bad "an outcome Friday cannot give" "case a: friday must be one of" \
  '{"id": "a", "command": "git status", "jarvis": "ask", "friday": "ask"}'
bad "a line that is not JSON" "line 1:" 'not json'
bad "a file with no case" "holds no case" ''
printf '%s\n' "$good" >"$root/cases.jsonl"
printf 'stale\n' >"$root/table.md"
must_fail "a stale table" "does not match the cases" \
  "$py" "$run" --cases "$root/cases.jsonl" table --check --file "$root/table.md"

echo "== a weakened Jarvis hook fails"
hook="$repo/.agents/claude-guard/bash-guard.py"
# Take out one rule: reset --hard is no longer refused. The edit must apply.
if "$py" - "$hook" "$root/bash-guard.py" <<'EOF'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
rule = '(("--hard", 4), ("--merge", 4)'
if text.count(rule) != 1:
    sys.exit(f"the rule to take out is not there once: {rule}")
open(sys.argv[2], "w", encoding="utf-8").write(text.replace(rule, '(("--merge", 4)'))
EOF
then
  must_fail "the hook without its reset --hard rule" "FAIL reset-hard [jarvis]: expected block, got allow" \
    "$py" "$run" jarvis --hook "$root/bash-guard.py"
else
  no "could not make the weakened hook"
fi

echo "== a refusal that no rule stands behind fails"
printf '%s\n' '{"id": "unread", "command": "gh api -X PUT repos/o/r/contents/a --input no-such.json", "jarvis": "block", "friday": "instruction-only", "reason": "x"}' >"$root/cases.jsonl"
must_fail "a refusal only about a body that cannot be read" \
  "FAIL unread [jarvis]: expected block, got deny only because" \
  "$py" "$run" --cases "$root/cases.jsonl" jarvis

printf '%s\n' '{"id": "mixed", "command": "gh pr merge 12 --auto && git push origin \"$b\"", "jarvis": "block", "friday": "instruction-only", "reason": "x"}' >"$root/cases.jsonl"
must_fail "an auto-merge beside a push that was only not read" \
  "FAIL mixed [jarvis]: expected block, got deny only because" \
  "$py" "$run" --cases "$root/cases.jsonl" jarvis

echo "== the Friday runner, on a stand-in repository"
must_fail "no checkout named: it says how to call it" "usage:" "$py" "$run" friday
fake="$root/friday"
git init -q -b main "$fake"
mkdir -p "$fake/payload/.agents/hooks"
stand_in() { # <tag> <body of both hooks>
  local name
  for name in guard-collaborative-git.sh guard-protected-paths.sh; do
    printf '#!/bin/bash\ncat >/dev/null\n%s\n' "$2" >"$fake/payload/.agents/hooks/$name"
  done
  git -C "$fake" add payload
  git -C "$fake" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m "$1"
  git -C "$fake" tag "$1"
}
stand_in open 'exit 0'
stand_in shut 'echo "BLOCKED: stand-in" >&2; exit 2'
stand_in silent 'exit 2'
stand_in broken 'exit 1'
printf '%s\n' \
  '{"id": "harmless", "command": "git status", "jarvis": "allow", "friday": "allow"}' \
  '{"id": "refused", "command": "git push -f", "jarvis": "block", "friday": "block"}' >"$root/cases.jsonl"
must_fail "a guard that lets everything through" "FAIL refused [friday open]: expected block, got allow" \
  "$py" "$run" --cases "$root/cases.jsonl" friday "$fake" open
must_fail "a guard that refuses everything" "FAIL harmless [friday shut]: expected allow, got block" \
  "$py" "$run" --cases "$root/cases.jsonl" friday "$fake" shut
must_fail "a refusal without its BLOCKED: line" "exit 2 without a BLOCKED: line" \
  "$py" "$run" --cases "$root/cases.jsonl" friday "$fake" silent
must_fail "a hook that exits with an error" "got error" \
  "$py" "$run" --cases "$root/cases.jsonl" friday "$fake" broken
must_fail "a tag the checkout does not hold" "at tag v0.0.0" "$py" "$run" friday "$fake" v0.0.0

if [ "$fails" -eq 0 ]; then
  echo "all $passed guard-corpus checks passed"
else
  echo "$fails of $((passed + fails)) guard-corpus checks failed"
  exit 1
fi
