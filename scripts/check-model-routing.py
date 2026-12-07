#!/usr/bin/env python3
"""Check the model-routing table against what each CLI offers today.

Usage: scripts/check-model-routing.py [--live] [ROUTING_MD]

Run by hand when a vendor ships or retires a model. Reads the table between
the routing-table markers in ROUTING_MD (default
docs/dispatch/model-routing.md) and prints one status per row:
  - Codex: the model is in `codex debug models`; hidden or Legacy warns; with
    --live it must also answer a one-word prompt.
  - agy: the model is in `agy models`; Orchestrator cells fail (section 4).
  - Claude Code: with --live, the alias answers a one-word prompt; without,
    UNVERIFIED.
A cell marked TODO that the CLI does not offer is UNVERIFIED, not FAIL,
unless it is an agy Orchestrator, which always fails. A
tier missing from the table, a tier listed twice, a short row and an unknown
column fail. A Claude Code or Codex CLI older than npm's
newest warns.
Exit 1 when any row FAILs, so exit 1 means the table needs an edit; WARN and
UNVERIFIED do not fail.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TIERS = ("fast", "default", "strong", "escalation")
args = [a for a in sys.argv[1:] if not a.startswith("--")]
LIVE = "--live" in sys.argv
ROUTING = Path(args[0]) if args else REPO / "docs" / "dispatch" / "model-routing.md"
PROMPT = "Reply with the single word OK."

results = []  # (status, subject, detail)


def report(status, subject, detail=""):
    results.append((status, subject, detail))


def run(cmd, timeout=60):
    """Return (exit code, stdout, stderr); exit code None if it could not run."""
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                           cwd=os.environ.get("TMPDIR", "/tmp"), stdin=subprocess.DEVNULL)
        return p.returncode, p.stdout, p.stderr
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, "", str(e)


def parse_table(path):
    """Return {cli: {tier: (model or None, todo)}} from the marked table."""
    text = path.read_text()
    m = re.search(r"<!-- routing-table:begin -->(.*?)<!-- routing-table:end -->", text, re.S)
    if not m:
        sys.exit(f"no routing-table markers in {path}")
    rows = [r for r in m.group(1).strip().splitlines() if r.startswith("|")]
    header = [c.strip() for c in rows[0].strip("|").split("|")]
    for cli in header[1:]:
        if cli not in CHECKS:
            report("FAIL", "table", f"unknown column {cli!r}; expected {', '.join(CHECKS)}")
    table = {cli: {} for cli in header[1:]}
    for row in rows[1:]:
        cells = [c.strip() for c in row.strip("|").split("|")]
        if set(cells[0]) <= set("-: "):
            continue  # the separator row
        tier = cells[0].strip("`")
        if len(cells) != len(header):
            report("FAIL", "table", f"row {tier!r} has {len(cells)} cells, the header {len(header)}")
        if any(tier in rows_ for rows_ in table.values()):
            report("FAIL", "table", f"tier {tier!r} appears twice")
            continue
        for cli, cell in zip(header[1:], cells[1:]):
            ids = re.findall(r"`([^`]+)`", cell)
            table[cli][tier] = (ids[0] if ids else None, "TODO" in cell)
    return table


def unoffered(cli, tier, model, todo, offered):
    if todo:
        report("UNVERIFIED", f"{cli} {tier}", f"{model}: TODO, not offered here ({offered})")
    else:
        report("FAIL", f"{cli} {tier}", f"{model} not offered ({offered})")


def live_probe(cmd):
    code, out, err = run(cmd, timeout=180)
    return code == 0 and "OK" in out, (out.strip() or err.strip())[-120:]


def check_codex(models):
    code, out, err = run(["codex", "debug", "models"])
    try:
        catalog = json.loads(out)["models"]
    except (ValueError, KeyError, TypeError):
        report("UNVERIFIED", "codex", f"could not read `codex debug models`: {(err or out).strip()[:200]}")
        return
    by_slug = {m["slug"]: m for m in catalog}
    for tier, (model, todo) in models.items():
        m = by_slug.get(model)
        if not m:
            unoffered("codex", tier, model, todo, ", ".join(by_slug))
            continue
        if LIVE:
            ok, detail = live_probe(["codex", "exec", "--ephemeral", "--skip-git-repo-check", "-m", model,
                                     "-c", "model_reasoning_effort=low", PROMPT])
            if not ok:
                report("FAIL", f"codex {tier}", f"{model} did not answer: {detail}")
                continue
        stale = m.get("visibility") != "list" or "legacy" in (m.get("description") or "").lower()
        if stale:
            report("WARN", f"codex {tier}", f"{model}: {m.get('visibility')}, {m.get('description')}")
        else:
            report("PASS", f"codex {tier}", model)


def check_agy(models):
    remaining = {}
    for tier, (model, todo) in models.items():
        if "orchestrator" in model.lower():
            report("FAIL", f"agy {tier}",
                   f"{model}: Orchestrator is forbidden (model-routing.md section 4)")
        else:
            remaining[tier] = (model, todo)
    if not remaining:
        return
    code, out, err = run(["agy", "models"])
    offered = set()
    for line in out.splitlines():
        offered.update(part.strip() for part in line.split("\t") if part.strip())
    if code != 0 or not offered:
        report("UNVERIFIED", "agy", f"could not read `agy models`: {(err or out).strip()[:200]}")
        return
    for tier, (model, todo) in remaining.items():
        if model in offered:
            report("PASS", f"agy {tier}", model)
        else:
            unoffered("agy", tier, model, todo, "see `agy models`")


def check_claude(models):
    for tier, (model, todo) in models.items():
        if not LIVE:
            report("UNVERIFIED", f"claude {tier}", f"{model}: run with --live to probe")
            continue
        ok, detail = live_probe(["claude", "-p", "--model", model, PROMPT])
        if ok:
            report("PASS", f"claude {tier}", model)
        else:
            unoffered("claude", tier, model, todo, detail)


def version_of(cmd):
    code, out, err = run(cmd)
    m = re.search(r"\d+\.\d+\.\d+", out)
    return m.group(0) if m else None


def check_versions():
    for name, local_cmd, npm_pkg in [
        ("claude", ["claude", "--version"], "@anthropic-ai/claude-code"),
        ("codex", ["codex", "--version"], "@openai/codex"),
    ]:
        local = version_of(local_cmd)
        latest = version_of(["npm", "view", npm_pkg, "version"])
        if not local or not latest:
            report("UNVERIFIED", f"{name} version", f"local={local} latest={latest}")
        elif tuple(map(int, local.split("."))) < tuple(map(int, latest.split("."))):
            report("WARN", f"{name} version", f"{local} < {latest}; upgrade, then re-run")
        else:
            report("PASS", f"{name} version", local)


CHECKS = {"Claude Code": check_claude, "Codex CLI": check_codex, "agy": check_agy}


def main():
    table = parse_table(ROUTING)
    check_versions()
    for cli, check in CHECKS.items():
        rows = table.get(cli, {})
        for tier in TIERS:
            if tier not in rows or rows[tier][0] is None:
                report("FAIL", f"{cli} {tier}", "no model in the table")
        present = {t: v for t, v in rows.items() if v[0] is not None}
        if present:
            check(present)
    for status, subject, detail in results:
        print(f"{status:<11} {subject:<22} {detail}")
    sys.exit(1 if any(s == "FAIL" for s, _, _ in results) else 0)


main()
