#!/usr/bin/env python3
"""Check the model-routing table against what each CLI offers today.

Usage: scripts/check-model-routing.py [--live] [ROUTING_MD]

Run by hand when a vendor ships or retires a model. Reads the table between
the routing-table markers in ROUTING_MD (default
docs/dispatch/model-routing.md) and checks:
  - Codex: every model is in `codex debug models`; hidden or Legacy warns;
    with --live it must answer.
  - agy: every model is in the list agy prints for an unknown --model.
  - Claude Code: with --live, every alias answers a one-line prompt.
  - Each CLI's version against the newest published one.
Exit 0 when nothing FAILs; 1 otherwise. WARN and UNVERIFIED do not fail.
"""
import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
args = [a for a in sys.argv[1:] if not a.startswith("--")]
LIVE = "--live" in sys.argv
ROUTING = Path(args[0]) if args else REPO / "docs" / "dispatch" / "model-routing.md"

results = []  # (status, subject, detail)


def report(status, subject, detail=""):
    results.append((status, subject, detail))


def run(cmd, timeout=60):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                           cwd=os.environ.get("TMPDIR", "/tmp"))
        return p.returncode, p.stdout + p.stderr
    except (OSError, subprocess.TimeoutExpired) as e:
        return None, str(e)


def parse_table(path):
    text = path.read_text()
    m = re.search(r"<!-- routing-table:begin -->(.*?)<!-- routing-table:end -->", text, re.S)
    if not m:
        sys.exit(f"no routing-table markers in {path}")
    rows = [r for r in m.group(1).strip().splitlines() if r.startswith("|")]
    header = [c.strip() for c in rows[0].strip("|").split("|")]
    table = {}
    for row in rows[2:]:
        cells = [c.strip() for c in row.strip("|").split("|")]
        tier = cells[0].strip("`")
        for cli, cell in zip(header[1:], cells[1:]):
            ids = re.findall(r"`([^`]+)`", cell)
            table.setdefault(cli, {})[tier] = ids[0] if ids else cell
    return table


def check_codex(models):
    code, out = run(["codex", "debug", "models"])
    try:
        cat = json.loads(out[out.index("{"):])
    except ValueError:
        report("UNVERIFIED", "codex", f"could not read the model catalog: {out.strip()[:200]}")
        return
    by_slug = {m["slug"]: m for m in cat.get("models", [])}
    for tier, model in models.items():
        if model in ("TODO", "\u2014"):
            continue
        m = by_slug.get(model)
        if not m:
            report("FAIL", f"codex {tier}", f"{model} not in catalog ({', '.join(by_slug)})")
            continue
        if m.get("visibility") != "list" or "legacy" in (m.get("description") or "").lower():
            report("WARN", f"codex {tier}", f"{model}: {m.get('visibility')}, {m.get('description')}")
        if LIVE:
            code, out = run(["codex", "exec", "--ephemeral", "--skip-git-repo-check", "-m", model,
                             "-c", "model_reasoning_effort=low", "Reply with the single word OK."], timeout=180)
            ok = code == 0 and "ERROR" not in out
            report("PASS" if ok else "FAIL", f"codex {tier} live", f"{model}: {out.strip().splitlines()[-1][:120] if out.strip() else ''}")
        elif m.get("visibility") == "list":
            report("PASS", f"codex {tier}", model)


def check_agy(models):
    code, out = run(["agy", "--model", "no-such-model-probe", "--print-timeout", "30s", "-p=ok"])
    if "Available models:" not in out:
        report("UNVERIFIED", "agy", f"could not read the model list: {out.strip()[:200]}")
        return
    offered = {l.strip() for l in out.split("Available models:", 1)[1].splitlines() if l.strip()}
    for tier, model in models.items():
        if model in ("TODO", "—"):
            continue
        report("PASS" if model in offered else "FAIL", f"agy {tier}",
               model if model in offered else f"{model} not offered")


def check_claude(models):
    for tier, model in models.items():
        if model in ("TODO", "\u2014"):
            continue
        if not LIVE:
            report("UNVERIFIED", f"claude {tier}", f"{model}: run with --live to probe")
            continue
        code, out = run(["claude", "-p", "--model", model, "Reply with the single word OK."], timeout=120)
        report("PASS" if code == 0 and "OK" in out else "FAIL", f"claude {tier}", f"{model}: {out.strip()[:120]}")


def version_of(cmd):
    code, out = run(cmd)
    m = re.search(r"\d+\.\d+\.\d+", out or "")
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
            report("FAIL", f"{name} version", f"{local} < {latest}; upgrade, then re-run")
        else:
            report("PASS", f"{name} version", local)
    report("UNVERIFIED", "agy version", f"{version_of(['agy', '--version'])}: no published-version source yet")


def main():
    table = parse_table(ROUTING)
    check_versions()
    check_codex(table.get("Codex CLI", {}))
    check_agy(table.get("agy", {}))
    check_claude(table.get("Claude Code", {}))
    for status, subject, detail in results:
        print(f"{status:<11} {subject:<22} {detail}")
    sys.exit(1 if any(s == "FAIL" for s, _, _ in results) else 0)


main()
