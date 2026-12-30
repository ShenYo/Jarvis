#!/usr/bin/env bash
# Tests for scripts/apply-claude-guard.sh, each in its own sandbox
# CLAUDE_CONFIG_DIR, so the real ~/.claude is never read or written.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apply="$repo/scripts/apply-claude-guard.sh"
guard="$repo/.agents/claude-guard/guard.json"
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
root=$(mktemp -d "${TMPDIR:-/tmp}/claude-guard-test.XXXXXX") && [ -n "$root" ] || exit 1
# The real usage file must never affect a result.
export CLAUDE_USAGE_CACHE_FILE="$root/no-usage.json"
echo "sandboxes: $root"

fails=0
n=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { # name, then a command that must succeed
  local name=$1; shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}
sandbox() { n=$((n + 1)); dir="$root/$n"; mkdir -p "$dir"; s="$dir/settings.json"; r="$dir/claude-guard.applied.json"; }
run() { CLAUDE_CONFIG_DIR="$dir" bash "$apply" "$@" >"$dir/out" 2>&1; }
q() { jq -e "$1" "$s" >/dev/null; }
q_file() { jq -e "$1" "$2" >/dev/null; }
# A copy of the repository whose guard.json is the real one passed through a
# jq filter: how a test stands in for a later revision of the guard.
alt_guard() {
  local alt="$root/alt-$n"
  mkdir -p "$alt/scripts" "$alt/.agents/claude-guard"
  cp "$apply" "$alt/scripts/"
  cp "$repo/.agents/claude-guard/bash-guard.py" "$repo/.agents/claude-guard/session-notes.py" \
     "$repo/.agents/claude-guard/shell-syntax.py" "$repo/.agents/claude-guard/review-round.py" \
     "$repo/.agents/claude-guard/doctor-check.py" "$alt/.agents/claude-guard/"
  cp -R "$repo/.agents/claude-guard/idle-compact" "$alt/.agents/claude-guard/"
  jq "$1" "$guard" >"$alt/.agents/claude-guard/guard.json"
  echo "$alt/scripts/apply-claude-guard.sh"
}
run_with() { local script=$1; shift; CLAUDE_CONFIG_DIR="$dir" bash "$script" "$@" >"$dir/out" 2>&1; }
snapshot() { # every file the script could write; not the test's own output
  (cd "$dir" && find . \( -type f -o -type l \) ! -name out ! -name 'snap.*' | sort |
    while read -r f; do printf '%s ' "$f"; cksum <"$f"; done)
}

first_deny=$(jq -r '.permissions.deny[0]' "$guard")

# 1. No settings file: the guard is written whole, and the record kept.
sandbox
run; rc=$?
check "fresh: exit 0" test "$rc" = 0
check "fresh: every deny rule present" q "(.permissions.deny | sort) == ($(jq -c '.permissions.deny | sort' "$guard"))"
check "fresh: no error output, and no backup named that was not made" bash -c "! grep -qiE 'no such file|error|previous copy' '$dir/out'"
check "fresh: bypass mode disabled" q '.permissions.disableBypassPermissionsMode == "disable"'
check "fresh: hook installed" cmp -s "$repo/.agents/claude-guard/bash-guard.py" "$dir/hooks/claude-guard.py"
check "fresh: hook entry fails closed" q '.hooks.PreToolUse[-1].matcher == "Bash" and .hooks.PreToolUse[-1].hooks[0].onFailure == "block"'
check "fresh: session-notes hook installed" cmp -s "$repo/.agents/claude-guard/session-notes.py" "$dir/hooks/jarvis-session-notes.py"
check "fresh: session-notes hook runs on every prompt" q '.hooks.UserPromptSubmit[-1].hooks[0].command | contains("hooks/jarvis-session-notes.py")'
check "fresh: session-notes hook runs after every tool batch" q '[.hooks.PostToolBatch[] | select((.matcher // "") == "" and (.hooks[0].command | contains("hooks/jarvis-session-notes.py")) and .hooks[0].timeout == 10)] | length == 1'
check "fresh: session-notes hook runs after a compaction" q '[.hooks.SessionStart[] | select(.matcher == "compact" and (.hooks[0].command | contains("hooks/jarvis-session-notes.py")))] | length == 1'
check "fresh: session-notes hook lists handoffs at startup and resume" q '[.hooks.SessionStart[] | select(.matcher == "startup|resume" and (.hooks[0].command | contains("hooks/jarvis-session-notes.py")) and .hooks[0].timeout == 10)] | length == 1'
check "fresh: session-notes hook runs before an automatic compaction only" q '[.hooks.PreCompact[] | select(.hooks[0].command | contains("hooks/jarvis-session-notes.py")) | .matcher] == ["auto"]'
check "fresh: session-notes hook runs when a turn ends" q '[.hooks.Stop[] | select(.hooks[0].command | contains("hooks/jarvis-session-notes.py") and (contains("--idle") | not))] | length == 1'
check "fresh: the idle save waits in the background at a turn's end" q '[.hooks.Stop[] | .hooks[0] | select(.command | endswith("\"$f\" --idle")) | [.asyncRewake, .timeout]] == [[true, 1900]]'
# A UserPromptSubmit hook that exits 2 refuses the prompt, so a missing hook
# file must be a silent no-op, never Python's "can't open file" exit 2.
# Every group that runs the session-notes hook is checked, each by its matcher.
notes_groups() { # event -> "index<TAB>matcher" of each session-notes group
  jq -r --arg ev "$1" '.hooks[$ev] | to_entries[]
    | select(.value.hooks[0].command | contains("hooks/jarvis-session-notes.py"))
    | "\(.key)\t\(.value.matcher // "")"' "$s"
}
check "fresh: session-notes groups are UserPromptSubmit, SessionStart compact and startup|resume" test \
  "$( { notes_groups UserPromptSubmit; notes_groups SessionStart; } | cut -f2 | tr '\n' ,)" = ",compact,startup|resume,"
