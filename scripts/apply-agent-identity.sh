#!/usr/bin/env bash
# Give agents their own GitHub account on this machine: check it, then write it
# into the Claude Code environment.
#
# On this machine agents act on GitHub as the owner, so the owner cannot approve
# the pull requests an agent opens. A machine account fixes that, but only if
# every piece is right: the account, its SSH key, its gh login, its access to the
# repositories, and an environment that does not quietly fall back to someone
# else's login. This script checks each piece, says exactly what is missing, and
# writes ~/.claude/settings.json only when every check passes.
#
# The identity lives in a local file, never in this repository (Jarvis is
# public, and the file holds an email address and key paths):
#
#   ~/.Jarvis/config-local/agent-identity
#
# The path is fixed and absolute, so any worktree reads the same file.
# JARVIS_AGENT_IDENTITY_FILE overrides it for the tests only; nothing else sets
# it. The format is key=value lines, # comments and blank lines; it is parsed,
# never sourced. Unknown keys, duplicates, empty values, quotes, stray
# whitespace and CRLF are each reported with their line number.
#
#   login          required  the machine account's GitHub login
#   email          required  its verified email (commits are attributed by it)
#   ssh_key        required  this machine's private key for that account (~ ok)
#   gh_config_dir  required  the GH_CONFIG_DIR the agent's gh uses (~ ok)
#   repos          required  comma-separated owner/repo list the agent works in
#   author_name    optional  commit author name, default "Claude Code"
#   codex_ssh_key  --codex   Codex's own private key for the same account (~ ok);
#                            a second key, so it can be revoked alone
#   codex_author_name optional  commit author name under Codex, default "Codex"
#   codex_login, codex_email, codex_gh_config_dir
#                  optional  a separate GitHub account for Codex (--codex only). None
#                            set: Codex uses login, email and gh_config_dir. codex_login
#                            different from login: then codex_email and
#                            codex_gh_config_dir are required, and the gh dir must be
#                            another one than gh_config_dir. codex_login equal to login
#                            is the same as not set. --setup never adds these keys.
#   agy_ssh_key    --agy     agy's own private key for the same account (~ ok); must
#                            differ from ssh_key and codex_ssh_key, so it can be revoked alone
#   agy_author_name optional  commit author name under agy, default "agy"
#
# The checks follow the order a new machine is set up in, and the last line
# names the earliest step still failing:
#   1 create the config file   2 generate this machine's key
#   3 add the key's .pub to the machine account on GitHub
#   4 log gh in as the machine account (GH_CONFIG_DIR=<dir> gh auth login)
#   5 make the account a Write collaborator on each repository   6 apply
#
# A real run merges these keys into the env of ~/.claude/settings.json:
# GIT_AUTHOR_NAME, GIT_COMMITTER_NAME, GIT_AUTHOR_EMAIL, GIT_COMMITTER_EMAIL,
# GIT_SSH_COMMAND, GH_CONFIG_DIR and JARVIS_AGENT_IDENTITY (the marker the
# Claude guard reads). The keys it wrote are recorded, with their values, in
# ~/.claude/agent-identity.applied.json. A key someone else set to a different
# value is a CONFLICT: reported, never overwritten. Settings are written through
# links, after a backup (settings.json.agent-identity-backup), and not at all if
# the file changed while the script ran. A new Claude Code session picks the
# environment up, and a running one may do so at once.
#
# The guard's switch JARVIS_REQUIRE_AGENT_IDENTITY, which refuses every GitHub write from a
# runtime whose identity is not applied, is off by default and is not touched by a plain run,
# --unapply or --setup. --require turns it on for Claude Code and Codex together, after every
# check for both has passed and the installed Codex hook is trusted: it writes
# env.JARVIS_REQUIRE_AGENT_IDENTITY="1" to settings.json (record: agent-identity.require.json
# beside the identity record, backup: settings.json.agent-identity-backup, same conflict and
# concurrent-change rules) and runs apply-codex-guard.sh --require-identity, and it rolls the
# first back when the second fails. Codex then skips the hook until the person trusts its new
# hash in /hooks. --unrequire is the reverse, and needs no checks. --unapply leaves the switch
# on and says so, so the machine fails closed. --check also says the switch's state on each
# side, warns when they differ, and under --codex checks that Codex trusts the installed hook.
#
# --setup walks a new machine through steps 1 to 4. It is interactive, does
# only safe local things after asking, and never writes settings.json.
#
# --codex does the same for Codex, with the same account and its own key. Codex
# strips GIT_CONFIG_COUNT/KEY_n/VALUE_n and GIT_CONFIG_PARAMETERS from the
# commands it runs, so the forced-SSH git config cannot travel that way. What
# does reach every command is [shell_environment_policy] set in
# $CODEX_HOME/config.toml (default ~/.codex), and that carries GIT_CONFIG_GLOBAL:
# a gitconfig of ours that includes the operator's, resets credential.helper and
# rewrites https://github.com/ to SSH. A real --codex run writes, only when every
# check passes: $CODEX_HOME/agent-identity.gitconfig (mode 600), a delimited block
# appended to config.toml (the rest of the file stays byte-identical, a backup is
# config.toml.agent-identity-backup), and $CODEX_HOME/agent-identity.applied.json
# (the set map, the gitconfig and its sha256, the exact block). That record is also
# how the Codex guard knows the identity is applied: a Codex hook does not see
# `set`. A shell_environment_policy this script did not write is a CONFLICT,
# reported and never overwritten. Reading config.toml needs a python3 with tomllib
# (Python 3.11+) on PATH. A new Codex session picks the policy up; a running one
# keeps the old.
#
# --agy does the same for agy CLI, with the same account and its own key. agy
# has no settings env, but inherits its launch environment into both run_command
# and PreToolUse hooks (GIT_CONFIG_COUNT/KEY_n/VALUE_n included). A real --agy
# run writes, only when every check passes: $AGY_CONFIG_DIR/bin/agy (default
# ~/.gemini/config/bin/agy, mode 700), a wrapper that unsets hijacking variables,
# exports the identity env and execs the real agy binary, and
# $AGY_CONFIG_DIR/agent-identity.applied.json (mode 600, recording env, wrapper
# path and sha256). The script never edits shell rc files; the owner prepends
# ~/.gemini/config/bin to PATH or invokes the wrapper directly. Antigravity IDE
# stays on the owner's identity.
#
# Usage: apply-agent-identity.sh [--codex | --agy] [--check | --setup | --unapply]
#        apply-agent-identity.sh [--codex | --agy] --check --offline
#        apply-agent-identity.sh --require | --unrequire
#   (none)     run every check; when all pass, write the identity into settings
#   --check    run every check and write nothing
#   --offline  with --check: only what the files on this machine say (the config, the
#              settings or record, the switch, Codex's trust); SSH, gh, the repositories
#              and the git commands under the agent's env are not checked
#   --setup    guided setup of steps 1-4 on a new machine (needs a terminal)
#   --unapply  remove exactly what a real run recorded, and the record
#   --codex    the same, for Codex instead of Claude Code
#   --agy      the same, for agy CLI instead of Claude Code
#   --require  turn the guard's agent-identity switch on, for Claude Code and Codex together
#   --unrequire  turn it off for both
#   Exit: 0 all checks pass; 1 something to fix (nothing written); 2 usage or
#   internal error.
set -uo pipefail

target=claude   # or codex (--codex), or agy (--agy)
run_mode=apply  # apply | check: a --check also says an applied state that is stale or partial
offline=0       # 1 with --check --offline: no check that could reach the network

usage() { sed -n '/^# Usage:/,/2 usage or internal error/s/^# \{0,1\}//p' "$0"; }

die() { printf 'apply-agent-identity: %s\n' "$*" >&2; exit 2; }

tmpfiles=""
tmpdirs=""
snapfile="" # the settings.json snapshot while it exists; kept out of tmpfiles, see snapshot_settings
cleanup() {
  local f
  [ -z "$snapfile" ] || rm -f "$snapfile"
  while IFS= read -r f; do [ -z "$f" ] || rm -f "$f"; done <<<"$tmpfiles"
  while IFS= read -r f; do [ -z "$f" ] || rm -rf "$f"; done <<<"$tmpdirs"
  return 0
}
drop_tmpfile() { # remove one path from tmpfiles once this process no longer owns it
  local p=${1-} kept="" f
  while IFS= read -r f; do
    [ -z "$f" ] || [ "$f" = "$p" ] || kept="$kept
$f"
  done <<<"$tmpfiles"
  tmpfiles=$kept
  return 0
}

# --- output --------------------------------------------------------------------

problems=0 warns=0 next_step=0 next_cmd="" next_net=0 cur_step=1 last_bad=0

step() { cur_step=$1; }
say() { # OK | MISSING | WRONG | WARN | SKIP, then the text
  printf '%s  %s\n' "$1" "$2"
  last_bad=0
  case $1 in
    MISSING|WRONG) problems=$((problems + 1)); last_bad=1 ;;
    WARN) warns=$((warns + 1)) ;;
  esac
}
fix() { # text [net]; its first line is what "Next:" shows if this is the earliest failing step
  local first=1 line
  while IFS= read -r line; do
    if [ "$first" = 1 ]; then printf '  fix: %s\n' "$line"; first=0; else printf '       %s\n' "$line"; fi
  done <<<"$1"
  if [ "$last_bad" = 1 ] && { [ "$next_step" = 0 ] || [ "$cur_step" -lt "$next_step" ]; }; then
    next_step=$cur_step
    next_cmd=${1%%$'\n'*}
    next_net=0
    [ "${2-}" != net ] || next_net=1   # a failure to reach github.com, not a step to do
  fi
}
step_name() {
  case $1 in
    1) echo "create the config file" ;;
    2) echo "generate this machine's SSH key" ;;
    3) echo "add the key's .pub to the machine account on GitHub" ;;
    4) echo "log gh in as the machine account" ;;
    5) echo "make the machine account a Write collaborator on the repository" ;;
    6) case "${target:-claude}" in
         codex) echo "apply the identity to the Codex config" ;;
         agy)   echo "apply the identity to the agy wrapper" ;;
         *)     echo "apply the identity to the Claude Code settings" ;;
       esac ;;
  esac
}
print_next() { # all_ok_message
  if [ "$next_step" != 0 ] && [ "$next_net" = 1 ]; then
    printf 'Next: reach github.com (steps 3 to 5 need it) — %s\n' "$next_cmd"
  elif [ "$next_step" != 0 ]; then
    printf 'Next: step %s of 6 — %s — %s\n' "$next_step" "$(step_name "$next_step")" "$next_cmd"
  else
    printf 'Next: %s\n' "$1"
  fi
}

# --- small helpers ---------------------------------------------------------------

lc() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
shq() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
q() { # quote a path for a command line only when it needs it
  case $1 in
    *[!A-Za-z0-9_./~+=:@%,-]*|"") shq "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}
first_line() { printf '%s' "$1" | sed -n '1p' | cut -c1-200; }
expand_path() { # ~ and ~/x only
  case $1 in
    "~") printf '%s' "$HOME" ;;
    "~/"*) printf '%s' "$HOME/${1#"~/"}" ;;
    *) printf '%s' "$1" ;;
  esac
}
mode_of() { stat -L -c %a "$1" 2>/dev/null || stat -L -f %Lp "$1" 2>/dev/null; }
gitc() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_NAMESPACE git "$@"; }
norm_dir() { (cd -P "$1" 2>/dev/null && pwd -P) || printf '%s' "${1%/}"; }
op_gh_dir() { printf '%s' "${XDG_CONFIG_HOME:-$HOME/.config}/gh"; }
is_network() {
  printf '%s' "$1" | grep -Eiq 'could not resolve|name or service not known|nodename nor servname|connection (timed out|refused|reset|closed)|timed out|network is unreachable|no route to host|no such host|dial tcp|error connecting to|i/o timeout|tls handshake|temporary failure|kex_exchange_identification|unable to connect|proxyconnect'
}
TOKEN_VARS="GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN"

# The command that logs gh in as the machine account. --git-protocol ssh and
# --skip-ssh-key keep gh from running setup-git, which rewrites the operator's own
# ~/.gitconfig credential helper, and from generating or uploading an SSH key;
# --web signs in as the account in a browser.
gh_login_cmd() { printf 'GH_CONFIG_DIR=%s gh auth login --hostname github.com --git-protocol ssh --skip-ssh-key --web' "$(q "$1")"; }

# gh as the agent (its own config dir, no token that would override the login)
gh_agent() {
  env -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN -u GH_HOST \
    GH_CONFIG_DIR="$cfg_gh" GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 NO_COLOR=1 \
    gh "$@" </dev/null 2>&1
}
# gh as the operator: the default config dir, no tokens
gh_operator() {
  env -u GH_CONFIG_DIR -u GH_TOKEN -u GITHUB_TOKEN -u GH_ENTERPRISE_TOKEN -u GITHUB_ENTERPRISE_TOKEN -u GH_HOST \
    GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 NO_COLOR=1 \
    gh "$@" </dev/null 2>&1
}

# --- value validators: print the problem and return 1 ----------------------------

