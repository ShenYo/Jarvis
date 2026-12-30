#!/usr/bin/env python3
"""Claude Code and Codex PreToolUse guard for the Bash tool.

The permission rules in guard.json match command text, so `git -C . branch -D
x`, `bash -c "..."`, `git commit -an` and `rm -vrf` reach a prohibited
operation without matching any of them. This hook parses the command instead:
it splits compound commands, unwraps shells, `eval`, `$(...)`, heredocs fed to
a shell, wrappers such as `env` and `xargs`, path-qualified binaries and git
aliases, expands short-flag clusters, and resolves a bare `git push` against
the branch it would push.

It answers "deny" for the permanently prohibited operations and "ask" for the
human-review checkpoints and for deletions Git or a backup can undo (see
temporary_path for rm -r), and says nothing otherwise, so the normal permission
flow decides. It never answers "allow".

What it cannot see: a script file it is asked to run, a program that builds a
command at run time, and code in a language whose strings it does not scan.
The auto-mode classifier is the layer for those.

With the argument `--codex` it runs as a Codex hook. Codex cannot ask (it
parses "ask" and then runs the command), and it runs the command when a hook
fails or overruns, so in that mode every "ask" is emitted as "deny", the
reason says why, and any error anywhere becomes a "deny" naming it, with exit
status 0. Without the argument nothing changes.

The agent-identity switch, which refuses every GitHub write from a runtime
whose identity is not applied, is the environment variable
JARVIS_REQUIRE_AGENT_IDENTITY=1 under Claude Code and the argument
`--require-identity` in Codex mode, where the environment is ignored.

`gh pr merge <n> --auto` is the one merge the guard lets through, and only where
GitHub itself requires the code owner's approval: at hook time it asks GitHub,
with the agent's own login, for the rules that apply to the pull request's base
branch, and fails closed on anything else (see auto_merge_problem).

Compatible with Python 3.9, the version macOS ships at /usr/bin/python3.
"""
import base64
import fnmatch
import hashlib
import json
import os
import pwd
import re
import shlex
import signal
import stat
import subprocess
import sys
import tempfile
import time
import urllib.parse

MAX_DEPTH = 6
MAX_ALIAS_DEPTH = 8

CODEX = "--codex" in sys.argv[1:]
AGY = "--agy" in sys.argv[1:]
# Under Codex the switch is an argument of the hook's own command line
# (scripts/apply-codex-guard.sh --require-identity writes it): a Codex hook does
# not see the shell_environment_policy the identity is set through, so an
# environment variable inherited from somewhere else would say nothing about
# this hook's configuration. Under Claude Code the switch is the environment.
REQUIRE_ARG = "--require-identity" in sys.argv[1:]
GUARD = "Codex guard" if CODEX else ("agy guard" if AGY else "Claude guard")

# Every git lookup shares one budget, well inside the hook's 10 s timeout (the
# one apply-codex-guard.sh writes for Codex; guard.json's for Claude Code): a
# hook that times out blocks the call under Claude Code, because guard.json sets
# `onFailure: "block"` for it, which is safe but unhelpful, and under Codex runs
# it. The 6 s budget leaves 4 s for the interpreter to start and for the
# analysis outside the git lookups. A lookup that runs out of budget answers "unknown", which asks or refuses. Nor is another
# reading of a command (_Readings) started once it is spent: that one refuses.
DEADLINE = time.monotonic() + 6

PROHIBITED = (
    "This is permanently prohibited for agents, even when the user asks. "
    "State the exact command and its target, and ask the user to run it "
    "themselves."
)
UNREADABLE = (
    "The guard cannot be sure what zsh will run here, or cannot check the "
    "command as written, so it refuses it; the operation itself may be fine. "
    "Rewrite it in plainer syntax, or as said above, or ask the user to run it."
)
CHECKPOINT = "This is a human-review checkpoint: a person decides it."
RECOVERABLE = (
    "It can be undone, so the user answers it in the permission prompt. Before "
    "the call, state in your message the intent, why it is needed, what the "
    "deletion check found (each target exists and is what it should be, nothing "
    "still uses it, the command reaches only what is meant) and anything to "
    "watch for."
)
CODEX_CHECKPOINT = (
    CHECKPOINT[:-1] + ", and Codex cannot ask. State the exact command and "
    "let the user run it, or do it in a runtime that can ask."
)
AGY_CHECKPOINT = (
    CHECKPOINT[:-1] + ", and agy guard does not ask. State the exact command and "
    "let the user run it, or do it in a runtime that can ask."
)


def switch_on():
    """True when this machine requires an agent identity for GitHub writes.
    agy mode keeps --require-identity off (hooks.json is shared with Antigravity
    IDE, which stays on the owner identity), so it returns False.
    Codex mode reads only the hook's --require-identity argument (a whole argument,
    wherever it stands) and ignores the environment. Claude mode reads
    JARVIS_REQUIRE_AGENT_IDENTITY=1 or the record --require leaves (see
    require_record). The switch is off unless something sets it, and then nothing
    here changes."""
    if AGY:
        return False
    if CODEX:
        return REQUIRE_ARG
    return env_switch_on() or require_record()[0] is not None


def env_switch_on():
    return os.environ.get("JARVIS_REQUIRE_AGENT_IDENTITY") == "1"


def require_record_paths():
    """Where scripts/apply-agent-identity.sh --require leaves its record: the
    Claude config directory the environment names and the default ~/.claude. Both
    are read, so a project that redirects CLAUDE_CONFIG_DIR cannot hide the record."""
    paths = []
    for home in (os.environ.get("CLAUDE_CONFIG_DIR"), os.path.expanduser("~/.claude")):
        if home:
            path = os.path.join(home, "agent-identity.require.json")
            if path not in paths:
                paths.append(path)
    return paths


def require_record():
    """(state, path) for the first require record that turns the switch on:
    "on" when it says so, "unreadable" when it exists but is not JSON, not an
    object, or has an env that is not an object, which fails closed. A readable
    record that does not say "1" is off. A project's own .claude/settings.json env
    can blank the variable, which must not turn the switch off; only --unrequire
    removes the record. (None, None) when no record turns it on."""
    for path in require_record_paths():
        if not os.path.lexists(path):
            continue
        try:
            with open(path, encoding="utf-8") as fh:
                data = json.load(fh)
            env = data.get("env", {}) if isinstance(data, dict) else None
            if not isinstance(env, dict):
                raise ValueError("no env object")
        except Exception:
            return "unreadable", path
        if env.get("JARVIS_REQUIRE_AGENT_IDENTITY") == "1":
            return "on", path
    return None, None


def identity_missing():
    """True when the switch is on and no identity is applied (see
    identity_applied)."""
    return switch_on() and not identity_applied()


SCRIPT = "bash ~/.Jarvis/scripts/apply-agent-identity.sh"


def switch_note():
    """What to say when the agent-identity switch is what refused a write: the
    switch, the fix and the way back."""
    target = " --codex" if CODEX else ""
    cause = switch_cause()
    return ("The agent-identity switch (%s) caused this refusal. Fix: run `%s --check%s` and "
            "do what it lists (on a new machine start with `%s --setup%s`; the config file is "
            "~/.Jarvis/config-local/agent-identity). Roll back: `%s --unrequire` turns the "
            "switch off for Claude Code and Codex." % (cause, SCRIPT, target, SCRIPT, target, SCRIPT))


def switch_cause():
    """What turned the switch on, for the refusal: the hook's argument, the
    variable, or (the variable being off or blanked) a --require record."""
    if CODEX:
        return "--require-identity in the Codex hook's command"
    if env_switch_on():
        return "JARVIS_REQUIRE_AGENT_IDENTITY=1"
    state, path = require_record()
    if state == "unreadable":
        return "%s exists but cannot be read as a require record, which counts as on" % path
    return "%s records it as on" % path


def no_identity():
    """Why a write is refused when the switch is on and nothing is applied."""
    if CODEX:
        what = ("the hook runs with --require-identity but %s does not exist"
                % codex_record_path())
    else:
        what = "%s but JARVIS_AGENT_IDENTITY is empty" % (
            "JARVIS_REQUIRE_AGENT_IDENTITY=1" if env_switch_on() else switch_cause())
    return ("GitHub writes need this machine's agent identity, and it has none (%s), "
            "so the command would act as whoever is logged in. %s Do not retry this "
            "command or work around it: tell the user." % (what, switch_note()))


def codex_record_path():
    home = os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    return os.path.join(home, "agent-identity.applied.json")


def identity_applied():
    """True when the agent identity is applied here. Under Claude Code and agy
    CLI that is the marker JARVIS_AGENT_IDENTITY, which scripts/apply-agent-identity.sh
    writes into the agent's environment after every one of its checks passes
    (agy CLI inherits its wrapper's environment into PreToolUse hooks; Antigravity
    IDE does not run through the wrapper, so JARVIS_AGENT_IDENTITY is empty there).
    A Codex hook does not see the environment Codex gives its commands
    (shell_environment_policy.set), so under Codex it is the record that
    `apply-agent-identity.sh --codex` leaves in CODEX_HOME, and nothing else: a
    marker inherited from a Claude Code session says nothing about Codex, whose
    git has no GIT_CONFIG_COUNT. judge_identity then checks the record with
    codex_record_problems. A GitHub write must really act as that identity,
    whether or not the switch above is on."""
    if CODEX:
        return os.path.lexists(codex_record_path())
    return bool(os.environ.get("JARVIS_AGENT_IDENTITY", "").strip())


# Environment that would make git or gh act as someone else than the agent:
# a token or host gh reads before its stored login, and git's own command-line
# configuration, which outranks the config the agent identity sets.
HIJACK_ENV = ("GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN",
              "GITHUB_ENTERPRISE_TOKEN", "GH_HOST", "GIT_CONFIG_PARAMETERS")
HIJACK_VARS = set(HIJACK_ENV) | {"GH_CONFIG_DIR", "GIT_SSH_COMMAND"}
HIJACK_SUFFIX = (
    "The command would not act as the agent's own account. Do not retry it or "
    "work around it: remove the override, or tell the user."
)


# GIT_CONFIG_NOSYSTEM only drops the system file, so it cannot undo what the
# identity sets; the other GIT_CONFIG_* variables can.
IDENTITY_GIT_ENV = re.compile(
    r"^GIT_CONFIG_(COUNT|KEY_[0-9]+|VALUE_[0-9]+|PARAMETERS|GLOBAL|SYSTEM)$")


def is_identity_var(name):
    up = name.upper()
    return up in HIJACK_VARS or bool(IDENTITY_GIT_ENV.match(up))


# What scripts/apply-agent-identity.sh recorded as written, which the hook's own
# environment must still match.
APPLIED_CHECKED = re.compile(r"^(GH_CONFIG_DIR|GIT_SSH_COMMAND|GIT_CONFIG_COUNT|"
                             r"GIT_CONFIG_KEY_[0-9]+|GIT_CONFIG_VALUE_[0-9]+)$")


def applied_record_path():
    if AGY:
        home = os.environ.get("AGY_CONFIG_DIR") or os.path.expanduser("~/.gemini/config")
        return os.path.join(home, "agent-identity.applied.json")
    home = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
    return os.path.join(home, "agent-identity.applied.json")


def applied_env_problems():
    """Reasons the hook's environment is not the applied identity's: the record
    is missing or unreadable (nothing to compare with), or a variable the
    script wrote now differs, which a project's own .claude/settings.json env
    can cause. Empty when it all matches."""
    path = applied_record_path()
    check_args = "--check --agy" if AGY else "--check"
    try:
        with open(path, encoding="utf-8") as fh:
            applied = json.load(fh).get("env")
        if not isinstance(applied, dict):
            raise ValueError("no env object")
    except Exception:
        return ["JARVIS_AGENT_IDENTITY is set but %s is missing or unreadable, so the "
                "identity cannot be verified; run `bash ~/.Jarvis/scripts/apply-agent-identity.sh "
                "%s`" % (path, check_args)]
    differ = [k for k, v in applied.items()
              if APPLIED_CHECKED.match(k) and os.environ.get(k, "") != v]
    differ += [k for k in os.environ
               if k not in applied and re.match(r"^GIT_CONFIG_(COUNT|KEY_[0-9]+|VALUE_[0-9]+)$", k)]
    if differ:
        extra = "" if AGY else " (a project's own .claude/settings.json env can do this)"
        return ["the hook's environment differs from the applied identity in %s%s; run `bash "
                "~/.Jarvis/scripts/apply-agent-identity.sh %s`"
                % (", ".join(sorted(differ)), extra, check_args)]
    return []


def codex_record_problems():
    """Reasons the Codex record cannot be trusted: it is unreadable, or what it
    lists is not there any more (its block is not in the config.toml it names
    exactly once, or the gitconfig is missing or no longer has the recorded
    sha256). A byte search and a hash only: this runs under the 3.9 macOS
    ships, which has no TOML parser. Empty when it all matches."""
    path = codex_record_path()
    check = "run `bash ~/.Jarvis/scripts/apply-agent-identity.sh --check --codex`"
    try:
        with open(path, encoding="utf-8") as fh:
            rec = json.load(fh)
        if not isinstance(rec.get("set"), dict):
            raise ValueError("no set object")
        block, config, gitconfig, sha = (rec[k] for k in ("block", "config", "gitconfig", "gitconfig_sha256"))
        if not all(isinstance(v, str) and v for v in (block, config, gitconfig, sha)):
            raise ValueError("a field is not a string")
    except Exception:
        return ["the Codex agent identity record %s is unreadable, so the identity "
                "cannot be verified; %s" % (path, check)]
    try:
        with open(config, "rb") as fh:
            data = fh.read()
        wanted = block.encode("utf-8")
        found = data.count(wanted)
    except OSError:
        return ["the Codex config %s named by the agent identity record cannot be read, so the "
                "identity cannot be verified; %s" % (config, check)]
    if found != 1:
        return ["the agent identity block the record lists is in %s %d times, not once, so "
                "Codex does not run with the identity; %s" % (config, found, check)]
    # After the block's end marker the first line that is not blank and not a comment must open a
    # table, else it is a key that belongs to our shell_environment_policy table.
    for line in data[data.index(wanted) + len(wanted):].split(b"\n"):
        text = line.strip()
        if not text or text.startswith(b"#"):
            continue
        if not text.startswith(b"["):
            return ["a key follows the agent identity block's end marker in %s, so it belongs to "
                    "the policy table and Codex does not run with the identity as recorded; %s"
                    % (config, check)]
        break
    try:
        with open(gitconfig, "rb") as fh:
            actual = hashlib.sha256(fh.read()).hexdigest()
    except OSError:
        return ["the gitconfig %s the record lists is missing, so Codex's git would fall back to "
                "the operator's credentials; %s" % (gitconfig, check)]
    if actual != sha:
        return ["the gitconfig %s no longer has the sha256 the record lists, so it was changed; %s"
                % (gitconfig, check)]
    return []


class Result:
    def __init__(self):
        self.deny = []
        self.ask = []
        self.writes = []      # commands that write to GitHub
        self.overrides = []   # ways the command changes who it acts as
        self.unset = []       # writes refused: the machine has no agent identity
        self.hijack = []      # writes refused: the agent identity is overridden
        self.setup_broken = False  # ...because the applied identity's record or env is not sound
        self.auto_merges = []  # each `gh pr merge --auto` still to be verified
        self.command = ""      # the whole command text, which an auto-merge must be all of
        self.recoverable = False  # an ask is a recoverable deletion: its reason says what to state first
        self.rm_temp = False   # an rm -r under a temporary root asked
        self.not_rm = False    # the line runs a simple command other than rm
        self.unreadable = []   # denials because the guard cannot tell what zsh will run

    def refuses(self):
        return bool(self.deny or self.unset or self.hijack)

    def github_write(self, what):
        if what not in self.writes:
            self.writes.append(what)

    def override(self, what):
        if what not in self.overrides:
            self.overrides.append(what)

    def judge_identity(self):
        """Decide, once the whole command has been read, whether its GitHub
        writes may run. Nothing happens unless the switch is on, or the agent
        identity is applied."""
        if not self.writes:
            return
        if identity_missing():
            self.unset = list(self.writes)
        elif identity_applied():
            if CODEX and os.path.lexists(codex_record_path()):
                # The hook's environment is Codex's own, not the one its
                # commands get, so there is nothing in it to compare.
                problems = codex_record_problems()
                self.hijack.extend(problems)
                self.setup_broken = bool(problems)
            else:
                bad = [v for v in HIJACK_ENV if os.environ.get(v)]
                if bad:
                    self.hijack.append(
                        "this session's environment sets %s, which would override the "
                        "agent's identity" % ", ".join(bad))
                problems = applied_env_problems()
                self.hijack.extend(problems)
                self.setup_broken = self.setup_broken or bool(problems)
            if self.overrides:
                self.hijack.append("the command overrides the agent's identity (%s)"
                                   % "; ".join(self.overrides))

    def no(self, why):
        if why not in self.deny:
            self.deny.append(why)

    def unsure(self, why):
        """Deny because the guard cannot be sure what zsh will run, or cannot
        check the command as written, not because the operation is
        prohibited. The caller can rewrite it, so nothing is asked."""
        self.no(why)
        if why not in self.unreadable:
            self.unreadable.append(why)

    def check(self, why):
        if why not in self.ask:
            self.ask.append(why)

    def undoable(self, why):
        """Ask for a deletion Git or a backup can undo. Codex and agy mode
        still deny it, as they deny every ask."""
        self.check(why)
        self.recoverable = True


class Ctx:
    """The shell's working directory as far as the analysis can follow it.
    None means unknown: a push from an unknown place is refused."""

    def __init__(self, cwd, prev=None, stack=None, home=None, aliases=None):
        self.home = home  # what the command set HOME to; None while it is the hook's own
        # Git aliases the command sets with `git config`; shared, since a file holds them.
        self.aliases = {} if aliases is None else aliases
        self.tested = None  # the file whose test this command follows with ||
        self.cwd = cwd
        self.prev = prev
        self.stack = list(stack or [])

    def copy(self):
        return Ctx(self.cwd, self.prev, self.stack, self.home, self.aliases)

    def resolve(self, target):
        if target in ("$OLDPWD", "${OLDPWD}"):
            return self.prev
        target = re.sub(r"^\$(HOME|\{HOME\})", "~", target)
        if self.cwd is None and not target.startswith(("/", "~")):
            return None
        if "__SUBST__" in target or PARAM_UNSAFE in target or "$" in target or "`" in target:
            return None
        return os.path.normpath(os.path.join(self.cwd or "/", os.path.expanduser(target)))

    def go(self, target):
        self.prev, self.cwd = self.cwd, self.resolve(target)


# --- reading the command --------------------------------------------------

HEREDOC = re.compile(r"<<(-?)[ \t]*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2")


# The most readings of one command: four doubtful spots, each read both ways.
MAX_READINGS = 16
TOO_MANY_READINGS_REASON = (
    "too many << or # in places where they may or may not start a heredoc or a comment, so the "
    "guard cannot try every reading; split the command up")

DOUBT_REASON = (
    "a << or # here may or may not start a heredoc or a comment, and if it does not: %s. If it is "
    "a heredoc, put it in a command of its own")

OUT_OF_TIME_REASON = (
    "the command has << or # that can be read two ways, and the guard ran out of time before "
    "reading it every way; split the command up")


class _Readings:
    """Where a `<<` or a `#` can be read two ways, the guard reads the command both ways. A
    reading is the list of choices made at those spots, in the order met; the first one takes
    none of the alternatives, so it reads a heredoc or a comment wherever the other could."""

    def __init__(self):
        self.taken, self.at = [], 0

    def other(self):
        """Whether this reading takes the alternative at the doubtful spot it is at."""
        if self.at == len(self.taken):
            self.taken.append(False)
        self.at += 1
        return self.taken[self.at - 1]

    def advance(self):
        """Move to the next reading; False when every one has been made."""
        while self.taken and self.taken[-1]:
            self.taken.pop()
        if not self.taken:
            return False
        self.taken[-1], self.at = True, 0
        return True


READINGS = _Readings()


# Forms the shells all read alike, as far as where a `<<` stands.
# ${name}, ${name:0:7}, ${name:-word} and ${name%word} and their kin, where the word holds no
# quote, backslash, bracket, brace or $ (a blank only in a % or # pattern).
PLAIN_NAME_EXPANSION = re.compile(
    r"\$\{[A-Za-z_][A-Za-z0-9_]*(?::[0-9]+(?::[0-9]+)?|:?[-=?+][A-Za-z0-9_./:@,*=+-]*"
    r"|(?:%%?|##?)[A-Za-z0-9_./:@,*=+ -]*)?\}")
# The [ of a test, at the start of a word and before a blank; a[...] is a subscript.
PLAIN_TEST = re.compile(r"(?<![^ \t\n;&|(!{])\[\[?(?=[ \t])")
# A here-string, or a heredoc whose word the guard reads as the shell does.
PLAIN_REDIRECT = re.compile(r"<<<|<<-?[ \t]*(['\"]?)[A-Za-z_][A-Za-z0-9_]*\1(?![^ \t\n;&|<>()])")


class _Plain:
    """Says whether a `<<` is certainly a heredoc: everything before it (heredoc bodies left
    out) is made of plain forms. It lists what it accepts: ordinary words and operators,
    '...', "..." without a backtick, a balanced $(...), an empty (), $name, a plain ${...}, the
    [ of a test, a comment on a line of its own and a heredoc with a plain word. Anything else
    leaves this `<<` and every later one in doubt. A ( of its own is not on the list: it may open
    a subshell, but also a regex, a glob, an array value or a subscript, where `<<` is text."""

    def __init__(self):
        self.open = []      # the " ' ( # still open
        self.doubt = False
        self.blank = True   # only blanks since the line began

    def redirects(self):
        return not self.doubt and self.open[-1:] in ([], ["("])

    def feed(self, text):
        i, n = 0, len(text)
        while i < n and not self.doubt:
            step = self._step(text, i)
            read = text[i:i + step]
            if "\n" in read:
                self.blank = True
            elif read.strip(" \t"):
                self.blank = False
            i += step

    def _step(self, t, i):
        """Read one form at `i`; return its length."""
        c, after = t[i], t[i + 1:i + 2]
        top = self.open[-1] if self.open else None
        if top == "'":
            if c == "'":
                self.open.pop()
        elif top == "#":
            if c == "\n":
                self.open.pop()
        elif c == "`":
            self.doubt = True
        elif c == "$":
            if after == "$" and t[i + 2:i + 3] == "(":
                self.doubt = True  # $$( is $$ and a (, not a $(...)
            elif after == "(" and t[i + 2:i + 3] != "(":
                self.open.append("(")
                return 2
            if after == "{":
                m = PLAIN_NAME_EXPANSION.match(t, i)
                if m:
                    return m.end() - i
                self.doubt = True
            elif after in ("(", "[") or after in ("'", '"') and top != '"':
                self.doubt = True  # $((, $$', $[, $'...' and $"..."
        elif top == '"':
            if c == "\\":
                return 2
            if c == '"':
                self.open.pop()
        elif c == "<" and after == "<":
            m = PLAIN_REDIRECT.match(t, i)
            if m:
                return m.end() - i
            self.doubt = True  # <<! <<\\EOF <<EOF-1: the body would be read as code
        elif c == "[":
            m = PLAIN_TEST.match(t, i)
            if m:
                return m.end() - i
            self.doubt = True
        elif c == "(" and after == ")":
            return 2
        elif c in "\\(":
            self.doubt = True
        elif c in "'\"":
            self.open.append(c)
        elif c == ")":
            if top == "(":
                self.open.pop()
            else:
                self.doubt = True
        elif c == "#":
            if self.blank:
                self.open.append("#")
            else:
                self.doubt = True
        return 1


ARITH_SKIPPED_REASON = (
    "a ((...)) or $[...] holds a single quote, a # after a blank or a (, double quotes around a "
    "bracket, a backslash or a substitution, or a ${...} with a quote, backslash, brace or "
    "bracket: the guard cannot tell what zsh runs there; move the value into a variable first")

# The ${...} the arithmetic reader steps over, by the bracket it counts. The shells disagree on
# whether a bracket in there counts, so any other ${...} is refused.
ARITH_EXPANSION = {
    "(": re.compile(r"\$\{[^{}()'\"`\\]*\}"),
    "[": re.compile(r"\$\{[^{}()\[\]'\"`\\]*\}"),
}
# The "..." it steps over: nothing in it can hold a quote of its own or count as a bracket.
ARITH_STRING = {
    "(": re.compile(r'"(?:[^"\\`$(){}]|\$(?![({\[])|%s)*"' % ARITH_EXPANSION["("].pattern),
    "[": re.compile(r'"(?:[^"\\`$\[\](){}]|\$(?![({\[])|%s)*"' % ARITH_EXPANSION["["].pattern),
}


def _next_char(text, i):
    """The character at `i` once continued lines are joined, and where it is."""
    while text.startswith("\\\n", i):
        i += 2
    return text[i:i + 1], i


