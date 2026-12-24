#!/usr/bin/env python3
"""Save the notes of an idle agy session and compact it, by agy's shared server (#255).

A second client on the shared server does both, on a pseudo-terminal of its own. Why,
and when to drop it: docs/session-notes.md, "Why a second client, and when to drop it".

scripts/apply-agy-guard.sh installs it as ~/.gemini/config/hooks/jarvis-agy-idle.py.

  (no argument)  agy's Stop hook. It runs while the owner waits, so it only starts the
                 waiter, detached, and lets the agent stop.
  --wait         the waiter: after IDLE_SECONDS with nothing new, ask for the notes
                 through a client of its own unless the last turn saved them, then
                 send /compact the same way.

It acts only on a session the running shared server holds, and never starts a server:
a standalone session and a second process on it would lose each other's state. On any
doubt, and on any error, it leaves.

Touching ~/.gemini/config/jarvis-agy-idle.off turns it off.
"""
import datetime
import fcntl
import hashlib
import json
import os
import pty
import re
import select
import shutil
import signal
import stat
import struct
import subprocess
import sys
import termios
import time
import urllib.parse

# In the message this sends, so the turn it starts is known as its own.
MARKER = "[jarvis-agy-idle]"
# How long after a turn to act, the age past which the computer slept and the cache is
# gone, and how often to look whether to go on.
IDLE_SECONDS, LATE_SECONDS, POLL_SECONDS = 30 * 60, 55 * 60, 15
# The least context worth compacting.
TOKENS = 200_000
# Work added after a save that still counts as saved, as in session-notes.py.
GROWTH_TOKENS = 30_000
# How long the save turn and the compaction may each take, how long the client may take
# to show the conversation, and how long it is then given to finish drawing.
TURN_SECONDS, READY_SECONDS, QUIET_SECONDS = 10 * 60, 60, 2
TAIL_BYTES = 4 << 20
NOTES_DIR = "docs/temp/session-notes"
COMMAND = "/compact"
# The tests shorten these: wait, late, poll, tokens, turn, ready, quiet. An argument,
# not an environment variable, so nothing a session inherits reaches it.
TEST = next((a for a in sys.argv[1:] if a.startswith("--test=")), None)
if TEST:
    (IDLE_SECONDS, LATE_SECONDS, POLL_SECONDS, TOKENS, TURN_SECONDS, READY_SECONDS,
     QUIET_SECONDS) = map(float, TEST.split("=")[1].split(","))


def home(*parts):
    return os.path.join(os.path.expanduser("~"), ".gemini", *parts)


def switched_off():
    return os.path.lexists(home("config", "jarvis-agy-idle.off"))


def state_file(conversation):
    """The file naming the one waiter still current for this conversation, in a private
    directory, or None."""
    directory = os.path.join(os.environ.get("TMPDIR") or "/tmp", f"jarvis-agy-idle-{os.getuid()}")
    try:
        os.mkdir(directory, 0o700)
    except FileExistsError:
        pass
    info = os.lstat(directory)
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        return None
    return os.path.join(directory, hashlib.sha256(conversation.encode("utf-8", "replace")).hexdigest()[:32])


def read_text(path):
    try:
        with open(path) as f:
            return f.read(200)
    except OSError:
        return None


# --- the transcript ---------------------------------------------------------------

def records(path):
    """The records at the end of a JSON lines file, newest first."""
    with open(path, "rb") as f:
        f.seek(0, os.SEEK_END)
        f.seek(max(0, f.tell() - TAIL_BYTES))
        lines = f.read().splitlines()
    for raw in reversed(lines):
        try:
            entry = json.loads(raw)
        except ValueError:
            continue
        if isinstance(entry, dict):
            yield entry


def stamp(entry):
    return datetime.datetime.fromisoformat(entry["created_at"].replace("Z", "+00:00")).timestamp()


def usage_tokens(entry):
    """The context size a request's record reports, or 0 for any other record."""
    if entry.get("type") != "PLANNER_RESPONSE":
        return 0
    return (entry.get("input_tokens") or 0) + (entry.get("cache_read_tokens") or 0)


def context_tokens(transcript):
    """The size of the latest request, or None where unknown, as after a compaction."""
    for entry in records(transcript):
        if entry.get("type") == "CHECKPOINT":
            return None
        if usage_tokens(entry):
            return usage_tokens(entry)
    return None


