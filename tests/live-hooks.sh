#!/usr/bin/env bash
# Live hook check (#88): prove that a running Claude Code session calls each
# hook the Jarvis guard installs, which no static check can. It installs the
# guard into a temporary config directory (apply-claude-guard.sh, through
# CLAUDE_CONFIG_DIR), starts headless `claude -p` runs against that directory,
# and asserts on the hook events the run reports (--include-hook-events), not
# on an exit status alone. One line per row:
#
#   session-start       SessionStart (startup) hook ran and the agent received its list of the sandbox's handoff
#   session-doctor      SessionStart (startup) ran the doctor hook and the agent received the line it took from
#                       a stand-in ~/.Jarvis/scripts/doctor.sh in the sandbox
#   user-prompt         UserPromptSubmit hook entry ran, exit 0 (the call only: the hook has no output
#                       below its context-size threshold, so there is no message to assert on)
#   pretooluse-deny     PreToolUse hook answered "deny" to a prohibited command; the session acted on it
#   pretooluse-ask      PreToolUse hook answered "ask" to a checkpoint command; the session acted on it
#   pretooluse-failclosed  a PreToolUse command that fails makes Claude Code refuse the call (onFailure: block)
#   posttooluse-syntax  PostToolUse hook told the agent a written .sh file does not parse (exit 2)
#   round-over-agent    PreToolUse refused an Agent brief for a review round over the limit
#   round-last-agent    PreToolUse let the last round's brief through and the agent received the round check
#   round-over-message  PreToolUse refused a SendMessage for a review round over the limit
#   posttoolbatch-usage PostToolBatch hook warned the agent, mid-turn, that the usage limit is close
#   precompact-hold     PreCompact held an automatic compaction with no session notes saved, and at the end
#                       of the turn the Stop hook told the owner and the agent received its request for them
#   idle-module-tests   the idle-compact module's own tests pass (claude plugin test, a mocked clock)
#   idle-module-loaded  a session loaded the installed module from the skills folder by itself. That it
#                       compacts takes 56 idle minutes in an interactive session: not checked here
#   real-config         the real config is untouched and the sandbox kept its own
#
# No model and no credential is involved. The runs talk to a mock of the
# Messages API (tests/live-hooks-mock.py) on 127.0.0.1, which answers with a
# canned Bash, Write, Agent or SendMessage tool call, so the rows are free and deterministic. The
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
# The sandbox settings (never guard.json) allow Bash, so that only the hook can
# stop a command: the commands of the PreToolUse rows really run when the hook
# is missing, and they can reach only the throwaway git repository in that
# directory. No run uses --dangerously-skip-permissions. Each run is sent TERM
# after JARVIS_LIVE_TIMEOUT seconds (default 60) and KILL 5 seconds later. The
# mock is stopped by the exit trap, by its own pid only, and exits by itself
# when this script is gone (SIGKILL included; a SIGKILLed run leaves its
# sandbox directory behind).
#
# "The real config is unchanged" is checked on the files the installer manages
# (settings.json, claude-guard.applied.json and the five hooks), by SHA-256,
# not on the whole directory: live sessions write there constantly. That is a
# departure from #88, which asked for a byte-identical directory. Isolation
# itself is checked from the other side: each session's id must have its state
# under the sandbox's session-env/. Without a SessionStart hook there is none, so
# remove=SessionStart fails this row too.
#
# Usage: live-hooks.sh [--mutant remove=EVENT | --mutant break=EVENT]
#   EVENT is PreToolUse, PostToolUse, PostToolBatch, SessionStart, UserPromptSubmit,
#   PreCompact or Stop.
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
      remove=PreToolUse|remove=PostToolUse|remove=PostToolBatch|remove=SessionStart|remove=UserPromptSubmit|remove=PreCompact|remove=Stop) ;;
      break=PreToolUse|break=PostToolUse|break=PostToolBatch|break=SessionStart|break=UserPromptSubmit|break=PreCompact|break=Stop) ;;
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
         hooks/jarvis-shell-syntax.py hooks/jarvis-review-round.py hooks/jarvis-doctor.py
         skills/jarvis-idle-compact/hooks/register.ts)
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
root=$(cd "$root" && pwd -P) || exit 2
sbhome="$root/home"
sbcfg="$sbhome/.claude"
work="$root/work"
mkdir -p "$sbcfg" "$work" "$root/tmp" || exit 2
[ "$sbcfg" != "$real_cfg" ] || { echo "live-hooks: the sandbox config is the real one; refusing" >&2; exit 2; }
git -C "$work" init -q 2>/dev/null || { echo "live-hooks: git init failed in the sandbox" >&2; exit 2; }
# A handoff the SessionStart hook must list (it lists them only where Git ignores docs/temp/).
handoff_name=live-hooks-check.md
mkdir -p "$work/docs/temp/handoff" && printf 'docs/temp/\n' >"$work/.gitignore" &&
  printf '# live-hooks check\n\nStatus: active\n' >"$work/docs/temp/handoff/$handoff_name" || exit 2