def _scan_arithmetic(text, i, depth, left, right):
    """Read arithmetic from `i` until its own `left`/`right` brackets balance. Returns where
    that is and whether it holds text the guard would skip or could end elsewhere: a single
    quote, a comment, or a "..." or ${...} that is not simple. Nested substitutions read as
    usual."""
    n, last = len(text), left
    while i < n and depth:
        ch, i = _next_char(text, i)
        if ch == "'" or (ch == "#" and last in " \t\n;&|("):
            return i, True
        if ch == "\\":
            i, last = i + 2, ch
            continue
        if ch == "`":
            i, last = _scan_backtick(text, i + 1, False)[1], ch
            continue
        if ch == "$" and text[i + 1:i + 2] == "(" and text[i + 2:i + 3] != "(":
            i, last = _scan_paren_sub(text, i + 2)[1], ")"
            continue
        if ch == "$" and text[i + 1:i + 2] == "{":
            m = ARITH_EXPANSION[left].match(text, i)
            if not m:
                return i, True
            i, last = m.end(), "}"
            continue
        if ch == '"':
            m = ARITH_STRING[left].match(text, i)
            if not m:
                return i, True
            i, last = m.end(), ch
            continue
        depth += (ch == left) - (ch == right)
        i, last = i + 1, ch
    return i, False


def _arithmetic_at(text, i):
    """(where it ends, whether it hides text) for a ((...)) or $[...] opening at `i`, else None.
    The callers look one further at `$$[`, which zsh reads as `$` and `$[`."""
    opener = text[i]
    if opener not in "($":
        return None
    second, k = _next_char(text, i + 1)
    if opener == "(" and second == "(":
        return _scan_arithmetic(text, k + 1, 2, "(", ")")
    if opener == "$" and second == "[":
        return _scan_arithmetic(text, k + 1, 1, "[", "]")
    return None


HEREDOC_WORD_REASON = (
    "a << is followed by a word the guard does not read as the shells do, so it cannot tell "
    "where the heredoc ends; write a plain word, such as <<EOF or <<'EOF'")
SHIFT_REASON = (
    "a << in ((...)) or $[...] is a heredoc in a shell that does not have them, and the lines "
    "after it its body; use $((...)), as in x=$((x << 2))")
HEREDOC_IN_SUBST_REASON = (
    "a heredoc is opened in a substitution that closes before its body; put the closing ) of "
    "$(...) on a line after the terminator, and do not open a heredoc in backticks")
HEREDOC_EARLY_END_REASON = (
    "a line of a heredoc in a substitution starts with its word and holds a ), where bash ends "
    "the body; put the ) on a line after the terminator, or use another word")
HEREDOC_JOINED_END_REASON = (
    "a backslash-newline in an unquoted heredoc joins two lines into its terminator; quote the "
    "word (<<'EOF') or remove the backslash")
HEREDOC_CONTINUED_LINE_REASON = (
    "the line that opens a heredoc ends in a backslash, so the shell runs the next line as part "
    "of the command, not as the body; write the whole command on the line with the <<, or put the "
    "next command after the terminator (a <<word in quotes or a comment counts too: do not end "
    "its line in a backslash)")
HEREDOC_LINE_RUNS_ON_REASON = (
    "a string or a substitution opened after a << goes on past the end of its line, so the shell "
    "runs the next lines as part of the command, not as the body; close it on the line with the "
    "<<, or put a program of several lines in a file or on one line")
BODY_SUB_HEREDOC_REASON = (
    "a substitution in an unquoted heredoc holds a <<, so the guard cannot tell where the "
    "substitution ends; quote the word (<<'EOF'), or run it before the heredoc and use a variable")
BODY_BACKTICK_REASON = (
    "an unquoted heredoc holds \\\" after a backtick, where the shells keep the backslash; use "
    "$(...), or quote the word (<<'EOF')")


# A string in a script is read as shell though it may be code, where << is a shift. It is read
# as written and again with each such << and its word taken out, as a shell would run it.
CODE_STRING = False
# Whether the substitution being read stands in a text of several lines.
MORE_LINES = False
CODE_SHIFT = re.compile(r"<<(?=[ \t=0-9])[ \t]*[^ \t\n;&|<>()]*")
# In $[...] or ((...)) a << is a shift only where its right operand is a ( or ends the
# arithmetic: a shell that reads a heredoc there instead (dash) then finds no words to run.
SHIFT_OPERAND = re.compile(
    r"<<=?[ \t]*(?:(\()|(?:\$\{[A-Za-z0-9_]+\}|\$?[A-Za-z0-9_]+)[ \t]*)")
# In a substitution of an unquoted body: the arithmetic and here-strings whose << opens nothing.
ARITH_SPAN = re.compile(r"\$\(\([A-Za-z0-9_$ \t+\-*/%<>=!&|^~,?:]*\)\)")
HERE_STRING = re.compile(r"(?<![^ \t\n])<<<(?!<)")
# A plain subscript, allowed in the arithmetic of an unquoted body.
PLAIN_SUBSCRIPT = re.compile(r"(?<=[A-Za-z0-9_])\[[0-9]+\]")


def _ends_arithmetic(text, i, closers):
    m = SHIFT_OPERAND.match(text, i)
    return bool(m and (m.group(1) or (m.end() < len(text) and text[m.end()] in closers)))


def _last_line_start(text):
    """Where the last line that is not blank starts: only there may a << be taken for a shift.
    Before it, a shell that reads a heredoc takes the lines after it for the body, and runs the
    substitutions in them."""
    return len(text) if MORE_LINES else text.rfind("\n", 0, len(text.rstrip())) + 1


def _body_sub_opens(sub_text):
    rest = ARITH_SPAN.sub(" ", sub_text.replace("\\\n", ""))
    return "<<" in HERE_STRING.sub(" ", rest)


def _body_backtick_quote(body):
    """Whether an unquoted body holds \\" after a backtick: the shells keep that backslash,
    and the reading of the substitution drops it."""
    seen = False
    for m in re.finditer(r"\\.|`", body, re.S):
        if m.group() == "`":
            seen = True
        elif seen and m.group() == '\\"':
            return True
    return False
# All that can start something in a heredoc body; the rest is skipped.
BODY_STOP = re.compile(r"[$`\\]")


# What the shell takes out of an unquoted body before a program reads it.
BODY_ESCAPE = re.compile(r"\\(?:\n|([$`\\]))")


def _runs_on(rest):
    """Whether the rest of a line, read from outside quotes, ends inside a string or a
    substitution it opened: the shell then reads a heredoc's body only after that has closed.
    An open ( of a subshell does not count: the body starts on the next line."""
    opened, i, last = [], 0, " "
    while i < len(rest):
        c, two, top = rest[i], rest[i:i + 2], opened[-1] if opened else ""
        step = 1
        if top == "'":
            if c == "'":
                opened.pop()
        elif c == "\\":
            step = 2
        elif top == "$'":
            if c == "'":
                opened.pop()
        elif c == '"' or c == "`":
            if top == c:
                opened.pop()
            else:
                opened.append(c)
        elif two in ("$(", "${"):
            opened.append(two)
            step = 2
        elif top == "${" and c == "}":
            opened.pop()
        elif top == '"':
            pass
        elif two in ("<(", ">(", "=(", "((", "$'"):
            opened.append(two)
            step = 2
        elif c in "'(":
            opened.append(c)
        elif c == ")" and top.endswith("("):
            opened.pop()
        elif c == "#" and last in " \t;&|()<>":
            break
        last = c
        i += step
    return any(o != "(" for o in opened)


def cut_heredocs(text, expanded, problems):
    """Replace each heredoc with a placeholder word; return text and bodies. The bodies of
    unquoted words, in which the shell runs substitutions, are also appended to `expanded`, and
    a body whose end the guard cannot place adds a reason to `problems`. Where a `<<` is
    certainly a heredoc it is read as one; anywhere else it is read both as a heredoc and as
    ordinary text (READINGS). On the last line it can hide nothing, unless its word runs on
    (the placeholder ends the word, so the # of `<<n#` would then start a comment) or is
    quoted (the placeholder drops quotes that may belong to a string around it)."""
    lines = text.split("\n")
    out, bodies = [], []
    seen = _Plain()
    last = max((k for k, line in enumerate(lines) if line.strip()), default=0)
    i = 0
    while i < len(lines):
        line = lines[i]
        pending, pieces, fed, kept, sure = [], [], 0, 0, None
        # A `<<<` here-string is not a heredoc.
        for m in re.finditer(r"(?<!<)" + HEREDOC.pattern, line):
            seen.feed(line[fed:m.start()])
            fed = m.start()
            plain = PLAIN_REDIRECT.match(line, m.start())
            certain = plain and (i >= last and not plain.group(1) or seen.redirects())
            if not certain and READINGS.other():
                continue
            if sure is None and plain and seen.redirects():
                sure = m.end()  # read both ways, a line that runs on hides nothing
            pending.append((m.group(1) == "-", m.group(3), bool(m.group(2)),
                            seen.doubt or "(" in seen.open))
            pieces.append(line[kept:m.start()])
            pieces.append(" __HEREDOC_%d__ " % (len(bodies) + len(pending) - 1))
            kept = m.end()
        seen.feed(line[fed:] + "\n")
        out.append("".join(pieces) + line[kept:])
        i += 1
        if pending and i < len(lines) and (len(line) - len(line.rstrip("\\"))) % 2 == 1:
            problems.append(HEREDOC_CONTINUED_LINE_REASON)
        if sure is not None and i < len(lines) and _runs_on(line[sure:]):
            problems.append(HEREDOC_LINE_RUNS_ON_REASON)
        for strip_tabs, word, quoted, inside in pending:
            body, joined, continued = [], "", False
            while i < len(lines):
                raw = lines[i]
                i += 1
                if (raw.lstrip("\t") if strip_tabs else raw) == word:
                    if continued:  # an unquoted body: the shell reads on, this is no terminator
                        problems.append(HEREDOC_JOINED_END_REASON)
                    break
                body.append(raw)
                if inside and ")" in raw and raw.lstrip(" \t").startswith(word):
                    problems.append(HEREDOC_EARLY_END_REASON)
                if not quoted:
                    text_so_far = joined + (raw.replace("\t", "") if strip_tabs else raw)
                    if continued and text_so_far == word:
                        problems.append(HEREDOC_JOINED_END_REASON)
                    continued = (len(raw) - len(raw.rstrip("\\"))) % 2 == 1
                    # Longer than the word, it can no longer be the word.
                    joined = text_so_far[:-1][:len(word) + 1] if continued else ""
            bodies.append("\n".join(body))
            if not quoted:
                expanded.append(bodies[-1])
                bodies[-1] = BODY_ESCAPE.sub(lambda m: m.group(1) or "", bodies[-1])
    return "\n".join(out), bodies


def _scan_backtick(text, start, in_dquote):
    r"""Scan a `...` substitution starting right after the opening backtick.
    Applies zsh's backtick de-escaping (\\, \$, \`, \<newline>, plus \" when
    inside double quotes) and returns (inner_text, next_index)."""
    chars = '\\$`"' if in_dquote else '\\$`'
    out = []
    j, n = start, len(text)
    while j < n:
        ch = text[j]
        if ch == "\\":
            if j + 1 < n and text[j + 1] == "\n":
                j += 2
                continue
            if j + 1 < n and text[j + 1] in chars:
                out.append(text[j + 1])
                j += 2
                continue
            out.append(ch)
            j += 1
            continue
        if ch == "`":
            return "".join(out), j + 1
        out.append(ch)
        j += 1
    return "".join(out), n


# The word `case` where a shell can read the keyword; CASE_BODY_RE is the `in`, or the `{`
# zsh also takes, that makes it a command, or a `#`: a `)` in a comment before the `in`
# would end the text first.
CASE_WORD_RE = re.compile(r"(?:^|(?<=[ \t\n;&|(){}`!]))case(?=[ \t\n;&|()<>]|$)")
CASE_BODY_RE = re.compile(r"(?<![A-Za-z0-9_])in(?![A-Za-z0-9_])|[{#]")
CASE_IN_SUBST_REASON = (
    "a $(...), <(...), >(...) or =(...) holds a case command: the ) of a case pattern ends "
    "it early for the guard, which cannot tell where zsh ends it; run the case outside the "
    "substitution and use a variable it sets")


def _holds_case(sub_text):
    joined = sub_text.replace("\\\n", "")
    word = CASE_WORD_RE.search(joined)
    return bool(word and CASE_BODY_RE.search(joined, word.end()))


# Where a shell may read `#` as a comment, erring towards more places; `${#x}` and `$#` are
# none. A `{#` that starts a group is refused by the rule for a `{` joined to a word.
COMMENT_START = re.compile(r"(?:^|(?<=[ \t\n;&|()<>`}]))#")
COMMENT_IN_SUBST_REASON = (
    "a comment inside a $(...), <(...), >(...) or =(...) holds a quote, a backslash, a "
    "backtick or a parenthesis, which can move where the substitution ends; write the comment "
    "without them, or above the command")
ANSI_QUOTE_IN_SUBST_REASON = (
    "a $'...' inside a $(...), <(...), >(...) or =(...) holds \\', which can move where the "
    "substitution ends; use double quotes, or set a variable outside the substitution")


# zsh, and in a substitution bash, may read $'...' after $$, where \' does not end the string.
PID_QUOTE = re.compile(r"\$\$+'([^']*)")
PID_QUOTE_REASON = (
    "a $$'...' holds a backslash, so the guard cannot tell where zsh ends the string; write $$ "
    "in double quotes")
# A `name=(` opens an array value: its words are not commands, so braces there are ordinary.
ARRAY_OPENER = re.compile(r"(?:^|[ \t\n;&|(])[A-Za-z_][A-Za-z0-9_]*(?:\[[^\]\n]*\])?\+?=\Z")
ARRAY_VALUE = "\x1f__ARRAY__\x1f"
# In an array value: what bash takes for a syntax error, after which it runs the next line, and
# the comments, strings and nested brackets around it.
ARRAY_PART = re.compile(
    r"""\\.|(?<=[ \t\n(])\#[^\n]*|"""
    r"""(?P<string>\$'(?:\\.|[^'\\])*'|'[^']*'|"(?:\\.|[^"\\])*")|[$<>=]?\(|[)\n]|(?P<odd>[<>;&|])""",
    re.S)
ARRAY_REASON = (
    "an array value holds a < > ; & or | before a string that spans lines: bash gives up on the "
    "value there and runs the next line; put the string first, or set it in a variable")


# dash has no $'...': it reads a $ and a '...' string, which a \' ends. Where a $'...' holds \'
# (ESCAPED_QUOTE), decide() also reads the command so (DASH_QUOTES).
DASH_QUOTES = False
ESCAPED_QUOTE = False
DASH_QUOTE_REASON = (
    "a $'...' holds \\', where dash ends the string, and what it reads after that is refused: %s. "
    "Use double quotes, or $'...' without \\'")


def _array_breaks(text, i):
    """(whether a string hides lines bash runs, where the array value opening before `i` ends)"""
    depth, odd = 1, False
    for m in ARRAY_PART.finditer(text, i):
        t = m.group()
        if m.group("odd"):
            odd = True
        elif m.group("string"):
            if odd and "\n" in t:
                return True, m.end()
        elif t == "\n":
            odd = False
        elif t.endswith("(") and t[0] != "\\":
            depth += 1
        elif t == ")":
            depth -= 1
            if not depth:
                return False, m.end()
    return False, len(text)


def _pid_quote_hides(text, i):
    m = PID_QUOTE.match(text, i)
    return bool(m and "\\" in m.group(1))


def _scan_paren_sub(text, start, problems=None):
    """Scan a balanced $(...), <(...) or >(...) starting at `start` (right
    after the two-char opener); return (inner_text, next_index). The end is
    found by counting parentheses, so text that could make a shell end it
    elsewhere (a `case` command, a comment or a $'...' holding characters that
    count) adds a reason to `problems`."""
    depth, j, q, n = 1, start, None, len(text)
    odd = []
    while j < n and depth:
        ch = text[j]
        if q:
            if ch == q:
                q = None
            elif ch == "\\" and q == '"':
                j += 1
        elif text.startswith("$$", j):
            j += 1
        elif text.startswith("$'", j):
            end = text.find("'", j + 2)
            head = text[j + 2:end] if end >= 0 else ""
            if (len(head) - len(head.rstrip("\\"))) % 2:
                odd.append(ANSI_QUOTE_IN_SUBST_REASON)
        elif ch in "'\"":
            q = ch
        elif ch == "\\":
            j += 1
        elif ch == "#" and COMMENT_START.match(text, j):
            rest = text[j:].split("\n", 1)[0]
            if any(c in rest for c in "'\"\\`()"):
                odd.append(COMMENT_IN_SUBST_REASON)
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        j += 1
    if problems is not None:
        if _holds_case(text[start:j]):
            problems.append(CASE_IN_SUBST_REASON)
        problems.extend(odd)
    return text[start:j - 1], j


# What a $((...)) body may hold outside its nested substitutions: names and numbers, $name,
# ${name}, a ${name:-N} default with a plain decimal N, blanks, arithmetic operators, commas
# and parentheses. The shells disagree on how other text ends or reads (quotes, # ; [ ], a
# ${x%(}), so the list says what is accepted, and a feature not on it is refused. Each branch
# starts differently, so a long body that does not match costs one pass. `<(` and `>(` are
# listed characters that open a process substitution elsewhere, so they are refused apart.
ARITH_PLAIN_RE = re.compile(
    r"(?:"
    r"[A-Za-z0-9_ \t+\-*/%<>=!&|^~,?:()]"
    r"|\$[A-Za-z_]"
    r"|\$\{[A-Za-z_][A-Za-z0-9_]*(?::?[-=][0-9]+)?\}"
    r")*")
ARITH_UNREADABLE_REASON = (
    "a $((...)) holds something other than plain arithmetic (names, numbers, $name, ${name}, "
    "${name:-N}, operators and parentheses, with no <( or >( ), so the guard cannot tell "
    "whether zsh runs it as arithmetic or as commands; move the value into a variable first")


def _read_arithmetic(sub_text):
    """Read the inner text of `$((...))`. Returns (plain, nested, balanced): the nested $(...)
    and backtick substitutions, cut out of the raw text unchanged; `plain` when the rest holds
    only ARITH_PLAIN_RE; `balanced` when zsh reads the whole as arithmetic, one pair of
    parentheses around a body whose parentheses, outside the substitutions, balance."""
    wrapped = sub_text.endswith(")")
    body = sub_text[1:-1] if wrapped else sub_text[1:]
    nested, rest, last, i, n = [], [], 0, 0, len(body)
    while i < n:
        if body.startswith("$(", i):
            end = _scan_paren_sub(body, i + 2)[1]
        elif body[i] == "`":
            end = _scan_backtick(body, i + 1, False)[1]
        else:
            i += 1
            continue
        rest.append(body[last:i])
        nested.append(body[i:end])
        i = last = end
    rest.append(body[last:])
    plain = all(ARITH_PLAIN_RE.fullmatch(part) and "<(" not in part and ">(" not in part
                for part in rest)
    depth = 0
    for ch in "".join(rest):
        depth += (ch == "(") - (ch == ")")
        if depth < 0:
            break
    return plain, nested, wrapped and depth == 0


def _continued_opener(text, i):
    """A `$`, `<`, `>` or `=` at `i` followed by a backslash-newline and then an opener: the
    shell joins the lines, so `$\\<newline>(cmd)` is `$(cmd)`, which a test on the raw text
    does not see."""
    if text[i] not in "$<>=" or not text.startswith("\\\n", i + 1):
        return False
    j = i + 1
    while text.startswith("\\\n", j):
        j += 2
    openers = ("(", "{", "'", '"') if text[i] == "$" else ("(", "<") if text[i] == "<" else ("(",)
    return text[j:j + 1] in openers


CONTINUED_OPENER_REASON = (
    "a backslash-newline between $ and ( { ' \", between < > = and (, or between < and <, lets the "
    "shell join the lines into something the guard does not see; write it on one line")


SAFE_PARAM_RE = re.compile(
    r"^(?:"
    r"#?(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+)"
    r"|(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+)(?:##?|%%?).*"
    r"|(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+):(?:[0-9]+|[ \t]+-[0-9]+)(?::[ \t]*-?[0-9]+)?"
    r")$",
    re.S,
)


def is_safe_param_expansion(body):
    """True only for read-only ${...} forms that cannot synthesize literal text:
    plain name/positional (${x}, ${1}), length (${#x}), prefix/suffix strips
    (${x#...}, ${x##...}, ${x%...}, ${x%%...}), or numeric substrings
    (${x:1}, ${x:1:2}, ${x: -1}, ${x:0:-1}). Everything else (defaults,
    / substitution, zsh (...) flags, ${!x...}, ^/=/~ modifiers, subscripts,
    history modifiers, etc.) is treated as unreadable."""
    return bool(SAFE_PARAM_RE.match(body))


# ${name:-word}, ${name-word}, ... : a word operand never splits at a `/`.
WORD_OPERAND_RE = re.compile(r"^(?:[A-Za-z_][A-Za-z0-9_]*|[0-9]+):?[-=+?]")
SLASH_IN_SUBST = ("a '/' inside a substitution in ${...}: zsh splits ${x/pat/repl} at a '/' "
                  "even inside a substitution, so the guard cannot tell how it pairs "
                  "the backticks and parentheses")


def scan_param_expansion(text, start, outer_quote, subs, problems, slash_op=False):
    """Scan a live ${...} starting at `start` (outside single quotes and not
    backslash-escaped). Nested $(...) / `...` / $'...' are still extracted,
    and `#` inside ${...} is not a comment. A substitution holding a `/` is
    refused (a `problems` entry) when the ${...} may use a `/` operator:
    `slash_op` says an enclosing ${...} may. Returns (replacement, next_index)."""
    global ESCAPED_QUOTE
    j, n = start + 2, len(text)
    inner_quote = None
    brace_depth = 1
    parts = []
    arithmetic_end = 0

    def may_split():
        # Doubt resolves toward deny: any `/` read so far, other than in a plain
        # name followed by a word operator, may be a `/` operator.
        body = "".join(parts)
        return slash_op or ("/" in body and not WORD_OPERAND_RE.match(body))

    while j < n:
        ch = text[j]
        if inner_quote == "'":
            parts.append(ch)
            if ch == "'":
                inner_quote = None
            j += 1
            continue
        if ch == "\\" and j + 1 < n:
            if text[j + 1] == "\n":
                j += 2
                continue
            parts.append(text[j:j + 2])
            j += 2
            continue
        if _continued_opener(text, j):
            problems.append(CONTINUED_OPENER_REASON)
        if outer_quote is None and inner_quote is None and ch == "$" and j >= arithmetic_end:
            found = _arithmetic_at(text, j + text.startswith("$$[", j))
            if found:
                arithmetic_end = found[0]
                if found[1]:
                    problems.append(ARITH_SKIPPED_REASON)
        if text.startswith("$$", j):
            if outer_quote is None and inner_quote is None and _pid_quote_hides(text, j):
                problems.append(PID_QUOTE_REASON)
            parts.append("$$")
            j += 2
            continue
        if (outer_quote is None and inner_quote is None and not DASH_QUOTES
                and text.startswith("$'", j)):
            k, raw = j + 2, []
            while k < n and text[k] != "'":
                step = 2 if text[k] == "\\" and k + 1 < n else 1
                raw.append(text[k:k + step])
                k += step
            bad = [r for r in raw if r.startswith("\\") and r not in ANSI_C_READ]
            if bad:
                problems.append("$'...' holds the escape %s, which the guard does not read "
                                "(it reads only \\n, \\t, \\' and \\\")"
                                % bad[0].replace("\n", "<newline>"))
            ESCAPED_QUOTE = ESCAPED_QUOTE or "\\'" in raw
            parts.append(shlex.quote("".join(ANSI_C_READ.get(r, r) for r in raw)))
            j = k + 1
            continue
        if outer_quote is None and inner_quote is None and ch == "'":
            inner_quote = "'"
            parts.append(ch)
            j += 1
            continue
        if ch == '"':
            inner_quote = None if inner_quote == '"' else '"'
            parts.append(ch)
            j += 1
            continue
        if text.startswith("${", j):
            rep, j = scan_param_expansion(text, j, outer_quote or inner_quote, subs, problems,
                                          may_split())
            parts.append(rep)
            continue
        if (text.startswith("$((", j)
                and not _read_arithmetic(_scan_paren_sub(text, j + 2)[0])[0]):
            problems.append(ARITH_UNREADABLE_REASON)
        if text.startswith("$(", j):
            sub_text, j = _scan_paren_sub(text, j + 2, problems)
            if "/" in sub_text and may_split():
                problems.append(SLASH_IN_SUBST)
            subs.append(sub_text)
            parts.append("__SUBST__")
            continue
        if ch == "`":
            # zsh keeps \" literal in backtick text in a pattern operand (# ## % %%
            # :# /pat) and de-escapes it in a word operand. Inside a double-quoted
            # ${...} read both ways, so no list of operand rules has to match zsh's.
            # Both reads end at the same index: \" never moves the closing backtick.
            sub_text, k = _scan_backtick(text, j + 1, (outer_quote or inner_quote) == '"')
            if outer_quote == '"' and inner_quote != '"':
                subs.append(_scan_backtick(text, j + 1, False)[0])
            j = k
            if "/" in sub_text and may_split():
                problems.append(SLASH_IN_SUBST)
            subs.append(sub_text)
            parts.append("__SUBST__")
            continue
        if outer_quote is None and inner_quote is None and ch == "{":
            brace_depth += 1
            parts.append(ch)
            j += 1
            continue
        if inner_quote is None and ch == "}":
            brace_depth -= 1
            if brace_depth == 0:
                j += 1
                break
            parts.append(ch)
            j += 1
            continue
        parts.append(ch)
        j += 1
    if brace_depth != 0 or inner_quote is not None:
        problems.append("unclosed parameter expansion ${...} cannot be parsed safely")
    body = "".join(parts)
    if not is_safe_param_expansion(body):
        return PARAM_UNSAFE, j
    return "${" + body + ("}" if brace_depth == 0 else ""), j


