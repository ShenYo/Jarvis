#!/usr/bin/env bash
# Behaviour tests for scripts/build-instructions.sh and for the pre-commit
# rule that holds .agents/AGENTS.md to its two sources.
#
# Each case runs in a scratch repository holding copies of the sources and the
# script. GITHOOKS_DIR points the commit cases at another copy of the hooks.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
hooks="${GITHOOKS_DIR:-$repo/.githooks}"
root=
cleanup() {
  local rc=$?
  if [ -n "${root:-}" ]; then
    if [ "${JARVIS_TEST_KEEP:-0}" = 1 ]; then
      echo "kept sandbox: $root" >&2
    elif ! rm -rf -- "$root"; then
      echo "FAIL could not remove the sandbox $root" >&2
      [ "$rc" -eq 0 ] && exit 1
    fi
  fi
  return "$rc"
}
trap cleanup EXIT
for sig in HUP INT TERM; do trap "trap - $sig; kill -$sig \$\$" "$sig"; done
root=$(mktemp -d "${TMPDIR:-/tmp}/instructions-test.XXXXXX") && [ -n "$root" ] || exit 1
echo "sandboxes: $root"

fails=0
total=0
check() { # name, then a command that must succeed
  local name=$1; shift
  total=$((total + 1))
  if "$@" >"$root/last.log" 2>&1; then
    echo "ok   $name"
  else
    echo "FAIL $name"; sed 's/^/     /' "$root/last.log" | head -5
    fails=$((fails + 1))
  fi
}
not() { ! "$@"; }

gen=.agents/instructions.generic.md
per=.agents/instructions.personal.md
out=.agents/AGENTS.md

# A repository laid out like this one. The hooks are copied beside its
# scripts/, because pre-commit finds the script from its own path.
new() { # name, and a line for the generic source that the output will lack
  w="$root/$1"
  git init -q -b main "$w"
  mkdir -p "$w/.agents" "$w/scripts" "$w/.githooks"
  cp "$repo/$gen" "$repo/$per" "$repo/$out" "$w/.agents/"
  [ -z "${2-}" ] || echo "$2" >>"$w/$gen"
  cp "$repo/scripts/build-instructions.sh" "$w/scripts/"
  cp "$hooks/pre-commit" "$w/.githooks/"
  git -C "$w" config user.name t
  git -C "$w" config user.email t@example.invalid
  git -C "$w" add -A
  git -C "$w" commit -q -m "chore: seed"
  git -C "$w" config core.hooksPath .githooks
}
build() { bash "$w/scripts/build-instructions.sh" "$@"; }
commit() { git -C "$w" commit -q -m "docs: change the rules"; }
add() { git -C "$w" add "$@"; }
# Refused, and by this rule: another refusal would not count.
refused() {
  local said
  said=$(commit 2>&1) && return 1
  printf '%s\n' "$said"
  case $said in *"instruction files do not agree"*) return 0 ;; esac
  return 1
}

echo "== the committed files"
check "this checkout's output matches its sources" bash "$repo/scripts/build-instructions.sh" --check

echo "== the script"
new script
check "--check accepts a matching output" build --check
echo "A new rule." >>"$w/$gen"
check "--check refuses a stale output" not build --check
cp "$w/$out" "$root/before"
check "--check writes nothing" cmp -s "$w/$out" "$root/before"
check "an unknown option is refused" not build --chek
check "and writes nothing" cmp -s "$w/$out" "$root/before"
check "building succeeds" build
check "the output then matches" build --check
check "the output carries the new rule" grep -qx "A new rule." "$w/$out"
check "the output is readable by all, writable by its owner" \
  test -n "$(find "$w/$out" -perm 644)"
cp "$w/$out" "$root/before"
: >"$w/$per"
check "an empty source fails the build" not build
check "and leaves the old output whole" cmp -s "$w/$out" "$root/before"
mv "$w/$per" "$root/moved-away"
check "a missing source fails the build" not build
check "and leaves the old output whole" cmp -s "$w/$out" "$root/before"
leftovers() { find "$w/.agents" -name '.AGENTS.md.*' | grep -q .; }
check "no temporary file is left" not leftovers

# The text is joined, then the step that would put it in place fails.
new interrupted "A new rule."
mkdir "$root/bin"
printf '#!/bin/sh\nexit 1\n' >"$root/bin/chmod"
cp "$root/bin/chmod" "$root/bin/mv"
/bin/chmod +x "$root/bin/chmod" "$root/bin/mv"
cp "$w/$out" "$root/before"
check "a failure while writing fails the build" not env PATH="$root/bin:$PATH" bash "$w/scripts/build-instructions.sh"
check "and leaves the old output whole" cmp -s "$w/$out" "$root/before"
check "and removes the temporary file" not leftovers

new oversize
printf '%020000d\n' 0 >>"$w/$gen"
says() { # pattern, then the build's arguments
  local want=$1; shift
  local said
  said=$(build "$@" 2>&1)  # --check exits 1 here; only the words matter
  grep -q "$want" <<<"$said"
}
check "an output over the limit is still built" build
check "with a warning" says "warning: .*over the limit.*behind a pointer"
check "and --check refuses it" not build --check
check "saying what to do" says "over the limit of .*behind a pointer" --check

echo "== a fork replaces the personal file"
new fork
printf '## The owner\n\nReply in French.\n' >"$w/$per"
check "the fork builds" build
check "the generic file is untouched" cmp -s "$w/$gen" "$repo/$gen"
for old in "Reply in the user's language" "Traditional Chinese" "中文摘要" "elephant" "vault" "Orca"; do
  check "the fork's output has no: $old" not grep -qiF -- "$old" "$w/$out"
done
check "the generic file points at no rule of the personal file" \
  not grep -qE 'Documents rule|reply language|under Contracts' "$w/$gen"

echo "== pre-commit"
new unrelated
echo x >"$w/notes"; add notes
check "a commit that touches none of the three is accepted" commit

new unrelated-over-mismatch "A rule the output lacks."
echo x >"$w/notes"; add notes
check "and also when HEAD already holds a mismatch" commit

new source-only
echo "A new rule." >>"$w/$gen"; add $gen
check "a source staged without the output is refused" refused

new hand-edit
echo "A hand edit." >>"$w/$out"; add $out
check "an output staged with a hand edit is refused" refused

new stale-index
echo "A new rule." >>"$w/$per"; add $per; build >/dev/null
check "a right working tree over a stale index is refused" refused

new deleted-sources
git -C "$w" rm -q $gen $per
check "removing both sources is refused" refused

new together
echo "A new rule." >>"$w/$per"; build >/dev/null; add $per $out
check "the sources and output staged together are accepted" commit
echo "Another." >>"$w/$gen"; build >/dev/null; add $gen $out
echo "An unstaged line." >>"$w/$gen"
check "an unstaged edit does not get in the way" commit

w="$root/foreign"
git init -q -b main "$w"; git -C "$w" config user.name t
git -C "$w" config user.email t@example.invalid
git -C "$w" config core.hooksPath "$hooks"
mkdir -p "$w/.agents"; echo "my rules" >"$w/$out"; add $out
check "a repository with an AGENTS.md and no sources is left alone" commit

echo
if [ "$fails" = 0 ]; then
  echo "all $total cases passed"
else
  echo "$fails of $total cases FAILED"
  exit 1
fi
