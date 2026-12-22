# Statusline

> **中文摘要**：管理 Claude Code、Codex 與 agy CLI 的狀態列腳本與設定。腳本以複製（非 symlink）方式安裝，設定檔則只進行最小化鍵值合併（保留個人既有設定與 token），支援 `--check` 檢查漂移並已整合進 `bootstrap.sh` 與 `doctor.sh`。因 agy CLI 設定目錄受保護，更新後請於一般終端機執行 `apply-statusline.sh` 套用。

Jarvis keeps the canonical statusline scripts and settings under
[`statusline/`](../statusline/) and installs or checks them with
[`scripts/apply-statusline.sh`](../scripts/apply-statusline.sh).

## What is managed

| CLI | Source in Jarvis | Installed target | Config merge |
| --- | --- | --- | --- |
| **Claude Code** | [`statusline/claude-statusline.sh`](../statusline/claude-statusline.sh) | `~/.claude/statusline-command.sh` (copied, mode `0755`) | `.statusLine` in `~/.claude/settings.json` |
| **Codex** | [`statusline/codex-tui.json`](../statusline/codex-tui.json) | Built-in TUI segments only | `status_line` and `status_line_use_colors` under `[tui]` in `~/.codex/config.toml` |
| **agy CLI** | [`statusline/agy-statusline.sh`](../statusline/agy-statusline.sh) | `~/.gemini/antigravity-cli/statusline-command.sh` (copied, mode `0755`) | `.statusLine` in `~/.gemini/antigravity-cli/settings.json` |

Only CLIs whose configuration directory already exists are updated (`~/.claude`,
`~/.codex`, or `$CODEX_HOME`, and `~/.gemini/antigravity-cli`). Absent CLIs
are skipped without creating their directories. Environment overrides
`CLAUDE_CONFIG_DIR`, `CODEX_HOME`, and `AGY_CLI_DIR` relocate where
`apply-statusline.sh` copies scripts and merges settings; the `.statusLine.command`
value written into `settings.json` keeps the default `~/.claude/statusline-command.sh`
and `~/.gemini/antigravity-cli/statusline-command.sh` paths.

## Usage

Run from a normal terminal:

```sh
bash ~/.Jarvis/scripts/apply-statusline.sh          # install or update
bash ~/.Jarvis/scripts/apply-statusline.sh --check  # read-only drift check
```

- **Scripts are copied, not linked:** if a destination is a symlink, `--check`
  reports it and exits `1`, while apply atomically replaces the symlink with a
  regular executable file without modifying the symlink target.
- **Backups:** overwriting a modified script or config file creates a
  `<file>.statusline-backup` copy first. Repeating apply when already up to
  date changes nothing and writes no backup.
- **Surgical merges:** other settings, hooks, comments, and keys in
  `settings.json` and `config.toml` are left intact. Checking or patching
  Codex `config.toml` uses Python 3.11+ `tomllib`; during `--check`, if
  `tomllib` is missing, `apply-statusline.sh` emits a `WARN  ` line so
  [`scripts/doctor.sh`](../scripts/doctor.sh) reports `statusline` as
  `UNVERIFIED`. Codex patching writes under the `[tui]` table header, adding
  one when there is none (sub-tables such as `[tui.keymap]` may exist); a
  `config.toml` that defines `tui` with dotted keys (such as `tui.theme = ...`)
  or an inline table fails safely (`exit 2`) without modifying the file.
- **agy CLI protection boundary:** `~/.gemini/antigravity-cli` is protected
  from direct agent edits during AI sessions. Edit [`statusline/agy-statusline.sh`](../statusline/agy-statusline.sh)
  here in Jarvis, run tests, and apply it to your machine by running
  `bash ~/.Jarvis/scripts/apply-statusline.sh` in a normal terminal.
