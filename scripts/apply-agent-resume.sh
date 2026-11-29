#!/usr/bin/env bash
# Install agent resume: after a reboot or a herdr-core restart, a terminal whose
# agent (Claude Code, Codex, agy) was lost resumes that agent's session by
# itself. See docs/agent-resume.md.
#
# Three pieces, each left alone when it is already right:
#   1  .agents/agent-resume/{agent_resume.py,agent-resume.zsh} are copied, never
#      linked, to $AGENT_RESUME_HOME (default ~/.config/agent-resume), so the
#      feature keeps working on a machine where this repository is absent.
#   2  ~/.zshrc (or $ZDOTDIR/.zshrc) sources agent-resume.zsh. A line that
#      already names agent-resume.zsh counts, whatever its form.
#   3  Hook entries that run agent_resume.py: in $CLAUDE_CONFIG_DIR (default
#      ~/.claude)/settings.json for SessionStart, UserPromptSubmit, Stop,
#      StopFailure and Notification (matcher idle_prompt); in $CODEX_HOME
#      (default ~/.codex)/hooks.json for SessionStart, UserPromptSubmit, Stop
#      and Interrupt, when that directory exists.
#
# The settings files belong to the person and to other tools. A handler is this
# script's when its command contains `agent_resume.py" hook ` (the file's name,
# the closing quote of its path, the word hook), wherever AGENT_RESUME_HOME is; only those are
# replaced, by one group first in each event's list (the Claude Code guard keeps
# its own entries last), and a group left empty by removing one goes. Every
# other entry stays as it is, in its order. Codex runs a new or changed hook only after the person
# trusts it in /hooks; this script never writes that trust.
#
# Usage: apply-agent-resume.sh [--check]
#   --check  change nothing; exit 0 when everything is installed, 1 when
#            applying would change something, 2 on error.
set -euo pipefail

usage() { sed -n '/^# Usage:/,/2 on error/s/^# \{0,1\}//p' "$0"; }

check=0
case "${1-}" in
  "") ;;
  --check) check=1 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac

die() { printf 'apply-agent-resume: %s\n' "$*" >&2; exit 2; }
say() { printf 'apply-agent-resume: %s\n' "$*"; }

