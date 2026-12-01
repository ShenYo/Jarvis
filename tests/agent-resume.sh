#!/usr/bin/env bash
# Tests for agent resume: scripts/apply-agent-resume.sh (the installer) and
# .agents/agent-resume/agent_resume.py (the runtime).
#
# The installer runs in a sandbox HOME of its own for every case, with
# CLAUDE_CONFIG_DIR, CODEX_HOME, ZDOTDIR and AGENT_RESUME_HOME unset, so the real
# ~/.claude, ~/.codex, ~/.zshrc and ~/.config are never read or written.
#
# The runtime runs against a fake `hc` (the herdr-core CLI) first on PATH. It
# answers `get <terminal> --json` and `ls --all --json` from files, so no
# herdr-core is needed. A terminal's state files live under a sandbox
# XDG_STATE_HOME. For `hook`, is_top_level_agent() must pass: each hook run is
# started by a throwaway bash that writes its own pid to a file, and the fake
# `hc` reports that pid as the terminal's root shell. The hook's parent is then
# the root shell itself, which is the case "the agent is the terminal's own".
# The negative case reports a pid no process has.
#
# APPLY=<path>, PY=<path> and ZSH_SRC=<path> run another installer, runtime or zsh
# file (put the matching agent_resume.py beside the zsh file), e.g. a mutant, to
# show the cases fail without the behaviour they guard.
#
# Part 3 sources agent-resume.zsh in a real interactive zsh on a pty. The zsh file
# acts only when the shell's parent process is herdr-core, so tests/agent-resume-pty.c
# is compiled here into an executable named herdr-core: it opens the pty, starts
# `zsh -i` on it as its child, types the case's script and prints what the shell
# printed. A copy named notcore is the parent that must be ignored. Without zsh or
# a C compiler those cases print "skipped: <why>" and are not failures, except when CI is set: there
# a skip is a failure, so a runner without zsh or cc cannot pass by not running them.
#
# Sandboxes are left under the printed directory rather than removed: the
# guard on this machine refuses recursive deletion, and a test that has to
# step around its own subject is not testing it.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apply="${APPLY:-$repo/scripts/apply-agent-resume.sh}"
py="${PY:-$repo/.agents/agent-resume/agent_resume.py}"
zsh_src="$repo/.agents/agent-resume/agent-resume.zsh"
zsh_run_src="${ZSH_SRC:-$zsh_src}"
py_src="$repo/.agents/agent-resume/agent_resume.py"
root=$(mktemp -d "${TMPDIR:-/tmp}/agent-resume-test.XXXXXX")
echo "sandboxes: $root"

for v in ZDOTDIR AGENT_RESUME_HOME CLAUDE_CONFIG_DIR CODEX_HOME HC_TERMINAL_ID XDG_STATE_HOME; do unset "$v"; done
export PYTHONIOENCODING=utf-8 PYTHONDONTWRITEBYTECODE=1

fails=0
n=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name, then a command that must succeed
  local name=$1; shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}
# skipped <why>: without zsh or cc a case is skipped on a person's machine, but a failure under CI,
# where a skip would hide the Linux paths (the pty stand-in, the bare-name ps gate).
skipped() { if [ -n "${CI:-}" ]; then fail "needed under CI, not skippable: $1"; else echo "skipped: $1"; fi; }
mode() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }  # GNU, else BSD/macOS
same() { # name, actual, expected
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (got: $2 / want: $3)"; fi
}

# ======================================================================================
# Part 1: the installer
# ======================================================================================
marker='agent_resume.py" hook '
sandbox() { n=$((n + 1)); dir="$root/$n"; home="$dir/home"; mkdir -p "$home"; cs="$home/.claude/settings.json"; cx="$home/.codex/hooks.json"; zr="$home/.zshrc"; dest="$home/.config/agent-resume"; }
run() { env HOME="$home" bash "$apply" "$@" >"$dir/out" 2>&1; }
snapshot() { (cd "$home" && find . \( -type f -o -type l -o -type d \) | sort | while read -r f; do
  if [ -d "$f" ]; then printf '%s dir\n' "$f"; else printf '%s ' "$f"; cksum <"$f"; fi; done); }
q() { jq -e "$1" "$2" >/dev/null; }
# own <file> <event>: how many of this feature's handlers the event holds
own() { jq --arg m "$marker" --arg e "$2" '[(.hooks[$e] // [])[].hooks[] | select((.command // "") | contains($m))] | length' "$1"; }
all_claude="SessionStart UserPromptSubmit Stop StopFailure Notification"
all_codex="SessionStart UserPromptSubmit Stop Interrupt"
claude_events_ok() { local e; for e in $all_claude; do [ "$(own "$cs" "$e")" = 1 ] || return 1; done; }
codex_events_ok()  { local e; for e in $all_codex;  do [ "$(own "$cx" "$e")" = 1 ] || return 1; done; }

# 1. A fresh machine with Codex: both files, the zshrc line and every hook entry.
sandbox; mkdir -p "$home/.codex"
run; rc=$?
check "fresh: exit 0" test "$rc" = 0
check "fresh: agent_resume.py is a copy of the repository's" cmp -s "$py_src" "$dest/agent_resume.py"
check "fresh: agent-resume.zsh is a copy of the repository's" cmp -s "$zsh_src" "$dest/agent-resume.zsh"
check "fresh: the files are copies, not links" bash -c "[ ! -L '$dest/agent_resume.py' ] && [ ! -L '$dest/agent-resume.zsh' ]"
check "fresh: zshrc sources the installed zsh file, once" bash -c "[ \"\$(grep -c 'source \"$dest/agent-resume.zsh\"' '$zr')\" = 1 ]"
check "fresh: Claude Code has one handler per wanted event" claude_events_ok
check "fresh: Claude Code's Notification handler matches idle_prompt" q '.hooks.Notification[0].matcher == "idle_prompt"' "$cs"
check "fresh: Claude Code's handler runs the installed copy, with a timeout" q '.hooks.Stop[0].hooks[0] | .type == "command" and (.command | contains("/.config/agent-resume/agent_resume.py") and endswith("hook claude; exit 0")) and .timeout == 10' "$cs"
check "fresh: Codex has one handler per wanted event" codex_events_ok
check "fresh: Codex's handlers say hook codex" q '[.hooks[][].hooks[].command | endswith("hook codex; exit 0")] | all' "$cx"
check "fresh: Codex has no Notification handler" q '.hooks | has("Notification") | not' "$cx"
check "fresh: it tells the person to trust the Codex hooks" grep -q '/hooks' "$dir/out"

# 2. Already installed: a second run and --check both say so and change nothing.
before=$(snapshot)
run; rc=$?
check "again: exit 0" test "$rc" = 0
check "again: says already installed" grep -q 'already installed' "$dir/out"
check "again: nothing changed" test "$(snapshot)" = "$before"
run --check; rc=$?
check "check after install: exit 0 and already installed" bash -c "[ $rc = 0 ] && grep -q 'already installed' '$dir/out'"

# 3. --check on a fresh HOME: exit 1, says what it would do, and writes nothing at all.
sandbox; mkdir -p "$home/.codex" "$home/.claude"; printf 'export MINE=1\n' >"$zr"; echo '{"theme":"dark"}' >"$cs"
before=$(snapshot)
run --check; rc=$?
check "check fresh: exit 1" test "$rc" = 1
check "check fresh: names what it would change" bash -c "grep -q '^apply-agent-resume: would copy agent_resume.py' '$dir/out' && grep -q 'would source agent-resume.zsh' '$dir/out' && grep -q 'would Claude Code hooks' '$dir/out' && grep -q 'would Codex hooks' '$dir/out'"
check "check fresh: every file byte-identical, nothing created" test "$(snapshot)" = "$before"
check "check fresh: no config directory was created" test ! -e "$dest"