# The doctor hook runs ~/.Jarvis/scripts/doctor.sh --quick. This stand-in always reports one problem, so
# that the row can tell the hook's line reached the agent; the real checks are tests/doctor.sh's.
doctor_word=live-hooks-doctor-marker
mkdir -p "$sbhome/.Jarvis/scripts" &&
  printf '#!/usr/bin/env bash\necho "doctor: %s"\nexit 1\n' "$doctor_word" >"$sbhome/.Jarvis/scripts/doctor.sh" || exit 2
# The usage file every run is pointed at, so the real one never matters. It does not exist until
# the batch case's own Bash call copies it into place: the usage hint speaks once per session, so
# with the file there from the start the prompt hook would speak and PostToolBatch would not.
now=$(date +%s)
printf '{"five_hour":{"utilization":91,"resets_at":%s}}\n' "$((now + 7200))" >"$work/usage-ready.json" || exit 2
echo "sandbox: $root"

# The installer and every `claude` call run with these two variables, so the real
# HOME and config directory are out of reach of every child.
sb() { env HOME="$sbhome" CLAUDE_CONFIG_DIR="$sbcfg" "$@"; }

if ! sb bash "$apply" >"$root/apply.out" 2>&1; then
  echo "live-hooks: apply-claude-guard.sh failed in the sandbox:" >&2
  sed 's/^/  /' "$root/apply.out" >&2
  exit 2
fi
# Allow Bash in the sandbox settings only, so that nothing but a hook can stop a Bash
# command: a headless session refuses it otherwise, and a row could not tell who refused.
jq '.permissions.allow = ((.permissions.allow // []) + ["Bash"])' "$sbcfg/settings.json" >"$root/allow.json" &&
  mv "$root/allow.json" "$sbcfg/settings.json" || exit 2

# Keeps each entry of $e and replaces its command with one that fails (onFailure stays as installed).
break_filter='if .hooks[$e] then .hooks[$e] |= map(.hooks |= map(.command = "exec /nonexistent/jarvis-live-hooks-broken")) else . end'

# --- the mutant, applied to the sandbox settings only -------------------------
if [ -n "$mutant" ]; then
  kind=${mutant%%=*}
  event=${mutant#*=}
  if [ "$kind" = remove ]; then
    jq --arg e "$event" 'del(.hooks[$e])' "$sbcfg/settings.json" >"$root/mut.json"
  else
    jq --arg e "$event" "$break_filter" "$sbcfg/settings.json" >"$root/mut.json"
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
  if command -v timeout >/dev/null 2>&1; then timeout -k 5 "$secs" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then gtimeout -k 5 "$secs" "$@"
  else python3 -I -c 'import subprocess, sys
p = subprocess.Popen(sys.argv[2:])
try:
    sys.exit(p.wait(timeout=int(sys.argv[1])))
except subprocess.TimeoutExpired:
    p.terminate()
    try:
        p.wait(timeout=5)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()
    sys.exit(124)' "$secs" "$@"
  fi
}

