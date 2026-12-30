#!/usr/bin/env bash
# Tests for scripts/update.sh. Each case clones a local origin whose bootstrap.sh and doctor.sh are
# stand-ins that record that they ran, so nothing of this machine is read or written.
#
# UPDATE=<path> runs another copy of the script, e.g. a mutant.
# The sandbox is removed on exit; set JARVIS_TEST_KEEP=1 to keep it.
set -uo pipefail

# Hermetic: no caller's Git environment or identity reaches the sandbox.
for v in $(compgen -e | grep -E '^GIT_'); do unset "$v"; done
unset XDG_CONFIG_HOME CLAUDECODE CLAUDE_CONFIG_DIR

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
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
root=$(mktemp -d "${TMPDIR:-/tmp}/update-test.XXXXXX") && [ -n "$root" ] || exit 1
root=$(cd -P "$root" && pwd -P) || exit 1
echo "sandbox: $root"

export HOME="$root/home" GIT_CONFIG_NOSYSTEM=1 RAN="$root/ran"
mkdir -p "$HOME/.claude"
jq '{permissions: {ask: .permissions.ask}}' "$repo/.agents/claude-guard/guard.json" >"$HOME/.claude/settings.json"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n[init]\n\tdefaultBranch = main\n' >"$HOME/.gitconfig"

fails=0
total=0
log="$root/log"
ok()  { total=$((total + 1)); echo "ok   $1"; }
bad() { total=$((total + 1)); fails=$((fails + 1)); echo "FAIL $1"; [ -f "$log" ] && sed 's/^/     /' "$log" | head -14; }
expect() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

# stubs <label>: the origin's bootstrap.sh and doctor.sh, committed.
stubs() {
  printf 'echo "bootstrap %s" >>"$RAN"\nexit "${BOOTSTRAP_RC:-0}"\n' "$1" >"$seed/scripts/bootstrap.sh"
  printf 'echo "doctor %s" >>"$RAN"\nexit "${DOCTOR_RC:-0}"\n' "$1" >"$seed/scripts/doctor.sh"
  git -C "$seed" add -A && git -C "$seed" commit -q -m "chore: $1" && git -C "$seed" push -q origin main
}

# fresh <name>: an origin, and a clone of it at $m that is one commit behind.
fresh() {
  seed="$root/$1-seed"; m="$root/$1"
  git init -q --bare "$root/$1-origin"
  git clone -q "$root/$1-origin" "$seed" 2>/dev/null
  mkdir -p "$seed/scripts"
  cp "${UPDATE:-$repo/scripts/update.sh}" "$seed/scripts/update.sh"
  stubs old
  git clone -q "$root/$1-origin" "$m"
  stubs new
  : >"$RAN"
}
run() { bash "$m/scripts/update.sh" "$@" >"$log" 2>&1 </dev/null; code=$?; }
ran() { [ "$(tr '\n' ';' <"$RAN")" = "$1" ]; }

fresh pull
run
expect "a machine that is behind: exit 0" [ "$code" = 0 ]
expect "a machine that is behind: no note" [ "$(grep -c 'note: main has' "$log")" = 0 ]
expect "it runs the pulled bootstrap, then the pulled doctor" ran "bootstrap new;doctor new;"

fresh branch
git -C "$m" switch -q -c other --track origin/main
run
expect "off main: exit 1" [ "$code" = 1 ]
expect "off main: it says so" grep -q 'not main' "$log"
expect "off main: nothing runs" ran ""
expect "off main: the branch is left as it is" [ "$(git -C "$m" symbolic-ref --short HEAD)" = other ]

fresh diverged
git -C "$m" config pull.rebase true
git -C "$m" commit -q --allow-empty -m "chore: local"
head=$(git -C "$m" rev-parse HEAD)
run
expect "diverged: exit 1" [ "$code" = 1 ]
expect "diverged: nothing runs" ran ""
expect "diverged: HEAD is left as it is" [ "$(git -C "$m" rev-parse HEAD)" = "$head" ]

fresh ahead
git -C "$m" pull -q
git -C "$m" commit -q --allow-empty -m "chore: local"
run
expect "only ahead: exit 0" [ "$code" = 0 ]
expect "only ahead: it says so" grep -q 'note: main has local commits' "$log"

