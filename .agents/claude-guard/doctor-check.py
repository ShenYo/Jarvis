#!/usr/bin/env python3
"""SessionStart hook: say in one line what `doctor.sh --quick` finds in ~/.Jarvis.

Silent when it finds nothing. Installed by apply-claude-guard.sh as
~/.claude/hooks/jarvis-doctor.py. It only reports: it exits 0 whatever happens,
and a checkout that is missing, a failure or a run over the time limit is said
in one line, so a setup that was not checked does not look like a healthy one.
"""
import json
import os
import signal
import subprocess
import time

LIMIT = 5.0  # seconds; the settings entry gives the whole hook 10
GRACE = 0.5  # seconds a stopped check gets to remove its temporary files


def one_line(data):
    """The first non-empty line of the bytes, without control characters."""
    for line in data.decode("utf-8", "replace").splitlines():
        line = "".join(c for c in line if c.isprintable()).strip()
        if line:
            return line
    return ""


def stop(run):
    """End the check's whole group: SIGTERM so that its traps run, then SIGKILL for what is left."""
    try:
        os.killpg(run.pid, signal.SIGTERM)
        end = time.monotonic() + GRACE
        while time.monotonic() < end:
            run.poll()  # reap the leader, or the group never looks empty
            os.killpg(run.pid, 0)  # raises once nothing is left
            time.sleep(0.02)
        os.killpg(run.pid, signal.SIGKILL)
    except OSError:
        pass
    run.communicate()


def check():
    """The line to say, or None."""
    home = os.path.expanduser("~")
    doctor = os.path.join(home, ".Jarvis", "scripts", "doctor.sh")
    if not os.path.isfile(doctor):
        return (f"doctor: {doctor} is missing, so the agent setup was not checked. Restore the "
                "Jarvis checkout at ~/.Jarvis, or remove Jarvis (docs/uninstall.md).")
    again = f"run: bash {doctor} --quick"
    run = subprocess.Popen(["bash", doctor, "--quick"], cwd=home, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, start_new_session=True)
    try:
        out, err = run.communicate(timeout=LIMIT)
    except subprocess.TimeoutExpired:
        # The whole group: a child left behind would keep the pipes, and the session, waiting.
        stop(run)
        return f"doctor: the quick check did not finish in {LIMIT:g} s, so the agent setup was not checked; {again}"
    line = one_line(out)
    if run.returncode == 0 and not line:
        return None
    if run.returncode in (1, 2) and line.startswith("doctor:"):
        return line
    why = one_line(err)
    return (f"doctor: the quick check failed (exit {run.returncode}{': ' + why if why else ''}), "
            f"so the agent setup was not checked; {again}")


def main():
    try:
        line = check()
    except Exception as exc:  # said, never raised: a session must start
        line = f"doctor: the quick check could not run ({type(exc).__name__}), so the agent setup was not checked."
    if line:
        print(json.dumps({"systemMessage": line, "hookSpecificOutput": {
            "hookEventName": "SessionStart", "additionalContext": line}}))


if __name__ == "__main__":
    main()