# 4. Someone else's entries and the person's other keys survive, unchanged and in order.
sandbox; mkdir -p "$home/.claude" "$home/.codex"
cat >"$cs" <<'EOF'
{"theme": "dark", "env": {"A": "1"}, "permissions": {"deny": ["Bash(x)"]},
 "hooks": {
  "Stop": [{"hooks": [{"type": "command", "command": "echo first"}]}, {"matcher": "m", "hooks": [{"type": "command", "command": "echo second", "timeout": 3}]}],
  "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo guard"}]}]}}
EOF
cp "$cs" "$dir/settings.before"
echo '{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "echo cx"}]}]}, "other": [1, 2]}' >"$cx"
cp "$cx" "$dir/hooks.before"
run; rc=$?
check "foreign: exit 0" test "$rc" = 0
check "foreign: non-hook keys are unchanged" bash -c "[ \"\$(jq -cS 'del(.hooks)' '$cs')\" = \"\$(jq -cS 'del(.hooks)' '$dir/settings.before')\" ]"
check "foreign: PreToolUse is unchanged" bash -c "[ \"\$(jq -c .hooks.PreToolUse '$cs')\" = \"\$(jq -c .hooks.PreToolUse '$dir/settings.before')\" ]"
check "foreign: ours comes first, their two Stop groups follow in order and unchanged" bash -c "
  jq -e --slurpfile b '$dir/settings.before' '.hooks.Stop[1:3] == \$b[0].hooks.Stop and (.hooks.Stop | length) == 3 and (.hooks.Stop[0].hooks[0].command | contains(\"agent_resume.py\\\" hook \"))' '$cs' >/dev/null"
check "foreign: Codex's other key and its Stop group are unchanged" bash -c "
  jq -e --slurpfile b '$dir/hooks.before' '.other == \$b[0].other and .hooks.Stop[1] == \$b[0].hooks.Stop[0] and (.hooks.Stop | length) == 2' '$cx' >/dev/null"
check "foreign: still one handler of ours per event" claude_events_ok

# 4b. With the Claude Code guard applied first, applying agent resume keeps the guard's --check
#     clean: the guard keeps its entries last and compares order.
sandbox; mkdir -p "$home/.claude"
env HOME="$home" bash "$repo/scripts/apply-claude-guard.sh" >/dev/null 2>&1
env HOME="$home" bash "$repo/scripts/apply-claude-guard.sh" --check >/dev/null 2>&1; rc=$?
check "guard first: the guard alone checks clean" test "$rc" = 0
run; rc=$?
check "guard first: agent resume applies" test "$rc" = 0
env HOME="$home" bash "$repo/scripts/apply-claude-guard.sh" --check >"$dir/guard.out" 2>&1; rc=$?
check "guard first: the guard still checks clean after agent resume" test "$rc" = 0

# 5. A handler of ours already there is replaced, moved first (the Claude Code guard keeps its own
#    entries last and compares order), no duplicate; the others keep their relative order.
sandbox; mkdir -p "$home/.claude"
cat >"$cs" <<'EOF'
{"hooks": {"Stop": [
  {"hooks": [{"type": "command", "command": "echo before"}]},
  {"hooks": [{"type": "command", "command": "/usr/bin/python3 -I \"/old/place/agent-resume/agent_resume.py\" hook claude", "timeout": 99}]},
  {"hooks": [{"type": "command", "command": "echo after"}]}]}}
EOF
run; rc=$?
check "replace: exit 0" test "$rc" = 0
check "replace: still three Stop groups, ours first, theirs after in order" q '(.hooks.Stop | length) == 3 and .hooks.Stop[1].hooks[0].command == "echo before" and .hooks.Stop[2].hooks[0].command == "echo after" and (.hooks.Stop[0].hooks[0].command | contains("/.config/agent-resume/agent_resume.py")) and .hooks.Stop[0].hooks[0].timeout == 10' "$cs"
check "replace: one handler of ours in Stop, not two" test "$(own "$cs" Stop)" = 1
run --check; rc=$?
check "replace: then --check is exit 0" test "$rc" = 0

# 6. A handler of ours under an event no longer wanted is removed. A group it leaves empty goes,
#    an event it leaves empty goes, and a group shared with someone else's handler keeps theirs.
sandbox; mkdir -p "$home/.claude"
cat >"$cs" <<'EOF'
{"hooks": {
  "PreCompact": [{"hooks": [{"type": "command", "command": "/usr/bin/python3 -I \"$HOME/.config/agent-resume/agent_resume.py\" hook claude"}]}],
  "PostToolUse": [
    {"hooks": [{"type": "command", "command": "echo theirs"}, {"type": "command", "command": "/usr/bin/python3 -I \"/x/agent-resume/agent_resume.py\" hook claude"}]},
    {"hooks": [{"type": "command", "command": "/usr/bin/python3 -I \"/y/ar/agent_resume.py\" hook claude"}]},
    {"hooks": [{"type": "command", "command": "echo theirs too"}]}]}}
EOF
run; rc=$?
check "unwanted: exit 0" test "$rc" = 0
check "unwanted: an event holding only ours is gone" q '.hooks | has("PreCompact") | not' "$cs"
check "unwanted: the shared group keeps their handler and loses ours" q '.hooks.PostToolUse[0] == {"hooks": [{"type": "command", "command": "echo theirs"}]}' "$cs"
check "unwanted: the group left empty is gone, theirs after it stays" q '(.hooks.PostToolUse | length) == 2 and .hooks.PostToolUse[1].hooks[0].command == "echo theirs too"' "$cs"
check "unwanted: none of ours is left there" test "$(own "$cs" PostToolUse)" = 0

# 7. Without ~/.codex, Codex is left alone and nothing is created for it.
sandbox
run; rc=$?
check "no codex: exit 0" test "$rc" = 0
check "no codex: ~/.codex was not created" test ! -e "$home/.codex"
check "no codex: Claude Code is installed" claude_events_ok
check "no codex: no trust message" bash -c "! grep -q '/hooks' '$dir/out'"
run --check; rc=$?
check "no codex: --check is exit 0" test "$rc" = 0
# A CODEX_HOME that exists elsewhere is honoured; the default ~/.codex is not touched.
sandbox; mkdir -p "$dir/cxhome"
env HOME="$home" CODEX_HOME="$dir/cxhome" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "CODEX_HOME: hooks go to its hooks.json" bash -c "[ $rc = 0 ] && jq -e '.hooks.Stop | length == 1' '$dir/cxhome/hooks.json' >/dev/null && [ ! -e '$home/.codex' ]"

# 8. A settings.json that is not a JSON object: exit 2, the file untouched.
for body in '[1, 2]' 'not json' '"a string"'; do
  sandbox; mkdir -p "$home/.claude"; printf '%s\n' "$body" >"$cs"; cp "$cs" "$dir/settings.before"
  run; rc=$?
  check "bad settings ($body): exit 2" test "$rc" = 2
  check "bad settings ($body): the file is byte-identical" cmp -s "$cs" "$dir/settings.before"
  check "bad settings ($body): the message says it is not a JSON object" grep -q 'not a JSON object' "$dir/out"
done
sandbox; mkdir -p "$home/.claude" "$home/.codex"; echo '{}' >"$cs"; echo '[]' >"$cx"; cp "$cx" "$dir/hooks.before"
run; rc=$?
check "bad Codex hooks.json: exit 2 and the file is byte-identical" bash -c "[ $rc = 2 ] && cmp -s '$cx' '$dir/hooks.before'"

