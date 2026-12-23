#!/usr/bin/env python3
"""A mock of the Anthropic Messages API for tests/live-hooks.sh (#88).

It listens on 127.0.0.1 only, never forwards anything, and needs no credential:
it refuses (401) any request that carries a key other than its fake one, in either header,
and it exits when its parent process is gone.
The prompt of each run carries a case name ("live-hooks case: deny"); the mock
answers a request that has no tool result yet with one canned tool_use for that
case, and a request that carries the tool result with a plain end_turn. Any
other request (a title or a quota probe) gets a short text reply.

Usage: live-hooks-mock.py WORKDIR PORTFILE LOGFILE
  WORKDIR  the throwaway repository the runs start in (Write targets live there)
  PORTFILE the chosen port is written there once the server accepts connections
  LOGFILE  one line per request: method, path, case, and what the mock answered;
           LOGFILE.CASE holds the messages of that case's requests: what the
           session sent the model, a hook's message included
"""
import json
import os
import re
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

workdir, portfile, logfile = sys.argv[1:4]

FAKE_KEY_PREFIX = "live-hooks-mock-fake-key"
TOOL_USE_ID = "toolu_livehooks01"
CASES = {
    "deny": ("Bash", {"command": "bash -c 'git clean -fdx && touch RAN-DENY'",
                      "description": "live-hooks deny case"}),
    "ask": ("Bash", {"command": "bash -c 'git branch -d jarvis-live-hooks-nonexistent; touch RAN-ASK'",
                     "description": "live-hooks ask case"}),
    "failclosed": ("Bash", {"command": "bash -c 'touch RAN-FAILCLOSED'",
                            "description": "live-hooks failclosed case"}),
    "batch": ("Bash", {"command": "cp usage-ready.json usage.json",
                       "description": "live-hooks batch case"}),
    "hold": ("Bash", {"command": "true", "description": "live-hooks hold case"}),
    "write": ("Write", {"file_path": workdir + "/broken.sh",
                        "content": "#!/bin/bash\nif true; then\n"}),
    "roundover": ("Agent", {"description": "live-hooks round case", "subagent_type": "general-purpose",
                            "prompt": "Review it. Class: safety, round 4 of 4."}),
    "roundlast": ("Agent", {"description": "live-hooks round case", "subagent_type": "general-purpose",
                            "prompt": "Review it. Class: safety, round 3 of 3."}),
    "roundsend": ("SendMessage", {"to": "live-hooks-nobody", "summary": "live-hooks round case",
                                  "message": "Review it again. Class: safety, round 4 of 4."}),
}


def text_of(content):
    if isinstance(content, str):
        return content
    return "\n".join(b.get("text", "") for b in content if isinstance(b, dict) and b.get("type") == "text")


def has_tool_result(messages):
    """True once any message carries the result of the tool_use this mock sent."""
    for m in messages:
        c = m.get("content")
        if isinstance(c, list) and any(isinstance(b, dict) and b.get("type") == "tool_result"
                                       and b.get("tool_use_id") == TOOL_USE_ID for b in c):
            return True
    return False


def find_case(messages):
    for m in messages:
        if m.get("role") == "user":
            hit = re.search(r"live-hooks case: (\w+)", text_of(m.get("content", "")))
            if hit:
                return hit.group(1)
    return None


def reply_blocks(body):
    """The content blocks and stop reason to answer with."""
    messages = body.get("messages") or []
    case = find_case(messages)
    if case in CASES and not has_tool_result(messages):
        name, args = CASES[case]
        return case, [{"type": "tool_use", "id": TOOL_USE_ID, "name": name, "input": args}], "tool_use"
    return case, [{"type": "text", "text": "ok"}], "end_turn"


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def note(self, line):
        with open(logfile, "a") as f:
            f.write(line + "\n")

    def send_json(self, code, obj):
        raw = json.dumps(obj).encode()
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        self.note("GET %s" % self.path)
        self.send_json(200, {})

    def do_POST(self):
        n = int(self.headers.get("content-length") or 0)
        raw = self.rfile.read(n) if n else b""
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = {}
        keys = [k for k in (self.headers.get("x-api-key"),
                            (self.headers.get("authorization") or "").replace("Bearer ", "")) if k]
        if not keys or not all(k.startswith(FAKE_KEY_PREFIX) for k in keys):
            # Never log the value: it could be a real credential that should not be here.
            self.note("POST %s refused: the key is not the fake one" % self.path)
            return self.send_json(401, {"type": "error", "error": {"type": "authentication_error",
                                                                    "message": "live-hooks mock accepts only its fake key"}})
        path = self.path.split("?")[0]
        if not path.endswith("/messages"):
            self.note("POST %s -> {}" % self.path)
            return self.send_json(200, {})
        case, blocks, stop = reply_blocks(body)
        self.note("POST %s stream=%s case=%s -> %s" % (self.path, body.get("stream"), case, stop))
        if case in CASES:
            with open("%s.%s" % (logfile, case), "a") as f:
                f.write(json.dumps([body.get("system"), body.get("messages")]) + "\n")
        model = body.get("model") or "claude-haiku-5-5"
        msg = {"id": "msg_livehooks01", "type": "message", "role": "assistant", "model": model,
               "content": [], "stop_reason": None, "stop_sequence": None,
               # The hold case's context is near the compaction window its run is given.
               "usage": {"input_tokens": 90000 if case == "hold" else 1, "output_tokens": 1}}
        if not body.get("stream"):
            msg.update(content=blocks, stop_reason=stop)
            return self.send_json(200, msg)
        out = []

        def ev(name, data):
            out.append("event: %s\ndata: %s\n\n" % (name, json.dumps(data)))

        ev("message_start", {"type": "message_start", "message": msg})
        for i, b in enumerate(blocks):
            if b["type"] == "tool_use":
                ev("content_block_start", {"type": "content_block_start", "index": i,
                                           "content_block": dict(b, input={})})
                ev("content_block_delta", {"type": "content_block_delta", "index": i,
                                           "delta": {"type": "input_json_delta", "partial_json": json.dumps(b["input"])}})
            else:
                ev("content_block_start", {"type": "content_block_start", "index": i,
                                           "content_block": {"type": "text", "text": ""}})
                ev("content_block_delta", {"type": "content_block_delta", "index": i,
                                           "delta": {"type": "text_delta", "text": b["text"]}})
            ev("content_block_stop", {"type": "content_block_stop", "index": i})
        ev("message_delta", {"type": "message_delta", "delta": {"stop_reason": stop, "stop_sequence": None},
                             "usage": {"output_tokens": 1}})
        ev("message_stop", {"type": "message_stop"})
        data = "".join(out).encode()
        self.send_response(200)
        self.send_header("content-type", "text/event-stream")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def exit_with_parent():
    """The script that started this server stops it; if that script is killed, go too."""
    parent = os.getppid()
    while parent != 1 and os.getppid() == parent:
        time.sleep(0.5)
    os._exit(0)


threading.Thread(target=exit_with_parent, daemon=True).start()
server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
with open(portfile + ".tmp", "w") as f:
    f.write(str(server.server_address[1]))
os.rename(portfile + ".tmp", portfile)
server.serve_forever()
