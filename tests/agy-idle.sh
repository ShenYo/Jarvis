#!/usr/bin/env bash
# Tests for .agents/claude-guard/agy-idle.py. A stand-in agy on PATH answers
# `server status` and plays the second client: it draws the conversation, reads what
# is typed and plays the turn that follows. A stand-in lsof says who holds the
# conversation's lock. Transcripts are made up in agy's format; nothing here reaches a
# real agy. Set HOOK=<path> to test another copy of the script (how a mutant is
# checked).
#
# The sandbox is removed on exit (pass, fail or interrupt); set JARVIS_TEST_KEEP=1 to
# keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export HOOK=${HOOK:-$repo/.agents/claude-guard/agy-idle.py}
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
root=$(mktemp -d "${TMPDIR:-/tmp}/agy-idle-test.XXXXXX") && [ -n "$root" ] || exit 1
root=$(cd -P "$root" && pwd -P) && [ -n "$root" ] || exit 1
echo "sandbox: $root"

export TMPDIR="$root/tmp"; mkdir -p "$TMPDIR" "$root/bin"
proj="$root/proj"; open_proj="$root/open"; mkdir -p "$proj" "$open_proj"
git -C "$proj" init -q; printf 'docs/temp/\n' >"$proj/.gitignore"
git -C "$open_proj" init -q

# The stand-in agy. $WORLD/world.json says how it behaves; $WORLD/log gets a line for
# each client started and each line submitted to one.
cat >"$root/bin/agy" <<'PY'
#!/usr/bin/env python3
import datetime, json, os, signal, subprocess, sys, time, tty
w = os.environ["WORLD"]
world = json.load(open(w + "/world.json"))
def log(line): open(w + "/log", "a").write(line + "\n")
def now(): return datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
def add(entry): open(w + "/transcript.jsonl", "a").write(json.dumps(entry) + "\n")
def user(text): add({"type": "USER_INPUT", "created_at": now(), "content": "<USER_REQUEST>\n" + text + "\n</USER_REQUEST>"})
def response(tokens):
    add({"type": "PLANNER_RESPONSE", "created_at": now(), "model": "gemini-test-low", "input_tokens": 1000,
         "cache_read_tokens": tokens - 1000, "output_tokens": 100, "content": "done"})

if sys.argv[1:3] == ["server", "status"]:
    if world.get("server", "running") != "running":
        print("Status: " + world["server"])
    else:
        print("Status: running\nPID: %d\nAddress: http://127.0.0.1:4567\nMode: local" % world.get("server_pid", 4242))
    sys.exit()

log("client " + " ".join(sys.argv[1:]))
open(w + "/client_env", "w").write("\n".join(k for k in os.environ if k.startswith(("HC_", "HERDR", "ANTIGRAVITY_"))))
open(w + "/client_pid", "w").write(str(os.getpid()))
tty.setraw(0)
def show(text): os.write(1, text.encode())
if world.get("on_send") == "owner-on-close":
    # A turn of the owner's lands while the save client is being closed.
    def closing(*_):
        if os.path.exists(world["notes"]):
            user("my own words"); response(world["tokens"] + 3000)
        os._exit(0)
    signal.signal(signal.SIGHUP, closing)
show("\x1b[c")
if b"?62c" in os.read(0, 100):
    log("answered")
if world.get("on_load") == "deaf":
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    time.sleep(60)
    sys.exit()
if world.get("on_load") == "turn":
    user("my own words"); response(world["tokens"])
if world.get("on_load") == "quit":
    sys.exit()
# The conversation as it is now, as a real client draws it.
drawn = [e["content"].replace("<USER_REQUEST>", "").replace("</USER_REQUEST>", "").strip()
         for e in map(json.loads, open(w + "/transcript.jsonl")) if e.get("content")][-4:]
