#!/usr/bin/env bash
# Behaviour tests for sync-personal-skills.sh, the Skill bridge.
#
# Every case runs the script with HOME (and CODEX_HOME) pointed at a scratch
# directory holding its own small ~/.Jarvis fixture, so nothing here reads or
# writes the real ~/.claude, ~/.codex, ~/.agents or this checkout's Skills.
#
# SCRIPT_UNDER_TEST=<path> runs another copy of the script, so a mutated copy
# or the script at origin/main can be shown to fail this test.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="${SCRIPT_UNDER_TEST:-$repo/sync-personal-skills.sh}"
# Remove the sandbox on exit unless JARVIS_TEST_KEEP=1: the guard checks the
# commands an agent runs, not what a test script does inside itself, so the
# cleanup trap does not step around it (#165, #167). Setting the traps before
# mktemp narrows the startup window but does not close it: a signal that lands
# inside mktemp can still leave the directory behind. A trapped signal clears
# its own trap and re-raises itself; bash then runs cleanup as the EXIT trap,
# and the run still dies by that signal.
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
root=$(mktemp -d "${TMPDIR:-/tmp}/sync-skills-test.XXXXXX") && [ -n "$root" ] || exit 1
real_root=$(cd -P "$root" && pwd -P) && [ -n "$real_root" ] || exit 1
root=$real_root
echo "sandboxes: $root"

fails=0
total=0

