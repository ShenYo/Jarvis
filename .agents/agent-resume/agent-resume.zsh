# Agent resume for herdr-core terminals: see agent_resume.py beside this file.
# While claude / codex / agy runs in this terminal's root shell, its session is
# remembered; back at the prompt it is forgotten. If the terminal is lost
# (reboot, core restart) and recovered as a fresh shell, that shell resumes it.
[[ -o interactive && -n ${HC_TERMINAL_ID-} ]] || return 0
# The id becomes a file name (as in agent_resume.py): anything else is not ours.
_ar_re='^[A-Za-z0-9_-][A-Za-z0-9._-]*$'
[[ $HC_TERMINAL_ID =~ $_ar_re ]] || { unset _ar_re; return 0 }
unset _ar_re
# Only the terminal's root shell (started by herdr-core). Nested shells, such as
# the one Claude Code starts for its shell snapshot, must not touch the state.
# ps prints the full path on macOS and the bare name on Linux.
_ar_parent=$(ps -o comm= -p $PPID 2>/dev/null)
[[ ${_ar_parent:t} == herdr-core ]] || { unset _ar_parent; return 0 }
unset _ar_parent

typeset -g _ar_py=${${(%):-%x}:A:h}/agent_resume.py
typeset -g _ar_file=${XDG_STATE_HOME:-$HOME/.local/state}/agent-resume/$HC_TERMINAL_ID.json
typeset -g _ar_cmd=""
typeset -gi _ar_ran=0  # a command has run in this shell

if [[ -f $_ar_file ]]; then
  _ar_out=$(/usr/bin/python3 -I $_ar_py pending $$ 2>/dev/null)
  if [[ $_ar_out == *$'\n'* ]]; then
    # pending prints the folder, a newline, the command, and refuses a newline in either; split at
    # the last newline anyway, so nothing after one can ever be run as a command.
    _ar_dir=${_ar_out%$'\n'*}
    _ar_cmd=${_ar_out##*$'\n'}
    if [[ -n $_ar_dir ]] && ! cd -- "$_ar_dir" 2>/dev/null; then
      # The record stays: the folder may be back (an unmounted volume) at the next shell.
      print -r -u2 -- "agent-resume: $_ar_dir is gone; not resuming ${(j: :)${(z)_ar_cmd}[1,3]}"
      _ar_cmd=""
    fi
    unset _ar_dir
  fi
  unset _ar_out
fi
( /usr/bin/python3 -I $_ar_py gc &>/dev/null & )

_ar_preexec() {
  _ar_ran=1
  local w=${${(z)1}[1]}
  case ${w:t} in
    claude|codex|agy) /usr/bin/python3 -I $_ar_py mark $$ "$1" 2>/dev/null ;;
  esac
}

_ar_precmd() {
  [[ -n $_ar_cmd ]] && return  # a resume is about to run
  # Before any command ran, the record is the one this shell was started to
  # resume (pending may have printed nothing while the core was still coming up).
  (( _ar_ran )) || return 0
  _ar_ran=0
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
zle -N _ar_line_init  # add-zle-hook-widget refuses a name that is not a widget
add-zle-hook-widget line-init _ar_line_init