# What stands before a <(...) whose output a shell runs, and the shell in a >(...).
SHELL_READS = re.compile(
    r"(?:^|[\s;&|({/])(?:source|\.|bash|sh|zsh|dash|ksh)(?:\s+-\S+)*\s+(?:<\s*)?\Z")
SHELL_NAMED = re.compile(r"\b(?:bash|sh|zsh|dash|ksh)\b")


def _as_pipe(opener, sub_text, before):
    """`sh <(cmd)` and `cmd > >(sh)` as the pipe they are, or None: `before` is the text up to
    the substitution, from the last >(...)."""
    if opener == "<(" and SHELL_READS.search(before[-200:]):
        return "(\n%s\n) | sh" % sub_text
    if opener == ">(" and SHELL_NAMED.search(sub_text):
        return "%s | (\n%s\n)" % (re.sub(r"[0-9&]*>\s*\Z", "", before), sub_text)
    return None


def _heredoc_leaves_substitution(sub_text, backticks):
    """Whether a heredoc opened in this substitution may have its body outside it: one on the
    last line, or any in backticks, which the shells close before they look for a body."""
    bare = QUOTING.sub("", sub_text)
    return "__HEREDOC_" in (bare if backticks else bare.rsplit("\n", 1)[-1])


def cut_substitutions(text, subs, problems, depth=0, in_body=False):
    """Pull out $(...), `...`, <(...) and >(...); turn unquoted newlines
    into `;`. Each substitution becomes a placeholder word, and its text is
    appended to `subs` to be analysed as a command of its own. Live ${...}
    not in the safe allowlist becomes PARAM_UNSAFE. A $'...' or unclosed
    ${...} the guard cannot read as zsh does adds a reason to `problems`.
    `in_body` reads a heredoc body, which is as if inside double quotes, and
    where only a `$`, a backtick or a backslash starts anything."""
    global ESCAPED_QUOTE
    out = []
    i, n = 0, len(text)
    array_end = 0 if "\n" in text else n  # an array value before this has been looked at
    written_from = 0  # after the last <(...) or >(...)
    quote = '"' if in_body else None
    arithmetic_end = 0  # an opener before this is inside arithmetic already read
    closers = ""  # what may follow a shift in the arithmetic being read
    last_line = None
    while i < n:
        c = text[i]
        if in_body and c not in "$`\\":
            found = BODY_STOP.search(text, i)
            i = found.start() if found else n
            continue
        if quote == "'":
            out.append(c)
            if c == "'":
                quote = None
            i += 1
            continue
        if c == "\\" and i + 1 < n:
            if text[i + 1] == "\n":
                i += 2
                continue
            out.append(text[i:i + 2])
            i += 2
            continue
        if _continued_opener(text, i):
            problems.append(CONTINUED_OPENER_REASON)
        if c == "<" and quote is None and text.startswith("<<", i):
            after_lt = text[i - 1:i] == "<"  # an escaped <, or one too many
            if text.startswith("<<<", i):  # a here-string, read where it stands
                out.append("<<")
                i += 2
                continue
            shift = False
            if not PLAIN_REDIRECT.match(text, i):
                if (CODE_STRING and CODE_SHIFT.match(text, i)) or (
                        i < arithmetic_end and _ends_arithmetic(text, i, closers)):
                    if last_line is None:
                        last_line = _last_line_start(text)
                    shift = i >= last_line
            if after_lt or not (shift or PLAIN_REDIRECT.match(text, i)):
                problems.append(SHIFT_REASON if i < arithmetic_end else HEREDOC_WORD_REASON)
        if quote is None and i >= arithmetic_end:
            found = _arithmetic_at(text, i + text.startswith("$$[", i))
            if found:
                arithmetic_end = found[0]
                if found[1]:
                    problems.append(ARITH_SKIPPED_REASON)
                closers = ");" if c == "(" else "]"
        if text.startswith("$$", i):
            if quote is None and _pid_quote_hides(text, i):
                problems.append(PID_QUOTE_REASON)
            out.append("$$")
            i += 2
            continue
        if quote is None and not DASH_QUOTES and text.startswith("$'", i):
            j, raw = i + 2, []
            while j < n and text[j] != "'":
                step = 2 if text[j] == "\\" and j + 1 < n else 1
                raw.append(text[j:j + step])
                j += step
            bad = [r for r in raw if r.startswith("\\") and r not in ANSI_C_READ]
            if bad:
                problems.append("$'...' holds the escape %s, which the guard does not read "
                                "(it reads only \\n, \\t, \\' and \\\")"
                                % bad[0].replace("\n", "<newline>"))
            ESCAPED_QUOTE = ESCAPED_QUOTE or "\\'" in raw
            out.append(shlex.quote("".join(ANSI_C_READ.get(r, r) for r in raw)))
            i = j + 1
            continue
        if quote is None and text.startswith('$"', i):
            i += 1  # a locale string reads as a plain double-quoted one
            continue
        if quote is None and c == "'":
            quote = "'"
            out.append(c)
            i += 1
            continue
        if c == '"':
            quote = None if quote == '"' else '"'
            out.append(c)
            i += 1
            continue
        if text.startswith("${", i):
            rep, i = scan_param_expansion(text, i, quote, subs, problems)
            out.append(rep)
            continue
        if text.startswith("$((", i):
            sub_text, k = _scan_paren_sub(text, i + 2, problems)
            plain, nested, balanced = _read_arithmetic(sub_text)
            if in_body and not plain:
                plain = _read_arithmetic(PLAIN_SUBSCRIPT.sub("", sub_text))[0]
            if balanced or not plain:
                # $((...)) is arithmetic: only a substitution inside it runs anything. Plain
                # but unbalanced text is a $( ( ...) ) and is read as commands below.
                if not plain:
                    problems.append(ARITH_UNREADABLE_REASON)
                elif depth >= MAX_DEPTH:
                    problems.append("$((...)) nests more than %d deep" % MAX_DEPTH)
                else:
                    for span in nested:
                        cut_substitutions(span, subs, problems, depth + 1)
                out.append("__SUBST__" + (SPLIT if quote is None else ""))
                i = k
                continue
        opener = text[i:i + 2]
        if opener == "$(" or (quote is None and (opener in ("<(", ">(") or (
                opener == "=(" and (i == 0 or text[i - 1] in " \t\n;&|(<>{")))):
            at = i
            sub_text, i = _scan_paren_sub(text, i + 2, problems)
            if _heredoc_leaves_substitution(sub_text, False):
                problems.append(HEREDOC_IN_SUBST_REASON)
            subs.append(sub_text)
            if opener in ("<(", ">("):
                piped = _as_pipe(opener, sub_text, text[written_from:at])
                if piped:
                    subs.append(piped)
                written_from = i
            out.append("__SUBST__" + (SPLIT if quote is None else ""))
            continue
        if c == "`":
            sub_text, i = _scan_backtick(text, i + 1, quote == '"')
            if _heredoc_leaves_substitution(sub_text, True):
                problems.append(HEREDOC_IN_SUBST_REASON)
            subs.append(sub_text)
            out.append("__SUBST__" + (SPLIT if quote is None else ""))
            continue
        if c == "(" and quote is None and ARRAY_OPENER.search(text, max(0, i - 200), i):
            if i >= array_end:
                breaks, array_end = _array_breaks(text, i + 1)
                if breaks:
                    problems.append(ARRAY_REASON)
            out.append("( %s " % ARRAY_VALUE)
            i += 1
            continue
        if c == "\n" and quote is None:
            out.append(" ;\n ")  # a blank to shlex; segments() finds the lines by it
            i += 1
            continue
        # After an escaped or continued blank the # may join the word before it, so that one
        # is read both as a comment and as text (READINGS). So is one after a ), which ends a
        # subshell or a glob (one that ends a substitution goes on with the word), or a < or >.
        if c == "#" and quote is None:
            before, escaped = text[i - 1] if i else "\n", i > 1 and text[i - 2] == "\\"
            if (before in " \t\n;&|(" and not (escaped and READINGS.other())
                    or before in ")<>" and not out[-1].startswith("__SUBST__")
                    and not READINGS.other()):
                j = text.find("\n", i)
                i = n if j < 0 else j
                continue
        out.append(c)
        i += 1
    return "".join(out)


PARAM_UNSAFE = "\x1f__PARAM_UNSAFE__\x1f"
# A substitution leaves __SUBST__ in the text. One outside double quotes also leaves
# SPLIT: zsh splits its result into words, so `$(echo rm -rf x)/y` runs rm.
SPLIT = "\x1f__SPLIT__\x1f"
SUBST_NAME_REASON = (
    "the command name comes from a substitution ($(...), backticks, <(...) or =(...)), "
    "so the guard cannot tell what runs; write the command out")
LITERAL_COMPONENT = re.compile(r"[A-Za-z0-9_.+-]+")


def substituted_name(word):
    """Whether a command name is built by a substitution the guard cannot read. Only
    "$(...)"/literal, with the substitution double-quoted and the last path component
    plain text, is read: that component is then the command."""
    if "__SUBST__" not in word:
        return False
    if SPLIT in word:
        return True
    final = word.rpartition("/")[2]
    return not ("/" in word and "__SUBST__" not in final and LITERAL_COMPONENT.fullmatch(final))


def split_substs(text):
    """Text from inside a substitution's quotes that a shell reads again (bash -c, eval,
    env -S) is no longer quoted there: its substitutions split."""
    return re.sub(r"__SUBST__(?!\x1f__SPLIT__\x1f)", "__SUBST__" + SPLIT, text)


PARAM_UNSAFE_REASON = (
    "parameter expansion in this position can hide the command or its options, "
    "so the command cannot be judged; write it without the expansion"
)
# Commands whose arguments the guard inspects; a live non-allowlisted
# parameter expansion in any argument of these commands fails closed.
INSPECTED_CMDS = {"git", "gh", "rm", "find", "eval", "trap", "unset"}


# The only $'...' escapes the guard reads. zsh reads the rest in ways that
# are easy to get wrong ($'-r\u66' is -rf, $'r\m' is rm, $'\\e' is \e to an
# eval), so any other backslash denies the whole command.
ANSI_C_READ = {"\\n": "\n", "\\t": "\t", "\\'": "'", '\\"': '"'}


SEPARATORS = {";", ";;", "&&", "||", "|", "|&", "&", "(", ")", "{", "}", "!"}
# zsh's own spellings of a redirection, and the one each is read as.
ZSH_REDIRECTS = {">>|": ">>", ">&|": "&>", "&>|": "&>", "&>>|": "&>>", ">>&": "&>>", ">>&|": "&>>"}
REDIRECTS = {">", ">>", "<", "<>", ">&", "<&", "&>", "&>>", ">|"} | set(ZSH_REDIRECTS)
# `always` follows a } in zsh ({ try } always { cleanup }); with a { joined to the next word,
# the group is read by the brace rule below.
KEYWORDS = {"then", "do", "else", "elif", "if", "while", "until", "time", "!", "always"}
BLOCK_OPENERS = {"while", "until", "if", "for", "select", "case"}


OPERATORS = sorted(SEPARATORS | REDIRECTS | {"<<<"}, key=len, reverse=True)


# A shell reads these as reserved words only where a command can start; anywhere else they are
# arguments, as in `find . ! -name x -delete`.
RESERVED = {"{", "}", "!"}
# The operators that end a command, so none of them can be a redirection's target.
ENDS = SEPARATORS - RESERVED
STDIN_WORDS = {"<": "__STDIN_FILE__", "<<<": "__HERESTRING__"}

# shlex drops quotes, after which ">" and > would be the same token. Each operator character
# that is quoted or escaped is therefore swapped for a stand-in while the text is split.
QUOTING = re.compile(r"""\\.|'[^']*'|"(?:\\.|[^"\\])*\"""", re.S)
# The stand-ins are Unicode noncharacters, which no real text holds; a command that does hold
# one is refused, since it would be read back as the operator.
MARKS = {ord(c): 0xFDD0 + i for i, c in enumerate(";&|()<>")}
UNMARK = {mark: char for char, mark in MARKS.items()}
# The same for a quoted brace or comma, which takes no part in a brace expansion.
BRACE_MARKS = {ord(c): 0xFDD7 + i for i, c in enumerate("{},")}
UNBRACE = {mark: char for char, mark in BRACE_MARKS.items()}
STAND_IN = re.compile("[\ufdd0-\ufdd9]")
DOUBLE_QUOTED_ESCAPE = re.compile(r"\\(.)", re.S)


class Word(str):
    """A word holding an unquoted brace expansion; `raw` is it with its quoted characters
    still swapped for their stand-ins."""

    raw = ""


def make_word(text, raw):
    if "{" not in raw or not BRACE_EXPANSION.search(raw):
        return text
    word = Word(text)
    word.raw = raw
    return word


BRACE_RANGE = re.compile(r"(-?[0-9]+|[A-Za-z])\.\.(-?[0-9]+|[A-Za-z])(?:\.\.-?[0-9]+)?")
MAX_BRACE_WORDS = 256
BRACE_REASON = (
    "a brace expansion in its arguments makes too many words for the guard to read; write the "
    "words out")


def expanded_word(word):
    """The words bash and zsh make of a word with a brace expansion, or None when they are too
    many. Of a range of numbers only its ends: a number makes no option."""
    raw = getattr(word, "raw", "")
    if not raw:
        return [word]
    if raw.count("{") > MAX_BRACE_WORDS:
        return None
    todo, out = [raw], []
    while todo:
        text = todo.pop()
        made = _first_brace(text)
        if made is None:
            out.append(text.translate(UNMARK).translate(UNBRACE))
        else:
            todo.extend(reversed(made))
        if len(out) + len(todo) > MAX_BRACE_WORDS:
            return None
    return out


def _first_brace(text):
    """The texts the first brace expansion in `text` makes, or None when it holds none."""
    i = text.find("{")
    while i >= 0:
        depth, parts, last, end = 0, [], i + 1, -1
        for m in re.compile(r"[{},]").finditer(text, i):
            c, j = m.group(), m.start()
            if c == "{":
                depth += 1
            elif c == "}":
                depth -= 1
                if not depth:
                    parts.append(text[last:j])
                    end = j
                    break
            elif depth == 1:
                parts.append(text[last:j])
                last = j + 1
        if end >= 0 and text[i - 1:i] == "$":
            i = text.find("{", end)
            continue
        if end >= 0:
            span = BRACE_RANGE.fullmatch(parts[0]) if len(parts) == 1 else None
            if span:
                a, b = span.groups()
                parts = [a, b]
                if a.isalpha() and b.isalpha():
                    lo, hi = sorted((ord(a), ord(b)))
                    parts = [chr(c) for c in range(lo, hi + 1)]
            if span or len(parts) > 1:
                return [text[:i] + part + text[end + 1:] for part in parts]
        i = text.find("{", i + 1)
    return None

# Quoted operators are read as words. Where that can change the answer (TWO_WAYS), decide()
# also reads the command with its quotes dropped, and takes the stricter of the two.
AS_WORDS = True
TWO_WAYS = False

# The guard ends a command at { } ! wherever they stand. Where one follows a word that is no
# keyword (ARGUMENT_SEEN), decide() also reads the command with it kept as a word
# (KEEP_RESERVED) and takes the stricter answer. That reading does not work out where a command
# can start: each word so kept may also begin one.
KEEP_RESERVED = False
ARGUMENT_SEEN = False
MAX_KEPT = 16  # in one command, each being another command to judge
TOO_MANY_KEPT_REASON = (
    "too many !, { or } arguments for the guard to read the command every way; split the "
    "command up")
KEPT_OUT_OF_TIME_REASON = (
    "the guard ran out of time reading the command with its !, { or } arguments; split the "
    "command up")


def split_operators(tokens):
    """shlex returns a run of punctuation as one token: `);` or `)|`. Split
    such a run into the operators it is made of, longest first."""
    out = []
    for t in tokens:
        if t and not t.strip(";&|()<>") and t not in OPERATORS:
            while t:
                op = next((o for o in OPERATORS if t.startswith(o)), t[0])
                out.append(op)
                t = t[len(op):]
        else:
            out.append(t)
    return out


FORKS = ("|", "|&", "&")
CONTINUES = {"|", "|&", "||", "&&"}


def _quoted(m):
    """A quoted or escaped part of the text as shlex should see it: inside "..." a shell also
    drops the backslash of \\$ and \\`, which shlex keeps."""
    part = m.group()
    if part[0] == '"':
        part = DOUBLE_QUOTED_ESCAPE.sub(
            lambda e: e.group(1) if e.group(1) in "$`" else e.group(), part)
    return part.translate(MARKS).translate(BRACE_MARKS) if AS_WORDS else part


def segments(text):
    """Split into simple commands. Yields (operator before it, words, forked, tails),
    where forked says it is part of a pipeline or behind &, alone or in a
    { } or ( ) group, so zsh may run it in a subshell, and tails are the ends of the
    words that may be commands of their own (KEEP_RESERVED), or the words as another shell
    reads a redirection; a subshell's parentheses
    come through as their own ("(", None, False, []) and (")", None, False, []) so
    the caller can scope a cd inside one, and a pipe or a || after a group as
    ("group", None, False, (start, end)), the entries of the group; one that a pipe feeds
    stands between a "feed" and a "fed" entry."""
    global TWO_WAYS, ARGUMENT_SEEN
    if DASH_QUOTES:
        # A line with an unclosed quote is a syntax error, before which dash has run the rest.
        bare = QUOTING.sub(lambda m: "x" * len(m.group()), text)
        stray = re.search(r"['\"]", bare)
        if stray:
            text = text[:bare.rfind("\n", 0, stray.start()) + 1]
    text = QUOTING.sub(_quoted, text)
    marked, braces = bool(STAND_IN.search(text)), AS_WORDS and "{" in text
    lex = shlex.shlex(text, posix=True, punctuation_chars=";&|()<>")
    lex.whitespace_split = True
    lex.commenters = ""
    tokens = []
    for raw in lex:
        if not marked:  # most commands; the rest of the loop only undoes the marks
            tokens += split_operators([make_word(raw, raw) if braces else raw])
            continue
        t = raw.translate(UNBRACE)
        plain = t.translate(UNMARK)
        if plain == t:
            tokens += split_operators([make_word(t, raw)])
        else:
            tokens.append(make_word(t, raw))  # a word, whatever it holds
            if not plain.strip(";&|()<>"):
                TWO_WAYS = True
    seg, starts, op, out = [], [], None, []
    writes = []  # (redirection, target) of the simple command being read
    files = set()  # where in seg zsh sees a file: the word after `>!`

    def tails():
        found = [seg[at:] for at in starts]
        if files:
            found.append([w for at, w in enumerate(seg) if at not in files])
        return found

    feeds = False  # whether a pipe feeds the group just opened or closed
    groups, closed, last = [], None, None  # open groups; the group just closed; the last separator
    k = 0
    while k < len(tokens):
        t = tokens[k]
        nxt = tokens[k + 1] if k + 1 < len(tokens) else None
        argument = t in RESERVED and any(w not in KEYWORDS for w in seg)
        ARGUMENT_SEEN = ARGUMENT_SEEN or argument
        if argument and KEEP_RESERVED:
            seg.append(t)
            if len(starts) <= MAX_KEPT:  # one more than the limit is refused; each costs a copy
                starts.append(len(seg))
        elif t == ";" and last in CONTINUES and tokens[k - 1] in CONTINUES | {";"}:
            pass  # a line break after a |, && or ||: the command goes on
        elif t in SEPARATORS:
            if writes:
                out.append(["write", None, False, writes])
                writes = []
            if seg:
                out.append([op, seg, op in FORKS or t in FORKS, tails() if starts or files else []])
                closed = None
            elif t in FORKS and closed:
                for e in out[closed[0]:closed[1]]:
                    e[2] = True
                if t != "&":
                    out.append(["group", None, False, closed])
            elif t == "||" and closed:
                out.append(["group", None, False, closed])
            seg, starts, files = [], [], set()
            if t in ("{", "("):
                feeds = last in ("|", "|&")
                if feeds:
                    out.append(["feed", None, False, []])
                groups.append((len(out), last in FORKS, feeds))
            elif t in ("}", ")") and groups:
                start, piped, feeds = groups.pop()
                closed = (start, len(out))
                words = [e for e in out[start:] if e[1]]
                if words and words[0][1][0] == ARRAY_VALUE:
                    for e in words[1:]:  # the value's later lines
                        if e[1][0] != ARRAY_VALUE:
                            e[1] = [ARRAY_VALUE] + e[1]
                if piped:
                    for e in out[start:]:
                        e[2] = True
            elif t not in FORKS:
                closed = None
            last = t
            if t in ("(", ")"):
                out.append([t, None, False, []])
                op = None
            else:
                op = t
            if t in ("}", ")") and closed and feeds:
                out.append(["fed", None, False, []])
                feeds = False
        elif t.isdigit() and nxt in REDIRECTS:
            pass  # the fd number in 2>/dev/null is not a word of the command
        elif t in REDIRECTS or t == "<<<":
            if AS_WORDS and nxt in ENDS:
                TWO_WAYS = True  # it ends the command, and is no target
            elif nxt is not None:
                if t in STDIN_WORDS:
                    seg += [STDIN_WORDS[t], nxt.translate(UNMARK)]
                else:
                    after = tokens[k + 2] if k + 2 < len(tokens) else None
                    target = nxt.translate(UNMARK)
                    if ">" in t and target == "!" and after is not None and after not in ENDS:
                        files.add(len(seg))  # zsh: `>! f`; elsewhere the file is `!`
                        target = after.translate(UNMARK)
                    if t in ("&>", "&>>"):
                        starts.append(len(seg))  # dash: `cmd &`, and a command of its own
                    if AS_WORDS:  # with the quotes dropped, a quoted > would be one
                        writes.append((ZSH_REDIRECTS.get(t, t), target))
                k += 1  # its target
        else:
            seg.append(make_word(t.translate(UNMARK), getattr(t, "raw", "")) if marked else t)
            last = None
        k += 1
    if writes:
        out.append(["write", None, False, writes])
    if seg:
        out.append([op, seg, op in FORKS, tails() if starts or files else []])
    return [tuple(e) for e in out]


