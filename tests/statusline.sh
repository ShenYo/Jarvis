#!/usr/bin/env bash
# Tests for scripts/apply-statusline.sh, statusline/claude-statusline.sh, and
# statusline/agy-statusline.sh, each in its own sandbox HOME, so the real
# ~/.claude, ~/.codex, and ~/.gemini/antigravity-cli are never read or written.
set -uo pipefail

for v in $(compgen -e | grep -E '^(GIT_CONFIG_|GIT_AUTHOR_|GIT_COMMITTER_)'); do unset "$v"; done
unset GIT_SSH_COMMAND GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN \
  GITHUB_ENTERPRISE_TOKEN GH_HOST JARVIS_AGENT_IDENTITY JARVIS_REQUIRE_AGENT_IDENTITY CODEX_HOME CLAUDE_CONFIG_DIR \
  XDG_CONFIG_HOME AGY_CLI_DIR STATUSLINE_NOW CLAUDE_USAGE_CACHE_FILE HERDR_QUOTA_CACHE SESSION_CTX_CACHE_DIR

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
apply="${APPLY_STATUSLINE:-$repo/scripts/apply-statusline.sh}"
claude_src="$repo/statusline/claude-statusline.sh"
agy_src="$repo/statusline/agy-statusline.sh"
codex_spec="$repo/statusline/codex-tui.json"

