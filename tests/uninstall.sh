#!/usr/bin/env bash
# Tests for scripts/uninstall.sh, the inverse of the four installers.
#
# One sandbox: a temporary HOME whose ~/.Jarvis is a link to this checkout, a
# CLAUDE_CONFIG_DIR of its own (apart from ~/.claude, as the installers use them
# apart), CODEX_HOME inside the HOME, and GIT_CONFIG_GLOBAL inside the HOME. The
# real installers bring it up, a person's own rule and a foreign link are added,
# and the uninstaller runs against it. The real home is never read or written;
# the test refuses to run when the sandbox HOME is the real one.
#
# UNINSTALL=<path> runs another script, e.g. a mutant, to show the cases fail.
#
# The sandbox is left in place; see tests/claude-guard.sh for why.
set -uo pipefail

real_home=$(cd -P "$HOME" 2>/dev/null && pwd -P) || real_home=$HOME

# Hermetic: an agent session's identity environment must not reach the scripts.
for v in $(compgen -e | grep -E '^(GIT_CONFIG_|GIT_AUTHOR_|GIT_COMMITTER_)'); do unset "$v"; done
unset GIT_SSH_COMMAND GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GH_CONFIG_DIR GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN \
  GITHUB_ENTERPRISE_TOKEN GH_HOST JARVIS_AGENT_IDENTITY JARVIS_REQUIRE_AGENT_IDENTITY CODEX_HOME CLAUDE_CONFIG_DIR \
  XDG_CONFIG_HOME JARVIS_AGENT_IDENTITY_FILE ZDOTDIR AGENT_RESUME_HOME

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
uninstall="${UNINSTALL:-$repo/scripts/uninstall.sh}"
root=$(mktemp -d "${TMPDIR:-/tmp}/uninstall-test.XXXXXX") && [ -n "$root" ] || exit 1
root=$(cd -P "$root" && pwd -P) || exit 1
H="$root/home"
if [ "$H" = "$real_home" ] || [ "$root" = "$real_home" ]; then echo "refusing: the sandbox is the real home" >&2; exit 2; fi
echo "sandbox: $root"

mkdir -p "$H/.codex" "$H/.ssh" "$H/idcfg" "$H/stub/gh-agent" "$H/stub/gh-operator" "$root/bin"
chmod 700 "$H/.ssh" "$H/idcfg"
ln -s "$repo" "$H/.Jarvis"
CFG="$root/claude-cfg"; mkdir -p "$CFG"
CX="$H/.codex"
IDENT="$H/idcfg/agent-identity"

# Every run of anything under test goes through here: nothing reads the real home.
sbx() {
  env HOME="$H" CLAUDE_CONFIG_DIR="$CFG" CODEX_HOME="$CX" GIT_CONFIG_GLOBAL="$H/.gitconfig" \
    JARVIS_AGENT_IDENTITY_FILE="$IDENT" STUB_DIR="$H/stub" PATH="$root/bin:$PATH" "$@"
}

