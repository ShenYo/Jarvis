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

# The sandbox is removed on exit (pass, fail or interrupt); set JARVIS_TEST_KEEP=1
# to keep it for debugging. The traps are set before mktemp (#165, #167).
root=
cleanup() {
  local rc=$?
  if [ -n "${root:-}" ]; then
    if [ "${JARVIS_TEST_KEEP:-0}" = 1 ]; then
      echo "kept sandbox: $root" >&2
    else
      chmod -R -- u+rwx "$root" 2>/dev/null || true
      if ! rm -rf -- "$root"; then
        echo "FAIL could not remove the sandbox $root" >&2
        [ "$rc" -eq 0 ] && exit 1
      fi
    fi
  fi
  return "$rc"
}
trap cleanup EXIT
for sig in HUP INT TERM; do trap "trap - $sig; kill -$sig \$\$" "$sig"; done
root=$(mktemp -d "${TMPDIR:-/tmp}/statusline-test.XXXXXX") && [ -n "$root" ] || exit 1
root=$(cd -P "$root" && pwd -P) || exit 1

fails=0
total=0
ok()   { total=$((total + 1)); echo "ok   $1"; }
fail() { total=$((total + 1)); fails=$((fails + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     /' "$2" | head -14; }
check() {
  local name=$1; shift
  if "$@"; then ok "$name"; else fail "$name" "${dir:-}/out"; fi
}
jq_ok() { jq -e "$@" >/dev/null; }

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
check "fresh all 3: Claude settings has .statusLine and keeps theme" jq_ok '.statusLine.command == "bash ~/.claude/statusline-command.sh" and .statusLine.type == "command" and .theme == "dark" and (.permissions.allow | length == 1)' "$cl/settings.json"
check "fresh all 3: agy script copied, executable, not linked" test -f "$ag/statusline-command.sh" -a -x "$ag/statusline-command.sh" -a ! -L "$ag/statusline-command.sh"
check "fresh all 3: agy script matches repo" cmp -s "$agy_src" "$ag/statusline-command.sh"
check "fresh all 3: agy settings has .statusLine with enabled=true and keeps permissions" jq_ok '.statusLine.command == "bash ~/.gemini/antigravity-cli/statusline-command.sh" and .statusLine.enabled == true and .permissions.allow[0] == "Read"' "$ag/settings.json"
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
check "script drift: re-apply succeeds and backs up old script" bash -c 'test "$1" = 0 -a -f "$2" && cmp -s "$3" "$4"' _ "$rc" "$cl/statusline-command.sh.statusline-backup" "$claude_src" "$cl/statusline-command.sh"

jq '.statusLine.command = "other"' "$cl/settings.json" >"$cl/settings.tmp" && mv "$cl/settings.tmp" "$cl/settings.json"
run --check; rc=$?
check "JSON drift: --check exits 1" test "$rc" = 1
run; rc=$?
check "JSON drift: re-apply restores statusLine" jq_ok '.statusLine.command == "bash ~/.claude/statusline-command.sh"' "$cl/settings.json"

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

# 5. Codex TOML edge cases: absent config.toml, no [tui] section, multi-line status_line, invalid TOML, [[array-of-tables]], dotted tui.*
sandbox
mkdir -p "$cx"
run; rc=$?
check "Codex absent config.toml: created with mode 0600 and valid [tui]" bash -c '
  test "$1" = 0 -a -f "$2" -a ! -e "$3" &&
  python3 -c "import os, stat, sys, tomllib; p = sys.argv[1]; assert stat.S_IMODE(os.stat(p).st_mode) == 0o600; assert tomllib.load(open(p, \"rb\"))[\"tui\"][\"status_line_use_colors\"] is True" "$2"
' _ "$rc" "$cx/config.toml" "$cx/config.toml.statusline-backup"

sandbox
mkdir -p "$cx"
printf 'model = "gpt-5"\n' >"$cx/config.toml"
run; rc=$?
check "Codex without [tui]: appends [tui]" bash -c '
  test "$1" = 0 &&
  python3 -c "import sys, tomllib; d = tomllib.load(open(sys.argv[1], \"rb\")); assert d[\"model\"] == \"gpt-5\" and d[\"tui\"][\"status_line_use_colors\"] is True" "$2"
' _ "$rc" "$cx/config.toml"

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
check "Codex multi-line array: cleanly replaced and parsed" bash -c '
  test "$1" = 0 &&
  python3 -c "import json, sys, tomllib; d = tomllib.load(open(sys.argv[1], \"rb\")); s = json.load(open(sys.argv[2])); assert d[\"tui\"][\"status_line\"] == s[\"status_line\"] and d[\"tui\"][\"status_line_use_colors\"] is True and d[\"tui\"][\"theme\"] == \"dark\" and d[\"other\"][\"k\"] == 1" "$2" "$3"
' _ "$rc" "$cx/config.toml" "$codex_spec"

sandbox
mkdir -p "$cx"
cat >"$cx/config.toml" <<'TOML'
[tui]
theme = "dark"

[[profiles]]
name = "fast"
TOML
run; rc=$?
check "Codex [[array-of-tables]] after [tui]: preserves [[profiles]] and patches [tui]" bash -c '
  test "$1" = 0 &&
  python3 -c "import json, sys, tomllib; d = tomllib.load(open(sys.argv[1], \"rb\")); s = json.load(open(sys.argv[2])); assert d[\"tui\"][\"status_line\"] == s[\"status_line\"] and d[\"tui\"][\"theme\"] == \"dark\" and d[\"profiles\"] == [{\"name\": \"fast\"}]" "$2" "$3"
' _ "$rc" "$cx/config.toml" "$codex_spec"

sandbox
mkdir -p "$cx"
printf 'tui.theme = "dark"\n' >"$cx/config.toml"
run; rc=$?
check "Codex dotted tui.* keys without [tui] header: exits 2 cleanly" bash -c '
  test "$1" = 2 && grep -q "without a \[tui\] table header" "$2" && test "$(cat "$3")" = "tui.theme = \"dark\""
' _ "$rc" "$dir/out" "$cx/config.toml"

sandbox
mkdir -p "$cl" "$cx"
printf 'not = [valid\n' >"$cx/config.toml"
run --check; rc=$?
check "Codex invalid TOML --check: exits 1" bash -c 'test "$1" = 1 && grep -q "could not be parsed as TOML" "$2"' _ "$rc" "$dir/out"
run; rc=$?
check "Codex invalid TOML: exits 2 and pre-flight writes nothing to Claude" test "$rc" = 2 -a ! -e "$cl/statusline-command.sh" -a ! -e "$cl/settings.json"

for header in '[tui.model_availability_nux]' '[projects."/a/[slug]"]'; do
  sandbox
  mkdir -p "$cx"
  case $header in
    '[tui.'*) printf '%s\n"gpt-6" = 1\n' "$header" >"$cx/config.toml" ;;
    *)        printf '[tui]\ntheme = "dark"\n\n%s\ntrust_level = "trusted"\n' "$header" >"$cx/config.toml" ;;
  esac
  run; rc=$?
  check "Codex config with $header: patched, header kept" bash -c '
    test "$1" = 0 && grep -qxF "$3" "$2" && python3 -c "import sys, tomllib; assert tomllib.load(open(sys.argv[1], \"rb\"))[\"tui\"][\"status_line_use_colors\"] is True" "$2"
  ' _ "$rc" "$cx/config.toml" "$header"
done

# 6. Symlink at script destination and non-executable script check
sandbox
mkdir -p "$cl"
cp "$claude_src" "$dir/src-copy"
ln -s "$claude_src" "$cl/statusline-command.sh"
run --check; rc=$?
check "script symlink: --check exits 1 and says is a link" bash -c 'test "$1" = 1 && grep -q "is a link" "$2"' _ "$rc" "$dir/out"
run; rc=$?
check "script symlink: apply replaces with regular copy and preserves source" bash -c '
  test "$1" = 0 -a -f "$2" -a ! -L "$2" && cmp -s "$3" "$2" && test ! -L "$3"
' _ "$rc" "$cl/statusline-command.sh" "$claude_src"
printf 'the user original\n' >"$cl/statusline-command.sh.statusline-backup"
# never chmod through a link: it would change the tracked source
[ ! -L "$cl/statusline-command.sh" ] && chmod 644 "$cl/statusline-command.sh"
run --check; rc=$?
check "script non-executable 0644: --check exits 1 and reports not executable" bash -c '
  test "$1" = 1 && grep -q "not executable" "$2"
' _ "$rc" "$dir/out"
run; rc=$?
check "script non-executable 0644: apply restores executable bit" bash -c '
  test "$1" = 0 -a -x "$2" && cmp -s "$3" "$2"
' _ "$rc" "$cl/statusline-command.sh" "$claude_src"
check "script non-executable 0644: apply leaves the backup alone" \
  grep -qx 'the user original' "$cl/statusline-command.sh.statusline-backup"

# 7. Directory and symlink-to-directory at script destination and settings/config paths refused
for kind in directory link; do
  sandbox
  mkdir -p "$cl" "$dir/somedir"
  dst="$cl/statusline-command.sh"
  if [ "$kind" = link ]; then ln -s "$dir/somedir" "$dst"; else mkdir "$dst"; fi
  run; rc=$?
  check "script dest $kind: apply exits 2 and Nothing was written" bash -c '
    test "$1" = 2 && grep -qF "Nothing was written" "$2" && test -z "$(ls -A "$3")" -a ! -e "$4"
  ' _ "$rc" "$dir/out" "$dir/somedir" "$cl/settings.json"
  run --check; rc=$?
  check "script dest $kind: --check exits 1" test "$rc" = 1
done

# one sandbox per CLI, so each directory guard is the only thing that can fail
for cli in claude agy codex; do
  sandbox
  case $cli in
    claude) cfg="$cl/settings.json" ;;
    agy)    cfg="$ag/settings.json" ;;
    codex)  cfg="$cx/config.toml" ;;
  esac
  mkdir -p "$(dirname "$cfg")"
  run; seeded=$?
  rm "$cfg"; mkdir "$cfg"
  run --check; rc=$?
  check "$cli config is a directory: --check exits 1" test "$seeded" = 0 -a "$rc" = 1

  sandbox
  case $cli in
    claude) cfg="$cl/settings.json"; other="$cx/config.toml" ;;
    agy)    cfg="$ag/settings.json"; other="$cl/settings.json" ;;
    codex)  cfg="$cx/config.toml";  other="$cl/settings.json" ;;
  esac
  mkdir -p "$cfg" "$(dirname "$other")"
  run; rc=$?
  check "$cli config is a directory: apply exits 2 and writes nothing" bash -c '
    test "$1" = 2 && grep -q "is a directory" "$2" && test ! -e "$3" -a -z "$(find "$4" -name statusline-command.sh)"
  ' _ "$rc" "$dir/out" "$other" "$dir"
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
check "inside checkout: apply exits 2 and Nothing was written" bash -c '
  test "$1" = 2 && grep -qF "Nothing was written" "$2" && test -z "$(ls -A "$3")"
