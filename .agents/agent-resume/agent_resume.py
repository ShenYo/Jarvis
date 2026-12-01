#!/usr/bin/env python3
"""Remember which agent session runs in each herdr-core terminal, and resume it
after the terminal is lost (reboot, core restart) and recovered as a fresh shell.

State: one JSON file per terminal, $XDG_STATE_HOME/agent-resume/<terminal id>.json
(folder 0700, files 0600; a terminal id outside [A-Za-z0-9_-][A-Za-z0-9._-]* is ignored).
  mark <shell pid> <command line>   zsh preexec, when an agent is launched
  hook <app>                        agent hook: SessionStart, UserPromptSubmit, Stop, Interrupt, Notification (JSON on stdin)
  pending <shell pid>               zsh startup: print "<cwd>\\n<command>" to resume
  gc                                drop files of terminals that are finished or long gone
Never prints anything in `hook`: SessionStart stdout becomes agent context.
"""
import json
import os
import shlex
import shutil
import re
import subprocess
import sys
import tempfile
import time

STATE = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "agent-resume")
SHELLS = {"sh", "bash", "zsh", "dash", "fish", "ksh", "tcsh", "csh"}
AGENTS = {"claude", "codex", "agy"}


def hc(*args):
    exe = shutil.which("hc") or os.path.expanduser("~/.local/bin/hc")
    try:
        r = subprocess.run([exe, *args], capture_output=True, text=True, timeout=5)
    except Exception:
        return None
    if r.returncode != 0:
        return None
    try:
        return json.loads(r.stdout)
    except ValueError:
        return None


# A terminal id becomes a file name: nothing that could leave the state folder.
ADDR_RE = re.compile(r"[A-Za-z0-9_-][A-Za-z0-9._-]*")


def terminal_id():
    addr = os.environ.get("HC_TERMINAL_ID")
    return addr if addr and ADDR_RE.fullmatch(addr) else None


def path_of(addr):
    if not ADDR_RE.fullmatch(addr):
        raise ValueError("bad terminal id")
    return os.path.join(STATE, f"{addr}.json")


def load(addr):
    try:
        with open(path_of(addr), encoding="utf-8") as f:
            return json.load(f)
    except Exception:
        return None


def save(addr, data):
    os.makedirs(STATE, mode=0o700, exist_ok=True)
    os.chmod(STATE, 0o700)  # session ids and folders are for this user only
    fd, tmp = tempfile.mkstemp(dir=STATE, prefix=".", suffix=".tmp")  # created 0600
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f)
        os.replace(tmp, path_of(addr))
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise


def session_from_argv(app, argv):
    """An explicit session id in the launch command, if any."""
    for i, a in enumerate(argv):
        nxt = argv[i + 1] if i + 1 < len(argv) else None
        if app == "claude" and a in ("--resume", "-r") and nxt and not nxt.startswith("-"):
            return nxt
        if app == "claude" and a.startswith("--resume="):
            return a.split("=", 1)[1]
        if app == "codex" and a == "resume" and nxt and not nxt.startswith("-"):
            return nxt
        if app == "agy" and a in ("--conversation", "-r") and nxt and not nxt.startswith("-"):
            return nxt
        if app == "agy" and a.startswith("--conversation="):
            return a.split("=", 1)[1]
    return None


# Sent with the resume only when the agent was cut off mid-turn (busy).
CONTINUE_PROMPT = (
    "[auto-resume] 上一個 turn 執行到一半時，terminal 因為重開機或 core 中斷而遺失，"
    "剛才的 tool 呼叫可能已經執行、也可能沒有。請先檢查實際狀態（git status、相關檔案、"
    "執行中的程序、上一個指令的結果），確認哪些步驟已經完成，再從中斷處繼續。"
    "不要直接重做不可逆的操作（push、刪除、migration、對外發送等）；不確定時先問我。"
)


def resume_command(app, session, busy=False):
    prompt = shlex.quote(CONTINUE_PROMPT) if busy else None
    if app == "claude":
        cmd = f"claude --resume {shlex.quote(session)}" if session else "claude --continue"
        return f"{cmd} {prompt}" if prompt else cmd
    if app == "codex":
        cmd = f"codex resume {shlex.quote(session)}" if session else "codex resume --last"
        return f"{cmd} {prompt}" if prompt else cmd
    if app == "agy":
        cmd = f"agy --conversation {shlex.quote(session)}" if session else "agy --continue"
        return f"{cmd} --prompt-interactive {prompt}" if prompt else cmd
    return None


def cmd_mark(shell_pid, line):
    addr = terminal_id()
    if not addr:
        return
    try:
        argv = shlex.split(line)
    except ValueError:
        argv = line.split()
    if not argv:
        return
    app = os.path.basename(argv[0])
    if app not in AGENTS:
        return
    info = hc("get", addr, "--json")
    # Only the terminal's own root shell is tracked, not nested shells.
    if not info or str(info.get("pid")) != str(shell_pid):
        return
    save(addr, {
        "app": app,
        "session": session_from_argv(app, argv[1:]),
        "cwd": os.getcwd(),
        "created_ms": info.get("created_ms"),
        "busy": False,
        "updated": int(time.time()),
    })


