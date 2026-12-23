# Agent identity

> **中文摘要**：這份文件是 agent identity 的參考資料：為什麼要給 agent 自己的 GitHub 帳號、設定檔的
> 格式、六項檢查、真正執行時寫入什麼、Codex 與 agy 的機制、已知限制，以及 Codex 使用獨立帳號的做法。
> 一步一步的設定在 `setup-new-machine.md`，guard 的開關在 `guard.md`。

The reference for the agent identity: why it exists, the config file, the checks, what a real run writes, how Codex and agy get the same identity, and what is not checked. The steps to set it up on a machine are in [Setting up a new machine](./setup-new-machine.md); the guard's switch that makes it mandatory is in [Guard](./guard.md#the-agent-identity-switch).

## Creating the machine account

On GitHub, once for all machines, create or reuse the one machine account. Signed in as the owner of each repository, invite it as a collaborator with the Write role (an organization repository asks for the role; on a personal one a collaborator gets write by default), then accept the invitation signed in as the machine account.

Renaming the account keeps its id, its keys and its repository access, but its
login changes: update `login=` and the `email=` noreply address in the config
file (and `codex_login=` and `codex_email=` if they name the same account), then
rerun the script (and `--codex` and `--agy`) so the settings and wrapper carry the new values, and start
new Claude Code, Codex and agy sessions: a running one keeps the old values. This machine's account was renamed from `agent-claude-code` to
`ShenYo-Coding-Agent` on 2026-12-01; dated records, below and in
[`dispatch/codex-verification.md`](./dispatch/codex-verification.md), keep the old name.

## Why an agent identity

On this machine agents act on GitHub as the owner, so the owner cannot approve
the pull requests an agent opens, and "an agent never approves its own work" is
only an instruction. An agent identity gives agents a machine account of their
own: their commits and pull requests come from it, and the owner reviews them as
a different person.

