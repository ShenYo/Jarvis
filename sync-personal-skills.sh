#!/bin/bash
# Rebuild the symlink bridges that let AI tools discover the skills in
# .agents/skills/, and the personal instructions in .agents/AGENTS.md.
# Idempotent — run it any time, especially after adding or removing a skill.
#
# Layout:
#   ~/.Jarvis/.agents/skills/<name>/  canonical content (this repo)
#   ~/.Jarvis/.agents/AGENTS.md       personal rules for every project
#   ~/.agents                      -> .Jarvis/.agents
#   ~/.claude/skills/<name>        -> ../../.agents/skills/<name>
#   ~/.codex/skills/<name>         -> ../../.agents/skills/<name>
#   ~/.claude/CLAUDE.md            -> ../.agents/AGENTS.md
#   ~/.codex/AGENTS.md             -> ../.agents/AGENTS.md
#   ~/.gemini/config/AGENTS.md     -> ../../.agents/AGENTS.md
#
# Skills may also be grouped one level deep — .agents/skills/git/commit/ links
# as ~/.claude/skills/git-commit, from that skill's own `name:` field.
#
# Why a script: the bridge was previously hand-made, and by 2026-09-07 ten of
# the thirty skills had no symlink at all, so Claude Code could not see them.
# Nothing detected that. A rebuild that can be re-run makes the drift fixable,
# and the checks below make it visible.
#
# Usage: sync-personal-skills.sh [--check]
#   --check  change nothing: report every link that a normal run would create,
#            repair or prune as MISSING, DANGLING or CONFLICT, and exit 1 when
#            there is any. scripts/doctor.sh runs it this way.
set -euo pipefail

check=0
case "${1-}" in
  "") ;;
  --check) check=1 ;;
  -h|--help) sed -n '/^# Usage:/,/doctor.sh runs it this way/s/^# \{0,1\}//p' "$0"; exit 0 ;;
  *) sed -n '/^# Usage:/,/doctor.sh runs it this way/s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
[ "$#" -le 1 ] || { echo "usage: sync-personal-skills.sh [--check]" >&2; exit 2; }

CANONICAL="$HOME/.Jarvis/.agents/skills"

if [ ! -d "$CANONICAL" ]; then
  echo "error: $CANONICAL not found — is this repo cloned at ~/.Jarvis?" >&2
  exit 1
fi

# ~/.agents is the path every other symlink resolves through, and it has to stay
# a symlink into this repo. There is normally no syncing to do — ~/.agents and
# .Jarvis/.agents are the same bytes, same inode, so they cannot drift. The one
# way this layout breaks is if something replaces that symlink with a real
# directory: then two copies of every skill exist, edits land in whichever one
# the tool happened to open, and nothing says so. Check for it loudly.
AGENTS_LINK="$HOME/.agents"
CANONICAL_PARENT=$(cd "$CANONICAL/.." && pwd -P)

# The canonical directory was renamed from agents/ to .agents/, to match the
# ~/.agents name it is reached through. A link still naming the old directory
# is migrated -- that exact target only, so a link someone pointed elsewhere on
# purpose is still reported rather than rewritten.
if [ "$check" = 0 ] && [ -L "$AGENTS_LINK" ] && [ "$(readlink "$AGENTS_LINK")" = .Jarvis/agents ] \
   && [ ! -e "$HOME/.Jarvis/agents" ]; then
  ln -sfn .Jarvis/.agents "$AGENTS_LINK"
  echo "migrated ~/.agents -> .Jarvis/.agents (was .Jarvis/agents)"
fi

if [ -L "$AGENTS_LINK" ]; then
  resolved=$(cd -P "$AGENTS_LINK" 2>/dev/null && pwd -P) || resolved=""
  if [ "$resolved" != "$CANONICAL_PARENT" ]; then
    echo "error: ~/.agents resolves to ${resolved:-a missing target}," >&2
    echo "       but this repo's content is at $CANONICAL_PARENT." >&2
    echo "       Point it here, or clone this repo where it already points." >&2
    exit 1
  fi
