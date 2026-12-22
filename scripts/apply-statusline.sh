#!/usr/bin/env bash
# Install and check personal statusline scripts and configuration for Claude Code,
# Codex, and agy CLI.
#
# Scripts (statusline/claude-statusline.sh, statusline/agy-statusline.sh) are
# copied as regular executable files, never symlinked, so a session keeps them
# if this repository is absent or broken. Configuration files
# (~/.claude/settings.json, ~/.codex/config.toml, and
# ~/.gemini/antigravity-cli/settings.json) stay owned by the person; only the
# statusline keys are merged or updated, leaving every other setting intact.
#
# Only CLIs whose configuration directory already exists are managed; absent
# CLIs are skipped without creating their directory.
#
# Usage: apply-statusline.sh [--check]
#   (none)   install or update statusline scripts and configuration
#   --check  change nothing; exit 0 when every installed CLI matches the repo,
#            1 when applying would change something, a settings/config file
#            cannot be parsed, or a script destination is a link/directory/
#            inside-checkout, 2 on usage or runtime error.
set -euo pipefail

usage() { sed -n '/^# Usage:/,/2 on usage or runtime error\./s/^# \{0,1\}//p' "$0"; }

check=0
for a in "$@"; do
  case "$a" in
    -h|--help) [ "$#" = 1 ] || { usage >&2; exit 2; }; usage; exit 0 ;;
    --check) [ "$check" = 0 ] || { usage >&2; exit 2; }; check=1 ;;
    *) usage >&2; exit 2 ;;
  esac
done

die() { printf 'apply-statusline: %s\n' "$*" >&2; exit 2; }

command -v jq >/dev/null || die "jq is required"

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
claude_src="$here/statusline/claude-statusline.sh"
agy_src="$here/statusline/agy-statusline.sh"
codex_spec="$here/statusline/codex-tui.json"

for f in "$claude_src" "$agy_src" "$codex_spec"; do
  [ -f "$f" ] || die "$f is missing"
done
jq -e '(.status_line | type == "array") and (.status_line_use_colors | type == "boolean")' "$codex_spec" >/dev/null 2>&1 ||
  die "$codex_spec is invalid"

claude_home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
codex_home="${CODEX_HOME:-$HOME/.codex}"
agy_cli_dir="${AGY_CLI_DIR:-$HOME/.gemini/antigravity-cli}"

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/apply-statusline.XXXXXX")
trap 'rm -rf "$tmpdir"' EXIT

