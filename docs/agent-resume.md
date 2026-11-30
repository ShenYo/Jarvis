# Agent resume

> **中文摘要**：重開機或 herdr-core 重啟後，原本跑著 agent（Claude Code、Codex、agy）的 terminal
> 會被還原成新的 shell；agent resume 讓那個 shell 自動接回原本的 session。若 agent 在 turn 中途被切斷，
> 會帶著 `[auto-resume]` prompt，要求它先檢查實際狀態再繼續。本文說明運作方式、安裝內容與位置、
> 檔案權限與輸入驗證、`--check`、Codex 的 `/hooks` 信任、已知限制，以及如何移除。

After a reboot or a herdr-core restart, a terminal whose agent (Claude Code,
Codex or agy) was lost comes back as a fresh shell. Agent resume makes that
shell resume the agent's session by itself. If the agent was cut off in the
middle of a turn, it resumes with an `[auto-resume]` prompt that asks it to
verify the real state before it continues.

It acts only in a herdr-core terminal: `HC_TERMINAL_ID` must be set, and the
shell's parent process must be `herdr-core`. A nested shell, such as the one a
Claude Code tool call starts, never touches the state.

So it is for machines that run [Herdr](https://herdr.dev). `bootstrap.sh`
installs it only when it finds an executable `herdr-core` the way herdr-core
finds itself: on `PATH`, else at `~/.local/bin/herdr-core`, where Herdr installs
it. Otherwise it prints `ok    Agent resume skipped: no Herdr on
this machine`; `doctor.sh` then reports `agent-resume` as `skipped`, not as a
problem. Without Herdr its hooks would only start Python on every agent event,
and Codex would ask you to trust hooks that never do anything.
`apply-agent-resume.sh` itself installs wherever it is run.

The terminal id becomes a file name, so only `^[A-Za-z0-9_-][A-Za-z0-9._-]*$` is
accepted, by `agent_resume.py` and by `agent-resume.zsh` alike; any other
`HC_TERMINAL_ID` (`../x`, a name with a space or a newline) does nothing at all.

## How a session is remembered and cleared

State is one JSON file per terminal, `$XDG_STATE_HOME/agent-resume/<terminal
id>.json` (`XDG_STATE_HOME` defaults to `~/.local/state`). It holds the app, the
session id, the working directory, the terminal's `created_ms` and whether a turn
is running. The folder is created `0700` (an older `0755` one is tightened) and a
record is written `0600`, through a temporary file in the same folder and a
rename, so other local users cannot read session ids and folders and a reader
never sees a half-written record.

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
  file of a terminal `hc ls --all --json` lists as `finished` or `exited` — or
  does not list at all — only once the record has been idle for over a week. A
  live or recovering terminal always keeps its file, and an accidentally closed
  tab's record remains recoverable for seven days.
- **Resumed.** A new root shell that finds its terminal's file reads it with
  `pending`, changes to the saved directory and runs the resume command (`precmd` clears a file only after a command has run in
  that shell, so a shell whose `pending` printed nothing does not lose it).
  `pending` prints nothing, and keeps the record, when the folder or the command
  contains a newline (the shell reads the two as two lines, and a newline could
  start a command), and the shell splits at the last newline anyway. When the saved
  folder no longer exists the resume is skipped, the record stays, and one line goes
  to stderr (`agent-resume: <dir> is gone; not resuming claude --resume <id>`); the
  agent is never started from the shell's own folder, where it might not find the
  session. The resume commands are:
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
| One `source` line, with a comment above it | `${ZDOTDIR:-$HOME}/.zshrc`; a line that already names `agent-resume.zsh` counts, whatever its form, unless it is a comment |
| Hook handlers: `SessionStart`, `UserPromptSubmit`, `Stop`, `StopFailure`, `Notification` (matcher `idle_prompt`) | `${CLAUDE_CONFIG_DIR:-~/.claude}/settings.json` |
| Hook handlers: `SessionStart`, `UserPromptSubmit`, `Stop`, `Interrupt` | `${CODEX_HOME:-~/.codex}/hooks.json`, only when that directory exists |

Each handler's command fails open:
`[ -f "<dest>/agent_resume.py" ] && /usr/bin/python3 -I "<dest>/agent_resume.py" hook <app>; exit 0`.
With the runtime gone (the folder deleted, or a `settings.json` synced to a machine
that never had it) it exits 0 instead of Python's 2, which Claude Code reads as
"block this prompt" or "keep going" from a `UserPromptSubmit` or `Stop` hook. The
runtime itself already swallows every error. Handlers written by earlier versions
(`/usr/bin/python3 -I "<dest>/agent_resume.py" hook <app>`) are recognised and
replaced by this form.

`AGENT_RESUME_HOME` is written inside double quotes into the zshrc and into those
commands, so the script exits 2 before writing anything when it contains `"`, `$`,
a backtick, a backslash or a newline.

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
reports the same check as `agent-resume`, or `skipped` when it finds no Herdr.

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
- A launch inside a compound line (`cd x && claude`, or `FOO=1 claude`) is not
  marked by `preexec`, which looks only at the line's first word. The
  agent's own hooks still record the session, because `claude` is still a child of
  the root shell: `SessionStart` (the first event, at startup) writes the app, the
  session id and the folder, and `precmd` clears it when the agent exits. So Claude
  Code is resumed; what is lost is the interval before its first hook, and agy,
  which has no hooks, is not recorded at all. Codex is recorded only once its hooks
  are trusted. Put the `cd` on its own line to have every case covered.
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
exactly the line the installer writes, and reports `left` for anything else; a line
that is only a comment naming `agent-resume.zsh` is not a source line and is ignored. It
removes the two installed files only when they are byte-identical to this
checkout's copies, and leaves them if a hooks file could not be edited (including
one that changed while the uninstaller ran, which is then not written at all), so no hook
points at a missing file. The saved sessions under
`${XDG_STATE_HOME:-~/.local/state}/agent-resume` are left alone; delete them by hand
if you want them gone. A Codex `hooks.json` the installer created (the Codex
folder had none) stays as an empty `{}` file; delete it by hand if you want it gone.
The blank line the installer wrote before its comment goes with the source line,
and when the source line is `left` the two installed files are left too. See [Uninstall](./uninstall.md).
