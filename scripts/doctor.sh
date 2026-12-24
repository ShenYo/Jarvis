#!/usr/bin/env bash
# One command that shows whether this machine's agent setup is intact.
#
# It runs the checks that otherwise have to be remembered one by one, and prints
# one result line per check, then a summary and the next command:
#
#   bridge          sync-personal-skills.sh --check   every Skill linked, none wrong-target
#   skill-lock      scripts/check-skill-lock.sh       vendored Skills match their lock, committed
#                   and in the working tree (git status of .agents/skills is empty)
#   claude-guard    apply-claude-guard.sh --check     the installed guard is the repo's
#   codex-guard     apply-codex-guard.sh --check      same for Codex, and Codex trusts it
#   agy-guard       apply-agy-guard.sh --check        same for agy
#   statusline      apply-statusline.sh --check       installed statusline matches repo's for each CLI
#   dup-skills      Skill names this machine offers Claude Code from more than one provider: personal
#                   Skills, enabled plugins, and the Skills Anthropic syncs to ~/.claude (read from disk)
#   dup-codex       the same for Codex: ~/.codex/skills and its .system Skills
#   dup-agy         the same for agy: ~/.agents/skills (read natively), ~/.gemini/config/skills
#                   and ~/.gemini/config/plugins/*/skills
#   identity        apply-agent-identity.sh --check   optional; includes SSH and gh (network);
#                   only "state: applied" is ok
#   identity-codex  apply-agent-identity.sh --check --codex
#   identity-agy    apply-agent-identity.sh --check --agy
#   live-callback   always UNVERIFIED: no static check proves a running session calls the hook
# It does not run the `core.hooksPath` check of the setup guide.
#
# Result words, one at the start of each line so they can be grepped:
#   ok          the check passed
#   PROBLEM     the check failed; the lines after it name the fix
#   skipped     not applicable here (Codex not installed; identity not configured: optional)
#   UNVERIFIED  could not be established by a static check, or passed with a warning; also a Skill name
#               offered twice, which a static check cannot prove the agent shows twice, and which only a
#               person can resolve (remove the vendored Skill, or disable a plugin)
#   ERROR       the check itself could not run (it exited 2); doctor then exits 2
# Only PROBLEM makes the exit status 1. UNVERIFIED does not: read those lines.
#
# --quick is for the start of a session (the SessionStart hook runs it): the three guards, and the record
# and switch of each identity that was applied or switched on (or left files behind without its record),
# all read from this machine (no network).
# It prints nothing when there is no problem, and one line naming each problem and its fix otherwise. It
# leaves out the bridge, skill-lock, statusline, duplicate-name and live-callback checks, says nothing
# about what is only UNVERIFIED, and does not check the SSH key, gh login or repository access.
#
# It repairs nothing and writes no file of its own. One exception it cannot
# remove: the identity check's SSH probe uses StrictHostKeyChecking=accept-new,
# so on first contact OpenSSH adds github.com to ~/.ssh/known_hosts. It honours
# the environment of the scripts it runs (HOME, CODEX_HOME, CLAUDE_CONFIG_DIR,
# JARVIS_AGENT_IDENTITY_FILE).
#
# Not installed is a state of its own: when nothing of Jarvis is here (no ~/.agents link, guard or identity
# record, switch, guard hook copy or hook entry, or bridge link; the list is at "Not installed means" below),
# doctor prints one line saying so, with the setup guide, and exits 0, without running a check. Any one of
# them present is an install, whole or partial, and the checks run as usual.
#
# Usage: doctor.sh [--quick]
#   Exit: 0 no problem, or not installed; 1 at least one PROBLEM; 2 usage or internal error.
set -uo pipefail

usage() { sed -n '/^# Usage:/,/2 usage or internal error/s/^# \{0,1\}//p' "$0"; }

quick=0
case "${1-}" in
  "") ;;
  --quick) quick=1 ;;
  -h|--help) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { usage >&2; exit 2; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd) || exit 2
for f in sync-personal-skills.sh scripts/check-skill-lock.sh scripts/apply-claude-guard.sh \
         scripts/apply-codex-guard.sh scripts/apply-agy-guard.sh scripts/apply-statusline.sh \
         scripts/apply-agent-identity.sh; do
  [ -f "$here/$f" ] || { echo "doctor: $here/$f is missing" >&2; exit 2; }
done

codex_home="${CODEX_HOME:-$HOME/.codex}"
claude_home="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
agy_home="${AGY_CONFIG_DIR:-$HOME/.gemini/config}"
identity_file="${JARVIS_AGENT_IDENTITY_FILE:-$HOME/.Jarvis/config-local/agent-identity}"

