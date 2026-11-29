# Agent resume for herdr-core terminals: see agent_resume.py beside this file.
# While claude / codex / agy runs in this terminal's root shell, its session is
# remembered; back at the prompt it is forgotten. If the terminal is lost
# (reboot, core restart) and recovered as a fresh shell, that shell resumes it.
[[ -o interactive && -n ${HC_TERMINAL_ID-} ]] || return 0
# Only the terminal's root shell (started by herdr-core). Nested shells, such as
# the one Claude Code starts for its shell snapshot, must not touch the state.
[[ $(ps -o comm= -p $PPID 2>/dev/null) == */herdr-core ]] || return 0

typeset -g _ar_py=${${(%):-%x}:A:h}/agent_resume.py
typeset -g _ar_file=${XDG_STATE_HOME:-$HOME/.local/state}/agent-resume/$HC_TERMINAL_ID.json
typeset -g _ar_cmd=""

if [[ -f $_ar_file ]]; then
  _ar_out=$(/usr/bin/python3 -I $_ar_py pending $$ 2>/dev/null)
  if [[ $_ar_out == *$'\n'* ]]; then
    cd -- ${_ar_out%%$'\n'*} 2>/dev/null
    _ar_cmd=${_ar_out#*$'\n'}
  fi
  unset _ar_out
fi
( /usr/bin/python3 -I $_ar_py gc &>/dev/null & )

_ar_preexec() {
  local w=${${(z)1}[1]}
  case ${w:t} in
    claude|codex|agy) /usr/bin/python3 -I $_ar_py mark $$ "$1" 2>/dev/null ;;
  esac
}

_ar_precmd() {
  [[ -n $_ar_cmd ]] && return  # a resume is about to run
  [[ -f $_ar_file ]] && rm -f -- $_ar_file
}

_ar_line_init() {
  [[ -n $_ar_cmd ]] || return
  BUFFER=$_ar_cmd
  _ar_cmd=""
  zle .accept-line
}

autoload -Uz add-zsh-hook add-zle-hook-widget
add-zsh-hook preexec _ar_preexec
add-zsh-hook precmd _ar_precmd
add-zle-hook-widget line-init _ar_line_init
