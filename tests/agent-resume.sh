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
# APPLY=<path> and PY=<path> run another installer or runtime, e.g. a mutant,
# to show the cases fail without the behaviour they guard.
#
# Sandboxes are left under the printed directory rather than removed: the
# guard on this machine refuses recursive deletion, and a test that has to
# step around its own subject is not testing it.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apply="${APPLY:-$repo/scripts/apply-agent-resume.sh}"
py="${PY:-$repo/.agents/agent-resume/agent_resume.py}"
zsh_src="$repo/.agents/agent-resume/agent-resume.zsh"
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
same() { # name, actual, expected
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (got: $2 / want: $3)"; fi
}

# ======================================================================================
# Part 1: the installer
# ======================================================================================
marker='agent-resume/agent_resume.py'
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
check "fresh: Claude Code's handler runs the installed copy, with a timeout" q '.hooks.Stop[0].hooks[0] | .type == "command" and (.command | contains("/.config/agent-resume/agent_resume.py") and endswith("hook claude")) and .timeout == 10' "$cs"
check "fresh: Codex has one handler per wanted event" codex_events_ok
check "fresh: Codex's handlers say hook codex" q '[.hooks[][].hooks[].command | endswith("hook codex")] | all' "$cx"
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
  jq -e --slurpfile b '$dir/settings.before' '.hooks.Stop[1:3] == \$b[0].hooks.Stop and (.hooks.Stop | length) == 3 and (.hooks.Stop[0].hooks[0].command | contains(\"agent-resume/agent_resume.py\"))' '$cs' >/dev/null"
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
  {"hooks": [{"type": "command", "command": "python3 /old/place/agent-resume/agent_resume.py hook claude", "timeout": 99}]},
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
  "PreCompact": [{"hooks": [{"type": "command", "command": "python3 /x/agent-resume/agent_resume.py hook claude"}]}],
  "PostToolUse": [
    {"hooks": [{"type": "command", "command": "echo theirs"}, {"type": "command", "command": "python3 /x/agent-resume/agent_resume.py hook claude"}]},
    {"hooks": [{"type": "command", "command": "python3 /x/agent-resume/agent_resume.py hook claude"}]},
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

# gc: files of terminals that are not live go; live ones stay.
printf '{"terminals": [{"address": "term-1", "state": "live"}, {"address": "term-2", "state": "exited"}]}\n' >"$FAKE_HC_LS"
d="$XDG_STATE_HOME/agent-resume"
for t in term-1 term-2 term-3; do echo '{}' >"$d/$t.json"; done
python3 -I "$py" gc
check "gc: the live terminal's file stays, the exited and the unknown go" bash -c "[ -f '$d/term-1.json' ] && [ ! -e '$d/term-2.json' ] && [ ! -e '$d/term-3.json' ]"
echo 'garbage' >"$FAKE_HC_LS"
echo '{}' >"$d/term-9.json"
python3 -I "$py" gc
check "gc: when hc gives no answer, nothing is deleted" test -f "$d/term-9.json"

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all passed"