for ev in UserPromptSubmit PostToolBatch SessionStart PreCompact Stop SessionEnd; do
  while IFS=$'\t' read -r i m; do
    cmd=$(jq -r --arg ev "$ev" --argjson i "$i" '.hooks[$ev][$i].hooks[0].command' "$s")
    out=$(echo '{}' | CLAUDE_CONFIG_DIR="$root/no-such-dir" bash -c "$cmd" 2>&1); rc=$?
    check "missing session-notes hook file: $ev ${m:-(all)} command exits 0 silently" test "$rc:$out" = "0:"
    check "fresh: session-notes $ev ${m:-(all)} keeps its timeout" q ".hooks.$ev[$i].hooks[0] | .timeout == (if .asyncRewake then 1900 else 10 end)"
  done < <(notes_groups "$ev")
done
# With the hook file in place, each installed command runs it: a broken path
# would otherwise fail open, and the feature would vanish with CI green.
p="$dir/proj"; mkdir -p "$p/docs/temp/session-notes"; p=$(cd "$p" && pwd -P); git -C "$p" init -q
printf 'docs/temp/\n' >"$p/.gitignore"; : >"$p/docs/temp/session-notes/s1.md"
mkdir -p "$p/docs/temp/handoff"; printf '# Handoff: t1\n\nStatus: active\n' >"$p/docs/temp/handoff/t1.md"
printf '{"type":"assistant","isSidechain":false,"message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":1000,"cache_read_input_tokens":398998}}}\n' >"$dir/t.jsonl"
names_notes() { # event, notes path; reads $out
  jq -e --arg ev "$1" --arg f "$2" \
    '.hookSpecificOutput.hookEventName == $ev and (.hookSpecificOutput.additionalContext | contains($f))' <<<"$out" >/dev/null
}
for ev in UserPromptSubmit SessionStart; do
  while IFS=$'\t' read -r i m; do
    cmd=$(jq -r --arg ev "$ev" --argjson i "$i" '.hooks[$ev][$i].hooks[0].command' "$s")
    src=${m%%|*}; src=${src:-compact}  # the group's first matcher; compact otherwise
    event=$(jq -nc --arg ev "$ev" --arg c "$p" --arg t "$dir/t.jsonl" --arg o "$src" \
      '{hook_event_name:$ev,session_id:"s1",cwd:$c,transcript_path:$t,source:$o}')
    out=$(echo "$event" | CLAUDE_CONFIG_DIR="$dir" CLAUDE_PROJECT_DIR="$p" bash -c "$cmd" 2>/dev/null); rc=$?
    check "installed $ev ${m:-(all)} command exits 0" test "$rc" = 0
    if [ "$src" = startup ]; then want="$p/docs/temp/handoff/"; else want="$p/docs/temp/session-notes/s1.md"; fi
    check "installed $ev ${m:-(all)} command runs the hook" names_notes "$ev" "$want"
  done < <(notes_groups "$ev")
done
# PostToolBatch has no source or transcript: it speaks only for the usage hint,
# so give it a usage file inside the sandbox (never the real one).
mkdir -p "$dir/tmp"
jq -nc --argjson r "$(( $(date +%s) + 3600 ))" '{five_hour:{utilization:96,resets_at:$r}}' >"$dir/usage.json"
while IFS=$'\t' read -r i m; do
  cmd=$(jq -r --argjson i "$i" '.hooks.PostToolBatch[$i].hooks[0].command' "$s")
  event=$(jq -nc --arg c "$p" '{hook_event_name:"PostToolBatch",session_id:"s1",cwd:$c}')
  out=$(echo "$event" | CLAUDE_CONFIG_DIR="$dir" CLAUDE_PROJECT_DIR="$p" CLAUDE_USAGE_CACHE_FILE="$dir/usage.json" TMPDIR="$dir/tmp" bash -c "$cmd" 2>/dev/null); rc=$?
  check "installed PostToolBatch command exits 0" test "$rc" = 0
  check "installed PostToolBatch command runs the hook" jq -e '.hookSpecificOutput.hookEventName == "PostToolBatch" and (.hookSpecificOutput.additionalContext | contains("usage limit"))' <<<"$out"