# From a Claude Code session: only what origin/main holds is installed.
fresh agent
CLAUDECODE=1 run --agent
expect "agent, clean: exit 0" [ "$code" = 0 ]
expect "agent, clean and behind: the pulled bootstrap and doctor run" ran "bootstrap new;doctor new;"

# refused <what>: the agent's run stops before bootstrap and names the file.
refused() {
  CLAUDECODE=1 run --agent
  expect "agent, $1: exit 1" [ "$code" = 1 ]
  expect "agent, $1: nothing runs" ran ""
  expect "agent, $1: it names the file" grep -q "^  $2\$" "$log"
}
fresh plain
CLAUDECODE=1 run
expect "agent, without --agent: exit 2" [ "$code" = 2 ]
expect "agent, without --agent: nothing runs" ran ""
expect "agent, without --agent: it gives the command" grep -q 'update.sh --agent' "$log"

fresh unasked
echo '{"permissions": {"ask": ["Bash(rm -r*)"]}}' >"$root/old.json"
for s in "$root/old.json" "$root/none.json"; do
  mkdir -p "$root/cfg"; rm -f "$root/cfg/settings.json"; [ ! -e "$s" ] || cp "$s" "$root/cfg/settings.json"
  CLAUDE_CONFIG_DIR="$root/cfg" CLAUDECODE=1 run --agent
  expect "agent, the ask rule not installed (${s##*/}): exit 1" [ "$code" = 1 ]
  expect "agent, the ask rule not installed (${s##*/}): nothing runs" ran ""
done
expect "agent, the ask rule not installed: nothing is pulled" [ -n "$(git -C "$m" rev-list -n 1 "HEAD..$(git -C "$seed" rev-parse HEAD)" 2>/dev/null || echo behind)" ]

fresh edited
git -C "$m" pull -q
echo '# edit' >>"$m/scripts/doctor.sh"
refused "an edited file" scripts/doctor.sh
git -C "$m" add -A
refused "a staged file" scripts/doctor.sh
git -C "$m" commit -q -m "chore: local"
refused "a local commit" scripts/doctor.sh
: >"$RAN"
run
expect "a person, a local commit: exit 0" [ "$code" = 0 ]

fresh untracked
: >"$m/new-file"
refused "an untracked file" new-file

fresh guard
mkdir -p "$seed/.agents/claude-guard"
: >"$seed/.agents/claude-guard/guard.json"
stubs new
git -C "$m" pull -q
: >"$RAN"
echo '{}' >"$m/.agents/claude-guard/guard.json"
refused "a changed guard" .agents/claude-guard/guard.json

fresh skills
mkdir -p "$seed/.agents/skills/x"
: >"$seed/.agents/skills/x/SKILL.md"
stubs new
git -C "$m" pull -q
echo edit >>"$m/.agents/skills/x/SKILL.md"
CLAUDECODE=1 run --agent
expect "agent, an edit to a Skill of main: exit 0" [ "$code" = 0 ]
mkdir -p "$m/.agents/skills/y"
: >"$m/.agents/skills/y/SKILL.md"
: >"$RAN"
refused "a new Skill" .agents/skills/y/SKILL.md
git -C "$m" add .agents/skills/y
refused "a staged new Skill" .agents/skills/y/SKILL.md

fresh stop
BOOTSTRAP_RC=3 run
expect "a person-only step: exit 3" [ "$code" = 3 ]
expect "a person-only step: the doctor does not run" ran "bootstrap new;"
expect "a person-only step: it says to run update.sh again" grep -q 'scripts/update.sh$' "$log"

fresh failed
BOOTSTRAP_RC=1 run
expect "a failed setup step: exit 1" [ "$code" = 1 ]
expect "a failed setup step: the doctor does not run" ran "bootstrap new;"

fresh problem
DOCTOR_RC=1 run
expect "a doctor problem: exit 1" [ "$code" = 1 ]
expect "a doctor problem: it does not say done" [ "$(grep -c '^update: done' "$log")" = 0 ]

fresh usage
run --nope
expect "an unknown argument: exit 2" [ "$code" = 2 ]
expect "an unknown argument: nothing runs" ran ""

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