ok()  { total=$((total + 1)); echo "ok   $1"; }
bad() { total=$((total + 1)); fails=$((fails + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/     /' "$2" | head -8; }

# home <name>: a sandbox HOME with a fixture ~/.Jarvis holding the Skills
# alpha and beta, one grouped Skill (grp/gamma, linked as grp-gamma), and the
# personal instructions file. The Codex home exists, so both tools are bridged.
home() {
  local h="$root/$1"
  mkdir -p "$h/.Jarvis/.agents/skills/alpha" "$h/.Jarvis/.agents/skills/beta" \
           "$h/.Jarvis/.agents/skills/grp/gamma" "$h/.codex"
  printf 'name: alpha\n' >"$h/.Jarvis/.agents/skills/alpha/SKILL.md"
  printf 'name: beta\n'  >"$h/.Jarvis/.agents/skills/beta/SKILL.md"
  printf 'name: grp-gamma\n' >"$h/.Jarvis/.agents/skills/grp/gamma/SKILL.md"
  printf 'rules\n' >"$h/.Jarvis/.agents/AGENTS.md"
  echo "$h"
}

# run <name>: run the script in that sandbox; sets $code and writes <name>.log.
run() {
  HOME="$root/$1" CODEX_HOME="$root/$1/.codex" bash "$script" >"$root/$1.log" 2>&1
  code=$?
}

# A clean home links everything and exits 0.
h=$(home clean); run clean
targets=$(for t in .claude .codex; do for n in alpha beta grp-gamma; do
  printf '%s/%s=%s\n' "$t" "$n" "$(readlink "$h/$t/skills/$n")"; done; done)
want_targets=$(for t in .claude .codex; do
  printf '%s/alpha=../../.agents/skills/alpha\n%s/beta=../../.agents/skills/beta\n%s/grp-gamma=../../.agents/skills/grp/gamma\n' "$t" "$t" "$t"; done)
if [ "$code" = 0 ] && [ "$targets" = "$want_targets" ] \
   && [ "$(find "$h/.claude/skills" -type l | wc -l | tr -d ' ')" = 3 ] \
   && [ "$(find "$h/.codex/skills" -type l | wc -l | tr -d ' ')" = 3 ]; then
  ok "clean home links every Skill into both tools and exits 0"
else
  bad "clean home links every Skill into both tools and exits 0 (exit $code)" "$root/clean.log"
fi

# Running again changes nothing and still exits 0 (correct entries accepted).
run clean
if [ "$code" = 0 ] && ! grep -q '^linked ' "$root/clean.log" && ! grep -q CONFLICT "$root/clean.log"; then
  ok "a second run accepts the correct entries and links nothing"
else
  bad "a second run accepts the correct entries and links nothing (exit $code)" "$root/clean.log"
fi

# An absolute spelling of the right target is also correct.
h=$(home absolute); run absolute
ln -sfn "$h/.Jarvis/.agents/skills/alpha" "$h/.claude/skills/alpha"
run absolute
if [ "$code" = 0 ] && ! grep -q CONFLICT "$root/absolute.log"; then
  ok "an equivalent absolute spelling of the right target is accepted"
else
  bad "an equivalent absolute spelling of the right target is accepted (exit $code)" "$root/absolute.log"
fi

# A clone reached through a symlink (~/.Jarvis -> elsewhere, as in CI's fresh
# home) is still the canonical directory: a second run reports nothing.
h=$(home symlinked)
mv "$h/.Jarvis" "$h/clone"
ln -s "$h/clone" "$h/.Jarvis"
run symlinked; first=$code
run symlinked
if [ "$first" = 0 ] && [ "$code" = 0 ] && ! grep -q CONFLICT "$root/symlinked.log" \
   && [ -L "$h/.claude/skills/alpha" ]; then
  ok "a clone reached through a symlink is accepted on a second run"
else
  bad "a clone reached through a symlink is accepted on a second run (exit $first, $code)" "$root/symlinked.log"
fi

# A dangling entry is replaced.
h=$(home dangling); run dangling
ln -sfn "$h/nowhere" "$h/.claude/skills/beta"
run dangling
if [ "$code" = 0 ] \
   && [ "$(readlink "$h/.claude/skills/beta")" = "../../.agents/skills/beta" ] \
   && ! grep -q CONFLICT "$root/dangling.log"; then
  ok "a dangling entry is replaced"
else
  bad "a dangling entry is replaced (exit $code)" "$root/dangling.log"
fi

# wrong <name> <tool dir> <kind>: a live entry that is not the canonical Skill.
# The entry must be reported, the run must fail, and the entry must be left
# byte-for-byte as it was.
wrong() {
  local name=$1 tool=$2 kind=$3 h entry before after
  h=$(home "$name"); run "$name"
  entry="$h/$tool/skills/alpha"
  rm "$entry"
  mkdir -p "$h/elsewhere/alpha"
  printf 'name: alpha\n' >"$h/elsewhere/alpha/SKILL.md"
  case $kind in
    link) ln -s "$h/elsewhere/alpha" "$entry" ;;
    dir)  cp -R "$h/elsewhere/alpha" "$entry" ;;
    file) printf 'x\n' >"$entry" ;;
  esac
  before=$( { readlink "$entry" || echo notlink; ls -la "$entry"/ 2>/dev/null; cat "$entry" 2>/dev/null; } )
  run "$name"
  after=$( { readlink "$entry" || echo notlink; ls -la "$entry"/ 2>/dev/null; cat "$entry" 2>/dev/null; } )
  if [ "$code" != 0 ] && grep -q "^CONFLICT .*$tool/skills/alpha" "$root/$name.log" \
     && grep -q "expected a link to $h/.Jarvis/.agents/skills/alpha\\." "$root/$name.log" \
     && [ "$before" = "$after" ]; then
    ok "wrong-target $kind under $tool: CONFLICT, nonzero exit, entry unchanged"
  else
    bad "wrong-target $kind under $tool: CONFLICT, nonzero exit, entry unchanged (exit $code)" "$root/$name.log"
  fi
}
wrong wrong-claude-link .claude link
wrong wrong-codex-link  .codex  link
wrong wrong-claude-dir  .claude dir
wrong wrong-claude-file .claude file

# --check changes nothing. snap <home>: every path under the sandbox with its
# link target or content hash, so a created link, directory or file shows.
snap() { (cd "$1" && find . | sort | while IFS= read -r f; do
  if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
  elif [ -f "$f" ]; then printf '%s %s\n' "$f" "$(cksum <"$f")"
  else printf '%s dir\n' "$f"; fi; done); }
runc() { # <name>: --check in that sandbox; sets $code, writes <name>.log
  HOME="$root/$1" CODEX_HOME="$root/$1/.codex" bash "$script" --check >"$root/$1.log" 2>&1
  code=$?
}