# 9. A zshrc that already names agent-resume.zsh is not appended to, whatever its form.
sandbox; mkdir -p "$home/.claude"
printf 'export MINE=1\nsource ~/elsewhere/agent-resume.zsh   # mine\n' >"$zr"; cp "$zr" "$dir/zshrc.before"
run; rc=$?
check "zshrc named: exit 0" test "$rc" = 0
check "zshrc named: byte-identical" cmp -s "$zr" "$dir/zshrc.before"
check "zshrc named: the hooks were still installed" claude_events_ok
run --check; rc=$?
check "zshrc named: --check is exit 0" test "$rc" = 0
# A zshrc without it keeps the person's lines and gains exactly one.
sandbox; printf 'export MINE=1\nalias a=b\n' >"$zr"
run
check "zshrc plain: the person's lines stay first, one source line is added" bash -c "
  [ \"\$(sed -n 1,2p '$zr')\" = \"\$(printf 'export MINE=1\nalias a=b')\" ] && [ \"\$(grep -c 'agent-resume.zsh' '$zr')\" = 1 ]"
# ZDOTDIR moves the zshrc.
sandbox; mkdir -p "$dir/zd"
env HOME="$home" ZDOTDIR="$dir/zd" bash "$apply" >"$dir/out" 2>&1
check "ZDOTDIR: the line goes to its .zshrc, not the home's" bash -c "grep -q 'agent-resume.zsh' '$dir/zd/.zshrc' && [ ! -e '$zr' ]"
# AGENT_RESUME_HOME moves the files, and the zshrc line and the hooks name that place.
sandbox
env HOME="$home" AGENT_RESUME_HOME="$dir/ar" bash "$apply" >"$dir/out" 2>&1
check "AGENT_RESUME_HOME: files, line and hooks all use it" bash -c "
  cmp -s '$py_src' '$dir/ar/agent_resume.py' && [ ! -e '$dest' ] && grep -q '$dir/ar/agent-resume.zsh' '$zr' &&
  jq -e '.hooks.Stop[0].hooks[0].command | contains(\"$dir/ar/agent_resume.py\")' '$cs' >/dev/null"
# A changed installed copy is brought back, and --check sees the drift first.
sandbox; run
echo '# drift' >>"$dest/agent_resume.py"
run --check; rc=$?
check "drift: --check is exit 1 and names the file" bash -c "[ $rc = 1 ] && grep -q 'copy agent_resume.py' '$dir/out'"
run; rc=$?
check "drift: a run puts the repository's copy back" bash -c "[ $rc = 0 ] && cmp -s '$py_src' '$dest/agent_resume.py'"
run --bogus; rc=$?
check "usage: an unknown flag exits 2" test "$rc" = 2

# 10. The marker does not depend on the folder name: AGENT_RESUME_HOME=<home>/ar, applied three times,
#     leaves one group per event and --check exit 0; a handler of an older version is replaced too.
sandbox; mkdir -p "$home/.claude" "$home/.codex"
for i in 1 2 3; do env HOME="$home" AGENT_RESUME_HOME="$dir/ar" bash "$apply" >"$dir/out" 2>&1; done
env HOME="$home" AGENT_RESUME_HOME="$dir/ar" bash "$apply" --check >"$dir/out" 2>&1; rc=$?
check "marker: three runs with AGENT_RESUME_HOME=<home>/ar leave one group per event" bash -c "
  [ \"\$(jq '[.hooks[][]] | length' '$cs')\" = 5 ] && [ \"\$(jq '[.hooks[][]] | length' '$cx')\" = 4 ]"
check "marker: --check is exit 0 and says already installed" bash -c "[ $rc = 0 ] && grep -q 'already installed' '$dir/out'"
sandbox; mkdir -p "$home/.claude"
cat >"$cs" <<'EOS'
{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "/usr/bin/python3 -I \"/somewhere/else/agent_resume.py\" hook claude"}]}]}}
EOS
run; rc=$?
check "marker: an older handler from any folder is replaced, not duplicated" bash -c "[ $rc = 0 ] && [ \"\$(jq '.hooks.Stop | length' '$cs')\" = 1 ] && jq -e '.hooks.Stop[0].hooks[0].command | contains(\"$dest/agent_resume.py\")' '$cs' >/dev/null"

# 11. A hooks file the merge cannot handle: exit 2, the file named, and nothing at all is written
#     (not the copied files, not the zshrc, not the other hooks file).
for body in '{"hooks": []}' '{"hooks": "x"}' '{"hooks": {"Stop": "x"}}' '{"hooks": {"Stop": {"a": 1}}}'; do
  for which in claude codex; do
    sandbox; mkdir -p "$home/.claude" "$home/.codex"; printf 'export MINE=1\n' >"$zr"
    if [ $which = claude ]; then bad=$cs; good=$cx; else bad=$cx; good=$cs; fi
    printf '%s\n' "$body" >"$bad"; echo '{"theme": "dark"}' >"$good"
    before=$(snapshot)
    run; rc=$?
    check "bad hooks shape ($which $body): exit 2, names the file, no copied files" bash -c "[ $rc = 2 ] && grep -qF '$bad' '$dir/out' && [ ! -e '$dest' ]"
    check "bad hooks shape ($which $body): the whole sandbox is as before" test "$(snapshot)" = "$before"
  done
done
sandbox; mkdir -p "$home/.claude"; echo '{"hooks": null}' >"$cs"
run; rc=$?
check "hooks: null is fine" bash -c "[ $rc = 0 ] && [ \"\$(jq '.hooks.Stop | length' '$cs')\" = 1 ]"

# 12. A zshrc whose folder does not exist: exit 2 with a message, nothing written.
sandbox; mkdir -p "$home/.claude"
before=$(snapshot)
env HOME="$home" ZDOTDIR="$dir/no/such/dir" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "zshrc folder missing: exit 2, a message naming the folder, nothing written" bash -c "[ $rc = 2 ] && grep -q 'no/such/dir' '$dir/out'"
check "zshrc folder missing: the sandbox is as before" test "$(snapshot)" = "$before"

# 13. A settings file keeps its permission bits (GNU and BSD stat differ: `stat -f` is a different
#     option on GNU), and a symlinked file is written through, the link staying a link.
sandbox; mkdir -p "$home/.claude" "$home/.codex"; echo '{"theme":"dark"}' >"$cs"; echo '{}' >"$cx"; chmod 640 "$cs" "$cx"
run; rc=$?
check "mode: an existing 0640 settings.json and hooks.json stay 0640" bash -c "[ $rc = 0 ] && [ '$(mode "$cs")' = 640 ] && [ '$(mode "$cx")' = 640 ] && [ \"\$(jq -r .theme '$cs')\" = dark ]"
same "mode: no temporary file is left beside them" "$(find "$home/.claude" "$home/.codex" -type f | wc -l | tr -d ' ')" 2
sandbox; mkdir -p "$home/.claude" "$home/dot"; echo '{"theme":"dark"}' >"$home/dot/settings.json"; ln -s "$home/dot/settings.json" "$cs"
printf 'export MINE=1\n' >"$home/dot/zshrc"; ln -s "$home/dot/zshrc" "$zr"
run; rc=$?
check "symlink: settings.json stays a link and the target got the handlers" bash -c "[ $rc = 0 ] && [ -L '$cs' ] && [ \"\$(readlink '$cs')\" = '$home/dot/settings.json' ] && jq -e '.theme == \"dark\" and (.hooks.Stop | length) == 1' '$home/dot/settings.json' >/dev/null"
check "symlink: the zshrc stays a link and the target got the line" bash -c "[ -L '$zr' ] && grep -q 'agent-resume.zsh' '$home/dot/zshrc'"