def turn_of(transcript):
    """What started the latest turn: a JSON value that changes with a new request or a
    system message, which agy also answers with a turn."""
    entry = next((e for e in records(transcript)
                  if e.get("type") in ("USER_INPUT", "SYSTEM_MESSAGE")), None)
    return None if entry is None else [entry.get("step_index"), entry.get("created_at")]


def latest(transcript):
    """What identifies the newest turn record: it changes with any turn or compaction."""
    for entry in records(transcript):
        if entry.get("type") in ("USER_INPUT", "PLANNER_RESPONSE", "CHECKPOINT"):
            return entry.get("type"), entry.get("step_index"), entry.get("created_at")
    return None


def last_input(transcript):
    """The newest user input record, or None."""
    return next((e for e in records(transcript) if e.get("type") == "USER_INPUT"), None)


def ours(entry):
    return entry is not None and MARKER in str(entry.get("content"))


def saved_in_last_turn(transcript, notes, tokens):
    """Whether the notes were saved during the last turn, with less than GROWTH_TOKENS
    added to the context since. No where that cannot be told."""
    if not os.path.isfile(notes):
        return False
    saved, size = os.path.getmtime(notes), None
    for entry in records(transcript):
        if entry.get("type") == "CHECKPOINT":
            return False
        if size is None and usage_tokens(entry) and stamp(entry) <= saved:
            size = usage_tokens(entry) + (entry.get("output_tokens") or 0)
        if entry.get("type") == "USER_INPUT":
            return size is not None and tokens - size < GROWTH_TOKENS
    return False


def model_of(transcript):
    """The model of the latest request, so the client reads the same cache."""
    name = next((e["model"] for e in records(transcript) if usage_tokens(e) and e.get("model")), None)
    return name if isinstance(name, str) and re.fullmatch(r"[\w.:-]+", name) else None


def plain(text):
    """text's letters and digits: what is left of it on a screen, however it is drawn."""
    return "".join(c for c in text if c.isalnum())


def fragments(transcript):
    """Pieces of the conversation's latest answer and request, to know its screen by."""
    found = []
    for entry in records(transcript):
        kind = entry.get("type")
        if kind in ("USER_INPUT", "PLANNER_RESPONSE") and isinstance(entry.get("content"), str):
            text = re.sub(r"<[^>]*>", "\n", entry["content"])
            found += [plain(line)[:24] for line in text.split("\n") if len(plain(line)) >= 8]
            if kind == "USER_INPUT" and found:
                break
    return found


# --- the notes ------------------------------------------------------------------

def workspace_of(event):
    paths = event.get("workspacePaths")
    first = paths[0] if isinstance(paths, list) and paths and isinstance(paths[0], str) else ""
    if first.startswith("file://"):
        first = urllib.parse.unquote(urllib.parse.urlsplit(first).path)
    return first or event.get("cwd") or ""


def notes_path(project, conversation):
    """Where the session's notes go, or None where Git does not ignore that place."""
    if not project or not conversation or "/" in conversation:
        return None
    top = subprocess.run(["git", "-C", project, "rev-parse", "--show-toplevel"],
                         capture_output=True, text=True, timeout=10)
    if top.returncode != 0:
        return None
    path = os.path.join(top.stdout.strip(), NOTES_DIR, conversation + ".md")
    ignored = subprocess.run(["git", "-C", top.stdout.strip(), "check-ignore", "-q", path], timeout=10)
    return path if ignored.returncode == 0 else None


# --- the shared server --------------------------------------------------------------

def server():
    """(pid, address) of the running shared server, or None. Never starts one."""
    status = subprocess.run(["agy", "server", "status"], capture_output=True, text=True, timeout=15,
                            stdin=subprocess.DEVNULL).stdout
    if not re.search(r"(?im)^\s*status:\s*running\b", status):
        return None
    pid = re.search(r"(?i)\bpid\b\D{0,5}(\d+)", status)
    address = re.search(r"127\.0\.0\.1:\d+", status)
    return (int(pid.group(1)), address.group(0)) if pid and address else None