# A fully bridged home passes --check and nothing is written.
h=$(home chk-clean); run chk-clean
before=$(snap "$h"); runc chk-clean; after=$(snap "$h")
if [ "$code" = 0 ] && [ "$before" = "$after" ] && grep -q '^checks passed:' "$root/chk-clean.log"; then
  ok "--check on a bridged home exits 0 and writes nothing"
else
  bad "--check on a bridged home exits 0 and writes nothing (exit $code)" "$root/chk-clean.log"
fi

# A home that was never bridged fails --check, names what is missing, and is
# left exactly as it was: no ~/.agents link, no skills directory, no links.
h=$(home chk-fresh)
ln -s .Jarvis/.agents "$h/.agents"
before=$(snap "$h"); runc chk-fresh; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] && grep -q '^MISSING  Claude Code' "$root/chk-fresh.log" \
   && grep -q '^MISSING  .*CLAUDE.md' "$root/chk-fresh.log" && [ ! -e "$h/.claude" ]; then
  ok "--check on an unbridged home exits 1, reports MISSING and creates nothing"
else
  bad "--check on an unbridged home exits 1, reports MISSING and creates nothing (exit $code)" "$root/chk-fresh.log"
fi

# A missing ~/.agents link is reported, not created.
h=$(home chk-noagents)
before=$(snap "$h"); runc chk-noagents; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] && [ ! -e "$h/.agents" ]; then
  ok "--check reports a missing ~/.agents and does not create it"
else
  bad "--check reports a missing ~/.agents and does not create it (exit $code)" "$root/chk-noagents.log"
fi

# One removed link and one dangling link in an otherwise bridged home.
h=$(home chk-partial); run chk-partial
rm "$h/.claude/skills/alpha"; ln -sfn "$h/nowhere" "$h/.codex/skills/beta"
before=$(snap "$h"); runc chk-partial; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] && grep -q '^MISSING  Claude Code: alpha' "$root/chk-partial.log" \
   && grep -q '^DANGLING Codex: beta' "$root/chk-partial.log"; then
  ok "--check reports a removed and a dangling link and repairs neither"
else
  bad "--check reports a removed and a dangling link and repairs neither (exit $code)" "$root/chk-partial.log"
fi

# A wrong-target entry still fails --check.
h=$(home chk-wrong); run chk-wrong
rm "$h/.claude/skills/alpha"; mkdir -p "$h/elsewhere/alpha"; ln -s "$h/elsewhere/alpha" "$h/.claude/skills/alpha"
runc chk-wrong
if [ "$code" = 1 ] && grep -q '^CONFLICT Claude Code' "$root/chk-wrong.log"; then
  ok "--check reports a wrong-target entry"
else
  bad "--check reports a wrong-target entry (exit $code)" "$root/chk-wrong.log"
fi

# A dangling instructions link is reported, not relinked, for each tool.
for f in .claude/CLAUDE.md .codex/AGENTS.md; do
  n="chk-dangling-${f%%/*}"; n=${n/./}
  h=$(home "$n"); run "$n"
  rm "$h/$f"; ln -s "$h/nowhere" "$h/$f"
  before=$(snap "$h"); runc "$n"; after=$(snap "$h")
  if [ "$code" = 1 ] && [ "$before" = "$after" ] && grep -q "^DANGLING .*$f" "$root/$n.log" \
     && [ "$(readlink "$h/$f")" = "$h/nowhere" ]; then
    ok "--check reports a dangling $f and does not relink it"
  else
    bad "--check reports a dangling $f and does not relink it (exit $code)" "$root/$n.log"
  fi
done

# The old ~/.agents -> .Jarvis/agents link is migrated by a normal run, but only reported by --check.
h=$(home chk-oldlink)
ln -s .Jarvis/agents "$h/.agents"
before=$(snap "$h"); runc chk-oldlink; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] && [ "$(readlink "$h/.agents")" = .Jarvis/agents ]; then
  ok "--check reports the old ~/.agents link and does not migrate it"
else
  bad "--check reports the old ~/.agents link and does not migrate it (exit $code)" "$root/chk-oldlink.log"
fi