validate_login() {
  local re='^[A-Za-z0-9]+(-[A-Za-z0-9]+)*$'
  if [[ $1 =~ $re ]] && [ "${#1}" -le 39 ]; then return 0; fi
  echo "not a GitHub login (1-39 letters, digits and single hyphens, no leading or trailing hyphen)"
  return 1
}
validate_email() {
  local re='^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'
  if [[ $1 =~ $re ]]; then return 0; fi
  echo "does not look like an email address (name@host.tld)"
  return 1
}
validate_path() { # after ~ expansion: absolute, and only characters safe in a command line
  local p
  p=$(expand_path "$1")
  case $1 in *'$'*|*'`'*) echo "no variables or substitutions: write an absolute path or start with ~/"; return 1 ;; esac
  case $p in /*) ;; *) echo "must be an absolute path or start with ~/ (got \"$1\")"; return 1 ;; esac
  case $p in *[!A-Za-z0-9_./+@:=,%-]*) echo "the expanded path \"$p\" has a character outside A-Z a-z 0-9 _ . / + @ : = , % -, which would break GIT_SSH_COMMAND"; return 1 ;; esac
  return 0
}
validate_gh_dir() {
  validate_path "$1" || return 1
  local p
  p=$(expand_path "$1")
  if [ "$(norm_dir "$p")" = "$(norm_dir "$(op_gh_dir)")" ]; then
    echo "is the default gh config dir $(op_gh_dir), which holds the owner's login; pick another, e.g. ~/.config/gh-agent"
    return 1
  fi
  return 0
}
validate_repos() {
  local re='^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9._-]+$' r list
  case $1 in ""|,*|*,|*,,*) echo "must be owner/repo[,owner/repo...] with no empty item"; return 1 ;; esac
  list=$(printf '%s' "$1" | tr ',' '\n')
  while IFS= read -r r; do
    if ! [[ $r =~ $re ]]; then echo "\"$r\" is not owner/repo"; return 1; fi
  done <<<"$list"
  return 0
}
validate_author() {
  case $1 in *[[:cntrl:]]*|*'<'*|*'>'*) echo "must not contain control characters, < or >"; return 1 ;; esac
  return 0
}

# --- the config file -----------------------------------------------------------------

CFG_KEYS="login email ssh_key gh_config_dir repos author_name codex_ssh_key codex_author_name codex_login codex_email codex_gh_config_dir agy_ssh_key agy_author_name"
cfg_bad=0

bad_line() { # line, what, fix
  say WRONG "config line $1: $2"
  fix "edit line $1 of $cfg_file: $3"
  cfg_bad=$((cfg_bad + 1))
}

parse_config() {
  local k n=0 line key value allowed
  for k in $CFG_KEYS; do
    printf -v "cfg_$k" '%s' ""
    printf -v "line_$k" '%s' 0
    printf -v "rej_$k" '%s' 0
    printf -v "valid_$k" '%s' 0
  done
  cfg_bad=0
  if [ "$(wc -c <"$cfg_file" | tr -d ' ')" != "$(tr -d '\000' <"$cfg_file" | wc -c | tr -d ' ')" ]; then
    say WRONG "config file contains a NUL byte"
    fix "re-create $cfg_file as plain text (see the template with: bash $self --check)"
    cfg_bad=$((cfg_bad + 1))
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    if [ "$n" = 1 ]; then
      case $line in $'\357\273\277'*) bad_line 1 "starts with a byte-order mark" "save the file as UTF-8 without a BOM"; continue ;; esac
    fi
    case $line in
      *$'\r') bad_line "$n" "ends with a carriage return (CRLF line ending)" "save the file with LF line endings (tr -d '\\r' <$(q "$cfg_file") >$(q "$cfg_file").new && chmod 600 $(q "$cfg_file").new && mv $(q "$cfg_file").new $(q "$cfg_file"))"; continue ;;
      "") continue ;;
      "#"*) continue ;;
    esac
    if [ -z "${line//[[:space:]]/}" ]; then
      bad_line "$n" "contains only whitespace" "make it an empty line or delete it"; continue
    fi
    case $line in
      [[:space:]]*) bad_line "$n" "starts with whitespace" "remove the leading whitespace (comments start with # in column 1)"; continue ;;
      *=*) ;;
      *) bad_line "$n" "is not key=value, a # comment or blank" "write it as key=value, or start it with #"; continue ;;
    esac
    key=${line%%=*}
    value=${line#*=}
    case $key in
      ""|*[!a-z_]*) bad_line "$n" "key \"$key\" has characters other than a-z and _ (no spaces around =)" "write it as key=value with no spaces, using one of: $CFG_KEYS"; continue ;;
    esac
    case " $CFG_KEYS " in
      *" $key "*) ;;
      *) bad_line "$n" "unknown key \"$key\"" "use one of: $CFG_KEYS"; continue ;;
    esac
    allowed=line_$key
    if [ "${!allowed}" != 0 ]; then
      bad_line "$n" "duplicate key \"$key\" (first on line ${!allowed})" "delete one of the two lines"
      printf -v "rej_$key" '%s' 1
      continue
    fi
    printf -v "line_$key" '%s' "$n"
    if [ -z "$value" ]; then
      bad_line "$n" "$key has an empty value" "give $key a value, or delete the line"; printf -v "rej_$key" '%s' 1; continue
    fi
    case $value in
      [[:space:]]*) bad_line "$n" "$key has whitespace before its value" "remove the space after ="; printf -v "rej_$key" '%s' 1; continue ;;
      *[[:space:]]) bad_line "$n" "$key has trailing whitespace" "remove the trailing spaces"; printf -v "rej_$key" '%s' 1; continue ;;
      \"*|*\"|\'*|*\') bad_line "$n" "$key has quotes around its value" "remove the quotes; values are taken literally"; printf -v "rej_$key" '%s' 1; continue ;;
      *[[:cntrl:]]*) bad_line "$n" "$key has a control character in its value" "retype the value"; printf -v "rej_$key" '%s' 1; continue ;;
      *" #"*) bad_line "$n" "$key has an inline comment" "put the comment on its own line"; printf -v "rej_$key" '%s' 1; continue ;;
    esac
    printf -v "cfg_$key" '%s' "$value"
  done <"$cfg_file"
  [ -n "$cfg_author_name" ] || cfg_author_name="Claude Code"
  [ -n "$cfg_codex_author_name" ] || cfg_codex_author_name="Codex"
  [ -n "$cfg_agy_author_name" ] || cfg_agy_author_name="agy"
}

chk_value() { # key validator
  local k=$1 vfn=$2 v ln rj err
  v=cfg_$k; v=${!v}; ln=line_$k; ln=${!ln}; rj=rej_$k; rj=${!rj}
  [ "$ln" != 0 ] && [ "$rj" = 0 ] || return 0
  if err=$("$vfn" "$v"); then
    printf -v "valid_$k" '%s' 1
  else
    say WRONG "config line $ln: $k=$v $err"
    fix "edit line $ln of $cfg_file: $k $err"
  fi
}

load_config() { # parse and validate; prints the problems
  local k v ln
  parse_config
  for k in login email ssh_key gh_config_dir repos; do
    ln=line_$k
    if [ "${!ln}" = 0 ]; then
      say MISSING "config key $k (required) is not in $cfg_file"
      fix "add a line to $cfg_file: $k=<value> (template: bash $self --check on a machine without the file prints one)"
    fi
  done
  chk_value login validate_login
  chk_value email validate_email
  chk_value ssh_key validate_path
  chk_value gh_config_dir validate_gh_dir
  chk_value repos validate_repos
  if [ "$line_author_name" != 0 ]; then chk_value author_name validate_author; else valid_author_name=1; fi
  [ "$valid_author_name" = 1 ] || cfg_author_name="Claude Code"
  if [ "$line_codex_author_name" != 0 ]; then chk_value codex_author_name validate_author; else valid_codex_author_name=1; fi
  [ "$valid_codex_author_name" = 1 ] || cfg_codex_author_name="Codex"
  if [ "$line_agy_author_name" != 0 ]; then chk_value agy_author_name validate_author; else valid_agy_author_name=1; fi
  [ "$valid_agy_author_name" = 1 ] || cfg_agy_author_name="agy"
  # Codex's own key: only --codex needs it, and then it must be another key than ssh_key,
  # so it can be revoked alone. Claude mode only checks the syntax of a line that is there.
  if [ "$line_codex_ssh_key" != 0 ]; then chk_value codex_ssh_key validate_path; fi
  if [ "$line_agy_ssh_key" != 0 ]; then chk_value agy_ssh_key validate_path; fi
  [ "$line_codex_login" = 0 ] || chk_value codex_login validate_login
  [ "$line_codex_email" = 0 ] || chk_value codex_email validate_email
  [ "$line_codex_gh_config_dir" = 0 ] || chk_value codex_gh_config_dir validate_gh_dir
  codex_effective
  if [ "$target" = codex ]; then
    if [ "$line_codex_ssh_key" = 0 ]; then
      say MISSING "config key codex_ssh_key (required for --codex) is not in $cfg_file"
      fix "append Codex's key to $cfg_file: printf '%s\\n' $(shq "codex_ssh_key=~/.ssh/id_ed25519_agent_codex_$(host_tag)") >>$(q "$cfg_file")   (or: bash $self --setup --codex)"
    elif [ "$valid_codex_ssh_key" = 1 ] && [ "$valid_ssh_key" = 1 ] && same_key "$(expand_path "$cfg_codex_ssh_key")" "$(expand_path "$cfg_ssh_key")"; then
      valid_codex_ssh_key=0
      say WRONG "config line $line_codex_ssh_key: codex_ssh_key=$cfg_codex_ssh_key is the same key as ssh_key=$cfg_ssh_key (line $line_ssh_key); Codex's key must be its own, so it can be revoked alone"
      fix "edit line $line_codex_ssh_key of $cfg_file: give codex_ssh_key another path, for example ~/.ssh/id_ed25519_agent_codex_$(host_tag)"
    fi
  else
    [ "$line_codex_ssh_key" != 0 ] || valid_codex_ssh_key=1
  fi
  if [ "$target" = agy ]; then
    if [ "$line_agy_ssh_key" = 0 ]; then
      say MISSING "config key agy_ssh_key (required for --agy) is not in $cfg_file"
      fix "append agy's key to $cfg_file: printf '%s\\n' 'agy_ssh_key=~/.ssh/agy_ed25519' >>$(q "$cfg_file")   (or: bash $self --setup --agy)"
    elif [ "$valid_agy_ssh_key" = 1 ] && [ "$valid_ssh_key" = 1 ] && same_key "$(expand_path "$cfg_agy_ssh_key")" "$(expand_path "$cfg_ssh_key")"; then
      valid_agy_ssh_key=0
      say WRONG "config line $line_agy_ssh_key: agy_ssh_key=$cfg_agy_ssh_key is the same key as ssh_key=$cfg_ssh_key (line $line_ssh_key); agy's key must be its own, so it can be revoked alone"
      fix "edit line $line_agy_ssh_key of $cfg_file: give agy_ssh_key another path, for example ~/.ssh/agy_ed25519"
    elif [ "$valid_agy_ssh_key" = 1 ] && [ "$line_codex_ssh_key" != 0 ] && [ "$valid_codex_ssh_key" = 1 ] && same_key "$(expand_path "$cfg_agy_ssh_key")" "$(expand_path "$cfg_codex_ssh_key")"; then
      valid_agy_ssh_key=0
      say WRONG "config line $line_agy_ssh_key: agy_ssh_key=$cfg_agy_ssh_key is the same key as codex_ssh_key=$cfg_codex_ssh_key (line $line_codex_ssh_key); agy's key must be its own, so it can be revoked alone"
      fix "edit line $line_agy_ssh_key of $cfg_file: give agy_ssh_key another path, for example ~/.ssh/agy_ed25519"
    fi
  else
    [ "$line_agy_ssh_key" != 0 ] || valid_agy_ssh_key=1
  fi
  key_path=""; cfg_gh=""; ckey_path=""; akey_path=""
  [ "$valid_ssh_key" = 1 ] && key_path=$(expand_path "$cfg_ssh_key")
  [ "$valid_codex_ssh_key" = 1 ] && ckey_path=$(expand_path "$cfg_codex_ssh_key")
  [ "$valid_agy_ssh_key" = 1 ] && akey_path=$(expand_path "$cfg_agy_ssh_key")
  [ "$valid_gh_config_dir" = 1 ] && cfg_gh=$(expand_path "$cfg_gh_config_dir")
  cfg_ready=0
  if [ "$cfg_bad" = 0 ] && [ "$valid_login" = 1 ] && [ "$valid_email" = 1 ] && [ "$valid_ssh_key" = 1 ] \
    && [ "$valid_gh_config_dir" = 1 ] && [ "$valid_repos" = 1 ] && [ "$valid_author_name" = 1 ] \
    && [ "$valid_codex_author_name" = 1 ] && [ "$valid_codex_ssh_key" = 1 ] \
    && [ "$valid_agy_author_name" = 1 ] && [ "$valid_agy_ssh_key" = 1 ]; then
    cfg_ready=1
  fi
  return 0
}

print_template() {
  local dir
  dir=$(dirname "$cfg_file")
  fix "bash $self --setup
or create the file by hand:
mkdir -p -m 700 $(q "$dir") && cat >$(q "$cfg_file") <<'EOF'
# Agent identity for this machine. Read by apply-agent-identity.sh; never committed.
# One key=value per line, no quotes, no spaces around \"=\".
login=my-agent-account
email=12345+my-agent-account@users.noreply.github.com
ssh_key=~/.ssh/id_ed25519_agent_claude_$(host_tag)
gh_config_dir=~/.config/gh-agent
repos=owner/repo
# author_name=Claude Code
EOF
chmod 600 $(q "$cfg_file")
then replace every value with this machine's real ones; the directory must be
ignored by Git (a rule for config-local/ in .gitignore, or in .git/info/exclude)"
}
# Under --codex, which account Codex acts as. By default the same as Claude Code's (login,
# email, gh_config_dir). With codex_login set to another login it is a separate account:
# codex_email and codex_gh_config_dir are then required, and the effective values replace
# login, email and gh_config_dir for every check and for what is written. codex_login equal to
# login is the same as not set.
codex_effective() {
  codex_separate=0
  [ "$target" = codex ] || return 0
  local k
  if [ "$line_codex_login" = 0 ] || [ "$valid_codex_login" != 1 ]; then
    # codex_email or codex_gh_config_dir without a usable codex_login: a half-written second
    # account. Ignoring it would run Codex as the shared account while the file says otherwise.
    local why="is not set"
    [ "$line_codex_login" = 0 ] || why="is invalid"
    for k in codex_email codex_gh_config_dir; do
      local ln=line_$k
      if [ "${!ln}" != 0 ]; then
        say WRONG "config line ${!ln}: $k is set, but codex_login $why, so it is unclear which account Codex acts as"
        fix "set codex_login to the second account's login, or delete line ${!ln} of $cfg_file"
      fi
    done
    return 0
  fi
  if [ "$valid_login" = 1 ] && [ "$(lc "$cfg_codex_login")" = "$(lc "$cfg_login")" ]; then
    say OK "codex_login=$cfg_codex_login is the same account as login: Codex shares it, and codex_email and codex_gh_config_dir are ignored"
    return 0
  fi
  codex_separate=1
  if [ "$line_codex_email" = 0 ]; then
    say MISSING "config key codex_email (required when codex_login differs from login) is not in $cfg_file"
    fix "append it to $cfg_file: printf '%s\\n' $(shq "codex_email=<the verified email of $cfg_codex_login>") >>$(q "$cfg_file")   (edit the value)"
  fi
  if [ "$valid_codex_email" = 1 ] && [ "$valid_email" = 1 ] && [ "$(lc "$cfg_codex_email")" = "$(lc "$cfg_email")" ]; then
    valid_codex_email=0
    say WRONG "config line $line_codex_email: codex_email=$cfg_codex_email is the same email as email (line $line_email); commits are attributed by email, so two accounts need two"
    fix "edit line $line_codex_email of $cfg_file: set codex_email to the verified email of $cfg_codex_login"
  fi
  if [ "$line_codex_gh_config_dir" = 0 ]; then
    say MISSING "config key codex_gh_config_dir (required when codex_login differs from login) is not in $cfg_file"
    fix "append it to $cfg_file: printf '%s\\n' 'codex_gh_config_dir=~/.config/gh-agent-codex' >>$(q "$cfg_file")"
  elif [ "$valid_codex_gh_config_dir" = 1 ] && [ "$valid_gh_config_dir" = 1 ] \
    && [ "$(norm_dir "$(expand_path "$cfg_codex_gh_config_dir")")" = "$(norm_dir "$(expand_path "$cfg_gh_config_dir")")" ]; then
    valid_codex_gh_config_dir=0
    say WRONG "config line $line_codex_gh_config_dir: codex_gh_config_dir=$cfg_codex_gh_config_dir is the same gh config dir as gh_config_dir (line $line_gh_config_dir); one gh config dir cannot be logged in as two accounts"
    fix "edit line $line_codex_gh_config_dir of $cfg_file: give codex_gh_config_dir its own path, for example ~/.config/gh-agent-codex"
  fi
  cfg_login=$cfg_codex_login; valid_login=1
  cfg_email=$cfg_codex_email; valid_email=$valid_codex_email
  cfg_gh_config_dir=$cfg_codex_gh_config_dir; valid_gh_config_dir=$valid_codex_gh_config_dir
}
# How a message names the login being checked: login=<x> normally, codex_login=<x> and its line
# when Codex has an account of its own.
lref() { if [ "${codex_separate:-0}" = 1 ]; then printf 'codex_login=%s (line %s)' "$cfg_login" "$line_codex_login"; else printf 'login=%s' "$cfg_login"; fi; }
lkey() { if [ "${codex_separate:-0}" = 1 ]; then printf 'codex_login'; else printf 'login'; fi; }
cfg_author() {
  case $target in
    codex) printf '%s' "$cfg_codex_author_name" ;;
    agy)   printf '%s' "$cfg_agy_author_name" ;;
    *)     printf '%s' "$cfg_author_name" ;;
  esac
}
same_file() { # two expanded paths: equal as text, or the same file on disk
  [ "$1" = "$2" ] && return 0
  [ -e "$1" ] && [ -e "$2" ] && [ "$1" -ef "$2" ]
}
same_key() { # two expanded key paths: same file, identical private key bytes, or same public key blob
  same_file "$1" "$2" && return 0
  if [ -f "$1" ] && [ -r "$1" ] && [ -s "$1" ] && [ -f "$2" ] && [ -r "$2" ] && cmp -s "$1" "$2"; then
    return 0
  fi
  [ -f "$1.pub" ] && [ -r "$1.pub" ] && [ -f "$2.pub" ] && [ -r "$2.pub" ] || return 1
  local k1 k2
  k1=$(awk '$1 !~ /^#/ { for (i = 1; i < NF; i++) if ($i ~ /^(ssh-|ecdsa-sha2-|sk-ssh-|sk-ecdsa-)/) { print $(i + 1); exit } }' "$1.pub" 2>/dev/null)
  k2=$(awk '$1 !~ /^#/ { for (i = 1; i < NF; i++) if ($i ~ /^(ssh-|ecdsa-sha2-|sk-ssh-|sk-ecdsa-)/) { print $(i + 1); exit } }' "$2.pub" 2>/dev/null)
  [ -n "$k1" ] && [ "$k1" = "$k2" ]
}
host_tag() { (hostname -s 2>/dev/null || hostname 2>/dev/null || echo host) | head -n 1 | tr -c 'A-Za-z0-9_\n-' '_'; }

# --- the file's place in Git ------------------------------------------------------------

leak_check() { # path
  local p=$1 dir base inside top prefix rel ex rc
  dir=$(dirname "$p"); base=$(basename "$p")
  inside=$(gitc -C "$dir" rev-parse --is-inside-work-tree 2>&1)
  case $inside in
    true) ;;
    false) say OK "$p is inside a .git directory, not in a work tree"; return ;;
    *"not a git repository"*) say OK "$p is not inside a Git repository, so Git cannot publish it"; return ;;
    *) say WRONG "could not ask Git about $p: $(first_line "$inside")"
       fix "resolve that Git error (for example git config --global --add safe.directory $dir), then re-run"
       return ;;
  esac
  top=$(gitc -C "$dir" rev-parse --show-toplevel)
  gitc -C "$dir" ls-files --error-unmatch -- "$base" >/dev/null 2>&1; rc=$?
  if [ "$rc" = 0 ]; then
    say WRONG "$p is tracked by Git ($top), and this repository is public: the email would be published"
    fix "git -C $(q "$dir") rm --cached -- $(q "$base")   (if it was ever pushed, the email is already in the history)"
    return
  fi
  gitc -C "$dir" check-ignore -q -- "$base" >/dev/null 2>&1; rc=$?
  if [ "$rc" = 0 ]; then
    say OK "$p is untracked and ignored by Git ($top)"
  elif [ "$rc" = 1 ]; then
    prefix=$(gitc -C "$dir" rev-parse --show-prefix)
    rel="/$prefix$base"
    ex=$(gitc -C "$dir" rev-parse --path-format=absolute --git-path info/exclude 2>/dev/null) || ex=""
    if [ -z "$ex" ]; then
      ex=$(gitc -C "$dir" rev-parse --git-path info/exclude)
      case $ex in /*) ;; *) ex="$top/.git/info/exclude" ;; esac
    fi
    say WRONG "$p is not ignored by Git ($top): git status would offer it for commit, and this repository is public"
    fix "printf '%s\\n' $(q "$rel") >> $(q "$ex")   (or add the same line to .gitignore and commit that)"
  else
    say WRONG "git check-ignore failed for $p"
    fix "run: git -C $(q "$dir") check-ignore -v -- $(q "$base")"
  fi
}

resolve_links() { # path -> end of the chain of links
  local p=$1 hops=0 t
  while [ -L "$p" ]; do
    hops=$((hops + 1))
    [ "$hops" -le 40 ] || die "$p: too many levels of links"
    t=$(readlink "$p")
    case $t in /*) ;; *) t="$(dirname "$p")/$t" ;; esac
    p=$t
  done
  printf '%s' "$p"
}

chk_config_file() {
  step 1
  have_cfg=0; cfg_ready=0
  if [ ! -e "$cfg_file" ]; then
    say MISSING "config file $cfg_file does not exist"
    print_template
    return
  fi
  if [ ! -f "$cfg_file" ] || [ ! -r "$cfg_file" ]; then
    say WRONG "config file $cfg_file is not a readable regular file"
    fix "chmod u+r $(q "$cfg_file")   (or replace it with a plain file)"
    return
  fi
  have_cfg=1
  say OK "config file exists: $cfg_file"
  # 2: it must not reach Git
  local real
  real=$(resolve_links "$cfg_file")
  leak_check "$cfg_file"
  if [ "$real" != "$cfg_file" ]; then leak_check "$real"; fi
  # 3: nobody else may edit it or the directory that holds it
  local m d
  m=$(mode_of "$cfg_file")
  if [ -n "$m" ] && [ $((8#$m & 022)) -ne 0 ]; then
    say WRONG "config file mode is $m: group- or world-writable, so someone else could change which account the agent uses"
    fix "chmod go-w $(q "$cfg_file")"
  else
    say OK "config file mode is ${m:-unknown}, not group- or world-writable"
  fi
  d=$(dirname "$cfg_file")
  m=$(mode_of "$d")
  if [ -n "$m" ] && [ $((8#$m & 022)) -ne 0 ]; then
    say WRONG "directory $d mode is $m: group- or world-writable"
    fix "chmod go-w $(q "$d")"
  else
    say OK "directory $d mode is ${m:-unknown}, not group- or world-writable"
  fi
  # 4: keys and values
  load_config
  if [ "$cfg_bad" = 0 ] && [ "$cfg_ready" = 1 ]; then
    say OK "config values valid: $(lref)$([ "$codex_separate" = 1 ] && echo " (Codex's own account)"), $(printf '%s\n' "$cfg_repos" | tr ',' '\n' | wc -l | tr -d ' ') repo(s), author_name=$(cfg_author)"
  fi
}

# --- ssh and gh probes ---------------------------------------------------------------------

probe_ssh() { # key
  local re='Hi ([A-Za-z0-9-]+)!'
  ssh_who=""
  ssh_out=$(ssh -T -F /dev/null -i "$1" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new \
    -o ConnectTimeout=15 git@github.com </dev/null 2>&1)
  if [[ $ssh_out =~ $re ]]; then ssh_who=${BASH_REMATCH[1]}; ssh_state=hi
  elif is_network "$ssh_out"; then ssh_state=net
  elif printf '%s' "$ssh_out" | grep -Eiq 'host key verification failed|remote host identification has changed'; then ssh_state=hostkey
  elif printf '%s' "$ssh_out" | grep -Fiq 'permission denied'; then ssh_state=denied
  else ssh_state=other
  fi
}

probe_gh() { # sets gh_state: ok | none | net | bad, gh_who, gh_out, gh_accounts
  local rc who
  gh_who=""; gh_accounts=0
  gh_out=$(gh_agent auth status --hostname github.com); rc=$?
  if [ "$rc" != 0 ]; then
    if is_network "$gh_out"; then gh_state=net
    elif printf '%s' "$gh_out" | grep -Eiq 'not logged in|no.*hosts|not logged into'; then gh_state=none
    else gh_state=bad
    fi
    return
  fi
  gh_accounts=$(printf '%s\n' "$gh_out" | grep -Eic 'Logged in to github\.com (as|account)')
  who=$(gh_agent api user -q .login --hostname github.com); rc=$?
  if [ "$rc" != 0 ]; then
    gh_out=$who
    if is_network "$who"; then gh_state=net; else gh_state=bad; fi
    return
  fi
  gh_who=$(printf '%s' "$who" | tr -d ' \r\n')
  gh_state=ok
}

chk_ssh() {
  local key pub keyok=1 m kvalid=$valid_ssh_key kname=ssh_key hint="--setup"
  key=$key_path
  if [ "$target" = codex ]; then kvalid=$valid_codex_ssh_key; kname=codex_ssh_key; key=$ckey_path; hint="--setup --codex"; fi
  if [ "$target" = agy ]; then kvalid=$valid_agy_ssh_key; kname=agy_ssh_key; key=$akey_path; hint="--setup --agy"; fi
  if [ "$kvalid" != 1 ] || [ "$valid_login" != 1 ]; then
    say SKIP "SSH key and GitHub's answer to it (need a valid login and $kname in the config)"; return
  fi
  pub=$key.pub
  step 2
  if ! command -v ssh >/dev/null; then
    say MISSING "ssh is not installed"; fix "install an OpenSSH client"; return
  fi
  if [ ! -f "$key" ]; then
    say MISSING "SSH key file $key does not exist"
    fix "ssh-keygen -t ed25519 -N '' -C $(q "$cfg_login") -f $(q "$key")   (or: bash $self $hint)"
    keyok=0
  else
    m=$(mode_of "$key")
    if [ -n "$m" ] && [ $((8#$m & 077)) -ne 0 ]; then
      say WRONG "SSH key $key has mode $m; it must be 600 or stricter, or ssh refuses it"
      fix "chmod 600 $(q "$key")"
      keyok=0
    else
      say OK "SSH key $key exists, mode ${m:-unknown}"
    fi
    if [ -f "$pub" ]; then
      say OK "public key $pub exists"
    else
      say MISSING "public key $pub does not exist"
      fix "ssh-keygen -y -f $(q "$key") >$(q "$pub")"
    fi
  fi
  # ~/.ssh/config must not be able to add the operator's key: the command git runs
  # (GIT_SSH_COMMAND) ignores it with -F /dev/null; confirm with ssh -G that the
  # agent key is the only identity file it would offer.
  if [ "$keyok" = 1 ]; then
    local gout ids nids
    gout=$(ssh -G -F /dev/null -i "$key" -o IdentitiesOnly=yes github.com 2>/dev/null </dev/null)
    ids=$(printf '%s\n' "$gout" | awk 'tolower($1) == "identityfile" {print $2}')
    nids=$(printf '%s\n' "$ids" | grep -c .)
    if [ "$nids" = 0 ]; then
      say WARN "ssh -G printed no identity file, so which keys ssh would offer was not verified"
      fix "run: ssh -G -F /dev/null -i $(q "$key") -o IdentitiesOnly=yes github.com | grep -i identityfile"
    elif [ "$nids" != 1 ] || [ "$ids" != "$key" ]; then
      say WRONG "ssh would offer identity files other than the agent key $key: $(printf '%s' "$ids" | tr '\n' ' ')"
      fix "run: ssh -G -F /dev/null -i $(q "$key") -o IdentitiesOnly=yes github.com | grep -i identityfile   (only the agent key may be listed)"
    else
      say OK "ssh offers only the agent key $key under the command git will run"
    fi
  fi
  step 3
  if [ "$keyok" = 0 ]; then
    say SKIP "GitHub's answer to the SSH key (needs a usable key file)"; return
  fi
  probe_ssh "$key"
  case $ssh_state in
    hi)
      if [ "$(lc "$ssh_who")" = "$(lc "$cfg_login")" ]; then
        say OK "SSH: GitHub answers \"Hi $ssh_who!\" for $key"
      else
        say WRONG "SSH: $key authenticates as $ssh_who, but the config says $(lref)"
        fix "register $(q "$pub") on the account $cfg_login at https://github.com/settings/ssh/new (signed in as $cfg_login) and remove it from $ssh_who; also check ~/.ssh/config for another IdentityFile for github.com"
      fi ;;
    net)
      say MISSING "SSH: could not reach github.com (network), so the key was not verified"
      fix "check the network or proxy, then re-run: ssh -T -F /dev/null -i $(q "$key") -o IdentitiesOnly=yes git@github.com" net ;;
    hostkey)
      say WRONG "SSH: host key verification failed for github.com"
      fix "ssh-keygen -R github.com   (then compare the new fingerprint with GitHub's published ones)" ;;
    denied)
      say MISSING "SSH: GitHub rejected $key (Permission denied): its public key is not on the account $cfg_login"
      fix "sign in to GitHub as $cfg_login, open https://github.com/settings/ssh/new and paste the contents of $(q "$pub")" ;;
    *)
      say WRONG "SSH: unexpected answer from github.com: $(first_line "$ssh_out")"
      fix "run: ssh -vT -F /dev/null -i $(q "$key") -o IdentitiesOnly=yes git@github.com" ;;
  esac
}

chk_gh() {
  step 4
  gh_ok=0
  if [ "$valid_gh_config_dir" != 1 ] || [ "$valid_login" != 1 ]; then
    say SKIP "gh login (needs a valid login and gh_config_dir in the config)"; return
  fi
  if ! command -v gh >/dev/null; then
    say MISSING "gh is not installed"; fix "brew install gh   (or see https://cli.github.com)"; return
  fi
  probe_gh
  local dirq
  dirq=$(q "$cfg_gh")
  case $gh_state in
    none)
      say MISSING "gh: not logged in to github.com in $cfg_gh"
      fix "$(gh_login_cmd "$cfg_gh")   (sign in as $cfg_login, not as yourself)" ;;
    net)
      say MISSING "gh: could not reach github.com (network), so the login in $cfg_gh was not verified"
      fix "check the network or proxy, then re-run this check" net ;;
    bad)
      say WRONG "gh: the login in $cfg_gh does not work: $(first_line "$gh_out")"
      fix "$(gh_login_cmd "$cfg_gh")   (sign in as $cfg_login)" ;;
    ok)
      if [ "$(lc "$gh_who")" != "$(lc "$cfg_login")" ]; then
        say WRONG "gh: $cfg_gh is logged in as $gh_who, but the config says $(lref)"
        fix "GH_CONFIG_DIR=$dirq gh auth logout --hostname github.com && $(gh_login_cmd "$cfg_gh")   (sign in as $cfg_login)"
      else
        say OK "gh: GH_CONFIG_DIR=$cfg_gh is logged in as $gh_who"
        gh_ok=1
        if [ "$gh_accounts" -gt 1 ]; then
          say WARN "gh: $cfg_gh holds $gh_accounts github.com accounts; only the active one ($gh_who) is used"
          fix "GH_CONFIG_DIR=$dirq gh auth logout --hostname github.com --user <the other account>"
        fi
      fi ;;
  esac
}

chk_tokens() {
  step 4
  if [ "$target" = codex ]; then
    # Codex passes its whole environment on, tokens included, but the policy blanks these
    # for every command it runs, and gh treats an empty token or host as unset. This
    # process's own environment is not what Codex's commands get.
    say OK "the policy this script writes blanks GH_TOKEN, GITHUB_TOKEN, GH_ENTERPRISE_TOKEN, GITHUB_ENTERPRISE_TOKEN and GH_HOST for every command Codex runs, so none of them can override the agent's gh login"
    return
  fi
  if [ "$target" = agy ]; then
    say OK "the wrapper this script writes unsets GH_TOKEN, GITHUB_TOKEN, GH_ENTERPRISE_TOKEN, GITHUB_ENTERPRISE_TOKEN, GH_HOST and GIT_CONFIG_PARAMETERS before launching agy, so none of them can override the agent's identity"
    return
  fi
  local v val found=0 why
  # The process this script runs in: anything exported here by a shell profile is in
  # the agent's environment too, unless the settings env overrides it.
  for v in $TOKEN_VARS GH_HOST GIT_CONFIG_PARAMETERS GH_CONFIG_DIR; do
    val=${!v:-}
    [ -n "$val" ] || continue
    case $v in
      GH_CONFIG_DIR) [ -n "${cfg_gh:-}" ] && [ "$val" != "$cfg_gh" ] || continue
        why="it points gh at another login than the agent's $cfg_gh" ;;
      GH_HOST) why="it would send gh to another host" ;;
      GIT_CONFIG_PARAMETERS) why="it would override the agent's git config (the forced-SSH url rewrite and credential helper)" ;;
      *) why="it would override the agent's gh login with whoever owns that token" ;;
    esac
    found=1
    say WRONG "$v is set in this process; $why"
    fix "unset $v   (and remove the line that exports it from your shell profile, for example ~/.zshrc or ~/.bash_profile)"
  done
  for v in $TOKEN_VARS GH_HOST; do
    if [ "$settings_state" = ok ] && [ "$(jq -r --arg v "$v" '(.env // {}) | if type == "object" then has($v) else false end' <<<"$settings_text")" = true ]; then
      found=1
      say WRONG "$v is set in the env of $settings; it would override the agent's gh login"
      fix "remove \"$v\" from the env block of $settings"
    fi
  done
  if [ "$found" = 0 ]; then
    say OK "no GH_TOKEN, GITHUB_TOKEN, GH_ENTERPRISE_TOKEN, GH_HOST, GIT_CONFIG_PARAMETERS or foreign GH_CONFIG_DIR in this process or in the env of $settings"
  fi
}

chk_operator() {
  step 1
  if [ "$valid_login" != 1 ]; then return; fi
  if ! command -v gh >/dev/null; then return; fi
  local who rc
  who=$(gh_operator api user -q .login --hostname github.com); rc=$?
  if [ "$rc" != 0 ]; then
    if is_network "$who"; then
      say WARN "could not reach github.com to read the operator's own gh login (network), so it was not compared with $(lref)"
    else
      say WARN "the operator's own gh is not logged in (default config dir), so it was not compared with $(lref)"
    fi
    return
  fi
  who=$(printf '%s' "$who" | tr -d ' \r\n')
  if [ "$(lc "$who")" = "$(lc "$cfg_login")" ]; then
    say WRONG "$(lref) is the operator's own gh login: the agent would be the owner again and could not be reviewed by them"
    fix "create a separate machine account on GitHub and set $(lkey)= (and its key and gh login) to that account in $cfg_file"
  else
    say OK "the operator's own gh login ($who) differs from $(lref)"
  fi
}

# The operator's own SSH identity, the way a plain `ssh git@github.com` presents it (no
# -i, the normal config and agent). It covers what the operator's gh login cannot when
# that is logged out, which is usual on a new machine. No answer, or a refusal, proves
# nothing either way and is not an error.
chk_operator_ssh() {
  step 1
  if [ "$valid_login" != 1 ] || ! command -v ssh >/dev/null; then return; fi
  local out re='Hi ([A-Za-z0-9-]+)!' who=""
  out=$(ssh -T -o BatchMode=yes -o ConnectTimeout=15 git@github.com </dev/null 2>&1)
  if [[ $out =~ $re ]]; then who=${BASH_REMATCH[1]}; fi
  if [ -z "$who" ]; then
    say SKIP "the operator's own SSH identity could not be read ($(is_network "$out" && echo "network" || echo "no key offered or refused")), so it was not compared with $(lref)"
  elif [ "$(lc "$who")" = "$(lc "$cfg_login")" ]; then
    say WRONG "$(lref) is the account the operator's own SSH key authenticates as (ssh git@github.com answers \"Hi $who!\"): the agent would be the owner again"
    fix "create a separate machine account on GitHub and set $(lkey)= (and its key and gh login) to that account in $cfg_file; if $who is in fact the agent's account, its key is on a default path or in ssh-agent, so plain ssh offers it too: move it off ~/.ssh/id_* and run ssh-add -d on it"
  else
    say OK "the operator's own SSH identity ($who) differs from $(lref)"
  fi
}

# What the machine account's relationship to one repository is, in the three ways it
# can fail: no access and no invitation, an invitation not yet accepted, or accepted
# with a role above Write. Sets repo_state (ok | invited | none | net | err),
# repo_json and repo_msg.
probe_repo() { # owner/repo
  local r=$1 out rc inv push=false
  repo_json=""; repo_msg=""
  out=$(gh_agent api "repos/$r"); rc=$?
  if [ "$rc" = 0 ]; then
    if ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$out"; then
      repo_state=err; repo_msg="GitHub's answer was not JSON: $(first_line "$out")"; return
    fi
    repo_json=$out
    push=$(jq -r '.permissions.push // false' <<<"$out")
    if [ "$push" = true ]; then repo_state=ok; return; fi
  elif is_network "$out"; then
    repo_state=net; return
  elif ! printf '%s' "$out" | grep -Eiq 'HTTP 404|not found'; then
    repo_state=err; repo_msg=$(first_line "$out"); return
  fi
  # No push access: is there an invitation waiting?
  inv=$(gh_agent api user/repository_invitations); rc=$?
  if [ "$rc" = 0 ] && jq -e --arg r "$(lc "$r")" 'type == "array" and any(.[]; (.repository.full_name // "" | ascii_downcase) == $r)' >/dev/null 2>&1 <<<"$inv"; then
    repo_state=invited
  else
    repo_state=none
  fi
}

chk_repos() {
  step 5
  local r out rc admin maintain list id rs name byp n_active owner mem
  if [ "$valid_repos" != 1 ]; then say SKIP "repository access (needs valid repos in the config)"; return; fi
  if [ "$gh_ok" != 1 ]; then say SKIP "repository access (needs the gh login of the machine account first)"; return; fi
  list=$(printf '%s' "$cfg_repos" | tr ',' '\n')
  while IFS= read -r r; do
    probe_repo "$r"
    case $repo_state in
      net)
        say MISSING "repo $r: could not reach github.com (network), so access was not verified"
        fix "check the network or proxy, then re-run this check" net
        continue ;;
      err)
        say WRONG "repo $r: reading it as $cfg_login failed: $repo_msg"
        fix "run: GH_CONFIG_DIR=$(q "$cfg_gh") gh api repos/$r"
        continue ;;
      invited)
        say MISSING "repo $r: the invitation for $cfg_login is pending, not accepted"
        fix "as $cfg_login, accept the invitation at https://github.com/$r/invitations (or github.com/notifications)"
        continue ;;
      none)
        say MISSING "repo $r: $cfg_login has no access and no pending invitation"
        fix "as the owner of $r, invite $cfg_login with Write: https://github.com/$r/settings/access (for an organization repository pick the Write role; for a personal one, a collaborator gets write by default)"
        continue ;;
    esac
    say OK "repo $r: $cfg_login can push"
    # The machine account must not be the owner's account in disguise: the repository's
    # owner, an organization owner, or a collaborator above Write can approve and merge
    # their own work, which is what the separate account is for.
    owner=$(jq -r '.owner.login // ""' <<<"$repo_json")
    if [ "$(lc "$owner")" = "$(lc "$cfg_login")" ]; then
      say WRONG "repo $r: $cfg_login owns it, so the agent would be the owner and could approve its own work"
      fix "use a separate machine account as $(lkey)= in $cfg_file; $cfg_login must not be the owner of $r"
    elif [ "$(jq -r '.owner.type // ""' <<<"$repo_json")" = Organization ]; then
      mem=$(gh_agent api "user/memberships/orgs/$owner") && \
        [ "$(jq -r '.role // ""' 2>/dev/null <<<"$mem")" = admin ] && {
          say WRONG "repo $r: $cfg_login is an owner of the organization $owner, so it could approve its own work"
          fix "make $cfg_login a plain member (https://github.com/orgs/$owner/people) or use a separate machine account"
        }
    fi
    admin=$(jq -r '.permissions.admin // false' <<<"$repo_json")
    maintain=$(jq -r '.permissions.maintain // false' <<<"$repo_json")
    if [ "$admin" = true ] || [ "$maintain" = true ]; then
      say WRONG "repo $r: $cfg_login holds the $([ "$admin" = true ] && echo admin || echo maintain) role; it must be Write, because a higher role can bypass branch protection and approve its own work"
      fix "lower $cfg_login to the Write role at https://github.com/$r/settings/access"
    fi
    rs=$(gh_agent api "repos/$r/rulesets"); rc=$?
    if [ "$rc" != 0 ] || ! jq -e 'type == "array"' >/dev/null 2>&1 <<<"$rs"; then
      say WARN "repo $r: its rulesets are not readable ($(first_line "$rs")), so bypass was not checked"
      fix "check by hand: https://github.com/$r/rules, and make sure $cfg_login is not in any bypass list"
      continue
    fi
    n_active=0
    for id in $(jq -r '.[] | select(.enforcement != "disabled") | .id' <<<"$rs"); do
      n_active=$((n_active + 1))
      out=$(gh_agent api "repos/$r/rulesets/$id")
      name=$(jq -r '.name // "unnamed"' 2>/dev/null <<<"$out")
      byp=$(jq -r '.current_user_can_bypass // "unknown"' 2>/dev/null <<<"$out")
      case $byp in
        never) ;;
        always|exempt|pull_requests_only)
          say WRONG "repo $r: $cfg_login can bypass the ruleset \"$name\" ($byp)"
          fix "remove the role $cfg_login holds from the bypass list of \"$name\" at https://github.com/$r/rules/$id, or lower the account to Write" ;;
        *)
          say WARN "repo $r: cannot tell whether $cfg_login can bypass the ruleset \"$name\""
          fix "check by hand: https://github.com/$r/rules/$id" ;;
      esac
    done
    if [ "$n_active" = 0 ]; then
      say OK "repo $r: no active rulesets to bypass"
    fi
  done <<<"$list"
}

# --- settings.json -------------------------------------------------------------------------

snapshot_settings() {
  settings_state=ok; settings_text='{}'; settings_sum=absent
  rec_state=absent; rec_json='{}'
  if [ -e "$settings" ]; then
    # Set here, in this shell: a $(...) helper would set it in a subshell and leak the file (#132).
    # It is a copy of settings.json, so it goes as soon as it has been read, and snapfile is
    # cleared then, so that the exit cleanup cannot remove another run's file of the same name.
    # an interrupted outer snapshot is still here when abort_switch snapshots again: remove it first
    [ -z "$snapfile" ] || rm -f "$snapfile"
    snapfile=$(mktemp "${TMPDIR:-/tmp}/apply-agent-identity.XXXXXX") || die "cannot create a temporary file in ${TMPDIR:-/tmp}"
    if cp "$settings" "$snapfile" 2>/dev/null; then
      settings_sum=$(cksum <"$snapfile")
      settings_text=$(cat "$snapfile")
      jq -e 'type == "object"' >/dev/null 2>&1 <<<"$settings_text" || settings_state=bad
    else
      settings_state=bad; settings_text='{}'
    fi
    rm -f "$snapfile"; snapfile=""
  else
    settings_state=absent
  fi
  if [ -e "$record" ]; then
    rec_json=$(cat "$record" 2>/dev/null)
    if jq -e 'type == "object" and ((.env // {}) | type == "object")' >/dev/null 2>&1 <<<"$rec_json"; then rec_state=ok
    else rec_state=bad; rec_json='{}'; fi
  fi
}

build_want() {
  want=$(jq -n --arg name "$cfg_author_name" --arg email "$cfg_email" --arg key "$key_path" \
    --arg gh "$cfg_gh" --arg login "$cfg_login" '{
      GIT_AUTHOR_NAME: $name, GIT_COMMITTER_NAME: $name,
      GIT_AUTHOR_EMAIL: $email, GIT_COMMITTER_EMAIL: $email,
      GIT_SSH_COMMAND: ("ssh -F /dev/null -i " + $key + " -o IdentitiesOnly=yes"),
      GH_CONFIG_DIR: $gh, JARVIS_AGENT_IDENTITY: $login,
      GIT_CONFIG_COUNT: "2",
      GIT_CONFIG_KEY_0: "url.git@github.com:.insteadOf", GIT_CONFIG_VALUE_0: "https://github.com/",
      GIT_CONFIG_KEY_1: "credential.helper", GIT_CONFIG_VALUE_1: ""}')
}

chk_settings() {
  step 6
  conflicts=0
  case $settings_state in
    absent)
      say MISSING "$settings does not exist"
      fix "mkdir -p $(q "$(dirname "$settings")") && printf '{}\\n' >$(q "$settings")"
      return ;;
    bad)
      say WRONG "$settings is not a readable JSON object"
      fix "repair $(q "$settings") by hand (jq . $(q "$settings") shows the error); nothing was changed"
      return ;;
  esac
  if [ "$rec_state" = bad ]; then
    say WRONG "$record is not a JSON object with an env object"
    fix "inspect $(q "$record"); if its keys are not in $(q "$settings") you can delete it, then re-run"
    return
  fi
  if ! jq -e '(.env // {}) | type == "object"' >/dev/null 2>&1 <<<"$settings_text"; then
    say WRONG "the env of $settings is not an object"
    fix "make env in $(q "$settings") a JSON object, by hand"
    return
  fi
  say OK "$settings is a JSON object"
  if [ "$cfg_ready" != 1 ]; then
    say SKIP "the env keys this script would write (need a valid config)"; return
  fi
  build_want
  local lines k status cur recv n_write=0 n_same=0
  lines=$(jq -r --argjson want "$want" --argjson rec "$rec_json" '
    (.env // {}) as $env | ($rec.env // {}) as $re | ($want | keys[]) as $k |
    if ($env | has($k) | not) then "add\t" + $k
    elif $env[$k] == $want[$k] then "same\t" + $k
    elif ($re | has($k)) and $env[$k] == $re[$k] then "update\t" + $k
    elif ($re | has($k)) then "changed\t" + $k
    else "conflict\t" + $k end' <<<"$settings_text")
  while IFS=$'\t' read -r status k; do
    [ -n "$k" ] || continue
    case $status in
      add|update) n_write=$((n_write + 1)) ;;
      same) n_same=$((n_same + 1)) ;;
      conflict|changed)
        conflicts=$((conflicts + 1))
        cur=$(jq -c --arg k "$k" '.env[$k]' <<<"$settings_text")
        if [ "$status" = conflict ]; then
          say WRONG "CONFLICT: env.$k in $settings is $cur, which this script did not write; it would write $(jq -c --arg k "$k" '.[$k]' <<<"$want")"
          fix "if the agent identity should win, delete \"$k\" from the env block of $(q "$settings") and re-run; otherwise change the config to match"
        else
          recv=$(jq -c --arg k "$k" '.env[$k]' <<<"$rec_json")
          say WRONG "CONFLICT: env.$k in $settings is $cur, but this script wrote $recv and someone changed it since"
          fix "restore the value or delete \"$k\" from the env block of $(q "$settings"), then re-run"
        fi ;;
    esac
  done <<<"$lines"
  # Git config the settings env carries that would collide with, or undo, the forced-SSH
  # config above: a counted GIT_CONFIG_KEY_n/VALUE_n beyond ours, or GIT_CONFIG_PARAMETERS.
  local extras
  extras=$(jq -r --argjson want "$want" '(.env // {}) | keys[]
    | select(test("^GIT_CONFIG_(PARAMETERS|COUNT|KEY_[0-9]+|VALUE_[0-9]+)$"))
    | select(. as $k | $want | has($k) | not)' <<<"$settings_text")
  for k in $extras; do
    conflicts=$((conflicts + 1))
    cur=$(jq -c --arg k "$k" '.env[$k]' <<<"$settings_text")
    say WRONG "CONFLICT: env.$k in $settings is $cur; it would collide with or undo the git config this script writes to force the agent's git onto SSH (GIT_CONFIG_COUNT and the KEY_0/1, VALUE_0/1 pairs)"
    fix "delete \"$k\" from the env block of $(q "$settings") (this script does not renumber someone else's git config), then re-run"
  done
  if [ "$conflicts" = 0 ]; then
    say OK "env of $settings: $n_write key(s) to write, $n_same already in place"
  fi
  plan_n_write=$n_write
}

# Under the env a run would write, what does git do with an HTTPS GitHub remote of each
# configured repository? It must become git@github.com:<repo>.git for fetch and push,
# whatever the operator's own ~/.gitconfig says about url rewrites. No network.
chk_git_urls() {
  step 6
  if [ "$cfg_ready" != 1 ]; then say SKIP "the agent's git rewriting HTTPS GitHub remotes to SSH (needs a valid config)"; return; fi
  build_want
  local gitenv=() kv r list tmp fetch push want_url origins
  while IFS= read -r kv; do gitenv+=("$kv"); done < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' <<<"$want")
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/apply-agent-identity-git.XXXXXX") || die "cannot create a temporary directory"
  tmpdirs="$tmpdirs
$tmp"
  gitc init -q --bare "$tmp/r.git" 2>/dev/null || { say WRONG "git could not create a scratch repository in $tmp"; fix "check that git works and $tmp is writable"; return; }
  gitc -C "$tmp/r.git" remote add origin https://github.com/placeholder/placeholder.git 2>/dev/null
  list=$(printf '%s' "$cfg_repos" | tr ',' '\n')
  while IFS= read -r r; do
    local form
    for form in "https://github.com/$r.git" "git@github.com:$r.git"; do
      gitc -C "$tmp/r.git" remote set-url origin "$form" 2>/dev/null
      fetch=$(env -u GIT_CONFIG_PARAMETERS "${gitenv[@]}" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$tmp/r.git" remote get-url origin 2>&1)
      push=$(env -u GIT_CONFIG_PARAMETERS "${gitenv[@]}" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -C "$tmp/r.git" remote get-url --push origin 2>&1)
      want_url="git@github.com:$r.git"
      if [ "$fetch" = "$want_url" ] && [ "$push" = "$want_url" ]; then
        say OK "git: $form fetches and pushes as $want_url under the agent's env"
      else
        origins=$(gitc -C "$tmp/r.git" config --show-origin --get-regexp '^url\..*' 2>/dev/null | head -n 8)
        say WRONG "git: $form becomes $fetch (fetch) and $push (push) under the agent's env, not $want_url, so the agent could push over HTTPS as another account"
        fix "remove or change the url rewrite that wins, so it no longer touches https://github.com/ or git@github.com: (file, then key and value)
${origins:-no url.* line is set in any git config file; check includeIf and .git/config of the repository}"
      fi
    done
  done <<<"$list"
}

plan_settings() { # needs want, settings_text, rec_json
  local created
  merged=$(jq --argjson want "$want" '.env = ((.env // {}) + $want)' <<<"$settings_text")
  if [ "$rec_state" = ok ] && [ -e "$record" ]; then
    created=$(jq '.env_created // false' <<<"$rec_json")
  else
    created=$(jq 'has("env") | not' <<<"$settings_text")
  fi
  new_record=$(jq -n --argjson want "$want" --argjson rec "$rec_json" --argjson cur "$settings_text" --argjson created "$created" '
    ($cur.env // {}) as $env |
    {version: 1,
     env: ($want | to_entries
           | map(. as $e | select(($env | has($e.key) | not) or ($env[$e.key] != $e.value) or (($rec.env // {}) | has($e.key))))
           | from_entries),
     env_created: $created}')
  settings_same=0
  [ "$(jq -S . <<<"$settings_text")" = "$(jq -S . <<<"$merged")" ] && settings_same=1
  record_same=0
  if [ -e "$record" ]; then
    [ "$(jq -S . <<<"$new_record")" = "$(jq -S . "$record" 2>/dev/null)" ] && record_same=1
  elif [ "$(jq '.env | length' <<<"$new_record")" = 0 ]; then
    record_same=1
  fi
}

write_json() { # file, content: through a temporary file, mode of the old file kept
  local f=$1 content=$2 tmp
  mkdir -p "$(dirname "$f")"
  tmp=$(mktemp "$f.XXXXXX") || die "cannot create a temporary file beside $f"
  tmpfiles="$tmpfiles
$tmp"
  if [ -e "$f" ]; then cp -p "$f" "$tmp"; fi
  jq . <<<"$content" >"$tmp"
  WROTE_TMP=$tmp
}

changed_since_read() {
  local now
  if [ -e "$settings" ]; then now=$(cksum <"$settings"); else now=absent; fi
  [ "$now" != "$settings_sum" ]
}

do_apply() {
  plan_settings
  if [ "$settings_same" = 1 ] && [ "$record_same" = 1 ]; then
    echo "apply-agent-identity: $settings already carries the agent identity"
    return 0
  fi
  local rec_tmp="" set_tmp=""
  if [ "$settings_same" = 0 ]; then
    write_json "$settings" "$merged"; set_tmp=$WROTE_TMP
    # Someone may have saved the file since it was read; writing now would drop their change.
    if changed_since_read; then
      rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
      die "$settings changed while this ran; nothing was written, run it again"
    fi
  fi
  if [ "$record_same" = 0 ]; then
    write_json "$record" "$new_record"; rec_tmp=$WROTE_TMP
  fi
  # The record goes in first: if the run stops between the two, the next one still
  # knows which keys were meant to be this script's.
  if [ -n "$rec_tmp" ]; then mv "$rec_tmp" "$record" && drop_tmpfile "$rec_tmp"; fi
  if [ -n "$set_tmp" ]; then
    if [ -e "$settings" ]; then cp -p "$settings" "$settings.agent-identity-backup"; fi
    mv "$set_tmp" "$settings" && drop_tmpfile "$set_tmp"
    echo "apply-agent-identity: wrote $settings (previous copy: $settings.agent-identity-backup) and $record"
  else
    echo "apply-agent-identity: $settings already carried the keys; wrote $record"
  fi
  echo "apply-agent-identity: a running Claude Code session may pick the new environment up immediately; start a new Claude Code session to be sure."
  echo "apply-agent-identity: the guard's JARVIS_REQUIRE_AGENT_IDENTITY switch is not touched; only --require and --unrequire change it."
}

do_unapply() {
  snapshot_settings
  step 6
  if [ ! -e "$record" ]; then
    say OK "no record at $record: nothing to remove"
    return 0
  fi
  if [ "$rec_state" = bad ]; then
    say WRONG "$record is not a JSON object with an env object"
    fix "inspect $(q "$record") by hand; nothing was changed"
    return 1
  fi
  case $settings_state in
    bad) say WRONG "$settings is not a readable JSON object"; fix "repair $(q "$settings") by hand; nothing was changed"; return 1 ;;
  esac
  if ! jq -e '(.env // {}) | type == "object"' >/dev/null 2>&1 <<<"$settings_text"; then
    say WRONG "the env of $settings is not an object"; fix "make it an object by hand; nothing was changed"; return 1
  fi
  local lines status k cur recv conflicts=0 removed=0
  lines=$(jq -r --argjson rec "$rec_json" '
    (.env // {}) as $env | ($rec.env // {} | keys[]) as $k |
    if ($env | has($k) | not) then "absent\t" + $k
    elif $env[$k] == $rec.env[$k] then "remove\t" + $k
    else "changed\t" + $k end' <<<"$settings_text")
  while IFS=$'\t' read -r status k; do
    [ -n "$k" ] || continue
    case $status in
      remove) removed=$((removed + 1)) ;;
      absent) ;;
      changed)
        conflicts=$((conflicts + 1))
        cur=$(jq -c --arg k "$k" '.env[$k]' <<<"$settings_text")
        recv=$(jq -c --arg k "$k" '.env[$k]' <<<"$rec_json")
        say WRONG "CONFLICT: env.$k in $settings is $cur, but this script wrote $recv and someone changed it since"
        fix "restore the value or delete \"$k\" from the env block of $(q "$settings") by hand, then re-run --unapply" ;;
    esac
  done <<<"$lines"
  if [ "$conflicts" -gt 0 ]; then
    echo "apply-agent-identity: nothing was removed; settle the $conflicts conflict(s) above first"
    return 1
  fi
  local out set_tmp
  out=$(jq --argjson rec "$rec_json" '
    reduce (($rec.env // {}) | keys[]) as $k (.; if (.env // null) == null then . else del(.env[$k]) end)
    | if ($rec.env_created // false) and ((.env // null) == {}) then del(.env) else . end' <<<"$settings_text")
  if [ "$removed" -gt 0 ] || [ "$(jq -S . <<<"$out")" != "$(jq -S . <<<"$settings_text")" ]; then
    write_json "$settings" "$out"; set_tmp=$WROTE_TMP
    if changed_since_read; then
      rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
      die "$settings changed while this ran; nothing was written, run it again"
    fi
    if [ -e "$settings" ]; then cp -p "$settings" "$settings.agent-identity-backup"; fi
    mv "$set_tmp" "$settings" && drop_tmpfile "$set_tmp"
    echo "apply-agent-identity: removed $removed key(s) from the env of $settings (previous copy: $settings.agent-identity-backup)"
  else
    echo "apply-agent-identity: none of the recorded keys is in $settings"
  fi
  rm -f "$record"
  echo "apply-agent-identity: removed $record; a running Claude Code session may drop the identity immediately, and a new one does"
  return 0
}

# --- --codex: the policy block in config.toml, its gitconfig and its record -----------------------------

CODEX_START='# >>> jarvis agent-identity: written by apply-agent-identity.sh --codex; change it through that script'
CODEX_END='# <<< jarvis agent-identity'
TAB=$'\t'

# The byte-exact work on config.toml, in Python because bash cannot hold every byte and
# only Python 3.11+ has a TOML parser. Run as `python3 -I -c "$CODEX_PY" <op> args`; only
# `inspect` needs tomllib. Prints tab-separated findings, never a traceback.
IFS= read -r -d '' CODEX_PY <<'PY' || true
import hashlib, json, os, sys

START = "# >>> jarvis agent-identity:"


def read(path):
    with open(path, "rb") as fh:
        return fh.read()


def flat(text):
    return str(text).replace("\n", " ").replace("\t", " ")[:300]


def sha256(path):
    print(hashlib.sha256(read(path)).hexdigest())


def edit(config, out, old, new, prefix):
    # old "-": append prefix + new. new "-": remove old (and the prefix before it).
    # Both: replace old by new. Exit 3 unless old occurs exactly once.
    data = read(config)
    pre = prefix.encode("utf-8")
    if old == "-":
        data = data + pre + read(new)
    else:
        old_b = read(old)
        if data.count(old_b) != 1:
            sys.exit(3)
        i = data.index(old_b)
        if new == "-":
            cut = len(pre) if pre and data[:i].endswith(pre) else 0
            data = data[:i - cut] + data[i + len(old_b):]
        else:
            data = data[:i] + read(new) + data[i + len(old_b):]
    with open(out, "wb") as fh:
        fh.write(data)


def inspect(config, expected, block):
    data = read(config)
    text = data.decode("utf-8", "replace")
    print("MARKERS\t%d" % sum(1 for line in text.split("\n") if line.startswith(START)))
    if block != "-":
        b = read(block)
        print("BLOCK\t%d" % data.count(b))
        if data.count(b) == 1:
            rest = data[data.index(b) + len(b):].decode("utf-8", "replace").split("\n")
            for line in rest:
                t = line.strip()
                if t == "" or t.startswith("#"):
                    continue
                if t.startswith("["):
                    break
                print("TRAILING\t" + flat(t))
                break
    try:
        import tomllib
    except ImportError:
        print("NO_TOMLLIB")
        return
    try:
        conf = tomllib.loads(data.decode("utf-8"))
    except Exception as exc:
        print("PARSE_ERR\t" + flat(exc))
        return
    pol = conf.get("shell_environment_policy")
    if pol is None:
        print("POLICY\tabsent\t")
    elif expected != "-" and pol == {"set": json.loads(expected)}:
        print("POLICY\tequal\t")
    else:
        print("POLICY\tdiffers\t" + flat(json.dumps(pol, sort_keys=True)))
    profiles = conf.get("profiles")
    if isinstance(profiles, dict):
        for name in sorted(profiles):
            if isinstance(profiles[name], dict) and "shell_environment_policy" in profiles[name]:
                print("PROFILE\t" + flat(name))
    projects = conf.get("projects")
    if isinstance(projects, dict):
        for path in sorted(projects):
            if not (isinstance(projects[path], dict) and projects[path].get("trust_level") == "trusted"):
                continue
            print("TRUSTED\t" + flat(path))
            pc = os.path.join(path, ".codex", "config.toml")
            if not os.path.isfile(pc):
                continue
            try:
                sub = tomllib.loads(read(pc).decode("utf-8"))
            except Exception as exc:
                print("PROJECT_ERR\t%s\t%s" % (flat(pc), flat(exc)))
                continue
            if "shell_environment_policy" in sub:
                print("PROJECT\t%s\t%s" % (flat(pc), flat(json.dumps(sub["shell_environment_policy"], sort_keys=True))))
            sub_profiles = sub.get("profiles")
            if isinstance(sub_profiles, dict):
                for name in sorted(sub_profiles):
                    if isinstance(sub_profiles[name], dict) and "shell_environment_policy" in sub_profiles[name]:
                        print("PROJECT_PROFILE\t%s\t%d %s" % (flat(pc), 1 if sub.get("profile") == name else 0, flat(name)))


def main():
    op, args = sys.argv[1], sys.argv[2:]
    {"sha256": sha256, "edit": edit, "inspect": inspect}[op](*args)


main()
PY

pyrun() { local py=$1; shift; "$py" -I -c "$CODEX_PY" "$@"; }

# The python3 on PATH that has tomllib (3.11+), and any python3 at all. Sets py_toml, py_any.
find_python() {
  local p
  py_toml=""; py_any=""
  while IFS= read -r p; do
    [ -x "$p" ] || continue
    "$p" -I -c 'import sys' >/dev/null 2>&1 || continue
    [ -n "$py_any" ] || py_any=$p
    if "$p" -I -c 'import tomllib' >/dev/null 2>&1; then py_toml=$p; return 0; fi
  done < <(type -ap python3 python3.14 python3.13 python3.12 python3.11 2>/dev/null)
  return 0
}

gitcfg_value() { # a value for a gitconfig line, quoted only when it needs it
  case $1 in
    ""|*[!A-Za-z0-9_./+@:%,=~-]*) printf '"%s"' "$(printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g')" ;;
    *) printf '%s' "$1" ;;
  esac
}

# What a --codex run would write, from the config: cset (the env Codex gives every command,
# as JSON), cblock (the text appended to config.toml), cg_content (the gitconfig), both
# ending in a newline.
build_codex_want() {
  local xdg inner
  cset=$(jq -n --arg name "$cfg_codex_author_name" --arg email "$cfg_email" --arg key "$ckey_path" \
    --arg gh "$cfg_gh" --arg login "$cfg_login" --arg gc "$cg_file" '{
      GIT_AUTHOR_NAME: $name, GIT_COMMITTER_NAME: $name,
      GIT_AUTHOR_EMAIL: $email, GIT_COMMITTER_EMAIL: $email,
      GIT_SSH_COMMAND: ("ssh -F /dev/null -i " + $key + " -o IdentitiesOnly=yes"),
      GIT_CONFIG_GLOBAL: $gc, GH_CONFIG_DIR: $gh, JARVIS_AGENT_IDENTITY: $login,
      GH_TOKEN: "", GITHUB_TOKEN: "", GH_ENTERPRISE_TOKEN: "", GITHUB_ENTERPRISE_TOKEN: "", GH_HOST: "",
      GIT_TERMINAL_PROMPT: "0", GIT_ASKPASS: "/usr/bin/false", SSH_ASKPASS: "/usr/bin/false"}')
  inner=$(jq -r 'to_entries | map("\(.key) = \(.value | tojson)") | join(", ")' <<<"$cset")
  cblock=$(printf '%s\n[shell_environment_policy]\nset = { %s }\n%s\n' "$CODEX_START" "$inner" "$CODEX_END"; printf x)
  cblock=${cblock%x}
  xdg="${XDG_CONFIG_HOME:-$HOME/.config}/git/config"
  cg_content=$(printf '%s\n[include]\n\tpath = %s\n\tpath = %s\n[credential]\n\thelper =\n[url "git@github.com:"]\n\tinsteadOf = https://github.com/\n' \
    "# Written by apply-agent-identity.sh --codex: the global Git config of commands Codex runs. Change it through that script." \
    "$(gitcfg_value "$xdg")" "$(gitcfg_value "$HOME/.gitconfig")"; printf x)
  cg_content=${cg_content%x}
}

# Scratch files for a run: the gitconfig that would be written, the block, the old block.
codex_scratch() {
  [ -n "${codex_tmp:-}" ] && return 0
  codex_tmp=$(mktemp -d "${TMPDIR:-/tmp}/apply-agent-identity-codex.XXXXXX") || die "cannot create a temporary directory"
  tmpdirs="$tmpdirs
$codex_tmp"
}

codex_record_ok() { # JSON text -> 0 when it is a usable record
  jq -e 'type == "object" and (.set | type) == "object" and (.gitconfig | type) == "string"
    and (.gitconfig_sha256 | type) == "string" and (.block | type) == "string" and (.prefix | type) == "string"' >/dev/null 2>&1 <<<"$1"
}

snapshot_codex() {
  crec_state=absent; crec_json='{}'; crec_block=""; crec_prefix=""
  if [ -e "$cg_record" ] || [ -L "$cg_record" ]; then
    crec_json=$(cat "$cg_record" 2>/dev/null)
    if codex_record_ok "$crec_json"; then
      crec_state=ok
      # command substitution drops trailing newlines, which the block and the prefix end in
      crec_block=$(jq -j '.block' <<<"$crec_json"; printf x); crec_block=${crec_block%x}
      crec_prefix=$(jq -j '.prefix' <<<"$crec_json"; printf x); crec_prefix=${crec_prefix%x}
    else
      crec_state=bad; crec_json='{}'
    fi
  fi
}

chk_codex_config() {
  step 6
  cplan_cfg=none; cplan_git=none; cplan_rec=none; codex_pending=0
  codex_trusted=(); codex_def_ok=(); codex_def_miss=()
  snapshot_codex
  if [ ! -e "$codex_cfg" ]; then
    say MISSING "$codex_cfg does not exist"
    fix "mkdir -p $(q "$(dirname "$codex_cfg")") && : >>$(q "$codex_cfg")"
    return
  fi
  if [ ! -f "$codex_cfg" ] || [ ! -r "$codex_cfg" ]; then
    say WRONG "$codex_cfg is not a readable regular file"
    fix "chmod u+r $(q "$codex_cfg")   (or replace it with a plain file)"
    return
  fi
  find_python
  if [ -z "$py_toml" ]; then
    say MISSING "no python3 with tomllib on PATH, so $codex_cfg cannot be parsed (it needs Python 3.11+)"
    fix "install Python 3.11+"
    return
  fi
  codex_scratch
  local exp="-" blockf="-" out kind a b
  codex_trusted=()
  if [ "$crec_state" = ok ]; then
    exp=$(jq -c '.set' <<<"$crec_json")
    blockf="$codex_tmp/recorded.block"
    printf '%s' "$crec_block" >"$blockf"
  fi
  out=$(pyrun "$py_toml" inspect "$codex_cfg" "$exp" "$blockf" 2>&1) || out="PARSE_ERR${TAB}python failed: $(first_line "$out")"
  local i_markers=0 i_block=0 i_trailing="" i_policy=absent i_desc="" i_parse="" profiles=() projects=() perrs=() pprofiles=()
  codex_trusted=()
  while IFS=$'\t' read -r kind a b; do
    case $kind in
      MARKERS) i_markers=$a ;;
      BLOCK) i_block=$a ;;
      TRAILING) i_trailing=$a ;;
      PARSE_ERR) i_parse=$a ;;
      POLICY) i_policy=$a; i_desc=$b ;;
      PROFILE) profiles+=("$a") ;;
      PROJECT) projects+=("$a$TAB$b") ;;
      PROJECT_PROFILE) pprofiles+=("$a$TAB$b") ;;
      TRUSTED) codex_trusted+=("$a") ;;
      PROJECT_ERR) perrs+=("$a$TAB$b") ;;
    esac
  done <<<"$out"
  local bad_before=$problems
  if [ -n "$i_parse" ]; then
    say WRONG "$codex_cfg does not parse as TOML: $i_parse"
    fix "repair $(q "$codex_cfg") by hand (Codex cannot read it either); nothing was changed"
    return
  fi
  say OK "$codex_cfg parses as TOML"
  for a in ${profiles[@]+"${profiles[@]}"}; do
    say WRONG "profile \"$a\" in $codex_cfg sets shell_environment_policy; Codex would use it instead of the agent identity's whenever that profile is chosen"
    fix "remove [profiles.$a.shell_environment_policy] from $(q "$codex_cfg") (this script does not merge policies)"
  done
  for a in ${projects[@]+"${projects[@]}"}; do
    kind=${a%%"$TAB"*}
    say WRONG "the trusted project config $kind sets shell_environment_policy; Codex would apply it over the agent identity's in that project"
    fix "remove shell_environment_policy from $(q "$kind"), or stop trusting that project in $(q "$codex_cfg")"
  done
  for a in ${pprofiles[@]+"${pprofiles[@]}"}; do
    kind=${a%%"$TAB"*}; b=${a#*"$TAB"}
    say WRONG "the trusted project config $kind defines profile \"${b#* }\" with a shell_environment_policy$([ "${b%% *}" = 1 ] && echo ", and selects it with profile = \"${b#* }\""); Codex would use it instead of the agent identity's in that project"
    fix "remove [profiles.${b#* }.shell_environment_policy] from $(q "$kind"), or stop trusting that project in $(q "$codex_cfg")"
  done
  for a in ${perrs[@]+"${perrs[@]}"}; do
    say WARN "the trusted project config ${a%%"$TAB"*} does not parse (${a#*"$TAB"}), so whether it sets shell_environment_policy was not checked"
    fix "repair $(q "${a%%"$TAB"*}") by hand"
  done
  if [ "$crec_state" = bad ]; then
    say WRONG "$cg_record is not a record this script wrote (a JSON object with set, gitconfig, gitconfig_sha256, block and prefix)"
    fix "inspect $(q "$cg_record"); if its block is not in $(q "$codex_cfg") you can delete it, then re-run"
    return
  fi
  # the block and the table
  local cfg_state=append    # append | same | pending-none
  if [ "$crec_state" = absent ]; then
    if [ "$i_markers" != 0 ]; then
      say WRONG "CONFLICT: $codex_cfg holds a jarvis agent-identity block, but there is no record of this script writing it at $cg_record"
      fix "remove that block from $(q "$codex_cfg") by hand (from the '# >>> jarvis agent-identity' line to the '# <<<' line), then re-run"
    elif [ "$i_policy" != absent ]; then
      say WRONG "CONFLICT: $codex_cfg already sets shell_environment_policy ($i_desc), which this script did not write; it is never overwritten"
      fix "merge by hand or remove it, then re-run: this script needs shell_environment_policy.set to carry the agent identity's variables (docs/agent-identity.md, in its Codex part, lists them)"
    else
      say OK "$codex_cfg has no shell_environment_policy: the block can be appended"
    fi
  else
    if [ "$i_markers" = 0 ] && [ "$i_policy" = absent ]; then
      codex_pending=1
      if [ "$run_mode" = check ]; then
        say MISSING "the record at $cg_record lists a block that is no longer in $codex_cfg, so Codex runs without the agent identity"
        fix "bash $self --codex"
      else
        codex_def_ok+=("the record lists a block that is not in $codex_cfg: a real run appends it again")
        codex_def_miss+=("the record at $cg_record lists a block that is no longer in $codex_cfg, and this run writes nothing because of the problems above, so Codex runs without the agent identity")
      fi
    elif [ "$i_markers" = 0 ]; then
      say WRONG "CONFLICT: $codex_cfg sets shell_environment_policy ($i_desc), which this script did not write; the record at $cg_record lists a block that is no longer in the file"
      fix "remove that table from $(q "$codex_cfg") (or delete the record if the identity is no longer wanted), then re-run"
    elif [ "$i_markers" != 1 ]; then
      say WRONG "$codex_cfg holds $i_markers jarvis agent-identity blocks; this script wrote one"
      fix "remove all but the one the record describes: jq -j .block $(q "$cg_record")"
    elif [ "$i_block" != 1 ]; then
      say WRONG "the jarvis agent-identity block in $codex_cfg is not what this script wrote (edited since)"
      fix "restore it: jq -j .block $(q "$cg_record") shows the exact text; or remove the block by hand and delete $(q "$cg_record"), then re-run"
    elif [ -n "$i_trailing" ]; then
      say WRONG "a key follows the block's end marker in $codex_cfg (\"$i_trailing\"), so it belongs to our shell_environment_policy table"
      fix "move that line above the '# >>> jarvis agent-identity' line, or under its own [table], in $(q "$codex_cfg")"
    elif [ "$i_policy" != equal ]; then
      say WRONG "shell_environment_policy in $codex_cfg is not what this script wrote: $i_desc"
      fix "restore the block: jq -j .block $(q "$cg_record") shows the exact text"
    else
      say OK "the block in $codex_cfg is what this script wrote, and shell_environment_policy equals the record"
      cfg_state=same
    fi
  fi
  # the gitconfig
  if [ "$crec_state" = ok ]; then
    local recg recsha
    recg=$(jq -r '.gitconfig' <<<"$crec_json"); recsha=$(jq -r '.gitconfig_sha256' <<<"$crec_json")
    if [ "$recg" != "$cg_file" ]; then
      say WRONG "the record names the gitconfig $recg, but this run would use $cg_file (CODEX_HOME differs)"
      fix "run it with the same CODEX_HOME as the apply, or --unapply --codex there first"
    elif [ -e "$cg_file" ] || [ -L "$cg_file" ]; then
      if [ "$(pyrun "$py_toml" sha256 "$cg_file" 2>/dev/null)" = "$recsha" ]; then
        say OK "$cg_file is what this script wrote (sha256 matches the record)"
      else
        say WRONG "CONFLICT: $cg_file was changed since this script wrote it (sha256 differs from the record)"
        fix "restore it, or move it away and re-run; this script does not overwrite a gitconfig it did not write"
      fi
    elif [ "$run_mode" = check ]; then
      say MISSING "$cg_file is missing although the record exists: the policy's GIT_CONFIG_GLOBAL points at nothing, and git would fall back to the operator's credential helper and HTTPS"
      fix "bash $self --codex"
    else
      codex_def_ok+=("$cg_file is not there: a real run writes it again")
      codex_def_miss+=("$cg_file is missing although the record exists, and this run writes nothing because of the problems above, so the policy's GIT_CONFIG_GLOBAL points at nothing")
    fi
  elif [ -e "$cg_file" ] || [ -L "$cg_file" ]; then
    say WRONG "CONFLICT: $cg_file exists, but there is no record of this script writing it"
    fix "move it away if it is a stale copy, then re-run"
  fi
  if [ "$cfg_ready" != 1 ]; then
    say SKIP "the block and the gitconfig this script would write (need a valid config)"; return
  fi
  [ "$problems" = "$bad_before" ] || return 0
  # what a run would change
  build_codex_want
  printf '%s' "$cg_content" >"$codex_tmp/want.gitconfig"
  cwant_sha=$(pyrun "$py_toml" sha256 "$codex_tmp/want.gitconfig")
  printf '%s' "$cblock" >"$codex_tmp/want.block"
  local k
  if [ -s "$codex_cfg" ] && [ "$(tail -c 1 "$codex_cfg" | od -An -tx1 | tr -d ' \n')" != 0a ]; then k=$'\n\n'
  elif [ -s "$codex_cfg" ]; then k=$'\n'
  else k=""; fi
  if [ "$crec_state" = ok ]; then cprefix=$crec_prefix; else cprefix=$k; fi
  if [ "$cfg_state" = same ]; then
    [ "$crec_block" = "$cblock" ] || cplan_cfg=replace
  else
    cplan_cfg=append
    [ "$crec_state" = ok ] && cprefix=$k
  fi
  cplan_git=write
  if [ -f "$cg_file" ] && [ "$(pyrun "$py_toml" sha256 "$cg_file")" = "$cwant_sha" ]; then cplan_git=none; fi
  cnew_record=$(jq -n --argjson set "$cset" --arg gc "$cg_file" --arg sha "$cwant_sha" --arg block "$cblock" \
    --arg prefix "$cprefix" --arg cfg "$codex_cfg" \
    '{version: 1, set: $set, gitconfig: $gc, gitconfig_sha256: $sha, block: $block, prefix: $prefix, config: $cfg}')
  if [ "$crec_state" = ok ] && [ "$(jq -S . <<<"$cnew_record")" = "$(jq -S . <<<"$crec_json")" ]; then cplan_rec=none; else cplan_rec=write; fi
  local n=0
  [ "$cplan_cfg" = none ] || n=$((n + 1))
  [ "$cplan_git" = none ] || n=$((n + 1))
  [ "$cplan_rec" = none ] || n=$((n + 1))
  say OK "Codex config: $n file(s) to write ($cplan_cfg config.toml block, $cplan_git gitconfig, $cplan_rec record), the rest already in place"
}

# "A real run writes it again" is only true when every other check passes; if one does not, the
# plain run writes nothing and the state stays as it is, so it is reported as MISSING instead.
flush_codex_deferred() {
  local i=0 others=$problems
  step 6
  while [ "$i" -lt "${#codex_def_ok[@]}" ]; do
    if [ "$others" = 0 ]; then
      say OK "${codex_def_ok[$i]}"
    else
      say MISSING "${codex_def_miss[$i]}"
      fix "bash $self --codex"
    fi
    i=$((i + 1))
  done
  codex_def_ok=(); codex_def_miss=()
}

# Under the env Codex would give a command (GIT_CONFIG_GLOBAL and GIT_SSH_COMMAND from the
# policy, and no GIT_CONFIG_COUNT, which Codex strips), what does git do with each
# configured repository's HTTPS and SSH remotes, and what is the last credential.helper?
chk_codex_git() {
  step 6
  if [ "$cfg_ready" != 1 ]; then say SKIP "the agent's git under Codex's env (needs a valid config)"; return; fi
  codex_scratch
  build_codex_want
  printf '%s' "$cg_content" >"$codex_tmp/git.gitconfig"
  local gitenv=("GIT_CONFIG_GLOBAL=$codex_tmp/git.gitconfig") kv
  while IFS= read -r kv; do gitenv+=("$kv"); done < <(jq -r 'to_entries[] | select(.key | IN("GIT_SSH_COMMAND", "GIT_TERMINAL_PROMPT", "GIT_ASKPASS", "SSH_ASKPASS")) | "\(.key)=\(.value)"' <<<"$cset")
  agent_git() { env -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT "${gitenv[@]}" env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git "$@"; }
  local r list fetch push want_url origins form helper
  gitc init -q --bare "$codex_tmp/r.git" 2>/dev/null || { say WRONG "git could not create a scratch repository in $codex_tmp"; fix "check that git works and $codex_tmp is writable"; return; }
  gitc -C "$codex_tmp/r.git" remote add origin https://github.com/placeholder/placeholder.git 2>/dev/null
  list=$(printf '%s' "$cfg_repos" | tr ',' '\n')
  while IFS= read -r r; do
    for form in "https://github.com/$r.git" "git@github.com:$r.git"; do
      gitc -C "$codex_tmp/r.git" remote set-url origin "$form" 2>/dev/null
      fetch=$(agent_git -C "$codex_tmp/r.git" remote get-url origin 2>&1)
      push=$(agent_git -C "$codex_tmp/r.git" remote get-url --push origin 2>&1)
      want_url="git@github.com:$r.git"
      if [ "$fetch" = "$want_url" ] && [ "$push" = "$want_url" ]; then
        say OK "git: $form fetches and pushes as $want_url under Codex's env"
      else
        origins=$(agent_git -C "$codex_tmp/r.git" config --show-origin --get-regexp '^url\..*' 2>/dev/null | head -n 8)
        say WRONG "git: $form becomes $fetch (fetch) and $push (push) under Codex's env, not $want_url, so Codex could push over HTTPS as another account"
        fix "remove or change the url rewrite that wins (for example a pushInsteadOf back to HTTPS in your ~/.gitconfig), so it no longer touches https://github.com/ or git@github.com: (file, then key and value)
${origins:-no url.* line is set in any git config file; check includeIf and .git/config of the repository}"
      fi
    done
  done <<<"$list"
  helper=$(agent_git -C "$codex_tmp/r.git" config --get-all credential.helper 2>/dev/null | tail -n 1)
  if [ "$(agent_git -C "$codex_tmp/r.git" config --get-all credential.helper 2>/dev/null | grep -c '')" = 0 ] || [ -n "$helper" ]; then
    origins=$(agent_git -C "$codex_tmp/r.git" config --show-origin --get-all credential.helper 2>/dev/null | head -n 8)
    say WRONG "git: the last credential.helper under Codex's env is \"$helper\", not the empty reset, so a helper (the operator's) could answer for github.com"
    fix "find what sets it after the agent identity's gitconfig and remove it:
${origins:-no credential.helper line is set}"
  else
    say OK "git: the last credential.helper under Codex's env is the empty reset, so the operator's helper is never asked"
  fi
  # With no helper left and no prompt, asking for github.com credentials over HTTPS must fail.
  if printf 'protocol=https\nhost=github.com\n\n' | agent_git -C "$codex_tmp/r.git" credential fill >/dev/null 2>&1; then
    say WRONG "git: under Codex's env asking for HTTPS credentials for github.com succeeds, so a push over HTTPS would use someone's account"
    fix "find the credential helper or askpass that answers: run it under the policy's env (GIT_CONFIG_GLOBAL=$(q "$cg_file") GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false git credential fill) and look at git config --show-origin --get-all credential.helper"
  else
    say OK "git: under Codex's env asking for HTTPS credentials for github.com fails without a prompt, so Codex cannot push over HTTPS"
  fi
  # A repository's own config, or an includeIf, is read after the agent identity's gitconfig and
  # Codex cannot override it (it strips GIT_CONFIG_COUNT). Check the projects it trusts.
  local pdir
  for pdir in ${codex_trusted[@]+"${codex_trusted[@]}"}; do
    [ -d "$pdir" ] || continue
    [ "$(gitc -C "$pdir" rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || continue
    chk_codex_project_git "$pdir"
  done
}

# The push URL git derives for a remote whose url is <form>, from the url.*.pushInsteadOf and
# url.*.insteadOf rules the repository sees under the agent's env: the longest matching
# pushInsteadOf prefix, else the longest insteadOf one, else the form itself. (git remote get-url
# --push needs a remote that is in a config file, and cannot be given one on the command line.)
codex_push_url() { # repo form
  local p=$1 form=$2 line key val base best_push="" best_len=-1 best_f="" best_flen=-1
  # -z: "key<newline>value" ends in NUL, so a subsection name with a space in it stays whole
  while IFS= read -r -d '' line; do
    case $line in
      *$'\n'*) key=${line%%$'\n'*}; val=${line#*$'\n'} ;;
      *) key=$line; val="" ;;
    esac
    case $key in
      url.*.pushinsteadof) base=${key#url.}; base=${base%.pushinsteadof}
        case $form in "$val"*) [ "${#val}" -gt "$best_len" ] && { best_len=${#val}; best_push="$base${form#"$val"}"; } ;; esac ;;
      url.*.insteadof) base=${key#url.}; base=${base%.insteadof}
        case $form in "$val"*) [ "${#val}" -gt "$best_flen" ] && { best_flen=${#val}; best_f="$base${form#"$val"}"; } ;; esac ;;
    esac
  done < <(agent_git -C "$p" config -z --get-regexp '^url\..*\.(pushinsteadof|insteadof)$' 2>/dev/null)
  if [ "$best_len" -ge 0 ]; then printf '%s' "$best_push"
  elif [ "$best_flen" -ge 0 ]; then printf '%s' "$best_f"
  else printf '%s' "$form"; fi
}

# Sets gh_verdict for one remote URL, by its host (github.com in any case), not by a substring:
#   skip  not GitHub (another host, a local path, file://, a URL that merely mentions github.com)
#   ok    GitHub over SSH as the user git, on the default port: git@github.com:<path>,
#         ssh://git@github.com/<path>, ssh://git@github.com:22/<path>
#   bad   GitHub any other way (https://, http://, another user, another port, git://)
# The forms are scheme://[user@]host[:port]/path and scp-like [user@]host:path, whose first colon
# has no slash before it; anything else is a local path.
github_verdict() { # url
  local u=$1 scheme rest auth user hostport host port before ghh='[Gg][Ii][Tt][Hh][Uu][Bb].[Cc][Oo][Mm]'
  gh_verdict=skip
  scheme=${u%%://*}
  if [ "$scheme" != "$u" ]; then
    case $scheme in ''|*[!A-Za-z0-9+.-]*|[!A-Za-z]*) return 0 ;; esac
    rest=${u#*://}; auth=${rest%%/*}
    case $auth in *@*) user=${auth%@*}; hostport=${auth##*@} ;; *) user=""; hostport=$auth ;; esac
    case $hostport in \[*) return 0 ;; esac
    host=${hostport%%:*}; port=""
    case $hostport in *:*) port=${hostport#*:} ;; esac
    case $host in $ghh) ;; *) return 0 ;; esac
    gh_verdict=bad
    case $scheme in
      [Ss][Ss][Hh]) if [ "$user" = git ] && { [ -z "$port" ] || [ "$port" = 22 ]; }; then gh_verdict=ok; fi ;;
    esac
    return 0
  fi
  before=${u%%:*}
  [ "$before" != "$u" ] || return 0
  case $before in */*) return 0 ;; esac
  case $before in *@*) user=${before%@*}; host=${before##*@} ;; *) user=""; host=$before ;; esac
  case $host in $ghh) ;; *) return 0 ;; esac
  gh_verdict=bad
  [ "$user" = git ] && gh_verdict=ok
  return 0
}

