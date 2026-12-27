#!/usr/bin/env bash
# Set up the owner's vault: the folder of notes that holds preferences, project history, decisions
# and lessons, outside every project (docs/session-notes.md, "The vault").
#
# On a missing or empty folder it creates the vault: folders, templates, ignore rules, a Git
# repository and the commit check (scripts/vault-pre-commit.sh). It adds no remote, makes no commit
# and pushes nothing. On a vault that exists, such as a fresh clone, it writes no vault file: it
# installs the commit check where there is none, and says what is missing. It overwrites nothing.
#
# Usage: setup-vault.sh [--check] <path>
#   <path>   the vault's folder
#   --check  change nothing: is this a vault with the commit check and the machine/ ignore rule?
#   Exit: 0 done, or all in place; 1 refused, failed or not in place; 2 usage or internal error.
set -uo pipefail

usage() { sed -n '/^# Usage:/,/2 usage or internal error/s/^# \{0,1\}//p' "$0"; }

check=0
case "${1-}" in
  --check) check=1; shift ;;
  -h|--help) usage; exit 0 ;;
esac
if [ "$#" != 1 ] || [ -z "$1" ]; then usage >&2; exit 2; fi
case $1 in -*) usage >&2; exit 2 ;; esac
path=$1

# With CDPATH set, `cd` can go to another folder of the same name.
unset CDPATH
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P) || exit 2
source_hook="$here/vault-pre-commit.sh"
[ -f "$source_hook" ] || { echo "setup-vault: $source_hook is missing" >&2; exit 2; }

say() { printf '%s\n' "$*"; }
fail() { printf 'setup-vault: %s\n' "$*" >&2; exit 1; }

command -v git >/dev/null 2>&1 || fail "git is not installed"
# A caller's repository variables must not steer the Git commands below to another repository.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

# A vault exists: its folder is the top of a Git work tree, and it has Home.md, or projects/ beside
# general/ or personal/.
is_vault() {
  [ -e "$vault/.git" ] && { [ -f "$vault/Home.md" ] ||
    { [ -d "$vault/projects" ] && { [ -d "$vault/general" ] || [ -d "$vault/personal" ]; }; }; } &&
    top=$(git -C "$vault" rev-parse --show-toplevel 2>/dev/null) && [ "$top" -ef "$vault" ]
}

# find_hook: sets $hooks_dir, the repository's own hooks folder, and $elsewhere, the folder Git runs
# hooks from instead when core.hooksPath names another one.
find_hook() {
  local common hp
  common=$(git -C "$vault" rev-parse --git-common-dir) || fail "cannot read the Git repository in $vault"
  case $common in /*) ;; *) common="$vault/$common" ;; esac
  hooks_dir="$common/hooks"
  elsewhere=""
  if hp=$(git -C "$vault" config --path --get core.hooksPath); then
    case $hp in /*) ;; *) hp="$vault/$hp" ;; esac
    [ "$hp" -ef "$hooks_dir" ] || elsewhere=$hp
  fi
}

# hook_state: ours (in place), noexec (ours, but Git would skip it), none, or other.
hook_state() {
  local hook="$hooks_dir/pre-commit"
  if [ ! -e "$hook" ] && [ ! -L "$hook" ]; then echo none
  elif [ -f "$hook" ] && cmp -s "$source_hook" "$hook"; then
    if [ -x "$hook" ]; then echo ours; else echo noexec; fi
  else echo other
  fi
}

# ignored <path>: a .gitignore of the vault ignores it. The person's global ignore file and
# .git/info/exclude do not travel with a clone.
ignored() {
  git -C "$vault" -c core.excludesFile=/dev/null check-ignore -q --no-index -- "$1" &&
    case $(git -C "$vault" -c core.excludesFile=/dev/null check-ignore -v --no-index -- "$1") in
      .gitignore:*|*/.gitignore:*) true ;; *) false ;;
    esac
}

warn_gitleaks() {
  command -v gitleaks >/dev/null 2>&1 || [ -x /opt/homebrew/bin/gitleaks ] || [ -x /usr/local/bin/gitleaks ] ||
    say "warning: gitleaks is not installed, so the commit check refuses every commit until it is (macOS: brew install gitleaks)"
}

# install_hook: put the commit check in place where there is none; status 1 when it cannot be.
install_hook() {
  find_hook
  case $(hook_state) in
    ours) say "ok    the commit check is installed" ;;
    other)
      say "PROBLEM  $hooks_dir/pre-commit is a different hook; it is left as it is, so the commit check is not installed."
      say "         Compare it with $source_hook, move it away if you do not need it, then run this again."
      return 1 ;;
    *)
      mkdir -p "$hooks_dir" && cp "$source_hook" "$hooks_dir/pre-commit" && chmod +x "$hooks_dir/pre-commit" ||
        fail "could not install the commit check in $hooks_dir"
      say "done  installed the commit check" ;;
  esac
  [ -z "$elsewhere" ] || {
    say "PROBLEM  core.hooksPath makes Git run hooks from $elsewhere, so the commit check will not run in this vault."
    return 1
  }
}

# ---- what is at the path ---------------------------------------------------------------------
vault=""
kind=other
if [ -d "$path" ]; then
  vault=$(cd -- "$path" && pwd -P) || fail "cannot enter $path"
  entries=$(ls -A -- "$vault") || fail "cannot list $vault"
  if [ -z "$entries" ]; then kind=empty; elif is_vault; then kind=vault; fi
elif [ ! -e "$path" ] && [ ! -L "$path" ]; then
  kind=missing
fi

