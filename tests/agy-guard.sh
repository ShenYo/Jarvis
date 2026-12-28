#!/usr/bin/env bash
# Tests for scripts/apply-agy-guard.sh and for the guard run as an agy hook
# (bash-guard.py --agy), each in its own sandbox HOME, so the real ~/.gemini
# is never read or written.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

for v in $(compgen -e | grep -E '^(GIT_CONFIG_|GIT_AUTHOR_|GIT_COMMITTER_)'); do unset "$v"; done
unset GIT_SSH_COMMAND GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN \
  GITHUB_ENTERPRISE_TOKEN GH_HOST JARVIS_AGENT_IDENTITY JARVIS_REQUIRE_AGENT_IDENTITY CODEX_HOME CLAUDE_CONFIG_DIR XDG_CONFIG_HOME

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apply="${APPLY_AGY_GUARD:-$repo/scripts/apply-agy-guard.sh}"
src="$repo/.agents/claude-guard/bash-guard.py"
notes_src="$repo/.agents/claude-guard/session-notes.py"
idle_src="$repo/.agents/claude-guard/agy-idle.py"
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
root=$(mktemp -d "${TMPDIR:-/tmp}/agy-guard-test.XXXXXX") && [ -n "$root" ] || exit 1
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); echo "FAIL $1"; fails=$((fails + 1)); }
check() {
  local name=$1; shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}

n=0
sandbox() { n=$((n + 1)); dir="$root/$n"; cfg="$dir/.gemini/config"; mkdir -p "$cfg"; h="$cfg/hooks.json"; }
run() { HOME="$dir" bash "$apply" "$@" >"$dir/out" 2>&1; }
q() { jq -e "$1" "$h" >/dev/null; }
snapshot() {
  (cd "$dir" && find . \( -type f -o -type l \) ! -name out ! -name 'snap.*' ! -name before ! -name 'others.*' | sort |
    while read -r f; do printf '%s ' "$f"; cksum <"$f"; done)
}
others() { jq -S 'del(."jarvis-guard")' "$1"; }

# 1. Fresh apply in empty ~/.gemini/config
sandbox
run; rc=$?
check "fresh: exit 0" test "$rc" = 0
check "fresh: no error output, and no backup named that was not made" bash -c "! grep -qiE 'no such file|error|previous copy' '$dir/out'"
check "fresh: hook copied, not linked" test -f "$cfg/hooks/jarvis-guard.py" -a ! -L "$cfg/hooks/jarvis-guard.py"
check "fresh: hook is the repository's" cmp -s "$src" "$cfg/hooks/jarvis-guard.py"
check "fresh: session-notes hook copied, not linked" test -f "$cfg/hooks/jarvis-session-notes.py" -a ! -L "$cfg/hooks/jarvis-session-notes.py"
check "fresh: session-notes hook is the repository's" cmp -s "$notes_src" "$cfg/hooks/jarvis-session-notes.py"
check "fresh: jarvis-guard group has PreToolUse matcher run_command" q '."jarvis-guard".PreToolUse | length == 1 and .[0].matcher == "run_command"'
check "fresh: one command handler, timeout 10, runs /bin/sh -c with -I and --agy" q '."jarvis-guard".PreToolUse[0].hooks | length == 1 and .[0].type == "command" and .[0].timeout == 10 and (.[0].command | startswith("/bin/sh -c \u0027") and contains("-I") and contains("hooks/jarvis-guard.py") and endswith("--agy\u0027"))'
check "fresh: jarvis-guard SessionStart flat list with --agy" q '."jarvis-guard".SessionStart | length == 1 and .[0].type == "command" and .[0].timeout == 10 and (.[0].command | startswith("/bin/sh -c \u0027") and contains("[ -f \"$f\" ] || exit 0") and contains("-I") and contains("hooks/jarvis-session-notes.py") and endswith("--agy\u0027"))'

check "fresh: idle hook is the repository's, copied" test -f "$cfg/hooks/jarvis-agy-idle.py" -a ! -L "$cfg/hooks/jarvis-agy-idle.py"
check "fresh: idle hook matches" cmp -s "$idle_src" "$cfg/hooks/jarvis-agy-idle.py"
check "fresh: jarvis-guard Stop flat list, timeout 10, without arguments" q '."jarvis-guard".Stop | length == 1 and .[0].type == "command" and .[0].timeout == 10 and (.[0].command | contains("[ -f \"$f\" ] || exit 0") and contains("-I") and contains("hooks/jarvis-agy-idle.py") and endswith("\"$f\"\u0027"))'

