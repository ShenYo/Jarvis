#!/usr/bin/env python3
"""Put the round check in front of the agent when it dispatches a review round.

scripts/apply-claude-guard.sh installs this as ~/.claude/hooks/jarvis-review-round.py
and registers it for PreToolUse on Agent and SendMessage. It reads the text the tool
sends for a review class (CLASS: `Class: safety`, "class is `rules`") with a round
number close to it, in either order:

  the last round the class allows  let it through, with the round check as context;
  a round over that limit          deny, unless the text answers the three questions
                                   and names the owner's approval (LINES);
  anything else                    say nothing.

Which round counts: the last `class <name>, round <n>` in the text, which is the
brief's own line (the template puts it after any pasted criteria); without one, the
first round number, since a dispatch names its own round before the earlier ones.

The rule and the form of those four lines are docs/dispatch/review-loop.md, "How many
rounds". The hook proves the lines were written, not that the judgment is right, and
it sees nothing in a text that names no class. It only advises otherwise: on
malformed input or its own error it prints nothing and exits 0.
"""
import json
import re
import sys

LIMITS = {"safety": 3, "rules": 2, "code": 3}
CLASS = r"\bclass\b(?:\s+(?:is|claimed(?:\s+as)?))?[\s*`:()\[\]]*(safety|rules|code)\b"
# The <max> of "round <n> of <max>" is not read: "round 4 of 4" is over a limit of 3.
ROUND = r"\bround\b[\s*`#:]*(\d{1,4})\b"
# The comma is required: "(class safety)" and a next sentence "Round 3 fixes ..." are two things.
OWN_LINE = CLASS + r"[*`]*,[\s*`]*" + ROUND
NEAR = 100  # characters between a class and a round number that belong together
TEXT_FIELD = {"Agent": "prompt", "SendMessage": "message"}
LINES = (
    ("Round check 1", "what harm could remain that the fix's checks do not cover, and can ordinary use reach it"),
    ("Round check 2", "how large is the fix, and does each part have a check that fails without it"),
    ("Round check 3", "does the fix change behaviour beyond the reported problem"),
    ("Owner approval", "the owner's words approving this round"),
)


def answered(text, label):
    """True when a line `label: ...` says something, not a placeholder or "not yet"."""
    for value in re.findall(r"^[ \t>*-]*%s[ \t*]*:(.*)$" % label, text, re.M | re.I):
        rest = re.sub(r"<[^<>]*>", "", value).strip(" \t\r*_`\"'.,;")
        # A "<" left in front is a placeholder that closes on a later line.
        if rest.startswith("<") or not re.search(r"[^\W_]", rest):
            continue
        if re.fullmatch(r"\[[^\]]*\]|todo|tbd|n/a", rest, re.I):
            continue
        if label == "Owner approval" and re.match(
                r"(pending|not|none|no(?! (?:problem|objection))|todo|tbd|n/a)\b", rest, re.I):
            continue
        return True
    return False


def dispatched(text):
    """(class, round number, the match the round was read from), or None."""
    rounds = list(re.finditer(ROUND, text, re.I))
    near = [c for c in re.finditer(CLASS, text, re.I)
            if any(max(c.start() - r.end(), r.start() - c.end()) <= NEAR for r in rounds)]
    if not near:
        return None
    own = list(re.finditer(OWN_LINE, text, re.I))
    if own:
        return own[-1].group(1).lower(), int(own[-1].group(2)), own[-1]
    return near[0].group(1).lower(), int(rounds[0].group(1)), rounds[0]


def quoted(text, match):
    """The part of the line the round number was read from."""
    start = text.rfind("\n", 0, match.start()) + 1
    end = text.find("\n", match.end())
    end = len(text) if end < 0 else end
    return text[max(start, match.start() - 60):min(end, match.end() + 60)].strip()


def judge(text):
    """The hookSpecificOutput fields for this text, or None to say nothing."""
    found = dispatched(text)
    if not found:
        return None
    cls, number, match = found
    over = number - LIMITS[cls]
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
        "these added, each answered on its own line:\n%s\n"
        "Read from: \"%s\". If this text does not dispatch a review round, reword the quoted line and "
        "send it again." % (number, LIMITS[cls], cls, "\n".join(missing), quoted(text, match)))}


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