def analyze_text(text, ctx, res, depth=0, bodies=None):
    global MORE_LINES
    if depth > MAX_DEPTH:
        res.no("the command nests shells or eval more than %d deep" % MAX_DEPTH)
        return
    if depth:
        text = split_substs(text)
    if STAND_IN.search(text):  # refused, and read on: the rest of the line is still judged
        res.unsure("it holds a Unicode noncharacter (U+FDD0 to U+FDD9), which the guard uses itself")
    several = "\n" in text.strip()
    expanded, problems = [], []
    text, own = cut_heredocs(text, expanded, problems)
    bodies = (bodies or []) + []
    base = len(bodies)
    if own:
        # Placeholders are numbered per call; shift them past inherited ones.
        text = re.sub(r"__HEREDOC_(\d+)__",
                      lambda m: "__HEREDOC_%d__" % (int(m.group(1)) + base), text)
        bodies.extend(own)
    subs = []
    text = cut_substitutions(text, subs, problems)
    in_bodies = []
    for body in expanded:  # its substitutions run whatever reads the body
        cut_substitutions(body, in_bodies, problems, in_body=True)
        if _body_backtick_quote(body):
            problems.append(BODY_BACKTICK_REASON)
    in_bodies = list(dict.fromkeys(in_bodies))  # each once: a body may repeat one thousands of times
    if any(map(_body_sub_opens, in_bodies)):
        problems.append(BODY_SUB_HEREDOC_REASON)
    subs.extend(in_bodies)
    for why in problems:
        res.unsure(why)
    # A quoted or escaped ]] would end the test early for the guard but not for zsh.
    for m in re.finditer(r"(?:^|(?<=[\s;&|(!{]))\[\[(?=\s)(.*?)\]\]", text, re.S):
        if re.search(r"[\"'\\]", m.group(1)):
            res.unsure("[[ ... ]] holds a quote or a backslash, so the guard cannot tell "
                       "where the test ends")
    outer, MORE_LINES = MORE_LINES, MORE_LINES or several
    try:
        for sub in subs:
            analyze_text(sub, ctx.copy(), res, depth + 1, bodies)
    finally:
        MORE_LINES = outer
    outer, prev, prev_op = [], None, None
    entries, start = segments(text), 0  # where the pipeline being read starts
    fed = {}  # how far a pipeline has been judged for a shell, and for an interpreter
    feeds, begins = [], {}  # what open groups are fed: (start, end); where a fed group's pipeline starts
    numbered = NUMBERED_INPUT.search(text)
    own_text = False  # whether the pipeline being read starts with a text of its own
    blocks = []  # open loops, ifs and cases: whether a pipe feeds each
    for at, (op, seg, forked, tails) in enumerate(entries):
        if op == "(":
            outer.append(ctx)
            ctx, prev = ctx.copy(), None
            continue
        if op == ")":
            ctx, prev = (outer.pop() if outer else ctx), None
            continue
        if op == "write":
            for redirect, target in tails:
                judge_write(redirect, target, ctx, res)
            continue
        if op == "group":
            start, own_text, prev_op = begins.get(tails[0], tails[0]), False, "}"
            continue
        if op == "feed":
            feeds.append((start, at))
            begins[at + 1] = start
            continue
        if op == "fed":
            feeds.pop()
            continue
        if op not in ("|", "|&"):
            # What a loop, an if or a case writes comes from the commands before its last word.
            start = 0 if seg[0] in ("done", "fi", "esac") else at
            own_text = bool(feeds) and start == at and writes_own_text(seg, ctx, bodies)
        # The commands of a loop or an if that a pipe feeds read from it as a group's do.
        if seg[0] in ("done", "fi", "esac") and blocks and blocks.pop():
            feeds.pop()
        for word in seg:
            if word in BLOCK_OPENERS:
                blocks.append(op in ("|", "|&") and word is seg[0])
                if blocks[-1]:
                    feeds.append((start, at))
            if word not in KEYWORDS:
                break
        flow = []
        sources = feeds
        if feeds and (own_text and op in ("|", "|&") or not numbered and has_own_input(seg, bodies)):
            sources = []
        if op in ("|", "|&"):
            sources = sources + [(start, at)]
        if sources and any(map(reads_commands, seg)):
            for begin, end in sources:
                key = (begin, any(os.path.basename(w) in SHELLS for w in seg))
                since, fed[key] = fed.get(key, begin), end
                for _, words, _, others in entries[since:end]:
                    if words:
                        for each in [words] + others:
                            flow += written_text(each, ctx, bodies)
        piped = piped_text(prev, ctx, bodies) if op in ("|", "|&") and prev else []
        ctx.tested = tested_file(prev, prev_op) if op == "||" else None
        analyze_argv(seg, ctx, res, depth, bodies, piped, forked, flow)
        if len(tails) > MAX_KEPT:
            res.unsure(TOO_MANY_KEPT_REASON)
            tails = []
        for tail in tails:
            if time.monotonic() > DEADLINE:  # an eval in each of them multiplies the work
                res.unsure(KEPT_OUT_OF_TIME_REASON)
                break
            analyze_argv(tail, ctx.copy(), res, depth, bodies, piped, forked, flow)
        prev, prev_op = seg, op


# Stands in piped_text and stdin_files for text that is there and cannot be read.
UNREAD_STDIN = "\x1f__UNREAD__\x1f"


def reads_commands(word):
    name = os.path.basename(word)
    return name in SHELLS or bool(INTERPRETERS.match(name))


def written_text(seg, ctx, bodies):
    """piped_text for a command that may stand in a loop or behind zsh's `repeat N`, with the
    escapes of an echo also as zsh and dash write them."""
    while seg and (seg[0] in KEYWORDS or seg[0] in ("repeat", "coproc", "[[")):
        if seg[0] == "[[":
            seg = seg[seg.index("]]") + 1:] if "]]" in seg else []
        else:
            seg = seg[2:] if seg[0] == "repeat" else seg[1:]
    found = piped_text(seg, ctx, bodies)
    return found + [t for t in map(unescaped, found) if t not in found]


NUMBERED_INPUT = re.compile(r"[0-9]<")  # `3< f` leaves standard input alone


def outside_text(text):
    """Whether a word or a heredoc may hold what a pipe into the loop or group around it brings: a
    variable that `read` sets, a substitution, or standard input under a name."""
    return ("$" in text or "`" in text or "__SUBST__" in text or PARAM_UNSAFE in text
            or text == "-" or text.startswith(("/dev/", "/proc/")))


def has_own_input(seg, bodies):
    """Whether a heredoc, a here-string or a `<` file takes the place of that pipe."""
    given = heredoc_bodies(seg, bodies) + [
        seg[k + 1] for k, a in enumerate(seg[:-1]) if a == "__STDIN_FILE__"]
    return bool(given) and not any(map(outside_text, given))


def writes_own_text(seg, ctx, bodies):
    """Whether a command writes a text of its own, and nothing that pipe brings."""
    return bool(written_text(seg, ctx, bodies)) and not any(
        map(outside_text, seg + heredoc_bodies(seg, bodies)))


def judge_flow(flow, known, judge):
    """Judge what the commands before a pipe write: all of it as one text, and each part, since
    the guard does not know which of them run. One that cannot be read is no command; the parts
    in `known` have been judged."""
    whole = ["\n".join(flow)] if len(flow) > 1 else []
    for text in whole + list(dict.fromkeys(flow)):
        if text in known:
            continue
        try:
            judge(text)
        except ValueError:
            pass


def piped_text(seg, ctx, bodies):
    """What a command writes to the next one in a pipeline, where it can be
    read without running anything: a heredoc, echo or printf arguments, or
    the files cat reads."""
    out = list(heredoc_bodies(seg, bodies)) + stdin_files(seg, ctx)
    try:
        argv = unwrap(plain_args(seg), Result())
    except ValueError:
        return out
    if not argv:
        return out
    name, args = os.path.basename(argv[0]), argv[1:]
    if name == "echo":
        out.append(" ".join(a for a in args if not re.match(r"^-[neE]+$", a)))
    elif name == "printf":
        out.extend(a.replace("\\n", "\n") for a in args)
    elif name == "cat":
        for a in args:
            if not a.startswith("-"):
                body = read_small(a, ctx.cwd)
                out.append(body if body is not None else unread_stdin(a, ctx.cwd))
    return out


def stdin_files(seg, ctx):
    out = []
    for k, a in enumerate(seg):
        if a == "__STDIN_FILE__" and k + 1 < len(seg):
            body = read_small(seg[k + 1], ctx.cwd)
            out.append(body if body is not None else unread_stdin(seg[k + 1], ctx.cwd))
    return out


# --- databases, .env and database files, the guard's own files ---------------

# The last word of `DROP ...` that loses data. Strings and comments are taken out first; in MySQL a
# double-quoted word is a string too, elsewhere it names a table.
SQL_WIPE = re.compile(r"\bDROP\s+(?:TEMP(?:ORARY)?\s+)?(?:TABLE|DATABASE|SCHEMA)\b", re.I)
SQL_DATA = re.compile(r"'(?:[^'\\]|\\.|'')*'|--[^\n]*|/\*.*?\*/", re.S)
MYSQL_DATA = re.compile(r"\"(?:[^\"\\]|\\.|\"\")*\"|" + SQL_DATA.pattern, re.S)
# Each client, its option that takes the SQL, and its short options that take a value.
SQL_CLIENTS = {"psql": ("c", "--command", "cdfFhLopPRTUv"), "mysql": ("e", "--execute", "ehPSuD"),
               "mariadb": ("e", "--execute", "ehPSuD"), "sqlite3": (None, None, "")}
DOCKER_VALUE = ("-H", "--host", "--context", "-c", "-f", "--file", "-p", "--project-name",
                "--profile", "--env-file", "--project-directory", "-l", "--log-level",
                "--progress", "--ansi", "--parallel", "--config")
RUNNER_VALUE = ("-C", "--directory", "--project", "-P", "--env-file", "--with", "--with-requirements",
                "--with-editable", "--python", "-p", "--group", "--only-group", "--no-group", "--extra", "--package", "--index-url")
MANAGE_VALUE = ("--database", "--settings", "--pythonpath", "--verbosity", "-v")


def short_value(word, letter, valued, after):
    """The value `letter` takes in the group of short options `word`: the rest of the word, or
    `after`, the next one. None when the group does not give the letter as an option; `valued` are
    the letters that take the rest of a word as their value."""
    if not word.startswith("-") or word.startswith("--"):
        return None
    for j in range(1, len(word)):
        if word[j] == letter:
            return word[j + 1:] or after
        if word[j] in valued:
            return None
    return None


def option_values(args, letter, longs, valued):
    """Each value given to the option `letter` or to one of its long names."""
    for k, a in enumerate(args):
        after = args[k + 1] if k + 1 < len(args) else ""
        name, eq, value = a.partition("=")
        if a in longs:
            yield after
        elif eq and name in longs:
            yield value
        elif letter and short_value(a, letter, valued, after) is not None:
            yield short_value(a, letter, valued, after)


def operands(args, valued="", longs=()):
    """The words that are neither options nor their values."""
    out, k = [], 0
    while k < len(args):
        a = args[k]
        if a == "--":
            return out + args[k + 1:]
        if a.startswith("--"):
            k += 2 if a in longs else 1
        elif a.startswith("-") and len(a) > 1:
            end = next((j for j in range(1, len(a)) if a[j] in valued), None)
            k += 2 if end == len(a) - 1 else 1
        else:
            out.append(a)
            k += 1
    return out


def after_options(args, valued=DOCKER_VALUE):
    """`args` from the first word that is neither an option nor an option's value."""
    k = 0
    while k < len(args) and args[k].startswith("-"):
        k += 2 if args[k] in valued else 1
    return args[k:]


class Unread(str):
    """UNREAD_STDIN for a file too large to read whole, with its start for the database rules."""
    head = ""


def unread_stdin(path, cwd):
    """The stand-in for a file the guard did not read."""
    out = Unread(UNREAD_STDIN)
    try:
        full = os.path.join(cwd or os.getcwd(), os.path.expanduser(path))
        if stat.S_ISREG(os.stat(full).st_mode):
            with open(full, encoding="utf-8", errors="replace") as fh:
                out.head = fh.read(BODY_LIMIT)
    except Exception:
        pass
    return out


def sqlite_sql(args, ctx):
    """The SQL given to sqlite3, or none when the database is in memory or a temporary file."""
    words, sql, k = [], [], 0
    while k < len(args):
        a = args[k]
        name = "-" + a.lstrip("-")
        if a.startswith("-"):
            if name == "-cmd":
                sql += args[k + 1:k + 2]
            k += 2 if name in ("-cmd", "-init", "-separator", "-newline", "-nullvalue") else 1
        else:
            words.append(a)
            k += 1
    database = words[0] if words else ":memory:"
    path = readable_path(database, ctx)
    if database in ("", ":memory:") or (path is not None and temporary_data(path)):
        return None
    return sql + words[1:]


def client_wipes(name, args, ctx, stdin):
    """What a database client wipes, or None."""
    letter, long, valued = SQL_CLIENTS[name]
    if letter is None:
        given = sqlite_sql(args, ctx)
        if given is None:
            return None
    else:
        given = list(option_values(args, letter, (long,), valued))
    data = MYSQL_DATA if name in ("mysql", "mariadb") else SQL_DATA
    for sql in given + [getattr(s, "head", s) for s in stdin]:
        if SQL_WIPE.search(data.sub(" ", sql)):
            return "a DROP TABLE, DATABASE or SCHEMA given to %s" % name
    return None


def shell_wipes(args, stdin, depth):
    """What the text a shell in a container runs would wipe, read by the same rules."""
    mode, code = shell_mode(args)
    if mode == "script":
        return None
    texts = [code] if mode == "c" else [getattr(s, "head", s) for s in stdin]
    for text in texts:
        inside = Result()
        analyze_text(text, Ctx(None), inside, depth + 1)
        for why in inside.ask:
            if why.startswith("it wipes a database ("):
                return why[len("it wipes a database ("):-1]
        if mode == "c" and re.search(r"\b(?:psql|mysql|mariadb|sqlite3)\b", text):
            for sql in stdin:  # what is piped into the container reaches the client
                if SQL_WIPE.search(SQL_DATA.sub(" ", getattr(sql, "head", sql))):
                    return "a DROP TABLE, DATABASE or SCHEMA piped into a container"
    return None


def container_wipes(args, ctx, stdin, depth):
    """`docker exec|run ... <command>`: the first word that is a command these rules know is judged
    as that command."""
    for k, a in enumerate(args):
        inner, rest = os.path.basename(a), args[k + 1:]
        if inner in SHELLS:
            what = shell_wipes(rest, stdin, depth)
        elif (inner in SQL_CLIENTS or inner in ("dropdb", "alembic", "manage.py", "django-admin",
                                                "uv", "poetry", "pipenv") or INTERPRETERS.match(inner)):
            what = wipes_database(inner, rest, ctx, stdin, depth)
        else:
            continue
        if what:
            return what
    return None


def wipes_database(name, args, ctx, stdin, depth=0):
    """What wipes a database here, or None."""
    if name == "dropdb":
        return None if "--help" in args or "-?" in args else "dropdb"
    if name in SQL_CLIENTS:
        return client_wipes(name, args, ctx, stdin)
    if name in ("uv", "poetry", "pipenv"):
        rest = after_options(args, RUNNER_VALUE)
        if rest[:1] != ["run"]:
            return None
        rest = rest[1:]
        while rest and rest[0].startswith("-") and rest[0] not in ("-m", "--module"):
            rest = rest[2 if rest[0] in RUNNER_VALUE else 1:]
        if rest[:1] in (["-m"], ["--module"]):
            return wipes_database("python", ["-m"] + rest[1:], ctx, stdin, depth)
        return wipes_database(os.path.basename(rest[0]), rest[1:], ctx, stdin, depth) if rest else None
    if INTERPRETERS.match(name):
        module, rest = "", []
        for k, a in enumerate(args):
            value = short_value(a, "m", "cmWX", args[k + 1] if k + 1 < len(args) else "")
            if value is not None:
                module, rest = value, args[k + (1 if a.endswith(value) else 2):]
                module = "django-admin" if module == "django" else module
                break
            if not a.startswith("-") and (not k or args[k - 1] not in ("-W", "-X")):
                module, rest = os.path.basename(a), args[k + 1:]
                break
        if module in ("alembic", "django-admin", "manage.py"):
            return wipes_database(module, rest, ctx, stdin, depth)
        return None
    if name in ("alembic", "manage.py", "django-admin") and ("--help" in args or "-h" in args):
        return None
    if name == "alembic":
        words = after_options(args, ("-c", "--config", "-n", "--name", "-x"))
        return "alembic downgrade" if words[:1] == ["downgrade"] else None
    if name in ("manage.py", "django-admin"):
        words = operands(args, "v", MANAGE_VALUE)
        if words[:1] == ["flush"] or (words[:1] == ["migrate"] and words[2:3] == ["zero"]):
            return "Django's %s" % " ".join(words)
        return None
    if name in ("docker", "docker-compose", "podman"):
        rest = after_options(args)
        compose = name == "docker-compose"
        if rest[:1] == ["compose"]:
            compose, rest = True, after_options(rest[1:])
        elif rest[:1] == ["container"]:
            rest = rest[1:]
        if compose and rest[:1] == ["down"] and any(
                a == "--volumes" or (a.startswith("--volumes=") and not a.endswith("=false"))
                or short_value(a, "v", "t", "") is not None for a in rest[1:]):
            return "compose down with --volumes"
        if not compose and rest[:1] == ["volume"] and rest[1:2] in (["rm"], ["remove"], ["prune"]):
            return None if "--help" in rest else "docker volume %s" % rest[1]
        if rest[:1] in (["exec"], ["run"]):
            return container_wipes(rest[1:], ctx, stdin, depth)
    return None


def judge_database(name, args, ctx, res, stdin, depth):
    what = wipes_database(name, args, ctx, stdin, depth)
    if what:
        res.check("it wipes a database (%s)" % what)


# Names of a .env that holds no secret.
ENV_TEMPLATES = (".example", ".sample", ".template", ".dist", ".defaults", ".schema", ".d.ts",
                 ".example.md", ".sample.md", ".template.md")
DATABASE_FILE = re.compile(r"\.(?:db|db3|sqlite|sqlite3)\Z", re.I)
# Commands that print what a file holds.
PRINTERS = {"cat", "head", "tail", "less", "more", "nl", "od", "xxd", "hexdump", "strings", "bat",
            "cut", "sort", "uniq", "base64", "tac", "diff", "paste", "column", "grep", "egrep",
            "fgrep", "rg", "sed", "awk", "gawk", "jq"}
SENDERS = {"curl", "wget", "nc", "ncat", "socat", "ssh", "mail"}

# grep's and rg's options: a long one that is in neither list may take the next word, so a command
# that has one is passed rather than have its search pattern read as a file.
SEARCH_VALUED = {
    "grep": ("efmABCdD", """--regexp --file --max-count --include --exclude --exclude-dir --exclude-from
        --include-dir --context --after-context --before-context --label --devices --directories
        --binary-files --group-separator""".split()),
    "rg": ("efmABCdgtTjMEr", """--regexp --file --max-count --glob --iglob --type --type-not --type-add
        --type-clear --sort --sortr --color --colors --context --after-context --before-context
        --max-columns --max-depth --max-filesize --threads --replace --encoding --engine --pre
        --pre-glob --ignore-file --path-separator --context-separator --field-match-separator
        --field-context-separator --hyperlink-format""".split()),
}
SEARCH_FLAGS = set("""--recursive --dereference-recursive --ignore-case --line-number --extended-regexp
    --fixed-strings --perl-regexp --basic-regexp --word-regexp --line-regexp --invert-match
    --only-matching --with-filename --no-filename --no-messages --byte-offset --text --null --null-data
    --line-buffered --initial-tab --color --colour --no-ignore --hidden --smart-case --case-sensitive
    --no-heading --heading --column --no-column --pretty --multiline --multiline-dotall --json --follow
    --no-config --vimgrep --stats --trim --no-line-number --pcre2 --search-zip --unrestricted
    --one-file-system --sort-files --no-ignore-vcs""".split())
SEARCH_SILENT = {"--count", "--quiet", "--silent", "--files", "--files-with-matches",
                 "--files-without-match", "--count-matches", "--help"}
# jq's options and how many of the following words each takes.
JQ_VALUES = {"--arg": 2, "--argjson": 2, "--slurpfile": 2, "--rawfile": 2, "--indent": 1, "-L": 1,
             "--library-path": 1}


def env_file(word):
    base = os.path.basename(word.rstrip("/"))
    return ((base == ".env" or base.startswith((".env.", ".env*", ".env{")))
            and not base.endswith(ENV_TEMPLATES))


def searched_files(name, args):
    """The files grep or rg prints lines of, or None when it prints none or the guard cannot tell
    which word is the pattern."""
    valued, longs = SEARCH_VALUED["rg" if name == "rg" else "grep"]
    words, given, k = [], False, 0
    while k < len(args):
        a = args[k]
        after = args[k + 1] if k + 1 < len(args) else ""
        k += 1
        if a == "--":
            words += args[k:]
            break
        if a.startswith("--"):
            flag, eq, _ = a.partition("=")
            if flag in SEARCH_SILENT:
                return None
            given = given or flag in ("--regexp", "--file")
            if eq:
                continue
            if flag in ("--color", "--colour"):
                k += after in ("always", "never", "auto")
            elif flag in longs:
                k += 1
            elif flag not in SEARCH_FLAGS:
                return None
        elif a.startswith("-") and len(a) > 1:
            for j in range(1, len(a)):
                if a[j] in valued:
                    given = given or a[j] in "ef"
                    k += j == len(a) - 1
                    break
                if a[j] in ("cql" if name == "rg" else "cqlL"):  # rg's -L follows links
                    return None
        else:
            words.append(a)
    return words if given else words[1:]


def jq_files(args):
    """The files jq reads. Its filter is never one."""
    files, words, given, k = [], [], False, 0
    while k < len(args):
        a = args[k]
        if a in ("--args", "--jsonargs"):
            words += args[k + 1:][:0 if words or given else 1]  # the rest are strings
            break
        if a in JQ_VALUES:
            if a in ("--slurpfile", "--rawfile"):
                files += args[k + 2:k + 3]
            k += 1 + JQ_VALUES[a]
            continue
        if a == "--from-file" or short_value(a, "f", "L", "") is not None:
            given = True
            k += 2
            continue
        if not a.startswith("-"):
            words.append(a)
        k += 1
    return files + (words if given else words[1:])


def printed_files(name, args):
    """The files `name` prints, or None when this call prints nothing of them."""
    if name in ("grep", "egrep", "fgrep", "rg"):
        return searched_files(name, args)
    if name == "jq":
        return jq_files(args)
    if name == "sed":
        if any(short_value(a, "i", "ef", "") is not None or short_value(a, "I", "ef", "") is not None
               or a.startswith("--in-place") for a in args):
            return None
        words = operands(args, "efl", ("--expression", "--file"))
        given = any(True for _ in option_values(args, "e", ("--expression",), "fl")) or any(
            True for _ in option_values(args, "f", ("--file",), "el"))
        return words if given else words[1:]
    if name in ("awk", "gawk"):
        words = operands(args, "fFv", ("--file", "--field-separator", "--assign"))
        return words if any(True for _ in option_values(args, "f", ("--file",), "Fv")) else words[1:]
    if name == "diff":
        return operands(args, "xXUCI", ("--exclude", "--exclude-from", "--label"))
    return [a for a in args if not a.startswith("-")]


CURL_VALUED = "AbcCdDeEFhHKmoPQrtTuUwxXyYz"


def curl_values(args):
    """(option, value) for each curl option that reads or writes a file."""
    longs = {"--data": "d", "--data-ascii": "d", "--data-binary": "d", "--json": "d",
             "--data-urlencode": "urlencode", "--url-query": "urlencode", "--form": "F",
             "--upload-file": "T", "--header": "H", "--output": "o", "--dump-header": "D",
             "--cookie-jar": "c"}
    k = 0
    while k < len(args):
        a = args[k]
        after = args[k + 1] if k + 1 < len(args) else ""
        k += 1
        name, eq, value = a.partition("=")
        if a.startswith("--"):
            if name in longs:
                yield longs[name], value if eq else after
                k += 0 if eq else 1
        elif a.startswith("-") and len(a) > 1:
            for j in range(1, len(a)):
                if a[j] in CURL_VALUED:
                    yield a[j], a[j + 1:] or after
                    k += j == len(a) - 1
                    break


def sent_files(name, args):
    """The files `name` sends elsewhere."""
    out = []
    if name == "curl":
        for option, value in curl_values(args):
            if option == "T":
                out.append(value)
            elif option in ("d", "H") and value.startswith("@"):
                out.append(value[1:])
            elif option == "urlencode" and re.match(r"[^=@]*@", value):
                out.append(value.split("@", 1)[1])
            elif option == "F":
                found = re.match(r"[^=]*=[@<]([^;,]+)", value)
                out += [found.group(1).strip("\"'")] if found else []
    elif name == "wget":
        for longs in (("--post-file",), ("--body-file",)):
            out += option_values(args, None, longs, "")
    elif name in ("scp", "rsync"):
        words = copied(name, args)
        if words and ":" in words[-1]:
            out += words[:-1]
    return out


def copied(name, args):
    """The sources and destination of scp or rsync."""
    if name == "scp":
        return operands(args, "cDFiJloPSX")
    return operands(args, "efBTM", """--exclude --include --filter --exclude-from --include-from
        --files-from --rsh --rsync-path --port --log-file --chmod --chown --max-size --min-size
        --bwlimit --timeout --contimeout --compare-dest --copy-dest --link-dest --backup-dir --suffix
        --temp-dir --partial-dir --out-format --password-file --info --debug --block-size""".split())


def judge_leak(name, args, redirected, res):
    if name in PRINTERS or name in ("curl", "wget", "scp", "rsync"):
        args = path_braces(args)
        if args is None:
            res.unsure(TOO_MANY_BRACES)
            return
    found = list(sent_files(name, args))
    if name in PRINTERS:
        printed = printed_files(name, args)
        if printed is not None:
            found += printed + redirected
    elif name in SENDERS or not name:
        found += redirected
    found = [f for f in found if env_file(f)]
    if found:
        res.no("it prints or sends %s, which holds secrets (load it with `set -a; . ./.env; set +a`, "
               "or read .env.example)" % ", ".join(dict.fromkeys(found)))


# Besides $TMPDIR and the scratchpad, where losing a data file loses nothing kept.
SYSTEM_TEMP = ("/tmp", "/private/tmp", "/private/var/folders")
GUARD_FILES = (".claude/settings.json", ".claude/hooks", ".codex/hooks.json", ".codex/hooks",
               ".gemini/config/hooks.json", ".gemini/config/hooks")


HOME_WORD = re.compile(r"^(?:~(?=/|$)|\$(?:HOME|\{HOME\}))")


