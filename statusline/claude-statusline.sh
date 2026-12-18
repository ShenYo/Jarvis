#!/bin/bash
# Claude Code status line — two rows (Claude Code's statusLine supports
# multiple lines: each line this script prints becomes its own row):
#   Row 1: model-with-reasoning, five-hour-limit (% left + resets HH:MM),
#          weekly-limit (% left + resets Mon D HH:MM), context-used,
#          used-tokens (compact "k" form).
#   Row 2: current-folder, git-branch.
# Uses standard (non-truecolor) ANSI codes so segments pick up the
# active terminal/theme instead of a fixed palette. The folder/git-branch
# segments loosely echo the Starship prompt (~/.config/starship.toml):
# directory in yellow, git branch in aqua/cyan, with the same symbol family.
#
# Resilience: every segment is wrapped so a missing field, a non-git
# directory, a detached HEAD, or a slow/failing `git` call simply drops
# that segment (and its separator) instead of printing an error or a
# dangling "·". Row 2 is only printed at all if at least one of its two
# segments (folder, branch) has data; row 1 renders fine on its own if
# rate-limit/context data is unavailable.

input=$(cat)

# Persist the rate limits for the Herdr usage bar (mods/usage-bar/usage.py reads
# this file). Written only when Claude Code reports them; atomic via mv.
usage_cache_file="${CLAUDE_USAGE_CACHE_FILE:-/tmp/claude/statusline-usage-cache.json}"
if printf '%s' "$input" | jq -e '.rate_limits.five_hour or .rate_limits.seven_day' >/dev/null 2>&1; then
  mkdir -p "$(dirname "$usage_cache_file")" 2>/dev/null
  usage_cache_tmp="${usage_cache_file}.tmp.$$"
  printf '%s' "$input" | jq -c '{five_hour: {utilization: .rate_limits.five_hour.used_percentage, resets_at: .rate_limits.five_hour.resets_at}, seven_day: {utilization: .rate_limits.seven_day.used_percentage, resets_at: .rate_limits.seven_day.resets_at}}' \
    > "$usage_cache_tmp" 2>/dev/null \
    && mv "$usage_cache_tmp" "$usage_cache_file" 2>/dev/null \
    || rm -f "$usage_cache_tmp" 2>/dev/null
fi

RESET="\033[0m"
CYAN="\033[36m"
YELLOW="\033[33m"
MAGENTA="\033[35m"
BR_MAGENTA="\033[95m"
GREEN="\033[32m"
GRAY="\033[90m"
BR_YELLOW="\033[93m"
BR_CYAN="\033[96m"

# Refresh/reset icon (nf-fa-refresh, U+F021) used by the rate-limit segments.
# Folder (nf-fa-folder, U+F07B) and git-branch (nf-dev-git_branch, U+F418 —
# the exact symbol this user's own starship.toml uses for git_branch) icons.
# All three are kept in the BMP Private Use Area (U+E000-U+F8FF), not the
# Supplementary PUA-A (U+F0000+) some Nerd Font "Material Design Icons"
# glyphs live in: this user's terminal/font renders the BMP range (proven by
# starship using it on every prompt) but not the Supplementary range, where
# the previous icons lived and failed to render. Each is built at runtime
# from its raw UTF-8 bytes via `printf "\xHH\xHH\xHH"` (plain ASCII escapes,
# not a literal pasted glyph) so the exact codepoint is unambiguous and
# verifiable: U+F021=EF 80 A1, U+F07B=EF 81 BB, U+F418=EF 90 98, all <= U+FFFF.
# Requires a Nerd Font in the terminal; swap these constants to change them.
REFRESH_ICON=$(printf "\xef\x80\xa1")
FOLDER_ICON=$(printf "\xef\x81\xbb")
BRANCH_ICON=$(printf "\xef\x90\x98")

# format a token count in compact "k" form, e.g. 68345 -> 68k, 850 -> 850
format_tokens_k() {
  awk -v n="$1" 'BEGIN{
    if (n >= 1000) {
      printf "%dk", int((n / 1000) + 0.5)
    } else {
      printf "%d", n
    }
  }'
}