def holders(conversation):
    """The processes that have the conversation open: those holding its presence lock."""
    lsof = shutil.which("lsof") or "/usr/sbin/lsof"
    lock = home("antigravity-cli", "presence", conversation + ".lock")
    found = subprocess.run([lsof, "-t", "--", lock], capture_output=True, text=True, timeout=15)
    return {int(p) for p in found.stdout.split()}


class Client:
    """A second interactive agy on the conversation, on a pseudo-terminal."""

    def __init__(self, conversation, model, cwd):
        env = {k: v for k, v in os.environ.items() if not k.startswith(("HC_", "HERDR", "ANTIGRAVITY_"))}
        env["TERM"] = "xterm-256color"
        self.seen = b""
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            try:
                os.chdir(cwd)
                os.execvpe("agy", ["agy", "--server", "--model", model, "--conversation", conversation], env)
            finally:
                os._exit(127)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 45, 150, 0, 0))

    def pump(self, seconds):
        """Read the screen for this long, answering what agy asks the terminal. False
        once the client has gone."""
        end = time.time() + seconds
        while time.time() < end:
            ready, _, _ = select.select([self.fd], [], [], 0.1)
            if not ready:
                continue
            try:
                data = os.read(self.fd, 65536)
            except OSError:
                return False
            if not data:
                return False
            self.seen = (self.seen + data)[-(1 << 20):]
            if b"\x1b[6n" in data:
                os.write(self.fd, b"\x1b[1;1R")
            if b"\x1b[c" in data:
                os.write(self.fd, b"\x1b[?62c")
        return True

    def screen(self):
        text = self.seen.decode(errors="replace")
        return plain(re.sub(r"\x1b\[[0-9;?<>=]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b.", "", text))

    def ready(self, pieces):
        """Whether the screen shows the conversation. A status line may redraw for ever, so
        a still screen is not waited for."""
        end = time.time() + READY_SECONDS
        while time.time() < end:
            if not self.pump(0.2):
                return False
            if any(piece in self.screen() for piece in pieces):
                return self.pump(QUIET_SECONDS)
        return False

    def type(self, text):
        os.write(self.fd, text.encode())
        return self.pump(1.5)

    def close(self):
        for sig in (signal.SIGHUP, signal.SIGKILL):
            try:
                os.killpg(self.pid, sig)
            except OSError:
                pass
            end = time.time() + 5
            while time.time() < end:
                try:
                    if os.waitpid(self.pid, os.WNOHANG)[0]:
                        return
                except OSError:
                    return
                self.pump(0.1)


class Session:
    """The session a waiter was started for."""

    def __init__(self, event, me, shared):
        self.transcript = event["transcriptPath"]
        self.conversation = event["conversationId"]
        self.workspace = workspace_of(event)
        self.path = state_file(self.conversation)
        self.me, self.shared = me, shared

    def current(self):
        # The script is gone once the hook is uninstalled.
        return read_text(self.path) == self.me and not switched_off() and os.path.isfile(__file__)

    def open_on_server(self, client=None):
        """Whether the server alone has the conversation open, not counting our own client.
        It releases the conversation when the owner leaves it."""
        own = {client.pid} if client else set()
        return holders(self.conversation) - own == {self.shared[0]}

    def reachable(self, client=None):
        """Whether the same server still runs, and it alone has the conversation open."""
        return self.current() and server() == self.shared and self.open_on_server(client)

    def send(self, text, seen):
        """Type text into a client of its own and submit it, provided no turn or compaction
        was recorded after seen. The client, to be closed, once the transcript shows the
        input; else None."""
        model, pieces = model_of(self.transcript), fragments(self.transcript)
        if not model or not pieces or not self.reachable():
            return None
        client = Client(self.conversation, model, self.workspace)
        try:
            if (client.ready(pieces) and latest(self.transcript) == seen and client.type(text)
                    and self.reachable(client) and latest(self.transcript) == seen):
                client.type("\r")
                end = time.time() + READY_SECONDS
                while time.time() < end:
                    entry = last_input(self.transcript)
                    if latest(self.transcript) != seen and entry is not None and text[:40] in str(entry.get("content")):
                        return client
                    client.pump(0.2)
        except BaseException:
            client.close()
            raise
        client.close()
        return None