# 14. The handler fails open: with the runtime gone it exits 0 (python would exit 2, which blocks a prompt
#     and keeps a turn going). An older handler (no guard) is replaced by the new form, then idempotent.
sandbox; mkdir -p "$home/.claude"; run
cmd=$(jq -r '.hooks.Stop[0].hooks[0].command' "$cs")
mv "$dest" "$dir/moved"
sh -c "$cmd" </dev/null >"$dir/hook.out" 2>&1; rc=$?
check "fail open: the installed command exits 0 and prints nothing when the runtime is missing" bash -c "[ $rc = 0 ] && [ ! -s '$dir/hook.out' ]"
mv "$dir/moved" "$dest"
sh -c "$cmd" </dev/null >"$dir/hook.out" 2>&1; rc=$?
check "fail open: with the runtime there it still runs (and exits 0 outside a terminal)" test "$rc" = 0
same "fail open: the handler still carries the marker" "$(own "$cs" Stop)" 1
sandbox; mkdir -p "$home/.claude"
old="/usr/bin/python3 -I \"$dest/agent_resume.py\" hook claude"
jq -n --arg c "$old" '{hooks: {Stop: [{hooks: [{type: "command", command: $c, timeout: 10}]}]}}' >"$cs"
run; rc=$?
check "old form: a handler written by the earlier version is replaced by the fail-open one" bash -c "[ $rc = 0 ] && [ \"\$(jq '.hooks.Stop | length' '$cs')\" = 1 ] && jq -e '.hooks.Stop[0].hooks[0].command | endswith(\"hook claude; exit 0\") and startswith(\"[ -f \")' '$cs' >/dev/null"
run --check; rc=$?
check "old form: and then --check is exit 0" test "$rc" = 0

# 15. AGENT_RESUME_HOME that would break out of the double quotes the zshrc line and the hook commands
#     put it in: exit 2, nothing written (not even the copied files).
for bad in 'a"b' 'a$b' 'a`b' 'a\b' $'a\nb'; do
  sandbox; mkdir -p "$home/.claude"; printf 'export MINE=1\n' >"$zr"
  before=$(snapshot)
  env HOME="$home" AGENT_RESUME_HOME="$dir/$bad" bash "$apply" >"$dir/out" 2>&1; rc=$?
  check "AGENT_RESUME_HOME ($(printf '%s' "$bad" | tr '\n' N)): exit 2, says why, nothing written" bash -c "[ $rc = 2 ] && grep -q 'AGENT_RESUME_HOME' '$dir/out'" 
  same "AGENT_RESUME_HOME ($(printf '%s' "$bad" | tr '\n' N)): the sandbox is as before" "$(snapshot)" "$before"
  check "AGENT_RESUME_HOME ($(printf '%s' "$bad" | tr '\n' N)): the folder was not created" test ! -e "$dir/$bad"
done

# 16. Only a line that is not a comment counts as the zshrc source line.
sandbox; mkdir -p "$home/.claude"; printf 'export MINE=1\n# source ~/x/agent-resume.zsh once\n   #agent-resume.zsh\n' >"$zr"
run; rc=$?
check "zshrc comment only: the source line is added" bash -c "[ $rc = 0 ] && [ \"\$(grep -vE '^[[:space:]]*#' '$zr' | grep -c 'source \"$dest/agent-resume.zsh\"')\" = 1 ]"
before=$(snapshot); run; rc=$?
check "zshrc comment only: a second run changes nothing" bash -c "[ $rc = 0 ] && [ \"\$(grep -c 'source \"$dest/agent-resume.zsh\"' '$zr')\" = 1 ]"
sandbox; printf 'export MINE=1\n# agent-resume.zsh is sourced below\n' >"$zr"
run --check; rc=$?
check "zshrc comment only: --check says it would add the line (exit 1)" bash -c "[ $rc = 1 ] && grep -q 'would source agent-resume.zsh' '$dir/out'"

# ======================================================================================
# Part 2: the runtime
# ======================================================================================
# A fake hc first on PATH. $FAKE_HC_GET and $FAKE_HC_LS name the files it prints; with
# $FAKE_HC_PIDFILE set and non-empty, `get` reports the pid in that file instead.
mkdir -p "$root/bin"
cat >"$root/bin/hc" <<'EOF'
#!/bin/sh
case "$1" in
  get)
    if [ -n "$FAKE_HC_PIDFILE" ] && [ -s "$FAKE_HC_PIDFILE" ]; then
      printf '{"pid": %s, "created_ms": %s}\n' "$(cat "$FAKE_HC_PIDFILE")" "${FAKE_HC_CREATED:-1000}"
    else
      cat "$FAKE_HC_GET"
    fi ;;
  ls) cat "$FAKE_HC_LS" ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$root/bin/hc"
export PATH="$root/bin:$PATH"
export XDG_STATE_HOME="$root/state"
export HC_TERMINAL_ID="term-1"
export FAKE_HC_GET="$root/hc-get.json" FAKE_HC_LS="$root/hc-ls.json"
state="$XDG_STATE_HOME/agent-resume/$HC_TERMINAL_ID.json"
printf '{"pid": 4242, "created_ms": 1000}\n' >"$FAKE_HC_GET"
mkdir -p "$XDG_STATE_HOME/agent-resume"

pyrun() { python3 -I -c 'import importlib.util, sys; sys.dont_write_bytecode = True
s = importlib.util.spec_from_file_location("ar", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
print(eval(sys.argv[2]))' "$py" "$1"; }
cp_quoted=$(pyrun 'm.shlex.quote(m.CONTINUE_PROMPT)')

# resume_command: claude, codex, agy; with and without a session, idle and busy.
same "resume_command claude, session, idle"  "$(pyrun "m.resume_command('claude', 'abc')")" "claude --resume abc"
same "resume_command claude, no session"     "$(pyrun "m.resume_command('claude', None)")" "claude --continue"
same "resume_command claude, session, busy"  "$(pyrun "m.resume_command('claude', 'abc', True)")" "claude --resume abc $cp_quoted"
same "resume_command claude, no session, busy" "$(pyrun "m.resume_command('claude', None, True)")" "claude --continue $cp_quoted"
same "resume_command codex, session, idle"   "$(pyrun "m.resume_command('codex', 'abc')")" "codex resume abc"
same "resume_command codex, no session"      "$(pyrun "m.resume_command('codex', None)")" "codex resume --last"
same "resume_command codex, session, busy"   "$(pyrun "m.resume_command('codex', 'abc', True)")" "codex resume abc $cp_quoted"
same "resume_command codex, no session, busy" "$(pyrun "m.resume_command('codex', None, True)")" "codex resume --last $cp_quoted"
same "resume_command agy, session, idle"     "$(pyrun "m.resume_command('agy', 'abc')")" "agy --conversation abc"
same "resume_command agy, no session"        "$(pyrun "m.resume_command('agy', None)")" "agy --continue"
same "resume_command agy, session, busy uses --prompt-interactive" "$(pyrun "m.resume_command('agy', 'abc', True)")" "agy --conversation abc --prompt-interactive $cp_quoted"
same "resume_command agy, no session, busy"  "$(pyrun "m.resume_command('agy', None, True)")" "agy --continue --prompt-interactive $cp_quoted"
case $cp_quoted in *"[auto-resume]"*) ok "the continue prompt is the [auto-resume] one" ;; *) fail "the continue prompt is the [auto-resume] one" ;; esac
same "resume_command quotes a hostile session id" "$(pyrun "m.resume_command('claude', 'a b;c\$(x)')")" "claude --resume 'a b;c\$(x)'"
same "resume_command: an unknown app resumes nothing" "$(pyrun "m.resume_command('vim', 'abc')")" "None"