root=$(mktemp -d "${TMPDIR:-/tmp}/statusline-test.XXXXXX") && [ -n "$root" ] || exit 1
root=$(cd -P "$root" && pwd -P) || exit 1
echo "sandboxes: $root"

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); fails=$((fails + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     /' "$2" | head -14; }
check() {
  local name=$1; shift
  if "$@"; then ok "$name"; else fail "$name" "${dir:-}/out"; fi
}

n=0
sandbox() {
  n=$((n + 1))
  dir="$root/$n"
  cl="$dir/.claude"
  cx="$dir/.codex"
  ag="$dir/.gemini/antigravity-cli"
  mkdir -p "$dir"
}
run() {
  HOME="$dir" bash "$apply" "$@" >"$dir/out" 2>&1
}
snapshot() {
  (cd "$1" && find . \( -type f -o -type l \) ! -name out ! -name 'snap.*' | sort |
    while IFS= read -r f; do
      if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
      else printf '%s %s\n' "$f" "$(cksum <"$f")"; fi
    done)
}

# 1. Fresh apply with all 3 CLIs present, preserving existing settings/comments
sandbox
mkdir -p "$cl" "$cx" "$ag"
printf '{"theme":"dark","permissions":{"allow":["Bash(git status)"]}}\n' >"$cl/settings.json"
printf '{"permissions":{"allow":["Read"]}}\n' >"$ag/settings.json"
cat >"$cx/config.toml" <<'TOML'
# user comment
model = "gpt-5"

[tui]
theme = "one-half-dark" # keep theme
screen_reader_detection_done = true

[projects."/tmp/demo"]
trust_level = "trusted"
TOML

run; rc=$?
check "fresh all 3: exit 0" test "$rc" = 0
check "fresh all 3: Claude script copied, executable, not linked" test -f "$cl/statusline-command.sh" -a -x "$cl/statusline-command.sh" -a ! -L "$cl/statusline-command.sh"
check "fresh all 3: Claude script matches repo" cmp -s "$claude_src" "$cl/statusline-command.sh"
check "fresh all 3: Claude settings has .statusLine and keeps theme" jq -e '.statusLine.command == "bash ~/.claude/statusline-command.sh" and .statusLine.type == "command" and .theme == "dark" and (.permissions.allow | length == 1)' "$cl/settings.json" >/dev/null
check "fresh all 3: agy script copied, executable, not linked" test -f "$ag/statusline-command.sh" -a -x "$ag/statusline-command.sh" -a ! -L "$ag/statusline-command.sh"
check "fresh all 3: agy script matches repo" cmp -s "$agy_src" "$ag/statusline-command.sh"
check "fresh all 3: agy settings has .statusLine with enabled=true and keeps permissions" jq -e '.statusLine.command == "bash ~/.gemini/antigravity-cli/statusline-command.sh" and .statusLine.enabled == true and .permissions.allow[0] == "Read"' "$ag/settings.json" >/dev/null
check "fresh all 3: Codex TOML validates and keeps theme, comments, and other tables" python3 - "$cx/config.toml" "$codex_spec" <<'PY'
import json, sys, tomllib
with open(sys.argv[1], "rb") as f:
    parsed = tomllib.load(f)
with open(sys.argv[2], "r", encoding="utf-8") as f:
    spec = json.load(f)
txt = open(sys.argv[1], "r", encoding="utf-8").read()
assert parsed["model"] == "gpt-5"
assert parsed["tui"]["theme"] == "one-half-dark"
assert parsed["tui"]["screen_reader_detection_done"] is True
assert parsed["tui"]["status_line"] == spec["status_line"]
assert parsed["tui"]["status_line_use_colors"] is True
assert parsed["projects"]["/tmp/demo"]["trust_level"] == "trusted"
assert "# user comment" in txt and "# keep theme" in txt
PY
check "fresh all 3: backups created for modified existing settings/config, not new scripts" test -f "$cl/settings.json.statusline-backup" -a -f "$ag/settings.json.statusline-backup" -a -f "$cx/config.toml.statusline-backup" -a ! -e "$cl/statusline-command.sh.statusline-backup"

# 2. Idempotent re-run creates no backups and changes zero bytes
rm -f "$cl/settings.json.statusline-backup" "$ag/settings.json.statusline-backup" "$cx/config.toml.statusline-backup"
snapshot "$dir" >"$dir/snap.before"
run; rc=$?
snapshot "$dir" >"$dir/snap.after"
check "idempotent: exit 0" test "$rc" = 0
check "idempotent: nothing changed" cmp -s "$dir/snap.before" "$dir/snap.after"
check "idempotent: no backup created" test ! -e "$cl/settings.json.statusline-backup" -a ! -e "$ag/settings.json.statusline-backup" -a ! -e "$cx/config.toml.statusline-backup"

# 3. --check clean vs drift
snapshot "$dir" >"$dir/snap.before"
run --check; rc=$?
snapshot "$dir" >"$dir/snap.after"
check "--check clean: exit 0" test "$rc" = 0
check "--check clean: touches no file" cmp -s "$dir/snap.before" "$dir/snap.after"

echo "# drift" >>"$cl/statusline-command.sh"
run --check; rc=$?
check "script drift: --check exits 1" test "$rc" = 1
run; rc=$?
check "script drift: re-apply succeeds and backs up old script" test "$rc" = 0 -a -f "$cl/statusline-command.sh.statusline-backup" && cmp -s "$claude_src" "$cl/statusline-command.sh"

jq '.statusLine.command = "other"' "$cl/settings.json" >"$cl/settings.tmp" && mv "$cl/settings.tmp" "$cl/settings.json"
run --check; rc=$?
check "JSON drift: --check exits 1" test "$rc" = 1
run; rc=$?
check "JSON drift: re-apply restores statusLine" jq -e '.statusLine.command == "bash ~/.claude/statusline-command.sh"' "$cl/settings.json" >/dev/null

python3 - "$cx/config.toml" <<'PY'
import sys
t = open(sys.argv[1]).read().replace("status_line_use_colors = true", "status_line_use_colors = false")
open(sys.argv[1], "w").write(t)
PY
run --check; rc=$?
check "Codex color drift: --check exits 1" test "$rc" = 1
run; rc=$?
check "Codex color drift: re-apply restores true" python3 -c "import tomllib; assert tomllib.load(open('$cx/config.toml','rb'))['tui']['status_line_use_colors'] is True"

# 4. --check on empty directories writes nothing and exits 1
sandbox
mkdir -p "$cl" "$cx" "$ag"
run --check; rc=$?
check "--check empty: exits 1" test "$rc" = 1
check "--check empty: writes nothing" test ! -e "$cl/statusline-command.sh" -a ! -e "$cl/settings.json" -a ! -e "$cx/config.toml" -a ! -e "$ag/settings.json"

# 5. Codex TOML edge cases: absent config.toml, no [tui] section, multi-line status_line, invalid TOML
sandbox
mkdir -p "$cx"
run; rc=$?
check "Codex absent config.toml: created with mode 0600 and valid [tui]" test "$rc" = 0 -a -f "$cx/config.toml" -a ! -e "$cx/config.toml.statusline-backup" &&
  python3 -c "import os, stat, tomllib; assert stat.S_IMODE(os.stat('$cx/config.toml').st_mode) == 0o600; assert tomllib.load(open('$cx/config.toml','rb'))['tui']['status_line_use_colors'] is True"

sandbox
mkdir -p "$cx"
printf 'model = "gpt-5"\n' >"$cx/config.toml"
run; rc=$?
check "Codex without [tui]: appends [tui]" test "$rc" = 0 &&
  python3 -c "import tomllib; d = tomllib.load(open('$cx/config.toml','rb')); assert d['model'] == 'gpt-5' and d['tui']['status_line_use_colors'] is True"

sandbox
mkdir -p "$cx"
cat >"$cx/config.toml" <<'TOML'
[tui]
theme = "dark"
status_line = [
  "old-a",
  "old-b",
] # multi-line comment
status_line_use_colors = false

[other]
k = 1
TOML
run; rc=$?
check "Codex multi-line array: cleanly replaced and parsed" test "$rc" = 0 &&
  python3 -c "import json, tomllib; d = tomllib.load(open('$cx/config.toml','rb')); s = json.load(open('$codex_spec')); assert d['tui']['status_line'] == s['status_line'] and d['tui']['status_line_use_colors'] is True and d['tui']['theme'] == 'dark' and d['other']['k'] == 1"

sandbox
mkdir -p "$cl" "$cx"
printf 'not = [valid\n' >"$cx/config.toml"
run --check; rc=$?
check "Codex invalid TOML --check: exits 1" test "$rc" = 1 && grep -q "could not be parsed as TOML" "$dir/out"
run; rc=$?
check "Codex invalid TOML: exits 2 and pre-flight writes nothing to Claude" test "$rc" = 2 -a ! -e "$cl/statusline-command.sh" -a ! -e "$cl/settings.json"

# 6. Symlink at script destination (even pointing to identical source)
sandbox
mkdir -p "$cl"
cp "$claude_src" "$dir/src-copy"
ln -s "$claude_src" "$cl/statusline-command.sh"
run --check; rc=$?
check "script symlink: --check exits 1 and says is a link" test "$rc" = 1 && grep -q "is a link" "$dir/out"
run; rc=$?
check "script symlink: apply replaces with regular copy and preserves source" test "$rc" = 0 -a -f "$cl/statusline-command.sh" -a ! -L "$cl/statusline-command.sh" &&
  cmp -s "$claude_src" "$cl/statusline-command.sh" && test ! -L "$claude_src"

# 7. Directory and symlink-to-directory at script destination refused
for kind in directory link; do
  sandbox
  mkdir -p "$cl" "$dir/somedir"
  dst="$cl/statusline-command.sh"
  if [ "$kind" = link ]; then ln -s "$dir/somedir" "$dst"; else mkdir "$dst"; fi
  run; rc=$?
  check "script dest $kind: apply exits 2 and Nothing was written" test "$rc" = 2 && grep -qF "Nothing was written" "$dir/out" &&
    test -z "$(ls -A "$dir/somedir")" -a ! -e "$cl/settings.json"
  run --check; rc=$?
  check "script dest $kind: --check exits 1" test "$rc" = 1
done

# 8. Script destination resolving inside checkout refused (using fake checkout)
sandbox
fake_co="$root/co-$n"
mkdir -p "$fake_co/scripts" "$fake_co/statusline" "$fake_co/inside" "$dir/.gemini"
cp "$apply" "$fake_co/scripts/apply-statusline.sh"
cp "$claude_src" "$fake_co/statusline/claude-statusline.sh"
cp "$agy_src" "$fake_co/statusline/agy-statusline.sh"
cp "$codex_spec" "$fake_co/statusline/codex-tui.json"
ln -s "$fake_co/inside" "$dir/.gemini/antigravity-cli"
HOME="$dir" bash "$fake_co/scripts/apply-statusline.sh" >"$dir/out" 2>&1; rc=$?
check "inside checkout: apply exits 2 and Nothing was written" test "$rc" = 2 && grep -qF "Nothing was written" "$dir/out" &&
  test -z "$(ls -A "$fake_co/inside")"
HOME="$dir" bash "$fake_co/scripts/apply-statusline.sh" --check >"$dir/out" 2>&1; rc=$?
check "inside checkout: --check exits 1" test "$rc" = 1

# 9. Symlinked settings.json and config.toml write through to real targets
sandbox
mkdir -p "$cl" "$cx" "$dir/dotfiles"
printf '{"keep":1}\n' >"$dir/dotfiles/claude.json"
printf 'model = "gpt-5"\n' >"$dir/dotfiles/codex.toml"
ln -s "$dir/dotfiles/claude.json" "$cl/settings.json"
ln -s "$dir/dotfiles/codex.toml" "$cx/config.toml"
run; rc=$?
check "symlinked configs: apply exits 0 and keeps symlinks" test "$rc" = 0 -a -L "$cl/settings.json" -a -L "$cx/config.toml"
check "symlinked configs: real targets updated with preserved keys" jq -e '.keep == 1 and .statusLine.command == "bash ~/.claude/statusline-command.sh"' "$dir/dotfiles/claude.json" >/dev/null &&
  python3 -c "import tomllib; d = tomllib.load(open('$dir/dotfiles/codex.toml','rb')); assert d['model'] == 'gpt-5' and d['tui']['status_line_use_colors'] is True"

# 10. Invalid JSON settings refused before writing anything
sandbox
mkdir -p "$cl" "$cx"
printf '{bad json\n' >"$cl/settings.json"
run --check; rc=$?
check "invalid JSON --check: exits 1" test "$rc" = 1 && grep -q "not a single JSON object" "$dir/out"
run; rc=$?
check "invalid JSON: exits 2 and nothing written to Claude or Codex" test "$rc" = 2 -a ! -e "$cl/statusline-command.sh" -a ! -e "$cx/config.toml"

# 11. Absent CLIs skipped cleanly without creating directories
sandbox
mkdir -p "$cl"
run; rc=$?
check "absent Codex/agy: exits 0 and does not create ~/.codex or ~/.gemini" test "$rc" = 0 -a ! -e "$cx" -a ! -e "$dir/.gemini"

sandbox
run; rc=$?
check "no CLIs present: exits 0 and creates nothing" test "$rc" = 0 -a ! -e "$cl" -a ! -e "$cx" -a ! -e "$dir/.gemini"
run --check; rc=$?
check "no CLIs present --check: exits 0" test "$rc" = 0

# 12. Missing tomllib: --check emits WARN and exits 0; apply exits 2 without writing
sandbox
mkdir -p "$cl" "$cx"
notoml="$root/notoml-bin"; mkdir -p "$notoml"
for t in bash sh env git sed grep find dirname basename cksum sort tr wc mktemp ln mkdir cp mv rm chmod cmp diff cat head tail readlink cut uname ls jq; do
  p=$(command -v "$t" 2>/dev/null || true)
  [ -n "$p" ] && [ -x "$p" ] && ln -sf "$p" "$notoml/$t"
done
printf '#!/bin/sh\nexit 1\n' >"$notoml/python3"; chmod +x "$notoml/python3"
HOME="$dir" bash "$apply" >/dev/null 2>&1  # seed Claude so Claude passes
PATH="$notoml" HOME="$dir" bash "$apply" --check >"$dir/out" 2>&1; rc=$?
check "missing tomllib --check: emits WARN and exits 0 when Claude passes" test "$rc" = 0 && grep -q '^WARN  codex statusline unchecked' "$dir/out"
# Make Codex absent? No, reset Claude settings to test apply refuses before writing
echo '{}' >"$cl/settings.json"
PATH="$notoml" HOME="$dir" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "missing tomllib apply: exits 2 and writes nothing" test "$rc" = 2 && jq -e '.statusLine == null' "$cl/settings.json" >/dev/null

# 13. Usage error exits 2
sandbox
run --nope; rc=$?
check "unknown arg: exits 2" test "$rc" = 2

# 14. Basic Claude Code statusline rendering (no rate_limits -> avoids /tmp/claude side effects)
proj="$root/proj-demo"; mkdir -p "$proj"
git -C "$proj" init -q -b feat/sl-demo
git -C "$proj" config user.email t@example.com
git -C "$proj" config user.name T
printf 'hi\n' >"$proj/a.txt"
git -C "$proj" add a.txt
git -C "$proj" commit -q -m init
claude_out=$(HOME="$root/empty-home" bash "$claude_src" <<JSON
{"model":{"display_name":"Sonnet 4.6"},"effort":{"level":"high"},"context_window":{"used_percentage":25,"total_input_tokens":12000,"total_output_tokens":3000},"workspace":{"current_dir":"$proj"}}
JSON
)
claude_plain=$(printf '%s' "$claude_out" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline basic rendering" bash -c '
  grep -qF "Sonnet 4.6 (high)" <<<"$1" &&
  grep -qF "Context 25%" <<<"$1" &&
  grep -qF "15k tokens used" <<<"$1" &&
  grep -qF "proj-demo" <<<"$1" &&
  grep -qF "feat/sl-demo" <<<"$1"
' _ "$claude_plain"

# 14b. Claude Code rate-limit rollover, GNU/BSD date formatting, and isolated cache
claude_cache_dir="$root/claude-cache"
claude_cache="$claude_cache_dir/usage.json"
refresh_glyph=$(printf '\xef\x80\xa1')

claude_expired=$(TZ=UTC LC_TIME=C STATUSLINE_NOW=1700003600 CLAUDE_USAGE_CACHE_FILE="$claude_cache" HOME="$root/empty-home" bash "$claude_src" <<'JSON'
{"model":{"display_name":"Sonnet 4.6"},"rate_limits":{"five_hour":{"used_percentage":82,"resets_at":"2023-11-14T23:13:20Z"},"seven_day":{"used_percentage":64,"resets_at":1700000000}}}
JSON
)
claude_expired_plain=$(printf '%s' "$claude_expired" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline expired rate limits roll over to 100% left" bash -c '
  grep -qF "5h 100% left" <<<"$1" &&
  grep -qF "7d 100% left" <<<"$1" &&
  ! grep -qF "18%" <<<"$1" &&
  ! grep -qF "36%" <<<"$1" &&
  ! grep -qF "$2" <<<"$1"
' _ "$claude_expired_plain" "$refresh_glyph"
check "claude statusline writes raw rate limits to CLAUDE_USAGE_CACHE_FILE without stray tmp" test -f "$claude_cache" &&
  jq -e '.five_hour.utilization == 82 and .seven_day.utilization == 64' "$claude_cache" >/dev/null &&
  test -z "$(find "$claude_cache_dir" -name '*.tmp.*')"

claude_future=$(TZ=UTC LC_TIME=C STATUSLINE_NOW=1700000000 CLAUDE_USAGE_CACHE_FILE="$claude_cache" HOME="$root/empty-home" bash "$claude_src" <<'JSON'
{"model":{"display_name":"Sonnet 4.6"},"rate_limits":{"five_hour":{"used_percentage":25,"resets_at":"2023-11-14T23:13:20Z"},"seven_day":{"used_percentage":40,"resets_at":1700100000}}}
JSON
)
claude_future_plain=$(printf '%s' "$claude_future" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline future rate limits format % left and reset times" bash -c '
  grep -qF "5h 75% left" <<<"$1" &&
  grep -qF "23:13" <<<"$1" &&
  grep -qF "7d 60% left" <<<"$1" &&
  grep -qF "Nov 16 02:00" <<<"$1"
' _ "$claude_future_plain"

claude_bad_date=$(TZ=UTC LC_TIME=C STATUSLINE_NOW=1700000000 CLAUDE_USAGE_CACHE_FILE="$claude_cache" HOME="$root/empty-home" bash "$claude_src" <<'JSON'
{"model":{"display_name":"Sonnet 4.6"},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":"not-a-date"}}}
JSON
)
claude_bad_date_plain=$(printf '%s' "$claude_bad_date" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline unparseable resets_at omits reset clock" bash -c '
  grep -qF "5h 70% left" <<<"$1" &&
  ! grep -qF "(" <<<"$1" &&
  ! grep -qF "$2" <<<"$1"
' _ "$claude_bad_date_plain" "$refresh_glyph"

# 15. No temp-dir leaks across apply, --check, and error runs
leak_tmp="$root/leak-tmp"; mkdir -p "$leak_tmp"
sandbox
mkdir -p "$cl" "$cx" "$ag"
TMPDIR="$leak_tmp" HOME="$dir" bash "$apply" >/dev/null 2>&1
TMPDIR="$leak_tmp" HOME="$dir" bash "$apply" --check >/dev/null 2>&1
printf '{bad\n' >"$cl/settings.json"
TMPDIR="$leak_tmp" HOME="$dir" bash "$apply" >/dev/null 2>&1 || true
check "no temp files left in TMPDIR" test -z "$(ls -A "$leak_tmp")"

# 16. Run agy statusline Python test suite
python3 "$repo/tests/test_agy_statusline.py" >"$dir/agy_py.out" 2>&1; rc=$?
check "agy statusline Python test suite (14 checks)" test "$rc" = 0 && grep -qF "ALL TESTS PASSED" "$dir/agy_py.out"

echo
echo "$((total - fails)) of $total passed"
if [ "$fails" = 0 ]; then echo "all $total passed"; exit 0; fi
echo "$fails FAILED"; exit 1