Why a machine account and not a GitHub App or a fine-grained token, and what would
change that: [Agent credentials on GitHub](./agent-credentials.md). What to do when
GitHub suspends the account:
[Keeping a machine current, F](./keep-machine-current.md#f-the-machine-account-is-suspended-or-restored).

## The config file

[`apply-agent-identity.sh`](../scripts/apply-agent-identity.sh) checks that a
machine is set up for it, and only when every check passes writes the identity
into the `env` of `~/.claude/settings.json`. The identity is kept in a local
file, never in this repository, which is public:
`~/.Jarvis/config-local/agent-identity`. The path is fixed, so every worktree
reads the same file. It must be untracked and ignored by Git, and the check
refuses it otherwise. It is parsed, never sourced: one `key=value` per line,
`#` comments and blank lines, and an unknown key, a duplicate, an empty value,
quotes, trailing spaces or CRLF are each reported with their line number.

```ini
login=my-agent-account
email=12345+my-agent-account@users.noreply.github.com
ssh_key=~/.ssh/id_ed25519_agent_claude_<hostname>
gh_config_dir=~/.config/gh-agent
repos=owner/repo
# author_name=Claude Code
```

`login` is the machine account, `email` its verified email (commits are
attributed by it), `ssh_key` this machine's private key for it, `gh_config_dir`
the `GH_CONFIG_DIR` the agent's `gh` uses, which must not be your own, and
`repos` the repositories it works in.

## The checks

Every check prints one line, `OK`, `MISSING`, `WRONG` or `WARN` (or `SKIP`, for a
check that cannot run until an earlier one passes), and for anything that is
not `OK` an exact `fix:` line. All of them run, so one run shows
everything, and the last line, `Next: step N of 6 — …`, names the earliest step
still failing, so rerunning `--check` always tells you the single next thing to
do. The checks follow the order a new machine is set up in:

1. the config file exists, is private and is valid;
2. this machine's SSH key exists;
3. its public key is on the machine account, so GitHub answers `Hi <login>!`;
4. `gh` is logged in as that account, with no `GH_TOKEN` in the way;
5. the account can push to each repository: not invited, invited but not
   accepted, and accepted with a role above Write are three different fixes;
6. the settings can take the identity without overwriting anything.

```sh
bash ~/.Jarvis/scripts/apply-agent-identity.sh --setup    # a new machine: create the file and the key, guided
bash ~/.Jarvis/scripts/apply-agent-identity.sh --check    # run every check, write nothing
bash ~/.Jarvis/scripts/apply-agent-identity.sh            # check, and write only if all pass
bash ~/.Jarvis/scripts/apply-agent-identity.sh --unapply  # remove exactly what a run wrote
bash ~/.Jarvis/tests/agent-identity.sh
```

`--check --offline` runs only the checks that read this machine: no SSH, `gh`, repository or
git-behaviour check. `doctor.sh --quick` uses it at the start of a session.

## What a run writes

`--setup` is interactive. After asking, it creates the config file from values
it validates as you type them, and generates the key with `ssh-keygen` only when
the key file does not exist: an existing key is never overwritten or modified.
It prints the public key and where to add it, prints the `gh auth login` command
for the agent's config directory, and finishes with the full check. It never
writes `settings.json`, and it never touches your own `gh` login or keys.

A real run merges `GIT_AUTHOR_NAME`, `GIT_COMMITTER_NAME`, `GIT_AUTHOR_EMAIL`,
`GIT_COMMITTER_EMAIL`, `GIT_SSH_COMMAND`, `GH_CONFIG_DIR`,
`JARVIS_AGENT_IDENTITY` and the `GIT_CONFIG_*` pairs below into `env`, keeps a backup, and records what it wrote in
`~/.claude/agent-identity.applied.json`. A key that someone else set to a
different value is reported as a conflict and is not overwritten, and a
settings file that changes while the script runs is not written. A running Claude Code session
may pick the new environment up at once (on this machine one did), and a new one
does. Removing it is not symmetric: after `--unapply`, a running session keeps
the old values, and so does the background daemon (the `claude` process that
hosts background sessions). The daemon applied them to its own environment and
passes them to every session it starts, `claude respawn` included (seen on
2026-11-09: `ps eww` on its `bg-pty-host` child still showed the agent's
`GH_CONFIG_DIR`). So after `--unapply`, act from a new foreground session, and
expect background sessions to keep the old identity until the daemon restarts.
The agent's git is also forced onto SSH
(`GIT_CONFIG_COUNT` and the `url.git@github.com:.insteadOf` and
`credential.helper` pairs), because an HTTPS remote ignores `GIT_SSH_COMMAND` and
would push with the credentials in the operator's keychain, as the wrong account.
Commands you type yourself with `!` in Claude Code also run with this identity
(verified on 2026-11-02 in #14: `!` printed the author `Claude Code` and the login
`agent-claude-code`); use an external terminal to act as yourself. Codex's `!` is
noted in the Codex part below.

## Known limits

Known limits, not checked: `git -c include.path=…`, a token embedded in a push
URL, `GIT_ASKPASS` and `SSH_ASKPASS`, and an `ssh_config` `ProxyCommand` or
port 443 setup that the check then fails, because `-F /dev/null` ignores it.
One wrong-account case is not caught: `login=` set to the operator's own
account on an organization repository where it only has Write, on a machine
with neither the operator's `gh` login nor an operator SSH key, after the key
and the `gh` login were made in a browser signed in as the operator. Use a
separate machine account, and sign in as it in a private window. And keep the
agent's key off the default paths (`~/.ssh/id_ed25519` and the like) and out of
`ssh-agent`: otherwise a plain `ssh` presents it too, and the operator check
reports the agent's own login as the operator's.

## Codex

**Codex.** `--codex` gives Codex the same identity: the same account, its own SSH key
(so that key can be revoked alone) and the author name `Codex`. The mechanism is
different, because Codex strips `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_n`,
`GIT_CONFIG_VALUE_n` and `GIT_CONFIG_PARAMETERS` from the commands it runs, so the
forced-SSH git config above cannot travel that way. What does reach every command is
`[shell_environment_policy] set` in `~/.codex/config.toml` (`$CODEX_HOME` if set), and
it carries `GIT_CONFIG_GLOBAL`: a gitconfig of ours, `agent-identity.gitconfig`, that
includes your own global config, empties `credential.helper` after it, and rewrites
`https://github.com/` to SSH. The same `set` carries the author and committer name and email, `GIT_SSH_COMMAND`,
`GH_CONFIG_DIR` and `JARVIS_AGENT_IDENTITY` as the Claude Code environment does, and blanks `GH_TOKEN`, `GITHUB_TOKEN`,
`GH_ENTERPRISE_TOKEN`, `GITHUB_ENTERPRISE_TOKEN` and `GH_HOST`, because Codex hands
its whole environment on. A real `--codex` run, once every check passes, writes that
gitconfig (mode 600), appends one delimited block to `config.toml` (the rest of the
file stays byte-identical, and the previous copy is `config.toml.agent-identity-backup`),
and records both in `agent-identity.applied.json` beside them. A
`shell_environment_policy` that this script did not write, in `config.toml`, in a
profile, or in the `.codex/config.toml` of a project you trust, is reported and never
overwritten. Reading `config.toml` needs a `python3` with `tomllib` (Python 3.11+) on
`PATH`. `--unapply --codex` removes the block only if it is byte-identical to the
record. The Codex guard cannot see that policy (a Codex hook gets Codex's own
environment, not its commands'), so it takes the record's presence as "the identity is
applied" and then refuses the same overrides as the Claude Code guard does ([the agent-identity switch](./guard.md#the-agent-identity-switch)); it does not compare its own
environment with anything. A `JARVIS_AGENT_IDENTITY` marker inherited from a Claude
Code session counts for nothing there: the record is the only thing that makes the
identity applied under Codex.

`--check --codex` also reports a state that is only partly there as `MISSING`: a record
with no `agent-identity.gitconfig` (the policy's `GIT_CONFIG_GLOBAL` would point at
nothing, and git would fall back to your own credentials over HTTPS), or a record whose
block is gone from `config.toml`. The fix is the plain `--codex` run. The Codex guard
likewise trusts the record only while its block is in `config.toml` exactly once and the
gitconfig still has the recorded sha256, and refuses GitHub writes until `--check --codex`
is clean again. The same `set` carries `GIT_TERMINAL_PROMPT` as `0`, and `GIT_ASKPASS` and
`SSH_ASKPASS` as `/usr/bin/false`, so an HTTPS push that slips through fails instead of
asking for a password.

Codex strips `GIT_CONFIG_COUNT`, so a repository's own `.git/config`, or an `includeIf`, is
read after our gitconfig and can add a credential helper, or a `pushInsteadOf` back to
HTTPS. `--check --codex` runs the URL, last-helper, remote and `git credential fill`
checks inside every project that `config.toml` trusts and that is a Git work tree, and
reports the rule and the file it comes from. Other clones are not checked. To check one
by hand, from inside it, run
`printf 'protocol=https\nhost=github.com\n\n' | env -u GIT_CONFIG_COUNT GIT_CONFIG_GLOBAL=~/.codex/agent-identity.gitconfig GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false SSH_ASKPASS=/usr/bin/false git credential fill`:
it must fail (a URL-specific `credential.<url>.helper` shows up only here, not in the
helper list), and with the same `env`, `git remote get-url --all` and `git remote get-url --push --all`
for each remote must print every github.com URL (judged by its host, in any case) as SSH with the
user `git`: `git@github.com:…`, `ssh://git@github.com/…` or `ssh://git@github.com:22/…`. Another
user or port, or `https://` or `http://`, fails, and a remote whose URLs cannot be
read fails too. Codex 0.166.0 source inspection on 2026-11-04 confirmed that
discovered nested trusted project configuration loads, and legacy
`/etc/codex/managed_config.toml` or MDM managed configuration can override the full
config layer. The same source shows `include_only` filters after `set`; a runtime
check confirmed all three identity variables absent when excluded. Modern
managed-requirements interaction with this policy was not found. Follow-up issue
[#64](https://github.com/ShenYo/Jarvis/issues/64) tracks checks for effective policy
overrides. The measured `include_only` case was an explicit `codex -c` override, not
a failure of the default installed policy; arbitrary other `-c` and `--profile`
overrides remain caller-controlled. See the [dated verification and source
citations](./dispatch/codex-verification.md#verification-20261104-2324-codex-cli-01660).

Two more config keys, used only by `--codex`: `codex_ssh_key`, required, Codex's own
private key, which must not be `ssh_key`; and `codex_author_name`, optional, default
`Codex`. Claude Code ignores them. The commands for a new machine are in [Setting up a new machine](./setup-new-machine.md#codex).

Verified 2026-11-02 with codex-cli 0.166.0: approved escalated commands retained
all four identity variables; commands entered with `!` retained the two tested
variables and Git author `Codex`. On 2026-11-04, `!gh api user -q .login` returned
`agent-claude-code` twice, and `sh -c '$GIT_SSH_COMMAND -T git@github.com'`
authenticated as `agent-claude-code`. The owner also printed `GIT_SSH_COMMAND`, confirming the dedicated
`id_ed25519_agent_codex_<HOST>` key with `IdentitiesOnly=yes`. Use an external terminal for personal commits; owner identity was
confirmed there. See [Codex identity verification](./dispatch/codex-verification.md#verification-20261104-2324-codex-cli-01660).

## A separate Codex account

Codex can use a separate GitHub account instead of sharing this one. Add `codex_login`,
`codex_email` and `codex_gh_config_dir` to the config file by hand (`--setup --codex`
never adds them), log `gh` in as that account in its own directory, and invite it to
every repository. With `codex_login` different from `login`, the other two are
required and the `gh` directory must differ from `gh_config_dir`; every `--codex`
check, and what is written, then use that account. `codex_login` equal to `login`
means the same as not set. A `codex_email` or `codex_gh_config_dir` without `codex_login` is an
error, and `codex_email` must differ from `email`.

## agy

`apply-agent-identity.sh --agy` gives `agy` CLI (observed on `agy` CLI 1.5.21) the
same machine account with its own SSH key, so that key can be revoked alone. Unlike
Claude Code, `agy` has no `settings.json` `env` block (`--settings '{"env":...}'` is
rejected), and `~/.local/bin/agy` is auto-updated in place. However, probes on `agy`
CLI 1.5.21 confirmed that `agy` passes its launch environment verbatim into both
`run_command` and `PreToolUse` hooks — including `GIT_CONFIG_COUNT`,
`GIT_CONFIG_KEY_n`, `GIT_CONFIG_VALUE_n`, and `JARVIS_AGENT_IDENTITY`.

A real `--agy` run writes, only when every check passes:

- `${AGY_CONFIG_DIR:-~/.gemini/config}/bin/agy` (mode 700): a generated wrapper script
  that checks `JARVIS_AGY_WRAPPED` (exiting 126 if already set so a non-managed shim
  cannot loop back into it, which also means `agy` cannot be started again from inside an
  `agy` session — `run_command`, `!`, or a terminal it opens), finds the real `agy`
  binary on `PATH` (skipping any candidate whose second line is the managed header —
  copies, symlinks, and hardlinks — wherever it is, and falling back to
  `~/.local/bin/agy`), unsets hijacking variables (`GH_TOKEN`, `GITHUB_TOKEN`,
  `GH_ENTERPRISE_TOKEN`, `GITHUB_ENTERPRISE_TOKEN`, `GH_HOST`, `GIT_CONFIG_PARAMETERS`,
  `GIT_CONFIG_GLOBAL`, `GIT_CONFIG_SYSTEM`, `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`,
  `GIT_OBJECT_DIRECTORY`, `GIT_ALTERNATE_OBJECT_DIRECTORIES`, `GIT_NAMESPACE`, and any
  inherited `GIT_CONFIG_*`), pins `AGY_CONFIG_DIR` (exported when non-default, unset in
  the default case), exports the identity environment and `JARVIS_AGY_WRAPPED=1`, and
  `exec`s the real binary.
- `${AGY_CONFIG_DIR:-~/.gemini/config}/agent-identity.applied.json` (mode 600): records
  the `env` map, wrapper path, and wrapper `sha256`.

Because `agy` preserves `GIT_CONFIG_COUNT`, HTTPS remotes are forced onto SSH with
`GIT_CONFIG_COUNT=2`: `url.git@github.com:.insteadOf=https://github.com/` (for fetch,
this applies unless an `insteadOf` rule in any config file matches a longer prefix or
an equal-length one; for push, any matching `pushInsteadOf` rule in any config file
wins, whatever its length; `--check --agy` tests the system, global, and XDG rules for
each configured repo) and an empty `credential.helper`
(outranking both `~/.gitconfig` and per-repo `.git/config`), paired with fail-closed
`GIT_TERMINAL_PROMPT=0`, `GIT_ASKPASS=/usr/bin/false`, and `SSH_ASKPASS=/usr/bin/false`.

The script never edits shell rc files. To use the wrapper by default, prepend
`$HOME/.gemini/config/bin` to `PATH` in your own shell rc (for example `~/.zshrc`), or
invoke `~/.gemini/config/bin/agy` directly. A pre-existing wrapper not recorded in
`agent-identity.applied.json` — or one whose `sha256` changed since apply — is a
`CONFLICT`: `--agy` refuses to overwrite it and `--unapply --agy` refuses to remove it.

Two config keys are used by `--agy`: `agy_ssh_key` (required for `--agy`, must differ
from both `ssh_key` and `codex_ssh_key`) and `agy_author_name` (optional, default
`agy`). `--agy` reuses `login`, `email`, `gh_config_dir`, and `repos`. The commands for
a new machine are in [Setting up a new machine](./setup-new-machine.md#agy).

**Guard integration.** When `JARVIS_AGENT_IDENTITY` is set in the hook's environment,
`bash-guard.py --agy` verifies the environment against
`${AGY_CONFIG_DIR:-~/.gemini/config}/agent-identity.applied.json` and refuses identity
overrides on GitHub writes (`GH_TOKEN`, `git -c credential.*`, `env -u GH_CONFIG_DIR`,
etc.), matching Claude Code. The `--require-identity` switch stays **off** for `agy`,
because `~/.gemini/config/hooks.json` is shared with Antigravity IDE.

**Known limit: an `agy` session can rewrite its own wrapper.** `agy`'s file-writing and
file-editing tools are not seen by the `run_command` guard, so a session can modify
`~/.gemini/config/bin/agy` directly. A wrapper with the identity stripped makes the next
`agy` CLI session act as the owner with no refusal, because `--require-identity` stays
off for `agy`. Both `apply-agent-identity.sh --check --agy` and `scripts/doctor.sh`
verify the wrapper's `sha256` against `agent-identity.applied.json` and report any
change, so run `scripts/doctor.sh` after any doubt. For fetch, any `url.*.insteadOf`
rule in a config file matching a longer or equal-length prefix wins over the env rule;
for push, any matching `url.*.pushInsteadOf` rule in a config file wins, whatever its
length (`--check --agy` catches system, global, and XDG rules, while per-repo rules are
tracked in #136).

**Antigravity IDE stays on the owner's identity.** Antigravity IDE (observed on 2.36.0)
is a signed macOS app bundle launched by LaunchServices with no per-app environment
injection point short of global changes (`launchctl`, `~/.gitconfig`, or shell rc
exports), which would leak the agent identity into the owner's own terminals. It
therefore runs on the owner's identity without `JARVIS_AGENT_IDENTITY` set, and
`bash-guard.py --agy` leaves its GitHub writes unblocked by identity rules.

**External terminal for personal Git/GitHub work.** Any child process spawned inside an
`agy` CLI session launched through the wrapper inherits the agent identity environment.
Use a separate external terminal to commit, push, or approve pull requests as yourself.