' _ "$rc" "$dir/out" "$fake_co/inside"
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
check "symlinked configs: real targets updated with preserved keys" bash -c '
  jq -e ".keep == 1 and .statusLine.command == \"bash ~/.claude/statusline-command.sh\"" "$1" >/dev/null &&
  python3 -c "import sys, tomllib; d = tomllib.load(open(sys.argv[1], \"rb\")); assert d[\"model\"] == \"gpt-5\" and d[\"tui\"][\"status_line_use_colors\"] is True" "$2"
' _ "$dir/dotfiles/claude.json" "$dir/dotfiles/codex.toml"

# 10. Invalid JSON settings refused before writing anything
sandbox
mkdir -p "$cl" "$cx"
printf '{bad json\n' >"$cl/settings.json"
run --check; rc=$?
check "invalid JSON --check: exits 1" bash -c 'test "$1" = 1 && grep -q "not a single JSON object" "$2"' _ "$rc" "$dir/out"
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

# 12. Missing tomllib and python3 PATH fallback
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
check "missing tomllib --check: emits WARN and exits 0 when Claude passes" bash -c 'test "$1" = 0 && grep -q "^WARN  codex statusline unchecked" "$2"' _ "$rc" "$dir/out"
echo '{}' >"$cl/settings.json"
PATH="$notoml" HOME="$dir" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "missing tomllib apply: exits 2 and writes nothing" bash -c 'test "$1" = 2 && jq -e ".statusLine == null" "$2" >/dev/null' _ "$rc" "$cl/settings.json"

