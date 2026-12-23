#!/usr/bin/env bash
# Behaviour tests for Jarvis's own Git hooks in .githooks/.
#
# Each case runs in a scratch repository whose core.hooksPath points at this
# checkout's hooks, and asserts what the hook does: refuse or accept. These
# hooks are maintained here on their own, so nothing else compares them
# against anything; a hook that stopped refusing would otherwise go unseen.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
hooks="${GITHOOKS_DIR:-$repo/.githooks}"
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
root=$(mktemp -d "${TMPDIR:-/tmp}/githooks-test.XXXXXX") && [ -n "$root" ] || exit 1
echo "sandboxes: $root"

fails=0
total=0
expect() { # want (refused|accepted), name, then the command
  local want=$1 name=$2 got; shift 2
  total=$((total + 1))
  [ ! -f "$root/last.log" ] || mv "$root/last.log" "$root/previous.log"
  "$@" >"$root/last.log" 2>&1
  case $? in 0) got=accepted ;; 124) got="a timeout" ;; *) got=refused ;; esac
  if [ "$got" = "$want" ]; then
    echo "ok   $want: $name"
  else
    echo "FAIL want $want, got $got: $name"; sed 's/^/     /' "$root/last.log" | head -5
    fails=$((fails + 1))
  fi
}

# A remote whose default branch is main, and a clone with the hooks wired.
# The seed commit is pushed before the hooks are wired, so no case below
# needs to step around them.
git init -q --bare -b main "$root/remote.git"
git init -q -b main "$root/work"
w="$root/work"
g() { git -C "$w" -c user.name=t -c user.email=t@example.invalid "$@"; }
g commit -q --allow-empty -m "chore: seed"
g remote add origin "$root/remote.git"
g push -q origin main
g remote set-head origin -a >/dev/null
g config core.hooksPath "$hooks"

msg() { printf '%s\n' "$1" >"$root/msg"; "$hooks/commit-msg" "$root/msg"; }

echo "== commit-msg"
expect accepted "a conventional subject" msg "docs: explain the hook path"
expect accepted "a scoped subject" msg "fix(guard): parse attached option values"
expect refused "not Conventional Commits" msg "updated some stuff"
expect refused "an unknown type" msg "feature: add a thing"
expect refused "a trailing period" msg "docs: explain the hook path."
expect refused "past tense" msg "docs: added the hook path"
expect refused "a vague summary" msg "chore: misc cleanup"
expect refused "a subject over 72 characters" msg "docs: $(printf 'x%.0s' $(seq 1 70))"
expect accepted "a 37-character Chinese subject" msg "docs: 說明為什麼 hook 會拒絕這種提交訊息與它的格式規則"

echo "== pre-commit"
printf 'plain text\n' >"$w/notes.txt"
g add notes.txt
expect accepted "a staged diff with no credential" g commit -q -m "docs: add notes"
# Built at run time, so this file never holds the literal the scanner refuses.
printf 'aws_key = %s%s\n' "AKIA" "ABCDEFGHIJKLMNOP" >"$w/config.txt"
g add config.txt
expect refused "a staged AWS access key" g commit -q -m "chore: add config"
g reset -q -- config.txt
# tests/build-instructions.sh holds the other cases of this rule.
mkdir -p "$w/.agents"
echo "generic" >"$w/.agents/instructions.generic.md"
echo "personal" >"$w/.agents/instructions.personal.md"
echo "a hand edit" >"$w/.agents/AGENTS.md"
g add .agents
expect refused "generated instructions that do not match their sources" g commit -q -m "docs: edit the rules"
expect accepted "... and by that rule" grep -q "instruction files do not agree" "$root/previous.log"
g reset -q -- .agents

# Run a command as a person would, on a terminal and with no agent variable set,
# or with no terminal at all. Each question gets the next of the answers, which
# "|" separates; "^D" ends the input, after the text before it, and a question past the last gets Enter.
# A case that hangs is killed after 20 seconds and fails, whatever it wanted.
cat >"$root/as.py" <<'EOF'
import os, pty, select, signal, subprocess, sys, time
mode, answer, cmd = sys.argv[1], sys.argv[2], sys.argv[3:]
agent = ("CLAUDE", "CODEX_", "ANTIGRAVITY_", "GEMINI_", "AI_AGENT", "JARVIS_AGENT")
env = {k: v for k, v in os.environ.items() if not k.startswith(agent)}
if mode == "no-tty":
    try:
        sys.exit(subprocess.run(cmd, env=env, start_new_session=True, timeout=20).returncode)
    except subprocess.TimeoutExpired:
        sys.exit(124)