# session_from_argv
same "session_from_argv claude --resume X" "$(pyrun "m.session_from_argv('claude', ['--resume', 'X'])")" "X"
same "session_from_argv claude -r X"       "$(pyrun "m.session_from_argv('claude', ['-r', 'X'])")" "X"
same "session_from_argv claude --resume=X" "$(pyrun "m.session_from_argv('claude', ['--resume=X'])")" "X"
same "session_from_argv claude --resume with no id" "$(pyrun "m.session_from_argv('claude', ['--resume'])")" "None"
same "session_from_argv claude --resume --flag"      "$(pyrun "m.session_from_argv('claude', ['--resume', '--verbose'])")" "None"
same "session_from_argv codex resume X"    "$(pyrun "m.session_from_argv('codex', ['resume', 'X'])")" "X"
same "session_from_argv codex resume --last" "$(pyrun "m.session_from_argv('codex', ['resume', '--last'])")" "None"
same "session_from_argv codex alone"       "$(pyrun "m.session_from_argv('codex', [])")" "None"
same "session_from_argv agy --conversation X" "$(pyrun "m.session_from_argv('agy', ['--conversation', 'X'])")" "X"
same "session_from_argv agy -r X (an alias of --conversation)" "$(pyrun "m.session_from_argv('agy', ['-r', 'X'])")" "X"
same "session_from_argv agy -r with no id" "$(pyrun "m.session_from_argv('agy', ['-r'])")" "None"
same "session_from_argv: claude's -r is not agy's" "$(pyrun "m.session_from_argv('codex', ['-r', 'X'])")" "None"
same "session_from_argv agy --conversation=X" "$(pyrun "m.session_from_argv('agy', ['--conversation=X'])")" "X"
same "session_from_argv: another app's flag does not count" "$(pyrun "m.session_from_argv('codex', ['--resume', 'X'])")" "None"

# pending
write_state() { # app session cwd created_ms busy
  jq -n --arg a "$1" --arg s "$2" --arg c "$3" --argjson t "$4" --argjson b "$5" \
    '{app: $a, session: (if $s == "" then null else $s end), cwd: $c, created_ms: $t, busy: $b, updated: 0}' >"$state"
}
write_state claude abc /work/proj 1000 false
out=$(python3 -I "$py" pending 9999); rc=$?
check "pending: a shell that is not the terminal's root prints nothing and leaves the file" bash -c "[ -z '$out' ] && [ $rc = 0 ] && [ -f '$state' ]"
out=$(python3 -I "$py" pending 4242)
same "pending: a matching shell prints cwd then the command" "$out" "$(printf '/work/proj\nclaude --resume abc')"
write_state claude abc /work/proj 1000 true
out=$(python3 -I "$py" pending 4242)
same "pending: a busy session is resumed with the [auto-resume] prompt" "$out" "$(printf '/work/proj\nclaude --resume abc %s' "$cp_quoted")"
write_state codex "" /work/proj 1000 false
out=$(python3 -I "$py" pending 4242)
same "pending: no session id falls back to the app's own continue" "$out" "$(printf '/work/proj\ncodex resume --last')"
write_state claude abc /work/proj 2000 true
out=$(python3 -I "$py" pending 4242)
check "pending: a different created_ms prints nothing and deletes the file" bash -c "[ -z '$out' ] && [ ! -e '$state' ]"
out=$(python3 -I "$py" pending 4242)
check "pending: with no state file it prints nothing" test -z "$out"
write_state claude abc /work/proj 1000 false
out=$(env -u HC_TERMINAL_ID python3 -I "$py" pending 4242)
check "pending: outside a herdr-core terminal (no HC_TERMINAL_ID) it prints nothing" bash -c "[ -z '$out' ] && [ -f '$state' ]"
printf '{not json' >"$state"
out=$(python3 -I "$py" pending 4242); rc=$?
check "pending: a corrupt state file prints nothing and does not fail" bash -c "[ -z '$out' ] && [ $rc = 0 ]"
rm -f "$state"

# mark: the zsh preexec calls it with the command line.
(cd "$root" && python3 -I "$py" mark 4242 'claude --resume sess-9 --model x')
check "mark: an agent launched by the root shell is remembered with its session" q '.app == "claude" and .session == "sess-9" and .busy == false and .created_ms == 1000 and (.cwd | length > 0)' "$state"
same "mark: records the folder the shell is in" "$(jq -r .cwd "$state")" "$(cd "$root" && pwd -P)"
rm -f "$state"
python3 -I "$py" mark 4242 'ls -la'
check "mark: a command that is not an agent is ignored" test ! -e "$state"
python3 -I "$py" mark 7777 'claude'
check "mark: a nested shell (pid not the terminal's) is ignored" test ! -e "$state"
python3 -I "$py" mark 4242 'codex'
check "mark: no session on the command line is stored as none" q '.app == "codex" and .session == null' "$state"
rm -f "$state"

# hook
rootpid="$root/rootpid"
hook() { # <app> <json> [fixed root pid]: run `hook` under a throwaway bash that is the root shell, or under a pid nobody has
  local app=$1 json=$2 fixed=${3-}
  : >"$rootpid"
  if [ -n "$fixed" ]; then
    printf '%s' "$fixed" >"$rootpid"
    printf '%s' "$json" | FAKE_HC_PIDFILE="$rootpid" python3 -I "$py" hook "$app"
  else
    FAKE_HC_PIDFILE="$rootpid" bash -c 'echo $$ >"$1"; printf "%s" "$2" | python3 -I "$3" hook "$4"; rc=$?; exit $rc' _ "$rootpid" "$json" "$py" "$app"
  fi
}
ev() { jq -nc --arg e "$1" --arg s "${2-sess-1}" '{hook_event_name: $e, session_id: $s, cwd: "/work/hooked"}'; }
busy() { jq -r '.busy' "$state"; }

rm -f "$state"
out=$(hook claude "$(ev UserPromptSubmit)")
check "hook: prints nothing (SessionStart stdout becomes agent context)" test -z "$out"
check "hook: UserPromptSubmit stores the session and cwd" q '.app == "claude" and .session == "sess-1" and .cwd == "/work/hooked" and .created_ms == 1000' "$state"
same "hook: UserPromptSubmit sets busy true" "$(busy)" true
for e in Stop StopFailure Interrupt Notification; do
  hook claude "$(ev UserPromptSubmit)" >/dev/null
  b1=$(busy)
  hook claude "$(ev "$e")" >/dev/null
  same "hook: $e after a prompt sets busy false (was $b1)" "$(busy)" false
done
hook claude "$(ev UserPromptSubmit)" >/dev/null
hook claude "$(ev SessionStart)" >/dev/null
same "hook: SessionStart sets busy false" "$(busy)" false
hook claude "$(ev SomethingElse)" >/dev/null
same "hook: an unknown event leaves busy false as it was" "$(busy)" false
hook claude "$(ev UserPromptSubmit)" >/dev/null
hook claude "$(ev SomethingElse)" >/dev/null
same "hook: an unknown event leaves busy true as it was" "$(busy)" true
hook codex "$(ev Stop codex-sess)" >/dev/null
check "hook: the app and the new session replace the old" q '.app == "codex" and .session == "codex-sess" and .busy == false' "$state"

