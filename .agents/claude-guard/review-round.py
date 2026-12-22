#!/usr/bin/env python3
"""Put the round check in front of the agent when it dispatches a review round.

scripts/apply-claude-guard.sh installs this as ~/.claude/hooks/jarvis-review-round.py
and registers it for PreToolUse on Agent and SendMessage. It reads the text the tool
sends for the reviewer brief's line `Class: <safety|rules|code>, round <n> of <max>`:

  the last round the class allows  let it through, with the round check as context;
  a round over that limit          deny, unless the text answers the three questions
                                   and names the owner's approval (LINES);
  anything else                    say nothing.

The rule and the form of those four lines are docs/dispatch/review-loop.md, "How many
rounds". The hook proves the lines were written, not that the judgment is right, and
it sees nothing in a text that leaves the Class line out. It only advises otherwise:
on malformed input or its own error it prints nothing and exits 0.
"""
import json
import re
import sys

LIMITS = {"safety": 3, "rules": 2, "code": 3}
# The <max> written in the text is not read: "round 4 of 4" is over a limit of 3.
CLASS_LINE = re.compile(r"Class:\s*(safety|rules|code)\s*,\s*round\s+(\d{1,4})\s+of\s+\d", re.I)
TEXT_FIELD = {"Agent": "prompt", "SendMessage": "message"}
LINES = (
    ("Round check 1", "what harm could remain that the fix's checks do not cover, and can ordinary use reach it"),
    ("Round check 2", "how large is the fix, and does each part have a check that fails without it"),
    ("Round check 3", "does the fix change behaviour beyond the reported problem"),
    ("Owner approval", "the owner's words approving this round"),
)


def answered(text, label):
    """True when a line `label: ...` says something besides an unfilled <placeholder>."""
    values = re.findall(r"^[ \t>*-]*%s[ \t*]*:(.*)$" % label, text, re.M | re.I)
    return any(re.search(r"[^\W_]", re.sub(r"<[^<>]*>", "", value)) for value in values)


def judge(text):
    """The hookSpecificOutput fields for this text, or None to say nothing."""
    rounds = [(int(n) - LIMITS[cls.lower()], int(n), cls.lower()) for cls, n in CLASS_LINE.findall(text)]
    if not rounds:
        return None
    over, number, cls = max(rounds)
    if over < 0:
        return None
    if over == 0:
        return {"additionalContext": (
            "Round check: round %d is the last a %s PR gets (review-loop.md, \"How many rounds\"). "
            "If it ends with a blocker: finish and prove the fix, then answer these and show the answers "
            "when you ask the owner for another round.\n%s\n"
            "Recommend closing, unless ordinary use can reach serious harm or the fix changes behaviour "
            "well beyond the reported problem. For a blocker you declined, answer question 1 for the "
            "blocker itself; 2 and 3 do not apply."
            % (number, cls, "\n".join("%d. %s?" % (i, q.capitalize()) for i, (_, q) in enumerate(LINES[:3], 1))))}
    missing = ["%s: <%s>" % (label, hint) for label, hint in LINES if not answered(text, label)]
    if not missing:
        return None
    return {"permissionDecision": "deny", "permissionDecisionReason": (
        "Round check: round %d is over the limit of %d for a %s PR; the limit comes from the class, "
        "not from the \"of <max>\" in the text. Nothing was sent. Show the owner the three answers and "
        "ask first (review-loop.md, \"How many rounds\"). Once the owner approves, send this again with "
        "these added, each answered on its own line:\n%s" % (number, LIMITS[cls], cls, "\n".join(missing)))}


def main():
    event = json.load(sys.stdin)
    text = event["tool_input"][TEXT_FIELD[event["tool_name"]]]
    verdict = judge(text)
    if verdict:
        print(json.dumps({"hookSpecificOutput": dict(verdict, hookEventName="PreToolUse")}))


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
    sys.exit(0)
