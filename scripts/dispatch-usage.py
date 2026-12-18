#!/usr/bin/env python3
"""Total the tokens a Claude Code session and its sub-agents used, by billing class.

Usage: scripts/dispatch-usage.py [--agent ID]... TRANSCRIPT...

TRANSCRIPT is a Claude Code session transcript, <session id>.jsonl under
~/.claude/projects/<project>/: the Commander's session, or a headless
`claude -p` run's. It gives one row for the session itself (its main thread)
and one for each sub-agent in the <session id>/subagents/ directory beside it.
With --agent, only the sub-agents named are shown, each with the sub-agents it
started itself, so the rows add up to what that dispatch cost; an Agent tool
result gives the ID as `agentId`, and a leading "agent-" is accepted.

Each row counts the API requests and the tokens in each billing class: uncached
input, cache writes (5-minute and 1-hour), cache reads, and output, which
includes thinking. A request written to the transcript in several entries is
counted once, from its last entry. Run it after the sub-agent has finished: a
running one is counted only as far as its transcript goes.

Prints a Markdown table for docs/temp/dispatch/<id>/usage.md. Exit 1 when a
transcript or an --agent cannot be found, 2 on bad usage.
"""
import json
import re
import sys
from pathlib import Path

CLASSES = ("input", "cache_write_5m", "cache_write_1h", "cache_read", "output")
HEADER = ("Run", "Model", "Requests", "Input", "Cache write 5m", "Cache write 1h",
          "Cache read", "Output")
UNPLAIN = re.compile(r"[^\w .,:/()'@#+-]")


def plain(text):
    """text without anything that would break a table cell or add markup."""
    return UNPLAIN.sub("?", str(text))[:80]


def entries(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            try:
                entry = json.loads(line)
            except ValueError:
                continue
            if isinstance(entry, dict):
                yield entry


def usage(path, main_thread):
    """(models, per-class totals, requests) for one transcript.

    main_thread leaves out sidechain entries, which belong to sub-agents.
    """
    last = {}
    for entry in entries(path):
        if entry.get("type") != "assistant" or (main_thread and entry.get("isSidechain")):
            continue
        message = entry.get("message") or {}
        if not isinstance(message.get("usage"), dict) or message.get("model") == "<synthetic>":
            continue
        last[message.get("id") or id(entry)] = message
    totals = dict.fromkeys(CLASSES, 0)
    models = []
    for message in last.values():
        u = message["usage"]
        split = u.get("cache_creation") if isinstance(u.get("cache_creation"), dict) else None
        totals["input"] += u.get("input_tokens") or 0
        if split is not None:
            totals["cache_write_5m"] += split.get("ephemeral_5m_input_tokens") or 0
            totals["cache_write_1h"] += split.get("ephemeral_1h_input_tokens") or 0
        else:  # no breakdown: Claude Code's default lifetime is 5 minutes
            totals["cache_write_5m"] += u.get("cache_creation_input_tokens") or 0
        totals["cache_read"] += u.get("cache_read_input_tokens") or 0
        totals["output"] += u.get("output_tokens") or 0
        model = message.get("model")
        if model and model not in models:
            models.append(model)
    return models, totals, len(last)


def descriptions(path):
    """agentId -> the description the Agent tool call gave it."""
    found = {}
    for entry in entries(path):
        result = entry.get("toolUseResult")
        if isinstance(result, dict) and result.get("agentId") and result.get("description"):
            found[str(result["agentId"])] = result["description"]
    return found


def meta(path):
    """The sub-agent's <name>.meta.json, or {} without a readable one."""
    try:
        data = json.loads(path.with_suffix(".meta.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def lineage(agent, metas):
    """agent, then the sub-agent that started it, and so on up."""
    seen = []
    while agent and agent not in seen:
        seen.append(agent)
        agent = metas.get(agent, {}).get("parentAgentId")
    return seen


def row(name, path, main_thread):
    models, totals, requests = usage(path, main_thread)
    return [name, ", ".join(models) or "-", requests] + [totals[c] for c in CLASSES]


def main(argv):
    wanted, paths, i = [], [], 0
    while i < len(argv):
        if argv[i] == "--agent" and i + 1 < len(argv):
            wanted.append(argv[i + 1].removeprefix("agent-"))
            i += 2
        elif argv[i].startswith("-"):
            print(__doc__.strip().splitlines()[2], file=sys.stderr)
            return 2
        else:
            paths.append(Path(argv[i]))
            i += 1
    if not paths:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    rows, missing = [], []
    for path in paths:
        if not path.is_file():
            missing.append(f"no transcript at {path}")
            continue
        if not wanted:
            rows.append(row(f"main {path.stem}", path, True))
        subagents = path.with_suffix("") / "subagents"
        names = descriptions(path)
        found = sorted(subagents.glob("agent-*.jsonl")) if subagents.is_dir() else []
        metas = {sub.stem.removeprefix("agent-"): meta(sub) for sub in found}
        for sub in found:
            agent = sub.stem.removeprefix("agent-")
            if wanted and not set(wanted) & set(lineage(agent, metas)):
                continue
            # A nested sub-agent's description is in its metadata only.
            name = names.get(agent) or metas[agent].get("description")
            label = f"agent {agent}" + (f" ({name})" if name else "")
            rows.append(row(label, sub, False))
    shown = {r[0].split(" ")[1] for r in rows}
    missing += [f"no sub-agent {a} under the transcripts given" for a in wanted if a not in shown]
    if rows:
        total = ["total", "-"] + [sum(r[k] for r in rows) for k in range(2, len(HEADER))]
        print("| " + " | ".join(HEADER) + " |")
        print("|" + " --- |" * len(HEADER))
        for r in rows + ([total] if len(rows) > 1 else []):
            print("| " + " | ".join(plain(c) if isinstance(c, str) else f"{c:,}" for c in r) + " |")
    for problem in missing:
        print(problem, file=sys.stderr)
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