# The same resolution and last-helper checks, inside one trusted project's repository.
chk_codex_project_git() { # path
  local p=$1 r list form fetch push want_url origins helper n bad=0
  list=$(printf '%s' "$cfg_repos" | tr ',' '\n')
  while IFS= read -r r; do
    for form in "https://github.com/$r.git" "git@github.com:$r.git"; do
      want_url="git@github.com:$r.git"
      fetch=$(agent_git -C "$p" ls-remote --get-url "$form" 2>&1)
      push=$(codex_push_url "$p" "$form")
      if [ "$fetch" != "$want_url" ] || [ "$push" != "$want_url" ]; then
        bad=1
        origins=$(agent_git -C "$p" config --show-origin --get-regexp '^url\..*' 2>/dev/null | head -n 8)
        say WRONG "git: in the trusted project $p, $form becomes $fetch (fetch) and $push (push) under Codex's env, not $want_url: the repository's own config (or an includeIf) is read after the agent identity's gitconfig and Codex cannot override it"
        fix "remove or change the url rewrite that wins in that repository (file, then key and value):
${origins:-no url.* line is set in any git config file; check includeIf}"
      fi
    done
  done <<<"$list"
  n=$(agent_git -C "$p" config --get-all credential.helper 2>/dev/null | grep -c '')
  helper=$(agent_git -C "$p" config --get-all credential.helper 2>/dev/null | tail -n 1)
  if [ "$n" = 0 ] || [ -n "$helper" ]; then
    bad=1
    origins=$(agent_git -C "$p" config --show-origin --get-all credential.helper 2>/dev/null | head -n 8)
    say WRONG "git: in the trusted project $p, the last credential.helper under Codex's env is \"$helper\", not the empty reset: the repository's own config (or an includeIf) adds a helper after the agent identity's gitconfig"
    fix "remove that credential.helper from the repository's config (file, then key and value):
${origins:-no credential.helper line is set}"
  fi
  # The repository's own remotes, as git resolves them (a pushurl is not rewritten by pushInsteadOf).
  # Every fetch and push URL of a remote counts. A URL is GitHub's by its host, not by a substring,
  # and a GitHub URL must be SSH as the user git (the key this identity sets): see github_verdict.
  local name line u urls badu fo frc po prc err
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    fo=$(agent_git -C "$p" remote get-url --all "$name" 2>&1); frc=$?
    po=$(agent_git -C "$p" remote get-url --push --all "$name" 2>&1); prc=$?
    if [ "$frc" != 0 ] || [ "$prc" != 0 ]; then
      err=""
      [ "$frc" = 0 ] || err="git remote get-url --all $name failed ($(printf '%s' "$fo" | tr '\n' ' '))"
      [ "$prc" = 0 ] || err="${err:+$err; }git remote get-url --push --all $name failed ($(printf '%s' "$po" | tr '\n' ' '))"
      bad=1
      say WRONG "git: in the trusted project $p, the URLs of the remote $name could not be read under Codex's env, so they were not checked: $err"
      fix "make git able to read that remote in the repository: run git -C $(q "$p") remote get-url --all $name under the policy env and fix what it reports"
      continue
    fi
    urls=$(printf '%s\n' "$fo" | sed 's/^/fetch /'; printf '%s\n' "$po" | sed 's/^/push /')
    badu=""
    while IFS= read -r line; do
      u=${line#* }
      github_verdict "$u"
      [ "$gh_verdict" = bad ] || continue
      badu="${badu:+$badu, }$u (${line%% *})"
    done <<<"$urls"
    [ -n "$badu" ] || continue
    bad=1
    origins=$(agent_git -C "$p" config --show-origin --get-regexp "^(remote\\.$name\\.(url|pushurl)|url\\..*)" 2>/dev/null | head -n 8)
    say WRONG "git: in the trusted project $p, the remote $name has github.com URLs that are not SSH as the user git under Codex's env: $badu; every github.com URL of a remote, fetch and push, must be git@github.com:<path>, ssh://git@github.com/<path> or ssh://git@github.com:22/<path>"
    fix "change the remote's url or pushurl, or the rule that rewrites it, in that repository (file, then key and value):
${origins:-no remote or url.* line was found}"
  done < <(agent_git -C "$p" remote 2>/dev/null)
  # What the helper list above cannot show: a URL-specific helper such as credential.https://github.com.helper.
  if printf 'protocol=https\nhost=github.com\n\n' | agent_git -C "$p" credential fill >/dev/null 2>&1; then
    bad=1
    origins=$(agent_git -C "$p" config --show-origin --get-regexp '^credential\.' 2>/dev/null | head -n 8)
    say WRONG "git: in the trusted project $p, asking for HTTPS credentials for github.com succeeds under Codex's env, so a push over HTTPS would use someone's account (a credential.<url>.helper in the repository's config, for one)"
    fix "remove the credential helper that answers from that repository's config (file, then key and value):
${origins:-no credential.* line was found; run git credential fill there under the policy env}"
  fi
  if [ "$bad" = 0 ]; then
    say OK "git: in the trusted project $p, both forms of each configured repository resolve to SSH, its remotes use SSH, the last credential.helper is the empty reset, and asking for HTTPS credentials fails"
  fi
}

sum_of() { if [ -e "$1" ]; then cksum <"$1"; else echo absent; fi; }
changed_since_read_codex() { [ "$(sum_of "$codex_cfg")" != "$ccfg_sum" ]; }

do_apply_codex() {
  if [ "$cplan_cfg" = none ] && [ "$cplan_git" = none ] && [ "$cplan_rec" = none ]; then
    echo "apply-agent-identity: $codex_cfg already carries the agent identity"
    return 0
  fi
  local tmp_rec="" tmp_git="" tmp_cfg="" old new
  if [ "$cplan_cfg" != none ]; then
    tmp_cfg=$(mktemp "$codex_cfg.XXXXXX") || die "cannot create a temporary file beside $codex_cfg"
    tmpfiles="$tmpfiles
$tmp_cfg"
    cp -p "$codex_cfg" "$tmp_cfg"
    old="-"
    if [ "$cplan_cfg" = replace ]; then old="$codex_tmp/recorded.block"; fi
    pyrun "$py_toml" edit "$codex_cfg" "$tmp_cfg" "$old" "$codex_tmp/want.block" "$cprefix" || die "could not prepare the new $codex_cfg; nothing was written"
    # Someone may have saved the file since it was read; writing now would drop their change.
    if changed_since_read_codex; then
      die "$codex_cfg changed while this ran; nothing was written, run it again"
    fi
  fi
  if [ "$cplan_rec" != none ]; then
    mkdir -p "$codex_home"
    tmp_rec=$(mktemp "$cg_record.XXXXXX") || die "cannot create a temporary file beside $cg_record"
    tmpfiles="$tmpfiles
$tmp_rec"
    jq . <<<"$cnew_record" >"$tmp_rec"
    chmod 600 "$tmp_rec"
  fi
  if [ "$cplan_git" != none ]; then
    mkdir -p "$codex_home"
    tmp_git=$(mktemp "$cg_file.XXXXXX") || die "cannot create a temporary file beside $cg_file"
    tmpfiles="$tmpfiles
$tmp_git"
    printf '%s' "$cg_content" >"$tmp_git"
    chmod 600 "$tmp_git"
  fi
  # The record goes in first, then the gitconfig, and config.toml last: it is what makes
  # Codex use them, and a run that stops earlier leaves nothing half-applied.
  if [ -n "$tmp_rec" ]; then mv "$tmp_rec" "$cg_record" && drop_tmpfile "$tmp_rec"; fi
  if [ -n "$tmp_git" ]; then mv "$tmp_git" "$cg_file" && drop_tmpfile "$tmp_git"; fi
  if [ -n "$tmp_cfg" ]; then
    cp -p "$codex_cfg" "$codex_cfg.agent-identity-backup"
    mv "$tmp_cfg" "$codex_cfg" && drop_tmpfile "$tmp_cfg"
    echo "apply-agent-identity: wrote the block to $codex_cfg (previous copy: $codex_cfg.agent-identity-backup), $cg_file and $cg_record"
  else
    echo "apply-agent-identity: $codex_cfg already carried the block; wrote $cg_file and $cg_record as needed"
  fi
  echo "apply-agent-identity: restart Codex to pick the policy up; a running session keeps the old environment."
  echo "apply-agent-identity: the guard's JARVIS_REQUIRE_AGENT_IDENTITY switch is not touched; only --require and --unrequire change it."
}

do_unapply_codex() {
  step 6
  ccfg_sum=$(sum_of "$codex_cfg")
  snapshot_codex
  if [ "$crec_state" = absent ]; then
    say OK "no record at $cg_record: nothing to remove"
    return 0
  fi
  if [ "$crec_state" = bad ]; then
    say WRONG "$cg_record is not a record this script wrote"
    fix "inspect $(q "$cg_record") by hand; nothing was changed"
    return 1
  fi
  find_python
  local py=${py_toml:-$py_any}
  if [ -z "$py" ]; then
    say MISSING "no python3 on PATH, which removing the block from $codex_cfg needs"
    fix "install Python 3"
    return 1
  fi
  codex_scratch
  local blockf="$codex_tmp/recorded.block" out kind a b markers=0 nblock=0 trailing="" tmp_cfg="" recg recsha
  printf '%s' "$crec_block" >"$blockf"
  recg=$(jq -r '.gitconfig' <<<"$crec_json"); recsha=$(jq -r '.gitconfig_sha256' <<<"$crec_json")
  if [ -f "$codex_cfg" ]; then
    out=$(pyrun "$py" inspect "$codex_cfg" "-" "$blockf" 2>&1)
    while IFS=$'\t' read -r kind a b; do
      case $kind in MARKERS) markers=$a ;; BLOCK) nblock=$a ;; TRAILING) trailing=$a ;; esac
    done <<<"$out"
  fi
  if [ "$markers" != 0 ] && { [ "$nblock" != 1 ] || [ "$markers" != 1 ]; }; then
    say WRONG "the jarvis agent-identity block in $codex_cfg is not byte-identical to what this script wrote (edited, or more than one)"
    fix "restore it (jq -j .block $(q "$cg_record") shows the exact text) or remove the block by hand and delete $(q "$cg_record"); nothing was changed"
    return 1
  fi
  if [ "$markers" = 1 ] && [ -n "$trailing" ]; then
    say WRONG "a key follows the block's end marker in $codex_cfg (\"$trailing\"); removing the block would move it into another table"
    fix "move that line out from under the block, then re-run --unapply --codex; nothing was changed"
    return 1
  fi
  if [ "$markers" = 1 ]; then
    tmp_cfg=$(mktemp "$codex_cfg.XXXXXX") || die "cannot create a temporary file beside $codex_cfg"
    tmpfiles="$tmpfiles