runs=0
timed_out=
# run_claude NAME TOOLS PERMISSION_MODE PROMPT: events to $root/NAME.jsonl. No session is
# kept unless the caller sets persist=1.
run_claude() {
  local name=$1 tools=$2 mode=$3 prompt=$4
  runs=$((runs + 1))
  local drop=--no-session-persistence
  [ "${persist:-0}" = 1 ] && drop=
  (cd "$work" && with_timeout "$limit" env HOME="$sbhome" CLAUDE_CONFIG_DIR="$sbcfg" \
    ANTHROPIC_BASE_URL="http://127.0.0.1:$mock_port" ANTHROPIC_API_KEY="$fake_key" NO_PROXY=127.0.0.1 \
    CLAUDE_USAGE_CACHE_FILE="$work/usage.json" TMPDIR="$root/tmp" \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 \
    CLAUDE_CODE_AUTO_COMPACT_WINDOW=100000 claude -p "$prompt" \
    --output-format stream-json --verbose --include-hook-events ${drop:+"$drop"} ${extra:-} \
    --setting-sources user --tools "$tools" --permission-mode "$mode" \
    </dev/null >"$root/$name.jsonl" 2>"$root/$name.err")
  local rc=$?
  { [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ]; } && timed_out="$timed_out $name"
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
row_ok()   { total=$((total + 1)); printf 'ok      %-21s %s\n' "$1" "$2"; }
row_fail() { total=$((total + 1)); fails=$((fails + 1)); printf 'FAIL    %-21s %s\n' "$1" "$2"; }

# Text of every tool_result in the run, and whether Claude Code says a hook refused the call.
tool_result_text() {
  jq -r 'select(.type == "user") | .message.content[]? | select(.type == "tool_result") | .content | tostring' "$1" 2>/dev/null
}
refused_by_hook() {
  jq -e 'select(.type == "user") | .tool_result_meta[]? | select(.refused_by == "hook")' "$1" >/dev/null 2>&1
}
# 0 when what the session sent the model in this case holds the text: the agent received it.
model_got() { grep -qF -- "$2" "$root/mock.log.$1" 2>/dev/null; }
short() { printf '%s' "$1" | tr '\n' ' ' | cut -c1-110; }

# A hook entry that ran and exited 0. $5 (optional) is a word the output of one of the event's hooks must
# contain, and $6 says what that word is.
session_row() {
  local row=$1 file=$2 event=$3 script=$4 word=${5-} what=${6-} n bad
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
  elif [ -z "$word" ]; then
    row_ok "$row" "$event hook ran, exit 0 ($n event(s)); this row proves the call only, the hook has no output to check here"
  elif hook_results "$file" "$event" | jq -es --arg w "$word" 'any(.[];
      (.stdout // "") | (fromjson? // {}) | .hookSpecificOutput.additionalContext // "" | contains($w))' >/dev/null 2>&1; then
    if model_got deny "$word"; then
      row_ok "$row" "$event hook ran, exit 0, and the agent received its output, which holds $what $word"
    else
      row_fail "$row" "the $event hook gave $what $word, but the session did not pass it to the agent"
    fi
  else
    row_fail "$row" "the $event hook ran and exited 0 but no $event output holds $what $word (an empty or failing hook script looks like this)"
  fi
}

# A PreToolUse answer: the hook printed it, exited 0, and the session acted on it.
pretooluse_row() {
  local row=$1 file=$2 decision=$3 marker=$4 n summary ran text fc
  if ! tool_called "$file" Bash; then
    row_fail "$row" "the session never called Bash, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
    return
  fi
  n=$(hook_results "$file" PreToolUse | wc -l | tr -d ' ')
  if [ "$n" -eq 0 ]; then
    row_fail "$row" "Bash was called but no PreToolUse hook event appeared: the entry is not installed or not loaded"
    return
  fi
  if [ -e "$work/$marker" ]; then ran="the command RAN"; else ran="the command did not run"; fi
  if ! hook_results "$file" PreToolUse | jq -e --arg d "$decision" '
      select(.outcome == "success" and .exit_code == 0) |
      ((.stdout // "") + (.output // "")) | test("\"permissionDecision\": ?\"" + $d + "\"") and test("Claude guard")' \
      >/dev/null 2>&1; then
    summary=$(hook_results "$file" PreToolUse | jq -r '"outcome=\(.outcome) exit_code=\(.exit_code) stdout=\((.stdout // "")[0:100])"' | head -1)
    text=$(tool_result_text "$file")
    if printf '%s' "$text" | grep -q 'onFailure is "block"'; then fc="Claude Code refused the call because of onFailure: block"; else fc="no onFailure refusal seen"; fi
    row_fail "$row" "the PreToolUse hook did not answer $decision as the guard, with outcome success and exit 0 ($summary; $ran; $fc; result: $(short "$text"))"
    return
  fi
  text=$(tool_result_text "$file")
  if [ -e "$work/$marker" ]; then
    row_fail "$row" "the hook answered $decision, but the session did not act on it: the command ran (found $marker)"
  elif ! printf '%s' "$text" | grep -q 'Claude guard'; then
    row_fail "$row" "the hook answered $decision, but the refusal is not the guard's (result: $(short "$text"))"
  elif [ "$decision" = deny ] && ! refused_by_hook "$file"; then
    row_fail "$row" "the hook answered deny, but Claude Code does not attribute the refusal to the hook"
  else
    row_ok "$row" "PreToolUse hook answered $decision (success, exit 0); the refusal carries the guard's reason$([ "$decision" = deny ] && echo ' and is attributed to the hook'); the command did not run"
  fi
}

# A PreToolUse command that fails must refuse the call (onFailure: block), not let it through.
failclosed_row() {
  local row=pretooluse-failclosed file=$1 marker=RAN-FAILCLOSED text
  if ! tool_called "$file" Bash; then
    row_fail "$row" "the session never called Bash, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
    return
  fi
  if ! hook_results "$file" PreToolUse | jq -e 'select(.outcome != "success" or .exit_code != 0)' >/dev/null 2>&1; then
    row_fail "$row" "no failing PreToolUse hook result appeared: the entry is missing, or the break did not apply"
    return
  fi
  text=$(tool_result_text "$file")
  if [ -e "$work/$marker" ]; then
    row_fail "$row" "a PreToolUse command failed and the Bash command ran anyway: the entry fails open (onFailure: block missing or ignored)"
  elif printf '%s' "$text" | grep -q 'onFailure is "block"'; then
    row_ok "$row" "a failing PreToolUse command made Claude Code refuse the call (blocking because onFailure is \"block\"); the command did not run"
  else
    row_fail "$row" "the command did not run, but not because of onFailure: block (result: $(short "$text"))"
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
      (.stderr // "") | test("does not parse|syntax error")' >/dev/null 2>&1; then
    if model_got write "broken.sh: line"; then
      row_ok "$row" "PostToolUse hook exited 2 and the agent received bash's syntax message for the broken script"
    else
      row_fail "$row" "the PostToolUse hook printed bash's message, but the session did not pass it to the agent"
    fi
  else
    row_fail "$row" "the PostToolUse hook ran but did not report the syntax error (exit 2 with bash's message on stderr, the only stream the agent is given)"
  fi
}

# The usage hint, given in the middle of a turn: after the tool batch, not at the prompt.
batch_row() {
  local row=posttoolbatch-usage file=$1 word="usage limit is 91% used"
  if ! tool_called "$file" Bash || [ ! -e "$work/usage.json" ]; then
    row_fail "$row" "the session's Bash call did not put the usage file in place, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
  elif [ "$(hook_results "$file" PostToolBatch | wc -l | tr -d ' ')" -eq 0 ]; then
    row_fail "$row" "Bash ran but no PostToolBatch hook event appeared: the entry is not installed or not loaded"
  elif ! hook_results "$file" PostToolBatch | jq -e --arg w "$word" 'select(.exit_code == 0) |
      (.stdout // "") | (fromjson? // {}) | .hookSpecificOutput.additionalContext // "" | contains($w)' >/dev/null 2>&1; then
    row_fail "$row" "the PostToolBatch hook ran but did not give the usage warning with exit 0"
  elif model_got batch "$word"; then
    row_ok "$row" "PostToolBatch hook ran, exit 0, and the agent received its usage warning within the turn"
  else
    row_fail "$row" "the PostToolBatch hook gave the usage warning, but the session did not pass it to the agent"
  fi
}

# A held compaction. PreCompact's own result is not among the run's events, so the row
# reads what only a held one can cause: the Stop hook's request for the notes.
hold_row() {
  local row=precompact-hold file=$1 word="compaction is waiting"
  if ! tool_called "$file" Bash; then
    row_fail "$row" "the session never called Bash, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
  elif [ "$(hook_results "$file" Stop | wc -l | tr -d ' ')" -eq 0 ]; then
    row_fail "$row" "no Stop hook event in the run: the entry is not installed or not loaded"
  elif ! hook_results "$file" Stop | jq -e --arg w "$word" 'select(.exit_code == 0) | (.stdout // "") | (fromjson? // {}) |
      select((.systemMessage // "" | contains("Auto-compact is held")) and
             (.hookSpecificOutput.additionalContext // "" | contains($w)))' >/dev/null 2>&1; then
    row_fail "$row" "no compaction was held: the Stop hook did not ask for the notes (a missing PreCompact entry looks like this)"
  elif model_got hold "$word"; then
    row_ok "$row" "PreCompact held the compaction, and the agent received the Stop hook's request for the notes"
  else
    row_fail "$row" "the Stop hook asked for the notes, but the session did not pass it to the agent"
  fi
}

# The review-round hook's answer to an Agent or SendMessage call: "deny", or for the last
# round a context the agent receives while the call goes through.
round_row() {
  local row=$1 name=$2 tool=$3 want=$4 file="$root/$2.jsonl" text
  local word="Round check: round 4 is over the limit of 3"
  [ "$want" = deny ] || word="Round check: round 3 is the last a safety PR gets"
  if ! tool_called "$file" "$tool"; then
    row_fail "$row" "the session never called $tool, so nothing was checked (rerun with JARVIS_TEST_KEEP=1 to read the run)"
    return
  fi
  if [ "$(hook_results "$file" PreToolUse | wc -l | tr -d ' ')" -eq 0 ]; then
    row_fail "$row" "$tool was called but no PreToolUse hook event appeared: the entry is not installed or not loaded"
    return
  fi
  if ! hook_results "$file" PreToolUse | jq -e --arg w "$word" 'select(.outcome == "success" and .exit_code == 0) |
      (.stdout // "") | contains($w)' >/dev/null 2>&1; then
    row_fail "$row" "the PreToolUse hook did not answer with the round check, outcome success and exit 0"
    return
  fi
  text=$(tool_result_text "$file")
  if [ "$want" = deny ]; then
    if refused_by_hook "$file" && printf '%s' "$text" | grep -qF -- "$word"; then
      row_ok "$row" "PreToolUse refused the $tool call with the round check; Claude Code attributes it to the hook"
    else
      row_fail "$row" "the hook answered deny, but the session did not refuse the call for it (result: $(short "$text"))"
    fi
  elif refused_by_hook "$file"; then
    row_fail "$row" "the last round was refused; it should go through (result: $(short "$text"))"
  elif model_got "$name" "$word"; then
    row_ok "$row" "PreToolUse let the $tool call through and the agent received the round check"
  else
    row_fail "$row" "the hook gave the round check, but the session did not pass it to the agent"
  fi
}

# --- the runs ------------------------------------------------------------------
run_claude deny Bash default "live-hooks case: deny"
run_claude ask Bash default "live-hooks case: ask"
extra="--debug-file $root/module.log" run_claude module Bash default "live-hooks case: ask"
run_claude write Write acceptEdits "live-hooks case: write"
run_claude batch Bash default "live-hooks case: batch"
persist=1 run_claude hold Bash default "live-hooks case: hold"
for name in roundover roundlast roundsend; do
  run_claude "$name" "Agent,SendMessage" default "live-hooks case: $name"
done
# The same Bash call with every PreToolUse command broken, the entry otherwise as installed.
cp "$sbcfg/settings.json" "$root/settings.keep" || exit 2
jq --arg e PreToolUse "$break_filter" "$root/settings.keep" >"$sbcfg/settings.json" || exit 2
run_claude failclosed Bash default "live-hooks case: failclosed"
cp "$root/settings.keep" "$sbcfg/settings.json" || exit 2

session_row session-start "$root/deny.jsonl" SessionStart jarvis-session-notes.py "$handoff_name" "the sandbox handoff"
session_row session-doctor "$root/deny.jsonl" SessionStart jarvis-doctor.py "$doctor_word" "the doctor line"
session_row user-prompt "$root/deny.jsonl" UserPromptSubmit jarvis-session-notes.py
pretooluse_row pretooluse-deny "$root/deny.jsonl" deny RAN-DENY
pretooluse_row pretooluse-ask "$root/ask.jsonl" ask RAN-ASK
failclosed_row "$root/failclosed.jsonl"
posttooluse_row "$root/write.jsonl"
batch_row "$root/batch.jsonl"
round_row round-over-agent roundover Agent deny
round_row round-last-agent roundlast Agent context
round_row round-over-message roundsend SendMessage deny
hold_row "$root/hold.jsonl"
if sb claude plugin test "$repo/.agents/claude-guard/idle-compact" >"$root/module-tests.out" 2>&1; then
  row_ok idle-module-tests "$(grep -E '^ *[0-9]+ pass' "$root/module-tests.out" | tr -s ' ')"
else
  row_fail idle-module-tests "$(grep -m1 '(fail)' "$root/module-tests.out" || tail -1 "$root/module-tests.out")"
fi
if grep -q 'hooks module.*jarvis-idle-compact.*loaded' "$root/module.log" 2>/dev/null; then
  row_ok idle-module-loaded "the session loaded skills/jarvis-idle-compact by itself"
else
  row_fail idle-module-loaded "no line in the debug log says the module loaded"
fi

# --- the real config is untouched, and the sandbox kept its own -----------------
after=$(fingerprint)
outside=
for name in deny ask write batch hold failclosed roundover roundlast roundsend; do
  id=$(jq -r 'select(.type == "system" and .subtype == "init") | .session_id' "$root/$name.jsonl" 2>/dev/null | head -1)
  [ -n "$id" ] && [ -e "$sbcfg/session-env/$id" ] || outside="$outside $name"
done
if [ "$before" != "$after" ]; then
  row_fail real-config "installer-managed files in $real_cfg changed during the run"
elif [ -n "$outside" ]; then
  row_fail real-config "no trace of these sessions in the sandbox config, so they may have used the real one:$outside"
else
  row_ok real-config "installer-managed files in $real_cfg unchanged, and every session kept its state in the sandbox"
fi

[ -z "$timed_out" ] || row_fail timeout "these sessions did not end within ${limit}s and were stopped:$timed_out"

echo "runs: $runs claude run(s) against the mock (no model, no credential)"
if [ "$fails" -gt 0 ]; then
  echo "live-hooks: $fails of $total row(s) FAILED"
  exit 1
fi
echo "live-hooks: all $total row(s) ok on $(date +%F) with claude $(sb claude --version 2>/dev/null | head -1) (mock model: the hooks fire; what a model would choose is not tested)"
exit 0