done < <(notes_groups PostToolBatch)
# A held compaction through the installed commands: exit 2, then Stop asks for the notes.
installed() { # event, the rest of the hook input as JSON; sets out and rc
  local cmd
  cmd=$(jq -r --arg ev "$1" '.hooks[$ev][] | .hooks[0] | select(.asyncRewake | not) | .command | select(contains("hooks/jarvis-session-notes.py"))' "$s")
  out=$(jq -nc --arg ev "$1" --arg c "$p" --argjson more "$2" '{hook_event_name:$ev,session_id:"s2",cwd:$c} + $more' |
    CLAUDE_CONFIG_DIR="$dir" CLAUDE_PROJECT_DIR="$p" TMPDIR="$dir/tmp" bash -c "$cmd" 2>/dev/null); rc=$?
}
installed PreCompact "$(jq -nc --arg t "$dir/t.jsonl" '{trigger:"auto",transcript_path:$t}')"
check "installed PreCompact command holds with stale notes: exit 2" test "$rc" = 2
installed Stop '{"stop_hook_active":false}'
check "installed Stop command asks for the notes" jq -e '.hookSpecificOutput.additionalContext | contains("compaction is waiting")' <<<"$out"
check "fresh: shell-syntax hook installed" cmp -s "$repo/.agents/claude-guard/shell-syntax.py" "$dir/hooks/jarvis-shell-syntax.py"
check "fresh: shell-syntax hook runs after Edit and Write" q '.hooks.PostToolUse[-1].matcher == "Edit|Write" and .hooks.PostToolUse[-1].hooks[0].timeout == 10'
# Exit 2 from a PostToolUse hook is shown to the agent as a problem, so a
# missing hook file must be a silent no-op here too.
cmd=$(jq -r '.hooks.PostToolUse[-1].hooks[0].command' "$s")
out=$(echo '{}' | CLAUDE_CONFIG_DIR="$root/no-such-dir" bash -c "$cmd" 2>&1); rc=$?
check "missing shell-syntax hook file: command exits 0 silently" test "$rc:$out" = "0:"
printf 'if true; then\n' >"$dir/broken.sh"
event=$(jq -nc --arg f "$dir/broken.sh" '{hook_event_name:"PostToolUse",tool_name:"Write",tool_input:{file_path:$f}}')
out=$(echo "$event" | CLAUDE_CONFIG_DIR="$dir" bash -c "$cmd" 2>&1); rc=$?
check "installed PostToolUse command runs the hook" test "$rc" = 2 -a -n "$out"
check "fresh: review-round hook installed" cmp -s "$repo/.agents/claude-guard/review-round.py" "$dir/hooks/jarvis-review-round.py"
check "fresh: review-round hook runs before Agent and SendMessage, and never blocks by failing" q '[.hooks.PreToolUse[] | select(.matcher == "Agent|SendMessage" and (.hooks[0].command | contains("hooks/jarvis-review-round.py")) and .hooks[0].timeout == 10 and (.hooks[0] | has("onFailure") | not))] | length == 1'
cmd=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Agent|SendMessage") | .hooks[0].command' "$s")
out=$(echo '{}' | CLAUDE_CONFIG_DIR="$root/no-such-dir" bash -c "$cmd" 2>&1); rc=$?
check "missing review-round hook file: command exits 0 silently" test "$rc:$out" = "0:"
event=$(jq -nc '{hook_event_name:"PreToolUse",tool_name:"Agent",tool_input:{prompt:"Class: safety, round 4 of 4"}}')
out=$(echo "$event" | CLAUDE_CONFIG_DIR="$dir" bash -c "$cmd" 2>/dev/null); rc=$?
check "installed review-round command runs the hook" jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out"
check "fresh: doctor hook installed" cmp -s "$repo/.agents/claude-guard/doctor-check.py" "$dir/hooks/jarvis-doctor.py"
check "fresh: doctor hook runs at startup and resume" q '[.hooks.SessionStart[] | select(.matcher == "startup|resume" and (.hooks[0].command | contains("hooks/jarvis-doctor.py")) and .hooks[0].timeout == 10)] | length == 1'
cmd=$(jq -r '.hooks.SessionStart[] | .hooks[0].command | select(contains("hooks/jarvis-doctor.py"))' "$s")
out=$(echo '{}' | CLAUDE_CONFIG_DIR="$root/no-such-dir" bash -c "$cmd" 2>&1); rc=$?
check "missing doctor hook file: exit 0 and one line saying nothing was checked" test "$rc:$(jq -r .systemMessage <<<"$out" | grep -c 'is missing, so the agent setup was not checked'):$(grep -c . <<<"$out")" = "0:1:1"
mkdir -p "$dir/nohome"
out=$(echo '{}' | HOME="$dir/nohome" CLAUDE_CONFIG_DIR="$dir" bash -c "$cmd" 2>/dev/null); rc=$?
check "installed doctor command runs the hook, which reports a missing checkout" jq -e '.hookSpecificOutput.additionalContext | contains("scripts/doctor.sh is missing")' <<<"$out"
module="$dir/skills/jarvis-idle-compact"
check "fresh: idle-compact module installed, without its test" test "$(cd "$module" && find . -type f | sort | tr '\n' ' ')" = "./.claude-plugin/plugin.json ./hooks/hooks.json ./hooks/register.ts "
check "fresh: idle-compact module is this checkout's" cmp -s "$repo/.agents/claude-guard/idle-compact/hooks/register.ts" "$module/hooks/register.ts"
check "fresh: record lists the guard's deny rules as its own" q_file "(.owned[\"permissions.deny\"] | sort) == ($(jq -c '.permissions.deny | sort' "$guard"))" "$r"