$tmp_cfg"
    cp -p "$codex_cfg" "$tmp_cfg"
    pyrun "$py" edit "$codex_cfg" "$tmp_cfg" "$blockf" "-" "$crec_prefix" || die "could not prepare the new $codex_cfg; nothing was written"
    if changed_since_read_codex; then
      die "$codex_cfg changed while this ran; nothing was written, run it again"
    fi
    cp -p "$codex_cfg" "$codex_cfg.agent-identity-backup"
    mv "$tmp_cfg" "$codex_cfg" && drop_tmpfile "$tmp_cfg"
    echo "apply-agent-identity: removed the block from $codex_cfg (previous copy: $codex_cfg.agent-identity-backup)"
  else
    echo "apply-agent-identity: the block is not in $codex_cfg"
  fi
  if [ -e "$recg" ] || [ -L "$recg" ]; then
    if [ -f "$recg" ] && [ "$(pyrun "$py" sha256 "$recg")" = "$recsha" ]; then
      rm -f "$recg"
      echo "apply-agent-identity: removed $recg"
    else
      say WARN "$recg was changed since this script wrote it, so it was left in place; nothing refers to it any more"
      fix "delete it by hand if you do not need it: rm -- $(q "$recg")"
    fi
  fi
  rm -f "$cg_record"
  echo "apply-agent-identity: removed $cg_record; a new Codex session drops the identity"
  return 0
}