if [ "$check" = 1 ]; then
  [ "$kind" = vault ] || { say "PROBLEM  $path is not a vault (a Git repository with Home.md, or projects/ and general/)"; exit 1; }
  rc=0
  find_hook
  case $(hook_state) in
    ours) say "ok    the commit check is installed" ;;
    noexec) say "PROBLEM  the commit check is not executable, so Git skips it"; rc=1 ;;
    none) say "PROBLEM  the commit check is not installed"; rc=1 ;;
    other) say "PROBLEM  $hooks_dir/pre-commit is not this commit check"; rc=1 ;;
  esac
  [ -z "$elsewhere" ] || { say "PROBLEM  core.hooksPath makes Git run hooks from $elsewhere"; rc=1; }
  if ignored machine/probe; then say "ok    machine/ is ignored"; else say "PROBLEM  machine/ is not ignored"; rc=1; fi
  warn_gitleaks
  exit "$rc"
fi

case $kind in
  vault)
    say "setup-vault: $vault is a vault already; no vault file is written"
    rc=0
    install_hook || rc=1
    for d in projects general personal machine templates; do
      [ -d "$vault/$d" ] || say "missing  folder $d/"
    done
    ignored machine/probe || say "missing  ignore rule /machine/ in .gitignore"
    ignored .obsidian/workspace.json || say "missing  ignore rule .obsidian/workspace*.json in .gitignore"
    ignored .trash/probe || say "missing  ignore rule .trash/ in .gitignore"
    ignored .DS_Store || say "missing  ignore rule .DS_Store in .gitignore"
    warn_gitleaks
    exit "$rc" ;;
  other) fail "$path is neither empty nor a vault (a Git repository with Home.md, or projects/ and general/); nothing was changed" ;;
esac

# ---- a new vault -------------------------------------------------------------------------------
# A vault lies outside every repository: look at the nearest folder that exists.
near=$path
while [ ! -d "$near" ]; do near=$(dirname -- "$near"); done
if top=$(git -C "$near" rev-parse --show-toplevel 2>/dev/null); then
  fail "$path is inside the Git repository $top; choose a place outside it. Nothing was changed"
fi
mkdir -p -- "$path" || fail "could not create $path"
vault=$(cd -- "$path" && pwd -P) || fail "cannot enter $path"
git init -q -b main "$vault" || fail "git init failed (Git 2.28 or newer is needed)"
for d in projects general personal machine templates; do
  mkdir "$vault/$d" || fail "could not create $vault/$d"
done
# Git keeps no empty folder, so these three would be absent from a clone.
for d in projects general personal; do : >"$vault/$d/.gitkeep" || fail "could not write $vault/$d/.gitkeep"; done

# write <file>: stdin to a new vault file.
write() { cat >"$vault/$1" || fail "could not write $vault/$1"; }

write .gitignore <<'VAULT'
# This computer only: never committed, never pushed.
/machine/
.obsidian/workspace*.json
.trash/
.DS_Store
VAULT

write Home.md <<'VAULT'
# Home

My experience pack: preferences, project history, decisions and lessons.

- `projects/<owner>/<repo>/`: `overview.md`, `timeline.md`, `stories/`, `decisions/`, `lessons.md`
- `general/`: lessons that hold across projects
- `personal/`: how I like to work
- `machine/`: this computer only, ignored by Git
- `templates/`: the shape of each kind of note

Entries, headings included, may be written in my own language. The front matter keys and the file
names stay in English.

An agent writes entries as `status: draft`; what I accept becomes `status: confirmed`.
No secrets in any folder: no private key, passphrase, password or token.
VAULT

write templates/overview.md <<'VAULT'
---
type: overview
project:
status: draft
updated:
sources: []
tags: []
---

# <owner>/<repo>

**What it is:** two or three sentences. This page holds the structure and links only: dates,
versions and status go in `timeline.md`.

## Structure

| Where | What |
| --- | --- |
| [[projects/<owner>/<repo>/timeline\|Timeline]] | What happened, and what is still open |
| [[projects/<owner>/<repo>/lessons\|Lessons]] | Pitfalls of this project |

## Stories

- [[story]]: one sentence

## Decisions

- [[decision]]: one sentence

## In the repository

- [README](<url>): one sentence
VAULT

write templates/timeline.md <<'VAULT'
---
type: timeline
project:
status: draft
updated:
sources: []
tags: []
---

# Timeline: <owner>/<repo>

| Date | What happened | More |
| --- | --- | --- |

## Still open
VAULT

write templates/story.md <<'VAULT'
---
type: story
project:
status: draft
updated:
sources: []
tags: []
---

# <title>

## Problem

## What happened

## Tried without success

Optional: what was tried, and why it failed. Leave the section out if there is nothing.

## Outcome
VAULT

write templates/decision.md <<'VAULT'
---
type: decision
project:
status: draft
updated:
sources: []
tags: []
---

# <title>

## Decided

## Why

## Turned down

## Look again when
VAULT

write templates/lesson.md <<'VAULT'
---
type: lessons
project:
status: draft
updated:
sources: []
tags: []
---

# Lessons

## <short title>

- **Status:** draft
- **Applies when:**
- **What happens:**
- **Why:**
- **What to do instead:**
- **Evidence:** a link, a commit or a command to run again; never session notes, which are cleared; if nothing was kept, say so
- **Drop when:** optional: the outside change that ends it, and how to check; leave the line out if there is none
- **Date:**
VAULT

say "setup-vault: created a vault in $vault"
rc=0
install_hook || rc=1
warn_gitleaks
say ""
say "Next, by you:"
say "  1. Open the folder in Obsidian (Open folder as vault): $vault"
say "  2. Make the first commit: git -C $(printf '%q' "$vault") add -A && git -C $(printf '%q' "$vault") commit -m 'start the vault'"
say "  3. For a backup, make a PRIVATE GitHub repository from your own terminal, then add it as origin and push."
exit "$rc"
