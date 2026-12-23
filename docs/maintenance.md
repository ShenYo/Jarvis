# Maintenance

> **中文摘要**：這份文件是日常維護手冊：新增、更新、移除與驗證 Skill，修復 `~/.agents` 衝突，
> 使用 Skills CLI 時要避開的兩個行為，以及 bridge 出問題時的疑難排解指令。

Adding, updating, removing and verifying Skills, the two behaviours of the Skills CLI to avoid, and what to run when the bridge misbehaves. Why the layout is what it is: [Architecture](./architecture.md).

## Daily maintenance

### Add

Add a directory containing `SKILL.md` under `.agents/skills/` (or one level
below a grouping directory). Give it a unique `name:` frontmatter field when
the bridge name should differ from the directory name, then run the bridge
script and review:

```sh
~/.Jarvis/sync-personal-skills.sh
git -C ~/.Jarvis diff --check
git -C ~/.Jarvis status --short
```

### Update

For locally maintained content, edit the tracked files, review the diff, and
run the bridge script. For a CLI-managed Skill, inspect
[`.agents/.skill-lock.json`](../.agents/.skill-lock.json) for its source and verify that the named upstream
Skill still exists before using its owning CLI to update that named Skill.

Do not use a blanket `npx skills update -g` as routine maintenance. Upstream
can delete Skills, and a broad update can silently remove local installations.
Named, reviewed updates preserve the decision about what leaves this repository.

### Remove

Remove a canonical Skill through a reviewed Git change, then rerun
[`~/.Jarvis/sync-personal-skills.sh`](../sync-personal-skills.sh). A normal run
automatically prunes dangling bridge links whose target points inside the
canonical skills tree (`.agents/skills/`), while `--check` only reports them as
`DANGLING`. A foreign dangling link, one that points anywhere else, is left
untouched and reported, and the run exits 1 until you delete that exact link
yourself. Live tool entries are left alone; only one that holds a canonical
Skill's name is reported, as a conflict.

To inspect dangling bridge links without changing anything:

```sh
~/.Jarvis/sync-personal-skills.sh --check
```

It exits 1 while anything is `DANGLING`, missing or in conflict, so right after
a removal, before a normal run, exit 1 is expected.

### Verify

Running [`~/.Jarvis/sync-personal-skills.sh`](../sync-personal-skills.sh) is the normal bridge check. It
creates missing links; `sync-personal-skills.sh --check` reports them as
`MISSING`, `DANGLING` or `CONFLICT` and changes nothing. `scripts/doctor.sh`
runs that check together with the guard, Skill-lock and identity checks; it
repairs nothing, apart from one SSH probe that may add `github.com` to
`~/.ssh/known_hosts`. `scripts/doctor.sh --quick` runs only the guard and identity checks, with no
network, and prints nothing unless something is wrong; a Claude Code session
runs it [at startup and resume](./guard.md). For a manual read-only inspection, use:

```sh
test -L ~/.agents && test "$(cd -P ~/.agents && pwd)" = "$(cd -P ~/.Jarvis/.agents && pwd)"
find ~/.Jarvis/.agents/skills -mindepth 1 -maxdepth 2 -type f -name SKILL.md | sort
find ~/.claude/skills -maxdepth 1 -type l -print | sort
CODEX_SKILLS="${CODEX_HOME:-$HOME/.codex}/skills"
[ ! -d "$CODEX_SKILLS" ] || find "$CODEX_SKILLS" -maxdepth 1 -type l -print | sort
```

### Recover a `~/.agents` conflict

Stop if the script says `~/.agents` is a real directory or resolves elsewhere.
Compare it with the canonical directory first and decide which copy is current:

```sh
diff -ru ~/.agents ~/.Jarvis/.agents
```

After that comparison, preserve the conflicting directory under a dated backup
name, recreate the required symlink, and rerun the bridge script. Replacing it
without a backup can discard uncommitted Skills.

```sh
mv ~/.agents "$HOME/.agents.conflict-$(date +%Y%m%d-%H%M%S)"
ln -s .Jarvis/.agents ~/.agents
~/.Jarvis/sync-personal-skills.sh
```

### Recover a Skill entry conflict