elif [ -d "$AGENTS_LINK" ]; then
  echo "error: ~/.agents is a real directory, not a symlink into this repo." >&2
  echo "       A second copy of the skills exists and the two will drift." >&2
  echo "       Diff it against $CANONICAL_PARENT, keep whichever is current," >&2
  echo "       then replace ~/.agents with the symlink." >&2
  exit 1
elif [ -e "$AGENTS_LINK" ]; then
  echo "error: ~/.agents exists but is neither a symlink nor a directory." >&2
  exit 1
elif [ "$check" = 1 ]; then
  echo "error: ~/.agents does not exist; a normal run would link it to .Jarvis/.agents." >&2
  exit 1
else
  ln -s .Jarvis/.agents "$AGENTS_LINK"
  echo "created  ~/.agents -> .Jarvis/.agents"
fi

fail=0

# What counts as a skill: a directory containing SKILL.md — not merely a
# directory. Some skills are grouped under a container that holds no SKILL.md
# of its own (a consumer project keeps four under .agents/skills/git/), and
# treating every directory as a skill both links the container, which no tool
# can load, and hides the real skills inside it. Depth 2 covers one level of grouping.
#
# The link name comes from the skill's own `name:` frontmatter, because that is
# what the tools match on; git/commit declares `name: git-commit`. Falling back
# to the directory name keeps a skill that omits the field working.
#
# Emits "<relative path>\t<link name>" per skill.
skills() {
  local dir rel name
  while IFS= read -r dir; do
    rel=${dir#"$CANONICAL"/}
    name=$(sed -n 's/^name:[[:space:]]*//p' "$dir/SKILL.md" | head -1 | tr -d '\r')
    [ -n "$name" ] || name=$(basename "$dir")
    printf '%s\t%s\n' "$rel" "$name"
  done < <(find "$CANONICAL" -mindepth 1 -maxdepth 2 -type d \
             -exec test -f '{}/SKILL.md' \; -print | sort)
}

# bridge <target dir> <label> [names to leave alone...]
#
# Reserved names are directories the tool owns. They are skipped when linking
# and exempt from the dangling check, so this script never reports on or
# touches something another tool installed.
# A bridge link points through ~/.agents rather than at this repository, so it
# survives the clone moving. That indirection is spelled relatively, which is
# why it needs the right number of hops: "../../" reaches $HOME only from a
# directory exactly two levels below it. That holds for ~/.claude/skills and
# the default ~/.codex/skills, and fails for a CODEX_HOME anywhere else --
# with CODEX_HOME=~/.config/codex/home every link resolved to
# ~/.config/codex/.agents/skills/<name> and dangled. The script did report it,
# loudly, as 36 DANGLING lines and a failed run, but it had already created 36
# broken links to get there. Count the hops instead of assuming two, and fall
# back to an absolute path through ~/.agents for a bridge directory outside
# $HOME, where no number of ".." reaches it.
agents_prefix() {
  local dir=$1 rest hops prefix=''
  dir=$(cd "$dir" && pwd -P) || { printf '%s\n' "$HOME/.agents/skills"; return; }
  local home
  home=$(cd "$HOME" && pwd -P) || home=$HOME
  if [ "$dir" = "$home" ]; then
    printf '%s\n' ".agents/skills"
    return
  fi
  case $dir in
    "$home"/*) rest=${dir#"$home"/} ;;
    *) printf '%s\n' "$HOME/.agents/skills"; return ;;
  esac
  hops=$(printf '%s' "$rest" | awk -F/ '{print NF}')
  while [ "$hops" -gt 0 ]; do
    prefix="../$prefix"
    hops=$((hops - 1))
  done
  printf '%s\n' "${prefix}.agents/skills"
}

# is_owned_skill_target <link target> <expected prefix>
#
# True only when a symlink target points inside the canonical skills tree
# (relative through ~/.agents, absolute through ~/.agents, or into ~/.Jarvis),
# with no "." or ".." path segments that could escape it.
is_owned_skill_target() {
  local dest=$1 prefix=$2 rel=""
  case "$dest" in
    "$prefix"/*) rel=${dest#"$prefix"/} ;;
    "$HOME/.agents/skills"/*) rel=${dest#"$HOME/.agents/skills"/} ;;
    "$CANONICAL"/*) rel=${dest#"$CANONICAL"/} ;;
    "$CANONICAL_PARENT/skills"/*) rel=${dest#"$CANONICAL_PARENT/skills"/} ;;
    *) return 1 ;;
  esac
  [ -n "$rel" ] || return 1
  case "/$rel/" in
    */../*|*/./*) return 1 ;;
  esac
  return 0
}

bridge() {
  local target="$1" label="$2"
  shift 2
  local reserved=" $* "

  if [ "$check" = 1 ] && [ ! -d "$target" ]; then
    echo "MISSING  $label: $target does not exist; a normal run would create it and link every Skill" >&2
    fail=1
    return 0
  fi
  [ "$check" = 1 ] || mkdir -p "$target"

  local prefix
  prefix=$(agents_prefix "$target")

  local created=0 rel name link want got where
  while IFS=$'\t' read -r rel name; do
    link="$target/$name"
    # -e is false for a dangling symlink, so a broken link is replaced too.
    if [ ! -e "$link" ] && [ "$check" = 1 ]; then
      : # reported below as MISSING (or DANGLING), nothing is created in a check
    elif [ ! -e "$link" ]; then
      ln -sfn "$prefix/$rel" "$link"
      echo "linked   $label: $name"
      created=$((created + 1))
    else
      # A live entry is only right if it resolves to this Skill's canonical
      # directory. Anything else -- another copy, a real directory, a file --
      # would load the wrong Skill while every check passed. Report it; never
      # repair it, because it may have been put there on purpose.
      want=$(cd -P "$CANONICAL/$rel" 2>/dev/null && pwd -P) || want="$CANONICAL/$rel"
      got=$(cd -P "$link" 2>/dev/null && pwd -P) || got=""
      if [ "$got" != "$want" ]; then
        if [ -L "$link" ]; then
          where="points at $(readlink "$link")"
        else
          where="is not a symlink"
        fi
        echo "CONFLICT $label: $link $where; expected a link to $want." >&2
        echo "         Left alone: it may be there on purpose. Move it away, then run this again." >&2
        fail=1
      fi
    fi
  done < <(skills)

  # Prune dangling links this script owns (skills removed from the canonical
  # tree) on a normal run; leave foreign dangling links untouched and reported.
  local pruned=0 dest
  for link in "$target"/*; do
    [ -e "$link" ] && continue
    [ -L "$link" ] || continue   # the unexpanded glob of an empty directory
    name=$(basename "$link")
    case "$reserved" in *" $name "*) continue ;; esac
    dest=$(readlink "$link")
    if [ "$check" = 0 ] && is_owned_skill_target "$dest" "$prefix"; then
      rm -- "$link"
      echo "pruned   $label: $name -> $dest (removed skill)"
      pruned=$((pruned + 1))
      continue
    fi
    echo "DANGLING $label: $name -> $dest" >&2
    fail=1
  done

  local total
  total=$(find "$target" -maxdepth 1 -mindepth 1 | wc -l | tr -d ' ')
  if [ "$pruned" -gt 0 ]; then
    echo "$label: $created new link(s), $pruned pruned; $total entries"
  else
    echo "$label: $created new link(s); $total entries"
  fi

  # Every canonical skill must be reachable.
  while IFS=$'\t' read -r rel name; do
    if [ ! -e "$target/$name" ]; then
      echo "MISSING  $label: $name ($rel) has no link in $target" >&2
      fail=1
    fi
  done < <(skills)
}

bridge "$HOME/.claude/skills" "Claude Code"

# Personal instructions for every project. Claude Code loads ~/.claude/CLAUDE.md
# in every session wherever it starts, alongside a project's own CLAUDE.md, so
# this is where a rule meant for all projects belongs -- not a project's auto
# memory, which only loads for sessions started in that project. The language
# rule lived only in two projects' memory, so a session started anywhere else
# never saw it and replied in English. Codex does the same with
# $CODEX_HOME/AGENTS.md and agy with ~/.gemini/config/AGENTS.md, so both get
# the same link, below.
#
# The content lives here, versioned, and each tool's file is a link to it
# through ~/.agents, the same stable address the skill links use: one file, no
# copies. Only a missing or dangling link is (re)created. A real file there
# holds instructions someone wrote, and a live link elsewhere is a choice
# someone made; either is reported, never replaced.
GLOBAL_RULES="$CANONICAL_PARENT/AGENTS.md"
# Where a link actually leads, compared as a resolved file rather than as the
# string readlink returns, so an equivalent spelling of the right target --
# absolute, or through ~/.agents -- is recognised as correct.
resolves_to_rules() {
  local dest
  dest=$(cd -P "$(dirname "$1")" 2>/dev/null && cd -P "$(dirname "$(readlink "$1")")" 2>/dev/null && pwd -P) || return 1
  [ "$dest/$(basename "$(readlink "$1")")" = "$(cd -P "$(dirname "$GLOBAL_RULES")" && pwd -P)/AGENTS.md" ]
}

# link_rules <link path> <label>
#
# The link is spelled relatively through ~/.agents, like the skill links, and
# for the same reason its hops are computed rather than assumed: ~/.claude can
# itself be a symlink (a dotfiles checkout, say), and "../" then resolves from
# wherever it really lives. agents_prefix handles that, and falls back to an
# absolute path through ~/.agents when the directory lives outside $HOME.
link_rules() {
  local link=$1 label=$2 target
  target="$(agents_prefix "$(dirname "$link")" | sed 's|/skills$||')/AGENTS.md"
  if [ -L "$link" ] && [ -e "$link" ] && resolves_to_rules "$link"; then
    echo "$label instructions: $link -> $(readlink "$link")"
  elif [ -L "$link" ] && [ ! -e "$link" ] && [ "$check" = 1 ]; then
    echo "DANGLING $link -> $(readlink "$link"); a normal run would relink it to $target" >&2
    fail=1
  elif [ -L "$link" ] && [ ! -e "$link" ]; then
    ln -sfn "$target" "$link"
    echo "relinked $link -> $target (was dangling)"
  elif [ -L "$link" ]; then
    echo "CONFLICT $link -> $(readlink "$link"), which is not $GLOBAL_RULES." >&2
    echo "         Left alone: a live link elsewhere was put there on purpose." >&2
    fail=1
  elif [ -e "$link" ]; then
    echo "CONFLICT $link is a real file. Left alone: it holds instructions" >&2
    echo "         someone wrote. Move what it should keep into $GLOBAL_RULES," >&2
    echo "         remove it, and run this again." >&2
    fail=1
  elif [ "$check" = 1 ]; then
    echo "MISSING  $link does not exist; a normal run would link it to $target" >&2
    fail=1
  else
    ln -s "$target" "$link"
    echo "linked   $link -> $target"
  fi
  # Whatever was done above, check where the link really leads: creating one is
  # not the same as it reaching the rules.
  if [ -L "$link" ] && ! resolves_to_rules "$link" && [ "$fail" -eq 0 ]; then
    echo "BROKEN   $link -> $(readlink "$link") does not reach $GLOBAL_RULES" >&2
    fail=1
  fi
}

echo ""
if [ ! -f "$GLOBAL_RULES" ]; then
  echo "MISSING  $GLOBAL_RULES -- the personal instructions are not in this checkout" >&2
  fail=1
else
  link_rules "$HOME/.claude/CLAUDE.md" "Claude Code"
fi

# Codex reads user skills from $CODEX_HOME/skills. Its own skill-installer says
# so ("Install Codex skills into $CODEX_HOME/skills"), and its list-skills.py
# counts a directory as installed with os.path.isdir, which follows symlinks —
# so the same bridge applies. Its built-ins live in .system (marked by
# .codex-system-skills.marker) and codex-primary-runtime; leave both alone.
#
# Only bridged when Codex is actually installed, so this stays a no-op on a
# machine that does not have it. Installation is decided by the Codex home
# itself, not by skills/ inside it: a fresh Codex install has the home but has
# never created skills/, and testing the inner directory reported "not
# installed" on a machine that had it — leaving Codex with no skills at all
# while saying nothing was wrong. The Claude Code branch above creates its
# target with mkdir -p; this one now does the same through bridge().
CODEX_HOME_DIR="${CODEX_HOME:-$HOME/.codex}"
CODEX_DIR="$CODEX_HOME_DIR/skills"
if [ -d "$CODEX_HOME_DIR" ]; then
  echo ""
  bridge "$CODEX_DIR" "Codex" ".system" "codex-primary-runtime"
  # Codex reads $CODEX_HOME/AGENTS.override.md instead of AGENTS.md when it
  # exists and is not empty, so an override would silently hide the link.
  if [ -f "$GLOBAL_RULES" ]; then
    link_rules "$CODEX_HOME_DIR/AGENTS.md" "Codex"
    if [ -s "$CODEX_HOME_DIR/AGENTS.override.md" ]; then
      echo "SHADOWED $CODEX_HOME_DIR/AGENTS.override.md exists, so Codex reads it instead of" >&2
      echo "         AGENTS.md. Move what it should keep into $GLOBAL_RULES." >&2
      fail=1
    fi
  fi
else
  echo ""
  echo "Codex: not installed ($CODEX_HOME_DIR absent) — skipped."
fi

# agy (Antigravity CLI 1.5.18 and Antigravity IDE 2.24.0) shares
# ~/.gemini/config/ as its global customization root and loads
# ~/.gemini/config/AGENTS.md (including through a symlink), without touching
# ~/.gemini/GEMINI.md (which Gemini CLI shares). Only linked when
# ~/.gemini/config exists.
# agy discovers ~/.agents/skills/ natively; no Skill links under ~/.gemini/config/skills/ (see docs/architecture.md).
AGY_CONFIG_DIR="$HOME/.gemini/config"
if [ -d "$AGY_CONFIG_DIR" ]; then
  echo ""
  if [ -f "$GLOBAL_RULES" ]; then
    link_rules "$AGY_CONFIG_DIR/AGENTS.md" "agy"
  fi
else
  echo ""
  echo "agy: not installed ($AGY_CONFIG_DIR absent) — skipped."
fi

# A top-level directory that neither is a skill nor groups any is dead weight —
# most likely a skill whose SKILL.md is missing, which no tool would report.
echo ""
while IFS= read -r dir; do
  [ -f "$dir/SKILL.md" ] && continue
  if find "$dir" -mindepth 2 -maxdepth 2 -name SKILL.md | grep -q .; then
    echo "note: $(basename "$dir")/ groups skills and is correctly not linked itself."
    continue
  fi
  echo "NO SKILL.md  $(basename "$dir") is neither a skill nor a group" >&2
  fail=1
done < <(find "$CANONICAL" -maxdepth 1 -mindepth 1 -type d | sort)

if [ "$fail" -ne 0 ]; then
  echo "checks FAILED — see above." >&2
  exit 1
fi

echo "checks passed: every skill is linked into every installed tool under its declared name, no link dangles, and no directory is a skill with its SKILL.md missing."