def follow_home(words, ctx):
    """Note a HOME the command sets for what follows: `HOME=x` on its own, or exported."""
    if words[:1] and words[0] in ("export", "declare", "typeset"):
        words = words[1:]
    matches = [ASSIGN.match(w) for w in words]
    if all(matches):
        for m in matches:
            if m.group(1) == "HOME":
                ctx.home = m.group(2)


def inner_context(prefix, ctx):
    """The context of a shell run with `prefix` before it: a HOME assigned there is its own."""
    inner = ctx.copy()
    for word in prefix:
        m = ASSIGN.match(word)
        if m and m.group(1) == "HOME":
            inner.home = m.group(2)
    return inner


def at_home(word, ctx):
    """`word` with ~ and $HOME read as the HOME the command set, or None when that HOME cannot be
    read."""
    if ctx.home is None or not HOME_WORD.match(word):
        return word
    if not os.path.isabs(ctx.home) or re.search(r"[$`]|__SUBST__", ctx.home):
        return None
    return HOME_WORD.sub(lambda m: ctx.home, word)


def readable_path(word, ctx):
    """The path `word` names, or None when it holds a variable or a substitution or its
    directory is unknown."""
    word = at_home(word, ctx)
    if word is None or "__SUBST__" in word or PARAM_UNSAFE in word:
        return None
    return ctx.resolve(word)


def user_home():
    """The password database's home, or HOME's where the user has no entry there."""
    try:
        return pwd.getpwuid(os.getuid()).pw_dir
    except KeyError:
        return os.path.expanduser("~")


def glob_match(pattern, path):
    """Whether the shell could expand `pattern` to `path`, its first parts: a part at a time, and
    a leading wildcard does not match a dot."""
    return all(fnmatch.fnmatchcase(name, part) and (not name.startswith(".") or part.startswith("."))
               for part, name in zip(pattern, path))


def guard_file(word, ctx, removing=False):
    """True when `word` is one of this user's own guard files, or lies in one of the guard
    directories; with `removing`, also a directory holding one. The home directory is the
    password database's, so a test with a HOME of its own is left alone."""
    path = readable_path(word, ctx)
    if path is None:
        return False
    home = user_home()
    fold = str.casefold if sys.platform == "darwin" else str
    paths = {fold(path), fold(os.path.realpath(path))}
    for name in GUARD_FILES:
        kept = os.path.join(home, name)
        for k in {fold(kept), fold(os.path.realpath(kept))}:
            for p in paths:
                if p == k or p.startswith(k + os.sep) or (removing and k.startswith(p + os.sep)):
                    return True
                if re.search(r"[*?\[]", p):
                    parts, kparts = p.split(os.sep), k.split(os.sep)
                    if (len(parts) >= len(kparts) or removing) and glob_match(parts, kparts):
                        return True
    return False


# The first class takes no comma, so a { that is never closed costs one pass.
BRACE_LIST = re.compile(r"\{([^{},]*,[^{}]*)\}")
# A longer word, or one with a blank or a quote, is text and not a path to expand.
PATH_WORD = re.compile(r"[^\s\"']{0,4096}\Z")
BRACE_LIMIT = 64


def path_braces(words):
    """`words` with each {a,b} list in a path expanded, as the shell does before the command sees
    them. None when there are more than BRACE_LIMIT further words."""
    out, limit = [], len(words) + BRACE_LIMIT
    for word in words:
        pending = [word]
        while pending:
            w = pending.pop()
            found = BRACE_LIST.search(w) if PATH_WORD.match(w) else None
            if found and w[found.start() - 1:found.start()] != "$":
                pending += [w[:found.start()] + one + w[found.end():]
                            for one in reversed(found.group(1).split(","))]
            else:
                out.append(w)
            if len(out) + len(pending) > limit:
                return None
    return out


TOO_MANY_BRACES = "its brace lists name more files than the guard judges; write them out or split the command"


def temporary_data(path):
    real = os.path.realpath(path)
    roots = temporary_roots() + [os.path.realpath(r) for r in SYSTEM_TEMP]
    return any(real.startswith(r + os.sep) for r in roots)


def judge_loss(word, ctx, res, what, only_existing=False):
    """Ask before `word`, a .env or database file outside the temporary directories, is
    overwritten, moved or deleted. A word the guard cannot read passes, as before."""
    if not (env_file(word) or DATABASE_FILE.search(word)):
        return
    if re.search(r"[$`]|__SUBST__", re.sub(r"^\$(HOME|\{HOME\})", "~", word)) or PARAM_UNSAFE in word:
        return
    path = readable_path(word, ctx)
    if path is None or temporary_data(path):
        return  # an unknown directory is as unreadable as a variable
    if only_existing and not re.search(r"[*?\[{]", path) and not os.path.lexists(path):
        return
    res.check("%s %s, a .env or database file that Git may not hold" % (what, word))


def refuse_guard_file(word, res):
    res.no("it writes, moves or deletes %s, one of the guard's own files" % word)


def judge_write(redirect, target, ctx, res):
    """A redirection that writes: `>` and its kin, or an appending one."""
    targets = path_braces([target])
    if targets is None:
        res.unsure(TOO_MANY_BRACES)
    elif any(guard_file(t, ctx) for t in targets):
        refuse_guard_file(target, res)
    elif redirect not in (">>", "&>>", "<>"):
        judge_loss(target, ctx, res, "the redirection overwrites", only_existing=True)


# What `find -exec` can run that changes a file it is given.
CHANGERS = {"rm", "mv", "unlink", "shred", "truncate", "chmod", "chown", "chgrp", "touch", "tee",
            "dd", "sed", "perl", "sh", "bash", "zsh"}


# The installed hooks, whatever else a hook directory holds.
HOOK_NAMES = ("claude-guard.py", "jarvis-guard.py")
# In the text a shell runs on what find gives it: a command that changes a file, an in-place edit,
# or a redirection onto the file.
TEXT_CHANGES = re.compile(
    r"(?:^|[;&|(\s])(?:rm|mv|unlink|shred|truncate|chmod|chown|chgrp|touch|tee|dd)(?=\s|$)"
    r"|\b(?:sed|perl)\s+-[A-Za-z]*[iI]|>\s*[\"']?(?:\$[0-9@*{]|\{\})")


def exec_changes(words):
    """Whether the command after -exec can change the files find gives it."""
    name = os.path.basename(words[0]) if words else ""
    if name in SHELLS:
        mode, code = shell_mode(words[1:])
        return mode != "c" or bool(TEXT_CHANGES.search(code))
    if name in ("sed", "perl"):
        return any(w.startswith(("-i", "-pi", "-I", "--in-place")) for w in words[1:])
    return name in CHANGERS


def may_select_guard_file(args, start, path):
    """Whether find's -name and -path tests leave a guard file below `path` to be selected. With no
    such test, or with one that is negated, they do."""
    if "!" in args or "-not" in args:
        return True
    tests = [(a, args[k + 1]) for k, a in enumerate(args[:-1])
             if a in ("-name", "-iname", "-path", "-ipath", "-wholename")]
    if not tests:
        return True
    home, root = user_home(), os.path.realpath(path)
    kept = []
    for name in GUARD_FILES:
        full = os.path.realpath(os.path.join(home, name))
        if not (full + os.sep).startswith(root.rstrip(os.sep) + os.sep):
            continue
        kept.append(full)
        if name.endswith("hooks"):
            try:
                inside = os.listdir(full)
            except OSError:
                inside = []
            kept += [os.path.join(full, n) for n in set(inside).union(HOOK_NAMES)]

    def matches(test, pattern, full):
        if test in ("-name", "-iname"):
            value = os.path.basename(full)
        else:
            value = start.rstrip("/") + full[len(root):]
        if test.startswith("-i"):
            value, pattern = value.casefold(), pattern.casefold()
        return fnmatch.fnmatchcase(value, pattern)

    either = any if "-o" in args or "-or" in args else all
    return any(either(matches(t, p, full) for t, p in tests) for full in kept)


def find_changes(args, ctx, res):
    """`find <guard directory> ... -delete`, or -exec of a command that changes files."""
    starts = []
    for a in args:
        if a.startswith(("-", "(", "!")) and a not in ("-H", "-L", "-P"):
            break
        if not a.startswith("-"):
            starts.append(a)
    changes = "-delete" in args
    for k, a in enumerate(args[:-1]):
        if a in ("-exec", "-execdir", "-ok", "-okdir"):
            end = next((j for j in range(k + 2, len(args)) if args[j] in (";", "+", "\\;")), len(args))
            changes = changes or exec_changes(args[k + 1:end])
    if not changes:
        return
    home = os.path.realpath(user_home())
    for start in starts:
        path = readable_path(start, ctx)
        if path is None or (home + os.sep).startswith(os.path.realpath(path).rstrip(os.sep) + os.sep):
            continue  # the home directory or above it holds far more than the guard's files
        if guard_file(start, ctx) or (guard_file(start, ctx, removing=True)
                                      and may_select_guard_file(args, start, path)):
            refuse_guard_file(start, res)


# The commands judge_files judges.
FILE_COMMANDS = {"rm", "unlink", "shred", "mv", "cp", "ln", "install", "rsync", "tee", "truncate", "dd",
                 "sed", "perl", "chmod", "chown", "chgrp", "touch", "curl", "wget", "find"}


def judge_files(name, args, ctx, res):
    removed, written, lost, replaced = [], [], [], []
    if name not in FILE_COMMANDS:
        return
    args = path_braces(args)
    if args is None:
        res.unsure(TOO_MANY_BRACES)
        return
    if name in ("rm", "unlink", "shred"):
        removed = lost = parse(args).pos
    elif name in ("mv", "cp", "ln", "install", "rsync"):
        into = None
        if name == "rsync":
            words = copied(name, args)
        else:
            into = next(option_values(args, "t", ("--target-directory",), "S"), None)
            words = [w for w in operands(args, "tSmog" if name == "install" else "tS",
                                         ("--target-directory", "--suffix")) if w != into]
        sources, dest = (words, into) if into else (words[:-1], words[-1] if len(words) > 1 else None)
        if dest is not None:
            written = [dest] + [os.path.join(dest, os.path.basename(w.rstrip("/"))) for w in sources]
        if name == "mv":
            removed = sources
            for w in sources:
                judge_loss(w, ctx, res, "mv moves away")
        clobbers = not any(a == "--no-clobber" or short_value(a, "n", "tS", "") is not None for a in args)
        if name in ("mv", "cp", "install") and clobbers:
            replaced = written
    elif name == "tee":
        written = operands(args)
        if not any(a == "--append" or short_value(a, "a", "", "") is not None for a in args):
            replaced = written
    elif name == "truncate":
        written = lost = parse(args, "sr", ("--size", "--reference")).pos
    elif name == "dd":
        written = [a[3:] for a in args if a.startswith("of=")]
    elif name in ("sed", "perl") and any(re.match(r"^-[A-Za-z]*i|^--in-place", a) for a in args) or (
            name == "sed" and any(a.startswith("-I") for a in args)):
        written = [a for a in args if a and not a.startswith("-")]
    elif name in ("chmod", "chown", "chgrp", "touch"):
        written = [a for a in args if not a.startswith("-")]
    elif name == "curl":
        written = [v for option, v in curl_values(args) if option in ("o", "D", "c")]
    elif name == "wget":
        written = list(option_values(args, "O", ("--output-document",), "oOaiBtTwQPUeADRIX"))
    elif name == "find":
        find_changes(args, ctx, res)
    for w in removed:
        if guard_file(w, ctx, removing=True):
            refuse_guard_file(w, res)
    for w in written:
        if guard_file(w, ctx):
            refuse_guard_file(w, res)
    for w in lost:
        judge_loss(w, ctx, res, "%s destroys" % name)
    for w in replaced:
        if name == "cp" and ctx.tested is not None and w == ctx.tested:
            continue  # it runs only when the file is not there
        if not os.path.isdir(readable_path(w, ctx) or ""):
            what = "cp (`cp -n` keeps a file that is there) overwrites" if name == "cp" else "%s overwrites" % name
            judge_loss(w, ctx, res, what, only_existing=True)


PATCH_PATH = re.compile(r"^\*\*\* (Add File|Update File|Delete File|Move to): (.+?)\s*$", re.M)


def tested_file(words, op):
    """The path `test -f X`, `[ -f X ]` or `[[ -f X ]]` asks about. Only a test that
    starts its list tells: after `x &&` it may not have run, and a ! or a group may negate it."""
    closing = {"test": [], "[": ["]"], "[[": ["]]"]}.get(words[0] if words else None)
    if (op not in (None, ";", "&", "{") or closing is None or words[3:] != closing
            or words[1:2] not in (["-f"], ["-e"], ["-s"])):
        return None
    return words[2] if len(words) > 2 else None


def judge_patch(patch, ctx, res):
    """apply_patch: the files its headers name."""
    for kind, path in PATCH_PATH.findall(patch):
        if guard_file(path, ctx, removing=kind == "Delete File"):
            refuse_guard_file(path, res)
        elif kind == "Delete File":
            judge_loss(path, ctx, res, "the patch deletes")


# --- commands ---------------------------------------------------------------

ASSIGN = re.compile(r"^([A-Za-z_][A-Za-z0-9_]*)=(.*)$", re.S)
SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "mksh", "fish"}
INTERPRETERS = re.compile(r"^(python[0-9.]*|node|nodejs|deno|bun|ruby|perl|php)$")


def check_assignment(name, value, res):
    up = name.upper()
    if is_identity_var(name):
        res.override("sets %s" % name)
    if up == "GIT_CONFIG_PARAMETERS":
        if PARAM_UNSAFE in value:
            res.unsure(PARAM_UNSAFE_REASON)
        elif "hookspath" in value.lower():
            res.no("GIT_CONFIG_PARAMETERS sets core.hooksPath, which skips Git hooks")
    if up.startswith("GIT_CONFIG_KEY_"):
        if PARAM_UNSAFE in value:
            res.unsure(PARAM_UNSAFE_REASON)
        elif value.lower() == "core.hookspath":
            res.no("GIT_CONFIG_KEY_* sets core.hooksPath, which skips Git hooks")
    if up == "HUSKY":
        if PARAM_UNSAFE in value:
            res.unsure(PARAM_UNSAFE_REASON)
        elif value == "0":
            res.no("HUSKY=0 skips Git hooks")


def heredoc_bodies(argv, bodies):
    found = []
    for a in argv:
        m = re.match(r"^__HEREDOC_(\d+)__$", a)
        if m and int(m.group(1)) < len(bodies):
            found.append(bodies[int(m.group(1))])
    for k, a in enumerate(argv):
        if a == "__HERESTRING__" and k + 1 < len(argv):
            found.append(argv[k + 1])
    return found


def plain_args(argv):
    out, skip = [], False
    for a in argv:
        if skip:
            skip = False
            continue
        if a in ("__HERESTRING__", "__STDIN_FILE__"):
            skip = True
            continue
        if re.match(r"^__HEREDOC_\d+__$", a):
            continue
        out.append(a)
    return out


# Wrappers that run the command after their own options, and which of those
# options take a value (short options may also carry it attached: -n1, -oL).
WRAPPERS = {
    "command": ("", ()), "builtin": ("", ()), "nohup": ("", ()),
    "noglob": ("", ()), "time": ("", ()),
    "nocorrect": ("", ()), "-": ("", ()),  # zsh precommand modifiers
    "exec": ("a", ()),
    "sudo": ("ugCDhprtUTR", ("--user", "--group", "--close-from", "--chdir", "--host",
                             "--prompt", "--role", "--type", "--other-user",
                             "--command-timeout", "--chroot")),
    "doas": ("uC", ()),
    "nice": ("n", ("--adjustment",)),
    "timeout": ("sk", ("--signal", "--kill-after")),
    "stdbuf": ("ioe", ("--input", "--output", "--error")),
    "xargs": ("InPLdEsa", ("--max-args", "--max-procs", "--max-lines", "--delimiter",
                            "--eof", "--max-chars", "--arg-file", "--replace", "--process-slot-var")),
    "env": ("uCS", ("--unset", "--chdir", "--split-string")),
}


def strip_options(name, argv, res):
    """Drop a wrapper's own options; return (rest, value of env -S or None)."""
    short_vals, long_vals = WRAPPERS[name]
    split = None
    while argv:
        a = argv[0]
        if PARAM_UNSAFE in a:
            res.unsure(PARAM_UNSAFE_REASON)
            return argv, split
        if a == "--":
            return argv[1:], split
        if name == "env" and a == "-":
            res.override("env - (an empty environment)")
            argv = argv[1:]
            continue
        if name == "env" and ASSIGN.match(a):
            m = ASSIGN.match(a)
            check_assignment(m.group(1), m.group(2), res)
            argv = argv[1:]
            continue
        if name == "nice" and re.match(r"^-\d+$", a):
            argv = argv[1:]
            continue
        if a.startswith("--") and len(a) > 2:
            opt, eq, val = a.partition("=")
            if opt in long_vals and not eq:
                val, argv = (argv[1] if len(argv) > 1 else ""), argv[1:]
            if PARAM_UNSAFE in val:
                res.unsure(PARAM_UNSAFE_REASON)
            if opt == "--split-string":
                split = val
            if name == "env" and opt == "--unset" and is_identity_var(val):
                res.override("env --unset %s" % val)
            if name == "env" and opt == "--ignore-environment":
                res.override("env --ignore-environment")
            argv = argv[1:]
            continue
        if a.startswith("-") and len(a) > 1:
            letter = a[1]
            if name == "env":
                # A cluster such as -iu VAR: flags, then an option that takes
                # the rest of the word, or the next word, as its value.
                nxt_val = False
                for j, ch in enumerate(a[1:], 1):
                    if ch == "i":
                        res.override("env -i")
                    if ch in short_vals:
                        val = a[j + 1:] if len(a) > j + 1 else (argv[1] if len(argv) > 1 else "")
                        nxt_val = len(a) == j + 1
                        if PARAM_UNSAFE in val:
                            res.unsure(PARAM_UNSAFE_REASON)
                        if ch == "S":
                            split = val
                        if ch == "u" and is_identity_var(val):
                            res.override("env -u %s" % val)
                        break
                argv = argv[2:] if nxt_val else argv[1:]
                continue
            if name in ("sudo", "doas") and letter not in short_vals:
                end = next((j for j in range(2, len(a)) if a[j] in short_vals), None)
                argv = argv[2:] if end == len(a) - 1 else argv[1:]
                continue
            if letter in short_vals:
                val = a[2:] if len(a) > 2 else (argv[1] if len(argv) > 1 else "")
                if PARAM_UNSAFE in val:
                    res.unsure(PARAM_UNSAFE_REASON)
                argv = argv[1:] if len(a) > 2 else argv[2:]
            else:
                argv = argv[1:]
            continue
        return argv, split
    return argv, split


def unwrap(argv, res, seen=None):
    """Strip assignments and wrapper commands; return the real argv. The
    wrappers' names, and "=" for each assignment, are added to `seen` when
    it is given."""
    while argv:
        m = ASSIGN.match(argv[0])
        if m:
            check_assignment(m.group(1), m.group(2), res)
            if seen is not None:
                seen.append("=")  # an assignment before the command
            argv = argv[1:]
            continue
        if argv[0].startswith("=") and len(argv[0]) > 1:
            if seen is not None:
                seen.append("=cmd")  # zsh EQUALS: =rm runs the rm found on PATH
            argv = [argv[0][1:]] + argv[1:]
            continue
        name = os.path.basename(argv[0])
        if name not in WRAPPERS:
            return argv
        if seen is not None:
            seen.append(name)
        argv, split = strip_options(name, argv[1:], res)
        if split is not None:
            argv = shlex.split(split_substs(split)) + argv  # and unwrap what it split, too
        if name == "timeout" and argv:
            if PARAM_UNSAFE in argv[0]:
                res.unsure(PARAM_UNSAFE_REASON)
            argv = argv[1:]  # the duration
        if argv and argv[0].startswith("-"):
            raise ValueError("unrecognised %s option %s" % (name, argv[0]))
    return argv


BRACE_EXPANSION = re.compile(r"\{.*(?:,|\.\.).*\}", re.S)


def analyze_argv(argv, ctx, res, depth, bodies, piped=(), forked=False, flow=()):
    wrappers = []
    array = bool(argv) and argv[0] == ARRAY_VALUE  # read as commands all the same
    if array:
        argv = argv[1:]
    while argv and (argv[0] in KEYWORDS or argv[0] in ("repeat", "coproc", "[[")):
        if argv[0] == "[[":  # zsh: if [[ ... ]] cmd, with no separator
            res.not_rm = True
            argv = argv[argv.index("]]") + 1:] if "]]" in argv else []
            continue
        if argv[0] in ("repeat", "coproc"):  # zsh: repeat N cmd, coproc cmd
            wrappers.append(argv[0])
            if argv[0] == "repeat" and not re.fullmatch(r"[0-9]+", argv[1] if len(argv) > 1 else ""):
                res.unsure("the repeat count is not a plain number, and zsh evaluates it as "
                           "arithmetic, which can run commands")
            argv = argv[2:] if argv[0] == "repeat" else argv[1:]
            continue
        if argv[0] == "time":
            wrappers.append("time")
            argv = argv[1:]
            while argv and argv[0] in ("-p", "--"):  # time's own options, not the command
                stop, argv = argv[0] == "--", argv[1:]
                if stop:
                    break
            continue
        argv = argv[1:]
    if not argv or argv[0] in ("for", "case", "select", "function"):
        if argv:
            res.not_rm = True
        if argv and argv[0] == "function" and any(
                "__SUBST__" in w or PARAM_UNSAFE in w or (w.startswith("{") and len(w) > 1)
                for w in argv[1:]):
            # function >o {rm -rf x;} is an anonymous function in zsh: its body runs.
            res.unsure("a substitution or a { directly followed by a word after `function` can "
                       "be the body zsh runs, which the guard does not read; write "
                       "`function name { cmd; }`")
        return
    stdin = heredoc_bodies(argv, bodies) + stdin_files(argv, ctx) + list(piped)
    redirected = [argv[k + 1] for k, a in enumerate(argv[:-1]) if a == "__STDIN_FILE__"]
    words = plain_args(argv)
    judge_git_env(words, ctx, res, depth)
    follow_home(words, ctx)
    argv = unwrap(words, res, wrappers)
    prefix = words[:max(len(words) - len(argv), 0)]
    name = os.path.basename(argv[0]) if argv else ""
    if name != "rm":
        res.not_rm = True  # anything else in the line could change an rm target first
    if not argv:
        judge_leak("", [], redirected, res)  # zsh prints a file redirected to no command
        return
    if PARAM_UNSAFE in argv[0]:
        res.unsure(PARAM_UNSAFE_REASON)
        return
    if substituted_name(argv[0]):
        res.unsure(SUBST_NAME_REASON)
        return
    if argv[0].startswith("{") and len(argv[0]) > 1:
        # zsh reads {touch M} as a brace group when the { is joined to the next
        # word, and shlex sees one word "{touch". Brace expansion is no
        # alternative reading in zsh, which does not expand {a,b} in command position;
        # bash does expand it, which is one more reason to refuse.
        res.unsure("a { directly followed by a word starts a brace group in zsh (`{rm -rf x}` "
                   "runs rm), which the guard does not read; write `{ cmd; }` with a space "
                   "and a `;`")
        return
    if not array and BRACE_EXPANSION.search(re.sub(r"\$\{[^{}]*\}", "$", argv[0])):
        res.unsure("the command name holds a brace expansion (rm{,} runs rm), so the guard "
                   "cannot tell what runs; write the command out")
        return
    args = argv[1:]
    if Word in map(type, args):
        made = [expanded_word(word) for word in args]
        if None in made and (name in INSPECTED_CMDS or reads_commands(name)):
            res.unsure(BRACE_REASON)
        args = [each for word, words in zip(args, made) for each in words or [word]]
    judge_database(name, args, ctx, res, stdin, depth)
    judge_leak(name, args, redirected, res)
    judge_files(name, args, ctx, res)
    if name == "apply_patch":  # run through the shell, its patch is an argument or stdin
        for text in args + stdin:
            judge_patch(text, ctx, res)

    if name in ("cd", "pushd", "popd"):
        other = [w for w in wrappers if w not in CD_KEEPS_BUILTIN]
        if other:
            res.unsure("%s behind %s may not change the shell's directory, so the guard cannot "
                       "tell where the next command runs" % (name, other[0]))
            return
        if forked:
            res.unsure("%s in a pipeline or behind & runs in a subshell and does not change the "
                       "shell's directory, so the guard cannot tell where the next command runs"
                       % name)
            return
        follow_cd(name, [a for a in args if a not in ("-P", "-L", "-e", "-@")], ctx)
        return
    if (name in SHELLS or name in INSPECTED_CMDS or INTERPRETERS.match(name)) and any(PARAM_UNSAFE in a for a in args):
        res.unsure(PARAM_UNSAFE_REASON)
        return
    if name in SHELLS:
        mode, code = shell_mode(args)
        texts = [code] if mode == "c" else (stdin if mode == "stdin" else [])
        for text in texts:
            analyze_text(text, inner_context(prefix, ctx), res, depth + 1)
        if mode == "stdin":
            judge_flow(flow, stdin,
                       lambda text: analyze_text(text, inner_context(prefix, ctx), res, depth + 1))
        return
    if name == "eval":
        analyze_text(" ".join(args), ctx, res, depth + 1)
        return
    if name == "trap":
        action = [a for a in args if a != "--" and not re.match(r"^-[lp]$", a)]
        if action:
            analyze_text(action[0], ctx.copy(), res, depth + 1)
        return
    if name == "unset":
        for a in args:
            if not a.startswith("-") and is_identity_var(a):
                res.override("unset %s" % a)
        return
    if name in ("export", "declare", "typeset", "local", "readonly"):
        for a in args:
            m = ASSIGN.match(a)
            if m:
                check_assignment(m.group(1), m.group(2), res)
            elif PARAM_UNSAFE in a:
                res.unsure(PARAM_UNSAFE_REASON)
        return
    if INTERPRETERS.match(name):
        inline = interpreter_code(args)
        reads_stdin = not inline and not [a for a in args if not a.startswith("-")] or "-" in args
        for code in inline + (stdin if reads_stdin else []):
            analyze_code(code, ctx, res, depth + 1)
        if reads_stdin:
            judge_flow(flow, stdin, lambda text: analyze_code(text, ctx.copy(), res, depth + 1))
        return
    if name.startswith("git-") and name[4:] in GIT_BUILTINS:
        analyze_git([name[4:]] + args, ctx, res, depth)  # git-push, from git's own directory
    if name == "git":
        analyze_git(args, ctx, res, depth)
    elif name == "gh":
        analyze_gh(args, ctx, res, stdin)
    elif name == "rm":
        analyze_rm(args, res, wrappers, argv[0])
    elif name == "find":
        analyze_find(args, ctx, res, depth, bodies)