The script prints `CONFLICT` when an entry under a Skill's name, in
`~/.claude/skills` or the Codex skills directory, is live but does not resolve
to that Skill's canonical directory. It never changes the entry. Look at what
the entry is and where it came from (another tool may have installed it), keep
it under a dated name if it may still be wanted, and rerun the script:

```sh
SKILLS=~/.claude/skills   # for Codex: "${CODEX_HOME:-$HOME/.codex}/skills"
ls -la "$SKILLS/<name>"
mv "$SKILLS/<name>" "$SKILLS.conflict-<name>-$(date +%Y%m%d-%H%M%S)"
~/.Jarvis/sync-personal-skills.sh
```

A relative link moved this way no longer resolves; what `ls -la` printed is the
record of where it pointed.

When the entry points at another Skill inside `.agents/skills`, two Skills
declare the same `name:`; rename one of them rather than moving the entry.

## Two CLI behaviours to know

Avoid `npx skills add -y`: its non-interactive fan-out can create unrelated
agent directories in `$HOME`. Let it prompt or select only the intended agents.

Avoid a blanket `npx skills update -g`: upstream can remove Skills that are
still locally installed
([history](./history.md#upstream-removed-installed-skills)). Use
`npx skills update -g <name>` only after checking that specific upstream Skill,
then review the diff.

That command cannot move an entry whose `ref` is a commit SHA: it fetches the
pinned commit, finds nothing newer and reports "up to date" (seen with
`skills` 1.8.1 on 2026-11-13, for the two `stablyai/orca` Skills). For such
an entry, re-add the named Skills from their source and name the agents:
`npx skills add <source> -g --skill <name> --agent <agents>`. Run it from a
plain terminal, not from inside an agent session: in the same run, started
from inside one, it detected the agent, did not prompt, and without `--agent`
installed to every agent it found, the fan-out warned against above.
Afterwards check which agent directories it wrote to. That run also dropped
the `ref` pin from both entries. After that, `npx skills update -g <name>`
moved them (`skills` 1.9.0, 2026-11-20, run per Skill from a terminal), wrote
only the named Skill's folder and lock entry, and added no agent link.

`skills` 1.12.2 (2026-12-22, [#213](https://github.com/ShenYo/Jarvis/pull/213))
also changed only the named Skills' entries, but rewrote the whole lock with its
keys sorted, so the line diff touched every entry. To see what an
update really changed, compare the lock with the committed one regardless of
key order (needs `jq`):

```sh
diff -u <(git -C ~/.Jarvis show HEAD:.agents/.skill-lock.json | jq -S .) \
  <(jq -S . ~/.Jarvis/.agents/.skill-lock.json)
```

The existing global lock filename is
[`.agents/.skill-lock.json`](../.agents/.skill-lock.json);
`skills-lock.json` is project scope. Missing `agents/openai.yaml` descriptors
are not, by themselves, a reason to reinstall.

## Troubleshooting

```sh
# Confirm the required canonical symlink and its resolved destination.
ls -ld ~/.agents ~/.Jarvis/.agents
readlink ~/.agents

# Ensure bridge directories, create/repair canonical-name links, prune stale
# owned links into .agents/skills/, and report foreign dangling entries.
~/.Jarvis/sync-personal-skills.sh

# Show dangling bridge links without changing them.
find ~/.claude/skills -maxdepth 1 -type l ! -exec test -e {} \; -print
CODEX_SKILLS="${CODEX_HOME:-$HOME/.codex}/skills"
[ ! -d "$CODEX_SKILLS" ] || find "$CODEX_SKILLS" -maxdepth 1 -type l ! -exec test -e {} \; -print

# Show canonical names that determine bridge entry names.
find ~/.Jarvis/.agents/skills -mindepth 1 -maxdepth 2 -name SKILL.md -type f \
  -exec sed -n 's/^name:[[:space:]]*//p' {} \; | sort

# Inspect CLI provenance when jq is available.
jq -r '.skills | to_entries[] | "\(.key)\t\(.value.source)\t\(.value.skillPath)"' \
  ~/.Jarvis/.agents/.skill-lock.json | sort
```

Do not solve a bridge failure by making a second real copy of `~/.agents`,
copying every Skill manually into a tool directory, or changing a project to
depend on Jarvis. Repair the one canonical copy and rerun the script.