# An unknown argument is a usage error.
h=$(home chk-usage)
HOME="$h" CODEX_HOME="$h/.codex" bash "$script" --nonsense >"$root/chk-usage.log" 2>&1; code=$?
if [ "$code" = 2 ] && [ ! -e "$h/.claude" ]; then ok "an unknown argument exits 2 and writes nothing"
else bad "an unknown argument exits 2 and writes nothing (exit $code)" "$root/chk-usage.log"; fi

# --- agy (~/.gemini/config/AGENTS.md) ---------------------------------------
# When ~/.gemini/config is absent, agy is skipped and the directory is not created.
h=$(home agy-absent); run agy-absent
if [ "$code" = 0 ] && [ ! -e "$h/.gemini" ] && grep -q '^agy: not installed' "$root/agy-absent.log"; then
  ok "agy: skipped when ~/.gemini/config is absent"
else
  bad "agy: skipped when ~/.gemini/config is absent (exit $code)" "$root/agy-absent.log"
fi

# When ~/.gemini/config exists, AGENTS.md is linked to ../../.agents/AGENTS.md
# and ~/.gemini/GEMINI.md is left untouched.
h=$(home agy-clean)
mkdir -p "$h/.gemini/config"
: >"$h/.gemini/GEMINI.md"
run agy-clean
if [ "$code" = 0 ] && [ -L "$h/.gemini/config/AGENTS.md" ] \
   && [ "$(readlink "$h/.gemini/config/AGENTS.md")" = "../../.agents/AGENTS.md" ] \
   && [ -f "$h/.gemini/GEMINI.md" ] && [ ! -L "$h/.gemini/GEMINI.md" ] && [ ! -s "$h/.gemini/GEMINI.md" ]; then
  ok "agy: creates ~/.gemini/config/AGENTS.md -> ../../.agents/AGENTS.md and leaves ~/.gemini/GEMINI.md untouched"
else
  bad "agy: creates ~/.gemini/config/AGENTS.md -> ../../.agents/AGENTS.md (exit $code)" "$root/agy-clean.log"
fi

# Second run changes nothing; --check passes and writes nothing.
before=$(snap "$h"); run agy-clean; after=$(snap "$h")
if [ "$code" = 0 ] && [ "$before" = "$after" ] && [ -L "$h/.gemini/config/AGENTS.md" ] \
   && [ "$(readlink "$h/.gemini/config/AGENTS.md")" = "../../.agents/AGENTS.md" ] \
   && ! grep -q '^linked ' "$root/agy-clean.log"; then
  ok "agy: second run changes nothing"
else
  bad "agy: second run changes nothing (exit $code)" "$root/agy-clean.log"
fi
before=$(snap "$h"); runc agy-clean; after=$(snap "$h")
if [ "$code" = 0 ] && [ "$before" = "$after" ] && grep -q '^agy instructions:' "$root/agy-clean.log"; then
  ok "agy: --check passes on a linked home and writes nothing"
else
  bad "agy: --check passes on a linked home (exit $code)" "$root/agy-clean.log"
fi

# Missing link: --check reports MISSING and writes nothing.
rm "$h/.gemini/config/AGENTS.md"
before=$(snap "$h"); runc agy-clean; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] && grep -q '^MISSING  .*\.gemini/config/AGENTS\.md' "$root/agy-clean.log"; then
  ok "agy: --check reports MISSING and writes nothing"
else
  bad "agy: --check reports MISSING and writes nothing (exit $code)" "$root/agy-clean.log"
fi

# Non-empty different file: reported as CONFLICT and left byte-identical by both normal run and --check.
printf 'my own agy rules\n' >"$h/.gemini/config/AGENTS.md"
before_sum=$(cksum <"$h/.gemini/config/AGENTS.md")
run agy-clean; rc1=$code
after_sum1=$(cksum <"$h/.gemini/config/AGENTS.md")
runc agy-clean; rc2=$code
after_sum2=$(cksum <"$h/.gemini/config/AGENTS.md")
if [ "$rc1" = 1 ] && [ "$rc2" = 1 ] && [ "$before_sum" = "$after_sum1" ] && [ "$before_sum" = "$after_sum2" ] \
   && [ ! -L "$h/.gemini/config/AGENTS.md" ] && grep -q '^CONFLICT .*\.gemini/config/AGENTS\.md' "$root/agy-clean.log"; then
  ok "agy: non-empty different file reported as CONFLICT and left byte-identical"