def process_table():
    out = subprocess.run(["ps", "-axo", "pid=,ppid=,comm="], capture_output=True, text=True).stdout
    table = {}
    for row in out.splitlines():
        parts = row.split(None, 2)
        if len(parts) == 3:
            name = os.path.basename(parts[2].strip()).lstrip("-")
            table[int(parts[0])] = (int(parts[1]), name)
    return table


def is_top_level_agent(root_pid):
    """True when the agent that ran this hook is the terminal's own agent:
    started by the root shell (or being the root), not one nested inside
    another agent's tool shell (e.g. `claude -p` run from a Bash tool)."""
    table = process_table()
    pid = os.getppid()
    while pid in table and table[pid][1] in SHELLS and pid != root_pid:
        pid = table[pid][0]  # skip the shell that ran the hook command
    agent = pid
    if agent == root_pid:
        return True
    pid = table.get(agent, (None,))[0]
    while pid and pid in table:
        if pid == root_pid:
            return True
        if table[pid][1] in SHELLS:
            return False
        pid = table[pid][0]
    return False


def cmd_hook(app):
    addr = terminal_id()
    if not addr:
        return
    try:
        data = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        return
    session = data.get("session_id")
    if not isinstance(session, str) or not session:
        return
    info = hc("get", addr, "--json")
    if not info or not is_top_level_agent(int(info.get("pid") or 0)):
        return
    cur = load(addr) or {}
    if cur.get("created_ms") not in (None, info.get("created_ms")):
        cur = {}
    # Turn state: a prompt starts a turn; Stop, an interrupt or an idle
    # notification ends it. A reboot mid-turn leaves busy=True behind.
    # A compaction fires SessionStart in the middle of a turn: it keeps busy.
    event = data.get("hook_event_name") or "SessionStart"
    source = data.get("source")
    if event == "UserPromptSubmit":
        busy = True
    elif event in ("Stop", "StopFailure", "Interrupt", "Notification"):
        busy = False
    elif event == "SessionStart" and source != "compact":
        busy = False
    else:
        busy = bool(cur.get("busy"))
    # The folder a session was started in is where it is found again: only a
    # session's start takes the payload's cwd, later events keep the record's.
    payload_cwd = data.get("cwd") if isinstance(data.get("cwd"), str) else None
    starts = event == "SessionStart" and source in ("startup", "resume", "clear")
    if cur.get("cwd") and not starts:
        cwd = cur["cwd"]
    else:
        cwd = payload_cwd or cur.get("cwd") or os.getcwd()
    save(addr, {
        "app": app,
        "session": session,
        "cwd": cwd,
        "created_ms": info.get("created_ms"),
        "busy": busy,
        "updated": int(time.time()),
    })


def cmd_pending(shell_pid):
    addr = terminal_id()
    cur = load(addr) if addr else None
    if not cur:
        return
    info = hc("get", addr, "--json")
    if not info or str(info.get("pid")) != str(shell_pid):
        return  # not the terminal's root shell: leave it alone
    if cur.get("created_ms") != info.get("created_ms"):
        os.remove(path_of(addr))  # address reused by a different terminal
        return
    cmd = resume_command(cur.get("app"), cur.get("session"), bool(cur.get("busy")))
    cwd = cur.get("cwd") or ""
    # The shell reads two lines: a newline in either would run the rest as commands. Keep the record.
    if cmd and isinstance(cwd, str) and "\n" not in cwd and "\n" not in cmd:
        print(cwd)
        print(cmd)


GC_KEEP_SECONDS = 7 * 24 * 3600


def cmd_gc():
    """Delete the record of a terminal that is finished, exited, or not listed
    once the record has been idle for over a week. A live or recovering terminal
    always keeps its record, and a recently closed terminal's record stays for a
    week so an accidentally closed tab's session id can still be recovered."""
    listing = hc("ls", "--all", "--json")
    if not listing or not isinstance(listing.get("terminals"), list):
        return
    states = {t.get("address"): t.get("state") for t in listing["terminals"]}
    try:
        names = os.listdir(STATE)
    except FileNotFoundError:
        return
    now = time.time()
    for name in names:
        if not name.endswith(".json"):
            continue
        addr = name[:-5]
        if not ADDR_RE.fullmatch(addr):
            continue
        if addr in states and states[addr] not in ("finished", "exited"):
            continue
        rec = load(addr)
        updated = rec.get("updated") if isinstance(rec, dict) else None
        if not isinstance(updated, (int, float)) or isinstance(updated, bool):
            try:
                updated = os.path.getmtime(path_of(addr))
            except OSError:
                continue
        if now - updated > GC_KEEP_SECONDS:
            try:
                os.remove(path_of(addr))
            except OSError:
                pass


def main():
    if len(sys.argv) < 2:
        return
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "mark" and len(args) == 2:
            cmd_mark(args[0], args[1])
        elif cmd == "hook" and args:
            cmd_hook(args[0])
        elif cmd == "pending" and args:
            cmd_pending(args[0])
        elif cmd == "gc":
            cmd_gc()
    except Exception:
        pass  # never break a shell or an agent's startup


if __name__ == "__main__":
    main()