# Wrappers, and "=" for an assignment, after which cd is still zsh's builtin.
CD_KEEPS_BUILTIN = ("builtin", "noglob", "nocorrect", "-", "time", "=")


def go_from_home(target, ctx):
    """cd to `target`, where ~ and $HOME are the HOME the command set."""
    target = at_home(target, ctx)
    if target is None:
        ctx.prev, ctx.cwd = ctx.cwd, None
    else:
        ctx.go(target)


def follow_cd(name, args, ctx):
    if name == "popd":
        ctx.prev, ctx.cwd = ctx.cwd, (ctx.stack.pop() if ctx.stack else None)
    elif name == "pushd":
        if not args or args[0].startswith(("+", "-")):
            ctx.prev, ctx.cwd = ctx.cwd, None  # a rotation the analysis does not follow
        else:
            ctx.stack.append(ctx.cwd)
            go_from_home(args[0], ctx)
    elif not args:
        go_from_home("~", ctx)
    elif args[0] == "-":
        ctx.prev, ctx.cwd = ctx.cwd, ctx.prev
    else:
        go_from_home(args[0], ctx)


SHELL_VALUE_OPTIONS = {"-o", "+o", "-O", "+O", "--rcfile", "--init-file"}


def shell_mode(args):
    """("c", code) for sh -c CODE, ("stdin", None) when the shell reads its
    commands from standard input, ("script", path) when it runs a file."""
    k = 0
    while k < len(args):
        a = args[k]
        if a in SHELL_VALUE_OPTIONS:
            k += 2
            continue
        if a == "--":
            return ("script", args[k + 1]) if k + 1 < len(args) else ("stdin", None)
        if re.match(r"^-[A-Za-z]*c[A-Za-z]*$", a):
            j = k + 1
            while j < len(args) and args[j].startswith(("-", "+")):
                j += 2 if args[j] in SHELL_VALUE_OPTIONS else 1
            return ("c", args[j]) if j < len(args) else ("stdin", None)
        if re.match(r"^-[A-Za-z]*s[A-Za-z]*$", a):
            return "stdin", None
        if not a.startswith(("-", "+")):
            return "script", a
        k += 1
    return "stdin", None


def interpreter_code(args):
    out = []
    for k, a in enumerate(args):
        if a in ("-c", "-e", "-E", "--eval", "-p", "--print", "-r") and k + 1 < len(args):
            out.append(args[k + 1])
        elif re.match(r"^-[A-Za-z]*[ce]$", a) and k + 1 < len(args):
            out.append(args[k + 1])
    return out


CODE_DELETE = re.compile(
    r"rmtree|rm_rf|rm_r\b|FileUtils\.rm|removedirs|"
    r"rmSync\([^)]*recursive|fs\.rm\(|promises\.rm\(|rimraf|remove_tree")
STRING = re.compile(r"'((?:[^'\\]|\\.)*)'|\"((?:[^\"\\]|\\.)*)\"", re.S)
LIST_OF_STRINGS = re.compile(
    r"\[\s*((?:['\"][^'\"]*['\"]\s*,\s*)+['\"][^'\"]*['\"])\s*,?\s*\]")


# A program and its arguments: execFileSync("find", [".", "-delete"]), or one list that also
# holds something other than strings, as in ["git", "push", "--force", branch].
PROGRAM_AND_LIST = re.compile(r"(['\"])([\w./-]+)\1\s*,\s*\[([^\[\]]*)\]")
PROGRAM_IN_LIST = re.compile(r"\[\s*(['\"])([\w./-]*\b(?:git|gh|rm|find))\1\s*,([^\[\]]*)\]")
LIST_ITEM = re.compile(r"'([^']*)'|\"([^\"]*)\"|[^,\s][^,]*")
ESCAPE = re.compile(r"\\(?:x([0-9a-fA-F]{2})|u([0-9a-fA-F]{4})|([0-7]{1,3})|(.))", re.S)
ESCAPE_READ = {"n": "\n", "t": "\t", "r": "\r", "\n": ""}


def unescaped(text):
    """A string of code, or what echo is given, with its escapes read."""
    def read(m):
        if m.group(4) is not None:
            return ESCAPE_READ.get(m.group(4), m.group(4))
        return chr(int(m.group(1) or m.group(2) or m.group(3), 8 if m.group(3) else 16))
    return ESCAPE.sub(read, text) if "\\" in text else text


SPAWNS = re.compile(
    r"subprocess|os\.system|os\.popen|os\.exec|os\.spawn|pty\.spawn|child_process|"
    r"execSync|execFile|spawnSync|\bspawn\(|\bsystem\(|Open3|IO\.popen|"
    r"Deno\.Command|Bun\.spawn|\$\.spawn|shell_exec|passthru|proc_open")


CODE_NAMES = re.compile(r"\b(git|gh|rm|find)\b")


def analyze_code(code, ctx, res, depth):
    global CODE_STRING
    # A string is data unless the code can hand it to a process: a script
    # that edits a document about `git rm` is not running `git rm`. Deletion
    # is judged on the code with its strings taken out, for the same reason.
    if CODE_DELETE.search(STRING.sub('""', code)):
        res.no("code deletes a directory tree")
    if not SPAWNS.search(code):
        return
    for m in LIST_OF_STRINGS.finditer(code):
        words = [w[1:-1] for w in re.findall(r"'[^']*'|\"[^\"]*\"", m.group(1))]
        if words:
            analyze_argv(words, ctx, res, depth, [])
    for pattern in (PROGRAM_AND_LIST, PROGRAM_IN_LIST):
        for m in pattern.finditer(code):
            # An item that is no string is a value the guard does not know, as $x is in a shell.
            words = [w.group(1) if w.group(1) is not None else w.group(2) if w.group(2) is not None
                     else "$_" for w in LIST_ITEM.finditer(m.group(3))]
            analyze_argv([m.group(2)] + words, ctx.copy(), res, depth, [])
    began = ctx.copy()
    strings = [m.group(1) if m.group(1) is not None else m.group(2) for m in STRING.finditer(code)]
    for s in strings:
        read = unescaped(s)
        if CODE_NAMES.search(s) or CODE_NAMES.search(read):
            outer, CODE_STRING = CODE_STRING, True
            # An added reading gets its own ctx, or a cd in the string would count twice.
            readings = [(CODE_SHIFT.sub(" ", s), ctx.copy())]
            if read != s:
                readings.append((read, ctx.copy()))
            if ctx.cwd != began.cwd:  # each call starts where the code does, after a cd too
                readings.append((read, began.copy()))
            if s != readings[0][0]:
                readings.append((s, ctx))
            else:
                readings[0] = (s, ctx)
                readings.reverse()  # the others first: ctx follows a cd in the string
            try:
                for reading, where in readings:
                    try:
                        analyze_text(reading, where, res, depth + 1)
                    except ValueError:
                        pass
            finally:
                CODE_STRING = outer


# --- options ------------------------------------------------------------------

class Opts:
    def __init__(self):
        self.short = set()
        self.long = []        # (name, value or None)
        self.pos = []
        self.dashdash = False


def parse(args, short_vals="", long_vals=()):
    o = Opts()
    k = 0
    while k < len(args):
        a = args[k]
        if o.dashdash:
            o.pos.append(a)
        elif a == "--":
            o.dashdash = True
        elif a.startswith("--"):
            name, eq, val = a.partition("=")
            if not eq and name in long_vals and k + 1 < len(args):
                val = args[k + 1]
                k += 1
            o.long.append((name, val if eq or name in long_vals else None))
        elif a.startswith("-") and len(a) > 1 and not re.match(r"^-\d", a):
            for j, ch in enumerate(a[1:]):
                if ch in short_vals:
                    if j + 2 == len(a) and k + 1 < len(args):
                        k += 1
                    break
                o.short.add(ch)
        else:
            o.pos.append(a)
        k += 1
    return o


def has_long(o, full, minlen):
    """True for `full`, an unambiguous prefix of it (git accepts those), or a
    longer option that extends it (--force-with-lease extends --force)."""
    for name, _ in o.long:
        if name.startswith(full) or (len(name) >= minlen and full.startswith(name)):
            return True
    return False


# --- git ----------------------------------------------------------------------

GIT_BUILTINS = set("""
add am annotate apply archive bisect blame branch bundle cat-file check-attr
check-ignore check-mailmap check-ref-format checkout checkout-index cherry
cherry-pick citool clean clone column commit commit-graph commit-tree config
count-objects credential describe diff diff-files diff-index diff-tree
difftool fetch fetch-pack filter-branch fmt-merge-msg for-each-ref
for-each-repo format-patch fsck gc get-tar-commit-id grep gui hash-object help
hook index-pack init instaweb interpret-trailers log ls-files ls-remote
ls-tree mailinfo mailsplit maintenance merge merge-base merge-file merge-index
merge-tree mergetool mktag mktree multi-pack-index mv name-rev notes pack-objects
pack-redundant pack-refs patch-id prune prune-packed pull push range-diff
read-tree rebase reflog remote repack replace request-pull rerere reset restore
rev-list rev-parse revert rm send-email send-pack shortlog show show-branch
show-index show-ref sparse-checkout stash status stripspace submodule switch
symbolic-ref tag unpack-file unpack-objects update-index update-ref
update-server-info var verify-commit verify-pack verify-tag version whatchanged
worktree write-tree filter-repo lfs
""".split())

GIT_GLOBAL_VALUE = {"-C", "-c", "--git-dir", "--work-tree", "--namespace",
                    "--config-env", "--exec-path", "--super-prefix", "--list-cmds"}


IDENTITY_GIT_KEY = re.compile(r"^(credential\.|url\.|core\.sshcommand$|http\.)")


def git_identity_key(key, res):
    if IDENTITY_GIT_KEY.match(key.lower()):
        res.override("git -c %s" % key)


def git_config_key(key, res, persistent=False, unset=False):
    k = key.lower()
    if k == "core.hookspath":
        if unset:
            res.no("unsetting core.hooksPath turns Git hooks off")
        elif persistent:
            res.check("changing core.hooksPath decides which Git hooks run")
        else:
            res.no("a one-off core.hooksPath override skips Git hooks")
    elif re.match(r"^remote\..+\.(url|pushurl)$", k):
        res.no("it rewrites a Git remote URL")
    elif re.match(r"^url\..+\.(insteadof|pushinsteadof)$", k):
        res.no("it rewrites Git remote URLs through insteadOf")


# Read in the whole command's text: the variable reaches a `$(...)`, an eval or a program the
# command starts, and following it to each of them misses one. git's --git-dir is read from
# its arguments instead, in analyze_git.
NAMES_REPOSITORY = re.compile(r"\bGIT_DIR\+?=")
REPOSITORY_NAMED = False  # set for each command judged


def run_git(directory, *args):
    left = DEADLINE - time.monotonic()
    if directory is None or left <= 0:
        return None
    try:
        p = subprocess.run(["git", "-C", directory] + list(args),
                           capture_output=True, text=True, timeout=min(2.0, left))
        return p.stdout.strip() if p.returncode == 0 else None
    except Exception:
        return None


def git_lines(directory, *args):
    out = run_git(directory, *args)
    return [line for line in (out or "").split("\n") if line]


# Settings and variables whose value Git runs as a command.
GIT_COMMAND_KEY = re.compile(
    r"^(?:core\.(?:pager|editor|sshcommand|askpass|fsmonitor|gitproxy)|pager\..+|sequence\.editor|"
    r"diff\.external|interactive\.difffilter|credential\.(?:.+\.)?helper|gpg\.(?:.+\.)?program|"
    r"(?:diff|difftool|mergetool|merge|filter|browser|man|trailer)\..+\."
    r"(?:cmd|command|textconv|driver|clean|smudge|process))$")
GIT_COMMAND_ENV = {"GIT_EDITOR", "GIT_SEQUENCE_EDITOR", "GIT_PAGER", "PAGER", "EDITOR", "VISUAL",
                   "GIT_SSH", "GIT_SSH_COMMAND", "GIT_EXTERNAL_DIFF", "GIT_ASKPASS"}


def judge_run(what, text, ctx, res, depth, setting=False, later=False):
    """Judge a text Git is told to run. A `setting` names a program, often through a variable or
    a lookup (`${EDITOR:-vim}`), so one the guard cannot read passes. With `later` too, it only
    defines what a later command runs, and nothing is asked."""
    found = Result()
    try:
        analyze_text(text, ctx.copy(), found, depth + 1)
    except ValueError as exc:
        found.unsure("the guard could not parse it (%s)" % exc)
    for why in found.deny:
        if why not in found.unreadable:
            res.no("%s: %s" % (what, why))
        elif not setting:
            res.unsure("%s: %s" % (what, why))
    if not later:
        for why in found.ask:
            res.check("%s: %s" % (what, why))
        for write in found.writes:
            if write != "gh auth git-credential":  # a credential helper: a fetch asks it too
                res.github_write(write)


def judge_git_env(words, ctx, res, depth):
    for word in words:
        name, _, value = word.partition("=")
        if value and name in GIT_COMMAND_ENV:
            judge_run("%s names a command" % name, value, ctx, res, depth, setting=True)


def judge_config(o, ctx, res, depth):
    """`git config <key> <value>` where the value is a command: an alias, a pager, an editor."""
    words = o.pos[1:] if o.pos[:1] == ["set"] else o.pos
    if (len(words) < 2 or words[0] in ("get", "unset", "list")
            or any(n.startswith(("--get", "--unset")) for n, _ in o.long)):
        return
    key, value = words[0], words[1]
    if key.lower().startswith("alias."):
        ctx.aliases[key.lower()] = value
        text = value[1:] if value.startswith("!") else "git " + value
        judge_run("the git alias %s" % key[6:], text, ctx, res, depth, setting=True, later=True)
    elif GIT_COMMAND_KEY.match(key.lower()):
        judge_run("git config %s names a command" % key, value.lstrip("!"), ctx, res, depth,
                  setting=True)


def run_values(args, letter, long, minlen):
    """The values of an option given as -xV, -x V, -ix V, --exec=V, --exec V or a prefix of it."""
    out = []
    for k, a in enumerate(args):
        following = args[k + 1] if k + 1 < len(args) else ""
        if a.startswith("--"):
            name, eq, value = a.partition("=")
            if len(name) >= minlen and long.startswith(name):
                out.append(value if eq else following)
        elif a.startswith("-") and letter in a[1:]:
            out.append(a[a.index(letter, 1) + 1:] or following)
    return out


def judge_git_runs(sub, rest, ctx, res, depth):
    """The commands `rebase --exec`, `bisect run`, `submodule foreach` and `difftool -x` run."""
    texts = []
    if sub == "rebase":
        texts = run_values(rest, "x", "--exec", 4)
    elif sub == "difftool":
        texts = run_values(rest, "x", "--extcmd", 5)
    elif (sub == "bisect" and rest[:1] == ["run"]) or (sub == "submodule" and "foreach" in rest):
        words = rest[rest.index("foreach" if sub == "submodule" else "run") + 1:]
        while words and words[0].startswith("-"):
            words = words[1:]
        texts = words if len(words) == 1 else [" ".join(map(shlex.quote, words))]
    for text in texts:
        judge_run("git %s runs a command" % sub, text, ctx, res, depth)


def analyze_git(args, ctx, res, depth, alias_depth=0, overrides=None):
    global REPOSITORY_NAMED
    directory = ctx.cwd
    overrides = dict(overrides or {})  # -c settings, which aliases can come from
    k = 0
    while k < len(args) and args[k].startswith("-"):
        a = args[k]
        name, eq, val = a.partition("=")
        if name in GIT_GLOBAL_VALUE and not eq:
            val = args[k + 1] if k + 1 < len(args) else ""
            k += 1
        if name == "--git-dir":
            REPOSITORY_NAMED = True
        if name == "-C":
            directory = Ctx(directory).resolve(val)
        elif name == "-c":
            key, _, value = val.partition("=")
            overrides[key.lower()] = value
            if GIT_COMMAND_KEY.match(key.lower()):
                judge_run("git -c %s names a command" % key, value.lstrip("!"), ctx, res, depth,
                          setting=True)
            git_config_key(key, res)
            git_identity_key(key, res)
        elif name == "--config-env":
            git_config_key(val.partition("=")[0], res)
            git_identity_key(val.partition("=")[0], res)
        k += 1
    if k >= len(args):
        return
    sub, rest = args[k], args[k + 1:]

    if sub not in GIT_BUILTINS:
        key = "alias." + sub.lower()
        alias = overrides.get(key, ctx.aliases.get(key))
        if alias is None:
            alias = run_git(directory, "config", "--get", key)
        if not alias:
            return
        if alias_depth >= MAX_ALIAS_DEPTH:
            res.no("git alias %s is %d aliases deep, deeper than the guard follows"
                   % (sub, alias_depth))
            return
        if alias.startswith("!"):
            analyze_text(alias[1:] + " " + " ".join(shlex.quote(r) for r in rest),
                         Ctx(directory, aliases=ctx.aliases), res, depth + 1)
        else:
            analyze_git(shlex.split(alias) + rest, Ctx(directory, aliases=ctx.aliases), res, depth,
                        alias_depth + 1, overrides)
        return

    o = parse(rest, *GIT_VALUES.get(sub, ("", ())))
    if has_long(o, "--no-verify", len("--no-veri")):
        res.no("git %s --no-verify skips Git hooks" % sub)

    inside = Ctx(directory, aliases=ctx.aliases)
    judge_git_runs(sub, rest, inside, res, depth)
    if sub == "config":
        judge_config(o, inside, res, depth)

    rule = GIT_RULES.get(sub)
    if rule:
        rule(o, directory, res)


GIT_VALUES = {
    "push": ("o", ("--repo", "--receive-pack", "--exec", "--push-option")),
    "commit": ("mFCctu", ("--message", "--file", "--reuse-message", "--reedit-message",
                          "--template", "--author", "--date", "--fixup", "--squash",
                          "--trailer", "--cleanup", "--pathspec-from-file")),
    "branch": ("tu", ("--track", "--set-upstream-to", "--contains", "--no-contains",
                      "--merged", "--no-merged", "--points-at", "--format", "--sort")),
    "tag": ("mFu", ("--message", "--file", "--local-user", "--contains", "--points-at",
                    "--format", "--sort", "--cleanup")),
    "checkout": ("bB", ("--orphan", "--conflict", "--pathspec-from-file")),
    "switch": ("cC", ("--create", "--force-create", "--orphan", "--conflict")),
    "restore": ("s", ("--source", "--pathspec-from-file", "--conflict")),
    "reset": ("", ("--pathspec-from-file",)),
    "clean": ("e", ("--exclude",)),
    "stash": ("m", ("--message", "--pathspec-from-file")),
    "worktree": ("b", ("--reason",)),
    "config": ("f", ("--file", "--blob", "--type", "--default", "--comment", "--value")),
}


def push_rule(o, directory, res):
    if has_long(o, "--force", len("--for")) or "f" in o.short:
        res.no("git push --force rewrites remote history")
    if has_long(o, "--mirror", len("--mi")):
        res.no("git push --mirror can delete and rewrite remote refs")
    if has_long(o, "--delete", len("--de")) or "d" in o.short:
        res.no("git push --delete deletes a remote ref")
    if has_long(o, "--prune", len("--pru")):
        res.no("git push --prune deletes remote refs")
    repo_opt = [v for n, v in o.long if n == "--repo" and v]
    remote = repo_opt[-1] if repo_opt else (o.pos[0] if o.pos else None)
    refspecs = o.pos if repo_opt else o.pos[1:]
    if has_long(o, "--dry-run", 4) or "n" in o.short:
        return  # a dry run sends nothing
    for spec in refspecs:
        if spec.startswith("+"):
            res.no("a +refspec force-pushes")
        if spec.startswith(":"):
            res.no("pushing an empty source deletes the remote ref %s" % spec[1:])
    current = run_git(directory, "symbolic-ref", "--short", "-q", "HEAD")
    if remote is None:
        remote = push_remote(directory, current)
    # a scratch remote here says nothing about a repository the command names
    if not REPOSITORY_NAMED and sandbox_remote(directory, remote):
        return  # the checkpoint guards a shared remote, not a scratch repo
    res.github_write("git push")
    unread = push_unreadable(directory, o)
    if unread:  # the checks below still run: a push with a reason of its own keeps it
        res.unsure("the guard cannot look up this git push: %s. Write the path and the branch "
                   "out, as `git -C <absolute path> push <remote> <branch>`, and when the worktree "
                   "or branch is made in the same call, push in a call of its own" % unread)
    # A release tag is a checkpoint: consumers pin to it and no agent may
    # delete one, so pushing it waits for the person to say yes.
    tag_push(o, refspecs, directory, res)
    defaults = default_branches(directory, remote)
    if has_long(o, "--all", len("--al")) or has_long(o, "--branches", len("--br")):
        res.check("git push --all pushes the default branch too")
        return
    if not refspecs:
        refspecs = bare_push_refspecs(directory, remote, current)
        if refspecs is None:
            res.check("a bare git push from %s may push the default branch"
                      % (current or "an unknown branch"))
            return
    for spec in refspecs:
        dest = spec.lstrip("+").split(":")[-1]
        if dest in ("HEAD", "@"):
            dest = current or "HEAD"
        dest = re.sub(r"^refs/heads/", "", dest)
        if dest in defaults or dest in ("HEAD", "") or "*" in dest:
            res.check("git push to %s may update the default branch, which bypasses "
                      "the pull request" % (dest or "every matching branch"))


def push_unreadable(directory, o):
    """Why Git cannot answer about this push, or None. A word may hold an option (`$f`)."""
    if any("$" in word or "`" in word or "__SUBST__" in word
           for word in o.pos + [name for name, _ in o.long] + ["".join(o.short)]):
        return ("a remote, branch, refspec or option holds a `$` or a substitution, or is a value from "
                "the program's own variables")
    if REPOSITORY_NAMED:
        return ("the command holds `GIT_DIR=`, or runs git with `--git-dir`, which names a repository "
                "the guard does not follow. Send the push in a call of its own, without them")
    if run_git(directory, "rev-parse", "--git-dir") is None:
        return ("Git gave no answer for the directory it runs in, which is unknown, comes from a "
                "variable, cannot be read, does not exist yet or is not a repository")
    return None


def tag_push(o, refspecs, directory, res):
    if has_long(o, "--tags", len("--tag")) or has_long(o, "--follow-tags", len("--fo")):
        res.check("git push --tags or --follow-tags pushes tags, and a release tag "
                  "needs the user's go-ahead")
        return
    if (run_git(directory, "config", "--get", "push.followTags") or "").lower() in (
            "true", "yes", "on", "1"):
        res.check("push.followTags is set, so this push may carry a release tag")
        return
    for spec in refspecs:
        for side in spec.lstrip("+").split(":"):
            if not side or side.startswith("refs/heads/"):
                continue
            if side.startswith("refs/tags/"):
                found = side
            else:
                # None means git could not answer: it asks here.
                found = run_git(directory, "tag", "--list", "--", side)
            if found is None or found:
                res.check("git push %s may push a tag, and a release tag needs the "
                          "user's go-ahead" % spec)
                return


