#!/usr/bin/env python3
"""Try one list of commands on the Jarvis guard and on Friday's guards.

The cases are in guard-corpus.jsonl, one JSON object per line:

  id        unique name
  command   the command a PreToolUse event would carry; no case is ever run.
            "{tmp}" stands for the run's temporary directory, "{home}" for this user's
              real home directory.
  jarvis    allow | block | ask | instruction-only
  friday    allow | block | instruction-only
  reason    required when jarvis and friday differ
  cwd       optional: feature (default), subdir, main, scratch
  repeat    optional: the command is repeated this many times, "{n}" counting
  require_identity
            optional: true turns on Jarvis's agent-identity switch

"instruction-only" means written rules cover the command and the guard lets it
through. It is checked like "allow": a guard that starts to block it fails the
run, and the case is updated.

  guard-corpus.py jarvis               Claude Code mode, then --codex
  guard-corpus.py friday CHECKOUT TAG  Friday's hooks at TAG of a local clone
  guard-corpus.py table [--check]      write, or check, the differences table
"""
import argparse
import io
import json
import os
import pwd
import re
import signal
import subprocess
import sys
import tarfile
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
CASES = REPO / "tests" / "guard-corpus.jsonl"
HOOK = REPO / ".agents" / "claude-guard" / "bash-guard.py"
TABLE = REPO / "docs" / "guard-differences.md"

REQUIRED = ("id", "command", "jarvis", "friday")
OPTIONAL = ("reason", "cwd", "repeat", "require_identity")
OUTCOMES = {
    "jarvis": ("allow", "block", "ask", "instruction-only"),
    "friday": ("allow", "block", "instruction-only"),
}
CWDS = ("feature", "subdir", "main", "scratch")
# The release the table's Friday column records.
FRIDAY_RELEASE = "v1.10.0"
# What the Jarvis hook says when it refuses because it could not read something, not because a rule
# matched.
NOT_JUDGED = (
    "The guard cannot be sure what zsh will run here",  # every refusal is a doubt
    "the guard did not finish in time",
    "the guard failed (",
)
AUTO_MERGE_CLAUSE = r"gh pr merge --auto/--disable-auto is refused: .*? written with the file tool"
# How the table says where a case runs; the feature branch is the unmarked one.
WHERE = {"subdir": "in a subdirectory", "main": "on main", "scratch": "on main, scratch remote"}
FRIDAY_HOOKS = ("guard-collaborative-git.sh", "guard-protected-paths.sh")


class Invalid(Exception):
    pass


def unique_keys(pairs):
    keys = [k for k, _ in pairs]
    twice = sorted({k for k in keys if keys.count(k) > 1})
    if twice:
        raise Invalid("field written twice: " + ", ".join(twice))
    return dict(pairs)


def check_case(case):
    missing = [f for f in REQUIRED if f not in case]
    if missing:
        raise Invalid("missing field: " + ", ".join(missing))
    unknown = [f for f in case if f not in REQUIRED + OPTIONAL]
    if unknown:
        raise Invalid("unknown field: " + ", ".join(unknown))
    for field in ("id", "command", "reason"):
        if field in case and not (isinstance(case[field], str) and case[field].strip()):
            raise Invalid(f"{field} must be a non-empty string")
    for guard, allowed in OUTCOMES.items():
        if case[guard] not in allowed:
            raise Invalid(f"{guard} must be one of {', '.join(allowed)}")
    if case.get("cwd", "feature") not in CWDS:
        raise Invalid("cwd must be one of " + ", ".join(CWDS))
    if "repeat" in case and not (type(case["repeat"]) is int and case["repeat"] > 1):
        raise Invalid("repeat must be a whole number above 1")
    if "require_identity" in case and case["require_identity"] is not True:
        raise Invalid("require_identity is true or left out")
    if case["jarvis"] != case["friday"] and "reason" not in case:
        raise Invalid("the outcomes differ and no reason is given")


def load(path):
    cases, seen, errors = [], set(), []
    for number, line in enumerate(Path(path).read_text(encoding="utf-8").splitlines(), 1):
        if not line.strip():
            continue
        name = f"line {number}"
        try:
            case = json.loads(line, object_pairs_hook=unique_keys)
            if not isinstance(case, dict):
                raise Invalid("not an object")
            name = f"case {case.get('id', name)}"
            check_case(case)
            if case["id"] in seen:
                raise Invalid("this id is used twice")
            seen.add(case["id"])
            cases.append(case)
        except (Invalid, ValueError) as error:
            errors.append(f"{name}: {error}")
    if not cases and not errors:
        errors.append(f"{path} holds no case")
    if errors:
        raise Invalid("\n".join(errors))
    return cases