# --- --agy: the wrapper script and its record -----------------------------------------------------------

file_sha256() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{print $1}'
  else python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"
  fi
}

agy_scratch() {
  [ -n "${agy_tmp:-}" ] && return 0
  agy_tmp=$(mktemp -d "${TMPDIR:-/tmp}/apply-agent-identity-agy.XXXXXX") || die "cannot create a temporary directory"
  tmpdirs="$tmpdirs
$agy_tmp"
}

build_agy_want() {
  awant=$(jq -n --arg name "$cfg_agy_author_name" --arg email "$cfg_email" --arg key "$akey_path" \
    --arg gh "$cfg_gh" --arg login "$cfg_login" '{
      GIT_AUTHOR_NAME: $name, GIT_COMMITTER_NAME: $name,
      GIT_AUTHOR_EMAIL: $email, GIT_COMMITTER_EMAIL: $email,
      GIT_SSH_COMMAND: ("ssh -F /dev/null -i " + $key + " -o IdentitiesOnly=yes"),
      GH_CONFIG_DIR: $gh, JARVIS_AGENT_IDENTITY: $login,
      GIT_CONFIG_COUNT: "2",
      GIT_CONFIG_KEY_0: "url.git@github.com:.insteadOf", GIT_CONFIG_VALUE_0: "https://github.com/",
      GIT_CONFIG_KEY_1: "credential.helper", GIT_CONFIG_VALUE_1: "",
      GIT_TERMINAL_PROMPT: "0", GIT_ASKPASS: "/usr/bin/false", SSH_ASKPASS: "/usr/bin/false"}')
  local ssh_cmd="ssh -F /dev/null -i $akey_path -o IdentitiesOnly=yes"
  local agy_cfg_line
  if [ "$agy_home" != "$HOME/.gemini/config" ]; then
    agy_cfg_line="export AGY_CONFIG_DIR=$(shq "$agy_home")"
  else
    agy_cfg_line="unset AGY_CONFIG_DIR"
  fi
  awrapper_content=$(cat <<WRAP_HEAD
#!/bin/bash -p
# Managed by Jarvis apply-agent-identity.sh --agy; change it through that script.
set -u

if [ -n "\${JARVIS_AGY_WRAPPED:-}" ]; then
  printf 'agy wrapper: recursive invocation detected (JARVIS_AGY_WRAPPED is already set)\\n' >&2
  exit 126
fi

is_managed_wrapper() {
  local _l1="" _l2=""
  { IFS= read -r -n 128 _l1; IFS= read -r -n 128 _l2; } < "\$1" 2>/dev/null || true
  if [[ "\$_l2" == '# Managed by Jarvis apply-agent-identity.sh --agy'* ]]; then return 0; fi
  return 1
}

real_agy=""
IFS=':' read -r -a path_dirs <<< "\${PATH:-}"
for d in \${path_dirs[@]+"\${path_dirs[@]}"}; do
  [ -n "\$d" ] || continue
  cand="\$d/agy"
  [ -x "\$cand" ] && [ ! -d "\$cand" ] || continue
  if is_managed_wrapper "\$cand"; then continue; fi
  real_agy="\$cand"
  break
done
if [ -z "\$real_agy" ] && [ -x "\$HOME/.local/bin/agy" ] && [ ! -d "\$HOME/.local/bin/agy" ] && ! is_managed_wrapper "\$HOME/.local/bin/agy"; then
  real_agy="\$HOME/.local/bin/agy"
fi
if [ -z "\$real_agy" ]; then
  printf 'agy wrapper: could not find the real agy binary on PATH or at %s\\n' "\$HOME/.local/bin/agy" >&2
  exit 127
fi

unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST GIT_CONFIG_PARAMETERS
unset GIT_CONFIG_COUNT GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE
for _v in \$(compgen -v GIT_CONFIG_KEY_ 2>/dev/null || true) \$(compgen -v GIT_CONFIG_VALUE_ 2>/dev/null || true); do
  unset "\$_v"
done
unset _v

export GIT_AUTHOR_NAME=$(shq "$cfg_agy_author_name")
export GIT_COMMITTER_NAME=$(shq "$cfg_agy_author_name")
export GIT_AUTHOR_EMAIL=$(shq "$cfg_email")
export GIT_COMMITTER_EMAIL=$(shq "$cfg_email")
export GIT_SSH_COMMAND=$(shq "$ssh_cmd")
export GH_CONFIG_DIR=$(shq "$cfg_gh")
export JARVIS_AGENT_IDENTITY=$(shq "$cfg_login")
export GIT_CONFIG_COUNT='2'
export GIT_CONFIG_KEY_0='url.git@github.com:.insteadOf'
export GIT_CONFIG_VALUE_0='https://github.com/'
export GIT_CONFIG_KEY_1='credential.helper'
export GIT_CONFIG_VALUE_1=''
export GIT_TERMINAL_PROMPT='0'
export GIT_ASKPASS='/usr/bin/false'
export SSH_ASKPASS='/usr/bin/false'
${agy_cfg_line}
export JARVIS_AGY_WRAPPED='1'

exec "\$real_agy" "\$@"
WRAP_HEAD
  printf x)
  awrapper_content=${awrapper_content%x}
}