else
  bad "agy: non-empty different file reported as CONFLICT (exit $rc1, $rc2)" "$root/agy-clean.log"
fi

# Dangling link: --check reports DANGLING without relinking; normal run relinks.
rm "$h/.gemini/config/AGENTS.md"
ln -s "$h/nowhere" "$h/.gemini/config/AGENTS.md"
before=$(snap "$h"); runc agy-clean; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] && grep -q '^DANGLING .*\.gemini/config/AGENTS\.md' "$root/agy-clean.log"; then
  ok "agy: --check reports a dangling link and does not relink it"
else
  bad "agy: --check reports a dangling link (exit $code)" "$root/agy-clean.log"
fi
run agy-clean
if [ "$code" = 0 ] && [ "$(readlink "$h/.gemini/config/AGENTS.md")" = "../../.agents/AGENTS.md" ]; then
  ok "agy: normal run relinks a dangling link"
else
  bad "agy: normal run relinks a dangling link (exit $code)" "$root/agy-clean.log"
fi

# --- Pruning stale bridge links when a canonical Skill is removed ------------
# Remove one top-level Skill (beta) and one grouped Skill (grp/gamma).
# --check must report DANGLING and remove nothing; a normal run must prune the
# stale owned links in both tools and pass a follow-up --check.
h=$(home prune-removed); run prune-removed
rm -rf "$h/.Jarvis/.agents/skills/beta" "$h/.Jarvis/.agents/skills/grp"
before=$(snap "$h"); runc prune-removed; after=$(snap "$h")
if [ "$code" = 1 ] && [ "$before" = "$after" ] \
   && grep -q '^DANGLING Claude Code: beta ' "$root/prune-removed.log" \
   && grep -q '^DANGLING Claude Code: grp-gamma ' "$root/prune-removed.log" \
   && grep -q '^DANGLING Codex: beta ' "$root/prune-removed.log" \
   && grep -q '^DANGLING Codex: grp-gamma ' "$root/prune-removed.log"; then
  ok "prune: --check reports stale links for removed Skills and removes nothing"
else
  bad "prune: --check reports stale links for removed Skills (exit $code)" "$root/prune-removed.log"
fi

run prune-removed
if [ "$code" = 0 ] \
   && [ ! -L "$h/.claude/skills/beta" ] && [ ! -L "$h/.claude/skills/grp-gamma" ] \
   && [ ! -L "$h/.codex/skills/beta" ]  && [ ! -L "$h/.codex/skills/grp-gamma" ] \
   && [ -L "$h/.claude/skills/alpha" ]  && [ -L "$h/.codex/skills/alpha" ] \
   && grep -q '^pruned   Claude Code: beta ' "$root/prune-removed.log" \
   && grep -q '^pruned   Claude Code: grp-gamma ' "$root/prune-removed.log" \
   && grep -q '^pruned   Codex: beta ' "$root/prune-removed.log" \
   && grep -q '^pruned   Codex: grp-gamma ' "$root/prune-removed.log"; then
  ok "prune: normal run removes stale bridge links for removed Skills and exits 0"
else
  bad "prune: normal run removes stale bridge links for removed Skills (exit $code)" "$root/prune-removed.log"
fi

runc prune-removed
if [ "$code" = 0 ] && grep -q '^checks passed:' "$root/prune-removed.log"; then
  ok "prune: follow-up --check passes after stale links are pruned"
else
  bad "prune: follow-up --check passes after stale links are pruned (exit $code)" "$root/prune-removed.log"
fi

# An absolute owned target ($HOME/.agents/skills/<removed>) is also pruned.
h=$(home prune-abs); run prune-abs
ln -sfn "$h/.agents/skills/beta" "$h/.claude/skills/beta"
rm -rf "$h/.Jarvis/.agents/skills/beta"
run prune-abs
if [ "$code" = 0 ] && [ ! -L "$h/.claude/skills/beta" ] && [ ! -L "$h/.codex/skills/beta" ]; then
  ok "prune: removes stale bridge link with absolute ~/.agents/skills target"