# resets_at arrives as an ISO-8601 string, not epoch seconds, so `date -r`
# cannot read it directly. Normalise first: pass epoch through, otherwise parse
# ISO-8601 with BSD date (macOS) and fall back to GNU date. Everything is
# silenced, because a usage error from date would otherwise be printed into the
# status line itself.
to_epoch() {
  local v=$1
  [ -n "$v" ] || return 1
  case "$v" in
    *[!0-9]*) ;;
    *) printf '%s' "$v"; return 0 ;;
  esac
  local re='^([0-9]{4}-[0-9]{2}-[0-9]{2})[Tt]([0-9]{2}:[0-9]{2}:[0-9]{2})(\.[0-9]+)?([Zz]|([+-])([0-9]{2}):?([0-9]{2}))?$'
  if [[ "$v" =~ $re ]]; then
    local base="${BASH_REMATCH[1]}T${BASH_REMATCH[2]}"
    local tz="${BASH_REMATCH[4]}"
    if [ -z "$tz" ] || [ "$tz" = "Z" ] || [ "$tz" = "z" ]; then
      date -j -u -f "%Y-%m-%dT%H:%M:%S" "$base" "+%s" 2>/dev/null && return 0
    else
      local tz_compact="${BASH_REMATCH[5]}${BASH_REMATCH[6]}${BASH_REMATCH[7]}"
      date -j -f "%Y-%m-%dT%H:%M:%S%z" "${base}${tz_compact}" "+%s" 2>/dev/null && return 0
    fi
  fi
  date -d "$v" "+%s" 2>/dev/null && return 0
  return 1
}

# format a reset timestamp as a local clock time, e.g. "17:19"
format_clock() {
  local e
  e=$(to_epoch "$1") || return 1
  [ "$e" -gt 0 ] 2>/dev/null || return 1
  date -d "@$e" "+%H:%M" 2>/dev/null || date -r "$e" "+%H:%M" 2>/dev/null
}

# format a reset timestamp as local "Mon D HH:MM", e.g. "Sep 7 11:25"
format_date_clock() {
  local e out
  e=$(to_epoch "$1") || return 1
  [ "$e" -gt 0 ] 2>/dev/null || return 1
  out=$(date -d "@$e" "+%b %e %H:%M" 2>/dev/null || date -r "$e" "+%b %e %H:%M" 2>/dev/null) || return 1
  printf '%s' "$out" | tr -s ' '
}

# join an array of segments with " · " (gray), skipping the leading/trailing
# separator so there's never a dangling "·" at either end of a row.
join_segments() {
  local out="" first=true seg
  for seg in "$@"; do
    if [ "$first" = true ]; then
      out="$seg"
      first=false
    else
      out="${out} ${GRAY}·${RESET} ${seg}"
    fi
  done
  printf '%s' "$out"
}

row1=()
row2=()

# --- 1. model with reasoning ---
model=$(printf '%s' "$input" | jq -r '.model.display_name // .model.id // empty' 2>/dev/null)
if [ -n "$model" ]; then
  effort=$(printf '%s' "$input" | jq -r '.effort.level // empty' 2>/dev/null)
  thinking=$(printf '%s' "$input" | jq -r '.thinking.enabled // false' 2>/dev/null)
  if [ -n "$effort" ]; then
    row1+=("${CYAN}${model} (${effort})${RESET}")
  elif [ "$thinking" = "true" ]; then
    row1+=("${CYAN}${model} (thinking)${RESET}")
  else
    row1+=("${CYAN}${model}${RESET}")
  fi
fi

now="${STATUSLINE_NOW:-$(date +%s)}"

# --- 2. five-hour limit — remaining % (resets HH:MM) ---
five_used=$(printf '%s' "$input" | jq -r '.rate_limits.five_hour.used_percentage // empty' 2>/dev/null)
if [ -n "$five_used" ]; then
  five_resets=$(printf '%s' "$input" | jq -r '.rate_limits.five_hour.resets_at // empty' 2>/dev/null)
  five_resets_epoch=""
  [ -n "$five_resets" ] && five_resets_epoch=$(to_epoch "$five_resets" || true)
  if [ -n "$five_resets_epoch" ] && [ "$five_resets_epoch" -gt 0 ] && [ "$five_resets_epoch" -le "$now" ]; then
    row1+=("${MAGENTA}5h 100% left${RESET}")
  else
    five_remaining=$(awk -v u="$five_used" 'BEGIN{printf "%.0f", 100 - u}')
    five_clock=""
    [ -n "$five_resets" ] && five_clock=$(format_clock "$five_resets" || true)
    if [ -n "$five_clock" ]; then
      row1+=("${MAGENTA}5h ${five_remaining}% left (${REFRESH_ICON} ${five_clock})${RESET}")
    else
      row1+=("${MAGENTA}5h ${five_remaining}% left${RESET}")
    fi
  fi