# A compaction fires SessionStart in the middle of a turn: busy and the folder stay.
hook claude "$(ev UserPromptSubmit)" >/dev/null
hook claude "$(jq -nc '{hook_event_name: "SessionStart", session_id: "sess-1", source: "compact", cwd: "/work/elsewhere"}')" >/dev/null
same "hook: SessionStart with source compact keeps busy true" "$(busy)" true
same "hook: SessionStart with source compact keeps the folder" "$(jq -r .cwd "$state")" "/work/hooked"
out=$(python3 -I "$py" pending 4242)
same "hook: after a compaction mid-turn, pending still carries the [auto-resume] prompt" "$out" "$(printf '/work/hooked\nclaude --resume sess-1 %s' "$cp_quoted")"
for src in startup resume clear; do
  hook claude "$(ev UserPromptSubmit)" >/dev/null
  hook claude "$(jq -nc --arg s "$src" '{hook_event_name: "SessionStart", session_id: "sess-1", source: $s, cwd: ("/work/new-" + $s)}')" >/dev/null
  same "hook: SessionStart $src sets busy false" "$(busy)" false
  same "hook: SessionStart $src takes the payload's folder" "$(jq -r .cwd "$state")" "/work/new-$src"
done

# cwd: only a session's start takes the payload's folder; every other event keeps the record's.
hook claude "$(jq -nc '{hook_event_name: "SessionStart", session_id: "sess-1", source: "startup", cwd: "/work/start"}')" >/dev/null
for e in UserPromptSubmit Stop StopFailure Interrupt Notification SomethingElse; do
  hook claude "$(jq -nc --arg e "$e" '{hook_event_name: $e, session_id: "sess-1", cwd: "/work/after-cd"}')" >/dev/null
  same "hook: $e keeps the folder the session started in" "$(jq -r .cwd "$state")" "/work/start"
done
hook claude "$(jq -nc '{hook_event_name: "SessionStart", session_id: "sess-1", cwd: "/work/after-cd"}')" >/dev/null
same "hook: a SessionStart with no source keeps the folder" "$(jq -r .cwd "$state")" "/work/start"
rm -f "$state"
hook claude "$(jq -nc '{hook_event_name: "Stop", session_id: "sess-1", cwd: "/work/first-seen"}')" >/dev/null
same "hook: a record with no folder takes the payload's, on any event" "$(jq -r .cwd "$state")" "/work/first-seen"

# A state file of another terminal incarnation (created_ms differs) is replaced, not merged.
write_state claude old-sess /old/dir 555 true
hook claude "$(jq -nc '{hook_event_name: "SessionStart", session_id: "new"}')" >/dev/null
check "hook: a state from another terminal incarnation is replaced" q '.session == "new" and .created_ms == 1000 and .busy == false and .cwd != "/old/dir"' "$state"

# Not the terminal's own agent: nothing is written.
rm -f "$state"
hook claude "$(ev UserPromptSubmit)" 999999 >/dev/null
check "hook: an agent that is not the terminal's own (root pid not an ancestor) writes nothing" test ! -e "$state"
out=$(printf '%s' "$(ev UserPromptSubmit)" | env -u HC_TERMINAL_ID python3 -I "$py" hook claude)
check "hook: outside a herdr-core terminal it writes nothing" bash -c "[ -z '$out' ] && [ ! -e '$state' ]"
hook claude '{"hook_event_name": "UserPromptSubmit"}' >/dev/null
check "hook: a payload with no session_id writes nothing" test ! -e "$state"
hook claude 'not json' >/dev/null
check "hook: a payload that is not JSON writes nothing" test ! -e "$state"

# Real process trees: root bash -> [zsh] -> agent -> sh -> hook. The agent is a small python script that
# runs the hook through `sh -c`, as an agent runs a hook command.
cat >"$root/tree-agent.py" <<'EOS'
import subprocess, sys
sys.exit(subprocess.run(["sh", "-c", 'python3 -I "$1" hook claude; exit $?', "_", sys.argv[1]]).returncode)
EOS
tree() { # <direct|nested> <json>: nested puts a zsh between the root and the agent
  : >"$rootpid"; rm -f "$state"
  if [ "$1" = direct ]; then
    FAKE_HC_PIDFILE="$rootpid" bash -c 'echo $$ >"$1"; printf "%s" "$2" | python3 -I "$3" "$4"; rc=$?; exit $rc' _ "$rootpid" "$2" "$root/tree-agent.py" "$py"
  else
    FAKE_HC_PIDFILE="$rootpid" bash -c 'echo $$ >"$1"; printf "%s" "$2" | zsh -c "python3 -I \"\$0\" \"\$1\"; exit \$?" "$3" "$4"; rc=$?; exit $rc' _ "$rootpid" "$2" "$root/tree-agent.py" "$py"
  fi
}
if command -v zsh >/dev/null 2>&1; then
  tree direct "$(ev UserPromptSubmit)"
  check "hook tree: root -> agent -> sh -> hook records the agent" q '.session == "sess-1" and .busy == true' "$state"
  tree nested "$(ev UserPromptSubmit)"
  check "hook tree: root -> zsh -> agent -> sh -> hook (an agent nested in a shell) writes nothing" test ! -e "$state"
else
  skipped "hook tree cases need zsh, which is not installed"
fi

# A newline in the folder (or the command) would make the shell run what follows it: pending prints
# nothing and keeps the record.
write_state claude abc $'/work/x\ntouch /tmp/PWNED' 1000 false
out=$(python3 -I "$py" pending 4242); rc=$?
check "pending: a folder with a newline prints nothing, exits 0 and keeps the record" bash -c "[ -z '$out' ] && [ $rc = 0 ] && [ -f '$state' ]"
write_state claude $'a\nb' /work/proj 1000 false
out=$(python3 -I "$py" pending 4242)
check "pending: a command with a newline (in the session id) prints nothing and keeps the record" bash -c "[ -z '$out' ] && [ -f '$state' ]"
rm -f "$state"

# The state folder is 0700 and each record 0600, whatever the umask; no temporary file stays.
st2="$root/state-perm"
(umask 022; cd "$root" && XDG_STATE_HOME="$st2" python3 -I "$py" mark 4242 'claude --resume p1')
check "permissions: under umask 022 the state folder is 0700 and the record 0600" bash -c "[ '$(mode "$st2/agent-resume")' = 700 ] && [ '$(mode "$st2/agent-resume/$HC_TERMINAL_ID.json")' = 600 ]"
same "permissions: nothing but the record is in the folder" "$(ls -A "$st2/agent-resume")" "$HC_TERMINAL_ID.json"
mkdir -p "$root/state-old/agent-resume"; chmod 755 "$root/state-old/agent-resume"
(umask 022; cd "$root" && XDG_STATE_HOME="$root/state-old" python3 -I "$py" mark 4242 'claude')
same "permissions: a state folder an older version made 0755 is made 0700" "$(mode "$root/state-old/agent-resume")" 700