else
  bad "prune: removes stale bridge link with absolute ~/.agents/skills target (exit $code)" "$root/prune-abs.log"
fi

# An absolute $CANONICAL target ($HOME/.Jarvis/.agents/skills/<removed>) is pruned.
# Use a symlinked clone (~/.Jarvis -> ~/clone) so $CANONICAL and $CANONICAL_PARENT/skills
# are distinct paths and both branches are exercised.
h=$(home prune-canonical)
mv "$h/.Jarvis" "$h/clone"
ln -s "$h/clone" "$h/.Jarvis"
run prune-canonical
ln -sfn "$h/.Jarvis/.agents/skills/beta" "$h/.claude/skills/beta"
ln -sfn "$h/clone/.agents/skills/beta" "$h/.codex/skills/beta"
rm -rf "$h/clone/.agents/skills/beta"
run prune-canonical
if [ "$code" = 0 ] && [ ! -L "$h/.claude/skills/beta" ] && [ ! -L "$h/.codex/skills/beta" ]; then
  ok "prune: removes stale bridge links with absolute CANONICAL and CANONICAL_PARENT targets"
else
  bad "prune: removes stale bridge links with absolute CANONICAL and CANONICAL_PARENT targets (exit $code)" "$root/prune-canonical.log"
fi

# Foreign dangling links, prefix-sibling/wrong-hop/traversal escapes, and
# reserved Codex entries are NEVER pruned.
h=$(home prune-foreign); run prune-foreign
ln -s "$h/nowhere" "$h/.claude/skills/foreign"
ln -s "/nonexistent/.agents/skills/x" "$h/.claude/skills/other-tree"
ln -s "../../.agents/skillsX/x" "$h/.claude/skills/prefix-sibling"
ln -s "../../../.agents/skills/x" "$h/.claude/skills/wrong-hops"
ln -s "../../.agents/skills/../../nowhere" "$h/.codex/skills/escape"
ln -s "../../.agents/skills/gone" "$h/.codex/skills/codex-primary-runtime"
run prune-foreign
if [ "$code" = 1 ] \
   && [ -L "$h/.claude/skills/foreign" ] && [ "$(readlink "$h/.claude/skills/foreign")" = "$h/nowhere" ] \
   && [ -L "$h/.claude/skills/other-tree" ] && [ "$(readlink "$h/.claude/skills/other-tree")" = "/nonexistent/.agents/skills/x" ] \
   && [ -L "$h/.claude/skills/prefix-sibling" ] && [ "$(readlink "$h/.claude/skills/prefix-sibling")" = "../../.agents/skillsX/x" ] \
   && [ -L "$h/.claude/skills/wrong-hops" ] && [ "$(readlink "$h/.claude/skills/wrong-hops")" = "../../../.agents/skills/x" ] \
   && [ -L "$h/.codex/skills/escape" ]   && [ "$(readlink "$h/.codex/skills/escape")" = "../../.agents/skills/../../nowhere" ] \
   && [ -L "$h/.codex/skills/codex-primary-runtime" ] && [ "$(readlink "$h/.codex/skills/codex-primary-runtime")" = "../../.agents/skills/gone" ] \
   && grep -q '^DANGLING Claude Code: foreign ' "$root/prune-foreign.log" \
   && grep -q '^DANGLING Claude Code: other-tree ' "$root/prune-foreign.log" \
   && grep -q '^DANGLING Claude Code: prefix-sibling ' "$root/prune-foreign.log" \
   && grep -q '^DANGLING Claude Code: wrong-hops ' "$root/prune-foreign.log" \
   && grep -q '^DANGLING Codex: escape ' "$root/prune-foreign.log" \
   && ! grep -q 'codex-primary-runtime' "$root/prune-foreign.log"; then
  ok "prune: foreign, prefix-sibling, wrong-hop, traversal and reserved dangling links are left untouched"
else
  bad "prune: foreign, prefix-sibling, wrong-hop, traversal and reserved dangling links left untouched (exit $code)" "$root/prune-foreign.log"
fi

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