real_py3=$(command -v python3)
goodpy="$root/goodpy-bin"; mkdir -p "$goodpy"
ln -sf "$real_py3" "$goodpy/python3"
PATH="$notoml:$goodpy" HOME="$dir" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "python3 fallback across PATH: skips broken first python3 and succeeds" bash -c '
  test "$1" = 0 && python3 -c "import sys, tomllib; assert tomllib.load(open(sys.argv[1], \"rb\"))[\"tui\"][\"status_line_use_colors\"] is True" "$2"
' _ "$rc" "$cx/config.toml"

mkdir -p "$root/verpy-bin" "$dir/evil"
ln -sf "$real_py3" "$root/verpy-bin/python3.13"
rm -f "$cx/config.toml"
PATH="$notoml:$root/verpy-bin" HOME="$dir" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "only a versioned python3.13 has tomllib: apply uses it" bash -c 'test "$1" = 0 && grep -q "^status_line_use_colors" "$2"' _ "$rc" "$cx/config.toml"
printf 'raise ImportError("hostile PYTHONPATH")\n' >"$dir/evil/tomllib.py"
rm -f "$cx/config.toml"
PYTHONPATH="$dir/evil" HOME="$dir" bash "$apply" >"$dir/out" 2>&1; rc=$?
check "hostile PYTHONPATH: python runs isolated (-I)" bash -c 'test "$1" = 0 && grep -q "^status_line_use_colors" "$2"' _ "$rc" "$cx/config.toml"