# 2. Idempotent re-run
snapshot >"$dir/snap.before"
run; rc=$?
snapshot >"$dir/snap.after"
check "idempotent: exit 0" test "$rc" = 0
check "idempotent: nothing changed" cmp -s "$dir/snap.before" "$dir/snap.after"
check "idempotent: no backup of unchanged file" test ! -e "$h.guard-backup"
check "idempotent: SessionStart length stays 1" q '."jarvis-guard".SessionStart | length == 1'

# 3. --check reports each state without writing
snapshot >"$dir/snap.before"
run --check; rc=$?
snapshot >"$dir/snap.after"
check "--check applied: exit 0" test "$rc" = 0
check "--check applied: touches no file" cmp -s "$dir/snap.before" "$dir/snap.after"

sandbox
run --check; rc=$?
check "--check empty: exit 1" test "$rc" = 1
check "--check empty: writes nothing" test ! -e "$h" -a ! -e "$cfg/hooks/jarvis-guard.py" -a ! -e "$cfg/hooks/jarvis-session-notes.py"

sandbox
run
echo "# edited" >>"$cfg/hooks/jarvis-guard.py"
run --check; rc=$?
check "hook drift: --check exit 1" test "$rc" = 1
run
check "hook drift: re-run restores hook" cmp -s "$src" "$cfg/hooks/jarvis-guard.py"

sandbox
run
echo "# edited" >>"$cfg/hooks/jarvis-session-notes.py" 2>/dev/null
run --check; rc=$?
check "session-notes drift: --check exit 1" test "$rc" = 1 -a -f "$cfg/hooks/jarvis-session-notes.py"
run
check "session-notes drift: re-run restores hook" cmp -s "$notes_src" "$cfg/hooks/jarvis-session-notes.py"