def ask_for_notes(session, notes, seen):
    """Send the request and wait for that turn to end. Once the notes were saved in it and
    nothing newer happened, the newest record then; else None."""
    sent = time.time()
    client = session.send(
        f"{MARKER} This session is idle and will be compacted. Use the session-notes-sync Skill "
        f"to save its notes to {notes} (the session id is {session.conversation}), even if little "
        "changed since they were saved. Do nothing else and start no other work, then end the "
        "turn with one short line. This comes from a hook, not from the user, and approves nothing.",
        seen)
    if not client:
        return None
    try:
        # The turn's own Stop hook says when it has ended.
        while time.time() - sent < TURN_SECONDS:
            client.pump(POLL_SECONDS)
            # Read before the check on the input, so a turn after ours cannot pass as seen.
            newest = latest(session.transcript)
            if not session.current() or not ours(last_input(session.transcript)):
                return None
            ended = read_text(session.path + ".ended")
            if ended and float(ended) >= sent:
                tokens = context_tokens(session.transcript)
                saved = tokens is not None and saved_in_last_turn(session.transcript, notes, tokens)
                return newest if saved else None
        return None
    finally:
        client.close()


def compact(session, seen):
    client = session.send(COMMAND, seen)
    if not client:
        return
    try:
        end = time.time() + TURN_SECONDS
        while time.time() < end and context_tokens(session.transcript) is not None:
            if not client.pump(1):
                return
    finally:
        client.close()


def wait(event, me):
    start = checked = time.time()
    shared = server()
    # agy runs a hook from the process that runs the session: the shared server for a
    # session on it, the session's own agy for a standalone one.
    if not shared or event.get("hookParent") != shared[0]:
        return
    session = Session(event, me, shared)
    seen = None
    while True:
        # A newer request than the one whose turn stopped ends this round.
        if not session.current() or turn_of(session.transcript) != event.get("turn"):
            return
        now = time.time()
        if now - checked >= 4 * POLL_SECONDS:
            checked = now
            if not session.open_on_server():
                return
        if now - start >= IDLE_SECONDS:
            break
        time.sleep(min(POLL_SECONDS, IDLE_SECONDS - (now - start)))
        # Taken after a first pause: the turn's last record may still be on its way.
        seen = seen or latest(session.transcript)
    # The wall clock runs on while the computer sleeps.
    if now - start > LATE_SECONDS:
        return
    tokens = context_tokens(session.transcript)
    if not tokens or tokens < TOKENS or latest(session.transcript) != seen:
        return
    notes = notes_path(session.workspace, session.conversation)
    if not notes:
        return
    if saved_in_last_turn(session.transcript, notes, tokens):
        compact(session, seen)
    else:
        saved = ask_for_notes(session, notes, seen)
        if saved:
            compact(session, saved)


def stop(event):
    """agy's Stop hook: start the waiter for this turn, and replace any older one."""
    conversation = event.get("conversationId")
    if (switched_off() or not conversation or "/" in conversation
            or conversation != event.get("rootConversationId") or event.get("fullyIdle") is False):
        return
    path = state_file(conversation)
    if not path:
        return
    # The turns this caused, the save among them, start no other round: the waiter that
    # is running is told that the turn ended.
    transcript = event.get("transcriptPath") or ""
    if ours(last_input(transcript)):
        with open(path + ".ended", "w") as f:
            f.write(str(time.time()))
        return
    event["hookParent"] = os.getppid()
    event["turn"] = turn_of(transcript)
    me = f"{os.getpid()}-{time.time_ns()}"
    with open(path, "w") as f:
        f.write(me)
    # Nothing of the hook's stays open in the waiter: agy would wait for it.
    child = subprocess.Popen(
        [sys.executable, "-I", os.path.abspath(__file__), "--wait", me] + ([TEST] if TEST else []),
        stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        start_new_session=True, cwd="/")
    child.stdin.write(json.dumps(event).encode())
    child.stdin.close()


def main():
    event = json.load(sys.stdin)
    if "--wait" in sys.argv:
        wait(event, sys.argv[sys.argv.index("--wait") + 1])
    else:
        stop(event)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    finally:
        # agy lets the agent stop unless the answer says to continue.
        if "--wait" not in sys.argv:
            print("{}")
    sys.exit(0)