def push_remote(directory, branch):
    """The remote a bare push goes to, in git's order of precedence."""
    for key in (["branch.%s.pushRemote" % branch] if branch else []) + ["remote.pushDefault"] + (
            ["branch.%s.remote" % branch] if branch else []):
        value = run_git(directory, "config", "--get", key)
        if value:
            return value
    return "origin"


def bare_push_refspecs(directory, remote, current):
    """The refspecs a push with none on the command line uses, or None when
    the analysis cannot tell."""
    configured = git_lines(directory, "config", "--get-all", "remote.%s.push" % remote)
    if configured:
        return configured
    mode = run_git(directory, "config", "--get", "push.default") or "simple"
    if mode == "nothing":
        return []
    if current is None:
        return None
    if mode == "matching":
        return [":"]
    if mode in ("upstream", "tracking"):
        merge = run_git(directory, "config", "--get", "branch.%s.merge" % current)
        return [current + ":" + merge] if merge else None
    return [current]


SCRATCH_ROOTS = None


def scratch_roots():
    global SCRATCH_ROOTS
    if SCRATCH_ROOTS is None:
        roots = {tempfile.gettempdir(), os.environ.get("TMPDIR") or "",
                 os.environ.get("CLAUDE_JOB_DIR") or "", "/tmp", "/var/tmp",
                 "/private/tmp", "/private/var/folders", "/var/folders"}
        SCRATCH_ROOTS = {os.path.realpath(r) for r in roots if r}
    return SCRATCH_ROOTS


def sandbox_remote(directory, remote):
    """True when every URL the push goes to is a repository in a scratch
    directory on this machine. A path elsewhere on disk may be a shared
    mount, and is treated like any other remote."""
    urls = git_lines(directory, "config", "--get-all", "remote.%s.pushurl" % remote) or \
        git_lines(directory, "config", "--get-all", "remote.%s.url" % remote) or [remote]
    for url in urls:
        path = url[len("file://"):] if url.startswith("file://") else url
        if re.match(r"^[\w.+-]+://", path) or re.match(r"^[^/]*@[^/]*:", path) or directory is None:
            return False
        path = os.path.realpath(os.path.join(directory, os.path.expanduser(path)))
        if not os.path.isdir(path):
            return False
        if not any(path == r or path.startswith(r + os.sep) for r in scratch_roots()):
            return False
    return True


def default_branches(directory, remote="origin"):
    names = {"main", "master"}
    prefix = "refs/remotes/%s/" % remote
    head = run_git(directory, "symbolic-ref", "-q", prefix + "HEAD")
    if head and head.startswith(prefix):
        names.add(head[len(prefix):])
    return names


def commit_rule(o, directory, res):
    if "n" in o.short:
        res.no("git commit -n skips Git hooks")


def reset_rule(o, directory, res):
    for opt, minlen in (("--hard", 4), ("--merge", 4), ("--keep", 3)):
        if has_long(o, opt, minlen):
            res.no("git reset %s discards uncommitted work" % opt)


def clean_rule(o, directory, res):
    if "n" not in o.short and not has_long(o, "--dry-run", 4):
        res.no("git clean deletes untracked files")


def stash_rule(o, directory, res):
    if o.pos[:1] and o.pos[0] in ("drop", "clear"):
        res.no("git stash %s destroys stashed work" % o.pos[0])


def worktree_rule(o, directory, res):
    if o.pos[:1] and o.pos[0] == "remove":
        if "f" in o.short or has_long(o, "--force", 3):  # Git takes --f for --force
            res.no("git worktree remove --force deletes a worktree with uncommitted work")
        else:
            res.undoable("git worktree remove deletes a clean worktree and its ignored files; "
                         "first run git -C <worktree> status --short --ignored and name every "
                         "ignored file in your message, since nothing brings those back")


def checkout_rule(o, directory, res):
    if o.dashdash and o.pos:
        res.no("git checkout -- <path> discards uncommitted changes")
    if "f" in o.short or has_long(o, "--force", 4):
        res.no("git checkout --force discards uncommitted changes")
    if "." in o.pos:
        res.no("git checkout . discards uncommitted changes")


def restore_rule(o, directory, res):
    staged = "S" in o.short or has_long(o, "--staged", 4)
    worktree = "W" in o.short or has_long(o, "--worktree", 4)
    if not staged or worktree:
        res.no("git restore discards uncommitted changes in the working tree")


def switch_rule(o, directory, res):
    if "f" in o.short or has_long(o, "--force", 4) or has_long(o, "--discard-changes", 4):
        res.no("git switch --discard-changes discards uncommitted changes")


def branch_rule(o, directory, res):
    if "d" in o.short or "D" in o.short or has_long(o, "--delete", 3):
        res.undoable("git branch -d/-D deletes a local branch")


def tag_rule(o, directory, res):
    if "d" in o.short or has_long(o, "--delete", 3):
        res.undoable("git tag -d deletes a local tag")


def update_ref_rule(o, directory, res):
    if "d" in o.short:
        res.no("git update-ref -d deletes a ref")
    if has_long(o, "--stdin", 4):
        res.check("git update-ref --stdin can delete or move refs")


def symbolic_ref_rule(o, directory, res):
    if "d" in o.short or has_long(o, "--delete", 4):
        res.no("git symbolic-ref --delete deletes a ref")


def rm_rule(o, directory, res):
    if "f" in o.short or has_long(o, "--force", 3):
        res.no("git rm --force deletes uncommitted edits, which nothing brings back")
        return
    res.undoable("git rm deletes tracked files (to unstage only, use git restore --staged <path>)")


def remote_rule(o, directory, res):
    if o.pos[:1] and o.pos[0] in ("remove", "rm", "set-url"):
        res.undoable("git remote %s removes or rewrites a remote" % o.pos[0])


def config_rule(o, directory, res):
    verb = o.pos[0] if o.pos[:1] and o.pos[0] in (
        "set", "unset", "get", "list", "rename-section", "remove-section", "edit") else None
    keys = o.pos[1:] if verb else o.pos
    unset = verb in ("unset", "remove-section") or any(
        n in ("--unset", "--unset-all", "--remove-section") for n, _ in o.long)
    write = unset or verb in ("set", "rename-section") or any(
        n in ("--replace-all", "--add", "--rename-section") for n, _ in o.long) or (
        verb is None and len(keys) >= 2)
    if verb == "edit" or "e" in o.short or has_long(o, "--edit", 4):
        res.check("editing the Git config by hand can change hooks or remotes")
    section_op = verb in ("rename-section", "remove-section") or any(
        n in ("--rename-section", "--remove-section") for n, _ in o.long)
    if section_op and keys:
        section = keys[0].lower()
        if section == "core":
            res.no("removing or renaming the core section unsets core.hooksPath")
        elif section.startswith(("remote.", "url.")) or section in ("remote", "url"):
            res.no("removing or renaming a remote or url section rewrites a remote")
        return
    if write and keys:
        value = keys[1] if len(keys) > 1 else ""
        off = value in ("/dev/null", "") and not unset
        git_config_key(keys[0], res, persistent=True, unset=unset or off)


def reflog_rule(o, directory, res):
    if o.pos[:1] and o.pos[0] in ("expire", "delete"):
        res.no("git reflog %s destroys recovery points" % o.pos[0])


def gc_rule(o, directory, res):
    for name, val in o.long:
        if name.startswith("--prune") and val in ("now", "all"):
            res.no("git gc --prune=now deletes unreachable commits")


def history_rule(o, directory, res):
    res.no("filter-branch / filter-repo rewrites history")


def commit_tree_rule(o, directory, res):
    res.no("git commit-tree creates a commit without running Git hooks")


GIT_RULES = {
    "push": push_rule, "commit": commit_rule, "reset": reset_rule,
    "clean": clean_rule, "stash": stash_rule, "worktree": worktree_rule,
    "checkout": checkout_rule, "restore": restore_rule, "switch": switch_rule,
    "branch": branch_rule, "tag": tag_rule, "update-ref": update_ref_rule,
    "symbolic-ref": symbolic_ref_rule, "rm": rm_rule, "remote": remote_rule,
    "config": config_rule, "reflog": reflog_rule, "gc": gc_rule,
    "filter-branch": history_rule, "filter-repo": history_rule,
    "commit-tree": commit_tree_rule,
}


# --- gh -----------------------------------------------------------------------

GRAPHQL_DENY = re.compile(r"\bdelete[A-Z]\w*")
GRAPHQL_ASK = re.compile(
    r"\b(mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest|"
    r"closePullRequest|reopenPullRequest|updateRepository|"
    r"createBranchProtectionRule|updateBranchProtectionRule|updateRef)\b")
GRAPHQL_APPROVE = re.compile(r"\b(addPullRequestReview|submitPullRequestReview)\b[\s\S]*APPROVE")
REPO_SETTINGS = re.compile(
    r"^repos/[^/]+/[^/]+(/(protection|rulesets?|collaborators|environments|hooks|keys|"
    r"actions/permissions|transfer|topics|branches/[^/]+/(protection|rename))(/.*)?)?$")


# For the agent-identity switch, a gh command is a GitHub write unless it is one
# of these read-only forms. The list is the allowed side, so a subcommand gh
# adds later, or one this file never heard of, counts as a write.
GH_GROUPS = {
    "pr", "issue", "repo", "release", "workflow", "run", "label", "secret",
    "variable", "gist", "ssh-key", "gpg-key", "cache", "codespace", "extension",
    "alias", "config", "ruleset", "project", "org", "auth", "attestation",
}
GH_READ_GROUPS = {"search", "status", "help", "version", "completion"}
GH_READ_ACTIONS = {"view", "list", "status", "diff", "checks", "checkout",
                   "clone", "download", "watch"}


def gh_is_read(o, words):
    if "h" in o.short or any(n in ("--help", "--version") for n, _ in o.long):
        return True
    if not words:
        return True
    group, action = words[0], words[1] if len(words) > 1 else ""
    if group in GH_READ_GROUPS or group == "api":
        return True   # api is judged by its method and body
    if group == "browse":
        return "n" in o.short or any(n == "--no-browser" for n, _ in o.long)
    if group == "auth":
        return action == "status"
    if group in GH_GROUPS:
        return action == "" or action in GH_READ_ACTIONS   # a bare group prints its help
    return False


# Long options that take a value, for every gh command the guard reads (`gh api --help` lists
# --cache, --field, --header, --hostname, --input, --jq, --method, --preview, --raw-field and
# --template). The value follows as the next argument, so it is never an option or the endpoint.
GH_VALUE_LONG = ("--repo", "--method", "--field", "--raw-field", "--header", "--input", "--jq",
                 "--template", "--hostname", "--body", "--body-file", "--subject",
                 "--match-head-commit", "--author-email", "--cache", "--preview")


def analyze_gh(args, ctx, res, stdin=()):
    o = parse(args, "RXfFHqtpb", GH_VALUE_LONG)
    words = o.pos
    if not words:
        return
    group, action = words[0], words[1] if len(words) > 1 else ""
    if not gh_is_read(o, words):
        res.github_write("gh " + " ".join(words[:2]))
    if group != "api" and action in ("delete", "delete-asset"):
        res.no("gh %s %s deletes it" % (group, action))
        return
    if group == "pr":
        delete_branch = "d" in o.short or has_long(o, "--delete-branch", 5)
        if action == "merge":
            rest = args[2:]
            flags = merge_flags(rest)
            if "--auto" not in flags and "--disable-auto" not in flags:
                res.check("gh pr merge merges a pull request")
            else:
                form, why = auto_merge_form(rest)
                why = why or not_simple(res.command)
                if why:
                    res.unsure(auto_merge_rewrite(why, form, flags, rest))
                elif form["mode"] == "auto":
                    res.auto_merges.append(form)   # verified once the identity is judged
                # --disable-auto reduces what merges, so it is the agent's call
            if delete_branch:
                res.no("gh pr merge --delete-branch deletes a branch")
        elif action in ("close", "reopen"):
            res.check("gh pr %s changes a shared review" % action)
            if delete_branch:
                res.no("gh pr close --delete-branch deletes a branch")
        elif action == "edit" and pr_edit_changes_base(args[2:]):
            res.check(BASE_CHANGE % "gh pr edit --base")
        elif action == "review" and ("a" in o.short or has_long(o, "--approve", 4)):
            res.check("gh pr review --approve approves a pull request; an agent never approves its own work")
        elif action == "comment":
            body = " ".join(v for n, v in o.long if n in ("--body",) and v) + " " + gh_short_value(args, "-b")
            if re.search(r"(^|\s)(/merge\b|bors r\+|bors merge|@dependabot merge)", body):
                res.check("the comment asks a bot to merge")
    elif group == "release" and action in ("create", "edit", "upload"):
        # A release is published to everyone who watches the repository, and
        # `create` also pushes the tag when it does not exist yet.
        res.check("gh release %s publishes a release, and a release is a checkpoint" % action)
    elif group == "repo" and action in ("edit", "rename", "archive", "unarchive"):
        res.check("gh repo %s changes repository settings" % action)
    elif group == "workflow" and action == "disable":
        res.check("gh workflow disable turns a check off")
    elif group == "api":
        analyze_gh_api(args, o, res, ctx, stdin)


def gh_short_value(args, flag):
    for k, a in enumerate(args):
        if a == flag and k + 1 < len(args):
            return args[k + 1]
    return ""


BODY_REWRITE = ("pass it with `--input <path>` (a file of JSON) or `-F field=@<path>` (the field's text in a "
                "file), with a literal path, which exists before the call")


def stdin_body(stdin):
    """What `-` reads, or None when the guard does not have it."""
    return "\n".join(stdin) if stdin and UNREAD_STDIN not in stdin else None


def analyze_gh_api(args, o, res, ctx, stdin=()):
    method = None
    fields = []
    unread = []
    large = []      # bodies that are there and only too large to check
    literal = set() # slots in fields given with -f/--raw-field, whose @ is text
    inputs = []     # (slot in fields, text, was it read) of each --input body
    k = 0
    while k < len(args):
        a = args[k]
        nxt = args[k + 1] if k + 1 < len(args) else ""
        if a in ("-X", "--method"):
            method = nxt
            k += 1
        elif a.startswith("--method="):
            method = a.split("=", 1)[1]
        elif a in ("--field", "--raw-field"):
            if a == "--raw-field":
                literal.add(len(fields))
            fields.append(nxt)
            k += 1
        elif a.startswith(("--field=", "--raw-field=")):
            if a.startswith("--raw-field="):
                literal.add(len(fields))
            fields.append(a.split("=", 1)[1])
        elif a.startswith("-") and not a.startswith("--") and len(a) > 1:
            # Short options, which gh takes attached (-fbase=dev, -f=base=dev), alone (-f base=dev)
            # or in a cluster (-if base=dev): the first one that takes a value ends the cluster.
            for j in range(1, len(a)):
                if a[j] not in "XfFHqtp":
                    continue
                value = a[j + 1:]
                if value.startswith("="):
                    value = value[1:]
                elif not value:
                    value, k = nxt, k + 1
                if a[j] == "X":
                    method = value
                elif a[j] in "fF":
                    if a[j] == "f":
                        literal.add(len(fields))
                    fields.append(value)
                break
        elif a == "--input" or a.startswith("--input="):
            path = nxt if a == "--input" else a.split("=", 1)[1]
            k += 1 if a == "--input" else 0
            body = stdin_body(stdin) if path == "-" else read_small(path, ctx.cwd)
            if body is None:
                (large if path != "-" and too_large(path, ctx.cwd) else unread).append(path)
            fields.append(body or "")
            inputs.append((len(fields) - 1, body or "", body is not None))
        elif a in GH_VALUE_LONG:
            k += 1      # --jq, --template, --header, --hostname, --cache, --preview: the next argument is theirs
        k += 1
    # An --input body is the request's JSON as sent, and GitHub decodes it: "b\u0061se" is base. So
    # the regexes below see the decoded text; a body that is not JSON cannot be read at all.
    not_json = False
    for slot, text, readable in inputs:
        if not readable:
            continue    # already reported as unread
        try:
            fields[slot] = json.dumps(json.loads(text), ensure_ascii=False)
        except Exception:
            not_json = True
    for k, f in enumerate(fields):
        name, eq, value = f.partition("=")
        if eq and value.startswith("@") and k not in literal:
            body = stdin_body(stdin) if value == "@-" else read_small(value[1:], ctx.cwd)
            if body is None:
                (large if value != "@-" and too_large(value[1:], ctx.cwd) else unread).append(value[1:])
            fields[k] = name + "=" + (body or "")
    method = (method or ("POST" if fields else "GET")).upper()
    endpoint = o.pos[1] if len(o.pos) > 1 else ""
    endpoint = urllib.parse.unquote(endpoint.lstrip("/").split("?")[0])   # pulls/%31%32 is pulls/12
    body = "\n".join(fields)
    # A GraphQL query is a POST but reads; only a mutation (or a body that
    # could not be read) writes.
    if method != "GET" and (endpoint != "graphql" or unread or large or re.search(r"\bmutation\b", body, re.I)):
        res.github_write("gh api %s" % method)
    if method == "DELETE":
        res.no("a GitHub API DELETE request")
        return
    if unread and (endpoint == "graphql" or method != "GET"):
        res.unsure("the request body (%s) could not be read, so it was not checked: %s"
                   % (", ".join(unread), BODY_REWRITE))
    if large and (endpoint == "graphql" or method != "GET"):
        # No rewrite of the call gets it read, so the person decides.
        res.check("the request body (%s) is too large to check (256 KB or more)" % ", ".join(large))
    if not_json and (endpoint == "graphql" or method != "GET") and re.search(r"^graphql$|(pulls|issues)/\d+(/|$)", endpoint):
        res.unsure("the request body is not JSON, so a merge, a close or a change of base in it cannot be "
                   "ruled out: " + BODY_REWRITE)
    if endpoint == "graphql":
        if GRAPHQL_DENY.search(body):
            res.no("the GraphQL mutation deletes a ref, repository or protection rule")
        if GRAPHQL_ASK.search(body):
            res.check("the GraphQL mutation merges, closes, or changes repository settings")
        if GRAPHQL_APPROVE.search(body):
            res.check("the GraphQL mutation approves a pull request")
        if re.search(r"\bupdatePullRequest\b", body) and re.search(r"\bbaseRefName\b", body):
            res.check(BASE_CHANGE % "the GraphQL updatePullRequest mutation with baseRefName")
        return
    if method == "GET":
        return
    if re.search(r"pulls/\d+/merge$", endpoint):
        res.check("the API call merges a pull request")
    if re.search(r"pulls/\d+/reviews", endpoint) and "APPROVE" in body.upper():
        res.check("the API call approves a pull request")
    if re.search(r"(pulls|issues)/\d+$", endpoint) and (re.search(r"state=(closed|open)", body)
                                                          or re.search(r'"state"\s*:\s*"(closed|open)"', body)):
        res.check("the API call closes or reopens a pull request")
    if re.search(r"pulls/\d+$", endpoint):
        if re.search(r"(^|\n)base=", body) or re.search(r'"base"\s*:', body):
            res.check(BASE_CHANGE % "the API call to a pull request with a base field")
    if re.search(r"git/refs/", endpoint) and re.search(r"force=true", body):
        res.no("the API call force-updates a ref")
    if re.search(r"git/refs/heads/(main|master)$", endpoint):
        res.check("the API call updates the default branch directly")
    if re.search(r"(^|/)releases(/|$)", endpoint) or re.search(r"git/refs(/tags)?$", endpoint) and re.search(r"refs/tags/", body):
        res.check("the API call publishes a release or a tag, and either is a checkpoint")
    if REPO_SETTINGS.match(endpoint):
        res.check("the API call changes repository settings or protection")


# --- gh pr merge --auto -------------------------------------------------------

AUTO_MERGE_DOC = "~/.Jarvis/docs/git-guideline/safety-boundary.md (Arming auto-merge)"
NAME = r"[A-Za-z0-9_.-]+"
PR_NUMBER = re.compile(r"^[1-9][0-9]{0,8}\Z")
PR_URL = re.compile(r"^https://github\.com/(%s)/(%s)/pull/([1-9][0-9]{0,8})\Z" % (NAME, NAME))
REPO_SLUG = re.compile(r"^(%s)/(%s)\Z" % (NAME, NAME))
# What the owner's approval needs to be, to be the thing that decides the merge.
AUTO_MERGE_RULES = (
    ("required_approving_review_count", lambda v: type(v) is int and v >= 1, ">= 1"),
    ("require_code_owner_review", lambda v: v is True, "true"),
    ("dismiss_stale_reviews_on_push", lambda v: v is True, "true"),
    ("require_last_push_approval", lambda v: v is True, "true"),
)
CODEOWNERS_PATHS = (".github/CODEOWNERS", "CODEOWNERS", "docs/CODEOWNERS")
# Variables that make the merge command act on another repository, host or account than the checks.
REDIRECT_ENV = ("GH_REPO", "GH_HOST", "GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN")
CODEOWNER_USER = re.compile(r"^@[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$")

# The only text an auto-merge may be: `gh pr merge` and words of plain characters, nothing else. Any
# quote, `$`, `;`, `&`, `|`, parenthesis, redirection, newline or glob character would let the shell
# run, change or add something the checks below did not see.
SIMPLE_MERGE = re.compile(r"gh[ \t]+pr[ \t]+merge(?:[ \t]+[A-Za-z0-9_./:=-]+)*")

BASE_CHANGE = ("%s changes a pull request's base branch, which can move an armed auto-merge to a branch whose "
               "rules do not require the owner's approval (GitHub keeps auto-merge enabled for a writer who "
               "does it), so it is a merge checkpoint")


def pr_edit_changes_base(rest):
    """True when `gh pr edit` is given --base or -B (cobra takes no abbreviation of a long option)."""
    return any(a == "--base" or a.startswith("--base=") or re.match(r"^-[A-Za-z]*B", a) for a in rest)


def not_simple(text):
    """None when the whole command is one plain `gh pr merge ...` run by the name gh, else what
    disqualifies it. Anything around the command (another command, an assignment, a wrapper, a
    path to gh, a function or alias, a substitution) could change which repository gh acts on or
    add a flag the checks never saw."""
    text = text.strip()
    if SIMPLE_MERGE.fullmatch(text):
        return None
    found = re.search(r"[;&|\n]", text)
    if found:
        return "it is not the only command in the line (found %s)" % ("a newline" if found.group() == "\n" else "`%s`" % found.group())
    found = re.search(r"[$`()<>]", text)
    if found:
        return "it uses a substitution, subshell, variable or redirection (`%s`)" % found.group()
    found = re.search(r"""['"\\*?\[\]{}~#!]""", text)
    if found:
        return "it uses quoting or a character the shell expands (`%s`)" % found.group()
    first = text.split()[0] if text.split() else ""
    if re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", first):
        return "it starts with an assignment (%s)" % first
    if first != "gh":
        return "it is run through `%s`, not as plain `gh` (a wrapper or a path to gh)" % first
    return "it is not exactly `gh pr merge` and plain arguments"


# gh pr merge's flags that take a value: what follows one is its value, never a flag.
MERGE_VALUE_SHORT = "AFRbt"
MERGE_VALUE_LONG = ("--author-email", "--body", "--body-file", "--match-head-commit", "--repo", "--subject")


PLAIN_FLAG = re.compile(r"^--?[A-Za-z0-9][A-Za-z0-9=_-]*\Z")


def merge_repos(rest):
    """The values given to -R/--repo."""
    for k, a in enumerate(rest):
        if a in ("-R", "--repo"):
            yield rest[k + 1] if k + 1 < len(rest) else ""
        elif a.startswith("--repo="):
            yield a[7:]
        elif a.startswith("-R"):
            yield a[2:].lstrip("=")


def merge_flags(rest):
    """The flags gh reads in `gh pr merge <rest>`, without their values: `--body --auto` gives
    only --body."""
    flags = []
    k = 0
    while k < len(rest):
        a = rest[k]
        if a.startswith("--"):
            name = a.split("=", 1)[0]
            flags.append(name if name in MERGE_VALUE_LONG else a)
            k += 1 if a in MERGE_VALUE_LONG else 0
        elif a.startswith("-") and len(a) > 1:
            end = next((j for j in range(1, len(a)) if a[j] in MERGE_VALUE_SHORT), None)
            flags.append(a if end is None else a[:end + 1])
            k += 1 if end == len(a) - 1 else 0
        k += 1
    return flags