installed SessionEnd '{"reason":"clear"}'
check "installed SessionEnd command is silent: exit 0" test "$rc:$out" = "0:"

# An upgrade: settings and record as the guard before the idle save left them.
sandbox
old=$(alt_guard 'del(.hooks.Stop[1], .hooks.SessionEnd)')
run_with "$old"
check "upgrade: the old guard installs one Stop group" q '.hooks.Stop | length == 1'
run --check; rc=$?
check "upgrade: --check exit 1" test "$rc" = 1
run
check "upgrade: the idle save is added after the Stop hook, once" q '[.hooks.Stop[] | .hooks[0].command | contains("--idle")] == [false, true]'
run --check; rc=$?
check "upgrade: then --check exit 0" test "$rc" = 0
check "upgrade: the SessionEnd entry is added" q '.hooks.SessionEnd | length == 1'
# A later revision without the two entries takes them out again.
run_with "$old"
check "removal: the idle save and its SessionEnd entry leave the settings" q '(.hooks.Stop | length == 1) and ((.hooks.SessionEnd // []) == [])'

# 1c. A change to settings.json between the read and the write is caught, also
#     when the file appears or cannot be read any more: a jq shim makes the
#     change when the script is about to write.
real_jq=$(command -v jq)
for change in saved appears directory; do
  sandbox
  mkdir -p "$dir/shim"
  cat >"$dir/shim/jq" <<EOF
#!/bin/sh
if [ "\$#" = 1 ] && [ "\$1" = . ] && [ ! -e "$dir/shim/done" ]; then
  : >"$dir/shim/done"
  if [ $change = directory ]; then mv "$s" "$dir/moved"; mkdir "$s"
  else echo '{"saved": "meanwhile"}' >"$s"; fi
fi
exec "$real_jq" "\$@"
EOF
  chmod +x "$dir/shim/jq"
  [ "$change" = appears ] || echo '{"model": "opus"}' >"$s"
  PATH="$dir/shim:$PATH" run; rc=$?
  check "concurrent, $change: exit 2, and says so" test "$rc" = 2 -a "$(grep -c 'changed while this ran' "$dir/out")" = 1
  check "concurrent, $change: no backup, no stray temp file" test ! -e "$s.guard-backup" -a "$(ls "$dir" | grep -c 'settings.json\.')" = 0
  if [ "$change" = directory ]; then check "concurrent, $change: the directory is empty" test -z "$(ls -A "$s")"
  else check "concurrent, $change: the other writer's file is intact" q '. == {"saved": "meanwhile"}'; fi
done

# 2. Existing settings: everything the person wrote survives.
sandbox
cat >"$s" <<'EOF'
{
  "model": "opus",
  "skipDangerousModePermissionPrompt": true,
  "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "true"}]}],
            "PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "other-tool"}]}],
            "SessionStart": [{"hooks": [{"type": "command", "command": "other-start"}]}],
            "PostToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "other-post"}]}]},
  "permissions": {"defaultMode": "auto", "deny": ["Bash(user-rule *)"], "allow": ["Bash(npm test)"]},
  "autoMode": {"environment": ["Source control: example"]}
}
EOF
run
check "keep: unrelated keys untouched" q '.model == "opus" and .hooks.Stop[0].hooks[0].command == "true" and .permissions.defaultMode == "auto"'
check "keep: another tool's PreToolUse hook stays first" q '.hooks.PreToolUse[0].hooks[0].command == "other-tool" and (.hooks.PreToolUse | length) == 3'
check "keep: another tool's PostToolUse hook stays first" q '.hooks.PostToolUse[0].hooks[0].command == "other-post" and (.hooks.PostToolUse | length) == 2'
check "keep: another tool's SessionStart hook stays first" q '.hooks.SessionStart[0].hooks[0].command == "other-start" and (.hooks.SessionStart | length) == 4'
check "keep: person's deny and allow rules stay" q '(.permissions.deny | index("Bash(user-rule *)")) != null and .permissions.allow == ["Bash(npm test)"]'
check "keep: person's rule stays ahead of the guard's" q '.permissions.deny[0] == "Bash(user-rule *)"'
check "keep: autoMode environment untouched" q '.autoMode.environment == ["Source control: example"]'
check "keep: \$defaults leads hard_deny" q '.autoMode.hard_deny[0] == "$defaults"'
check "keep: unset key removed" q 'has("skipDangerousModePermissionPrompt") | not'
check "keep: backup written" test -f "$s.guard-backup"
check "keep: the backup is named" grep -qF "(previous copy: $s.guard-backup)" "$dir/out"

# 3. A second run changes nothing, and --check agrees and writes nothing.
cp "$s" "$dir/before"
run; rc=$?
check "idempotent: exit 0" test "$rc" = 0
check "idempotent: file unchanged" cmp -s "$s" "$dir/before"
snapshot >"$dir/snap.before"
run --check; rc=$?
snapshot >"$dir/snap.after"
check "idempotent: --check exit 0" test "$rc" = 0
check "idempotent: --check touches no file" cmp -s "$dir/snap.before" "$dir/snap.after"
cp "$guard" "$r"  # an old-format record: --check must not upgrade it
snapshot >"$dir/snap.before"
run --check
snapshot >"$dir/snap.after"
check "idempotent: --check leaves an old record alone" cmp -s "$dir/snap.before" "$dir/snap.after"
run
check "idempotent: a run upgrades the old record" q_file '.version == 2' "$r"

