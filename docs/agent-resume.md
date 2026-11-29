# Agent resume

> **中文摘要**：重開機或 herdr-core 重啟後，原本跑著 agent（Claude Code、Codex、agy）的 terminal 會被還原成新的 shell；agent resume 讓那個 shell 自動接回原本的 session。若 agent 在 turn 中途被切斷，會帶著 `[auto-resume]` prompt，要求它先檢查實際狀態再繼續。本文說明運作方式、安裝內容與位置、`--check`、Codex 的 `/hooks` 信任、已知限制，以及如何移除。

After a reboot or a herdr-core restart, a terminal whose agent (Claude Code,
Codex or agy) was lost comes back as a fresh shell. Agent resume makes that
shell resume the agent's session by itself. If the agent was cut off in the
middle of a turn, it resumes with an `[auto-resume]` prompt that asks it to
verify the real state before it continues.

It acts only in a herdr-core terminal: `HC_TERMINAL_ID` must be set, and the
shell's parent process must be `herdr-core`. A nested shell, such as the one a
Claude Code tool call starts, never touches the state.

## How a session is remembered and cleared

State is one JSON file per terminal, `$XDG_STATE_HOME/agent-resume/<terminal
id>.json` (`XDG_STATE_HOME` defaults to `~/.local/state`). It holds the app, the
session id, the working directory, the terminal's `created_ms` and whether a turn
is running.

- **Remembered.** When you launch `claude`, `codex` or `agy` in the terminal's
  root shell, the zsh `preexec` hook records the app and any session id on the
  command line (`claude --resume X`, `codex resume X`, `agy --conversation X`).
  The agent's own hooks then fill in the real session id and the busy flag on
  every event. The working directory is taken when the session starts (`mark`, and
  a `SessionStart` whose source is `startup`, `resume` or `clear`) and kept after
  that, because a session is found again from the folder it was started in.
- **Cleared.** When the agent exits and the shell is back at its prompt, `precmd`
  deletes the file, so a terminal where you simply quit an agent is not resumed.
  A new shell also deletes a file whose `created_ms` differs from the terminal's
  (the address was reused by another terminal), and a background `gc` drops the
  file of a terminal `hc ls --all --json` lists as `finished` or `exited`, and of
  one it does not list once the file is a week old. A terminal that is only not
  live yet (recovery restores them one by one) keeps its file.
- **Resumed.** A new root shell that finds its terminal's file reads it with
  `pending`, changes to the saved directory and runs the resume command (`precmd` clears a file only after a command has run in
  that shell, so a shell whose `pending` printed nothing does not lose it):
  `claude --resume <id>` (else `claude --continue`), `codex resume <id>` (else
  `codex resume --last`), `agy --conversation <id>` (else `agy --continue`).

## Busy and the `[auto-resume]` prompt

A prompt (`UserPromptSubmit`) marks the terminal busy. `Stop`, `StopFailure`,
`Interrupt` and the idle notification (`Notification`, matcher `idle_prompt`)
mark it idle, and so does `SessionStart`, except the one a compaction fires in the
middle of a turn (`source` is `compact`), which keeps the state as it was. A reboot in the middle of a turn
therefore leaves `busy` true.

A busy terminal resumes with the continue prompt appended (for agy it goes after
`--prompt-interactive`). The prompt says the last turn was cut off, that its last
tool call may or may not have run, and asks the agent to check `git status`, the
files, running processes and the last command's result first, not to redo
irreversible operations (push, delete, migration, anything sent outside) and to
ask when unsure. An idle terminal resumes with no prompt.

## What it installs, and where

`scripts/apply-agent-resume.sh` makes three changes, each left alone when it is
already right:

| What | Where |
| --- | --- |
| `agent_resume.py` and `agent-resume.zsh`, copied (never linked) so it works where this repository is absent | `$AGENT_RESUME_HOME`, default `~/.config/agent-resume` |
| One `source` line, with a comment above it | `${ZDOTDIR:-$HOME}/.zshrc`; a line that already names `agent-resume.zsh` counts, whatever its form |
| Hook handlers: `SessionStart`, `UserPromptSubmit`, `Stop`, `StopFailure`, `Notification` (matcher `idle_prompt`) | `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json` |
| Hook handlers: `SessionStart`, `UserPromptSubmit`, `Stop`, `Interrupt` | `${CODEX_HOME:-~/.codex}/hooks.json`, only when that directory exists |

A handler is the script's own when its command contains
`agent_resume.py" hook ` (the file's name, the closing quote of its path, the word
`hook`), whatever `AGENT_RESUME_HOME` is. Only those are replaced, never duplicated, by
one group placed first in each event's list, and a group they leave empty is
removed. Every other hook entry and every other key stays as it was, in its
order. Before anything is written, both hook files are checked: each must be a JSON
object whose `hooks` is absent or an object of arrays, and the folder of the zshrc
must exist; otherwise the script exits 2 naming the file and changes nothing. First, because the Claude Code guard keeps its own entries last in each
hook list and `apply-claude-guard.sh --check` compares order: a resume group
after them would make the guard report drift, whichever of the two runs first.

## Checking it

```sh
bash ~/.Jarvis/scripts/apply-agent-resume.sh --check
```

It changes nothing. Exit 0 means everything is installed (`already installed`),
1 means applying would change something (each change is listed), 2 means an
error, such as a `settings.json` that is not a JSON object. `scripts/doctor.sh`
reports the same check as `agent-resume`.

## Codex trust

Codex runs a new or changed hook only after you trust it. After installing, or
after the hook command changes, start Codex, open `/hooks` and trust the
agent-resume entries. The installer never writes that trust, and `bootstrap.sh`
does not stop for it. Until you trust them, Codex sessions are not tracked and
the terminal falls back to the command line recorded when you launched `codex`.

## Limits

- agy has no session hook, so it is resumed with `--continue` unless the launch
  command named a `--conversation`; and it is never marked busy.
- A resume drops the original launch flags (model, permission mode, and so on);
  only the session is restored.
- A Claude Code turn interrupted with Esc stays busy until the idle notification
  arrives, about 60 seconds later; a reboot in that window resumes with the
  `[auto-resume]` prompt although nothing was running.
- Shells started before the install are not tracked. Open a new terminal.
- Agents started inside another agent's tool shell (for example `claude -p` from
  a Bash tool) are ignored on purpose.

## Removing it

```sh
bash ~/.Jarvis/scripts/uninstall.sh            # a dry run: lists what it would do
bash ~/.Jarvis/scripts/uninstall.sh --remove
```

Step 4 of the uninstaller takes the handlers out of both hook files (a group they
leave empty goes), first copying each file to `<file>.agent-resume-backup`, which
must not exist yet. It removes the source line from `.zshrc` only when it is
exactly the line the installer writes, and reports `left` for anything else. It
removes the two installed files only when they are byte-identical to this
checkout's copies, and leaves them if a hooks file could not be edited, so no hook
points at a missing file. The saved sessions under
`${XDG_STATE_HOME:-~/.local/state}/agent-resume` are left alone; delete them by hand
if you want them gone. A Codex `hooks.json` the installer created (the Codex
folder had none) stays as an empty `{}` file; delete it by hand if you want it gone.
The blank line the installer wrote before its comment goes with the source line,
and when the source line is `left` the two installed files are left too. See [Uninstall](./uninstall.md).