show("\x1b[2J\x1b[1;1H\x1b[1mGemini\x1b[0m\r\n" + world.get("shows", "\r\n\r\n  ".join(drawn)) + "\r\n> ")
line = b""
while True:
    data = os.read(0, 1024)
    if not data:
        break
    if not line:
        log("typed")
    line += data
    if b"\r" not in line:
        if world.get("on_type") == "turn":
            user("my own words"); response(world["tokens"])
        if world.get("on_type") == "taken":
            world["holders"] = [world.get("server_pid", 4242), 999]
            json.dump(world, open(w + "/world.json", "w"))
        continue
    text = line.split(b"\r")[0].decode(); line = b""
    log("submit " + text)
    how = world.get("on_send", "save")
    if how == "lost":
        continue
    user(text)
    if text == "/compact":
        time.sleep(world.get("compaction", 0))
        log("compacted")
        add({"type": "CHECKPOINT", "created_at": now()})
        continue
    response(world["tokens"] + 1000)
    if how != "nosave":
        os.makedirs(os.path.dirname(world["notes"]), exist_ok=True)
        open(world["notes"], "w").write("notes\n")
    response(world["tokens"] + (50000 if how == "grow" else 3000))
    if how == "owner":
        # No Stop of the owner's turn here: it would start a round of its own, without end.
        user("my own words")
        continue
    if how == "stuck":
        continue
    if how == "restart":
        world["server_pid"] = 5555
        json.dump(world, open(w + "/world.json", "w"))
    # The turn ends: the client's own Stop hook.
    out = subprocess.run([sys.executable, "-I", os.environ["HOOK"], world["test"]],
                         input=world["event"], capture_output=True, text=True).stdout
    log("stop-hook " + out.strip())
    if how == "owner-after-stop":
        user("my own words"); response(world["tokens"])
PY
# The stand-in lsof: world.holders, else the server alone; "client" means the client too.
cat >"$root/bin/lsof" <<'PY'
#!/usr/bin/env python3
import json, os
w = os.environ["WORLD"]
world = json.load(open(w + "/world.json"))
# A message of the owner's that lands while the last look at the lock is taken.
seen = open(w + "/log").read().split("\n")
if world.get("on_look") == "turn" and "typed" in seen and not os.path.exists(w + "/looked"):
    open(w + "/looked", "w").close()
    with open(w + "/transcript.jsonl", "a") as f:
        f.write(json.dumps({"type": "USER_INPUT", "created_at": "2030-01-01T00:00:00Z", "content": "my own words"}) + "\n")
client = open(w + "/client_pid").read() if os.path.exists(w + "/client_pid") else None
def running(pid):
    try:
        os.kill(int(pid), 0)
    except OSError:
        return False
    return True
if client and not running(client):
    client = None
for holder in world.get("holders", [world.get("server_pid", 4242)]):
    if holder == "client":
        holder = client
    if holder:
        print(holder)
PY
chmod +x "$root/bin/agy" "$root/bin/lsof"
export PATH="$root/bin:$PATH"

