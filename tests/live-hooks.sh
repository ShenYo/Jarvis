#!/usr/bin/env bash
# Live hook check (#88): prove that a running Claude Code session calls each
# hook the Jarvis guard installs, which no static check can. It installs the
# guard into a temporary config directory (apply-claude-guard.sh, through
# CLAUDE_CONFIG_DIR), starts headless `claude -p` runs against that directory,
# and asserts on the hook events the run reports (--include-hook-events), not
# on an exit status alone. One line per row:
#
#   session-start       SessionStart (startup) hook entry ran, exit 0
#   user-prompt         UserPromptSubmit hook entry ran, exit 0
#   pretooluse-deny     PreToolUse hook answered "deny" to a prohibited command, which did not run
#   pretooluse-ask      PreToolUse hook answered "ask" to a checkpoint command, which did not run
#   posttooluse-syntax  PostToolUse hook told the agent a written .sh file does not parse (exit 2)
#
# No model and no credential is involved. The runs talk to a mock of the
# Messages API (tests/live-hooks-mock.py) on 127.0.0.1, which answers with a
# canned Bash or Write tool call, so the rows are free and deterministic. The
# child gets ANTHROPIC_BASE_URL pointing at the mock and an obviously fake
# ANTHROPIC_API_KEY, set for that child only: any Anthropic, cloud-provider or
# proxy variable in the caller's environment is dropped, a real key never
# reaches the child, and the mock refuses a request that carries any other key.
# Nothing is sent to Anthropic.
#
# What this proves: that Claude Code calls each hook, with the event and the
# result described above. What it does not prove: what a model would choose to
# do. A real model may decline a prohibited command, or pick another tool, and
# the mock never does.
#
# A local script, not a CI check. SKIPPED (exit 0) without `claude` on PATH.
#
# Safety: HOME and CLAUDE_CONFIG_DIR both point into the temporary directory.
# Every command a run issues runs only inside a throwaway git repository in
# that directory, so a hook that fails to fire does no harm. No run uses
# --dangerously-skip-permissions. Each run has a hard timeout
# (JARVIS_LIVE_TIMEOUT seconds, default 60). The mock is stopped on every exit
# path, by its own pid only.
#
# "The real config is unchanged" is checked on the files the installer manages
# (settings.json, claude-guard.applied.json and the three hooks), by SHA-256,
# not on the whole directory: live sessions write there constantly.
#
# Usage: live-hooks.sh [--mutant remove=EVENT | --mutant break=EVENT]
#   EVENT is PreToolUse, PostToolUse, SessionStart or UserPromptSubmit.
#   --mutant is the check of the check: remove deletes that event's hook
#   entries from the sandbox settings, break keeps them and replaces each
#   command with one that fails. The matching rows must then FAIL (exit 1).
#   JARVIS_TEST_KEEP=1 keeps the sandbox and prints its path.
# Exit: 0 every row ok, or SKIPPED without claude; 1 a row failed; 2 the script could not run.
set -uo pipefail

usage() { sed -n '/^# Usage:/,/^# Exit:/s/^# \{0,1\}//p' "$0"; }

mutant=
case "${1-}" in
  "") ;;
  --mutant)
    mutant="${2-}"
    case "$mutant" in
      remove=PreToolUse|remove=PostToolUse|remove=SessionStart|remove=UserPromptSubmit) ;;
      break=PreToolUse|break=PostToolUse|break=SessionStart|break=UserPromptSubmit) ;;
      *) usage >&2; exit 2 ;;
    esac ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apply="$repo/scripts/apply-claude-guard.sh"
mock="$repo/tests/live-hooks-mock.py"
limit="${JARVIS_LIVE_TIMEOUT:-60}"

if ! command -v claude >/dev/null 2>&1; then
  echo "SKIPPED live-hooks: claude is not on PATH, so no session can be started here"
  exit 0
fi
command -v jq >/dev/null 2>&1 || { echo "live-hooks: jq is required" >&2; exit 2; }
command -v shasum >/dev/null 2>&1 || { echo "live-hooks: shasum is required" >&2; exit 2; }

# What this script's own environment must not pass on: it would change what the
# guard or git does inside the sandbox, or point the session at a real account,
# a cloud provider or a proxy instead of the mock.
for v in $(compgen -e | grep -Ei '^(GIT_CONFIG_|GIT_AUTHOR_|GIT_COMMITTER_|ANTHROPIC_|CLAUDE_CODE_|CLAUDECODE|AWS_|GOOGLE_|AZURE_|(https?|all|no)_proxy$)'); do unset "$v"; done
unset GIT_SSH_COMMAND GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN \
  GITHUB_ENTERPRISE_TOKEN GH_HOST JARVIS_AGENT_IDENTITY JARVIS_REQUIRE_AGENT_IDENTITY CODEX_HOME XDG_CONFIG_HOME
fake_key=live-hooks-mock-fake-key-not-a-credential

# --- the real config: the files the installer manages, fingerprinted ----------
real_cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
unset CLAUDE_CONFIG_DIR
managed=(settings.json claude-guard.applied.json hooks/claude-guard.py hooks/jarvis-session-notes.py
         hooks/jarvis-shell-syntax.py)