agy_record_ok() { # JSON text -> 0 when it is a usable record
  jq -e 'type == "object" and (.env | type) == "object" and (.wrapper | type) == "string"
    and (.wrapper_sha256 | type) == "string"' >/dev/null 2>&1 <<<"$1"
}

snapshot_agy() {
  arec_state=absent; arec_json='{}'
  if [ -e "$agy_record" ] || [ -L "$agy_record" ]; then
    arec_json=$(cat "$agy_record" 2>/dev/null)
    if agy_record_ok "$arec_json"; then
      arec_state=ok
    else
      arec_state=bad; arec_json='{}'
    fi
  fi
}

chk_agy_config() {
  step 6
  aplan_wrap=none; aplan_rec=none
  agy_def_ok=(); agy_def_miss=()
  snapshot_agy
  local bad_before=$problems
  if [ "$arec_state" = bad ]; then
    say WRONG "$agy_record is not a record this script wrote (a JSON object with env, wrapper and wrapper_sha256)"
    fix "inspect $(q "$agy_record"); if $(q "$agy_wrapper") is not ours you can delete the record, then re-run"
    return
  fi
  if [ "$arec_state" = ok ]; then
    local recw recsha
    recw=$(jq -r '.wrapper' <<<"$arec_json"); recsha=$(jq -r '.wrapper_sha256' <<<"$arec_json")
    if [ "$recw" != "$agy_wrapper" ]; then
      say WRONG "the record names the wrapper $recw, but this run would use $agy_wrapper (AGY_CONFIG_DIR differs)"
      fix "run it with the same AGY_CONFIG_DIR as the apply, or --unapply --agy there first"
    elif [ -e "$agy_wrapper" ] || [ -L "$agy_wrapper" ]; then
      if [ -f "$agy_wrapper" ] && [ ! -L "$agy_wrapper" ] && [ "$(file_sha256 "$agy_wrapper" 2>/dev/null)" = "$recsha" ]; then
        say OK "$agy_wrapper is what this script wrote (sha256 matches the record)"
      else
        say WRONG "CONFLICT: $agy_wrapper was changed since this script wrote it (sha256 differs from the record)"
        fix "restore it, or move it away and re-run; this script does not overwrite a wrapper it did not write"
      fi
    elif [ "$run_mode" = check ]; then
      say MISSING "$agy_wrapper is missing although the record $agy_record exists, so agy runs without the agent identity"
      fix "bash $self --agy"
    else
      agy_def_ok+=("$agy_wrapper is not there: a real run writes it again")
      agy_def_miss+=("$agy_wrapper is missing although the record exists, and this run writes nothing because of the problems above")
    fi
  elif [ -e "$agy_wrapper" ] || [ -L "$agy_wrapper" ]; then
    say WRONG "CONFLICT: $agy_wrapper exists, but there is no record of this script writing it"
    fix "move $(q "$agy_wrapper") away if it is not yours, then re-run"
  else
    say OK "$agy_wrapper does not exist yet: it can be written"
  fi
  if [ "$cfg_ready" != 1 ]; then
    say SKIP "the wrapper this script would write (need a valid config)"; return
  fi
  [ "$problems" = "$bad_before" ] || return 0
  agy_scratch
  build_agy_want
  printf '%s' "$awrapper_content" >"$agy_tmp/want.agy"
  awant_sha=$(file_sha256 "$agy_tmp/want.agy")
  aplan_wrap=write
  if [ -f "$agy_wrapper" ] && [ ! -L "$agy_wrapper" ] && [ "$(file_sha256 "$agy_wrapper" 2>/dev/null)" = "$awant_sha" ] && [ "$(mode_of "$agy_wrapper")" = 700 ]; then
    aplan_wrap=none
  fi
  anew_record=$(jq -n --argjson env "$awant" --arg wrap "$agy_wrapper" --arg sha "$awant_sha" \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{version: 1, env: $env, wrapper: $wrap, wrapper_sha256: $sha, applied_at: $ts}')
  if [ "$arec_state" = ok ] && [ "$(jq -S 'del(.applied_at)' <<<"$anew_record")" = "$(jq -S 'del(.applied_at)' <<<"$arec_json")" ]; then
    aplan_rec=none
  else
    aplan_rec=write
  fi
  local n=0
  [ "$aplan_wrap" = none ] || n=$((n + 1))
  [ "$aplan_rec" = none ] || n=$((n + 1))
  say OK "agy wrapper: $n file(s) to write ($aplan_wrap wrapper, $aplan_rec record), the rest already in place"
  local cmd_agy
  cmd_agy=$(command -v agy 2>/dev/null || true)
  if [ -z "$cmd_agy" ] || ! same_file "$cmd_agy" "$agy_wrapper"; then
    say WARN "command -v agy resolves to ${cmd_agy:-nothing}, not $agy_wrapper; prepend $(dirname "$agy_wrapper") to PATH in your shell rc, or invoke $agy_wrapper directly"
    fix "add to your shell rc (e.g. ~/.zshrc): export PATH=\"$(dirname "$agy_wrapper"):\$PATH\"   (or invoke $(q "$agy_wrapper") directly)"
  else
    say OK "command -v agy resolves to $agy_wrapper"
  fi
}

flush_agy_deferred() {
  local i=0 others=$problems
  step 6
  while [ "$i" -lt "${#agy_def_ok[@]}" ]; do
    if [ "$others" = 0 ]; then
      say OK "${agy_def_ok[$i]}"
    else
      say MISSING "${agy_def_miss[$i]}"
      fix "bash $self --agy"
    fi
    i=$((i + 1))
  done
  agy_def_ok=(); agy_def_miss=()
}

chk_agy_git() {
  step 6
  if [ "$cfg_ready" != 1 ]; then say SKIP "the agent's git under agy's env (needs a valid config)"; return; fi
  agy_scratch
  build_agy_want
  local gitenv=() kv r list fetch push want_url origins form
  while IFS= read -r kv; do gitenv+=("$kv"); done < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' <<<"$awant")
  agy_git() {
    env -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_GLOBAL -u GIT_CONFIG_SYSTEM \
      -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE \
      -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_NAMESPACE \
      "${gitenv[@]}" git "$@"
  }
  gitc init -q --bare "$agy_tmp/r.git" 2>/dev/null || { say WRONG "git could not create a scratch repository in $agy_tmp"; fix "check that git works and $agy_tmp is writable"; return; }
  gitc -C "$agy_tmp/r.git" remote add origin https://github.com/placeholder/placeholder.git 2>/dev/null
  list=$(printf '%s' "$cfg_repos" | tr ',' '\n')
  while IFS= read -r r; do
    for form in "https://github.com/$r.git" "git@github.com:$r.git"; do
      gitc -C "$agy_tmp/r.git" remote set-url origin "$form" 2>/dev/null
      fetch=$(agy_git -C "$agy_tmp/r.git" remote get-url origin 2>&1)
      push=$(agy_git -C "$agy_tmp/r.git" remote get-url --push origin 2>&1)
      want_url="git@github.com:$r.git"
      if [ "$fetch" = "$want_url" ] && [ "$push" = "$want_url" ]; then
        say OK "git: $form fetches and pushes as $want_url under agy's env"
      else
        origins=$(agy_git -C "$agy_tmp/r.git" config --show-origin --get-regexp '^url\..*' 2>/dev/null | head -n 8)
        say WRONG "git: $form becomes $fetch (fetch) and $push (push) under agy's env, not $want_url, so agy could push over HTTPS as another account"
        fix "remove or change the url rewrite that wins, so it no longer touches https://github.com/ or git@github.com: (file, then key and value)
${origins:-no url.* line is set in any git config file; check includeIf and .git/config of the repository}"
      fi
    done
  done <<<"$list"
  if printf 'protocol=https\nhost=github.com\n\n' | agy_git -C "$agy_tmp/r.git" credential fill >/dev/null 2>&1; then
    say WRONG "git: under agy's env asking for HTTPS credentials for github.com succeeds, so a push over HTTPS would use someone's account"
    fix "find the credential helper or askpass that answers under agy's env"
  else
    say OK "git: under agy's env asking for HTTPS credentials for github.com fails without a prompt, so agy cannot push over HTTPS"
  fi
}

do_apply_agy() {
  if [ "$aplan_wrap" = none ] && [ "$aplan_rec" = none ]; then
    echo "apply-agent-identity: $agy_wrapper already carries the agent identity"
    return 0
  fi
  local tmp_rec="" tmp_wrap="" prev_rec="" had_prev_rec=0 wrote_rec=0
  if [ "$aplan_rec" != none ]; then
    mkdir -p "$agy_home" || die "cannot create $agy_home; nothing was written"
    tmp_rec=$(mktemp "$agy_record.XXXXXX") || die "cannot create a temporary file beside $agy_record; nothing was written"
    tmpfiles="$tmpfiles
$tmp_rec"
    jq . <<<"$anew_record" >"$tmp_rec" || die "cannot write temporary record $tmp_rec; nothing was written"
    chmod 600 "$tmp_rec" || die "cannot set mode 600 on $tmp_rec; nothing was written"
    if [ -e "$agy_record" ]; then
      prev_rec=$(mktemp "$agy_record.prev.XXXXXX") || die "cannot create a backup of $agy_record; nothing was written"
      tmpfiles="$tmpfiles
$prev_rec"
      cp -p "$agy_record" "$prev_rec" || die "cannot back up $agy_record; nothing was written"
      had_prev_rec=1
    fi
  fi
  if [ "$aplan_wrap" != none ]; then
    mkdir -p -m 700 "$(dirname "$agy_wrapper")" || die "cannot create $(dirname "$agy_wrapper"); nothing was written"
    tmp_wrap=$(mktemp "$agy_wrapper.XXXXXX") || die "cannot create a temporary file beside $agy_wrapper; nothing was written"
    tmpfiles="$tmpfiles
$tmp_wrap"
    printf '%s' "$awrapper_content" >"$tmp_wrap" || die "cannot write temporary wrapper $tmp_wrap; nothing was written"
    chmod 700 "$tmp_wrap" || die "cannot set mode 700 on $tmp_wrap; nothing was written"
  fi
  # Record first, wrapper second; ignore INT/TERM/HUP/QUIT across the moves and rollback so the pair stays consistent.
  local prev_int prev_term prev_hup prev_quit
  prev_int=$(trap -p INT); prev_term=$(trap -p TERM)
  prev_hup=$(trap -p HUP); prev_quit=$(trap -p QUIT)
  restore_agy_traps() {
    if [ -n "$prev_int" ]; then eval "$prev_int"; else trap - INT; fi
    if [ -n "$prev_term" ]; then eval "$prev_term"; else trap - TERM; fi
    if [ -n "$prev_hup" ]; then eval "$prev_hup"; else trap - HUP; fi
    if [ -n "$prev_quit" ]; then eval "$prev_quit"; else trap - QUIT; fi
  }
  trap '' INT TERM HUP QUIT
  if [ -n "$tmp_rec" ]; then
    if ! mv "$tmp_rec" "$agy_record"; then
      restore_agy_traps
      die "failed to move record to $agy_record; nothing was changed and a rerun is safe"
    fi
    drop_tmpfile "$tmp_rec"
    wrote_rec=1
  fi
  if [ -n "$tmp_wrap" ]; then
    if ! mv "$tmp_wrap" "$agy_wrapper"; then
      if [ "$wrote_rec" = 1 ]; then
        if [ "$had_prev_rec" = 1 ]; then
          if mv "$prev_rec" "$agy_record" 2>/dev/null; then
            drop_tmpfile "$prev_rec"
            restore_agy_traps
            die "failed to move wrapper to $agy_wrapper; restored previous $agy_record, so nothing was changed and a rerun is safe"
          else
            drop_tmpfile "$prev_rec"
            restore_agy_traps
            die "failed to move wrapper to $agy_wrapper and could not restore previous $agy_record; backup kept at $prev_rec — restore it with: mv $(q "$prev_rec") $(q "$agy_record")"
          fi
        else
          if rm -f "$agy_record" 2>/dev/null && [ ! -e "$agy_record" ]; then
            restore_agy_traps
            die "failed to move wrapper to $agy_wrapper; removed new $agy_record, so nothing was changed and a rerun is safe"
          else
            restore_agy_traps
            die "failed to move wrapper to $agy_wrapper and could not remove new $agy_record"
          fi
        fi
      else
        restore_agy_traps
        die "failed to move wrapper to $agy_wrapper; nothing was changed and a rerun is safe"
      fi
    fi
    drop_tmpfile "$tmp_wrap"
  fi
  restore_agy_traps
  echo "apply-agent-identity: wrote $agy_wrapper (mode 700) and $agy_record (mode 600)"
  echo "apply-agent-identity: prepend $(dirname "$agy_wrapper") to PATH in your shell rc (this script never edits rc files), or invoke $agy_wrapper directly."
  echo "apply-agent-identity: Antigravity IDE stays on the owner's identity."
}

do_unapply_agy() {
  step 6
  snapshot_agy
  if [ "$arec_state" = absent ]; then
    say OK "no record at $agy_record: nothing to remove"
    return 0
  fi
  if [ "$arec_state" = bad ]; then
    say WRONG "$agy_record is not a record this script wrote"
    fix "inspect $(q "$agy_record") by hand; nothing was changed"
    return 1
  fi
  local recw recsha
  recw=$(jq -r '.wrapper' <<<"$arec_json"); recsha=$(jq -r '.wrapper_sha256' <<<"$arec_json")
  if [ "$recw" != "$agy_wrapper" ]; then
    say WRONG "the record names the wrapper $recw, not $agy_wrapper; refusing to remove it"
    fix "run with the same AGY_CONFIG_DIR as the apply, or inspect $(q "$agy_record") by hand; nothing was changed"
    return 1
  fi
  if [ -e "$recw" ] || [ -L "$recw" ]; then
    if [ -f "$recw" ] && [ ! -L "$recw" ] && [ "$(file_sha256 "$recw" 2>/dev/null)" = "$recsha" ]; then
      if ! rm -f "$recw" || [ -e "$recw" ] || [ -L "$recw" ]; then
        say WRONG "could not remove $recw; keeping $agy_record"
        fix "make $(dirname "$recw") writable, then re-run --unapply --agy"
        return 1
      fi
      echo "apply-agent-identity: removed $recw"
    else
      say WRONG "CONFLICT: $recw was changed since this script wrote it (sha256 differs from the record); refusing to remove it"
      fix "inspect $(q "$recw"); remove it and $(q "$agy_record") by hand if you want it gone; nothing was changed"
      return 1
    fi
  else
    echo "apply-agent-identity: $recw is already absent"
  fi
  rm -f "$agy_record"
  echo "apply-agent-identity: removed $agy_record; agy CLI no longer runs with the agent identity"
  return 0
}

# --- the agent-identity switch: --require, --unrequire and what --check says about it ---------------------

# The guard refuses every GitHub write from a runtime whose identity is not applied when its switch is on.
# Under Claude Code the switch is JARVIS_REQUIRE_AGENT_IDENTITY=1 in the env of settings.json, which this
# script writes with a record of its own (agent-identity.require.json, apart from the identity record, so
# --unapply leaves the switch on and the machine fails closed). Under Codex it is the hook command's
# --require-identity argument, which apply-codex-guard.sh writes; it changes the hook's hash, so Codex
# skips the hook until the person trusts it again in /hooks.
SWITCH_KEY=JARVIS_REQUIRE_AGENT_IDENTITY

claude_switch_state() { # on | on (record) | on (environment) | off | unknown, read quietly. The guard obeys all
  # three: the env of settings.json, the require record (in CLAUDE_CONFIG_DIR and in ~/.claude, so a project cannot
  # redirect the lookup) and the environment it runs in. A record it cannot read counts as on, so does this.
  local st=off rec rc
  if [ -e "$settings" ]; then
    st=$(jq -r --arg k "$SWITCH_KEY" '
      if type != "object" then "unknown"
      elif ((.env // {}) | type) != "object" then "unknown"
      elif (.env // {})[$k] == "1" then "on" else "off" end' "$settings" 2>/dev/null) || st=unknown
  fi
  if [ "$st" != on ]; then
    for rec in "$sw_record" "$HOME/.claude/agent-identity.require.json"; do
      [ -e "$rec" ] || [ -L "$rec" ] || continue
      jq -e --arg k "$SWITCH_KEY" '(.env // {})[$k] == "1"' "$rec" >/dev/null 2>&1; rc=$?
      if [ "$rc" != 1 ]; then st="on (record)"; break; fi
    done
  fi
  if [ "$st" != on ] && [ "$st" != "on (record)" ] && [ "${JARVIS_REQUIRE_AGENT_IDENTITY:-}" = 1 ]; then st="on (environment)"; fi
  echo "$st"
}
switch_is_on() { case $1 in on|"on (record)"|"on (environment)") return 0 ;; esac; return 1; }

codex_switch_state() { # on | off | none (no Jarvis hook installed) | unknown
  local hj="$codex_home/hooks.json"
  [ -e "$hj" ] || { echo none; return 0; }
  jq -r '
    def own_h: (.command? // "") | contains("/hooks/jarvis-guard.py");
    [(.hooks.PreToolUse // [])[] | .hooks[]? | select(own_h)] | first
    | if . == null then "none"
      elif ((.command // "") | [splits("[ \t]+")] as $w | ($w | index("--codex")) as $i
            | $i != null and (($w[$i + 1:]) | index("--require-identity") != null)) then "on"
      else "off" end' "$hj" 2>/dev/null || echo unknown
}

# Does Codex trust the installed Jarvis hook? Asks apply-codex-guard.sh --trust and sets cg_state (OK, UNTRUSTED,
# DISABLED, NOT-INSTALLED, UNVERIFIABLE, or ERROR when that script did not answer), cg_msg and cg_fix.
codex_trust() {
  cg_state=ERROR cg_msg="" cg_fix=""
  if [ ! -f "$cg_script" ]; then
    cg_msg="$cg_script is missing, so the trust of the Codex hook cannot be read"
    return 0
  fi
  local out line
  out=$(bash "$cg_script" --trust 2>&1)
  line=$(sed -n 's/^apply-codex-guard: trust: \([A-Z-]*\) - \(.*\)$/\1 \2/p' <<<"$out" | sed -n 1p)
  if [ -z "$line" ]; then
    cg_msg="apply-codex-guard.sh --trust gave no answer: $(first_line "$out")"
    return 0
  fi
  cg_state=${line%% *}; cg_msg=${line#* }
  cg_fix=$(sed -n 's/^apply-codex-guard: fix: //p' <<<"$out" | sed -n 1p)
}

chk_switch() { # --check, both targets: the switch on each side
  step 6
  local c k kw
  c=$(claude_switch_state); k=$(codex_switch_state)
  case $k in none) kw="off (no Codex guard hook installed)" ;; *) kw=$k ;; esac
  if [ "$c" = "on (record)" ]; then
    say WARN "agent-identity switch: Claude Code on (only $sw_record says so; env.$SWITCH_KEY is not \"1\" in $settings, and the guard obeys the record), Codex $kw; a stale record keeps refusing GitHub writes"
    fix "bash $self --unrequire removes the stale record (if it reports a CONFLICT, settle the env value by hand first), or bash $self --require sets the variable again"
  elif { switch_is_on "$c" && [ "$k" != on ]; } || { ! switch_is_on "$c" && [ "$k" = on ]; }; then
    say WARN "agent-identity switch: Claude Code $c, Codex $kw; with one side on and the other off, GitHub writes are refused in one runtime and not in the other"
    fix "bash $self --require turns it on for both, bash $self --unrequire turns it off for both"
  else
    say OK "agent-identity switch: Claude Code $c, Codex $kw"
  fi
}

chk_codex_trust() { # --check --codex: does Codex trust the installed hook?
  step 6
  codex_trust
  case $cg_state in
    OK) say OK "$cg_msg" ;;
    NOT-INSTALLED) say SKIP "the Codex guard hook is not installed, so there is no trust to check (bash $(q "$(dirname "$self")/apply-codex-guard.sh") installs it)" ;;
    ERROR) say WRONG "the trust of the Codex guard hook could not be checked: $cg_msg"
           fix "restore $(q "$cg_script") from the Jarvis repository, then re-run" ;;
    *) say WRONG "Codex does not run the guard hook ($cg_state): $cg_msg"
       fix "${cg_fix:-open /hooks in Codex and trust the Jarvis guard (until then Codex skips it)}" ;;
  esac
}

indent_out() { sed 's/^/  | /'; }

sw_snapshot() { # settings and the switch's own record
  snapshot_settings
  sw_rec_state=absent; sw_rec_json='{}'; sw_rec_text=""; sw_rec_sum=absent
  if [ -e "$sw_record" ]; then
    sw_rec_sum=$(cksum <"$sw_record" 2>/dev/null)
    sw_rec_text=$(cat "$sw_record" 2>/dev/null)
    sw_rec_json=$sw_rec_text
    if jq -e 'type == "object" and ((.env // {}) | type == "object")' >/dev/null 2>&1 <<<"$sw_rec_json"; then sw_rec_state=ok
    else sw_rec_state=bad; sw_rec_json='{}'; fi
  fi
}

record_changed_since_read() { # the record is not what sw_snapshot read
  local now
  if [ -e "$sw_record" ]; then now=$(cksum <"$sw_record" 2>/dev/null); else now=absent; fi
  [ "$now" != "$sw_rec_sum" ]
}

# Write one line to stdout from a subshell so an EPIPE while PIPE is ignored
# never leaves unwritten bytes in this shell's stdio buffer (which macOS bash 3.2
# would otherwise flush into subsequent $(...) command substitutions).
sw_say() { (printf '%s\n' "${1-}") 2>/dev/null || true; }

sw_write_json() { # like write_json, but a failure is returned, with the reason, not fatal
  local f=$1 content=$2 tmp
  mkdir -p "$(dirname "$f")" 2>/dev/null
  tmp=$(mktemp "$f.XXXXXX" 2>/dev/null) || { sw_say "apply-agent-identity: cannot create a temporary file beside $f"; return 1; }
  tmpfiles="$tmpfiles
$tmp"
  if [ -e "$f" ]; then cp -p "$f" "$tmp" 2>/dev/null || { rm -f "$tmp" && drop_tmpfile "$tmp"; sw_say "apply-agent-identity: cannot copy $f"; return 1; }; fi
  jq . <<<"$content" >"$tmp" 2>/dev/null || { rm -f "$tmp" && drop_tmpfile "$tmp"; sw_say "apply-agent-identity: cannot write $tmp"; return 1; }
  WROTE_TMP=$tmp
}

sw_precheck() { # 0 when settings and record can be worked with; otherwise says why and returns 1
  case $settings_state in
    bad) sw_say "apply-agent-identity: $settings is not a readable JSON object; repair it by hand (jq . $(q "$settings") shows the error); nothing was changed"; return 1 ;;
  esac
  if [ "$sw_rec_state" = bad ]; then
    sw_say "apply-agent-identity: $sw_record is not a JSON object with an env object; inspect it by hand; nothing was changed"; return 1
  fi
  if ! jq -e '(.env // {}) | type == "object"' >/dev/null 2>&1 <<<"$settings_text"; then
    sw_say "apply-agent-identity: the env of $settings is not an object; make it one by hand; nothing was changed"; return 1
  fi
  return 0
}

# Write the switch into the env of settings.json, with a record, a backup and the same rules as the identity env:
# a value someone else set to something else is a CONFLICT and is never overwritten, and a settings.json saved
# while this ran is not overwritten either. Sets sw_changed=1 when it wrote. Returns 1 with nothing written on a problem.
claude_switch_set() {
  sw_changed=0
  sw_snapshot
  sw_precheck || return 1
  local cur created new_rec merged_s rec_tmp="" set_tmp="" rec_ok=0
  cur=$(jq -c --arg k "$SWITCH_KEY" '.env[$k] // empty' <<<"$settings_text")
  if [ -n "$cur" ] && [ "$cur" != '"1"' ]; then
    sw_say "apply-agent-identity: CONFLICT: env.$SWITCH_KEY in $settings is $cur, which this script did not write; it would write \"1\""
    sw_say "apply-agent-identity: fix: set it to \"1\" or delete it from the env block of $(q "$settings") by hand, then re-run; nothing was changed"
    return 1
  fi
  if [ "$sw_rec_state" = ok ] && [ -e "$sw_record" ]; then rec_ok=1; fi
  if [ "$cur" = '"1"' ]; then
    if [ "$rec_ok" = 1 ]; then
      sw_say "apply-agent-identity: Claude Code: the switch is already on in $settings"
      return 0
    fi
    # Someone set it by hand. Record it, marked as not ours, so the guard keeps the switch on even if a
    # project's env blanks the variable; --unrequire removes the record and leaves the value.
    new_rec=$(jq -n --arg k "$SWITCH_KEY" '{version: 1, env: {($k): "1"}, env_created: false, owned: false}')
    sw_write_json "$sw_record" "$new_rec" || return 1; rec_tmp=$WROTE_TMP
    if changed_since_read || record_changed_since_read; then
      rm -f "$rec_tmp" && drop_tmpfile "$rec_tmp"
      sw_say "apply-agent-identity: $settings or $sw_record changed while this ran; nothing was written, run it again"
      return 1
    fi
    if ! mv "$rec_tmp" "$sw_record" 2>/dev/null; then
      rm -f "$rec_tmp" && drop_tmpfile "$rec_tmp"
      sw_say "apply-agent-identity: cannot write $sw_record; nothing was changed"
      return 1
    fi
    drop_tmpfile "$rec_tmp"
    sw_changed=1
    sw_say "apply-agent-identity: Claude Code: the switch is already on in $settings (not written by this script); wrote $sw_record with owned false, so the guard keeps it on even if a project blanks the variable. --unrequire removes the record and leaves the value"
    return 0
  fi
  if [ "$rec_ok" = 1 ]; then
    created=$(jq '.env_created // false' <<<"$sw_rec_json")
  else
    created=$(jq 'has("env") | not' <<<"$settings_text")
  fi
  merged_s=$(jq --arg k "$SWITCH_KEY" '.env = ((.env // {}) + {($k): "1"})' <<<"$settings_text")
  new_rec=$(jq -n --arg k "$SWITCH_KEY" --argjson created "$created" '{version: 1, env: {($k): "1"}, env_created: $created, owned: true}')
  sw_write_json "$sw_record" "$new_rec" || return 1; rec_tmp=$WROTE_TMP
  sw_write_json "$settings" "$merged_s" || { rm -f "$rec_tmp" && drop_tmpfile "$rec_tmp"; return 1; }; set_tmp=$WROTE_TMP
  if changed_since_read || record_changed_since_read; then
    rm -f "$rec_tmp" && drop_tmpfile "$rec_tmp"; rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
    sw_say "apply-agent-identity: $settings or $sw_record changed while this ran; nothing was written, run it again"
    return 1
  fi
  if ! mv "$rec_tmp" "$sw_record" 2>/dev/null; then
    rm -f "$rec_tmp" && drop_tmpfile "$rec_tmp"; rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
    sw_say "apply-agent-identity: cannot write $sw_record; nothing was changed"
    return 1
  fi
  drop_tmpfile "$rec_tmp"
  sw_changed=1
  if [ -e "$settings" ] && ! cp -p "$settings" "$settings.agent-identity-backup" 2>/dev/null; then
    rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
    sw_say "apply-agent-identity: cannot write $settings.agent-identity-backup, so $settings was not replaced"
    return 1
  fi
  if ! mv "$set_tmp" "$settings" 2>/dev/null; then
    rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
    sw_say "apply-agent-identity: cannot replace $settings"
    return 1
  fi
  drop_tmpfile "$set_tmp"
  sw_say "apply-agent-identity: Claude Code: wrote env.$SWITCH_KEY=\"1\" to $settings (previous copy: $settings.agent-identity-backup) and $sw_record"
  return 0
}

# The reverse: remove exactly what claude_switch_set recorded. A value changed since is a CONFLICT and stays.
claude_switch_clear() {
  sw_changed=0
  sw_snapshot
  if [ "$sw_rec_state" = absent ]; then
    if [ "$(claude_switch_state)" = on ]; then
      sw_say "apply-agent-identity: Claude Code: env.$SWITCH_KEY is on in $settings but this script did not set it (no $sw_record), so it was left; remove it from the env block by hand if you want it off"
      sw_unclaimed=1
    else
      sw_say "apply-agent-identity: Claude Code: the switch is already off"
    fi
    return 0
  fi
  sw_precheck || return 1
  local cur out set_tmp rec_has owned
  cur=$(jq -c --arg k "$SWITCH_KEY" '.env[$k] // empty' <<<"$settings_text")
  rec_has=$(jq -r --arg k "$SWITCH_KEY" '(.env[$k] // "") == "1"' <<<"$sw_rec_json")
  owned=$(jq -r 'if has("owned") then .owned else true end' <<<"$sw_rec_json")
  if [ "$cur" = '"1"' ] && [ "$rec_has" != true ]; then
    sw_say "apply-agent-identity: CONFLICT: env.$SWITCH_KEY is \"1\" in $settings, but $sw_record does not say this script wrote it, so it was not removed"
    sw_say "apply-agent-identity: fix: delete \"$SWITCH_KEY\" from the env block of $(q "$settings") by hand and remove $(q "$sw_record") (or run bash $self --require to record the value), then re-run; nothing was changed"
    return 1
  fi
  if [ -n "$cur" ] && [ "$cur" != '"1"' ] && [ "$owned" = true ] && [ "$rec_has" = true ]; then
    sw_say "apply-agent-identity: CONFLICT: env.$SWITCH_KEY in $settings is $cur, but this script wrote \"1\" and someone changed it since"
    sw_say "apply-agent-identity: fix: restore the value or delete \"$SWITCH_KEY\" from the env block of $(q "$settings") by hand, then re-run; nothing was changed"
    return 1
  fi
  if record_changed_since_read; then
    sw_say "apply-agent-identity: $sw_record changed while this ran; nothing was written, run it again"
    return 1
  fi
  if [ "$cur" = '"1"' ] && [ "$owned" = true ]; then
    out=$(jq --arg k "$SWITCH_KEY" --argjson created "$(jq '.env_created // false' <<<"$sw_rec_json")" '
      del(.env[$k]) | if $created and ((.env // null) == {}) then del(.env) else . end' <<<"$settings_text")
    sw_write_json "$settings" "$out" || return 1; set_tmp=$WROTE_TMP
    if changed_since_read || record_changed_since_read; then
      rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
      sw_say "apply-agent-identity: $settings or $sw_record changed while this ran; nothing was written, run it again"
      return 1
    fi
    if [ -e "$settings" ] && ! cp -p "$settings" "$settings.agent-identity-backup" 2>/dev/null; then
      rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
      sw_say "apply-agent-identity: cannot write $settings.agent-identity-backup, so $settings was not replaced; $sw_record stays"
      return 1
    fi
    if ! mv "$set_tmp" "$settings" 2>/dev/null; then
      rm -f "$set_tmp" && drop_tmpfile "$set_tmp"
      sw_say "apply-agent-identity: cannot replace $settings, so the switch is still on there; $sw_record stays and nothing else was changed"
      return 1
    fi
    drop_tmpfile "$set_tmp"
    sw_changed=1
    sw_say "apply-agent-identity: Claude Code: removed env.$SWITCH_KEY from $settings (previous copy: $settings.agent-identity-backup)"
  elif [ "$cur" = '"1"' ]; then
    sw_say "apply-agent-identity: Claude Code: env.$SWITCH_KEY is \"1\" in $settings but this script did not write it (the record says owned false), so the value was left; remove it from the env block by hand if you want it off"
    sw_unclaimed=1
  elif [ -n "$cur" ]; then
    sw_say "apply-agent-identity: Claude Code: env.$SWITCH_KEY in $settings is $cur, which this script did not write, so it was left"
  else
    sw_say "apply-agent-identity: Claude Code: env.$SWITCH_KEY is not in $settings"
  fi
  if ! rm -f "$sw_record" 2>/dev/null || [ -e "$sw_record" ]; then
    sw_say "apply-agent-identity: cannot remove $sw_record"
    return 1
  fi
  sw_changed=1
  sw_say "apply-agent-identity: Claude Code: removed $sw_record"
  return 0
}

run_codex_guard() { # apply-codex-guard.sh flag: its output indented; its exit status
  local out rc
  out=$(bash "$cg_script" "$1" 2>&1); rc=$?
  printf '%s\n' "$out" | indent_out
  return $rc
}

# After the hook's command changed: does Codex run it now? Only if it already trusts this very hash.
say_retrust() {
  codex_trust
  if [ "$cg_state" = OK ]; then
    echo "apply-agent-identity: Codex already trusts the hook as it is now, so nothing more is needed in /hooks."
  else
    echo "apply-agent-identity: next: open /hooks in Codex and trust the Jarvis guard. The hook's command changed, so its hash did, and Codex skips the guard until you do (bash $self --check --codex reports UNTRUSTED until then)."
  fi
}

codex_unreadable() { # says why the Codex side of the switch cannot be read
  echo "$codex_home/hooks.json cannot be parsed, so the Codex side of the switch cannot be read"
}

# What to put back after a failure or an interrupt is decided from the files, against the state captured
# before the run changed anything, and not from flags set after the writes: a signal can land between a write
# and the line that records it, and a record-only switch (a valid record, no settings value) is a state too.
sw_op="" sw_claude_done=0 sw_codex_before="" sw_rec_before=0 sw_set_before=off
sw_before_val="" sw_before_envexists=false sw_before_rec_text=""
sw_capture_before() { # the state a --require / --unrequire starts from
  sw_codex_before=$(codex_switch_state)
  sw_set_before=$(claude_switch_state)
  sw_snapshot
  if [ -e "$sw_record" ]; then sw_rec_before=1; else sw_rec_before=0; fi
  sw_before_rec_text=$sw_rec_text
  sw_before_val=""; sw_before_envexists=false
  if [ "$settings_state" = ok ]; then
    sw_before_val=$(jq -c --arg k "$SWITCH_KEY" '.env[$k] // empty' <<<"$settings_text" 2>/dev/null)
    sw_before_envexists=$(jq 'has("env")' <<<"$settings_text" 2>/dev/null || echo false)
  fi
}

# put the record back as it was at the start: removed when there was none, rewritten when it differs
sw_restore_record() {
  local tmp
  if [ "$sw_rec_before" = 0 ]; then
    [ ! -e "$sw_record" ] || rm -f "$sw_record" 2>/dev/null
    [ ! -e "$sw_record" ]
    return
  fi
  if [ -e "$sw_record" ] && [ "$(cat "$sw_record" 2>/dev/null)" = "$sw_before_rec_text" ]; then return 0; fi
  mkdir -p "$(dirname "$sw_record")" 2>/dev/null
  tmp=$(mktemp "$sw_record.XXXXXX" 2>/dev/null) || return 1
  tmpfiles="$tmpfiles
$tmp"
  printf '%s\n' "$sw_before_rec_text" >"$tmp" 2>/dev/null && mv "$tmp" "$sw_record" 2>/dev/null && drop_tmpfile "$tmp"
}

# put the switch in settings.json back to its value at the start (only the one key; the rest of the file is not touched)
sw_restore_setting() {
  local cur out tmp want
  [ "$settings_state" = ok ] || return 0
  cur=$(jq -c --arg k "$SWITCH_KEY" '.env[$k] // empty' <<<"$settings_text" 2>/dev/null)
  if [ -z "$sw_before_val" ] && [ "$cur" = '"1"' ]; then
    out=$(jq --arg k "$SWITCH_KEY" --argjson keep "$sw_before_envexists" '
      del(.env[$k]) | if ($keep | not) and ((.env // null) == {}) then del(.env) else . end' <<<"$settings_text")
  elif [ "$sw_before_val" = '"1"' ] && [ -z "$cur" ]; then
    out=$(jq --arg k "$SWITCH_KEY" '.env = ((.env // {}) + {($k): "1"})' <<<"$settings_text")
  else
    return 0
  fi
  sw_write_json "$settings" "$out" >/dev/null || return 1; tmp=$WROTE_TMP
  if changed_since_read; then rm -f "$tmp" && drop_tmpfile "$tmp"; return 1; fi
  if mv "$tmp" "$settings" 2>/dev/null; then
    drop_tmpfile "$tmp"
  else
    rm -f "$tmp" && drop_tmpfile "$tmp"
    return 1
  fi
}

sw_restore_before() { # 0 when Claude Code's switch is as it was at the start
  local rc=0 cur
  sw_snapshot
  cur=$(jq -c --arg k "$SWITCH_KEY" '.env[$k] // empty' <<<"$settings_text" 2>/dev/null)
  if [ "$sw_before_val" = '"1"' ] && [ -z "$cur" ]; then
    # it is coming back: the record first, so the switch is never in neither place
    sw_restore_record || rc=1
    sw_restore_setting || rc=1
  else
    # it is going away: the setting first, so an interruption leaves the record, which keeps the guard on
    sw_restore_setting || rc=1
    sw_restore_record || rc=1
  fi
  return $rc
}

abort_switch() { # signal name
  trap '' INT TERM HUP QUIT PIPE
  sw_say
  sw_say "apply-agent-identity: interrupted ($1); putting back what this run changed"
  local codex_now
  codex_now=$(codex_switch_state)
  if [ "$sw_op" = require ]; then
    sw_restore_before || sw_say "apply-agent-identity: the Claude Code side was not put back; run bash $self --unrequire"
    if [ "$sw_codex_before" != on ] && [ "$codex_now" = on ]; then
      run_codex_guard --no-require-identity || sw_say "apply-agent-identity: the Codex side was not put back; run bash $self --unrequire"
    fi
  else
    sw_restore_before || sw_say "apply-agent-identity: the Claude Code side was not put back; run bash $self --require"
    if [ "$sw_codex_before" = on ] && [ "$codex_now" != on ]; then
      run_codex_guard --require-identity || sw_say "apply-agent-identity: the Codex side was not put back; run bash $self --require"
    fi
  fi
  case $1 in INT) exit 130 ;; HUP) exit 129 ;; QUIT) exit 131 ;; *) exit 143 ;; esac
}

do_require() {
  local failed="" out_c out_x rc_c rc_x
  [ -f "$cg_script" ] || die "$cg_script is missing; --require needs it"
  echo "apply-agent-identity: --require: the identity must be applied and every check must pass for Claude Code and for Codex, and Codex must trust the installed hook; nothing is written until they do"
  echo "== Claude Code"
  out_c=$(bash "$self" --check 2>&1); rc_c=$?
  printf '%s\n' "$out_c" | indent_out
  if [ "$rc_c" != 0 ]; then
    failed="$failed
  the Claude Code checks (bash $self --check) failed"
  elif ! grep -qx 'apply-agent-identity: state: applied' <<<"$out_c"; then
    failed="$failed
  the Claude Code identity is not applied yet (or settings.json differs from what a run would write); with the switch on that locks out every GitHub write, including this session's. Fix: bash $self"
  fi
  echo "== Codex"
  out_x=$(bash "$self" --check --codex 2>&1); rc_x=$?
  printf '%s\n' "$out_x" | indent_out
  if [ "$rc_x" != 0 ]; then
    failed="$failed
  the Codex checks (bash $self --check --codex) failed"
  elif ! grep -qx 'apply-agent-identity: state: applied' <<<"$out_x"; then
    failed="$failed
  the Codex identity is not applied yet (or config.toml differs from what a run would write); with the switch on that locks out every GitHub write from Codex. Fix: bash $self --codex"
  fi
  if [ "$(codex_switch_state)" = unknown ]; then
    failed="$failed
  $(codex_unreadable); fix it by hand (jq . $(q "$codex_home/hooks.json") shows the error)"
  fi
  codex_trust
  if [ "$cg_state" != OK ]; then
    echo "== Codex hook trust"
    echo "  | $cg_state - $cg_msg"
    [ -z "$cg_fix" ] || echo "  | fix: $cg_fix"
    failed="$failed
  Codex does not trust the installed guard hook ($cg_state); the hook has to be installed (apply-codex-guard.sh) and trusted in /hooks before the switch can go on, or Codex would run with no guard at all"
  fi
  if [ -n "$failed" ]; then
    echo "apply-agent-identity: --require refused, nothing was written:$failed"
    return 1
  fi
  echo "== Turning the switch on"
  sw_op=require sw_claude_done=0
  sw_capture_before
  # PIPE stays ignored until the traps are reset, so a dead stdout cannot kill a
  # rollback. While it is ignored, write to stdout only through sw_say: on bash 3.2
  # a plain echo into a dead pipe leaves its bytes for the next $(...) to read.
  trap 'abort_switch INT' INT; trap 'abort_switch TERM' TERM; trap 'abort_switch HUP' HUP; trap 'abort_switch QUIT' QUIT; trap '' PIPE
  if ! claude_switch_set; then
    trap '' INT TERM HUP QUIT PIPE
    sw_restore_before || sw_say "apply-agent-identity: putting Claude Code back did not finish; run bash $self --unrequire"
    trap - INT TERM HUP QUIT PIPE
    echo "apply-agent-identity: --require stopped at Claude Code; Codex was not touched"
    return 1
  fi
  if ! run_codex_guard --require-identity; then
    trap '' INT TERM HUP QUIT PIPE
    sw_say "apply-agent-identity: apply-codex-guard.sh --require-identity failed, so the switch is not on for Codex"
    sw_say "apply-agent-identity: rolling back the Claude Code side"
    if sw_restore_before; then
      if switch_is_on "$sw_set_before"; then
        sw_say "apply-agent-identity: --require rolled back; Claude Code is as it was before (on)"
      else
        sw_say "apply-agent-identity: --require rolled back; the switch is off for both"
      fi
    else
      sw_say "apply-agent-identity: the rollback of the Claude Code side did not finish; run bash $self --unrequire"
    fi
    trap - INT TERM HUP QUIT PIPE
    return 1
  fi
  trap - INT TERM HUP QUIT PIPE
  echo "apply-agent-identity: the agent-identity switch is ON for Claude Code (env.$SWITCH_KEY in $settings) and for Codex (--require-identity in the hook command)"
  say_retrust
  echo "apply-agent-identity: a running Claude Code session may pick the switch up immediately (its settings env is read again); a new session certainly does."
  echo "apply-agent-identity: with the switch on, a runtime whose identity is not applied refuses GitHub writes."
  echo "apply-agent-identity: to roll back: bash $self --unrequire (it needs a trust in /hooks again, for the same reason)."
  return 0
}

do_unrequire() {
  local sw_unclaimed=0 codex_changed=0 cs
  [ -f "$cg_script" ] || die "$cg_script is missing; --unrequire needs it"
  cs=$(codex_switch_state)
  if [ "$cs" = unknown ]; then
    echo "apply-agent-identity: $(codex_unreadable); fix it by hand (jq . $(q "$codex_home/hooks.json") shows the error), then re-run --unrequire; nothing was changed"
    return 1
  fi
  echo "== Turning the switch off"
  sw_op=unrequire sw_claude_done=0
  sw_capture_before
  # PIPE stays ignored until the traps are reset, so a dead stdout cannot kill a
  # rollback. While it is ignored, write to stdout only through sw_say: on bash 3.2
  # a plain echo into a dead pipe leaves its bytes for the next $(...) to read.
  trap 'abort_switch INT' INT; trap 'abort_switch TERM' TERM; trap 'abort_switch HUP' HUP; trap 'abort_switch QUIT' QUIT; trap '' PIPE
  if ! claude_switch_clear; then
    trap '' INT TERM HUP QUIT PIPE
    sw_restore_before || sw_say "apply-agent-identity: putting Claude Code back did not finish; run bash $self --require"
    trap - INT TERM HUP QUIT PIPE
    echo "apply-agent-identity: --unrequire stopped at Claude Code; Codex was not touched"
    return 1
  fi
  case $cs in
    on)
      if ! run_codex_guard --no-require-identity; then
        trap '' INT TERM HUP QUIT PIPE
        sw_say "apply-agent-identity: apply-codex-guard.sh --no-require-identity failed, so the switch is still on for Codex"
        sw_say "apply-agent-identity: putting the Claude Code side back"
        if sw_restore_before; then
          if switch_is_on "$sw_set_before"; then
            sw_say "apply-agent-identity: --unrequire rolled back; the switch is on for both"
          else
            sw_say "apply-agent-identity: --unrequire rolled back; Claude Code is as it was before"
          fi
        else
          sw_say "apply-agent-identity: putting it back did not finish; run bash $self --require"
        fi
        trap - INT TERM HUP QUIT PIPE
        return 1
      fi
      codex_changed=1 ;;
    none) sw_say "apply-agent-identity: Codex: no Jarvis guard hook is installed, so there is no switch to turn off" ;;
    *) sw_say "apply-agent-identity: Codex: the switch is already off in the hook command" ;;
  esac
  trap - INT TERM HUP QUIT PIPE
  if [ "$sw_unclaimed" = 1 ]; then
    echo "apply-agent-identity: the agent-identity switch is OFF for Codex; for Claude Code it is still on (set by hand, see above)"
  else
    echo "apply-agent-identity: the agent-identity switch is OFF for Claude Code and for Codex"
  fi
  if [ "$codex_changed" = 1 ]; then say_retrust; fi
  echo "apply-agent-identity: a running Claude Code session may drop the switch immediately (its settings env is read again); a new session certainly does."
  echo "apply-agent-identity: to turn it on again: bash $self --require"
  return 0
}

# --unapply removes the identity and leaves the switch; say so, because with the switch on the machine now
# refuses GitHub writes, which is the safe way round.
note_switch_stays() {
  local st where who
  if [ "$target" = codex ]; then st=$(codex_switch_state); where="--require-identity in the hook command"; who=Codex
  else st=$(claude_switch_state); where="$st: env.$SWITCH_KEY in $settings, the record $sw_record, or the environment"; who="Claude Code"; fi
  switch_is_on "$st" || return 0
  echo "apply-agent-identity: the agent-identity switch stays ON ($where), so $who now refuses GitHub writes until an identity is applied again (bash $self$([ "$target" = codex ] && echo " --codex")); the machine fails closed. To turn the switch off, for both: bash $self --unrequire"
}

# --- the checks, in the order a new machine is set up ----------------------------------------------

run_checks() {
  problems=0 warns=0 next_step=0 next_cmd="" next_net=0 last_bad=0
  gh_ok=0; plan_n_write=0
  valid_login=0 valid_ssh_key=0 valid_gh_config_dir=0 valid_repos=0 cfg_ready=0
  if [ "$target" = codex ]; then ccfg_sum=$(sum_of "$codex_cfg"); elif [ "$target" != agy ]; then snapshot_settings; fi
  chk_config_file
  if [ "$offline" = 1 ]; then
    :
  elif [ "$have_cfg" = 1 ]; then
    chk_ssh
    chk_gh
  else
    step 2
    say SKIP "SSH key, gh login and repository access (need the config file)"
  fi
  chk_tokens
  if [ "$offline" = 0 ]; then
    chk_operator
    chk_operator_ssh
    if [ "$have_cfg" = 1 ]; then chk_repos; fi
  fi
  if [ "$target" = codex ]; then
    chk_codex_config
    [ "$offline" = 1 ] || chk_codex_git
    flush_codex_deferred
  elif [ "$target" = agy ]; then
    chk_agy_config
    [ "$offline" = 1 ] || chk_agy_git
    flush_agy_deferred
  else
    chk_settings
    [ "$offline" = 1 ] || chk_git_urls
  fi
  if [ "$run_mode" = check ] && [ "$target" != agy ]; then
    chk_switch
    if [ "$target" = codex ]; then chk_codex_trust; fi
  fi
}

finish_checks() { # prints the state, Next and the summary
  # One state for the whole check, which --require reads from the "state:" line: applied (nothing left
  # to write), ready (every check passed, a run would write), problems (a check failed).
  local state=problems ready_msg="run without --check to apply"
  if [ "$problems" = 0 ]; then
    state=ready
    if [ "$target" = codex ]; then
      if [ "$cplan_cfg" = none ] && [ "$cplan_git" = none ] && [ "$cplan_rec" = none ]; then
        state=applied
        ready_msg="nothing — the identity is already applied; a new Codex session uses it"
      fi
    elif [ "$target" = agy ]; then
      if [ "$aplan_wrap" = none ] && [ "$aplan_rec" = none ]; then
        state=applied
        ready_msg="nothing — the identity is already applied; launch agy through $agy_wrapper"
      fi
    else
      plan_settings 2>/dev/null
      if [ "${settings_same:-0}" = 1 ] && [ "${record_same:-0}" = 1 ]; then
        state=applied
        ready_msg="nothing — the identity is already applied; a new Claude Code session uses it"
      fi
    fi
  fi
  echo "apply-agent-identity: state: $state"
  print_next "$ready_msg"
}

# --- --setup: the guided path for a new machine --------------------------------------------------------

abort_input() { echo; die "input ended; stopped here. Nothing further was done. Re-run --setup to continue."; }
ask() { # prompt, validator, [default] -> ASK
  local ans err
  while :; do
    printf '%s%s: ' "$1" "${3:+ [$3]}"
    IFS= read -r ans || abort_input
    [ -n "$ans" ] || ans=${3:-}
    if [ -z "$ans" ]; then echo "  a value is required"; continue; fi
    if err=$("$2" "$ans"); then ASK=$ans; return 0; fi
    echo "  $err"
  done
}
confirm() { # question -> 0 for yes
  local ans
  printf '%s [y/N] ' "$1"
  IFS= read -r ans || abort_input
  case $ans in y|Y|yes|YES|Yes) return 0 ;; *) return 1 ;; esac
}
pause() { # message
  local ans
  printf '%s ' "$1"
  IFS= read -r ans || abort_input
  [ -t 0 ] || echo
}