# Not installed means nothing of Jarvis is here. Every check below would only say "absent", so say that
# once and stop. Any one of these present is an install, partial or whole, which the checks below judge
# as they always have:
#   the ~/.agents link (dangling or not; a real directory or file there is not ours), the guard's record,
#   either identity record, the identity switch (its record, the environment, the settings env, the Codex
#   hook's --require-identity), a guard hook copy in the Claude config directory, a settings.json hook
#   command naming one, ~/.claude/CLAUDE.md, $CODEX_HOME/AGENTS.md or ~/.gemini/config/AGENTS.md as a link into a Jarvis checkout,
#   and any link in ~/.claude/skills or $CODEX_HOME/skills that resolves, or dangles, into one.
# The identity config file is the person's own and is not evidence. The link spelling alone counts only when
# ~/.agents is absent or a link; with a real ~/.agents the link must resolve into a Jarvis checkout. Without jq the settings cannot be
# read, so doctor does not claim "not installed" and runs the checks, which report the missing jq.
here_p=$(cd -P "$here" 2>/dev/null && pwd -P) || here_p=$here
jarvis_link() { # <path> <glob a bridge link's target text matches>
  local t base r
  [ -L "$1" ] || return 1
  t=$(readlink "$1")
  # The spelling of the bridge's targets counts only while ~/.agents is Jarvis's (absent, or a link). A real
  # ~/.agents is another tool's, say a skills CLI's, and its links are judged by where they lead.
  if [ -L "$HOME/.agents" ] || [ ! -e "$HOME/.agents" ]; then case $t in $2) return 0 ;; esac; fi
  case $t in /*) base=$t ;; *) base="$(dirname "$1")/$t" ;; esac
  r="$(cd -P "$(dirname "$base")" 2>/dev/null && pwd -P)/$(basename "$base")"
  case $r in "$here_p"/*) return 0 ;; esac
  return 1
}
installed=0
if ! command -v jq >/dev/null; then installed=1; fi
for p in "$claude_home/claude-guard.applied.json" "$claude_home/agent-identity.applied.json" \
         "$codex_home/agent-identity.applied.json" "$agy_home/agent-identity.applied.json" \
         "$claude_home/agent-identity.require.json" \
         "$HOME/.claude/agent-identity.require.json" \
         "$claude_home/hooks/claude-guard.py" "$claude_home/hooks/jarvis-session-notes.py" \
         "$claude_home/hooks/jarvis-shell-syntax.py" "$claude_home/hooks/jarvis-review-round.py" \
         "$claude_home/hooks/jarvis-doctor.py" \
         "$HOME/.gemini/config/hooks/jarvis-guard.py" \
         "$HOME/.gemini/config/hooks/jarvis-session-notes.py" \
         "$HOME/.gemini/config/hooks/jarvis-agy-idle.py"; do
  { [ -e "$p" ] || [ -L "$p" ]; } && installed=1
done
[ -L "$HOME/.agents" ] && installed=1
[ "${JARVIS_REQUIRE_AGENT_IDENTITY:-}" = 1 ] && installed=1
jarvis_link "$HOME/.claude/CLAUDE.md" '*.agents/AGENTS.md' && installed=1
jarvis_link "$codex_home/AGENTS.md" '*.agents/AGENTS.md' && installed=1
jarvis_link "$HOME/.gemini/config/AGENTS.md" '*.agents/AGENTS.md' && installed=1
if [ "$installed" = 0 ]; then
  for d in "$HOME/.claude/skills" "$codex_home/skills"; do
    [ -d "$d" ] || continue
    while IFS= read -r l; do
      jarvis_link "$l" '*.agents/skills/*' && { installed=1; break; }
    done < <(find -H "$d" -mindepth 1 -maxdepth 1 -type l 2>/dev/null)
  done
fi
if [ "$installed" = 0 ] && [ -f "$claude_home/settings.json" ]; then
  jq -e '(.env.JARVIS_REQUIRE_AGENT_IDENTITY == "1") or
         ([.. | strings | select(test("hooks/(claude-guard|jarvis-session-notes|jarvis-shell-syntax|jarvis-review-round|jarvis-doctor)\\.py"))] | length > 0)' \
    "$claude_home/settings.json" >/dev/null 2>&1 && installed=1
fi
if [ "$installed" = 0 ] && [ -e "$codex_home/hooks.json" ] && [ "$(jq -r '
    def own_h: (.command? // "") | contains("/hooks/jarvis-guard.py");
    [(.hooks.PreToolUse // [])[] | .hooks[]? | select(own_h)] | first
    | if . == null then "none"
      elif ((.command // "") | [splits("[ \t]+")] as $w | ($w | index("--codex")) as $i
            | $i != null and (($w[$i + 1:]) | index("--require-identity") != null)) then "on"
      else "off" end' "$codex_home/hooks.json" 2>/dev/null)" = on ]; then
  installed=1
fi
if [ "$installed" = 0 ] && [ -e "$HOME/.gemini/config/hooks.json" ]; then
  jq -e '."jarvis-guard" != null' "$HOME/.gemini/config/hooks.json" >/dev/null 2>&1 && installed=1
fi
if [ "$installed" = 0 ]; then
  [ "$quick" = 0 ] || exit 0
  echo "doctor: Jarvis is not installed on this machine (no ~/.agents link, guard, bridge link, hook copy or identity record). Next: see docs/setup-new-machine.md"
  if [ -e "$codex_home/hooks/jarvis-guard.py" ]; then
    echo "note: the Codex guard is still installed ($codex_home/hooks/jarvis-guard.py); it has no uninstaller, see docs/uninstall.md"
  fi
  exit 0
fi

n_ok=0 n_problem=0 n_skipped=0 n_unverified=0 n_error=0
first_fix="" first_error=""
out="" rc=0 checkfix=""
found="" unrun=""   # --quick: each problem with its fix, and each check that could not run

result() { # <word> <name> <text>
  [ "$quick" = 1 ] || printf '%-11s %-15s %s\n' "$1" "$2" "$3"
  case $1 in
    ok) n_ok=$((n_ok + 1)) ;;
    PROBLEM) n_problem=$((n_problem + 1)) ;;
    skipped) n_skipped=$((n_skipped + 1)) ;;
    UNVERIFIED) n_unverified=$((n_unverified + 1)) ;;
    ERROR) n_error=$((n_error + 1)) ;;
  esac
}

# detail <captured output> <grep -E pattern or empty>: indented excerpt. Control
# characters are removed first, C0 and the C1 range (U+0080-U+009F as UTF-8): output
# can carry a Skill's name, which is not trusted not to move the cursor or rewrite
# the screen.
detail() {
  local line count=0
  [ "$quick" = 0 ] || return 0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case $line in "OK  "*|*"already carry the guard"*|*"switch is "*) continue ;; esac   # what passed is not the news
    if [ -n "${2-}" ]; then printf '%s\n' "$line" | grep -Eq "$2" || continue; fi
    count=$((count + 1))
    [ "$count" -le 6 ] || { printf '%-11s %-15s %s\n' "" "" "  | ..."; break; }
    printf '%-11s %-15s %s\n' "" "" "  | $line"
  done <<<"$(printf '%s\n' "$1" | LC_ALL=C tr -d '\000-\010\013-\037\177' |
             LC_ALL=C sed "s/$(printf '\302')[$(printf '\200')-$(printf '\237')]//g")"
}

what() { # <check name>: what is wrong when it is a PROBLEM, for the one line of --quick
  case $1 in
    claude-guard) echo "the installed Claude Code guard is missing or out of date" ;;
    codex-guard) echo "the Codex guard is missing or out of date, or Codex does not run it" ;;
    agy-guard) echo "the installed agy guard is missing or out of date" ;;
    identity) echo "the Claude Code agent identity or its switch is not as recorded" ;;
    identity-codex) echo "the Codex agent identity or its switch is not as recorded" ;;
    identity-agy) echo "the agy agent identity is not as recorded" ;;
    *) echo "$1" ;;
  esac
}

problem() { # <name> <text> <fix command> <captured output> [<grep -E pattern for the excerpt>]
  result PROBLEM "$1" "$2"
  detail "$4" "${5-}"
  [ "$quick" = 1 ] || printf '%-11s %-15s %s\n' "" "" "fix: $3"
  found="$found${found:+; }$(what "$1") (fix: $3)"
  [ -n "$first_fix" ] || first_fix=$3
}

failed_to_run() { # <name> <captured output>
  result ERROR "$1" "could not run (exit $rc); this is an error of the check, not a finding about the machine"
  detail "$2"
  [ -n "$first_error" ] || first_error=$1
  unrun="$unrun${unrun:+, }$1"
}

warn_pattern='^WARN  |: WARN:'

# Each line apply-codex-guard.sh --check prints for a hook or a hooks.json that is not as it should be.
codex_drift='apply-codex-guard: .*\(differs from\|is a link, not a copy\|is a directory, or a link to one\|resolves inside this checkout\)'

# A trust that could not be read, and nothing else wrong: no python3 with tomllib, or a hook entry key
# the hash formula does not know. A config.toml that does not parse is not in this set, because its
# message names neither of the two: that is a fault.
unverifiable_only() { # <captured output>
  printf '%s\n' "$1" | grep -q 'UNVERIFIABLE' &&
  printf '%s\n' "$1" | grep -q 'needs a python3 with tomllib\|hash formula does not know' &&
  ! printf '%s\n' "$1" | grep -q "$codex_drift"'\|trust: UNTRUSTED\|trust: DISABLED\|trust: NOT-INSTALLED'
}

# judge <name> <ok text> <fix> <kind>: classify $out and $rc of the check just run.
#   kind guard    the Codex guard: UNVERIFIED when trust is unverifiable and nothing else is wrong
#   kind identity the identity checks: only "state: applied" is ok
#   kind plain    everything else
judge() {
  local name=$1 okmsg=$2 fix=$3 kind=$4 state warns
  if [ "$rc" = 2 ]; then failed_to_run "$name" "$out"; return; fi
  if [ "$rc" = 0 ]; then
    state=$(printf '%s\n' "$out" | sed -n 's/^apply-agent-identity: state: //p' | head -1)
    warns=$(printf '%s\n' "$out" | grep -E "$warn_pattern")
    if [ "$kind" = identity ] && [ "$state" != applied ]; then
      problem "$name" "every check passes, but the identity is not applied (state: ${state:-unknown})" "$fix" "$out"
    elif printf '%s\n' "$warns" | grep -q '^WARN  agent-identity switch:'; then
      # Definite: the switch is on in one runtime and not the other, or a record outlives its setting. Not a gap in
      # what could be checked, so it is a finding. Other warnings say something was not checked (rulesets,
      # network): UNVERIFIED, and so is any warning whose text is not known here.
      problem "$name" "the agent-identity switch is inconsistent" "$checkfix" "$out" '^WARN  agent-identity switch:'
    elif [ -n "$warns" ]; then
      result UNVERIFIED "$name" "passes, with $(printf '%s\n' "$warns" | grep -c .) warning(s); first: $(printf '%s\n' "$warns" | head -1 |
        sed 's/^WARN  //; s/^[^:]*: WARN: //' | LC_ALL=C tr -d '\000-\037\177' | cut -c1-110)"
      detail "$out" "$warn_pattern"
    else
      result ok "$name" "$okmsg"
    fi
    return
  fi
  if [ "$kind" != plain ] && [ "$rc" = 1 ] && unverifiable_only "$out"; then
    if [ "$kind" = guard ]; then
      result UNVERIFIED "$name" "whether Codex trusts the guard could not be read; the rest passes"
      detail "$out" 'UNVERIFIABLE'
      return
    fi
    # identity-codex: the only failing lines are about tomllib, and the Codex identity was applied before (its
    # record exists). Without the record, the identity was never applied: that is a finding, not a gap.
    if [ -e "$codex_home/agent-identity.applied.json" ] &&
       [ "$(printf '%s\n' "$out" | grep -c '^\(WRONG\|MISSING\)  ')" = \
         "$(printf '%s\n' "$out" | grep '^\(WRONG\|MISSING\)  ' | grep -c 'tomllib')" ]; then
      result UNVERIFIED "$name" "$codex_home/config.toml could not be parsed (no python3 with tomllib), so the Codex identity in it went unchecked"
      detail "$out" 'tomllib'
      return
    fi
    if [ ! -e "$codex_home/agent-identity.applied.json" ]; then
      why="Codex's trust of the guard could not be read"
      ! printf '%s\n' "$out" | grep -q 'tomllib' || why="config.toml cannot be parsed here: no python3 with tomllib"
      problem "$name" "the Codex identity is not applied (and $why)" \
        "bash $here/scripts/apply-agent-identity.sh --codex" "$out"
      return
    fi
  fi
  if [ "$name" = codex-guard ] && ! printf '%s\n' "$out" | grep -q "$codex_drift" &&
     printf '%s\n' "$out" | grep -q 'trust: \(UNTRUSTED\|DISABLED\)'; then
    fix="open /hooks in Codex and trust (or enable) the Jarvis guard; the installed guard itself is current"
  fi
  [ "$kind" != identity ] || fix=$checkfix   # a failing identity check: what to do is in its own fix: lines
  problem "$name" "exit $rc" "$fix" "$out"
}

# check <name> <ok text> <fix> <kind> <command...>
# --quick only starts the command here, so that all the checks run at once (a session is waiting); collect
# judges them afterwards, in the order they were started. Each check's output and exit status come back over
# a pipe of its own (descriptors 3 and up; bash 3.2 cannot choose one), so doctor writes no file to pass
# them on (the checks themselves still use temporary files).
n_started=0
check() {
  local name=$1 okmsg=$2 fix=$3 kind=$4
  shift 4
  if [ "$quick" = 1 ]; then
    started_name[n_started]=$name started_ok[n_started]=$okmsg started_fix[n_started]=$fix
    started_kind[n_started]=$kind started_checkfix[n_started]=$checkfix
    eval "exec $((n_started + 3))< <(\"\$@\" 2>&1 </dev/null; printf '\\n%s' \$?)"
    n_started=$((n_started + 1))
    return
  fi
  out=$("$@" 2>&1 </dev/null); rc=$?
  judge "$name" "$okmsg" "$fix" "$kind"
}

collect() {
  local i=0
  while [ "$i" -lt "$n_started" ]; do
    out=$(eval "cat <&$((i + 3))")
    rc=${out##*$'\n'} out=${out%$'\n'*}
    checkfix=${started_checkfix[i]}
    judge "${started_name[i]}" "${started_ok[i]}" "${started_fix[i]}" "${started_kind[i]}"
    i=$((i + 1))
  done
}

# The blocks under this condition are the full run's only; --quick runs the guards and the identities.
if [ "$quick" = 0 ]; then
echo "doctor: checking the agent setup of this machine (changes nothing; see the header for one SSH exception)"

check bridge "every Skill is linked into every installed tool, none points at the wrong target" \
  "bash $here/sync-personal-skills.sh   (an entry reported CONFLICT must be moved away first)" plain \
  bash "$here/sync-personal-skills.sh" --check

# The lock check reads HEAD; agents read the working tree, so a patched or untracked file in a Skill is a
# finding too. GIT_OPTIONAL_LOCKS=0 keeps git status from refreshing (writing) the index.
out=$(bash "$here/scripts/check-skill-lock.sh" 2>&1 </dev/null); rc=$?
if [ "$rc" = 0 ]; then
  # Skills the lock check exempts as maintained here (it names them in `maintained=`) have no lock to differ from.
  excl=()
  for m in $(sed -n 's/^maintained="\(.*\)"$/\1/p' "$here/scripts/check-skill-lock.sh"); do
    excl=(${excl[@]+"${excl[@]}"} ":(exclude).agents/skills/$m")
  done
  dirty=$(GIT_OPTIONAL_LOCKS=0 git -C "$here" status --porcelain -- .agents/skills ${excl[@]+"${excl[@]}"} 2>&1 </dev/null); grc=$?
  if [ "$grc" != 0 ]; then
    rc=$grc; failed_to_run skill-lock "$dirty"
  elif [ -n "$dirty" ]; then
    rc=1
    problem skill-lock "a Skill in the working tree differs from what is committed (and locked)" \
      "git -C $here status --short -- .agents/skills; restore it from git or update it through its CLI, never patch it (see AGENTS.md)" "$dirty"
  else
    result ok skill-lock "every Skill matches its lock entry or is maintained here, committed and in the working tree"
  fi
else
  judge skill-lock "" "restore the Skill from git or update it through its CLI, never patch it (see AGENTS.md)" plain
fi
fi # full run only

check claude-guard "the installed guard is the repository's" \
  "bash $here/scripts/apply-claude-guard.sh" plain \
  bash "$here/scripts/apply-claude-guard.sh" --check

if [ -d "$codex_home" ]; then
  check codex-guard "the installed guard is the repository's and Codex trusts it" \
    "bash $here/scripts/apply-codex-guard.sh   (then open /hooks in Codex and trust the guard)" guard \
    bash "$here/scripts/apply-codex-guard.sh" --check
else
  result skipped codex-guard "Codex is not set up ($codex_home does not exist)"
fi

if [ -d "$HOME/.gemini/config" ]; then
  check agy-guard "the installed guard is the repository's" \
    "bash $here/scripts/apply-agy-guard.sh" plain \
    bash "$here/scripts/apply-agy-guard.sh" --check
else
  result skipped agy-guard "agy is not set up ($HOME/.gemini/config does not exist)"
fi

if [ "$quick" = 0 ]; then
check statusline "the installed statusline matches the repository's for each installed CLI" \
  "bash $here/scripts/apply-statusline.sh" plain \
  bash "$here/scripts/apply-statusline.sh" --check

# A Skill name offered by two providers costs context twice and lets the wrong copy trigger. The name is the
# `name:` of the SKILL.md frontmatter, else its directory name. Only what is on disk is read: personal Skills,
# the plugins enabled in the user settings.json (every installed version of one plugin counts once), and the
# Skills Anthropic syncs under ~/.claude/{skills,plugins}/synced. Project Skills and enabled-plugin settings
# in a project's own settings are not read. Codex plugin Skills under ~/.codex/plugins are not read either, so
# dup-codex says so in its ok text. Everything on disk counts: turning off a synced plugin or bundle may leave its
# files on disk, so the line may not clear, and a person then reads it as known. A finding is UNVERIFIED, never PROBLEM.
# Limitation: skills_in reads depth-1 <dir>/*/SKILL.md only; deeper layouts are not scanned by any dup-* check.
skills_in() { # <provider> <dir>: one "<name><TAB><provider>" line per <dir>/*/SKILL.md
  local f n
  for f in "$2"/*/SKILL.md; do
    [ -f "$f" ] || continue
    n=$(awk '{ sub(/\r$/, "") } NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } /^name:/ { sub(/^name:[ \t]*/, ""); gsub(/["\047]/, ""); print; exit }' "$f")
    [ -n "$n" ] || n=$(basename "$(dirname "$f")")
    printf '%s\t%s\n' "$(printf '%s' "$n" | LC_ALL=C tr -d '\t\r')" "$1"
  done
}
# report_dups <check name> <fix text> [<ok note>]: reads the "<name><TAB><provider>" lines on stdin
report_dups() {
  local lines dups total
  lines=$(LC_ALL=C sort -u)
  total=$(printf '%s\n' "$lines" | cut -f1 | LC_ALL=C sort -u | grep -c .)
  dups=$(printf '%s\n' "$lines" | awk -F'\t' '
    $1 == n { ps = ps ", " $2; c++; next }
    { if (c > 1) print n ": " ps; n = $1; ps = $2; c = 1 }
    END { if (c > 1) print n ": " ps }')
  if [ -z "$dups" ]; then
    result ok "$1" "no Skill name is offered by more than one provider ($total names${3:+; $3})"
    return
  fi
  result UNVERIFIED "$1" "$(printf '%s\n' "$dups" | grep -c .) Skill name(s) offered by more than one provider"
  detail "$dups"
  printf '%-11s %-15s %s\n' "" "" "next: $2"
}

claude_skills="$(skills_in personal "$claude_home/skills")"$'\n'
for d in "$claude_home"/skills/synced/*/; do
  [ -d "$d" ] && claude_skills="$claude_skills$(skills_in "Anthropic synced Skill" "${d%/}")"$'\n'
done
for d in "$claude_home"/plugins/synced/*/*/; do
  [ -d "${d}skills" ] && claude_skills="$claude_skills$(skills_in "Anthropic synced plugin $(basename "$d")" "${d}skills")"$'\n'
done
dup_unread=""
if [ -f "$claude_home/plugins/installed_plugins.json" ] && [ -f "$claude_home/settings.json" ]; then
  if ! enabled=$(jq -r '(.enabledPlugins // {}) | to_entries[] | select(.value == true) | .key' "$claude_home/settings.json" 2>/dev/null); then
    dup_unread="settings.json could not be read (jq missing or not JSON), so plugin Skills went unchecked"
  elif ! jq -e . "$claude_home/plugins/installed_plugins.json" >/dev/null 2>&1; then
    dup_unread="installed_plugins.json could not be read (jq missing or not JSON), so plugin Skills went unchecked"
  else
    while IFS= read -r key; do
      [ -n "$key" ] || continue
      while IFS= read -r ip; do
        [ -n "$ip" ] || continue
        claude_skills="$claude_skills$(skills_in "plugin $key" "$ip/skills")"$'\n'
      done < <(jq -r --arg k "$key" '.plugins[$k][]?.installPath // empty' "$claude_home/plugins/installed_plugins.json")
    done <<<"$enabled"
  fi
fi
printf '%s' "$claude_skills" | grep -q . || claude_skills=$'\n'
if [ -n "$dup_unread" ]; then
  result UNVERIFIED dup-skills "$dup_unread"
else
  report_dups dup-skills \
    "keep one copy: remove the vendored Skill (a reviewed Git change; see docs/maintenance.md#remove) and rerun sync-personal-skills.sh (a normal run prunes owned dangling bridge links; --check only reports them), or disable the plugin or bundle that offers the other (never edit a vendored Skill); a synced plugin or bundle turned off may leave its files on disk, so this line may not clear: read it as known" < <(printf '%s' "$claude_skills" | grep .)
fi

if [ -d "$codex_home/skills" ]; then
  report_dups dup-codex "keep one copy: remove the vendored Skill (a reviewed Git change; see docs/maintenance.md#remove) and rerun sync-personal-skills.sh (a normal run prunes owned dangling bridge links; --check only reports them), or remove the other" "Codex plugin Skills not read" < <(
    skills_in personal "$codex_home/skills"
    skills_in "Codex system Skill" "$codex_home/skills/.system"
  )
else
  result skipped dup-codex "Codex is not set up ($codex_home/skills does not exist)"
fi

if [ -d "$HOME/.gemini/config" ]; then
  report_dups dup-agy \
    "agy reads ~/.agents/skills/ natively (no Skill bridge needed); keep one copy: remove the extra link in ~/.gemini/config/skills/ or the agy plugin that offers it (never edit a vendored Skill), or read a known overlap such as Orca's links as known" \
    "agy reads ~/.agents/skills/ natively; no Skill bridge needed" < <(
    skills_in "personal (~/.agents/skills)" "$HOME/.agents/skills"
    skills_in "agy config (~/.gemini/config/skills)" "$HOME/.gemini/config/skills"
    for d in "$HOME/.gemini/config/plugins"/*/; do
      [ -d "${d}skills" ] && skills_in "agy plugin $(basename "$d")" "${d}skills"
    done
  )
else
  result skipped dup-agy "agy is not set up ($HOME/.gemini/config does not exist)"
fi
fi # full run only

# The identity is optional only when nothing of it exists: no config file, no switch, no applied record.
# A switch or a record without the file is a machine that refuses, or has kept, GitHub writes: the
# check runs and says so. A path that exists but is not a regular file is left to the check to report.
claude_evidence=0 codex_evidence=0 shared_evidence=0 claude_switch=0 codex_switch=0
{ [ -e "$identity_file" ] || [ -L "$identity_file" ]; } && shared_evidence=1
[ "${JARVIS_REQUIRE_AGENT_IDENTITY:-}" = 1 ] && claude_switch=1
jq -e '.env.JARVIS_REQUIRE_AGENT_IDENTITY == "1"' "$claude_home/settings.json" >/dev/null 2>&1 && claude_switch=1
# The require record is looked up where apply-agent-identity.sh (claude_switch_state) looks: in the Claude config
# directory and in ~/.claude. A record that cannot be read counts as on there, so any record counts here.
for rec in "$claude_home/agent-identity.require.json" "$HOME/.claude/agent-identity.require.json"; do
  { [ -e "$rec" ] || [ -L "$rec" ]; } && claude_switch=1
done
# Codex's switch is an argument of its hook command: --require-identity after --codex (as codex_switch_state reads it).
if [ -e "$codex_home/hooks.json" ] && [ "$(jq -r '
    def own_h: (.command? // "") | contains("/hooks/jarvis-guard.py");
    [(.hooks.PreToolUse // [])[] | .hooks[]? | select(own_h)] | first
    | if . == null then "none"
      elif ((.command // "") | [splits("[ \t]+")] as $w | ($w | index("--codex")) as $i
            | $i != null and (($w[$i + 1:]) | index("--require-identity") != null)) then "on"
      else "off" end' "$codex_home/hooks.json" 2>/dev/null)" = on ]; then
  codex_switch=1
fi
{ [ -e "$claude_home/agent-identity.applied.json" ] || [ -L "$claude_home/agent-identity.applied.json" ]; } && claude_evidence=1
{ [ -e "$codex_home/agent-identity.applied.json" ] || [ -L "$codex_home/agent-identity.applied.json" ]; } && codex_evidence=1
offline="" claude_lost=0
if [ "$quick" = 1 ]; then
  # An identity that was never applied is not installed, and not a problem: only its record, its switch or
  # what an apply leaves behind makes --quick check it (the last so that a lost record is noticed). The
  # config file alone does not.
  offline=--offline shared_evidence=0
  # For Claude Code the identity check passes on settings alone, so a lost record is judged here.
  [ "$claude_evidence" = 1 ] ||
    ! jq -e '.env.JARVIS_AGENT_IDENTITY != null' "$claude_home/settings.json" >/dev/null 2>&1 || claude_lost=1
  { [ -e "$codex_home/agent-identity.gitconfig" ] || [ -L "$codex_home/agent-identity.gitconfig" ] ||
    grep -q '^# >>> jarvis agent-identity:' "$codex_home/config.toml" 2>/dev/null; } && codex_evidence=1
  [ "$claude_switch" = 0 ] || claude_evidence=1
  [ "$codex_switch" = 0 ] || codex_evidence=1
else
  [ "$claude_switch$codex_switch" = 00 ] || shared_evidence=1
fi

if [ "$claude_lost" = 1 ]; then
  # An apply writes no record while every key is already in place, so the keys go first.
  problem identity "the identity is in the settings and its record is gone" \
    "remove its keys (GIT_AUTHOR_*, GIT_COMMITTER_*, GIT_SSH_COMMAND, GIT_CONFIG_*, GH_CONFIG_DIR, JARVIS_AGENT_IDENTITY) from env in $claude_home/settings.json, then bash $here/scripts/apply-agent-identity.sh" ""
elif [ "$shared_evidence" = 1 ] || [ "$claude_evidence" = 1 ]; then
  checkfix="bash $here/scripts/apply-agent-identity.sh --check   (its fix: and Next: lines say what to do)"
  check identity "the agent identity is configured, applied and reachable" \
    "bash $here/scripts/apply-agent-identity.sh" identity \
    bash "$here/scripts/apply-agent-identity.sh" --check ${offline:+"$offline"}
else
  result skipped identity "not configured (optional): no config file ($identity_file), no switch, no applied record"
fi
if [ "$shared_evidence" = 1 ] || [ "$codex_evidence" = 1 ]; then
  if [ -d "$codex_home" ]; then
    checkfix="bash $here/scripts/apply-agent-identity.sh --check --codex   (its fix: and Next: lines say what to do)"
    check identity-codex "the Codex agent identity is configured, applied and trusted" \
      "bash $here/scripts/apply-agent-identity.sh --codex" identity \
      bash "$here/scripts/apply-agent-identity.sh" --check --codex ${offline:+"$offline"}
  else
    result skipped identity-codex "Codex is not set up ($codex_home does not exist)"
  fi
else
  result skipped identity-codex "not configured (optional)"
fi
agy_evidence=0
{ [ -e "$agy_home/agent-identity.applied.json" ] || [ -L "$agy_home/agent-identity.applied.json" ]; } && agy_evidence=1
[ "$quick" = 0 ] && grep -q '^agy_ssh_key=' "$identity_file" 2>/dev/null && agy_evidence=1
# The wrapper an apply writes, known by its second line, as the wrapper itself knows it.
[ "$quick" = 1 ] && LC_ALL=C sed -n 2p "$agy_home/bin/agy" 2>/dev/null |
  grep -q '^# Managed by Jarvis apply-agent-identity.sh --agy' && agy_evidence=1
if [ "$agy_evidence" = 1 ]; then
  if [ -d "$agy_home" ] || [ -e "$agy_home/agent-identity.applied.json" ]; then
    checkfix="bash $here/scripts/apply-agent-identity.sh --check --agy   (its fix: and Next: lines say what to do)"
    check identity-agy "the agy agent identity is configured and applied" \
      "bash $here/scripts/apply-agent-identity.sh --agy" identity \
      bash "$here/scripts/apply-agent-identity.sh" --check --agy ${offline:+"$offline"}
  else
    result skipped identity-agy "agy is not set up ($agy_home does not exist)"
  fi
elif [ ! -d "$agy_home" ]; then
  result skipped identity-agy "agy is not set up ($agy_home does not exist)"
else
  result skipped identity-agy "not configured (optional: no agy_ssh_key in $identity_file, no applied record)"
fi

if [ "$quick" = 1 ]; then
  collect
  [ -n "$found$unrun" ] || exit 0
  line="doctor:"
  [ -z "$found" ] || line="$line agent setup has $n_problem problem(s): $found."
  [ -z "$unrun" ] || line="$line Could not check: $unrun (run bash $here/scripts/doctor.sh)."
  printf '%s\n' "$line" | LC_ALL=C tr -d '\000-\011\013-\037\177'
  [ -z "$unrun" ] || exit 2
  exit 1
fi

result UNVERIFIED live-callback \
  "a passing static check does not prove a running session calls the hook; see docs/guard.md, section \"Turning the switch on\" (#turning-the-switch-on)"

if [ "$n_error" -gt 0 ]; then
  echo "doctor: could not run $n_error check(s) (first: $first_error); $n_problem problem(s), $n_ok ok. Next: fix what stopped it, then run doctor again (usually jq missing, or a settings file that is not JSON)"
  exit 2
fi
if [ "$n_problem" -gt 0 ]; then
  echo "doctor: $n_problem problem(s), $n_ok ok, $n_skipped skipped, $n_unverified UNVERIFIED. Next: $first_fix"
  exit 1
fi
echo "doctor: no problem found ($n_ok ok, $n_skipped skipped, $n_unverified UNVERIFIED). Next: read each UNVERIFIED line; in a new session, confirm the guard refuses a probe command; see docs/guard.md#turning-the-switch-on"
exit 0