fails=0
ok()   { echo "ok   $1"; }
fail() { echo "FAIL $1"; fails=$((fails + 1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }

iso() { python3 -c 'import datetime,sys; print((datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(seconds=float(sys.argv[1]))).isoformat().replace("+00:00","Z"))' "$1"; }
input() { jq -nc --arg t "$(iso "$1")" --arg c "${2:-please do the thing}" '{type:"USER_INPUT",created_at:$t,content:("<USER_REQUEST>\n"+$c+"\n</USER_REQUEST>")}'; }
answer() { jq -nc --arg t "$(iso "$2")" --argjson n "$1" '{type:"PLANNER_RESPONSE",created_at:$t,model:"gemini-test-low",input_tokens:1000,cache_read_tokens:($n-1000),output_tokens:100,content:"**All** the things are done now."}'; }
saved_at() { mkdir -p "${notes%/*}"; : >"$notes"; python3 -c 'import os,sys,time; os.utime(sys.argv[1],(time.time()+float(sys.argv[2]),)*2)' "$notes" "$1"; }

# wait, late, poll, tokens, turn, ready, quiet
quick="--test=1,60,0.2,200000,6,4,0.3"
flags=$quick
n=0
world() { # a jq filter over the default world; sets WORLD, notes and event
  n=$((n + 1)); export WORLD="$root/$n"; export HOME="$WORLD/home"
  mkdir -p "$HOME/.gemini/config"; : >"$WORLD/log"
  notes="$proj/docs/temp/session-notes/c$n.md"
  { input -100; answer 300000 -90; } >"$WORLD/transcript.jsonl"
  event=$(jq -nc --arg c "c$n" --arg w "$proj" --arg t "$WORLD/transcript.jsonl" \
    '{hookEventName:"Stop",conversationId:$c,rootConversationId:$c,workspacePaths:[$w],transcriptPath:$t,fullyIdle:true}')
  jq -n --arg f "$notes" --arg e "$event" --arg t "$quick" '{tokens:300000,notes:$f,event:$e,test:$t}' |
    jq "${1:-.}" >"$WORLD/world.json"
}
set_world() { jq "$1" "$WORLD/world.json" >"$WORLD/w.new" && mv "$WORLD/w.new" "$WORLD/world.json"; }
state_file() { python3 -c 'import hashlib,json,os,sys; d=os.environ["TMPDIR"]+"/jarvis-agy-idle-%d" % os.getuid(); os.makedirs(d, 0o700, exist_ok=True); print(d+"/"+hashlib.sha256(json.loads(sys.argv[1])["conversationId"].encode()).hexdigest()[:32])' "$event"; }
parent=4242 # the process the Stop hook ran from; the stand-in server is 4242
script=$HOOK
# What stop() adds to the event: the parent and the request whose turn stopped.
stopped() { jq -c --argjson p "$parent" --argjson t "$(jq -sc 'map(select(.type=="USER_INPUT"))|last|[.step_index,.created_at]' "$WORLD/transcript.jsonl")" \
  '.hookParent=$p|.turn=$t' <<<"$event"; }
start_waiter() { # runs the waiter in the background; wpid
  printf 'me' >"$(state_file)"
  stopped | HC_TERMINAL_ID=t1 ANTIGRAVITY_CONVERSATION_ID=x \
    python3 -I "$script" --wait me "$flags" >"$WORLD/out" 2>&1 & wpid=$!
}
seconds() { python3 -c 'import time; print(time.time())'; }
under() { python3 -c 'import sys,time; sys.exit(time.time()-float(sys.argv[1]) >= float(sys.argv[2]))' "$1" "$2"; }
waiter() { start_waiter; wait "$wpid"; }
log() { cat "$WORLD/log"; }
client_gone() { ! kill -0 "$(cat "$WORLD/client_pid")" 2>/dev/null; }
clients() { grep -c '^client ' "$WORLD/log"; }
submitted() { grep -c '^submit ' "$WORLD/log"; }
untouched() { test ! -s "$WORLD/log"; }
nothing_typed() { test "$(clients)" = 1 -a "$(submitted)" = 0 && ! grep -qx typed "$WORLD/log"; }
asked() { grep -q '^submit \[jarvis-agy-idle\]' "$WORLD/log"; }
compacted() { grep -qx 'submit /compact' "$WORLD/log"; }
only_asked() { asked && ! compacted; }
only_compacted() { compacted && ! asked; }

# The whole round: ask for the notes, then /compact, each through a client of its own.
world; waiter
check "idle: asks for the notes" asked
check "idle: ...naming the file and the Skill" grep -qF "session-notes-sync Skill to save its notes to $notes" "$WORLD/log"
check "idle: ...then sends /compact" compacted
check "idle: two clients, two lines" test "$(clients):$(submitted)" = 2:2
check "idle: the client is on the server, the model and the conversation" \
  grep -qxF "client --server --model gemini-test-low --conversation c$n" "$WORLD/log"
check "idle: the terminal's queries are answered" grep -qx answered "$WORLD/log"
check "idle: no Herdr or agy variable reaches the client" test ! -s "$WORLD/client_env"
check "idle: the client's own Stop hook starts no round" grep -qx 'stop-hook {}' "$WORLD/log"
check "idle: ...and leaves the waiter's name in place" test "$(cat "$(state_file)")" = me
check "idle: the waiter prints nothing" test ! -s "$WORLD/out"
world '.holders=[4242,"client"]'; waiter
check "the client holding the lock too is not another session" compacted

# Already saved in the last turn: no save turn, straight to /compact.
world; { input -200; answer 290000 -150; answer 301000 -30; } >"$WORLD/transcript.jsonl"; saved_at -100; waiter
check "saved in the last turn: compacts, asking nothing" only_compacted
world; { input -200; answer 250000 -150; answer 301000 -30; } >"$WORLD/transcript.jsonl"; saved_at -100; waiter
check "saved, then 30k of work: asks again" asked
world; saved_at -500; waiter
check "saved before the last turn: asks again" asked

# Not on the shared server.
for state in inactive unreachable; do
  world ".server=\"$state\""; waiter
  check "server $state: nothing" untouched
done
parent=999
world; waiter
check "a standalone session (the hook ran from its own agy): nothing" untouched
parent=4242
world '.holders=[999]'; waiter
check "the conversation held by another process: nothing" untouched
world '.holders=[4242,999]'; waiter
check "held by the server and another process: nothing" untouched
world '.holders=[]'; waiter
check "the conversation not open: nothing" untouched

# A newer turn, at each step.
world; flags="--test=3,60,0.2,200000,6,4,0.3"; start_waiter; sleep 1.5; input 0 >>"$WORLD/transcript.jsonl"; wait "$wpid"
check "a turn while idle: nothing" untouched
world; flags="--test=4,60,2,200000,6,4,0.3"; start_waiter; sleep 0.8; input 0 >>"$WORLD/transcript.jsonl"; wait "$wpid"
check "the owner writes before the first poll: nothing" untouched
world; flags="--test=4,60,2,200000,6,4,0.3"; start_waiter; sleep 0.8
jq -nc --arg t "$(iso 0)" '{type:"SYSTEM_MESSAGE",created_at:$t,content:"a background task ended"}' >>"$WORLD/transcript.jsonl"; wait "$wpid"
check "a system message starts a turn before the first poll: nothing" untouched
world; flags="--test=3,60,2,200000,6,4,0.3"; start_waiter; sleep 0.5; answer 300500 0 >>"$WORLD/transcript.jsonl"; wait "$wpid"
check "a late last response of the stopped turn: goes on" compacted
flags=$quick
world; flags="--test=3,60,0.2,200000,6,4,0.3"; start_waiter; sleep 1.5; answer 300500 0 >>"$WORLD/transcript.jsonl"; wait "$wpid"
check "the stopped turn still going after a while: nothing" untouched
flags=$quick
world; { input -100 /compact; jq -nc --arg t "$(iso -50)" '{type:"CHECKPOINT",created_at:$t}'; } >>"$WORLD/transcript.jsonl"; waiter
check "the Stop after /compact: nothing" untouched
world '.on_look="turn"'; waiter
check "a message during the last look before Enter: not submitted" test "$(clients):$(submitted)" = 1:0
world '.on_type="taken"'; waiter
check "the conversation taken while typing: not submitted" test "$(clients):$(submitted)" = 1:0
world '.on_load="turn"'; waiter
check "a turn while the client loads: nothing typed" nothing_typed
world '.on_type="turn"'; waiter
check "a turn while typing: not submitted" test "$(clients):$(submitted)" = 1:0
world '.on_send="owner"'; waiter
check "a turn during the save turn: no /compact" only_asked
world '.on_send="owner-after-stop"'; waiter
check "a turn between save and compaction: no /compact" only_asked
world '.on_send="owner-on-close"'; waiter
check "a turn while the save client closes: no /compact" only_asked

# The save turn.
world '.on_send="nosave"'; waiter
check "notes not saved: no /compact" only_asked
world '.on_send="grow"'; waiter
check "50k of work after the save: no /compact" only_asked
world '.on_send="stuck"'; waiter
check "the save turn never ending: no /compact" only_asked
world '.on_send="stuck"'; printf '1' >"$(state_file).ended"; waiter
check "an earlier round's end mark is not this turn's end" only_asked
world '.on_send="restart"|.holders=[4242]'; waiter
check "the server restarted mid-round: no /compact" only_asked
world '.compaction=3'; waiter
check "a slow compaction is waited for" grep -qx compacted "$WORLD/log"
world '.on_send="lost"'; waiter
check "the message never taken up: no /compact" only_asked

# The client.
world '.shows="Loading..."'; waiter
check "the client never ready: nothing typed" nothing_typed
world '.shows="> another conversation\r\n  Something else entirely."'; waiter
check "another conversation on the screen: nothing typed" nothing_typed
world '.on_load="deaf"'; waiter
check "a client that ignores SIGHUP is killed" client_gone
world '.on_load="quit"'; waiter
check "the client gone: nothing typed" nothing_typed
check "the client is not left running" client_gone

# The session.
world; { input -100; answer 199999 -90; } >"$WORLD/transcript.jsonl"; waiter
check "under 200k: nothing" untouched
world; jq -nc --arg t "$(iso -50)" '{type:"CHECKPOINT",created_at:$t}' >>"$WORLD/transcript.jsonl"; waiter
check "compacted since the last request: nothing" untouched
world; grep -v PLANNER "$WORLD/transcript.jsonl" >"$WORLD/t" ; answer 300000 -90 | jq -c 'del(.model)' >>"$WORLD/t"
mv "$WORLD/t" "$WORLD/transcript.jsonl"; waiter
check "no model known: nothing" untouched
world; touch "$HOME/.gemini/config/jarvis-agy-idle.off"; waiter
check "switched off: nothing" untouched
world; event=$(jq -c --arg w "$open_proj" '.workspacePaths=[$w]' <<<"$event"); waiter
check "notes Git would not ignore: nothing" untouched
world; start_waiter; sleep 0.5; printf 'newer' >"$(state_file)"; wait "$wpid"
check "a newer Stop: the old waiter leaves" untouched
world; flags="--test=3,1.5,3,200000,6,4,0.3"; waiter
check "the computer slept: nothing" untouched
flags="--test=30,60,0.2,200000,6,4,0.3"
world; began=$(seconds); start_waiter; sleep 1; jq '.holders=[]' "$WORLD/world.json" >"$WORLD/w" && mv "$WORLD/w" "$WORLD/world.json"; wait "$wpid"
check "the session ended: the waiter leaves at once" under "$began" 8
check "the session ended: nothing sent" untouched
world; script="$WORLD/installed.py"; cp "$HOOK" "$script"; began=$(seconds); start_waiter; sleep 1; rm -f "$WORLD/installed.py"; wait "$wpid"
check "the hook uninstalled: the waiter leaves at once" under "$began" 8
script=$HOOK
flags=$quick

# The Stop hook itself. A stand-in server runs it, so the hook's parent is the server.
own="$root/hook.py"; cp "$HOOK" "$own"
from_server() { # makes this command's parent the server of the world, then runs it
  python3 -c 'import json,os,subprocess,sys
p=os.environ["WORLD"]+"/world.json"; d=json.load(open(p)); d["server_pid"]=int(os.environ.get("SERVER_PID") or os.getpid()); json.dump(d,open(p,"w"))
sys.exit(subprocess.run(sys.argv[1:]).returncode)' "$@"
}
stop_hook() { # sets out, took and rc; extra environment as arguments
  local began; began=$(python3 -c 'import time; print(time.time())')
  out=$(printf '%s' "$event" | from_server env "$@" \
    python3 -I "$own" "--test=30,60,0.2,200000,6,4,0.3" 2>&1); rc=$?
  took=$(python3 -c 'import sys,time; print(time.time()-float(sys.argv[1]))' "$began")
}
allows() { test "$rc" = 0 && test "$out" = '{}'; }
waiters() { pgrep -f -- "$own --wait" | wc -l | tr -d ' '; }
started() { test -s "$(state_file)"; }
world; stop_hook
check "Stop: answers {} and exit 0" allows
check "Stop: returns at once, the waiter holding no pipe of it" python3 -c 'import sys; sys.exit(float(sys.argv[1]) > 1.0)' "$took"
check "Stop: one waiter is running" test "$(waiters)" = 1
first=$(cat "$(state_file)"); stop_hook; sleep 1
check "two Stops: the newer one takes over" test "$(cat "$(state_file)")" != "$first"
check "two Stops: one waiter is left" test "$(waiters)" = 1
kept=$(cat "$(state_file)")
{ input -10 "[jarvis-agy-idle] save"; answer 301000 -5; } >>"$WORLD/transcript.jsonl"; stop_hook
check "our own turn's Stop: the waiter is kept and told" test "$rc:$out:$(cat "$(state_file)")" = "0:{}:$kept" -a -s "$(state_file).ended"
rm -f "$(state_file)"; i=0; while [ "$(waiters)" != 0 ] && [ $i -lt 50 ]; do sleep 0.2; i=$((i + 1)); done
check "a waiter whose name is gone leaves" test "$(waiters)" = 0
quiet_stop() { allows && ! started; }
world; event=$(jq -c '.rootConversationId="other"' <<<"$event"); stop_hook
check "a subagent: nothing starts" quiet_stop
world; event=$(jq -c '.fullyIdle=false' <<<"$event"); stop_hook
check "background tasks still running: nothing starts" quiet_stop
world; touch "$HOME/.gemini/config/jarvis-agy-idle.off"; stop_hook
check "switched off: nothing starts" quiet_stop
world; event='not json'; stop_hook
check "stdin not JSON: {} and exit 0" allows

# The command the installer writes, run as agy runs a hook.
world; SHELL_HOME=$HOME
HOME="$SHELL_HOME" bash "$repo/scripts/apply-agy-guard.sh" >"$WORLD/apply.log" 2>&1
command=$(jq -r '.["jarvis-guard"].Stop[0].command' "$HOME/.gemini/config/hooks.json")
installed="$HOME/.gemini/config/hooks/jarvis-agy-idle.py"; cp "$HOOK" "$installed"
installed_waiters() { pgrep -f -- "$installed --wait" | wc -l | tr -d ' '; }
left() { local i=0; while [ "$(installed_waiters)" != 0 ] && [ $i -lt 100 ]; do sleep 0.2; i=$((i + 1)); done; test "$(installed_waiters)" = 0; }
out=$(printf '%s' "$event" | from_server /bin/sh -c "$command; :" 2>&1) # "; :" keeps the outer shell, as some do anyway
sleep 1
check "installed command: answers {}" test "$out" = '{}'
check "installed command, on the server: the waiter goes on" test "$(installed_waiters)" = 1
rm -f "$(state_file)"; left
world '.'; cp "$installed" /dev/null
HOME="$SHELL_HOME"; out=$(printf '%s' "$event" | SERVER_PID=4242 from_server /bin/sh -c "$command" 2>&1); sleep 1
check "installed command, standalone: the waiter leaves" test "$(installed_waiters)" = 0
rm -f "$(state_file)"; left

if [ "$fails" = 0 ]; then echo "all passed"; else echo "$fails failure(s)"; exit 1; fi