# 3a. Another tool may move its hook entry behind the guard's: no drift, and a run
# leaves the file alone. A guard entry that is missing, changed or doubled still is.
jq '.hooks |= map_values(reverse)' "$dir/before" >"$s"
cp "$s" "$dir/moved"
check "order: the entries did move" q '.hooks.PreToolUse[-1].hooks[0].command == "other-tool"'
run --check; rc=$?
check "order: --check exit 0" test "$rc" = 0
run
check "order: a run leaves the file as it is" cmp -s "$s" "$dir/moved"
for change in 'del(.hooks.PreToolUse[0])' '.hooks.PreToolUse[0].hooks[0].timeout = 1' '.hooks.PreToolUse += [.hooks.PreToolUse[0]]'; do
  jq "$change" "$dir/moved" >"$s"
  run --check; rc=$?
  check "order: still drift: $change" test "$rc" = 1
done
cp "$dir/before" "$s"

# 3b. A hook edited in place is drift, and a run puts it back.
cp "$s" "$dir/before"
echo "# edited" >>"$dir/hooks/claude-guard.py"
run --check; rc=$?
check "hook drift: --check exit 1" test "$rc" = 1
run
check "hook drift: run restores the hook" cmp -s "$repo/.agents/claude-guard/bash-guard.py" "$dir/hooks/claude-guard.py"
check "hook drift: settings untouched" cmp -s "$s" "$dir/before"
echo "# edited" >>"$dir/hooks/jarvis-session-notes.py"
run --check; rc=$?
check "session-notes hook drift: --check exit 1" test "$rc" = 1
run
check "session-notes hook drift: run restores it" cmp -s "$repo/.agents/claude-guard/session-notes.py" "$dir/hooks/jarvis-session-notes.py"
echo "# edited" >>"$dir/hooks/jarvis-shell-syntax.py"
run --check; rc=$?
check "shell-syntax hook drift: --check exit 1" test "$rc" = 1
run
check "shell-syntax hook drift: run restores it" cmp -s "$repo/.agents/claude-guard/shell-syntax.py" "$dir/hooks/jarvis-shell-syntax.py"
echo "# edited" >>"$dir/hooks/jarvis-review-round.py"
run --check; rc=$?
check "review-round hook drift: --check exit 1" test "$rc" = 1
run
check "review-round hook drift: run restores it" cmp -s "$repo/.agents/claude-guard/review-round.py" "$dir/hooks/jarvis-review-round.py"
echo "# edited" >>"$dir/hooks/jarvis-doctor.py"
run --check; rc=$?
check "doctor hook drift: --check exit 1" test "$rc" = 1
run
check "doctor hook drift: run restores it" cmp -s "$repo/.agents/claude-guard/doctor-check.py" "$dir/hooks/jarvis-doctor.py"
echo "// edited" >>"$dir/skills/jarvis-idle-compact/hooks/register.ts"
run --check; rc=$?
check "idle-compact module drift: --check exit 1" test "$rc" = 1
run
check "idle-compact module drift: run restores it" cmp -s "$repo/.agents/claude-guard/idle-compact/hooks/register.ts" "$dir/skills/jarvis-idle-compact/hooks/register.ts"