pid, fd = pty.fork()
if pid == 0:
    os.execvpe(cmd[0], cmd, env)
answers = answer.split("|")
seen, asked, end = b"", 0, time.time() + 20
while True:
    if time.time() > end:
        os.kill(pid, signal.SIGKILL)
        sys.exit(124)
    if not select.select([fd], [], [], 0.2)[0]:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    seen += data
    if seen.count(b"to cancel: ") > asked:
        reply = answers[asked] if asked < len(answers) else ""
        asked += 1
        if reply.endswith("^D"):
            os.write(fd, reply[:-2].encode() + b"\x04\x04")
        else:
            os.write(fd, reply.encode() + b"\n")
os.write(1, seen)
status = os.waitpid(pid, 0)[1]
sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)
EOF
on_tty() { local answer=$1; shift; python3 -I "$root/as.py" tty "$answer" "$@"; }
no_tty() { python3 -I "$root/as.py" no-tty "" "$@"; }
remote_has() { git -C "$root/remote.git" show-ref --verify --quiet "$1"; }
remote_lacks() { ! remote_has "$1"; }
push=(git -C "$w" push -q origin)

echo "== pre-push"
expect refused "a push to the default branch" g push -q origin main
expect accepted "a push to a feature branch" g push -q origin HEAD:refs/heads/feat/a
expect refused "an agent deleting a remote branch" on_tty feat/a env CLAUDECODE=1 "${push[@]}" --delete feat/a
g push -q origin HEAD:refs/heads/feat/c
expect refused "an agent deleting through an empty source" on_tty feat/c env CLAUDECODE=1 "${push[@]}" :feat/c
for var in JARVIS_AGENT_IDENTITY CLAUDECODE AI_AGENT CODEX_THREAD_ID CODEX_SANDBOX CODEX_CI ANTIGRAVITY_AGENT ANTIGRAVITY_CONVERSATION_ID GEMINI_CLI; do
  expect refused "a deletion on a terminal with $var set" on_tty feat/c env "$var=1" "${push[@]}" :feat/c
  expect accepted "... and it names $var" grep -q "$var is set here" "$root/previous.log"
done
expect refused "a deletion with no terminal" no_tty "${push[@]}" :feat/c
expect accepted "... and it says so" grep -q "no terminal to confirm" "$root/previous.log"
expect refused "a deletion answered with Enter" on_tty "" "${push[@]}" :feat/c
expect refused "a deletion answered with another name" on_tty feat/a "${push[@]}" :feat/c
expect accepted "... and it was asked about" grep -q "was not confirmed" "$root/previous.log"
for part in c feat eat/; do
  expect refused "a deletion answered with only '$part'" on_tty "$part" "${push[@]}" :feat/c
done
expect refused "a deletion answered with the end of input" on_tty "^D" "${push[@]}" :feat/c
expect refused "a deletion answered with the name but no Enter" on_tty "feat/c^D" "${push[@]}" :feat/c
expect refused "two deletions with only the first confirmed" on_tty "feat/a|" "${push[@]}" :feat/a :feat/c
expect accepted "... and the first is left too" remote_has refs/heads/feat/a
expect accepted "every refused deletion left the branch" remote_has refs/heads/feat/c
expect accepted "a person deleting a branch by typing its name" on_tty feat/c "${push[@]}" :feat/c
expect accepted "... and it is gone" remote_lacks refs/heads/feat/c
g tag v0
expect accepted "a push of a tag" g push -q origin v0
expect accepted "a person deleting a tag by typing its name" on_tty refs/tags/v0 "${push[@]}" --delete v0
expect accepted "... and it is gone" remote_lacks refs/tags/v0
# The scratch remote itself would allow this one, so only the hook refuses it.
git -C "$root/remote.git" config receive.denyDeleteCurrent ignore
expect refused "a person deleting the default branch" on_tty main "${push[@]}" --delete main
expect accepted "... and it is still there" remote_has refs/heads/main
expect refused "a confirmed deletion beside a push to the default branch" on_tty feat/a "${push[@]}" :feat/a HEAD:main
expect accepted "... and nothing was deleted" remote_has refs/heads/feat/a
g commit -q --allow-empty -m "docs: diverge from the pushed branch"
g push -q origin HEAD:refs/heads/feat/b
g checkout -q -b rewrite HEAD~1
g commit -q --allow-empty -m "docs: take another path"
expect refused "a force push that rewrites history" g push -q --force origin HEAD:refs/heads/feat/b

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