# 13. --help output and usage error exit codes
sandbox
run --help; rc=$?
check "--help: exits 0, prints Usage, and omits internal comments" bash -c '
  test "$1" = 0 && grep -q "^Usage: apply-statusline.sh" "$2" && ! grep -q "follow <path>" "$2"
' _ "$rc" "$dir/out"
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
check "claude statusline writes raw rate limits to CLAUDE_USAGE_CACHE_FILE without stray tmp" bash -c '
  test -f "$1" && jq -e ".five_hour.utilization == 82 and .seven_day.utilization == 64" "$1" >/dev/null && test -z "$(find "$2" -name "*.tmp.*")"
' _ "$claude_cache" "$claude_cache_dir"

# Exact == now boundary for both 5h and 7d rolls over (2023-11-14T22:13:20Z == 1700000000)
claude_eq_now=$(TZ=UTC LC_TIME=C STATUSLINE_NOW=1700000000 CLAUDE_USAGE_CACHE_FILE="$claude_cache" HOME="$root/empty-home" bash "$claude_src" <<'JSON'
{"model":{"display_name":"Sonnet 4.6"},"rate_limits":{"five_hour":{"used_percentage":50,"resets_at":"2023-11-14T22:13:20Z"},"seven_day":{"used_percentage":40,"resets_at":1700000000}}}
JSON
)
claude_eq_plain=$(printf '%s' "$claude_eq_now" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline rolls over both 5h and 7d when resets_at == now" bash -c '
  grep -qF "5h 100% left" <<<"$1" &&
  grep -qF "7d 100% left" <<<"$1" &&
  ! grep -qF "50%" <<<"$1" &&
  ! grep -qF "60%" <<<"$1"
' _ "$claude_eq_plain"

# Non-UTC ISO-8601 offsets under non-UTC TZ:
# 2023-11-15T06:00:00+08:00 == 1700000000 - 800 (expired relative to 1700000000 -> rolls to 100%)
# 2023-11-14T18:00:00-05:00 == 2023-11-14T23:00:00Z == 1700002800 (future -> 18:00 in America/New_York)
claude_tz=$(TZ=America/New_York LC_TIME=C STATUSLINE_NOW=1700000000 CLAUDE_USAGE_CACHE_FILE="$claude_cache" HOME="$root/empty-home" bash "$claude_src" <<'JSON'
{"model":{"display_name":"Sonnet 4.6"},"rate_limits":{"five_hour":{"used_percentage":80,"resets_at":"2023-11-15T06:00:00+08:00"},"seven_day":{"used_percentage":25,"resets_at":"2023-11-14T18:00:00-05:00"}}}
JSON
)
claude_tz_plain=$(printf '%s' "$claude_tz" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline parses non-UTC ISO-8601 offsets accurately under non-UTC TZ" bash -c '
  grep -qF "5h 100% left" <<<"$1" &&
  grep -qF "7d 75% left" <<<"$1" &&
  grep -qF "Nov 14 18:00" <<<"$1"
' _ "$claude_tz_plain"

# resets_at: 0 omits clock; malformed stdin and row-1-only exit 0 cleanly
claude_zero_epoch=$(TZ=UTC LC_TIME=C STATUSLINE_NOW=1700000000 CLAUDE_USAGE_CACHE_FILE="$claude_cache" HOME="$root/empty-home" bash "$claude_src" <<'JSON'
{"model":{"display_name":"Sonnet 4.6"},"rate_limits":{"five_hour":{"used_percentage":30,"resets_at":0}}}
JSON
)
rc_zero=$?
claude_zero_plain=$(printf '%s' "$claude_zero_epoch" | python3 -c 'import re, sys; sys.stdout.write(re.sub(r"\x1b\[[0-9;]*m", "", sys.stdin.read()))')
check "claude statusline resets_at=0 omits clock and row-1-only exits 0" bash -c '
  test "$1" = 0 && grep -qF "5h 70% left" <<<"$2" && ! grep -qF "(" <<<"$2" && ! grep -qF "$3" <<<"$2"
' _ "$rc_zero" "$claude_zero_plain" "$refresh_glyph"

malformed_err=$(printf '{bad json' | HOME="$root/empty-home" bash "$claude_src" 2>&1 >/dev/null); rc_bad=$?
check "claude statusline malformed stdin exits 0 with no stderr" bash -c 'test "$1" = 0 -a -z "$2"' _ "$rc_bad" "$malformed_err"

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
check "agy statusline Python test suite (14 checks)" bash -c 'test "$1" = 0 && grep -qF "ALL TESTS PASSED" "$2"' _ "$rc" "$dir/agy_py.out"

echo
echo "$((total - fails)) of $total passed"
if [ "$fails" = 0 ]; then echo "all $total passed"; exit 0; fi
echo "$fails FAILED"; exit 1