# 3b2. A skills folder the module cannot go into: the guard is installed without it.
no_module() { # name; $1's sandbox is ready
  run; rc=$?
  check "$1: the guard is installed all the same" test "$rc:$(q '.hooks.PreToolUse | length > 0' && [ -f "$dir/hooks/claude-guard.py" ] && echo y)" = 0:y
  check "$1: ...and the module's absence is said" grep -q 'idle-compact module left out' "$dir/out"
  run --check; rc=$?
  check "$1: then --check exit 0" test "$rc" = 0
}
sandbox; ln -s "$root/nowhere" "$dir/skills"; no_module "skills is a link to nothing"
sandbox; echo x >"$dir/skills"; no_module "skills is a file"
sandbox; mkdir "$dir/skills"; ln -s "$root/nowhere" "$dir/skills/jarvis-idle-compact"; no_module "the module folder is a link to nothing"
sandbox; mkdir -p "$dir/skills/jarvis-idle-compact"; echo x >"$dir/skills/jarvis-idle-compact/hooks"; no_module "the module's hooks is a file"
# States that are no layout to respect: said, and still drift for --check.
unwritable() { # name
  run; rc=$?
  check "$1: the guard is installed all the same" test "$rc:$(q '.hooks.PreToolUse | length > 0' && [ -f "$dir/hooks/claude-guard.py" ] && [ -f "$r" ] && echo y)" = 0:y
  check "$1: ...and it is said" grep -q 'idle-compact module not installed' "$dir/out"
  run; rc=$?
  check "$1: a second run says it too, exit 0" test "$rc:$(grep -c 'module not installed' "$dir/out")" = 0:1
  run --check; rc=$?
  check "$1: --check exit 1" test "$rc" = 1
}
sandbox; mkdir "$dir/skills"; chmod 555 "$dir/skills"; unwritable "a read-only skills folder"; chmod 755 "$dir/skills"
run
check "a read-only skills folder: once writable, a run adds the module though the settings are current" test -f "$dir/skills/jarvis-idle-compact/.claude-plugin/plugin.json"
sandbox; mkdir -p "$dir/skills/jarvis-idle-compact"; chmod 555 "$dir/skills/jarvis-idle-compact"; unwritable "a read-only module folder"; chmod 755 "$dir/skills/jarvis-idle-compact"
sandbox; mkdir -p "$dir/skills/jarvis-idle-compact/hooks/register.ts"; unwritable "a module file that is a folder"
sandbox; script=$(alt_guard .); co=${script%/scripts/*}; mkdir -p "$co/inside" "$dir/skills/jarvis-idle-compact"; ln -s "$co/inside" "$dir/skills/jarvis-idle-compact/hooks"
run_with "$script"; rc=$?
check "the module's hooks linked into the checkout: guard installed, nothing written there" test "$rc:$([ -f "$s" ] && echo y):$(ls -A "$co/inside")" = 0:y:
sandbox; script=$(alt_guard .); co=${script%/scripts/*}; mkdir -p "$co/.agents/skills"; ln -s "$co/.agents/skills" "$dir/skills"
run_with "$script"; rc=$?
check "skills linked into the checkout: the guard is installed all the same" test "$rc:$([ -f "$dir/hooks/claude-guard.py" ] && [ -f "$s" ] && echo y)" = 0:y
check "skills linked into the checkout: nothing is written there" test -z "$(ls -A "$co/.agents/skills")"
sandbox; mkdir "$dir/elsewhere"; ln -s "$dir/elsewhere" "$dir/skills"; run
check "skills linked outside the checkout: the module goes there" test -f "$dir/elsewhere/jarvis-idle-compact/hooks/register.ts"

# 3c. A destination that is a link, even to an identical file, is not a copy.
for pair in claude-guard.py:bash-guard.py jarvis-session-notes.py:session-notes.py jarvis-shell-syntax.py:shell-syntax.py jarvis-review-round.py:review-round.py jarvis-doctor.py:doctor-check.py; do
  hook_file=${pair%%:*}; target="$repo/.agents/claude-guard/${pair#*:}"
  sandbox
  run
  run --check; before_rc=$?
  cp "$target" "$dir/target.before"
  ln -sf "$target" "$dir/hooks/$hook_file"
  run --check; rc=$?
  link_reported() {
    test "$before_rc:$rc" = 0:1 && grep -qF "$dir/hooks/$hook_file is a link, not a copy of $target" "$dir/out"
  }
  check "$hook_file linked to its source: --check exit 1 and says so" link_reported
  run
  link_replaced() {
    test -f "$dir/hooks/$hook_file" -a ! -L "$dir/hooks/$hook_file" && cmp -s "$target" "$dir/hooks/$hook_file" &&
      test ! -L "$target" && cmp -s "$dir/target.before" "$target"
  }
  check "$hook_file linked to its source: apply leaves a regular copy, source unchanged" link_replaced
done

# A link to some other file (an older copy) is replaced; that file is not written to.
sandbox
run
printf '# an older guard\n' >"$dir/old-copy.py"; cp "$dir/old-copy.py" "$dir/old-copy.before"
ln -sf "$dir/old-copy.py" "$dir/hooks/claude-guard.py"
run
old_kept() {
  cmp -s "$dir/old-copy.before" "$dir/old-copy.py" && test ! -L "$dir/hooks/claude-guard.py" &&
    cmp -s "$repo/.agents/claude-guard/bash-guard.py" "$dir/hooks/claude-guard.py"
}
check "claude-guard.py linked to an older copy: replaced, the other file untouched" old_kept

# A directory, or a link to one, where a hook goes: mv would write into it. The
# last hook is the one in the way, so nothing before it may be written either.
for kind in link directory; do
  sandbox
  mkdir -p "$dir/hooks" "$dir/somedir"
  if [ "$kind" = link ]; then ln -s "$dir/somedir" "$dir/hooks/jarvis-shell-syntax.py"
  else mkdir "$dir/hooks/jarvis-shell-syntax.py"; fi
  run; rc=$?
  refused() {
    test "$rc" != 0 && grep -qF "$dir/hooks/jarvis-shell-syntax.py is a directory" "$dir/out" &&
      test -z "$(ls -A "$dir/somedir")" && test "$(ls -A "$dir/hooks")" = jarvis-shell-syntax.py &&
      test ! -e "$s" -a ! -e "$r"
  }
  link_kept() { [ "$kind" != link ] || test "$(readlink "$dir/hooks/jarvis-shell-syntax.py")" = "$dir/somedir"; }
  both() { refused && link_kept; }
  check "hook destination is a directory ($kind): refused, nothing written" both
  quiet() { ! grep -q '^cmp:' "$dir/out"; }
  [ "$kind" != directory ] || check "hook destination is a directory: apply prints no cmp error" quiet
  run --check; rc=$?
  named() {
    test "$rc" = 1 && grep -qF "$dir/hooks/jarvis-shell-syntax.py is a directory, or a link to one" "$dir/out" &&
      ! grep -qF "$dir/hooks/jarvis-shell-syntax.py differs from" "$dir/out"
  }
  check "hook destination is a directory ($kind): --check says so" named
  [ "$kind" != directory ] || check "hook destination is a directory: --check prints no cmp error" quiet
done

# A linked directory above a hook can put the copy inside the checkout, to go when
# the checkout does. Each case runs a stand-in checkout, never this one.
tree_of() { (cd "$1" && find . ! -name out | sort | while IFS= read -r f; do
  if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
  elif [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cksum <"$f")"; else printf '%s\n' "$f"; fi; done); }
fake_checkout() { fake=$(alt_guard .); co=${fake%/scripts/*}; mkdir -p "$co/inside"; }
run_in() { CLAUDE_CONFIG_DIR="$cfg" bash "$fake" "$@" >"$dir/out" 2>&1; }
says_inside() { grep -qF "$cfg/hooks/claude-guard.py resolves inside this checkout" "$dir/out"; }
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

sandbox; fake_checkout; cfg=$dir
ln -s "$co/inside" "$dir/hooks"
refuses_inside "hooks directory linked into the checkout"

sandbox; fake_checkout; cfg=$dir
ln -s "$co" "$dir/hooks"
refuses_inside "hooks directory linked to the checkout itself"

sandbox; fake_checkout; cfg="$dir/home"
ln -s "$co/inside" "$cfg"
refuses_inside "config directory linked into the checkout, no hooks directory yet"

# Already installed: the copies are current, but they are in the checkout.
sandbox; fake_checkout; cfg=$dir
run_in
mv "$dir/hooks" "$co/inside/hooks"; ln -s "$co/inside/hooks" "$dir/hooks"
refuses_inside "current copies inside the checkout"

# The checkout itself reached through a link, as ~/.Jarvis may be.
sandbox; fake_checkout; cfg=$dir
ln -s "$co" "$dir/colink"; fake="$dir/colink/scripts/apply-claude-guard.sh"
ln -s "$co/inside" "$dir/hooks"
refuses_inside "checkout run through a link"

# A link written in another letter case reaches the same directory where the disk
# ignores case; where it does not, the link dangles and there is nothing to test.
sandbox; fake_checkout; cfg=$dir
other_case="$root/$(basename "$co" | tr '[:lower:]' '[:upper:]')/inside"
if [ -d "$other_case" ]; then
  ln -s "$other_case" "$dir/hooks"
  refuses_inside "hooks link spelled in another case"
else
  echo "skip hooks link spelled in another case: this file system tells the cases apart"
fi

for where in elsewhere sibling; do
  sandbox; fake_checkout; cfg=$dir
  if [ "$where" = sibling ]; then target="${co}2/hooks"; else target="$dir/elsewhere"; fi
  mkdir -p "$target"; ln -s "$target" "$dir/hooks"
  run_in; rc=$?
  run_in --check; check_rc=$?
  accepted() { test "$rc:$check_rc" = 0:0 -a -f "$target/claude-guard.py"; }
  check "hooks directory linked outside the checkout ($where): accepted" accepted
done

# 4. A rule the previous guard added, and this one no longer has, is retired.
#    A person's rule that happens to look similar is not.
sandbox
jq '.permissions.deny += ["Bash(retired *)"]' "$guard" >"$r"
jq -n --slurpfile g "$guard" '{permissions: {deny: (["Bash(mine *)"] + $g[0].permissions.deny + ["Bash(retired *)"])}}' >"$s"
run
check "retire: dropped rule removed" q '(.permissions.deny | index("Bash(retired *)")) == null'
check "retire: person's rule kept" q '(.permissions.deny | index("Bash(mine *)")) != null'

# 4a. Upgrading from a guard that denied the recoverable deletions (#129): the
#     moved rules leave deny for ask, so the Bash guard's ask reaches the
#     prompt, while worktree remove --force stays denied.
sandbox
moved='["Bash(git branch -d*)","Bash(git tag -d*)","Bash(git worktree remove*)","Bash(git rm*)","Bash(git remote set-url*)","Bash(rm -r*)"]'
jq --argjson m "$moved" '.permissions.deny += $m | .permissions.ask -= $m' "$guard" >"$r"
cp "$r" "$s"
run
for rule in 'Bash(git branch -d*)' 'Bash(git tag -d*)' 'Bash(git worktree remove*)' 'Bash(git rm*)' 'Bash(git remote set-url*)' 'Bash(rm -r*)'; do
  check "upgrade: $rule left deny" q "(.permissions.deny | index(\"$rule\")) == null"
  check "upgrade: $rule is ask" q "(.permissions.ask | index(\"$rule\")) != null"
done
# update.sh takes an agent's run only with --agent, so every spelling that installs must match the ask rule.
asks() { local p; while IFS= read -r p; do p=${p#Bash(}; case "$1" in ${p%)}) return 0 ;; esac; done < <(jq -r '.permissions.ask[]' "$s"); return 1; }
for c in 'bash ~/.Jarvis/scripts/update.sh --agent' './scripts/update.sh --agent' 'scripts/update.sh --agent' 'sh update.sh --agent' 'bash "$HOME/.Jarvis/scripts/update.sh" --agent'; do
  check "asks: $c" asks "$c"
done
for c in 'cat ~/.Jarvis/scripts/update.sh' 'bash tests/update.sh' 'bash scripts/update.sh'; do
  check "does not ask: $c" eval '! asks "$c"'
done
check "upgrade: worktree remove --f (Git's --force) still denied" q '(.permissions.deny | index("Bash(git worktree remove --f*)")) != null'

# 4b. A rule the person already had is theirs, even when the guard has it
#     too: a later guard that drops it leaves it in place.
sandbox
printf '{"permissions": {"deny": [%s, "Bash(mine *)"]}}\n' "$(jq -n --arg r "$first_deny" '$r')" >"$s"
run
later=$(alt_guard ".permissions.deny |= map(select(. != $(jq -n --arg r "$first_deny" '$r')))")
run_with "$later"
check "ownership: person's copy of a retired guard rule kept" q "(.permissions.deny | index($(jq -n --arg r "$first_deny" '$r'))) != null"
second_deny=$(jq -r '.permissions.deny[1]' "$guard")
later=$(alt_guard ".permissions.deny |= map(select(. != $(jq -n --arg r "$second_deny" '$r')))")
run_with "$later"
check "ownership: the guard's own copy retired" q "(.permissions.deny | index($(jq -n --arg r "$second_deny" '$r'))) == null"

# 4c. A list the guard stops managing altogether takes the guard's entries
#     with it, and leaves the person's.
sandbox
echo '{"autoMode": {"soft_deny": ["$defaults", "Never deploy on Fridays"]}}' >"$s"
run
later=$(alt_guard 'del(.autoMode.soft_deny)')
run_with "$later"
check "dropped list: guard's soft_deny rules retired" q '[.autoMode.soft_deny[] | select(startswith("Human-Review Checkpoint"))] | length == 0'
check "dropped list: person's soft_deny rule kept" q '(.autoMode.soft_deny | index("Never deploy on Fridays")) != null'

# 4d. A run that stops after writing the settings but before the record
#     still leaves the next run knowing which entries are the guard's.
sandbox
run
crash=$(alt_guard '.permissions.deny += ["Bash(added-then-dropped *)"]')
sed -i.orig 's/^write_record "\$new_record"$/exit 3/' "$crash"
grep -q '^exit 3$' "$crash" || fail "crash: could not build the interrupted script"
run_with "$crash"
check "crash: the interrupted run wrote the settings" q '(.permissions.deny | index("Bash(added-then-dropped *)")) != null'
run
check "crash: the next run retires what the interrupted one added" q '(.permissions.deny | index("Bash(added-then-dropped *)")) == null'

# 5. A rule the person and the guard share appears once.
sandbox
printf '{"permissions": {"deny": [%s]}}\n' "$(jq -n --arg r "$first_deny" '$r')" >"$s"
run
check "dedupe: shared rule appears once" q "[.permissions.deny[] | select(. == $(jq -n --arg r "$first_deny" '$r'))] | length == 1"

# 6. The person's own classifier rules stay, and "$defaults" is spliced once,
#    first, wherever the person had put it.
sandbox
echo '{"autoMode": {"hard_deny": ["Never touch prod", "$defaults"]}}' >"$s"
run
check "defaults: person's hard_deny rule kept" q '(.autoMode.hard_deny | index("Never touch prod")) != null'
check "defaults: \$defaults first and once" q '.autoMode.hard_deny[0] == "$defaults" and ([.autoMode.hard_deny[] | select(. == "$defaults")] | length == 1)'

# 7. A settings file that is not JSON is refused and left alone.
sandbox
printf '{ "model": ' >"$s"
cp "$s" "$dir/before"
run; rc=$?
check "invalid: exit 2" test "$rc" = 2
check "invalid: file unchanged" cmp -s "$s" "$dir/before"
check "invalid: no record written" test ! -e "$r"

# 8. --check on settings without the guard reports and changes nothing.
sandbox
echo '{"model": "opus"}' >"$s"
cp "$s" "$dir/before"
run --check; rc=$?
check "check: exit 1 on drift" test "$rc" = 1
check "check: file unchanged" cmp -s "$s" "$dir/before"
check "check: no record written" test ! -e "$r"

# 9. A settings file that is a link keeps being a link; its target is updated.
sandbox
mkdir -p "$dir/dotfiles"
echo '{"model": "opus"}' >"$dir/dotfiles/settings.json"
ln -s dotfiles/settings.json "$s"
run
check "link: still a link" test -L "$s"
check "link: target carries the guard" q_file '.permissions.disableBypassPermissionsMode == "disable" and .model == "opus"' "$dir/dotfiles/settings.json"

# 10. A chain of links is followed to its end; every link stays a link.
sandbox
mkdir -p "$dir/dotfiles" "$dir/stow"
echo '{"model": "opus"}' >"$dir/dotfiles/settings.json"
ln -s ../dotfiles/settings.json "$dir/stow/settings.json"
ln -s stow/settings.json "$s"
run
check "chain: both links still links" test -L "$s" -a -L "$dir/stow/settings.json"
check "chain: final target carries the guard" q_file '.permissions.disableBypassPermissionsMode == "disable"' "$dir/dotfiles/settings.json"

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all passed"