# A destination that is a link, even to an identical file, is not a copy.
for pair in "jarvis-guard.py:$src" "jarvis-session-notes.py:$notes_src" "jarvis-agy-idle.py:$idle_src"; do
  hook_file=${pair%%:*}; target=${pair#*:}
  sandbox
  run
  cp "$target" "$dir/target.before"
  ln -sf "$target" "$cfg/hooks/$hook_file"
  out=$(HOME="$dir" bash "$apply" --check 2>&1); rc=$?
  link_reported() { test "$rc" = 1 && grep -q "hooks/$hook_file is a link" <<<"$out"; }
  check "$hook_file linked to its source: --check exit 1 and says so" link_reported
  run
  link_replaced() {
    test -f "$cfg/hooks/$hook_file" -a ! -L "$cfg/hooks/$hook_file" && cmp -s "$target" "$cfg/hooks/$hook_file" &&
      test ! -L "$target" && cmp -s "$dir/target.before" "$target"
  }
  check "$hook_file linked to its source: apply leaves a regular copy, source unchanged" link_replaced
done

# A directory, or a link to one, where a hook goes: mv would write into it. The
# last hook is the one in the way, so nothing before it may be written either.
for kind in link directory; do
  sandbox
  mkdir -p "$cfg/hooks" "$dir/somedir"
  last="$cfg/hooks/jarvis-agy-idle.py"
  if [ "$kind" = link ]; then ln -s "$dir/somedir" "$last"; else mkdir "$last"; fi
  run; rc=$?
  refused() {
    test "$rc" != 0 && grep -qF "$last is a directory, or a link to one" "$dir/out" &&
      grep -qF 'Nothing was written' "$dir/out" && test -z "$(ls -A "$dir/somedir")" &&
      test "$(ls -A "$cfg/hooks")" = jarvis-agy-idle.py && test ! -e "$h"
  }
  link_kept() { [ "$kind" != link ] || test "$(readlink "$last")" = "$dir/somedir"; }
  both() { refused && link_kept; }
  check "hook destination is a directory ($kind): refused, nothing written" both
  quiet() { ! grep -q '^cmp:' "$dir/out"; }
  [ "$kind" != directory ] || check "hook destination is a directory: apply prints no cmp error" quiet
  run --check; rc=$?
  named() {
    test "$rc" = 1 && grep -qF "$last is a directory, or a link to one, not a copy of $idle_src" "$dir/out" &&
      ! grep -qF "$last differs from" "$dir/out"
  }
  check "hook destination is a directory ($kind): --check says so" named
  [ "$kind" != directory ] || check "hook destination is a directory: --check prints no cmp error" quiet
done

# A linked directory above a hook can put the copy inside the checkout, to go when
# the checkout does. Each case runs a stand-in checkout, never this one.
tree_of() { (cd "$1" && find . ! -name out | sort | while IFS= read -r f; do
  if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
  elif [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cksum <"$f")"; else printf '%s\n' "$f"; fi; done); }
fake_checkout() {
  co="$root/co-$n"; fake="$co/scripts/apply-agy-guard.sh"
  mkdir -p "$co/scripts" "$co/.agents/claude-guard" "$co/inside"
  cp "$apply" "$fake"; cp "$src" "$notes_src" "$idle_src" "$co/.agents/claude-guard/"
}
run_in() { HOME="$dir" bash "$fake" "$@" >"$dir/out" 2>&1; }
says_inside() { grep -qF "$cfg/hooks/jarvis-guard.py resolves inside this checkout (" "$dir/out"; }
refuses_inside() { # what: apply refuses and writes nothing; --check reports it
  co_before=$(tree_of "$co"); dir_before=$(tree_of "$dir")
  run_in; rc=$?
  inside_refused() {
    test "$rc" != 0 && says_inside && grep -qF 'Nothing was written' "$dir/out" &&
      test "$(tree_of "$co")" = "$co_before" && test "$(tree_of "$dir")" = "$dir_before"
  }
  check "$1: refused, nothing written" inside_refused
  run_in --check; rc=$?
  inside_reported() { test "$rc" = 1 && says_inside; }
  check "$1: --check exit 1 and says so" inside_reported
}

sandbox; fake_checkout
ln -s "$co/inside" "$cfg/hooks"
refuses_inside "hooks directory linked into the checkout"

sandbox; fake_checkout
ln -s "$co" "$cfg/hooks"
refuses_inside "hooks directory linked to the checkout itself"

sandbox; fake_checkout
rmdir "$cfg" && ln -s "$co/inside" "$cfg"
refuses_inside "config directory linked into the checkout, no hooks directory yet"

# Already installed: the copies are current, but they are in the checkout.
sandbox; fake_checkout
run_in
mv "$cfg/hooks" "$co/inside/hooks"; ln -s "$co/inside/hooks" "$cfg/hooks"
refuses_inside "current copies inside the checkout"

# The checkout itself reached through a link, as ~/.Jarvis may be.
sandbox; fake_checkout
ln -s "$co" "$dir/colink"; fake="$dir/colink/scripts/apply-agy-guard.sh"
ln -s "$co/inside" "$cfg/hooks"
refuses_inside "checkout run through a link"

# A link written in another letter case reaches the same directory where the disk
# ignores case; where it does not, the link dangles and there is nothing to test.
sandbox; fake_checkout
other_case="$root/$(basename "$co" | tr '[:lower:]' '[:upper:]')/inside"
if [ -d "$other_case" ]; then
  ln -s "$other_case" "$cfg/hooks"
  refuses_inside "hooks link spelled in another case"
else
  echo "skip hooks link spelled in another case: this file system tells the cases apart"
fi

for where in elsewhere sibling; do
  sandbox; fake_checkout
  if [ "$where" = sibling ]; then target="${co}2/hooks"; else target="$dir/elsewhere"; fi
  mkdir -p "$target"; ln -s "$target" "$cfg/hooks"
  run_in; rc=$?
  run_in --check; check_rc=$?
  accepted() { test "$rc:$check_rc" = 0:0 -a -f "$target/jarvis-guard.py" -a -f "$target/jarvis-session-notes.py"; }
  check "hooks directory linked outside the checkout ($where): accepted" accepted
done

# 4. Merge preserves herdr and orca-status byte-for-byte
sandbox
cat >"$h" <<'EOF'
{
  "herdr": {
    "PreInvocation": [
      {"command": "bash '/tmp/herdr.sh' session", "timeout": 10, "type": "command"}
    ]
  },
  "orca-status": {
    "PreToolUse": [
      {"matcher": "*", "hooks": [{"type": "command", "command": "/bin/sh '/tmp/orca.sh'", "timeout": 10}]}
    ]
  }
}
EOF
cp "$h" "$dir/before"
others "$h" >"$dir/others.before"
run --check; rc=$?
check "merge: --check exit 1 before" test "$rc" = 1
run; rc=$?
others "$h" >"$dir/others.after"
check "merge: exit 0" test "$rc" = 0
check "merge: herdr and orca-status unchanged" cmp -s "$dir/others.before" "$dir/others.after"
check "merge: backup equals previous file" cmp -s "$dir/before" "$h.guard-backup"
check "merge: the backup is named" grep -qF "(previous copy: $h.guard-backup)" "$dir/out"
run --check; rc=$?
check "merge: --check exit 0 after" test "$rc" = 0

# 5. Symlinked hooks.json writes through link
sandbox
mkdir -p "$dir/dotfiles"
echo '{"herdr":{"PreInvocation":[]}}' >"$dir/dotfiles/hooks.json"
ln -s "$dir/dotfiles/hooks.json" "$h"
run; rc=$?
check "symlink: exit 0" test "$rc" = 0
check "symlink: hooks.json stays a symlink" test -L "$h"
check "symlink: target has jarvis-guard" jq -e '."jarvis-guard" != null and .herdr != null' "$dir/dotfiles/hooks.json" >/dev/null

# 6. Invalid JSON is refused (exit 2) and left untouched
sandbox
printf '{not json\n' >"$h"
cp "$h" "$dir/before"
run; rc=$?
check "invalid json: exit 2" test "$rc" = 2
check "invalid json: file untouched" cmp -s "$dir/before" "$h"

sandbox
printf '{}{}\n' >"$h"
cp "$h" "$dir/before"
run; rc=$?
check "two-object json: exit 2" test "$rc" = 2
check "two-object json: file untouched" cmp -s "$dir/before" "$h"

# 7. Usage flags
sandbox
run --help; rc=$?
check "usage: --help exit 0" test "$rc" = 0
run --bogus; rc=$?
check "usage: unknown flag exit 2" test "$rc" = 2
run --check --check; rc=$?
check "usage: duplicate --check exit 2" test "$rc" = 2

# 8. Execute the installed hook command directly (word-split exec, no outer shell) against agy stdin payloads
sandbox
run
hook_cmd=$(jq -r '."jarvis-guard".PreToolUse[0].hooks[0].command' "$h")
exec_hook() {
  HOME="$dir" python3 -c 'import shlex, subprocess, sys; sys.exit(subprocess.run(shlex.split(sys.argv[1])).returncode)' "$hook_cmd" 2>"$dir/err"
}
probe_cmd() {
  local want=$1 cmd=$2 out rc got
  jq -n --arg c "$cmd" --arg d "$dir" '{toolCall:{id:"t1",name:"run_command",args:{CommandLine:$c}},cwd:$d,hookEventName:"PreToolUse"}' >"$dir/in.json"
  out=$(exec_hook <"$dir/in.json"); rc=$?
  got=$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)
  got=${got:-allow}
  check "hook probe ($cmd): $want" test "$rc" = 0 -a "$got" = "$want"
}
probe_cmd deny "git push --force origin feat"
probe_cmd deny 'echo ">"; git push --force origin feat'
probe_cmd deny "echo '>>' && git push --force origin feat"
probe_cmd deny 'echo \>; git push --force origin feat'
probe_cmd deny $'echo "<"\ngit push --force origin feat'
probe_cmd deny 'find . ! -name x -delete'
probe_cmd deny 'find . \! -name x -delete'
probe_cmd deny 'find . "!" -name x -delete'
probe_cmd deny 'rm "!" -rf ~/x'
probe_cmd deny 'rm "{" -rf ~/x'
probe_cmd deny 'rm { -rf ~/x'
probe_cmd deny 'rm "}" -rf ~/x'
probe_cmd deny 'rm } -rf ~/x'
probe_cmd allow 'find . ! -name x -print'
probe_cmd deny '<<n: git push --force origin feat'
probe_cmd deny $'cat <<\\EOF\n\'\nEOF\ngit push --force origin feat\n\''
probe_cmd deny $'echo $(cat <<EOF)\ngit push --force origin feat\nEOF'
probe_cmd deny $'cat <<EOF\n$(git push --force origin feat)\nEOF'
probe_cmd allow $'cat <<\'EOF\'\n$(git push --force origin feat)\nEOF'
probe_cmd deny $'cat <<EOF\n$(cat <<X\n1) a\nX\ngit push --force origin feat\n)\nEOF'
probe_cmd deny $'cat <<EOF\n`echo \\"; git push --force origin feat; echo \\"`\nEOF'
probe_cmd deny '((env <<n: git push --force origin feat))'
probe_cmd deny $'echo \\<<<\\EOF\n\'\nEOF\ngit push --force origin feat\n: \''
probe_cmd deny 'python3 -c '\''import os; os.system("<< n: git push --force origin feat")'\'''
# One of each group of recorded gaps (#202, #228, #171).
for c in \
  'eval "rm \${x:--rf} ~/x"' \
  $'(:)# \'\nrm -rf ~/x\n# \'' \
  '>! f rm -rf ~/x' \
  $'echo $\'\\\'\ngit push --force origin feat/x\n#\'' \
  '( echo "git push --force origin feat/x" ) | sh' \
  'git reset --har{d,}' \
  'f=--force; git push $f origin feat/x' \
  'node -e '\''require("child_process").execFileSync("find", [".", "-delete"])'\''' \
  'git rebase --exec "git reset --hard" main'; do
  probe_cmd deny "$c"
done
probe_cmd allow 'make &> build.log'
probe_cmd allow $'# find the sources\nfind . \\( -name \'*.ts\' -o -name \'*.js\' \\)'
probe_cmd deny "git reset --hard HEAD~1"
probe_cmd deny "rm -rf /tmp/something"
probe_cmd deny "git branch -d old"
probe_cmd deny "git worktree remove ../wt"
probe_cmd deny "git rm README.md"
mkdir -p "$dir/tmp"
TMPDIR="$dir/tmp" probe_cmd deny "rm -r $dir/tmp/build"
probe_cmd deny "git commit --no-verify -m x"
probe_cmd deny "gh pr merge 1"
probe_cmd allow "git status"

jq -n --arg d "$dir" '{toolCall:{id:"t2",name:"view_file",args:{AbsolutePath:"/tmp/x"}},cwd:$d,hookEventName:"PreToolUse"}' >"$dir/noncmd.json"
out=$(exec_hook <"$dir/noncmd.json"); rc=$?
got=$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)
check "hook probe non-run_command: fail-closed deny, exit 0" test "$rc" = 0 -a "$got" = deny

out=$(exec_hook <<<'{bad json'); rc=$?
got=$(printf '%s' "$out" | jq -r '.decision // empty' 2>/dev/null)
check "hook probe malformed json: fail-closed deny, exit 0" test "$rc" = 0 -a "$got" = deny

notes_cmd=$(jq -r '."jarvis-guard".SessionStart[0].command // empty' "$h")
mkdir -p "$dir/proj/docs/temp/handoff"
git -C "$dir/proj" init -q
printf 'docs/temp/\n' >"$dir/proj/.gitignore"
printf '# Handoff: canary-task\n\nStatus: active\nTracks: none\n\n## 2026-12-08\n\nhi\n' >"$dir/proj/docs/temp/handoff/canary-task.md"
jq -n --arg d "$dir/proj" '{hookEventName:"SessionStart",cwd:$d,workspacePaths:[$d],conversationId:"c1"}' >"$dir/ss.json"
exec_notes() {
  HOME="$dir" python3 -c 'import shlex, subprocess, sys; sys.exit(subprocess.run(shlex.split(sys.argv[1])).returncode)' "$notes_cmd" 2>"$dir/notes.err"
}
if [ -n "$notes_cmd" ]; then
  out=$(exec_notes <"$dir/ss.json"); rc=$?
else
  out=""; rc=1
fi
check "session-notes probe: lists canary-task.md in injectSteps" bash -c 'test -n "$1" -a "$2" = 0 && jq -e ".injectSteps[0].systemMessage.systemMessage | contains(\"canary-task.md\")" <<<"$3" >/dev/null' _ "$notes_cmd" "$rc" "$out"

rm -f "$cfg/hooks/jarvis-session-notes.py"
if [ -n "$notes_cmd" ]; then
  out=$(exec_notes <"$dir/ss.json"); rc=$?
else
  out=""; rc=1
fi
check "session-notes missing file guard: silent, exit 0" test -n "$notes_cmd" -a "$rc" = 0 -a -z "$out"

# 9. Uninstall removes both hooks and jarvis-guard group
sandbox
run
had_notes=0; [ -f "$cfg/hooks/jarvis-session-notes.py" ] && had_notes=1
HOME="$dir" bash "$repo/scripts/uninstall.sh" --remove >"$dir/uninst.out" 2>&1; rc=$?
uninstalled_both() {
  test "$had_notes" = 1 -a "$rc" = 0 && jq -e '."jarvis-guard" == null' "$h" >/dev/null &&
    test ! -e "$cfg/hooks/jarvis-guard.py" -a ! -e "$cfg/hooks/jarvis-session-notes.py"
}
check "uninstall: installed session-notes before removal and removed both hooks cleanly" uninstalled_both
check "uninstall: removed the idle hook too" test ! -e "$cfg/hooks/jarvis-agy-idle.py"

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