validate_codex_key() { # a path for Codex's key: valid, and not the Claude key
  validate_path "$1" || return 1
  if same_key "$(expand_path "$1")" "$(expand_path "$cfg_ssh_key")"; then
    echo "is the same key as ssh_key=$cfg_ssh_key; Codex's key must be its own, so it can be revoked alone"
    return 1
  fi
  return 0
}

validate_agy_key() { # a path for agy's key: valid, and not Claude's or Codex's key
  validate_path "$1" || return 1
  if same_key "$(expand_path "$1")" "$(expand_path "$cfg_ssh_key")"; then
    echo "is the same key as ssh_key=$cfg_ssh_key; agy's key must be its own, so it can be revoked alone"
    return 1
  fi
  if [ -n "${cfg_codex_ssh_key:-}" ] && same_key "$(expand_path "$1")" "$(expand_path "$cfg_codex_ssh_key")"; then
    echo "is the same key as codex_ssh_key=$cfg_codex_ssh_key; agy's key must be its own, so it can be revoked alone"
    return 1
  fi
  return 0
}

# --setup --agy, step 1: the config file exists already (Claude Code was set up first); add
# agy's key (and author name) to it after asking, changing none of its lines.
setup_agy_config() {
  local add="" now tmp ans_key ans_author
  if [ ! -e "$cfg_file" ]; then
    echo "  does not exist. agy uses the same account as Claude Code, so create the file first:"
    echo "    bash $self --setup"
    echo "  then re-run: bash $self --setup --agy"
    return 1
  fi
  if [ ! -f "$cfg_file" ] || [ ! -r "$cfg_file" ]; then
    echo "  $cfg_file is not a readable regular file; fix that first (the check below says how)."
    return 0
  fi
  parse_config >/dev/null
  if [ "$line_agy_ssh_key" != 0 ]; then
    echo "  already has agy_ssh_key (line $line_agy_ssh_key): left as it is (edit it by hand to change a value)."
    return 0
  fi
  ask "  agy private key path" validate_agy_key "~/.ssh/agy_ed25519"; ans_key=$ASK
  add="agy_ssh_key=$ans_key"
  if [ "$line_agy_author_name" = 0 ]; then
    ask "  agy commit author name" validate_author "agy"; ans_author=$ASK
    add="$add
agy_author_name=$ans_author"
  fi
  echo "  $cfg_file has no agy_ssh_key. These lines would be appended; every existing line stays as it is:"
  printf '%s\n' "$add" | sed 's/^/    /'
  if ! confirm "  append them?"; then
    echo "  skipped: nothing was appended."
    return 0
  fi
  now=$(cksum <"$cfg_file")
  [ "$now" = "$setup_cfg_sum" ] || die "$cfg_file changed since it was read; nothing was written, run --setup --agy again"
  tmp=$(mktemp "$cfg_file.XXXXXX") || die "cannot create a temporary file beside $cfg_file"
  tmpfiles="$tmpfiles
$tmp"
  cp -p "$cfg_file" "$tmp"
  { if [ -s "$cfg_file" ] && [ "$(tail -c 1 "$cfg_file" | od -An -tx1 | tr -d ' \n')" != 0a ]; then printf '\n'; fi
    printf '%s\n' "$add"; } >>"$tmp"
  [ "$(cksum <"$cfg_file")" = "$setup_cfg_sum" ] || die "$cfg_file changed while this ran; nothing was written, run --setup --agy again"
  mv "$tmp" "$cfg_file" && drop_tmpfile "$tmp"
  echo "  appended to $cfg_file"
  return 0
}