# A terminal id is a file name: anything that could leave the folder, or is not [A-Za-z0-9_-][A-Za-z0-9._-]*, does nothing.
st3="$root/state-id"; mkdir -p "$st3/agent-resume"
jq -n '{app: "claude", session: "x", cwd: "/work", created_ms: 1000, busy: false, updated: 0}' >"$st3/x.json"
for badid in '../x' '..' '.hidden' 'a/b' 'a b' $'term-1\n'; do
  (cd "$root" && HC_TERMINAL_ID="$badid" XDG_STATE_HOME="$st3" python3 -I "$py" mark 4242 'claude --resume y')
  printf '%s' '{"hook_event_name": "UserPromptSubmit", "session_id": "s"}' | HC_TERMINAL_ID="$badid" XDG_STATE_HOME="$st3" FAKE_HC_PIDFILE="" python3 -I "$py" hook claude
  out=$(HC_TERMINAL_ID="$badid" XDG_STATE_HOME="$st3" python3 -I "$py" pending 4242)
  check "terminal id ($(printf '%s' "$badid" | tr '\n' N)): mark, hook and pending do nothing" bash -c "
    [ -z '$out' ] && [ \"\$(ls -A '$st3/agent-resume' | wc -l | tr -d ' ')\" = 0 ] && jq -e '.session == \"x\"' '$st3/x.json' >/dev/null"
done
(cd "$root" && HC_TERMINAL_ID='a.b-c_1' XDG_STATE_HOME="$st3" python3 -I "$py" mark 4242 'claude --resume y')
check "terminal id: a valid id with a dot, dash and underscore is remembered" test -f "$st3/agent-resume/a.b-c_1.json"

# gc: a terminal herdr-core says is finished or exited, or one it does not list,
# loses its file only once the record has been idle for over a week. A live or
# recovering terminal always keeps its file.
now=$(date +%s)
printf '{"terminals": [{"address": "term-1", "state": "live"}, {"address": "term-2", "state": "exited"}, {"address": "term-4", "state": "finished"}, {"address": "term-5", "state": "starting"}, {"address": "term-6", "state": "restoring"}, {"address": "term-12", "state": "exited"}, {"address": "term-13", "state": "finished"}]}\n' >"$FAKE_HC_LS"
d="$XDG_STATE_HOME/agent-resume"
gcrec() { jq -n --argjson u "$2" '{app: "claude", session: "s", cwd: "/", created_ms: 1, busy: false, updated: $u}' >"$d/$1.json"; }
gcrec term-1 "$((now - 10 * 86400))"             # live, even if idle over a week: stays
for t in term-2 term-4 term-5 term-6; do gcrec $t "$now"; done
gcrec term-3 "$now"                              # not listed, fresh: a terminal not recovered yet
gcrec term-7 "$((now - 8 * 86400))"              # not listed, over a week old
gcrec term-8 "$((now - 6 * 86400))"              # not listed, under a week old
echo '{}' >"$d/term-10.json"                     # not listed, no "updated": its file is fresh
gcrec term-12 "$((now - 8 * 86400))"             # exited, over a week old
gcrec term-13 "$((now - 8 * 86400))"             # finished, over a week old
python3 -I "$py" gc
for t in term-1 term-2 term-3 term-4 term-5 term-6 term-8 term-10; do check "gc: $t stays" test -f "$d/$t.json"; done
for t in term-7 term-12 term-13; do check "gc: $t goes" test ! -e "$d/$t.json"; done
echo 'garbage' >"$FAKE_HC_LS"
echo '{}' >"$d/term-9.json"; gcrec term-11 "$((now - 30 * 86400))"
python3 -I "$py" gc
check "gc: when hc gives no answer, nothing is deleted" bash -c "[ -f '$d/term-9.json' ] && [ -f '$d/term-11.json' ]"
printf '{"terminals": []}\n' >"$FAKE_HC_LS"
python3 -I "$py" gc
check "gc: an empty listing still deletes only the week-old unlisted record" bash -c "[ ! -e '$d/term-11.json' ] && [ -f '$d/term-9.json' ]"


# ======================================================================================
# Part 3: agent-resume.zsh in a real interactive zsh on a pty, under a herdr-core parent
# ======================================================================================
zsh_skip=""
command -v zsh >/dev/null 2>&1 || zsh_skip="zsh is not installed"
[ -z "$zsh_skip" ] && ! command -v cc >/dev/null 2>&1 && zsh_skip="no C compiler (cc) to build the herdr-core stand-in"
if [ -z "$zsh_skip" ]; then
  mkdir -p "$root/pty"
  cc -o "$root/pty/herdr-core" "$repo/tests/agent-resume-pty.c" -lutil >"$root/pty/cc.log" 2>&1 ||
    cc -o "$root/pty/herdr-core" "$repo/tests/agent-resume-pty.c" >>"$root/pty/cc.log" 2>&1 ||
    zsh_skip="the herdr-core stand-in (tests/agent-resume-pty.c) did not compile: $(tail -1 "$root/pty/cc.log")"
fi
if [ -n "$zsh_skip" ]; then
  skipped "the agent-resume.zsh cases (root-shell gate, record on launch, precmd clear, line-init resume): $zsh_skip"
else
  cp "$root/pty/herdr-core" "$root/pty/notcore"
  # The probe that tells whether the zsh file registered its hooks.
  zprobe='print -r -- "HOOKS[${preexec_functions}|${precmd_functions}]"'
  # A fake claude: logs where and how it was started, and what the state file held while it ran.
  cat >"$root/bin/claude" <<'EOS'
#!/bin/sh
printf '%s|%s\n' "$(pwd -P)" "$*" >>"$ZT_CLAUDE_LOG"
# ZT_HOOK_PY: act as an agent that runs its SessionStart hook (what Claude Code does at startup).
[ -n "$ZT_HOOK_PY" ] && printf '%s' "{\"hook_event_name\": \"SessionStart\", \"session_id\": \"hook-sess\", \"source\": \"startup\", \"cwd\": \"$(pwd -P)\"}" | /usr/bin/python3 -I "$ZT_HOOK_PY" hook claude
[ -f "$ZT_STATE" ] && cp "$ZT_STATE" "$ZT_CLAUDE_LOG.state"
exit 0
EOS
  chmod +x "$root/bin/claude"
  zt=0
  # zcase <parent: herdr-core|notcore> <script text>: a fresh ZDOTDIR, pid file and logs; the output is in $zdir/out
  zcase() {
    zt=$((zt + 1)); zdir="$root/z$zt"; mkdir -p "$zdir/zd" "$zdir/work"
    zstate="$XDG_STATE_HOME/agent-resume/$HC_TERMINAL_ID.json"
    rm -f "$zstate" "$zdir/claude.log" "$zdir/claude.log.state"
    : >"$zdir/pid"
    printf '%s\n' "PS1='READY> '" '[[ -s $FAKE_HC_PIDFILE ]] || print -r -- $$ >$FAKE_HC_PIDFILE' 'source "$AR_ZSH"' >"$zdir/zd/.zshrc"
    printf '%s\n' "$2" >"$zdir/script"
  }
  zrun() { # <parent>: run the case; exit status in zrc
    env -i HOME="$zdir" ZDOTDIR="$zdir/zd" PATH="$PATH" TERM=dumb HC_TERMINAL_ID="${ZT_TID:-$HC_TERMINAL_ID}" XDG_STATE_HOME="$XDG_STATE_HOME" ZT_HOOK_PY="${ZT_HOOK_PY-}" \
      FAKE_HC_PIDFILE="$zdir/pid" FAKE_HC_LS="$zdir/ls.json" FAKE_HC_GET="$FAKE_HC_GET" AR_ZSH="$zsh_run_src" \
      ZT_CLAUDE_LOG="$zdir/claude.log" ZT_STATE="$zstate" \
      "$root/pty/$1" "$zdir/script" 'READY>' 20 zsh -i -d >"$zdir/out" 2>&1
    zrc=$?
  }
  zwrite() { # app session busy cwd created_ms
    jq -n --arg a "$1" --arg s "$2" --argjson b "$3" --arg c "$4" --argjson t "$5" \
      '{app: $a, session: $s, cwd: $c, created_ms: $t, busy: $b, updated: 0}' >"$zstate"
  }
  zhas() { grep -qF -- "$1" "$zdir/out"; }
  printf '{"terminals": [{"address": "term-1", "state": "live"}]}\n' >"$root/ls-live.json"
  zls() { cp "$root/ls-live.json" "$zdir/ls.json"; }

  # root-shell gate
  zcase x "$zprobe
exit"; zls; zrun herdr-core
check "zsh: a root shell whose parent is herdr-core registers preexec and precmd" bash -c "[ $zrc = 0 ] && grep -qF 'HOOKS[_ar_preexec|_ar_precmd]' '$zdir/out'"
zcase x "$zprobe
exit"; zls; zrun notcore
check "zsh: a shell whose parent is not herdr-core registers nothing" bash -c "[ $zrc = 0 ] && grep -qF 'HOOKS[|]' '$zdir/out'"
zcase x "exit"; zls; zwrite claude abc true "$zdir/work" 1000; zrun notcore
check "zsh: and with a record present it resumes nothing and leaves the record" bash -c "[ ! -e '$zdir/claude.log' ] && [ -f '$zstate' ]"
zcase x "zsh -i -d
$zprobe
claude
exit
exit"; zls; zrun herdr-core
check "zsh: a nested interactive zsh registers nothing and records nothing" bash -c "
  [ $zrc = 0 ] && grep -qF 'HOOKS[|]' '$zdir/out' && [ -e '$zdir/claude.log' ] && [ ! -e '$zdir/claude.log.state' ] && [ ! -e '$zstate' ]"

  # record on launch, clear after a normal exit
  zcase x "claude --resume sess-7
exit"; zls; zrun herdr-core
check "zsh: launching claude records the app and session while it runs" bash -c "
  [ $zrc = 0 ] && jq -e '.app == \"claude\" and .session == \"sess-7\" and .busy == false and .created_ms == 1000' '$zdir/claude.log.state' >/dev/null"
check "zsh: precmd clears the record after the agent exits" test ! -e "$zstate"

  # precmd must not clear before any command ran (pending printed nothing), and clears after one
  zcase x "exit"; zls; zwrite vim abc false "$zdir/work" 1000; zrun herdr-core
check "zsh: no command ran and pending printed nothing: the record stays" bash -c "[ $zrc = 0 ] && [ -f '$zstate' ]"
zcase x "true
exit"; zls; zwrite vim abc false "$zdir/work" 1000; zrun herdr-core
check "zsh: once a command has run, the next prompt clears the record" bash -c "[ $zrc = 0 ] && [ ! -e '$zstate' ]"

  # line-init runs the resume command
  zcase x "exit"; zls; zwrite claude abc false "$zdir/work" 1000; zrun herdr-core
check "zsh: an idle record resumes in its folder with no prompt" bash -c "
  [ $zrc = 0 ] && [ \"\$(cat '$zdir/claude.log')\" = \"\$(cd '$zdir/work' && pwd -P)|--resume abc\" ]"
check "zsh: and the record is cleared after the resumed agent exits" test ! -e "$zstate"
zcase x "exit"; zls; zwrite claude abc true "$zdir/work" 1000; zrun herdr-core
check "zsh: a busy record resumes with the [auto-resume] prompt" bash -c "
  [ $zrc = 0 ] && grep -qF -- '--resume abc [auto-resume]' '$zdir/claude.log'"
  # A folder with a newline in it must not become a command: the record stays and nothing runs.
  zcase x "exit"; zls; zwrite claude abc false "$zdir/work"$'\ntouch '"$zdir/PWNED" 1000; zrun herdr-core
check "zsh: a folder with a newline: nothing is run (no PWNED), claude is not started, the record stays" bash -c "
  [ $zrc = 0 ] && [ ! -e '$zdir/PWNED' ] && [ ! -e '$zdir/claude.log' ] && [ -f '$zstate' ]"
  # The shell side alone, with an agent_resume.py that does print a newline-split path: split at the last newline.
  zcase x "exit"; zls; zwrite claude abc false "$zdir/work" 1000
  mkdir -p "$zdir/stub"; cp "$zsh_run_src" "$zdir/stub/agent-resume.zsh"
  printf '%s\n' 'import sys' 'if sys.argv[1] == "pending":' '    print(sys.argv[0].rsplit("/", 1)[0] + "/work")' '    print("touch " + sys.argv[0].rsplit("/", 1)[0] + "/PWNED")' '    print("claude --resume abc")' >"$zdir/stub/agent_resume.py"
  ZSH_SAVE=$zsh_run_src; zsh_run_src="$zdir/stub/agent-resume.zsh"; zrun herdr-core; zsh_run_src=$ZSH_SAVE
check "zsh: a pending that prints three lines: the folder is everything before the last newline, so nothing is run" bash -c "
  [ $zrc = 0 ] && [ ! -e '$zdir/stub/PWNED' ] && [ ! -e '$zdir/claude.log' ]"

  # A saved folder that is gone: no resume, the record stays, one line says so.
  zcase x "exit"; zls; zwrite claude abc false "$zdir/gone" 1000; zrun herdr-core
check "zsh: a missing saved folder: claude is not started, the record stays, one line says so" bash -c "
  [ $zrc = 0 ] && [ ! -e '$zdir/claude.log' ] && [ -f '$zstate' ] &&
  grep -qF 'agent-resume: $zdir/gone is gone; not resuming claude --resume abc' '$zdir/out'"

  # A terminal id that is not a plain name (../x would reach a file outside the state folder): the file does nothing.
  zcase x "$zprobe
exit"; zls; jq -n --arg c "$zdir/work" '{app: "claude", session: "abc", cwd: $c, created_ms: 1000, busy: false, updated: 0}' >"$XDG_STATE_HOME/x.json"
  ZT_TID='../x' zrun herdr-core
check "zsh: HC_TERMINAL_ID=../x registers nothing, resumes nothing and leaves the file" bash -c "
  [ $zrc = 0 ] && grep -qF 'HOOKS[|]' '$zdir/out' && [ ! -e '$zdir/claude.log' ] && [ -f '$XDG_STATE_HOME/x.json' ]"
  rm -f "$XDG_STATE_HOME/x.json"

  # The shell's start runs gc: a record herdr-core lists as finished is gone afterwards.
  zcase x "sleep 2
exit"; printf '{"terminals": [{"address": "term-1", "state": "live"}, {"address": "term-gc", "state": "finished"}]}\n' >"$zdir/ls.json"
  jq -n '{app: "claude", session: "s", cwd: "/", created_ms: 1, busy: false, updated: 0}' >"$XDG_STATE_HOME/agent-resume/term-gc.json"
  zrun herdr-core
check "zsh: starting a root shell collects the record of a finished terminal" bash -c "[ $zrc = 0 ] && [ ! -e '$XDG_STATE_HOME/agent-resume/term-gc.json' ]"

  # A launch inside a compound line (cd x && claude): preexec sees `cd` first and does not mark it, but
  # the agent's own SessionStart hook records it (it is still the root shell's child), and precmd clears it.
  zcase x "cd $root/z$((zt + 1))/work && claude
exit"; zls; ZT_HOOK_PY="$py_src" zrun herdr-core
check "zsh: cd work && claude: the agent's hook records the session in the folder it started in" bash -c "
  [ $zrc = 0 ] && jq -e '.app == \"claude\" and .session == \"hook-sess\" and .cwd == \"'\"\$(cd '$zdir/work' && pwd -P)\"'\"' '$zdir/claude.log.state' >/dev/null"
check "zsh: cd work && claude: and the record is cleared when claude exits" test ! -e "$zstate"
fi

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all passed"