def auto_merge_form(rest):
    """(form, None) when `gh pr merge <rest>` is exactly one of the forms the agent may use, else
    (None, what disqualifies it): `<n> --auto [--squash|--merge|--rebase] -R owner/repo` or
    `<n> --disable-auto [-R owner/repo]`, where <n> is a pull request number or a github.com pull
    request URL. --auto names its repository, by -R or by the URL: nothing is read from the
    working directory, the environment or gh's own defaults."""
    mode = strategy = repo = target = None
    k = 0
    while k < len(rest):
        a = rest[k]
        if a in ("--auto", "--disable-auto"):
            if mode:
                return None, "--auto and --disable-auto are both given, or one of them twice"
            mode = "auto" if a == "--auto" else "disable"
        elif a in ("--squash", "--merge", "--rebase"):
            if strategy:
                return None, "%s is given with %s" % (a, strategy)
            strategy = a
        elif a in ("-R", "--repo") or a.startswith("--repo=") or (a.startswith("-R") and len(a) > 2):
            if repo is not None:
                return None, "-R/--repo is given twice"
            if a in ("-R", "--repo"):
                k += 1
                if k >= len(rest):
                    return None, "%s has no value" % a
                repo = rest[k]
            else:
                repo = a[7:] if a.startswith("--repo=") else a[2:]
            if not REPO_SLUG.match(repo) or ".." in repo.split("/"):
                return None, "the repository %s is not owner/repo" % repo
        elif a.startswith("-"):
            return None, "the flag %s is not one of --squash, --merge, --rebase and -R/--repo" % a
        else:
            if target is not None:
                return None, "a second argument (%s) after the pull request" % a
            target = a
        k += 1
    if target is None:
        return None, "there is no pull request number or URL"
    if strategy and mode != "auto":
        return None, "%s is given with --disable-auto" % strategy
    url = PR_URL.match(target)
    if url:
        slug = "%s/%s" % (url.group(1), url.group(2))
        if repo is not None and repo.lower() != slug.lower():
            return None, "-R %s names another repository than the URL" % repo
        repo, number = slug, url.group(3)
    elif PR_NUMBER.match(target):
        number = target
    else:
        return None, "%s is not a pull request number or a github.com pull request URL" % target
    if mode == "auto" and repo is None:
        return None, "--auto needs an explicit -R owner/repo or a pull request URL"
    return {"mode": mode, "number": number, "repo": repo, "strategy": strategy}, None


def auto_merge_refusal(why):
    return ("gh pr merge --auto/--disable-auto is refused: %s. Merging is the owner's call; the agent may arm "
            "auto-merge only as the single command `gh pr merge <n> --auto -R owner/repo` where GitHub "
            "requires the owner's approval, and the rules for that are in %s" % (why, AUTO_MERGE_DOC))


def auto_merge_rewrite(why, form, flags, rest):
    """The refusal of an auto-merge whose form is what is wrong, with the command to send instead."""
    dropped = []
    if form:
        words = ["gh pr merge", form["number"], "--auto" if form["mode"] == "auto" else "--disable-auto"]
        words += [form["strategy"]] if form["strategy"] else []
        words += ["-R", form["repo"]] if form["repo"] else []
        command = " ".join(words)
    else:
        # A command that asks to disarm is never told to arm.
        if any(f.split("=", 1)[0] == "--disable-auto" for f in flags):
            command, kept = "gh pr merge <n> --disable-auto", ("--disable-auto", "-R", "--repo")
            repo = next((v for v in merge_repos(rest) if REPO_SLUG.match(v)), None)
            command += " -R " + repo if repo else ""
        else:
            command, kept = "gh pr merge <n> --auto -R owner/repo", ("--auto", "-R", "--repo")
        dropped = list(dict.fromkeys(f for f in flags if PLAIN_FLAG.match(f) and f.split("=", 1)[0] not in kept))
    left_out = " (it leaves out %s)" % ", ".join(dropped) if dropped else ""
    return ("%s. Send exactly `%s` as the whole command%s. A script that only holds that text belongs in "
            "a file, written with the file tool" % (auto_merge_refusal(why), command, left_out))


def applied_identity():
    """The identity record's variables when the identity is applied and verified, else None: in
    Claude mode the marker plus a record the environment matches, in Codex mode a record whose
    block, config and gitconfig are all still there. Otherwise nothing says which login the merge
    command will use but the environment it inherits."""
    try:
        if CODEX:
            if not identity_applied() or codex_record_problems():
                return None
            with open(codex_record_path(), encoding="utf-8") as fh:
                rec = json.load(fh).get("set")
        else:
            if not identity_applied() or applied_env_problems():
                return None
            with open(applied_record_path(), encoding="utf-8") as fh:
                rec = json.load(fh).get("env")
        return rec if isinstance(rec, dict) else None
    except Exception:
        return None


def gh_env():
    """The environment `gh` is asked in, which is the one the merge command runs in: the applied
    identity's GH_CONFIG_DIR (from its record, which a Codex hook needs because it does not see
    the policy env), else this process's own environment; nobody's token."""
    env = {k: v for k, v in os.environ.items() if k not in HIJACK_ENV}
    rec = applied_identity()
    config = rec.get("GH_CONFIG_DIR") if rec else None
    if isinstance(config, str) and config:
        env["GH_CONFIG_DIR"] = os.path.expanduser(config)
    env.update(GH_PROMPT_DISABLED="1", GH_NO_UPDATE_NOTIFIER="1", NO_COLOR="1")
    return env


def gh_answer(env, *args):
    """gh's JSON answer, or None on any failure: not installed, a non-zero exit,
    no answer inside the guard's budget (the process group is killed), or text
    that is not JSON."""
    left = DEADLINE - time.monotonic()
    if left <= 0:
        return None
    try:
        proc = subprocess.Popen(["gh"] + list(args), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, env=env, text=True, start_new_session=True)
    except Exception:
        return None
    try:
        out, _ = proc.communicate(timeout=min(2.5, left))
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except Exception:
            pass
        try:
            proc.communicate(timeout=0.5)
        except Exception:
            pass
        return None
    except Exception:
        return None
    if proc.returncode != 0:
        return None
    try:
        return json.loads(out)
    except Exception:
        return None


def codeowners_problem(text, login):
    """None when the file is one rule, `*` and one or more owners that are GitHub users other than
    `login`, with comments and blank lines allowed; else what is wrong, naming the line. A path rule,
    a second rule, a team, an email, no owner, or the agent among the owners lets an approval count
    that is not the owner's, or leaves paths without one."""
    rules = []
    for number, line in enumerate(text.splitlines(), 1):
        words = line.split("#", 1)[0].split()
        if words:
            rules.append((number, line.strip(), words))
    if not rules:
        return "it has no rule"
    if len(rules) > 1:
        return "line %d (%s) is a second rule" % (rules[1][0], rules[1][1])
    number, line, words = rules[0]
    if words[0] != "*":
        return "line %d (%s) is not the `*` rule" % (number, line)
    if len(words) < 2:
        return "line %d (%s) names no owner" % (number, line)
    for owner in words[1:]:
        if not CODEOWNER_USER.match(owner):
            return "line %d (%s): %s is not a GitHub user (a team, an email or something else)" % (number, line, owner)
        if owner[1:].lower() == login.lower():
            return "line %d (%s): %s is the agent's own login, so the agent's approval would count" % (number, line, owner)
    return None


def auto_merge_problem(form):
    """None when everything below holds for the pull request's base branch, else the first thing
    that does not. Everything unknown is a problem: an answer that does not come, a rule or a file
    that is not there.
      - a pull_request rule asks for an approval, the code owner's, dropped when stale, and for the
        last push to be approved;
      - the ruleset it belongs to is active and cannot be bypassed by the agent's login
        (enforcement is "active", current_user_can_bypass is "never"), or the rule would not bind
        the agent;
      - the branch has a CODEOWNERS file without errors that is one `*` rule naming users other
        than the agent, or the code-owner review asks nobody, or the wrong one;
      - nothing in the environment makes the merge act on another repository, host or account."""
    try:
        if any(os.environ.get(v) for v in REDIRECT_ENV):
            return ("%s is set in this environment, so the merge may act on another repository or "
                    "account than the one checked; unset it"
                    % ", ".join(v for v in REDIRECT_ENV if os.environ.get(v)))
        repo, number, env = form["repo"], form["number"], gh_env()
        pull = gh_answer(env, "api", "repos/%s/pulls/%s" % (repo, number))
        base = (pull.get("base") or {}).get("ref") if isinstance(pull, dict) and isinstance(pull.get("base"), dict) else None
        if not isinstance(base, str) or not base:
            return ("the base branch of %s#%s could not be read (gh failed, timed out or answered "
                    "something unreadable)" % (repo, number))
        ref = urllib.parse.quote(base, safe="")
        rules = gh_answer(env, "api", "repos/%s/rules/branches/%s" % (repo, ref))
        if not isinstance(rules, list):
            return ("the rules for branch %s of %s could not be read (gh failed, timed out or answered "
                    "something unreadable)" % (base, repo))
        best, good = None, []
        for rule in rules:
            params = rule.get("parameters") if isinstance(rule, dict) and rule.get("type") == "pull_request" else None
            if not isinstance(params, dict):
                continue
            missing = [(name, want) for name, ok, want in AUTO_MERGE_RULES if not ok(params.get(name))]
            if not missing:
                good.append(rule)
            elif best is None or len(missing) < len(best):
                best = missing
        if not good:
            if best is None:
                return "branch %s of %s has no pull_request rule, so nothing requires an approval" % (base, repo)
            return ("the pull_request rule on branch %s of %s does not set %s"
                    % (base, repo, ", ".join("%s = %s" % m for m in best)))
        seen = []
        for rule in good:
            rid = rule.get("ruleset_id")
            if rule.get("ruleset_source_type") != "Repository" or type(rid) is not int:
                seen.append("a rule from outside this repository's own rulesets, which is not checked")
                continue
            ruleset = gh_answer(env, "api", "repos/%s/rulesets/%s" % (repo, rid))
            can = ruleset.get("current_user_can_bypass") if isinstance(ruleset, dict) else None
            enforced = ruleset.get("enforcement") if isinstance(ruleset, dict) else None
            if can == "never" and enforced == "active":
                seen = []
                break
            seen.append("ruleset %s says enforcement = %s and current_user_can_bypass = %s for the agent's login"
                        % (rid, "nothing" if enforced is None else repr(enforced), "nothing" if can is None else repr(can)))
        if seen:
            return ("the rule that requires the approval can be bypassed, is not active, or is not checked: "
                    "%s; it must be active and bind the agent's login" % "; ".join(seen))
        entry = None
        for path in CODEOWNERS_PATHS:
            entry = gh_answer(env, "api", "repos/%s/contents/%s?ref=%s" % (repo, path, ref))
            if isinstance(entry, dict) and entry.get("type") == "file":
                break
            entry = None
        if entry is None:
            return ("branch %s of %s has no CODEOWNERS file (%s), so require_code_owner_review asks nobody"
                    % (base, repo, ", ".join(CODEOWNERS_PATHS)))
        try:
            if entry.get("encoding") != "base64":
                raise ValueError("not base64")
            text = base64.b64decode(entry["content"]).decode("utf-8")
        except Exception:
            return "the CODEOWNERS file on branch %s of %s could not be read" % (base, repo)
        user = gh_answer(env, "api", "user")
        login = user.get("login") if isinstance(user, dict) else None
        if not isinstance(login, str) or not login:
            return "the agent's own login could not be read, so the CODEOWNERS owners cannot be checked against it"
        problem = codeowners_problem(text, login)
        if problem:
            return "the CODEOWNERS file on branch %s of %s is not one rule `* @owner` for the owner: %s" % (base, repo, problem)
        errors = gh_answer(env, "api", "repos/%s/codeowners/errors?ref=%s" % (repo, ref))
        if not (isinstance(errors, dict) and isinstance(errors.get("errors"), list) and not errors["errors"]):
            return "the CODEOWNERS file on branch %s of %s has errors, or its errors could not be read" % (base, repo)
        return None
    except Exception as exc:
        return "the check failed (%s: %s)" % (type(exc).__name__, exc)


BODY_LIMIT = 262144


def too_large(path, cwd):
    """True when `path` is a literal path to a regular file that opens and is only over
    read_small's limit: the body is there, and no rewrite of the call would get it read."""
    if any(c in path for c in "$`*?[{") or "__SUBST__" in path:
        return False
    if cwd is None and not path.startswith(("/", "~")):
        return False
    try:
        full = os.path.join(cwd or "/", os.path.expanduser(path))
        st = os.stat(full)
        if not (stat.S_ISREG(st.st_mode) and st.st_size >= BODY_LIMIT):
            return False
        with open(full, "rb"):
            return True
    except Exception:
        return False


def read_small(path, cwd=None):
    """The file's text, or None when it cannot be read, is not a regular
    file, or is too large to be a request body: the caller decides what not
    knowing means. A device such as /dev/urandom reports size 0 and never
    ends, so size alone is not a bound."""
    try:
        full = os.path.join(cwd or os.getcwd(), os.path.expanduser(path))
        st = os.stat(full)
        if stat.S_ISREG(st.st_mode) and st.st_size < BODY_LIMIT:
            with open(full, encoding="utf-8", errors="replace") as fh:
                return fh.read()
    except Exception:
        pass
    return None


# --- rm, find -----------------------------------------------------------------

# The only programs the rm -r ask path accepts, named as typed.
REAL_RM = ("rm", "/bin/rm", "/usr/bin/rm")
# Wrappers that run the command as another user.
OTHER_USER = ("sudo", "doas")


def analyze_rm(args, res, wrappers=(), program="rm"):
    o = parse(args)
    if "r" in o.short or "R" in o.short or has_long(o, "--recursive", 5):
        if "xargs" in wrappers:
            res.no("rm -r under xargs deletes targets the guard cannot see")
        elif any(w in OTHER_USER for w in wrappers):
            res.no("rm -r under sudo or doas runs as another user, who can reach paths the guard "
                   "cannot resolve (a sudo deletion is the owner's to run)")
        elif wrappers or program not in REAL_RM:
            res.no("rm -r with an assignment, a wrapper or a program other than rm, /bin/rm or "
                   "/usr/bin/rm before it may not run the real rm")
        elif option_after_target(args):
            res.no("rm -r with a word starting with - after a target, which macOS rm reads as "
                   "another target in the working directory")
        elif o.pos and all(temporary_path(t) for t in o.pos):
            res.undoable("rm -r deletes a directory tree under the temporary directory")
            res.rm_temp = True
        else:
            res.no("rm -r deletes a directory tree outside the temporary directory (only literal "
                   "absolute paths under $TMPDIR or the Claude Code scratchpad may be asked for)")


# Claude Code's scratchpad root, by uid. Fixed here on purpose: nothing in the
# hook's environment may widen it (the suite repoints it by loading the module).
SCRATCH_ROOT_FMT = "/private/tmp/claude-%d"


def owned_dir(path):
    """A real directory, not a symlink, owned by this user, that neither
    group nor others can write."""
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return (stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid()
            and st.st_mode & 0o022 == 0)  # neither group nor others may write


def option_after_target(args):
    """True when a word starting with - follows the first operand. getopt(3),
    which macOS rm uses, stops at the first non-option, so such a word is one
    more operand, relative to the working directory."""
    k = 0
    while k < len(args) and args[k].startswith("-") and args[k] != "-":
        k += 1
        if args[k - 1] == "--":
            break
    return any(a.startswith("-") for a in args[k + 1:])


def temporary_roots():
    """$TMPDIR and the Claude Code scratchpad, symlinks resolved. Each counts
    only as a real directory owned by this user. $TMPDIR also has to resolve
    under /private/var/folders/ or /private/tmp/ (or /tmp/ off macOS) and must
    not hold the home directory."""
    home = os.path.realpath(os.path.expanduser("~"))
    prefixes = ("/private/var/folders/", "/private/tmp/")
    if sys.platform != "darwin":
        prefixes += ("/tmp/",)
    roots = []
    tmp = os.environ.get("TMPDIR") or ""
    if os.path.isabs(tmp):
        r = os.path.realpath(tmp)
        if (r.startswith(prefixes) and owned_dir(r)
                and not (home + os.sep).startswith(r.rstrip(os.sep) + os.sep)):
            roots.append(r)
    scratch = SCRATCH_ROOT_FMT % os.getuid()
    if owned_dir(scratch) and owned_dir(os.path.realpath(scratch)):
        roots.append(os.path.realpath(scratch))
    return roots


def temporary_path(target):
    """True when the rm target is a literal absolute path that, symlinks
    resolved, lies strictly under a temporary root. A variable, a
    substitution, a glob, a brace, a ~ or a zsh glob character (^ # ( ) !)
    is not literal."""
    if not os.path.isabs(target) or "__SUBST__" in target or re.search(r"[$`*?\[\]{}~^#()!]", target):
        return False
    path = os.path.realpath(target)
    return any(path.startswith(r + os.sep) for r in temporary_roots())


def analyze_find(args, ctx, res, depth, bodies):
    if "-delete" in args:
        res.no("find -delete deletes files")
    k = 0
    while k < len(args):
        if args[k] in ("-exec", "-execdir", "-ok", "-okdir"):
            j = k + 1
            while j < len(args) and args[j] not in (";", "+", "\\;"):
                j += 1
            analyze_argv(args[k + 1:j], ctx, res, depth + 1, bodies)
            k = j
        k += 1


# --- entry point --------------------------------------------------------------

SUSPECT = re.compile(r"\b(git|gh|rm|find|eval|xargs|bash|sh|zsh|python[0-9.]*|node|ruby|perl)\b")


def decide(command, cwd):
    """The answer with quoted operators read as words and { } ! as ending a command wherever they
    stand. Where another reading can differ, the stricter answer: with the quotes dropped, or
    with a { } ! argument kept as a word."""
    global AS_WORDS, TWO_WAYS, KEEP_RESERVED, ARGUMENT_SEEN, DASH_QUOTES, ESCAPED_QUOTE
    AS_WORDS, TWO_WAYS, KEEP_RESERVED, ARGUMENT_SEEN = True, False, False, False
    DASH_QUOTES = ESCAPED_QUOTE = False
    worst = _every_reading(command, cwd)
    others = [(False, False)] * TWO_WAYS + [(True, True)] * ARGUMENT_SEEN
    for AS_WORDS, KEEP_RESERVED in others:
        if worst.refuses():
            break
        res = _every_reading(command, cwd)
        if res.refuses() or (res.ask and not worst.ask):
            worst = res
    if ESCAPED_QUOTE and not worst.refuses():
        AS_WORDS, KEEP_RESERVED, DASH_QUOTES = True, False, True
        res = _every_reading(command, cwd)
        if res.refuses() or (res.ask and not worst.ask):
            tell_apart(res, DASH_QUOTE_REASON)
            worst = res
    return worst


def tell_apart(res, reason):
    """Put a reading's denials under `reason`, which says what makes the guard read it so. What
    the guard only failed to read is not called prohibited; a prohibited operation still is."""
    if res.deny:
        tell = res.unsure if all(w in res.unreadable for w in res.deny) else res.no
        why, res.deny, res.unreadable = "; ".join(res.deny), [], []
        tell(reason % why)


def _every_reading(command, cwd):
    """Judge every reading of the command and return the strictest: one that refuses, else one
    that asks."""
    global READINGS
    READINGS = _Readings()
    worst, count = _judge(command, cwd), 1
    while not worst.refuses() and READINGS.advance():
        # Refuse with a reason rather than overrun the hook's 10 s timeout, on which Codex
        # runs the command (Claude Code blocks it, by guard.json's `onFailure: "block"`).
        if count == MAX_READINGS or time.monotonic() > DEADLINE:
            worst.unsure(TOO_MANY_READINGS_REASON if count == MAX_READINGS else OUT_OF_TIME_REASON)
            break
        res, count = _judge(command, cwd), count + 1
        if res.deny:
            tell_apart(res, DOUBT_REASON)  # say what to change if it is a heredoc
        if res.refuses() or (res.ask and not worst.ask):
            worst = res
    return worst


def _judge(command, cwd):
    global REPOSITORY_NAMED
    REPOSITORY_NAMED = bool(NAMES_REPOSITORY.search(command))
    res = Result()
    res.command = command
    try:
        analyze_text(command, Ctx(cwd), res)
    except Exception as exc:  # unparseable: fail closed only where it matters
        if SUSPECT.search(command) or re.search(r"\$\(|`|=\(", command):
            res.unsure("the guard could not parse the command (%s: %s)" % (type(exc).__name__, exc))
    if res.rm_temp and res.not_rm:
        res.no("rm -r shares the line with another command, which could move or link its "
               "target before it runs (run the rm -r on its own)")
    if res.rm_temp and re.search(r"[<>()!{}\\]|\$'|\$\"", command):
        res.no("rm -r with < > ( ) ! { } \\ $' or $\" on the line, which zsh may read "
               "differently from the guard (a <-> glob, a literal !, a \\u escape)")
    res.judge_identity()
    if res.auto_merges and not (res.deny or res.unset or res.hijack):
        for form in res.auto_merges:
            problem = auto_merge_problem(form)
            if problem:
                res.check(auto_merge_refusal(problem))
    return res


ANSWERED = False


def emit(decision, reason):
    """Print the answer, at most once: a hook that prints two JSON objects
    gives Codex something it cannot read. In Codex mode the watchdog is
    disarmed first, and SIGALRM ignored, so it cannot land after this point,
    even if it had already tripped and not yet run."""
    global ANSWERED
    if ANSWERED:
        return
    if CODEX or AGY:
        signal.signal(signal.SIGALRM, signal.SIG_IGN)
        signal.alarm(0)
    ANSWERED = True
    if AGY:
        print(json.dumps({"decision": decision, "reason": reason}))
    else:
        print(json.dumps({"hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": decision,
            "permissionDecisionReason": reason,
        }}))
    sys.stdout.flush()


def denial_tail(res):
    """"Prohibited" is not said of a command that was only not read."""
    return UNREADABLE if all(w in res.unreadable for w in res.deny) else PROHIBITED


def run():
    try:
        data = json.load(sys.stdin)
    except Exception:
        emit("deny", GUARD + ": the hook input was not JSON, so the command was not checked.")
        return
    if AGY:
        if not isinstance(data, dict):
            emit("deny", GUARD + ": the hook input was not a JSON object, so the command was not checked.")
            return
        tool_call = data.get("toolCall")
        if not isinstance(tool_call, dict):
            emit("deny", GUARD + ": toolCall was missing or not an object, so the command was not checked.")
            return
        if tool_call.get("name") != "run_command":
            emit("deny", GUARD + ": unexpected toolCall.name %r (expected 'run_command'), so the command was not checked." % (tool_call.get("name"),))
            return
        args = tool_call.get("args")
        if not isinstance(args, dict):
            emit("deny", GUARD + ": toolCall.args was missing or not an object, so the command was not checked.")
            return
        command = args.get("CommandLine")
        if not isinstance(command, str):
            emit("deny", GUARD + ": toolCall.args.CommandLine was missing or not a string, so the command was not checked.")
            return
        if "cwd" in data and not isinstance(data["cwd"], str):
            emit("deny", GUARD + ": top-level cwd was not a string, so the command was not checked.")
            return
        base_cwd = data.get("cwd") or os.getcwd()
        arg_cwd = args.get("Cwd")
        if isinstance(arg_cwd, str) and arg_cwd:
            cwd = os.path.join(base_cwd, arg_cwd)
        else:
            cwd = base_cwd
    else:
        tool = data.get("tool_name")
        if tool != "Bash" and not (CODEX and tool == "apply_patch"):
            return
        command = (data.get("tool_input") or {}).get("command") or ""
        cwd = data.get("cwd") or os.getcwd()
    if not AGY and data.get("tool_name") == "apply_patch":
        res = Result()
        judge_patch(command, Ctx(cwd), res)
    else:
        res = decide(command, cwd)
    if res.unset or res.hijack:
        reasons = list(res.deny)
        reasons.append("%s writes to GitHub" % ", ".join(res.writes))
        reasons += res.hijack
        advice = (denial_tail(res) + " " if res.deny else "") + (no_identity() + " " if res.unset else "")
        suffix = HIJACK_SUFFIX if res.hijack else ""
        if res.hijack and res.setup_broken and switch_on():
            suffix += " " + switch_note()
        emit("deny", (GUARD + ": " + "; ".join(reasons) + ". " + advice + suffix).rstrip())
    elif res.deny:
        emit("deny", GUARD + ": " + "; ".join(res.deny) + ". " + denial_tail(res))
    elif res.ask and (CODEX or AGY):
        cp = CODEX_CHECKPOINT if CODEX else AGY_CHECKPOINT
        emit("deny", GUARD + ": " + "; ".join(res.ask) + ". " + cp)
    elif res.ask:
        emit("ask", GUARD + ": " + "; ".join(res.ask) + ". " + CHECKPOINT
             + (" " + RECOVERABLE if res.recoverable else ""))


def main():
    if not CODEX and not AGY:
        run()
        return 0
    # Codex runs the command when a hook exits non-zero, so a failure has to
    # leave as a deny and an exit status of 0. So does a hang: Codex also runs
    # the command when the hook overruns its 10 s timeout, so a watchdog
    # answers deny at 8 s, past DEADLINE's 6 s budget for git lookups.
    def overrun(signum, frame):
        emit("deny", "%s: the guard did not finish in time, so the command was not checked." % GUARD)
        os._exit(0)  # emit prints nothing if an answer is already out
    signal.signal(signal.SIGALRM, overrun)
    signal.alarm(8)
    try:
        run()
    except Exception as exc:
        emit("deny", "%s: the guard failed (%s: %s), so the command was not checked."
             % (GUARD, type(exc).__name__, exc))
    signal.alarm(0)  # an answer was not needed (or emit has already done this)
    return 0


if __name__ == "__main__":
    sys.exit(main())