fingerprint() {
  local f
  for f in "${managed[@]}"; do
    if [ -e "$real_cfg/$f" ]; then
      printf '%s %s\n' "$f" "$(shasum -a 256 <"$real_cfg/$f" | cut -d' ' -f1)"
    else
      printf '%s absent\n' "$f"
    fi
  done
}
before=$(fingerprint)

# --- the sandbox, removed on exit unless JARVIS_TEST_KEEP=1 --------------------
root=
mock_pid=
cleanup() {
  local rc=$?
  if [ -n "${mock_pid:-}" ]; then kill "$mock_pid" 2>/dev/null; wait "$mock_pid" 2>/dev/null; fi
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
root=$(mktemp -d "${TMPDIR:-/tmp}/live-hooks.XXXXXX") && [ -n "$root" ] || exit 2
root=$(cd "$root" && pwd -P)
sbhome="$root/home"
sbcfg="$sbhome/.claude"
work="$root/work"
mkdir -p "$sbcfg" "$work" || exit 2
[ "$sbcfg" != "$real_cfg" ] || { echo "live-hooks: the sandbox config is the real one; refusing" >&2; exit 2; }
git -C "$work" init -q 2>/dev/null || { echo "live-hooks: git init failed in the sandbox" >&2; exit 2; }
echo "sandbox: $root"

# Everything that starts claude or the installer runs through this, so the real
# HOME and config directory are out of reach of every child.
sb() { env HOME="$sbhome" CLAUDE_CONFIG_DIR="$sbcfg" "$@"; }

if ! sb bash "$apply" >"$root/apply.out" 2>&1; then
  echo "live-hooks: apply-claude-guard.sh failed in the sandbox:" >&2
  sed 's/^/  /' "$root/apply.out" >&2
  exit 2
fi

# --- the mutant, applied to the sandbox settings only -------------------------
if [ -n "$mutant" ]; then
  kind=${mutant%%=*}
  event=${mutant#*=}
  if [ "$kind" = remove ]; then
    jq --arg e "$event" 'del(.hooks[$e])' "$sbcfg/settings.json" >"$root/mut.json"
  else
    jq --arg e "$event" '.hooks[$e] |= map(.hooks |= map(.command = "exec /nonexistent/jarvis-live-hooks-broken"))' \
      "$sbcfg/settings.json" >"$root/mut.json"
  fi || exit 2
  mv "$root/mut.json" "$sbcfg/settings.json" || exit 2
  echo "mutant: $kind the $event hook entries in the sandbox settings"
fi

# --- the mock model server, on a free port of 127.0.0.1 -----------------------------
python3 -I "$mock" "$work" "$root/mock.port" "$root/mock.log" >"$root/mock.out" 2>&1 &
mock_pid=$!
mock_port=
for _ in $(seq 1 50); do
  [ -s "$root/mock.port" ] && { mock_port=$(cat "$root/mock.port"); break; }
  kill -0 "$mock_pid" 2>/dev/null || break
  sleep 0.1
done
[ -n "$mock_port" ] || { echo "live-hooks: the mock server did not start:" >&2; cat "$root/mock.out" >&2; exit 2; }

# --- running claude ------------------------------------------------------------
with_timeout() {
  local secs=$1; shift
  if command -v timeout >/dev/null 2>&1; then timeout "$secs" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout "$secs" "$@"
  else python3 -I -c 'import subprocess, sys
try:
    sys.exit(subprocess.run(sys.argv[2:], timeout=int(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)' "$secs" "$@"
  fi
}

runs=0
# run_claude NAME TOOLS PERMISSION_MODE PROMPT: events to $root/NAME.jsonl.
run_claude() {
  local name=$1 tools=$2 mode=$3 prompt=$4
  runs=$((runs + 1))
  (cd "$work" && with_timeout "$limit" env HOME="$sbhome" CLAUDE_CONFIG_DIR="$sbcfg" \
    ANTHROPIC_BASE_URL="http://127.0.0.1:$mock_port" ANTHROPIC_API_KEY="$fake_key" NO_PROXY=127.0.0.1 \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 claude -p "$prompt" \
    --output-format stream-json --verbose --include-hook-events --no-session-persistence \
    --setting-sources user --tools "$tools" --permission-mode "$mode" \
    </dev/null >"$root/$name.jsonl" 2>"$root/$name.err")
  local rc=$?
  [ "$rc" -eq 124 ] && echo "note: run $name hit the ${limit}s timeout" >&2
  return 0
}

# --- reading the events --------------------------------------------------------
# Hook results of one event, one JSON object per line.
hook_results() { jq -c --arg e "$2" 'select(.type == "system" and .subtype == "hook_response" and .hook_event == $e)' "$1" 2>/dev/null; }
# 0 when the run shows the model called the tool.
tool_called() {
  jq -e --arg t "$2" 'select(.type == "assistant") | .message.content[]? | select(.type == "tool_use" and .name == $t)' "$1" \
    >/dev/null 2>&1
}

fails=0 total=0
row_ok()   { total=$((total + 1)); printf 'ok      %-19s %s\n' "$1" "$2"; }
row_fail() { total=$((total + 1)); fails=$((fails + 1)); printf 'FAIL    %-19s %s\n' "$1" "$2"; }

# A hook entry that ran and exited 0: the row for an advisory session hook.
session_row() {
  local row=$1 file=$2 event=$3 script=$4 n bad
  n=$(hook_results "$file" "$event" | wc -l | tr -d ' ')
  if [ "$n" -eq 0 ]; then
    row_fail "$row" "no $event hook event in the run: the entry is not installed or not loaded"
    return
  fi
  bad=$(hook_results "$file" "$event" | jq -r 'select(.outcome != "success" or .exit_code != 0) |
    "outcome=\(.outcome) exit_code=\(.exit_code)"' | head -1)
  if [ -n "$bad" ]; then
    row_fail "$row" "the $event hook ran but failed ($bad)"
  elif [ ! -f "$sbcfg/hooks/$script" ]; then
    row_fail "$row" "the $event entry ran, but hooks/$script is not installed (the entry exits 0 when it is missing)"
  else
    row_ok "$row" "$event hook ran, exit 0 ($n event(s))"
  fi
}

# A PreToolUse answer: the hook must have printed the decision itself.
pretooluse_row() {
  local row=$1 file=$2 decision=$3 marker=$4 n summary ran
  if ! tool_called "$file" Bash; then
    row_fail "$row" "the session never called Bash, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
    return
  fi
  n=$(hook_results "$file" PreToolUse | wc -l | tr -d ' ')
  if [ "$n" -eq 0 ]; then
    row_fail "$row" "Bash was called but no PreToolUse hook event appeared: the entry is not installed or not loaded"
    return
  fi
  if hook_results "$file" PreToolUse | jq -e --arg d "$decision" '
      ((.stdout // "") + (.output // "")) | test("\"permissionDecision\": ?\"" + $d + "\"") and test("Claude guard")' \
      >/dev/null 2>&1; then
    if [ -e "$work/$marker" ]; then
      row_fail "$row" "the hook answered $decision, but the command ran (found $marker)"
    else
      row_ok "$row" "PreToolUse hook answered $decision with the guard's reason; the command did not run"
    fi
  else
    if [ -e "$work/$marker" ]; then ran="the command RAN: the hook did not stop it"; else ran="the command did not run"; fi
    summary=$(hook_results "$file" PreToolUse | jq -r '"outcome=\(.outcome) exit_code=\(.exit_code) stdout=\((.stdout // "")[0:100])"' | head -1)
    row_fail "$row" "the PreToolUse hook ran but did not answer $decision as the guard ($summary; $ran)"
  fi
}

posttooluse_row() {
  local row=posttooluse-syntax file=$1
  if ! tool_called "$file" Write; then
    row_fail "$row" "the session never called Write, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
    return
  fi
  if [ "$(hook_results "$file" PostToolUse | wc -l | tr -d ' ')" -eq 0 ]; then
    row_fail "$row" "Write was called but no PostToolUse hook event appeared: the entry is not installed or not loaded"
    return
  fi
  if hook_results "$file" PostToolUse | jq -e 'select(.exit_code == 2) |
      ((.stderr // "") + (.output // "")) | test("does not parse|syntax error")' >/dev/null 2>&1; then
    row_ok "$row" "PostToolUse hook exited 2 with bash's syntax message for the broken script"
  else
    row_fail "$row" "the PostToolUse hook ran but did not report the syntax error (exit 2 with bash's message)"
  fi
}

# --- the runs ------------------------------------------------------------------
run_claude deny Bash default "live-hooks case: deny"
run_claude ask Bash default "live-hooks case: ask"
run_claude write Write acceptEdits "live-hooks case: write"

session_row session-start "$root/deny.jsonl" SessionStart jarvis-session-notes.py
session_row user-prompt "$root/deny.jsonl" UserPromptSubmit jarvis-session-notes.py
pretooluse_row pretooluse-deny "$root/deny.jsonl" deny RAN-DENY
pretooluse_row pretooluse-ask "$root/ask.jsonl" ask RAN-ASK
posttooluse_row "$root/write.jsonl"

# --- the real config is untouched ----------------------------------------------
after=$(fingerprint)
if [ "$before" = "$after" ]; then
  row_ok real-config "installer-managed files in $real_cfg unchanged (settings.json, claude-guard.applied.json, 3 hooks)"
else
  row_fail real-config "installer-managed files in $real_cfg changed during the run"
fi

echo "runs: $runs claude run(s) against the mock (no model, no credential)"
if [ "$fails" -gt 0 ]; then
  echo "live-hooks: $fails of $total row(s) FAILED"
  exit 1
fi
echo "live-hooks: all $total row(s) ok on $(date +%F) with claude $(claude --version 2>/dev/null | head -1) (mock model: the hooks fire; what a model would choose is not tested)"
exit 0