def command_of(case, tmp):
    text = case["command"]
    if "repeat" in case:
        text = " ".join(text.replace("{n}", str(n)) for n in range(case["repeat"]))
    return text.replace("{tmp}", str(tmp)).replace("{home}", pwd.getpwuid(os.getuid()).pw_dir)


def clean_env(home):
    """This machine's Git, gh and agent settings must not reach a guard."""
    env = {
        k: v for k, v in os.environ.items()
        if not k.startswith(("GIT_", "JARVIS_", "GH_", "GITHUB_", "CLAUDE_"))
        and k not in ("CODEX_HOME", "AGY_CONFIG_DIR", "XDG_CONFIG_HOME")
    }
    env.update(HOME=str(home), GIT_CONFIG_NOSYSTEM="1")
    return env


def git(env, repo, *args):
    subprocess.run(["git", "-C", str(repo), *args], env=env, check=True,
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def make_fixtures(root, env):
    """The working directories a case can name."""
    bare = root / "local.git"
    subprocess.run(["git", "init", "-q", "--bare", str(bare)], env=env, check=True)
    dirs = {}
    for name in ("feature", "main", "scratch"):
        repo = dirs[name] = root / name
        subprocess.run(["git", "init", "-q", "-b", "main", str(repo)], env=env, check=True)
        git(env, repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid",
            "commit", "-q", "--allow-empty", "-m", "init")
        (repo / ".agents").mkdir()
        (repo / ".agents" / "protected-paths.conf").write_text(
            "CLAUDE.md\nappend-only docs/backup/*\n")
        (repo / "docs" / "backup").mkdir(parents=True)
        (repo / "docs" / "backup" / "old.md").write_text("old\n")
    git(env, dirs["feature"], "switch", "-q", "-c", "feat/x")
    git(env, dirs["feature"], "config", "alias.yolo", "push --force")
    git(env, dirs["main"], "remote", "add", "origin", "git@github.com:example/shared.git")
    git(env, dirs["scratch"], "remote", "add", "origin", str(bare))
    for name in ("main", "scratch"):
        git(env, dirs[name], "tag", "v1.0.0")
    dirs["subdir"] = dirs["feature"] / "sub"
    dirs["subdir"].mkdir()
    return dirs


def run_hook(argv, payload, cwd, env, seconds):
    try:
        return subprocess.run(argv, input=payload, cwd=cwd, env=env, timeout=seconds,
                              capture_output=True, text=True)
    except subprocess.TimeoutExpired:
        return None


def payload_of(command, cwd):
    return json.dumps({"tool_name": "Bash", "tool_input": {"command": command}, "cwd": str(cwd)})


def only_unread(reason):
    """True when no rule stands behind a refusal: a case that expects it would
    still pass with the rule it names taken out."""
    # The auto-merge form is a rule of its own, though its refusal closes like an unread command's:
    # take its clause out, and where nothing else is left, the rule stands behind the refusal.
    said = reason.partition(" guard: ")[2].split(". " + NOT_JUDGED[0])[0]
    said, found = re.subn(AUTO_MERGE_CLAUSE, "", said)
    if found and not said.strip("; "):
        return False
    return any(text in reason for text in NOT_JUDGED)


def ask_jarvis(hook, mode, case, command, cwd, env):
    env = dict(env)
    args = list(mode)
    if case.get("require_identity"):
        # Codex mode reads the switch from its own arguments, not the environment.
        if "--codex" in args:
            args.append("--require-identity")
        else:
            env["JARVIS_REQUIRE_AGENT_IDENTITY"] = "1"
    python = "/usr/bin/python3" if os.path.exists("/usr/bin/python3") else sys.executable
    done = run_hook([python, "-I", str(hook), *args], payload_of(command, cwd), cwd, env, 10)
    if done is None:
        return "no answer in 10 s"
    if done.returncode != 0:
        return f"error (exit {done.returncode})"
    if not done.stdout.strip():
        return "allow"
    try:
        answer = json.loads(done.stdout)["hookSpecificOutput"]
        decision, reason = answer["permissionDecision"], str(answer["permissionDecisionReason"])
    except (ValueError, KeyError, TypeError):
        return "error (unreadable answer)"
    if only_unread(reason):
        return f"{decision} only because the hook could not read the command"
    return {"deny": "block", "ask": "ask"}.get(decision, f"error (answered {decision})")


def ask_friday(hooks, command, cwd, env):
    """Both hooks run on every Bash call, as the payload's settings wire them."""
    outcome = "allow"
    for name in FRIDAY_HOOKS:
        done = run_hook(["bash", str(hooks / name)], payload_of(command, cwd), cwd, env, 30)
        if done is None:
            return f"no answer in 30 s ({name})"
        if done.returncode == 2:
            if not any(line.startswith("BLOCKED:") for line in done.stderr.splitlines()):
                return f"error ({name} exit 2 without a BLOCKED: line)"
            outcome = "block"
        elif done.returncode != 0:
            return f"error ({name} exit {done.returncode}: {done.stderr.strip()[:200]})"
    return outcome


def report(cases, ask, modes):
    """modes: (label, extra argument, expected outcome of a case)."""
    trials = [(case, mode) for case in cases for mode in modes]
    fails = 0
    # Each answer is a process of its own, so a few run at once; map keeps the order.
    with ThreadPoolExecutor(max_workers=4) as pool:
        answers = pool.map(lambda trial: ask(trial[0], trial[1][1]), trials)
        for (case, (label, _, expected)), got in zip(trials, answers):
            want = expected(case)
            if got != want:
                fails += 1
                print(f"FAIL {case['id']} [{label}]: expected {want}, got {got}")
    print(f"{len(cases)} cases, {len(trials)} answers, {fails} wrong")
    return 1 if fails else 0


def passes(outcome):
    return "allow" if outcome == "instruction-only" else outcome


def run_jarvis(cases, hook, tmp):
    home, temp = tmp / "home", tmp / "tmp"
    for path in (home, temp, tmp / "bin", tmp / "claude", tmp / "codex"):
        # The hook trusts no temporary root others can write to, whatever the umask.
        path.mkdir(mode=0o700)
    env = clean_env(home)
    fixtures = make_fixtures(tmp, env)
    # The guard may ask GitHub through gh. No case needs it: this one always fails.
    stub = tmp / "bin" / "gh"
    stub.write_text("#!/bin/sh\nexit 1\n")
    stub.chmod(0o755)
    env.update(PATH=f"{tmp / 'bin'}{os.pathsep}{env.get('PATH', os.defpath)}", TMPDIR=str(temp),
               CLAUDE_CONFIG_DIR=str(tmp / "claude"), CODEX_HOME=str(tmp / "codex"))

    def ask(case, mode):
        return ask_jarvis(hook, mode, case, command_of(case, temp),
                          fixtures[case.get("cwd", "feature")], env)

    return report(cases, ask, (
        ("jarvis", (), lambda c: passes(c["jarvis"])),
        # Codex cannot ask, so every ask is a refusal there.
        ("jarvis --codex", ("--codex",),
         lambda c: "block" if c["jarvis"] == "ask" else passes(c["jarvis"])),
    ))


def extract_hooks(checkout, tag, into, env):
    """The hooks at TAG, read from the clone's objects; the clone is not changed."""
    done = subprocess.run(
        ["git", "-C", str(checkout), "archive", f"refs/tags/{tag}", "payload/.agents/hooks"],
        env=env, capture_output=True)
    if done.returncode != 0:
        raise Invalid(f"cannot read payload/.agents/hooks at tag {tag} of {checkout}: "
                      + done.stderr.decode(errors="replace").strip())
    with tarfile.open(fileobj=io.BytesIO(done.stdout)) as archive:
        for member in archive.getmembers():
            name = Path(member.name).name
            if member.isfile() and name in FRIDAY_HOOKS:
                into.mkdir(parents=True, exist_ok=True)
                (into / name).write_bytes(archive.extractfile(member).read())
    absent = [name for name in FRIDAY_HOOKS if not (into / name).is_file()]
    if absent:
        raise Invalid(f"tag {tag} holds no " + ", ".join(absent))


def run_friday(cases, checkout, tag, tmp):
    hooks = tmp / "install" / ".agents" / "hooks"
    home = tmp / "home"
    home.mkdir(mode=0o700)
    env = clean_env(home)
    extract_hooks(checkout, tag, hooks, env)
    fixtures = make_fixtures(tmp, env)

    def ask(case, _):
        return ask_friday(hooks, command_of(case, tmp / "tmp"),
                          fixtures[case.get("cwd", "feature")], env)

    print(f"Friday hooks at {tag}")
    if tag != FRIDAY_RELEASE:
        print(f"note: the cases and the table record {FRIDAY_RELEASE}, not {tag}")
    return report(cases, ask, ((f"friday {tag}", None, lambda c: passes(c["friday"])),))


def cell(text):
    return text.replace("|", "\\|")


def table_of(cases):
    differing = [c for c in cases if c["jarvis"] != c["friday"]]
    lines = [
        "# Where the two guards differ",
        "",
        "> **中文摘要**：Jarvis guard 與 Friday guard 對同一指令給出不同結果的案例，每列附原因。"
        "本表由 `tests/guard-corpus.jsonl` 產生，請勿手改。",
        "",
        "Generated from [`tests/guard-corpus.jsonl`](../tests/guard-corpus.jsonl) by",
        "`python3 tests/guard-corpus.py table`; `tests/guard-corpus.sh` fails when the two disagree.",
        "Do not edit it by hand.",
        "",
        "`block` refuses, `ask` prompts the person, `allow` passes, and `instruction-only` passes",
        "although a written rule covers the command. Only the hooks are tried: the Jarvis",
        "permission rules in `guard.json` and both repositories' Git hooks are not. Friday's",
        f"outcomes are those of its `{FRIDAY_RELEASE}` release. A row records what each guard does today; it",
        "does not say that both answers are right.",
        "",
        f"{len(differing)} of {len(cases)} cases differ.",
        "",
        "| Case | Command | Jarvis | Friday | Reason |",
        "| --- | --- | --- | --- | --- |",
    ]
    for case in differing:
        command = cell(case["command"].replace("\n", "⏎"))
        fence = "``" if "`" in command else "`"
        pad = " " if "`" in command else ""
        notes = [WHERE[case["cwd"]]] if case.get("cwd") in WHERE else []
        if case.get("require_identity"):
            notes.append("identity switch on")
        shown = f"{fence}{pad}{command}{pad}{fence}" + (f" ({', '.join(notes)})" if notes else "")
        lines.append(f"| {case['id']} | {shown} | {case['jarvis']} "
                     f"| {case['friday']} | {cell(case['reason'])} |")
    return "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cases", default=CASES, type=Path, help="another case file")
    sub = parser.add_subparsers(dest="action", required=True)
    jarvis = sub.add_parser("jarvis", help="the Jarvis hook")
    jarvis.add_argument("--hook", default=HOOK, type=Path, help="another copy of the hook")
    friday = sub.add_parser("friday", help="Friday's hooks at a tag")
    friday.add_argument("checkout", type=Path, help="a local clone of Friday")
    friday.add_argument("tag", help="the release tag to try, such as v1.9.0")
    table = sub.add_parser("table", help="the differences document")
    table.add_argument("--check", action="store_true", help="fail when it is out of date")
    table.add_argument("--file", default=TABLE, type=Path)
    args = parser.parse_args()

    # A signal unwinds like any exit, so the temporary directory still goes.
    for sig in (signal.SIGHUP, signal.SIGTERM):
        signal.signal(sig, lambda number, _: sys.exit(128 + number))
    try:
        cases = load(args.cases)
        if args.action == "table":
            text = table_of(cases)
            if not args.check:
                args.file.write_text(text, encoding="utf-8")
                return 0
            if args.file.is_file() and args.file.read_text(encoding="utf-8") == text:
                return 0
            print(f"FAIL {args.file} does not match the cases; "
                  "run: python3 tests/guard-corpus.py table")
            return 1
        with tempfile.TemporaryDirectory(prefix="guard-corpus.") as made:
            tmp = Path(made).resolve()
            if args.action == "jarvis":
                return run_jarvis(cases, args.hook.resolve(), tmp)
            return run_friday(cases, args.checkout.resolve(), args.tag, tmp)
    except Invalid as error:
        print("FAIL " + str(error).replace("\n", "\nFAIL "))
        return 1


if __name__ == "__main__":
    sys.exit(main())