# follow <path>: resolve symlinks at path (not missing parent) up to 40 hops.
follow() {
  local p=$1 hops=0 target
  while [ -L "$p" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 40 ] || die "$1: too many levels of links"
    target=$(readlink "$p")
    case "$target" in /*) p=$target ;; *) p="$(dirname "$p")/$target" ;; esac
  done
  printf '%s\n' "$p"
}

# in_checkout <destination>: print resolved parent directory if it is inside $here.
in_checkout() {
  local d top
  d=$(dirname "$1")
  while [ ! -d "$d" ]; do d=$(dirname "$d"); done
  d=$(cd -P "$d" 2>/dev/null && /bin/pwd -P) || return 1
  top=$(cd -P "$here" && /bin/pwd -P)
  case "$d/" in "$top"/*) printf '%s\n' "$d" ;; *) return 1 ;; esac
}

script_state() { # <src> <dst>: prints ok | dir | checkout | link | mode | drift
  local src=$1 dst=$2
  if [ -d "$dst" ]; then
    echo dir
  elif in_checkout "$dst" >/dev/null; then
    echo checkout
  elif [ -L "$dst" ]; then
    echo link
  elif cmp -s "$src" "$dst" 2>/dev/null; then
    if [ -x "$dst" ]; then echo ok; else echo mode; fi
  else
    echo drift
  fi
}

# Merge .statusLine into JSON settings; sets prep_same, prep_read_sum, prep_invalid in parent shell.
prepare_json_merge() {
  local real_file=$1 key_json=$2 snap=$3 merged_file=$4
  local cur
  prep_same=0
  prep_invalid=0
  if [ -e "$real_file" ]; then
    if [ -d "$real_file" ]; then
      if [ "$check" = 1 ]; then
        prep_invalid=1
        prep_read_sum=invalid
        return 0
      fi
      die "$real_file is a directory; fix it by hand first, nothing was changed"
    fi
    cp "$real_file" "$snap"
    if ! jq -s -e 'length == 1 and (.[0] | type) == "object"' "$snap" >/dev/null 2>&1; then
      if [ "$check" = 1 ]; then
        prep_invalid=1
        prep_read_sum=invalid
        return 0
      fi
      die "$real_file is not a single JSON object; fix it by hand first, nothing was changed"
    fi
    cur=$(cat "$snap")
    prep_read_sum=$(cksum <"$snap")
  else
    cur='{}'
    prep_read_sum=absent
  fi
  jq --argjson sl "$key_json" '.statusLine = $sl' <<<"$cur" >"$merged_file"
  if [ "$(jq -S . <<<"$cur")" = "$(jq -S . "$merged_file")" ]; then
    prep_same=1
  fi
}

codex_toml_tool() { # <mode: check|patch> <spec_json> <toml_path_or_empty> <out_toml_if_patch>
  "$py" -I - "$1" "$2" "$3" "${4:-}" <<'PY'
import json
import re
import sys
import tomllib

mode, spec_path, toml_path, out_path = sys.argv[1:5]
with open(spec_path, "r", encoding="utf-8") as f:
    spec = json.load(f)
want_list = spec["status_line"]
want_colors = spec["status_line_use_colors"]

if toml_path:
    with open(toml_path, "r", encoding="utf-8") as f:
        text = f.read()
else:
    text = ""

try:
    parsed = tomllib.loads(text) if text.strip() else {}
except Exception as exc:
    sys.stderr.write(f"TOML parse error: {exc}\n")
    sys.exit(2)

tui = parsed.get("tui")
ok = (
    isinstance(tui, dict)
    and tui.get("status_line") == want_list
    and tui.get("status_line_use_colors") is want_colors
)

if mode == "check":
    sys.exit(0 if ok else 1)

if ok:
    sys.exit(10)  # already matches

sl_line = f"status_line = {json.dumps(want_list)}\n"
color_line = f"status_line_use_colors = {'true' if want_colors else 'false'}\n"


def array_end_index(lines, start_idx):
    """Find the line index where a single- or multi-line array assignment ends."""
    depth = 0
    in_sq = False
    in_dq = False
    escape = False
    seen_eq = False
    for idx in range(start_idx, len(lines)):
        line = lines[idx]
        i = 0
        while i < len(line):
            ch = line[i]
            if not seen_eq:
                if ch == "=":
                    seen_eq = True
                i += 1
                continue
            if in_dq:
                if escape:
                    escape = False
                elif ch == "\\":
                    escape = True
                elif ch == '"':
                    in_dq = False
            elif in_sq:
                if ch == "'":
                    in_sq = False
            else:
                if ch == "#":
                    break
                if ch == '"':
                    in_dq = True
                elif ch == "'":
                    in_sq = True
                elif ch == "[":
                    depth += 1
                elif ch == "]":
                    depth = max(0, depth - 1)
            i += 1
        if seen_eq and depth == 0 and not in_dq and not in_sq:
            return idx
    return start_idx


lines = text.splitlines(keepends=True)
name_re = r"""((?:"(?:[^"\\]|\\.)*"|'[^']*'|[^\[\]"'])+)"""  # quoted keys may hold brackets
header_re = re.compile(rf"^\s*(?:\[\[{name_re}\]\]|\[{name_re}\])\s*(?:#.*)?$")
key_re = re.compile(r"^\s*([A-Za-z0-9_-]+)\s*=")

tui_start = None
tui_end = len(lines)
for i, line in enumerate(lines):
    m = header_re.match(line)
    if not m:
        continue
    if tui_start is None:
        if m.group(2) is not None and m.group(2).strip() == "tui":
            tui_start = i
    else:
        tui_end = i
        break

if tui_start is None:
    new_lines = list(lines)
    if new_lines:
        if not new_lines[-1].endswith("\n"):
            new_lines[-1] += "\n"
        if new_lines[-1].strip() != "":
            new_lines.append("\n")
    new_lines.extend(["[tui]\n", sl_line, color_line])
else:
    body = []
    found_sl = False
    found_colors = False
    i = tui_start + 1
    while i < tui_end:
        line = lines[i]
        m = key_re.match(line)
        if m and m.group(1) == "status_line":
            end_i = array_end_index(lines, i)
            if not found_sl:
                body.append(sl_line)
                found_sl = True
            i = end_i + 1
            continue
        if m and m.group(1) == "status_line_use_colors":
            if not found_colors:
                body.append(color_line)
                found_colors = True
            i += 1
            continue
        body.append(line)
        i += 1

    # Insert missing keys before trailing blank lines of the [tui] section.
    trailing_blanks = 0
    while trailing_blanks < len(body) and body[-1 - trailing_blanks].strip() == "":
        trailing_blanks += 1
    insert_at = len(body) - trailing_blanks
    missing = []
    if not found_sl:
        missing.append(sl_line)
    if not found_colors:
        missing.append(color_line)
    if missing:
        body[insert_at:insert_at] = missing
    new_lines = lines[: tui_start + 1] + body + lines[tui_end:]

new_text = "".join(new_lines)
try:
    check_parsed = tomllib.loads(new_text)
except Exception as exc:
    if tui_start is None and "tui" in parsed:
        # dotted or inline tui keys: TOML forbids declaring [tui] again
        sys.stderr.write("config.toml defines tui without a [tui] table header; move tui keys under [tui] first\n")
    else:
        sys.stderr.write(f"Patched TOML invalid: {exc}\n")
    sys.exit(2)

check_tui = check_parsed.get("tui")
if not (
    isinstance(check_tui, dict)
    and check_tui.get("status_line") == want_list
    and check_tui.get("status_line_use_colors") is want_colors
):
    sys.stderr.write("Patched TOML did not verify against codex-tui.json\n")
    sys.exit(2)

with open(out_path, "w", encoding="utf-8") as f:
    f.write(new_text)
sys.exit(0)
PY
}

has_claude=0 has_agy=0 has_codex=0
[ -d "$claude_home" ] && has_claude=1
[ -d "$agy_cli_dir" ] && has_agy=1
[ -d "$codex_home" ] && has_codex=1

# ---- pre-flight all installed CLIs before writing anything --------------------
claude_dst="$claude_home/statusline-command.sh"
claude_settings="$claude_home/settings.json"
claude_sl_json='{"type":"command","command":"bash ~/.claude/statusline-command.sh"}'
claude_script_st="" claude_real_settings="" claude_json_same=1 claude_json_invalid=0 claude_read_sum="" claude_snap="" claude_merged=""

if [ "$has_claude" = 1 ]; then
  claude_script_st=$(script_state "$claude_src" "$claude_dst")
  claude_real_settings=$(follow "$claude_settings")
  claude_snap="$tmpdir/claude.snap"
  claude_merged="$tmpdir/claude.merged"
  prepare_json_merge "$claude_real_settings" "$claude_sl_json" "$claude_snap" "$claude_merged"
  claude_json_same=$prep_same
  claude_json_invalid=$prep_invalid
  claude_read_sum=$prep_read_sum
fi

agy_dst="$agy_cli_dir/statusline-command.sh"
agy_settings="$agy_cli_dir/settings.json"
agy_sl_json='{"type":"command","command":"bash ~/.gemini/antigravity-cli/statusline-command.sh","enabled":true}'
agy_script_st="" agy_real_settings="" agy_json_same=1 agy_json_invalid=0 agy_read_sum="" agy_snap="" agy_merged=""

if [ "$has_agy" = 1 ]; then
  agy_script_st=$(script_state "$agy_src" "$agy_dst")
  agy_real_settings=$(follow "$agy_settings")
  agy_snap="$tmpdir/agy.snap"
  agy_merged="$tmpdir/agy.merged"
  prepare_json_merge "$agy_real_settings" "$agy_sl_json" "$agy_snap" "$agy_merged"
  agy_json_same=$prep_same
  agy_json_invalid=$prep_invalid
  agy_read_sum=$prep_read_sum
fi

codex_cfg="$codex_home/config.toml"
codex_real_cfg="" codex_toml_same=1 codex_toml_invalid=0 codex_read_sum="absent" codex_snap="" codex_patched="" codex_unchecked=0
py=""

if [ "$has_codex" = 1 ]; then
  py=""
  while IFS= read -r p; do
    if "$p" -I -c 'import tomllib' 2>/dev/null; then py=$p; break; fi
  done < <(type -ap python3 python3.14 python3.13 python3.12 python3.11 2>/dev/null)
  if [ -z "$py" ]; then
    if [ "$check" = 1 ]; then
      codex_unchecked=1
      echo "WARN  codex statusline unchecked: needs a python3 with tomllib"
    else
      die "python3 with tomllib (3.11+) is required for Codex config.toml; nothing was changed"
    fi
  else
    codex_real_cfg=$(follow "$codex_cfg")
    codex_snap="$tmpdir/codex.snap"
    if [ -d "$codex_real_cfg" ]; then
      if [ "$check" = 1 ]; then
        codex_toml_invalid=1
      else
        die "$codex_real_cfg is a directory; fix it by hand first, nothing was changed"
      fi
    else
      if [ -e "$codex_real_cfg" ]; then
        cp "$codex_real_cfg" "$codex_snap"
        codex_read_sum=$(cksum <"$codex_snap")
        toml_input="$codex_snap"
      else
        codex_read_sum="absent"
        toml_input=""
      fi
      if [ "$check" = 1 ]; then
        if codex_toml_tool check "$codex_spec" "$toml_input" >/dev/null 2>&1; then
          codex_toml_same=1
        else
          rc=$?
          if [ "$rc" = 1 ]; then
            codex_toml_same=0
          else
            codex_toml_invalid=1
          fi
        fi
      else
        codex_patched="$tmpdir/codex.patched"
        set +e
        codex_toml_tool patch "$codex_spec" "$toml_input" "$codex_patched"
        rc=$?
        set -e
        case "$rc" in
          0) codex_toml_same=0 ;;
          10) codex_toml_same=1 ;;
          *) die "failed to patch $codex_real_cfg; nothing was changed" ;;
        esac
      fi
    fi
  fi
fi

# ---- --check mode -------------------------------------------------------------
report_script_check() { # <dst> <src> <state>
  case "$3" in
    dir)      echo "apply-statusline: $1 is a directory, or a link to one, not a copy of $2" ;;
    checkout) echo "apply-statusline: $1 resolves inside this checkout ($(in_checkout "$1"))" ;;
    link)     echo "apply-statusline: $1 is a link, not a copy of $2" ;;
    mode)     echo "apply-statusline: $1 is not executable (expected mode 0755)" ;;
    drift)    echo "apply-statusline: $1 differs from $2" ;;
  esac
}

if [ "$check" = 1 ]; then
  bad=0
  if [ "$has_claude" = 0 ] && [ "$has_agy" = 0 ] && [ "$has_codex" = 0 ]; then
    echo "apply-statusline: no Claude Code, Codex, or agy CLI directory found (nothing to check)"
    exit 0
  fi
  if [ "$has_claude" = 1 ]; then
    if [ "$claude_script_st" != ok ]; then
      bad=1
      report_script_check "$claude_dst" "$claude_src" "$claude_script_st"
    fi
    if [ "$claude_json_invalid" = 1 ]; then
      bad=1
      echo "apply-statusline: $claude_real_settings is not a single JSON object"
    elif [ "$claude_json_same" = 0 ]; then
      bad=1
      echo "apply-statusline: $claude_real_settings statusLine differs from the repository's:"
      diff <(jq -S . "$claude_snap" 2>/dev/null || printf '{}\n') <(jq -S . "$claude_merged") || true
    fi
  fi
  if [ "$has_agy" = 1 ]; then
    if [ "$agy_script_st" != ok ]; then
      bad=1
      report_script_check "$agy_dst" "$agy_src" "$agy_script_st"
    fi
    if [ "$agy_json_invalid" = 1 ]; then
      bad=1
      echo "apply-statusline: $agy_real_settings is not a single JSON object"
    elif [ "$agy_json_same" = 0 ]; then
      bad=1
      echo "apply-statusline: $agy_real_settings statusLine differs from the repository's:"
      diff <(jq -S . "$agy_snap" 2>/dev/null || printf '{}\n') <(jq -S . "$agy_merged") || true
    fi
  fi
  if [ "$has_codex" = 1 ] && [ "$codex_unchecked" = 0 ]; then
    if [ "$codex_toml_invalid" = 1 ]; then
      bad=1
      echo "apply-statusline: $codex_real_cfg could not be parsed as TOML"
    elif [ "$codex_toml_same" = 0 ]; then
      bad=1
      echo "apply-statusline: $codex_real_cfg [tui] status_line settings differ from $codex_spec"
    fi
  fi
  if [ "$bad" = 0 ]; then
    if [ "$codex_unchecked" = 1 ]; then
      echo "apply-statusline: installed statusline checks passed (Codex unchecked)"
    else
      echo "apply-statusline: all installed statusline scripts and settings match the repository"
    fi
  fi
  exit "$bad"
fi

# ---- pre-flight script destination safety before any write --------------------
check_script_writable() { # <dst> <state>
  case "$2" in
    dir)
      die "$1 is a directory, or a link to one; move it away, then run this again. Nothing was written." ;;
    checkout)
      die "$1 resolves inside this checkout ($(in_checkout "$1")); make its directory a real one outside the checkout, then run this again. Nothing was written." ;;
  esac
}
[ "$has_claude" = 1 ] && check_script_writable "$claude_dst" "$claude_script_st"
[ "$has_agy" = 1 ] && check_script_writable "$agy_dst" "$agy_script_st"

if [ "$has_claude" = 0 ] && [ "$has_agy" = 0 ] && [ "$has_codex" = 0 ]; then
  echo "apply-statusline: no Claude Code, Codex, or agy CLI directory found (nothing to install)"
  exit 0
fi

# ---- apply changes atomically -------------------------------------------------
install_script() { # <src> <dst> <state>
  local src=$1 dst=$2 st=$3 tmp
  if [ "$st" = ok ]; then
    echo "apply-statusline: $dst already matches $src"
    return 0
  fi
  if [ "$st" = mode ]; then
    chmod 755 "$dst"  # content already matches: leave the backup alone
    echo "apply-statusline: restored mode 0755 on $dst"
    return 0
  fi
  mkdir -p "$(dirname "$dst")"
  tmp=$(mktemp "$dst.XXXXXX")
  cp "$src" "$tmp"
  chmod 755 "$tmp"
  if [ -f "$dst" ] && [ ! -L "$dst" ]; then
    cp -p "$dst" "$dst.statusline-backup"
    mv "$tmp" "$dst"
    echo "apply-statusline: wrote $dst (previous copy: $dst.statusline-backup)"
  else
    mv "$tmp" "$dst"
    echo "apply-statusline: wrote $dst"
  fi
}

install_merged_file() { # <real_file> <same> <read_sum> <new_content_file> <fmt_cmd:json|toml>
  local real_file=$1 same=$2 read_sum=$3 src_file=$4 fmt=$5 tmp now
  if [ "$same" = 1 ]; then
    echo "apply-statusline: $real_file already has the repository's statusline settings"
    return 0
  fi
  mkdir -p "$(dirname "$real_file")"
  tmp=$(mktemp "$real_file.XXXXXX")
  if [ -e "$real_file" ]; then
    cp -p "$real_file" "$tmp"
  else
    chmod 600 "$tmp"
  fi
  if [ "$fmt" = json ]; then
    jq . "$src_file" >"$tmp"
  else
    cat "$src_file" >"$tmp"
  fi
  if [ -e "$real_file" ]; then now=$(cksum <"$real_file"); else now=absent; fi
  if [ "$now" != "$read_sum" ]; then
    rm -f "$tmp"
    die "$real_file changed while this ran, so it was not written; run this again"
  fi
  if [ -e "$real_file" ]; then
    cp -p "$real_file" "$real_file.statusline-backup"
    mv "$tmp" "$real_file"
    echo "apply-statusline: wrote $real_file (previous copy: $real_file.statusline-backup)"
  else
    mv "$tmp" "$real_file"
    echo "apply-statusline: wrote $real_file"
  fi
}

if [ "$has_claude" = 1 ]; then
  install_script "$claude_src" "$claude_dst" "$claude_script_st"
  install_merged_file "$claude_real_settings" "$claude_json_same" "$claude_read_sum" "$claude_merged" json
fi

if [ "$has_agy" = 1 ]; then
  install_script "$agy_src" "$agy_dst" "$agy_script_st"
  install_merged_file "$agy_real_settings" "$agy_json_same" "$agy_read_sum" "$agy_merged" json
fi

if [ "$has_codex" = 1 ]; then
  install_merged_file "$codex_real_cfg" "$codex_toml_same" "$codex_read_sum" "$codex_patched" toml
fi