fails=0
ok()   { echo "ok   $1"; }
bad()  { echo "FAIL $1"; fails=$((fails + 1)); [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     /' "$2" | head -20; }
expect() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name" "${log:-}"; fi; }

# ssh and gh for the identity script: the stubs tests/agent-identity.sh keeps, so there is one copy.
for t in ssh gh; do
  awk -v start="cat >\"\$root/bin/$t\" <<'EOF'" '$0 == start {f = 1; next} f && $0 == "EOF" {exit} f' \
    "$repo/tests/agent-identity.sh" >"$root/bin/$t"
  [ -s "$root/bin/$t" ] || { echo "FAIL could not take the $t stub from tests/agent-identity.sh"; exit 1; }
  chmod +x "$root/bin/$t"
done
put() { mkdir -p "$(dirname "$1")"; printf '%s' "$2" >"$1"; }
cat >"$IDENT" <<'CFG'
login=bot-agent
email=1+bot-agent@users.noreply.github.com
ssh_key=~/.ssh/agent_key
gh_config_dir=~/.config/gh-agent
repos=acme/app
codex_ssh_key=~/.ssh/codex_key
CFG
chmod 600 "$IDENT"
for k in agent_key codex_key; do
  put "$H/.ssh/$k" "FAKE PRIVATE KEY"; chmod 600 "$H/.ssh/$k"; put "$H/.ssh/$k.pub" "ssh-ed25519 AAAAFAKE bot-agent"
done
st="$H/stub"
put "$st/ssh.out" "Hi bot-agent! You've successfully authenticated, but GitHub does not provide shell access."; put "$st/ssh.rc" 1
put "$st/gh-agent/auth_status.out" $'github.com\n  \xe2\x9c\x93 Logged in to github.com account bot-agent (keyring)\n  - Active account: true'
put "$st/gh-agent/user.out" "bot-agent"
put "$st/gh-agent/repo.acme__app.out" '{"permissions":{"admin":false,"maintain":false,"push":true,"pull":true}}'
put "$st/gh-agent/rulesets.acme__app.out" "[]"
put "$st/gh-agent/invitations.out" "[]"
put "$st/gh-operator/user.out" "owner-person"
put "$st/ssh.default.out" "Hi owner-person! You've successfully authenticated, but GitHub does not provide shell access."; put "$st/ssh.default.rc" 1

# --- the person's own settings, before anything is installed ------------------------
guard="$repo/.agents/claude-guard/guard.json"
shared_rule=$(jq -r '.permissions.deny[0]' "$guard")   # the person already had this one: it stays theirs
mine_rule='Bash(my-own-rule *)'
mine_hook='echo my-own-stop-hook'
jq -n --arg a "$shared_rule" --arg b "$mine_rule" --arg c "$mine_hook" \
  '{permissions: {deny: [$a, $b]}, env: {MY_VAR: "kept"}, theme: "dark", hooks: {Stop: [{hooks: [{type: "command", command: $c}]}]}}' >"$CFG/settings.json"
printf 'export MY_ZSH_SETTING=1\n' >"$H/.zshrc"

# --- install everything with the real installers -------------------------------------
setup="$root/setup.log"
sbx bash "$repo/sync-personal-skills.sh" >"$setup" 2>&1 || { echo "FAIL bridge install"; tail "$setup"; exit 1; }
sbx bash "$repo/scripts/apply-agent-resume.sh" >>"$setup" 2>&1 || { echo "FAIL agent resume install"; tail "$setup"; exit 1; }
sbx bash "$repo/scripts/apply-claude-guard.sh" >>"$setup" 2>&1 || { echo "FAIL claude guard install"; tail "$setup"; exit 1; }
sbx bash "$repo/scripts/apply-codex-guard.sh" >>"$setup" 2>&1 || { echo "FAIL codex guard install"; tail "$setup"; exit 1; }
: >>"$CX/config.toml"
for a in "" --codex; do
  sbx bash "$repo/scripts/apply-agent-identity.sh" ${a:+"$a"} >>"$setup" 2>&1 </dev/null ||
    { echo "FAIL identity install ${a:-claude}"; tail "$setup"; exit 1; }
done
# A foreign link, a wrong-target link where a Skill link belongs, and a real file.
mkdir -p "$H/elsewhere/foreign" "$H/elsewhere/other-skill"
ln -s "$H/elsewhere/foreign" "$H/.claude/skills/foreign"
skill=$(ls "$H/.claude/skills" | grep -v '^foreign$' | head -1)
rm "$H/.claude/skills/$skill"; ln -s "$H/elsewhere/other-skill" "$H/.claude/skills/$skill"
ln -s "$H/elsewhere/foreign" "$CX/skills/foreign-codex"
mine_after=$(jq -r '.permissions.deny | index("'"$mine_rule"'")' "$CFG/settings.json")
[ "$mine_after" != null ] || { echo "FAIL fixture: the person's rule is not in the settings"; exit 1; }
n_skills=$(find "$repo/.agents/skills" -mindepth 1 -maxdepth 2 -name SKILL.md -type f | wc -l | tr -d ' ')

# snapshot: everything in the sandbox, links by target and files by content, without
# following ~/.Jarvis into the checkout.
snapshot() { (cd "$root" && find home claude-cfg | sort | while IFS= read -r f; do
  if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
  elif [ -f "$f" ]; then printf '%s %s\n' "$f" "$(shasum -a 256 <"$f" | cut -d' ' -f1)"
  else printf '%s dir\n' "$f"; fi; done); }
repo_state() { git -C "$repo" status --porcelain; git -C "$repo" rev-parse HEAD; }

q() { jq -e "$1" "$CFG/settings.json" >/dev/null; }
installed=$(snapshot)
repo_before=$(repo_state)
cp "$CFG/settings.json" "$root/settings.installed"
expect "fixture: installed (guard entries, identity env, links)" bash -c "
  jq -e '.permissions.deny | length > 2' '$root/settings.installed' >/dev/null &&
  jq -e '.env.JARVIS_AGENT_IDENTITY != null' '$root/settings.installed' >/dev/null &&
  [ -e '$CFG/claude-guard.applied.json' ] && [ -e '$CFG/hooks/claude-guard.py' ] && [ -e '$CX/agent-identity.applied.json' ] &&
  [ -L '$H/.agents' ] && [ -L '$H/.claude/CLAUDE.md' ] && [ -L '$CX/AGENTS.md' ]"
expect "fixture: agent resume installed (files, zshrc line, Claude Code and Codex hooks)" bash -c "
  [ -f '$H/.config/agent-resume/agent_resume.py' ] && [ -f '$H/.config/agent-resume/agent-resume.zsh' ] &&
  grep -q 'agent-resume.zsh' '$H/.zshrc' && grep -q 'MY_ZSH_SETTING' '$H/.zshrc' &&
  jq -e '[.hooks[][].hooks[].command | select(contains(\"agent-resume/agent_resume.py\"))] | length == 5' '$root/settings.installed' >/dev/null &&
  jq -e '[.hooks[][].hooks[].command | select(contains(\"agent-resume/agent_resume.py\"))] | length == 4' '$CX/hooks.json' >/dev/null"

# --- dry run (the default) -----------------------------------------------------------------------
log="$root/dry.log"
sbx bash "$uninstall" >"$log" 2>&1; rc=$?
expect "dry run: exit 0" test "$rc" = 0
expect "dry run: the sandbox is byte-identical afterwards" test "$(snapshot)" = "$installed"
expect "dry run: it names the settings edit, the hooks, a skill link, ~/.agents and the identity runs" bash -c "
  grep -q 'would edit  $CFG/settings.json' '$log' && grep -q 'would remove  $CFG/hooks/claude-guard.py' '$log' &&
  grep -q 'would remove  $CFG/hooks/jarvis-session-notes.py' '$log' && grep -q 'would remove  $H/.agents' '$log' &&
  grep -q 'would remove  $H/.claude/CLAUDE.md' '$log' && grep -q 'would remove  $CX/AGENTS.md' '$log' &&
  grep -q 'would run  bash .*apply-agent-identity.sh --unapply  ' '$log' && grep -q 'would run  bash .*apply-agent-identity.sh --unapply --codex' '$log'"
expect "dry run: it names the resume hooks, the zshrc line and both installed files" bash -c "
  grep -q 'would edit  $CX/hooks.json' '$log' && grep -q 'would edit  $H/.zshrc' '$log' &&
  grep -q 'would remove  $H/.config/agent-resume/agent_resume.py' '$log' && grep -q 'would remove  $H/.config/agent-resume/agent-resume.zsh' '$log' &&
  grep -c 'would edit  $CFG/settings.json' '$log' | grep -q 2"
expect "dry run: it says what it would not touch" bash -c "
  grep -q 'left     $H/.claude/skills/foreign' '$log' && grep -q 'left     $H/.claude/skills/$skill' '$log' &&
  grep -q 'left     $CFG/settings.json.guard-backup' '$log'"
expect "dry run: both identity backups, the Claude settings one and the Codex config.toml one, are named" bash -c "
  grep -q 'copying it to $CFG/settings.json.agent-identity-backup first' '$log' &&
  grep -q 'copying it to $CX/config.toml.agent-identity-backup first' '$log'"
expect "dry run: it lists the backup path and what the identity --unapply will change" bash -c "
  grep -q 'previous copy would go to $CFG/settings.json.uninstall-backup' '$log' &&
  grep -q 'takes the env keys .*JARVIS_AGENT_IDENTITY' '$log' && grep -q 'agent-identity.gitconfig' '$log'"
sbx bash "$uninstall" --dry-run >"$root/dry2.log" 2>&1
expect "--dry-run is the same as no flag" test "$(grep -c '^would' "$log")" = "$(grep -c '^would' "$root/dry2.log")"
expect "dry run: the checkout is untouched" test "$(repo_state)" = "$repo_before"

# --- usage ---------------------------------------------------------------------------------------
sbx bash "$uninstall" --bogus >"$root/usage.log" 2>&1; rc=$?
expect "an unknown flag exits 2 and changes nothing" bash -c "[ $rc = 2 ] && [ \"\$(cat '$CFG/settings.json')\" = \"\$(cat '$root/settings.installed')\" ]"

# --- the real run --------------------------------------------------------------------------------
log="$root/remove.log"
sbx bash "$uninstall" --remove >"$log" 2>&1; rc=$?
expect "remove: exit 0" test "$rc" = 0
expect "remove: no guard deny rule is left except the person's own two" q "(.permissions.deny | sort) == ([\"$shared_rule\", \"$mine_rule\"] | sort)"
expect "remove: the person's rule, env and other keys remain" q '.env.MY_VAR == "kept" and .theme == "dark"'
expect "remove: guard and resume hooks are gone, the person's own Stop hook stays alone" q '.hooks == {Stop: [{hooks: [{type: "command", command: "echo my-own-stop-hook"}]}]} and (.autoMode // {}) == {} and ((.permissions.ask // []) | length) == 0'
expect "remove: identity env is gone" q '(.env | keys) == ["MY_VAR"]'
expect "remove: the guard record and the three copied hooks are gone" bash -c "
  [ ! -e '$CFG/claude-guard.applied.json' ] && [ ! -e '$CFG/hooks/claude-guard.py' ] &&
  [ ! -e '$CFG/hooks/jarvis-session-notes.py' ] && [ ! -e '$CFG/hooks/jarvis-shell-syntax.py' ]"
expect "remove: the identity records are gone (both runtimes)" bash -c "
  [ ! -e '$CFG/agent-identity.applied.json' ] && [ ! -e '$CX/agent-identity.applied.json' ]"
expect "remove: bridge links into the checkout are gone" bash -c "
  [ ! -e '$H/.agents' ] && [ ! -L '$H/.agents' ] && [ ! -L '$H/.claude/CLAUDE.md' ] && [ ! -L '$CX/AGENTS.md' ] &&
  [ \"\$(find '$H/.claude/skills' -maxdepth 1 -type l | wc -l | tr -d ' ')\" = 2 ] &&
  [ \"\$(find '$CX/skills' -maxdepth 1 -type l | wc -l | tr -d ' ')\" = 1 ]"
expect "remove: the foreign links and the wrong-target link remain, pointing where they did" bash -c "
  [ \"\$(readlink '$H/.claude/skills/foreign')\" = '$H/elsewhere/foreign' ] &&
  [ \"\$(readlink '$H/.claude/skills/$skill')\" = '$H/elsewhere/other-skill' ] &&
  [ \"\$(readlink '$CX/skills/foreign-codex')\" = '$H/elsewhere/foreign' ]"
expect "remove: the backups are kept and reported" bash -c "
  [ -e '$CFG/settings.json.guard-backup' ] && grep -q 'left     $CFG/settings.json.guard-backup' '$log'"
expect "remove: the backup holds the settings as they were before the edit" cmp -s "$CFG/settings.json.uninstall-backup" "$root/settings.installed"
expect "remove: the disableBypassPermissionsMode notice is printed" grep -q "^left     $CFG/settings.json permissions.disableBypassPermissionsMode" "$log"
expect "remove: the identity backup is not listed as kept (step 3 overwrites it)" bash -c "! grep -q 'agent-identity-backup  (backup kept' '$log'"
expect "remove: the new backup is reported as left" grep -q "^left     $CFG/settings.json.uninstall-backup" "$log"
expect "remove: the Codex guard, which the issue leaves out, is untouched" bash -c "[ -e '$CX/hooks/jarvis-guard.py' ] && [ -e '$CX/hooks.json' ]"
expect "remove: Codex's hooks.json lost only the resume handlers" bash -c "
  jq -e '[.. | strings | select(contains(\"agent-resume/agent_resume.py\"))] | length == 0' '$CX/hooks.json' >/dev/null &&
  jq -e '[.. | strings | select(contains(\"/hooks/jarvis-guard.py\"))] | length > 0' '$CX/hooks.json' >/dev/null"
expect "remove: the resume files are gone" bash -c "[ ! -e '$H/.config/agent-resume/agent_resume.py' ] && [ ! -e '$H/.config/agent-resume/agent-resume.zsh' ]"
expect "remove: the zshrc keeps the person's line and loses the resume line and its comment" bash -c "
  grep -qx 'export MY_ZSH_SETTING=1' '$H/.zshrc' && ! grep -q 'agent-resume' '$H/.zshrc'"
expect "remove: the resume backups are kept and reported" bash -c "
  [ -e '$CX/hooks.json.agent-resume-backup' ] && grep -q 'left     $H/.zshrc.agent-resume-backup' '$log' && grep -q 'left     $CFG/settings.json.agent-resume-backup' '$log'"
expect "remove: the checkout is untouched (status, HEAD)" test "$(repo_state)" = "$repo_before"
expect "remove: ~/.Jarvis itself is still the link to the checkout" test "$(readlink "$H/.Jarvis")" = "$repo"
expect "remove: the real home was never named in the output" bash -c "! grep -qF '$real_home/.claude' '$log' || [ '$real_home' = '$H' ]"

# --- twice: nothing left to do, still exit 0 --------------------------------------------------
after=$(snapshot)
log="$root/again.log"
sbx bash "$uninstall" --remove >"$log" 2>&1; rc=$?
expect "second run: exit 0 and nothing changes" bash -c "[ $rc = 0 ]"
expect "second run: the sandbox is unchanged" test "$(snapshot)" = "$after"

# --- doctor, if present: the machine is simply not set up, not broken ------------------------
if [ -f "$repo/scripts/doctor.sh" ]; then
  log="$root/doctor.log"
  sbx bash "$repo/scripts/doctor.sh" >"$log" 2>&1; rc=$?
  expect "doctor after uninstall: exit 0 and the not-installed line, no PROBLEM" bash -c "
    [ $rc = 0 ] && grep -q '^doctor: Jarvis is not installed on this machine' '$log' && ! grep -q '^PROBLEM' '$log'"
fi

# --- cases that need a sandbox of their own ---------------------------------------------------
REAL_JQ=$(command -v jq)
fsum() { shasum -a 256 <"$1" | cut -d' ' -f1; }
mrun() { log="$root/$MN.$((++MI)).log"; sbx bash "$uninstall" "$@" >"$log" 2>&1; rc=$?; }
logg() { grep -q -- "$1" "$log"; }
# mini <name> [nobridge]: the guard (and, unless told not to, the bridge) installed in a fresh sandbox.
mini() {
  MN=$1; MI=0
  H="$root/$1/home"; CFG="$root/$1/cfg"; CX="$H/.codex"; IDENT="$H/no-identity"
  mkdir -p "$H" "$CFG" "$CX"; ln -s "$repo" "$H/.Jarvis"
  [ "${2:-}" = nobridge ] || sbx bash "$repo/sync-personal-skills.sh" >"$root/$1.setup" 2>&1 || echo "FAIL mini $1: bridge"
  sbx bash "$repo/scripts/apply-claude-guard.sh" >>"$root/$1.setup" 2>&1 || echo "FAIL mini $1: guard"
}
hooks_all() { [ -e "$CFG/hooks/claude-guard.py" ] && [ -e "$CFG/hooks/jarvis-session-notes.py" ] && [ -e "$CFG/hooks/jarvis-shell-syntax.py" ]; }
guard_whole() { # <settings sha before>: settings, record and the three hooks as they were
  [ "$(fsum "$CFG/settings.json")" = "$1" ] && [ -e "$CFG/claude-guard.applied.json" ] && hooks_all; }
other="Bash(my-own-rule *)"

# B1: nothing of the guard is removed when the record, the settings or the backup path is wrong.
mini b1a; before=$(fsum "$CFG/settings.json"); printf 'not json' >"$CFG/claude-guard.applied.json"
mrun --remove
{ [ "$rc" = 1 ] && logg '^PROBLEM  .*cannot be read as a guard record' && guard_whole "$before" &&
    logg "^left     $CFG/hooks/claude-guard.py" && logg "^left     $CFG/claude-guard.applied.json" && logg "^left     $CFG/settings.json  (guard left whole"; } && ok "B1 unreadable record: exit 1, PROBLEM, everything left and reported" || bad "B1 unreadable record" "$log"
mini b1b; before=$(fsum "$CFG/settings.json"); rm -f "$CFG/claude-guard.applied.json"
mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  no $CFG/claude-guard.applied.json, but the guard's hooks or settings entries are here" &&
  [ "$(fsum "$CFG/settings.json")" = "$before" ] && hooks_all && logg "^left     $CFG/hooks/jarvis-shell-syntax.py" && logg "^left     $CFG/settings.json  (guard left whole"; } &&
  ok "B1 missing record: exit 1, PROBLEM, settings and hooks left" || bad "B1 missing record" "$log"
mini b1c; printf 'x{' >"$CFG/settings.json"; before=$(fsum "$CFG/settings.json")
mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json is not a JSON object" && guard_whole "$before" &&
  logg "^left     $CFG/settings.json  (guard left whole"; } &&
  ok "B1 settings not JSON: exit 1, PROBLEM, record and hooks left" || bad "B1 settings not JSON" "$log"
mini b1d; mrun --remove
{ [ "$rc" = 0 ] && [ ! -e "$CFG/claude-guard.applied.json" ] && [ ! -e "$CFG/hooks/claude-guard.py" ]; } &&
  ok "B1 control: a sound guard is removed, exit 0" || bad "B1 control" "$log"
mrun --remove
{ [ "$rc" = 0 ] && logg "^no $CFG/claude-guard.applied.json: the guard was not applied"; } &&
  ok "B1 control: a second run finds nothing and exits 0" || bad "B1 second run" "$log"

# SF1: the record is validated before it is used.
mini sf1; jq --arg a "Bash(x)" '.permissions.allow = [$a]' "$CFG/settings.json" >"$root/sf1.s" && cp "$root/sf1.s" "$CFG/settings.json"
before=$(fsum "$CFG/settings.json"); cp "$CFG/claude-guard.applied.json" "$root/sf1.rec"
i=0
for mut in '.owned["permissions.allow"] = ["Bash(x)"]' '.owned = ["permissions.deny"]' '.owned["permissions.deny"] = "x"' '.owned = null'; do
  i=$((i + 1)); jq "$mut" "$root/sf1.rec" >"$CFG/claude-guard.applied.json"
  mrun --remove
  { [ "$rc" = 1 ] && logg '^PROBLEM  .*cannot be read as a guard record' && guard_whole "$before" && grep -q 'Bash(x)' "$CFG/settings.json"; } &&
    ok "SF1 edited record ($i): exit 1, PROBLEM, settings and hooks untouched" || bad "SF1 edited record ($i): $mut" "$log"
done

# S3: one occurrence per owned entry goes; the person's identical one stays.
mini s3; rm -f "$CFG/hooks/"*.py
jq -n --arg x "Bash(dup *)" '{permissions: {deny: [$x, $x, "Bash(other)"]}}' >"$CFG/settings.json"
jq -n --arg x "Bash(dup *)" '{version: 2, owned: {"permissions.deny": [$x]}}' >"$CFG/claude-guard.applied.json"
mrun --remove
{ [ "$rc" = 0 ] && jq -e '.permissions.deny == ["Bash(dup *)", "Bash(other)"]' "$CFG/settings.json" >/dev/null; } &&
  ok "S3 the same rule twice: one occurrence removed, the person's stays" || bad "S3 duplicate rule" "$log"

# S5/S7: an existing backup path, a link or a file, is neither written nor written through.
for kind in link file; do
  mini "s5$kind"; before=$(fsum "$CFG/settings.json")
  echo canary >"$root/canary.$kind"
  if [ "$kind" = link ]; then ln -s "$root/canary.$kind" "$CFG/settings.json.uninstall-backup"; else cp "$root/canary.$kind" "$CFG/settings.json.uninstall-backup"; fi
  mrun --remove
  { [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json.uninstall-backup already exists" && [ "$(cat "$root/canary.$kind")" = canary ] &&
    [ "$(cat "$CFG/settings.json.uninstall-backup")" = canary ] && guard_whole "$before"; } &&
    ok "S5/S7 backup path is a $kind: exit 1, PROBLEM, canary unchanged, guard left" || bad "S5/S7 backup $kind" "$log"
done
mrun
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json.uninstall-backup already exists"; } &&
  ok "S5/S7 the dry run reports the taken backup path too" || bad "S5/S7 dry run" "$log"

# S6 and B1: a hook is removed only when identical to the installer's copy and no settings entry still names it.
mini s6; echo '# mine' >>"$CFG/hooks/claude-guard.py"
jq --arg c "python3 $CFG/hooks/jarvis-session-notes.py --mine" '.hooks.UserPromptSubmit += [{hooks: [{type: "command", command: $c}]}]' \
  "$CFG/settings.json" >"$root/s6.s" && cp "$root/s6.s" "$CFG/settings.json"
mrun --remove
{ [ "$rc" = 0 ] && [ -e "$CFG/hooks/claude-guard.py" ] && [ -e "$CFG/hooks/jarvis-session-notes.py" ] && [ ! -e "$CFG/hooks/jarvis-shell-syntax.py" ] &&
  logg "^left     $CFG/hooks/claude-guard.py  (not byte-identical" && logg "^left     $CFG/hooks/jarvis-session-notes.py  (an entry in .* still names it" &&
  grep -q -- '--mine' "$CFG/settings.json"; } &&
  ok "S6/B1 an edited hook and a hook the person's entry names stay; the third goes" || bad "S6/B1 hooks" "$log"

# S10: a skills directory that is itself a link.
mini s10 nobridge; mkdir -p "$H/.claude" "$H/realskills"; ln -s "$H/realskills" "$H/.claude/skills"
skill=$(find "$repo/.agents/skills" -mindepth 1 -maxdepth 2 -name SKILL.md | head -1 | xargs dirname)
ln -s "$skill" "$H/realskills/mine-linked"; ln -s "$H/elsewhere" "$H/realskills/foreign"
mrun --remove
{ [ "$rc" = 0 ] && [ ! -L "$H/realskills/mine-linked" ] && [ -L "$H/realskills/foreign" ] && [ -L "$H/.claude/skills" ]; } &&
  ok "S10 skills directory is a link: its Jarvis links go, the foreign one and the directory link stay" || bad "S10" "$log"

# Legacy record: before "owned" existed, the record was a copy of guard.json, and all of it counts as the guard's.
mini legacy; cp "$guard" "$CFG/claude-guard.applied.json"
jq --arg r "$other" '.permissions.deny += [$r]' "$CFG/settings.json" >"$root/legacy.s" && cp "$root/legacy.s" "$CFG/settings.json"
mrun --remove
{ [ "$rc" = 0 ] && jq -e --arg r "$other" '.permissions.deny == [$r] and (.hooks // {}) == {} and (.autoMode // {}) == {}' "$CFG/settings.json" >/dev/null &&
  [ ! -e "$CFG/claude-guard.applied.json" ] && [ ! -e "$CFG/hooks/claude-guard.py" ]; } &&
  ok "legacy record (a copy of guard.json, no owned): the whole guard goes, the person's rule stays" || bad "legacy record" "$log"

# U5b: a backup path that is a dangling link is not written through either.
mini u5b; before=$(fsum "$CFG/settings.json"); ln -s "$root/u5b.target" "$CFG/settings.json.uninstall-backup"
mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json.uninstall-backup already exists" && [ ! -e "$root/u5b.target" ] && guard_whole "$before"; } &&
  ok "S5/S7 backup path is a dangling link: exit 1, PROBLEM, nothing created through it, guard left" || bad "S5/S7 dangling backup" "$log"

# U18: a hook that is a link, even to an identical copy, is left.
mini u18; cp "$repo/.agents/claude-guard/bash-guard.py" "$root/u18.copy"; rm "$CFG/hooks/claude-guard.py"; ln -s "$root/u18.copy" "$CFG/hooks/claude-guard.py"
mrun --remove
{ [ "$rc" = 0 ] && [ -L "$CFG/hooks/claude-guard.py" ] && [ ! -e "$CFG/hooks/jarvis-session-notes.py" ] &&
  logg "^left     $CFG/hooks/claude-guard.py  (not byte-identical" && logg 'delete it by hand' && logg 'doctor.sh reports the machine as installed'; } &&
  ok "S6 a hook that is a link is left, and the line says to delete it by hand" || bad "S6 hook link" "$log"

# Concurrent edit: settings.json is saved between the read and the replace. A jq on PATH makes the change at the
# one call that writes the new settings (a lone "jq ."), so the script itself is run as it is.
mini conc; mkdir -p "$root/conc-bin"
printf '#!/bin/sh\nif [ "$#" = 1 ] && [ "$1" = . ]; then printf %%s "{\\"saved\\":\\"meanwhile\\"}" >"$CONC_FILE"; fi\nexec "%s" "$@"\n' "$REAL_JQ" >"$root/conc-bin/jq"
chmod +x "$root/conc-bin/jq"
log="$root/conc.log"; sbx env PATH="$root/conc-bin:$PATH" CONC_FILE="$CFG/settings.json" bash "$uninstall" --remove >"$log" 2>&1; rc=$?
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json changed while this ran" && [ "$(cat "$CFG/settings.json")" = '{"saved":"meanwhile"}' ] &&
  [ -e "$CFG/claude-guard.applied.json" ] && hooks_all && [ ! -e "$CFG/settings.json.uninstall-backup" ] &&
  [ "$(find "$CFG" -maxdepth 1 -name 'settings.json.*' ! -name '*backup' | wc -l | tr -d ' ')" = 0 ] &&
  logg "^left     $CFG/settings.json  (guard left whole"; } &&
  ok "concurrent edit: exit 1, PROBLEM, their change kept, no temporary file, guard left" || bad "concurrent edit" "$log"

# Item 1: ~/.agents stays while a link that is kept still goes through it.
mini keep1; ln -s ../../.agents/skills/retired-skill "$H/.claude/skills/retired"
mrun --remove
{ [ "$rc" = 1 ] && [ -L "$H/.agents" ] && [ -L "$H/.claude/skills/retired" ] && logg "^left     $H/.agents" && logg "^PROBLEM  $H/.agents is kept" &&
  [ ! -L "$H/.claude/CLAUDE.md" ]; } &&
  ok "~/.agents stays, exit 1, when a kept dangling link still goes through it" || bad "keep ~/.agents (dangling)" "$log"
mini keep2; ln -s ../../.agents/AGENTS.md "$H/.claude/skills/rules-link"
mrun --remove
{ [ "$rc" = 1 ] && [ -L "$H/.agents" ] && [ -L "$H/.claude/skills/rules-link" ] && logg "^PROBLEM  $H/.agents is kept"; } &&
  ok "~/.agents stays, exit 1, when a kept link into the checkout outside skills/ still goes through it" || bad "keep ~/.agents (outside)" "$log"

# S13: a skills directory that cannot be scanned.
mini s13
if [ "$(id -u)" = 0 ]; then echo "skip S13: running as root, a mode-000 directory is still readable"
else
  n=$(find "$H/.claude/skills" -type l | wc -l | tr -d ' '); chmod 000 "$H/.claude/skills"
  mrun --remove; chmod 755 "$H/.claude/skills"
  { [ "$rc" = 1 ] && logg "^PROBLEM  $H/.claude/skills cannot be scanned" && [ "$(find "$H/.claude/skills" -type l | wc -l | tr -d ' ')" = "$n" ] &&
    [ -L "$H/.agents" ] && logg "^left     $H/.agents"; } &&
    ok "S13 unreadable skills directory: exit 1, PROBLEM, its links and ~/.agents left" || bad "S13" "$log"
  mrun --remove
  { [ "$rc" = 0 ] && [ "$(find "$H/.claude/skills" -type l | wc -l | tr -d ' ')" = 0 ] && [ ! -L "$H/.agents" ]; } &&
    ok "S13 after chmod 755 a second run removes the links and ~/.agents" || bad "S13 second run" "$log"
fi

# S14 and SF2: what is not ours is reported as left and kept.
mini misc; : >"$H/.claude/skills/afile"; mkdir "$H/.claude/skills/adir"
ln -s "$H/elsewhere/missing" "$H/.claude/skills/dangling"
rm "$H/.claude/CLAUDE.md"; echo mine >"$H/.claude/CLAUDE.md"
rm "$H/.agents"; mkdir "$H/.agents"
echo '{}' >"$CFG/agent-identity.require.json"
mrun --remove
{ [ "$rc" = 0 ] && [ -f "$H/.claude/skills/afile" ] && [ -d "$H/.claude/skills/adir" ] && [ -L "$H/.claude/skills/dangling" ] &&
  [ "$(cat "$H/.claude/CLAUDE.md")" = mine ] && [ -d "$H/.agents" ] &&
  logg "^left     $H/.claude/skills/afile  (not a link" && logg "^left     $H/.claude/skills/adir  (not a link" &&
  logg "^left     $H/.claude/skills/dangling  (dangling link" && logg "^left     $H/.claude/CLAUDE.md  (not a link" &&
  logg "^left     $H/.agents  (not a link"; } &&
  ok "S14/SF2 a file, a directory, a dangling link, a real CLAUDE.md and a real ~/.agents are reported and kept" || bad "S14/SF2" "$log"
{ logg '^NOTE     the identity switch is on' && logg -- '--unrequire'; } &&
  ok "SF2 the --unrequire NOTE is printed when the switch record exists" || bad "SF2 NOTE" "$log"

# --- agy instructions link (~/.gemini/config/AGENTS.md) ----------------------
mini agy-own
mkdir -p "$H/.gemini/config"
: >"$H/.gemini/GEMINI.md"
ln -s ../../.agents/AGENTS.md "$H/.gemini/config/AGENTS.md"
mrun --dry-run
{ [ "$rc" = 0 ] && [ -L "$H/.gemini/config/AGENTS.md" ] && logg "^would remove  $H/.gemini/config/AGENTS\.md"; } &&
  ok "agy dry-run: reports would remove ~/.gemini/config/AGENTS.md without removing it" || bad "agy dry-run" "$log"
mrun --remove
{ [ "$rc" = 0 ] && [ ! -e "$H/.gemini/config/AGENTS.md" ] && [ ! -L "$H/.gemini/config/AGENTS.md" ] &&
  [ -f "$H/.gemini/GEMINI.md" ] && [ ! -L "$H/.gemini/GEMINI.md" ] && [ ! -s "$H/.gemini/GEMINI.md" ] &&
  logg "^removed  $H/.gemini/config/AGENTS\.md"; } &&
  ok "agy remove: removes Jarvis link ~/.gemini/config/AGENTS.md and leaves ~/.gemini/GEMINI.md untouched" || bad "agy remove" "$log"

mini agy-foreign
mkdir -p "$H/.gemini/config" "$H/elsewhere"
printf 'mine\n' >"$H/.gemini/config/AGENTS.md"
mrun --remove
{ [ "$rc" = 0 ] && [ -f "$H/.gemini/config/AGENTS.md" ] && [ "$(cat "$H/.gemini/config/AGENTS.md")" = mine ] &&
  logg "^left     $H/.gemini/config/AGENTS\.md  (not a link"; } &&
  ok "agy foreign real file: reported as left and kept" || bad "agy foreign real file" "$log"

mini agy-extlink
mkdir -p "$H/.gemini/config" "$H/elsewhere"
printf 'other\n' >"$H/elsewhere/AGENTS.md"
ln -s "$H/elsewhere/AGENTS.md" "$H/.gemini/config/AGENTS.md"
mrun --remove
{ [ "$rc" = 0 ] && [ -L "$H/.gemini/config/AGENTS.md" ] &&
  [ "$(readlink "$H/.gemini/config/AGENTS.md")" = "$H/elsewhere/AGENTS.md" ] &&
  logg "^left     $H/.gemini/config/AGENTS\.md  (points at"; } &&
  ok "agy foreign symlink: reported as left and kept" || bad "agy foreign symlink" "$log"

# --- agent resume ---------------------------------------------------------------------------
# rmini <name>: a sandbox with only agent resume installed (a zshrc of the person's own first).
rmini() {
  mini "$1" nobridge
  printf 'export MINE=1\n' >"$H/.zshrc"
  sbx bash "$repo/scripts/apply-agent-resume.sh" >>"$root/$1.setup" 2>&1 || echo "FAIL rmini $1: resume"
}
has_resume() { jq -e '[.. | strings | select(contains("agent-resume/agent_resume.py"))] | length > 0' "$1" >/dev/null; }

rmini r1; mrun --remove
{ [ "$rc" = 0 ] && ! has_resume "$CFG/settings.json" && [ ! -e "$H/.config/agent-resume/agent_resume.py" ] && ! grep -q agent-resume "$H/.zshrc" &&
  grep -qx 'export MINE=1' "$H/.zshrc" && [ -e "$CFG/settings.json.agent-resume-backup" ] && has_resume "$CFG/settings.json.agent-resume-backup"; } &&
  ok "R1 resume alone: handlers, zshrc line and files go; the backups hold the previous content" || bad "R1" "$log"
expect "R1 the zshrc is back to the person's own bytes, the installer's blank line gone too" test "$(cat "$H/.zshrc"; echo x)" = "$(printf 'export MINE=1\nx')"
mrun --remove
{ [ "$rc" = 0 ] && logg "no agent-resume hook in $CFG/settings.json" && logg "no line naming agent-resume.zsh"; } &&
  ok "R1 a second run finds nothing and exits 0" || bad "R1 second run" "$log"

rmini r2; echo '# mine' >>"$H/.config/agent-resume/agent_resume.py"; ln -sf "$repo/.agents/agent-resume/agent-resume.zsh" "$root/r2.zsh.copy"
rm "$H/.config/agent-resume/agent-resume.zsh"; ln -s "$root/r2.zsh.copy" "$H/.config/agent-resume/agent-resume.zsh"
mrun --remove
{ [ "$rc" = 0 ] && [ -f "$H/.config/agent-resume/agent_resume.py" ] && [ -L "$H/.config/agent-resume/agent-resume.zsh" ] &&
  logg "^left     $H/.config/agent-resume/agent_resume.py  (not byte-identical" && logg "^left     $H/.config/agent-resume/agent-resume.zsh  (not byte-identical"; } &&
  ok "R2 an edited file and a link are left and reported, not removed" || bad "R2" "$log"

rmini r3; printf 'source "%s/.config/agent-resume/agent-resume.zsh"   # mine\n' "$H" >>"$H/.zshrc"; zbefore=$(fsum "$H/.zshrc")
mrun --remove
{ [ "$rc" = 0 ] && [ "$(fsum "$H/.zshrc")" = "$zbefore" ] && logg "^left     $H/.zshrc  (names agent-resume.zsh in a line that is not" &&
  ! has_resume "$CFG/settings.json"; } &&
  ok "R3 a zshrc line that is not exactly the installer's is left, the hooks still go" || bad "R3" "$log"
{ [ -f "$H/.config/agent-resume/agent_resume.py" ] && [ -f "$H/.config/agent-resume/agent-resume.zsh" ] &&
  logg "^left     $H/.config/agent-resume/agent-resume.zsh  (the .zshrc above still sources it"; } &&
  ok "R3 and the two installed files stay, reported left, because that line still sources them" || bad "R3 files" "$log"

rmini r4; jq '.hooks.Stop[0].hooks += [{type: "command", command: "echo theirs"}]' "$CFG/settings.json" >"$root/r4.s" && cp "$root/r4.s" "$CFG/settings.json"
mrun --remove
{ [ "$rc" = 0 ] && jq -e '.hooks.Stop == [{hooks: [{type: "command", command: "echo theirs"}]}] and (.hooks.SessionStart // []) == []' "$CFG/settings.json" >/dev/null; } &&
  ok "R4 a group shared with someone else's handler keeps theirs; a group left empty goes" || bad "R4" "$log"

rmini r5; echo old >"$CFG/settings.json.agent-resume-backup"
mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json.agent-resume-backup already exists" && has_resume "$CFG/settings.json" &&
  [ "$(cat "$CFG/settings.json.agent-resume-backup")" = old ] && [ -f "$H/.config/agent-resume/agent_resume.py" ] &&
  logg "^left     $H/.config/agent-resume/agent_resume.py  (a hooks file above still runs it"; } &&
  ok "R5 a taken backup path: exit 1, PROBLEM, the handlers, the backup and the file they run all stay" || bad "R5" "$log"

rmini r6; printf 'x{' >"$CFG/settings.json"; sbefore=$(fsum "$CFG/settings.json")
mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json is not a JSON object" && [ "$(fsum "$CFG/settings.json")" = "$sbefore" ]; } &&
  ok "R6 settings.json not JSON: exit 1, PROBLEM, file unchanged" || bad "R6" "$log"

rmini r7; mrun --dry-run
{ [ "$rc" = 0 ] && logg "^would edit  $CFG/settings.json" && logg "^would edit  $H/.zshrc" && has_resume "$CFG/settings.json" &&
  [ -e "$H/.config/agent-resume/agent_resume.py" ] && grep -q agent-resume "$H/.zshrc" && [ ! -e "$CFG/settings.json.agent-resume-backup" ]; } &&
  ok "R7 dry run: names the edits, changes nothing, writes no backup" || bad "R7" "$log"

# R8: a zshrc of the person's own that already sources the installed file (the installer appended nothing).
mini r8 nobridge; printf 'export MINE=1\nsource "%s/.config/agent-resume/agent-resume.zsh"\n' "$H" >"$H/.zshrc"
sbx bash "$repo/scripts/apply-agent-resume.sh" >>"$root/r8.setup" 2>&1
mrun --remove
{ [ "$rc" = 0 ] && [ -f "$H/.config/agent-resume/agent_resume.py" ] && [ -f "$H/.config/agent-resume/agent-resume.zsh" ] &&
  logg "^left     $H/.zshrc  (names agent-resume.zsh" && logg "^left     $H/.config/agent-resume/agent_resume.py  (the .zshrc above still sources it" &&
  ! has_resume "$CFG/settings.json"; } &&
  ok "R8 the person's own source line: it is left and so are both files, no 'no such file' at the next shell" || bad "R8" "$log"

# R9: AGENT_RESUME_HOME that does not end in agent-resume: the handlers are recognised and go, the files go.
mini r9 nobridge; printf 'export MINE=1\n' >"$H/.zshrc"
sbx env AGENT_RESUME_HOME="$H/ar" bash "$repo/scripts/apply-agent-resume.sh" >>"$root/r9.setup" 2>&1
n_before=$(jq '[.. | strings | select(contains("/ar/agent_resume.py"))] | length' "$CFG/settings.json")
AGENT_RESUME_HOME="$H/ar" mrun --remove
{ [ "$n_before" = 5 ] && [ "$rc" = 0 ] && ! jq -e '[.. | strings | select(contains("agent_resume.py"))] | length > 0' "$CFG/settings.json" >/dev/null &&
  [ ! -e "$H/ar/agent_resume.py" ] && [ ! -e "$H/ar/agent-resume.zsh" ] && ! grep -q agent-resume "$H/.zshrc"; } &&
  ok "R9 AGENT_RESUME_HOME=<home>/ar: five handlers installed, all taken out, files and line gone" || bad "R9 ($n_before handlers)" "$log"

# R10: a Codex hooks.json the installer created stays, as an empty object.
rmini r10; rm -f "$CX/hooks.json"; sbx bash "$repo/scripts/apply-agent-resume.sh" >>"$root/r10.setup" 2>&1
mrun --remove
{ [ "$rc" = 0 ] && jq -e '. == {}' "$CX/hooks.json" >/dev/null; } &&
  ok "R10 a Codex hooks.json the installer created stays as {}" || bad "R10" "$log"

# R11: the closing line names the state directory by XDG_STATE_HOME.
rmini r11
XDG_STATE_HOME="$H/xdg-state" mrun --dry-run
{ [ "$rc" = 0 ] && logg "the saved agent sessions ($H/xdg-state/agent-resume)"; } &&
  ok "R11 the saved sessions are named under XDG_STATE_HOME" || bad "R11" "$log"

# R12: a zshrc that only mentions agent-resume.zsh in a comment (and the installer's own line below it): the
# comment does not count as a source line, the installer's line goes, the comment stays, the files go.
rmini r12; printf '# once I source agent-resume.zsh by hand\n' >>"$H/.zshrc"
sbx bash "$repo/scripts/apply-agent-resume.sh" >>"$root/r12.setup" 2>&1
mrun --remove
{ [ "$rc" = 0 ] && grep -qxF '# once I source agent-resume.zsh by hand' "$H/.zshrc" && ! grep -q '^\[\[' "$H/.zshrc" &&
  [ ! -e "$H/.config/agent-resume/agent-resume.zsh" ] && ! logg "^left     $H/.zshrc  ("; } &&
  ok "R12 a comment that names agent-resume.zsh is not a source line: the installer's line goes, the comment stays, the files go" || bad "R12" "$log"
rmini r13; printf '# only a comment names agent-resume.zsh\n' >"$H/.zshrc"
mrun --remove
{ [ "$rc" = 0 ] && logg "no line naming agent-resume.zsh in $H/.zshrc" && [ "$(cat "$H/.zshrc")" = '# only a comment names agent-resume.zsh' ]; } &&
  ok "R13 only a comment names it: nothing to take out, the zshrc is untouched" || bad "R13" "$log"

# R14: the zshrc backup path is taken: PROBLEM, exit 1, the source line stays and so do both files.
rmini r14; echo old >"$H/.zshrc.agent-resume-backup"; zb=$(fsum "$H/.zshrc")
mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $H/.zshrc.agent-resume-backup already exists" && [ "$(fsum "$H/.zshrc")" = "$zb" ] && grep -q 'agent-resume.zsh' "$H/.zshrc" &&
  [ "$(cat "$H/.zshrc.agent-resume-backup")" = old ] && [ -f "$H/.config/agent-resume/agent_resume.py" ] && [ -f "$H/.config/agent-resume/agent-resume.zsh" ] &&
  logg "^left     $H/.zshrc  (source line left; backup path taken" && logg "^left     $H/.config/agent-resume/agent-resume.zsh  (the .zshrc above still sources it"; } &&
  ok "R14 a taken zshrc backup path: the source line stays, so do both files that it sources" || bad "R14" "$log"

# R15/R16: a file saved by someone else between the uninstaller's read and its write is not overwritten.
# A stand-in mktemp (first on PATH, acting only when RACE_FILE names the file) changes that file at the moment
# resume_write makes its temporary copy, which is after the checksum was taken and before it is compared; it
# does so on the RACE_NTH-th call for that file (the guard's own edit of settings.json is the first there).
{
  echo '#!/bin/sh'
  echo 'if [ -n "$RACE_FILE" ] && [ "$1" = "$RACE_FILE.XXXXXX" ]; then'
  echo '  n=$(cat "$RACE_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" >"$RACE_COUNT"'
  echo '  [ "$n" = "$RACE_NTH" ] && echo "# saved meanwhile" >>"$RACE_FILE"'
  echo 'fi'
  echo "exec $(command -v mktemp) \"\$@\""
} >"$root/bin/mktemp"
chmod +x "$root/bin/mktemp"
rmini r15; RACE_COUNT="$root/r15.count" RACE_NTH=2 RACE_FILE="$CFG/settings.json" mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $CFG/settings.json changed while this ran" && grep -q 'agent_resume.py' "$CFG/settings.json" && grep -qx '# saved meanwhile' "$CFG/settings.json" &&
  [ ! -e "$CFG/settings.json.agent-resume-backup" ] && ! ls "$CFG"/settings.json.?????? >/dev/null 2>&1 &&
  [ -f "$H/.config/agent-resume/agent_resume.py" ] && logg "^left     $H/.config/agent-resume/agent_resume.py  (a hooks file above still runs it"; } &&
  ok "R15 settings.json changed while this ran: exit 1, nothing written, no leftover, and the file the hooks run stays" || bad "R15" "$log"
rmini r16; RACE_COUNT="$root/r16.count" RACE_NTH=1 RACE_FILE="$H/.zshrc" mrun --remove
{ [ "$rc" = 1 ] && logg "^PROBLEM  $H/.zshrc changed while this ran" && grep -q 'agent-resume.zsh' "$H/.zshrc" && grep -qx '# saved meanwhile' "$H/.zshrc" &&
  [ ! -e "$H/.zshrc.agent-resume-backup" ] && [ -f "$H/.config/agent-resume/agent-resume.zsh" ] && ! has_resume "$CFG/settings.json" &&
  logg "^left     $H/.config/agent-resume/agent-resume.zsh  (the .zshrc above still sources it"; } &&
  ok "R16 the zshrc changed while this ran: exit 1, the line stays and so do the files it sources" || bad "R16" "$log"

# R17: the file's mode survives the edit (GNU stat has no BSD -f), here 0640.
rmini r17; chmod 640 "$CX/hooks.json" "$H/.zshrc"
mrun --remove
smode=$(stat -c '%a' "$CX/hooks.json" 2>/dev/null || stat -f '%Lp' "$CX/hooks.json")
zmode=$(stat -c '%a' "$H/.zshrc" 2>/dev/null || stat -f '%Lp' "$H/.zshrc")
{ [ "$rc" = 0 ] && ! has_resume "$CX/hooks.json" && [ "$smode" = 640 ] && [ "$zmode" = 640 ]; } &&
  ok "R17 Codex hooks.json and the zshrc keep mode 0640 after the edit" || bad "R17 (modes $smode $zmode)" "$log"

# --- agy guard (~/.gemini/config/hooks.json, hooks/jarvis-guard.py) -----------
mini agy-guard-own
mkdir -p "$H/.gemini/config"
cat >"$H/.gemini/config/hooks.json" <<'EOF'
{
  "herdr": {"PreInvocation": [{"command": "echo herdr", "timeout": 10, "type": "command"}]},
  "orca-status": {"PreToolUse": [{"matcher": "*", "hooks": [{"type": "command", "command": "echo orca", "timeout": 10}]}]}
}
EOF
jq -S 'del(."jarvis-guard")' "$H/.gemini/config/hooks.json" >"$root/agy-others.before"
sbx bash "$repo/scripts/apply-agy-guard.sh" >>"$setup" 2>&1 || { echo "FAIL agy guard install"; exit 1; }
mrun --dry-run
{ [ "$rc" = 0 ] && [ -f "$H/.gemini/config/hooks/jarvis-guard.py" ] &&
  jq -e '."jarvis-guard" != null' "$H/.gemini/config/hooks.json" >/dev/null &&
  logg "^would edit  $H/.gemini/config/hooks\.json" &&
  logg "^would remove  $H/.gemini/config/hooks/jarvis-guard\.py"; } &&
  ok "agy guard dry-run: reports would edit hooks.json and would remove jarvis-guard.py without changing them" || bad "agy guard dry-run" "$log"
mrun --remove
jq -S 'del(."jarvis-guard")' "$H/.gemini/config/hooks.json" >"$root/agy-others.after"
{ [ "$rc" = 0 ] && [ ! -e "$H/.gemini/config/hooks/jarvis-guard.py" ] &&
  jq -e '."jarvis-guard" == null' "$H/.gemini/config/hooks.json" >/dev/null &&
  cmp -s "$root/agy-others.before" "$root/agy-others.after" &&
  logg "^edited   $H/.gemini/config/hooks\.json" &&
  logg "^removed  $H/.gemini/config/hooks/jarvis-guard\.py" &&
  logg "^left     $H/.gemini/config/hooks\.json\.guard-backup" &&
  logg "^left     $H/.gemini/config/hooks\.json\.uninstall-backup"; } &&
  ok "agy guard remove: takes out jarvis-guard and jarvis-guard.py, keeps herdr/orca-status byte-for-byte and backups" || bad "agy guard remove" "$log"

mini agy-guard-edited
mkdir -p "$H/.gemini/config"
sbx bash "$repo/scripts/apply-agy-guard.sh" >>"$setup" 2>&1
echo "# edited" >>"$H/.gemini/config/hooks/jarvis-guard.py"
mrun --remove
{ [ "$rc" = 0 ] && [ -f "$H/.gemini/config/hooks/jarvis-guard.py" ] &&
  jq -e '."jarvis-guard" == null' "$H/.gemini/config/hooks.json" >/dev/null &&
  logg "^left     $H/.gemini/config/hooks/jarvis-guard\.py  (not byte-identical"; } &&
  ok "agy guard edited hook: reported as left and kept" || bad "agy guard edited hook" "$log"

echo
if [ "$fails" = 0 ]; then echo "uninstall: all passed"; else echo "uninstall: $fails FAILED"; exit 1; fi