# --setup --codex, step 1: the config file exists already (Claude Code was set up first); add
# Codex's key to it after asking, changing none of its lines.
setup_codex_config() {
  local host add="" now tmp
  host=$(host_tag)
  if [ ! -e "$cfg_file" ]; then
    echo "  does not exist. Codex uses the same account as Claude Code, so create the file first:"
    echo "    bash $self --setup"
    echo "  then re-run: bash $self --setup --codex"
    return 1
  fi
  if [ ! -f "$cfg_file" ] || [ ! -r "$cfg_file" ]; then
    echo "  $cfg_file is not a readable regular file; fix that first (the check below says how)."
    return 0
  fi
  parse_config >/dev/null
  if [ "$line_codex_ssh_key" != 0 ]; then
    echo "  already has codex_ssh_key (line $line_codex_ssh_key): left as it is (edit it by hand to change a value)."
    return 0
  fi
  add="codex_ssh_key=~/.ssh/id_ed25519_agent_codex_$host"
  if [ "$line_codex_author_name" = 0 ]; then add="$add
codex_author_name=Codex"; fi
  echo "  $cfg_file has no codex_ssh_key. These lines would be appended; every existing line stays as it is:"
  printf '%s\n' "$add" | sed 's/^/    /'
  if ! confirm "  append them?"; then
    echo "  skipped: nothing was appended."
    return 0
  fi
  now=$(cksum <"$cfg_file")
  [ "$now" = "$setup_cfg_sum" ] || die "$cfg_file changed since it was read; nothing was written, run --setup --codex again"
  tmp=$(mktemp "$cfg_file.XXXXXX") || die "cannot create a temporary file beside $cfg_file"
  tmpfiles="$tmpfiles
$tmp"
  cp -p "$cfg_file" "$tmp"
  { if [ -s "$cfg_file" ] && [ "$(tail -c 1 "$cfg_file" | od -An -tx1 | tr -d ' \n')" != 0a ]; then printf '\n'; fi
    printf '%s\n' "$add"; } >>"$tmp"
  [ "$(cksum <"$cfg_file")" = "$setup_cfg_sum" ] || die "$cfg_file changed while this ran; nothing was written, run --setup --codex again"
  mv "$tmp" "$cfg_file" && drop_tmpfile "$tmp"
  echo "  appended to $cfg_file"
  return 0
}

setup_steps() {
  gh_state=none; gh_who=""; gh_ok=0
  local host dir ans_login ans_email ans_key ans_gh ans_repos ans_author comment pub body skey
  host=$(host_tag)
  setup_cfg_sum=absent
  [ ! -f "$cfg_file" ] || setup_cfg_sum=$(cksum <"$cfg_file")
  echo "Agent identity setup for this machine$([ "$target" = codex ] && echo ", for Codex")$([ "$target" = agy ] && echo ", for agy")."
  if [ "$target" = codex ]; then
    echo "It adds Codex's own SSH key to the config file and creates it after asking, and tells you what to do on GitHub."
    echo "It never writes $codex_cfg and never touches your own gh login or keys."
  elif [ "$target" = agy ]; then
    echo "It adds agy's own SSH key to the config file and creates it after asking, and tells you what to do on GitHub."
    echo "It never writes $agy_wrapper, never edits shell rc files, and never touches your own gh login or keys."
  else
    echo "It creates the config file and this machine's SSH key after asking, and tells you what to do on GitHub."
    echo "It never writes $settings and never touches your own gh login or keys."
  fi
  echo
  echo "== Step 1 of 5: the config file ($cfg_file)"
  if [ "$target" = codex ]; then
    setup_codex_config || return 1
  elif [ "$target" = agy ]; then
    setup_agy_config || return 1
  elif [ -e "$cfg_file" ]; then
    echo "  already exists: left as it is (edit it by hand to change a value)."
  else
    ask "  machine account login" validate_login; ans_login=$ASK
    ask "  its verified email" validate_email; ans_email=$ASK
    ask "  private key path" validate_path "~/.ssh/id_ed25519_agent_claude_$host"; ans_key=$ASK
    ask "  gh config dir for the agent" validate_gh_dir "~/.config/gh-agent"; ans_gh=$ASK
    ask "  repositories (owner/repo, comma-separated)" validate_repos; ans_repos=$ASK
    ask "  commit author name" validate_author "Claude Code"; ans_author=$ASK
    body="# Agent identity for this machine. Read by apply-agent-identity.sh; never committed.
login=$ans_login
email=$ans_email
ssh_key=$ans_key
gh_config_dir=$ans_gh
repos=$ans_repos
author_name=$ans_author"
    echo
    echo "  $cfg_file would contain:"
    printf '%s\n' "$body" | sed 's/^/    /'
    if confirm "  create the directory and this file (mode 600)?"; then
      dir=$(dirname "$cfg_file")
      mkdir -p -m 700 "$dir" || die "cannot create $dir"
      ( set -C; umask 077; printf '%s\n' "$body" >"$cfg_file" ) || die "cannot create $cfg_file (it may have appeared meanwhile); nothing overwritten"
      echo "  created $cfg_file"
    else
      echo "  skipped: no file was created."
    fi
  fi
  if [ ! -f "$cfg_file" ]; then
    echo; echo "Without the config file the rest cannot continue. Re-run --setup when ready."
    return 0
  fi
  parse_config >/dev/null
  chk_value login validate_login >/dev/null; chk_value ssh_key validate_path >/dev/null
  chk_value gh_config_dir validate_gh_dir >/dev/null; chk_value repos validate_repos >/dev/null
  if [ "$target" = codex ]; then
    if [ "$line_codex_ssh_key" != 0 ]; then
      chk_value codex_ssh_key validate_codex_key >/dev/null
    fi
    chk_value email validate_email >/dev/null
    [ "$line_codex_login" = 0 ] || chk_value codex_login validate_login >/dev/null
    [ "$line_codex_email" = 0 ] || chk_value codex_email validate_email >/dev/null
    [ "$line_codex_gh_config_dir" = 0 ] || chk_value codex_gh_config_dir validate_gh_dir >/dev/null
    codex_effective >/dev/null
  elif [ "$target" = agy ]; then
    if [ "$line_agy_ssh_key" != 0 ]; then
      chk_value agy_ssh_key validate_agy_key >/dev/null
    fi
  fi
  if [ "$valid_login" != 1 ] || [ "$valid_ssh_key" != 1 ] || [ "$valid_gh_config_dir" != 1 ] \
    || { [ "$target" = codex ] && [ "$valid_email" != 1 ]; } \
    || { [ "$target" = codex ] && [ "$valid_codex_ssh_key" != 1 ]; } \
    || { [ "$target" = agy ] && [ "$valid_agy_ssh_key" != 1 ]; }; then
    echo; echo "The config file has problems that need editing by hand; the check below lists them."
    echo
    run_checks; print_next "run without --check to apply"
    [ "$problems" = 0 ]; return
  fi
  key_path=$(expand_path "$cfg_ssh_key"); cfg_gh=$(expand_path "$cfg_gh_config_dir")
  skey=$key_path
  [ "$target" != codex ] || { ckey_path=$(expand_path "$cfg_codex_ssh_key"); skey=$ckey_path; }
  [ "$target" != agy ] || { akey_path=$(expand_path "$cfg_agy_ssh_key"); skey=$akey_path; }
  pub=$skey.pub

  echo
  echo "== Step 2 of 5: $([ "$target" = codex ] && echo "Codex's own" || { [ "$target" = agy ] && echo "agy's own" || echo "this machine's"; }) SSH key ($skey)"
  if [ -e "$skey" ] || [ -L "$skey" ]; then
    echo "  the key file already exists: left untouched, never overwritten."
  elif [ -e "$pub" ] || [ -L "$pub" ]; then
    echo "  $pub exists but $skey does not. Not generating: ssh-keygen would overwrite that .pub."
    echo "  Move $pub away, or point $([ "$target" = codex ] && echo codex_ssh_key || { [ "$target" = agy ] && echo agy_ssh_key || echo ssh_key; }) at the matching private key, then re-run."
  else
    comment="$cfg_login@$host"
    [ "$target" != codex ] || comment="$cfg_login@$host-codex"
    [ "$target" != agy ] || comment="agy-$host"
    echo "  will run: ssh-keygen -t ed25519 -N '' -C $comment -f $skey"
    echo "  (no passphrase: the agent runs unattended; the key is mode 600 and works for one account only)"
    if confirm "  generate it?"; then
      mkdir -p -m 700 "$(dirname "$skey")" || die "cannot create $(dirname "$skey")"
      ssh-keygen -t ed25519 -N '' -C "$comment" -f "$skey" >/dev/null || die "ssh-keygen failed; nothing else was changed"
      echo "  generated $skey and $pub"
    else
      echo "  skipped: no key was generated."
    fi
  fi

  echo
  echo "== Step 3 of 5: the key on the machine account's GitHub profile"
  if [ -f "$skey" ] && command -v ssh >/dev/null; then
    probe_ssh "$skey"
    if [ "$ssh_state" = hi ] && [ "$(lc "$ssh_who")" = "$(lc "$cfg_login")" ]; then
      echo "  GitHub already answers \"Hi $ssh_who!\" for this key: nothing to add."
    elif [ -f "$pub" ]; then
      echo "  Sign in to GitHub as $cfg_login (not as yourself), then:"
      echo "    Settings -> SSH and GPG keys -> New SSH key (https://github.com/settings/ssh/new)"
      echo "  Paste this public key:"
      sed 's/^/    /' "$pub"
      pause "  Press Enter when it is added."
    else
      echo "  $pub is missing; create it with: ssh-keygen -y -f $(q "$skey") >$(q "$pub")"
    fi
  else
    echo "  no key file yet: nothing to add."
  fi

  echo
  echo "== Step 4 of 5: gh logged in as the machine account"
  if command -v gh >/dev/null; then
    probe_gh
    if [ "$gh_state" = ok ] && [ "$(lc "$gh_who")" = "$(lc "$cfg_login")" ]; then
      echo "  $cfg_gh is already logged in as $gh_who$([ "$target" = codex ] || [ "$target" = agy ] && echo " (the login is shared with Claude Code)"): nothing to do."
    else
      echo "  Run this in another terminal and sign in as $cfg_login, not as yourself:"
      echo "    $(gh_login_cmd "$cfg_gh")"
      pause "  Press Enter when it is done."
    fi
  else
    echo "  gh is not installed. Install it (brew install gh, or see https://cli.github.com), then re-run --setup."
    echo "  Continuing to the full check, which lists everything still open."
  fi

  echo
  echo "== Step 5 of 5: the machine account on each repository"
  if [ "$gh_state" = ok ] && [ "$(lc "$gh_who")" = "$(lc "$cfg_login")" ] && [ "$valid_repos" = 1 ]; then
    gh_ok=1; problems=0; next_step=0
    chk_repos
    if [ "$problems" -gt 0 ]; then
      echo "  Do what the fix line says (invite the account as Write, or accept the invitation as $cfg_login)."
      pause "  Press Enter when done; the full check below will look again."
    fi
  else
    echo "  skipped: needs the gh login above first, and valid repos in the config."
  fi

  echo
  echo "== The full check"
  run_mode=check
  run_checks
  print_next "run without --check to apply"
  [ "$problems" = 0 ]
}

setup_main() {
  if [ ! -t 0 ]; then
    die "--setup is interactive and needs a terminal, but stdin is not one. Run it yourself: bash $self --setup$([ "$target" = codex ] && echo " --codex")$([ "$target" = agy ] && echo " --agy")"
  fi
  setup_steps
}

# --- main ---------------------------------------------------------------------------------------------------

init() {
  command -v jq >/dev/null || die "jq is required"
  command -v git >/dev/null || die "git is required"
  [ -n "${HOME:-}" ] || die "HOME is not set"
  self="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
  cfg_file="${JARVIS_AGENT_IDENTITY_FILE:-$HOME/.Jarvis/config-local/agent-identity}"
  claude_home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
  settings=$(resolve_links "$claude_home/settings.json")
  record="$claude_home/agent-identity.applied.json"
  codex_home="${CODEX_HOME:-$HOME/.codex}"
  codex_cfg=$(resolve_links "$codex_home/config.toml")
  cg_file="$codex_home/agent-identity.gitconfig"
  cg_record="$codex_home/agent-identity.applied.json"
  agy_home="${AGY_CONFIG_DIR:-$HOME/.gemini/config}"
  agy_wrapper="$agy_home/bin/agy"
  agy_record="$agy_home/agent-identity.applied.json"
  sw_record="$claude_home/agent-identity.require.json"
  cg_script="$(dirname "$self")/apply-codex-guard.sh"
}

main() {
  local mode=apply have_mode=0 have_target=0 a
  for a in "$@"; do
    case $a in
      --offline) offline=1 ;;
      --codex) [ "$have_target" = 0 ] || { usage >&2; exit 2; }; have_target=1; target=codex ;;
      --agy)   [ "$have_target" = 0 ] || { usage >&2; exit 2; }; have_target=1; target=agy ;;
      --check|--setup|--unapply|--require|--unrequire|-h|--help)
        [ "$have_mode" = 0 ] || { usage >&2; exit 2; }
        have_mode=1
        case $a in
          --check) mode=check ;;
          --setup) mode=setup ;;
          --unapply) mode=unapply ;;
          --require) mode=require ;;
          --unrequire) mode=unrequire ;;
          *) usage; exit 0 ;;
        esac ;;
      *) usage >&2; exit 2 ;;
    esac
  done
  case $mode in require|unrequire) [ "$have_target" = 0 ] || { usage >&2; exit 2; } ;; esac
  [ "$offline" = 0 ] || [ "$mode" = check ] || { usage >&2; exit 2; }
  # cleanup reads tmpfiles and tmpdirs one path per line: a newline in a path would split it and
  # remove its first part. TMPDIR is checked here; the paths a temporary file is made beside, once
  # init has set them. Nothing is created before either check.
  case ${TMPDIR:-} in *$'\n'*) die "TMPDIR contains a newline" ;; esac
  trap cleanup EXIT
  init
  local v
  for v in cfg_file settings record codex_cfg cg_file cg_record sw_record agy_wrapper agy_record; do
    case ${!v} in *$'\n'*) die "$v contains a newline (check CLAUDE_CONFIG_DIR, CODEX_HOME, AGY_CONFIG_DIR, HOME, JARVIS_AGENT_IDENTITY_FILE and the targets of links to them)" ;; esac
  done
  run_mode=$mode
  case $mode in
    require) do_require; exit $? ;;
    unrequire) do_unrequire; exit $? ;;
    unapply)
      local urc
      if [ "$target" = codex ]; then do_unapply_codex; urc=$?
      elif [ "$target" = agy ]; then do_unapply_agy; urc=$?
      else do_unapply; urc=$?; fi
      [ "$urc" != 0 ] || [ "$target" = agy ] || note_switch_stays
      exit "$urc" ;;
    setup) setup_main; exit $? ;;
  esac
  run_checks
  finish_checks
  if [ "$problems" -gt 0 ]; then
    echo "apply-agent-identity: $problems problem(s) to fix"
    [ "$mode" = check ] || echo "apply-agent-identity: nothing was written"
    exit 1
  fi
  if [ "$mode" = check ]; then
    if [ "$warns" -gt 0 ]; then
      echo "apply-agent-identity: all checks passed ($warns warning(s))"
    else
      echo "apply-agent-identity: all checks passed"
    fi
    exit 0
  fi
  if [ "$target" = codex ]; then do_apply_codex
  elif [ "$target" = agy ]; then do_apply_agy
  else do_apply; fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