fi

# --- 3. weekly limit — remaining % (resets Mon D HH:MM) ---
week_used=$(printf '%s' "$input" | jq -r '.rate_limits.seven_day.used_percentage // empty' 2>/dev/null)
if [ -n "$week_used" ]; then
  week_resets=$(printf '%s' "$input" | jq -r '.rate_limits.seven_day.resets_at // empty' 2>/dev/null)
  week_resets_epoch=""
  [ -n "$week_resets" ] && week_resets_epoch=$(to_epoch "$week_resets" || true)
  if [ -n "$week_resets_epoch" ] && [ "$week_resets_epoch" -gt 0 ] && [ "$week_resets_epoch" -le "$now" ]; then
    row1+=("${BR_MAGENTA}7d 100% left${RESET}")
  else
    week_remaining=$(awk -v u="$week_used" 'BEGIN{printf "%.0f", 100 - u}')
    week_clock=""
    [ -n "$week_resets" ] && week_clock=$(format_date_clock "$week_resets" || true)
    if [ -n "$week_clock" ]; then
      row1+=("${BR_MAGENTA}7d ${week_remaining}% left (${REFRESH_ICON} ${week_clock})${RESET}")
    else
      row1+=("${BR_MAGENTA}7d ${week_remaining}% left${RESET}")
    fi
  fi
fi

# --- 4. context used ---
ctx_used=$(printf '%s' "$input" | jq -r '.context_window.used_percentage // empty' 2>/dev/null)
[ -n "$ctx_used" ] && row1+=("${YELLOW}$(printf 'Context %.0f%%' "$ctx_used")${RESET}")

# --- 5. used tokens (input + output tokens currently accounted for this session) ---
input_tok=$(printf '%s' "$input" | jq -r '.context_window.total_input_tokens // 0' 2>/dev/null)
output_tok=$(printf '%s' "$input" | jq -r '.context_window.total_output_tokens // 0' 2>/dev/null)
case "$input_tok" in ''|*[!0-9]*) input_tok=0 ;; esac
case "$output_tok" in ''|*[!0-9]*) output_tok=0 ;; esac
total_tok=$((input_tok + output_tok))
if [ "$total_tok" -gt 0 ]; then
  row1+=("${GREEN}$(format_tokens_k "$total_tok") tokens used${RESET}")
fi

# --- 6. current folder (mirrors starship's directory segment) ---
dir=$(printf '%s' "$input" | jq -r '.workspace.current_dir // .cwd // empty' 2>/dev/null)
if [ -n "$dir" ]; then
  if [ "$dir" = "$HOME" ]; then
    dir_display="~"
  elif [ "$dir" = "/" ]; then
    dir_display="/"
  else
    dir_display=$(basename "$dir" 2>/dev/null)
  fi
  [ -n "$dir_display" ] && row2+=("${BR_YELLOW}${FOLDER_ICON} ${dir_display}${RESET}")
fi

# --- 7. git branch (mirrors starship's git_branch segment) ---
if [ -n "$dir" ] && [ -d "$dir" ]; then
  branch=$(GIT_OPTIONAL_LOCKS=0 git -C "$dir" branch --show-current 2>/dev/null)
  if [ -z "$branch" ]; then
    # Detached HEAD (or no commits yet): fall back to a short commit hash,
    # but only if this is actually a git repo.
    if GIT_OPTIONAL_LOCKS=0 git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
      branch=$(GIT_OPTIONAL_LOCKS=0 git -C "$dir" rev-parse --short HEAD 2>/dev/null)
    fi
  fi
  [ -n "$branch" ] && row2+=("${BR_CYAN}${BRANCH_ICON} ${branch}${RESET}")
fi

if [ "${#row1[@]}" -gt 0 ]; then
  printf "%b\n" "$(join_segments "${row1[@]}")"
fi
if [ "${#row2[@]}" -gt 0 ]; then
  printf "%b\n" "$(join_segments "${row2[@]}")"
fi
exit 0