command -v jq >/dev/null || die "jq is required"

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
src="$here/.agents/agent-resume"
dest="${AGENT_RESUME_HOME:-$HOME/.config/agent-resume}"
# The path is written inside double quotes into the zshrc and into hook commands: a character that
# is special there would run something else.
case "$dest" in
  *[\"\$\`\\]*|*$'\n'*) die "AGENT_RESUME_HOME must not contain a double quote, \$, a backtick, a backslash or a newline; nothing was changed" ;;
esac
zshrc="${ZDOTDIR:-$HOME}/.zshrc"
claude_settings="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
codex_home="${CODEX_HOME:-$HOME/.codex}"
codex_hooks="$codex_home/hooks.json"
# What every handler of ours contains, wherever AGENT_RESUME_HOME is:
# `... "<dir>/agent_resume.py" hook <app>...`; earlier versions wrote the same shape without the guard.
marker='agent_resume.py" hook '
files=(agent_resume.py agent-resume.zsh)

for f in "${files[@]}"; do
  [ -f "$src/$f" ] || die "$src/$f is missing"
done

pending=()   # what applying changes (or, with --check, would change)

# resolve <path>: follow links to the end of the chain, so a file kept by a
# dotfiles manager is written where that manager put it.
resolve() {
  local p=$1 hops=0 t
  while [ -L "$p" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 40 ] || die "$1: too many levels of links"
    t=$(readlink "$p")
    case "$t" in /*) p=$t ;; *) p="$(dirname "$p")/$t" ;; esac
  done
  printf '%s\n' "$p"
}

# mode_of <path>: the file's permission bits, from GNU stat (-c) or else BSD/macOS stat (-f); each in
# its own command, because GNU `stat -f` means --file-system and must never run here.
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }

# write_file <path> <content>: replace atomically, keeping the old file's mode.
write_file() {
  local path=$1 tmp
  tmp=$(mktemp "$path.XXXXXX")
  printf '%s\n' "$2" >"$tmp"
  if [ -e "$path" ]; then chmod "$(mode_of "$path")" "$tmp"; fi
  mv "$tmp" "$path"
}

# ---- 0  validate everything before anything is written ---------------------------------------
# A hooks file the merge cannot handle must stop the run before the copied files,
# the zshrc line or the other hooks file change.
check_hooks_file() { # check_hooks_file <file>
  local real
  real=$(resolve "$1")
  [ -e "$real" ] || return 0
  jq -e 'type == "object"' "$real" >/dev/null 2>&1 ||
    die "$real is not a JSON object; fix it by hand first, nothing was changed"
  jq -e '(.hooks == null) or ((.hooks | type) == "object" and (.hooks | to_entries | all(.value | type == "array")))' "$real" >/dev/null 2>&1 ||
    die "$real: \"hooks\" must be an object whose every value is an array; fix it by hand first, nothing was changed"
}
check_hooks_file "$claude_settings"
check_hooks_file "$codex_hooks"
zshrc_real=$(resolve "$zshrc")
[ -d "$(dirname "$zshrc_real")" ] || die "$(dirname "$zshrc_real") does not exist, so $zshrc cannot be written; nothing was changed"

# ---- 1  the files ----------------------------------------------------------------------------
for f in "${files[@]}"; do
  if ! cmp -s "$src/$f" "$dest/$f"; then
    pending+=("copy $f to $dest")
    if [ "$check" -eq 0 ]; then
      mkdir -p "$dest"
      cp "$src/$f" "$dest/$f.tmp.$$" && chmod 0644 "$dest/$f.tmp.$$" && mv "$dest/$f.tmp.$$" "$dest/$f"
    fi
  fi
done

# ---- 2  the shell ----------------------------------------------------------------------------
source_line="[[ -f \"$dest/agent-resume.zsh\" ]] && source \"$dest/agent-resume.zsh\""
# A line that only mentions the file in a comment does not source it.
if ! grep -qE '^[[:space:]]*[^#[:space:]].*agent-resume\.zsh' "$zshrc_real" 2>/dev/null; then
  pending+=("source agent-resume.zsh from $zshrc")
  if [ "$check" -eq 0 ]; then
    printf '\n# Resume agents in herdr-core terminals after a reboot (Jarvis: docs/agent-resume.md)\n%s\n' \
      "$source_line" >>"$zshrc_real"
  fi
fi

# ---- 3  the hooks ----------------------------------------------------------------------------
handler() { # handler <app>
  # Fails open: with the runtime gone, python would exit 2, which blocks a prompt and keeps a turn going.
  jq -cn --arg c "[ -f \"$dest/agent_resume.py\" ] && /usr/bin/python3 -I \"$dest/agent_resume.py\" hook $1; exit 0" \
    '{type: "command", command: $c, timeout: 10}'
}

# merged <current json> <wanted json>: the current settings with this script's
# handlers removed everywhere and one group per wanted event, always first in
# that event's list. First, because apply-claude-guard.sh keeps the guard's own
# entries last and its --check compares order: a group after them would make
# the guard report drift.
merged() {
  jq --arg m "$marker" --argjson want "$2" '
    def own: ((.command // "") | contains($m));
    def has_own: ((.hooks // []) | any(own));
    (.hooks // {}) as $h |
    (reduce ($h | keys[]) as $ev ({hooks: $h, pos: {}};
      ([$h[$ev] | to_entries[] | select(.value | has_own) | .key] | first) as $p |
      if $p == null then . else
        .pos[$ev] = $p |
        .hooks[$ev] = [$h[$ev][] | if has_own then (.hooks |= map(select(own | not)))
                                   | select((.hooks | length) > 0) else . end]
      end)) as $s |
    reduce ($want | to_entries[]) as $w ($s;
      .hooks[$w.key] = [$w.value] + (.hooks[$w.key] // [])) |
    .hooks |= with_entries(select((.value | length) > 0 or ($s.pos[.key] == null))) |
    .hooks as $final | ($ARGS.named.cur // {}) | .hooks = $final
  ' --argjson cur "$1" <<<"$1"
}

apply_hooks() { # apply_hooks <file> <label> <wanted json>
  local file real current new
  file=$1
  real=$(resolve "$file")
  if [ -e "$real" ]; then
    jq -e 'type == "object"' "$real" >/dev/null 2>&1 ||
      die "$real is not a JSON object; fix it by hand first, nothing was changed there"
    current=$(cat "$real")
  else
    current='{}'
  fi
  new=$(merged "$current" "$3")
  if [ "$(jq -S . <<<"$current")" != "$(jq -S . <<<"$new")" ]; then
    pending+=("$2 hooks in $file")
    if [ "$check" -eq 0 ]; then
      mkdir -p "$(dirname "$real")"
      write_file "$real" "$(jq . <<<"$new")"
    fi
  fi
}

c=$(handler claude)
claude_want=$(jq -cn --argjson h "$c" '{
  SessionStart: {hooks: [$h]}, UserPromptSubmit: {hooks: [$h]}, Stop: {hooks: [$h]},
  StopFailure: {hooks: [$h]}, Notification: {matcher: "idle_prompt", hooks: [$h]}}')
apply_hooks "$claude_settings" "Claude Code" "$claude_want"

if [ -d "$codex_home" ]; then
  x=$(handler codex)
  codex_want=$(jq -cn --argjson h "$x" '{
    SessionStart: {hooks: [$h]}, UserPromptSubmit: {hooks: [$h]}, Stop: {hooks: [$h]},
    Interrupt: {hooks: [$h]}}')
  apply_hooks "$codex_hooks" "Codex" "$codex_want"
fi

# ---- report ----------------------------------------------------------------------------------
if [ "${#pending[@]}" -eq 0 ]; then
  say "already installed"
  exit 0
fi
for p in "${pending[@]}"; do
  if [ "$check" -eq 1 ]; then say "would $p"; else say "did $p"; fi
done
if [ "$check" -eq 0 ] && printf '%s\n' "${pending[@]}" | grep -q '^Codex'; then
  say "Codex runs a new or changed hook only after you trust it: open Codex and run /hooks"
fi
[ "$check" -eq 1 ] && exit 1
exit 0
