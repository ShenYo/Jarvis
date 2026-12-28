#!/usr/bin/env bash
# Join the two instruction sources into .agents/AGENTS.md, the file every
# runtime loads. It is committed, because Codex does not expand `@` imports.
#
#   build-instructions.sh                  write the output; warn if too large
#   build-instructions.sh --check          exit 1 if the output differs or is
#                                          too large
#   build-instructions.sh --check-staged   exit 1 if the output differs in the
#                                          index of the repository in the
#                                          current directory, which is what
#                                          pre-commit asks; CI checks the size
#
# A failure leaves the old output whole.
set -uo pipefail

generic=.agents/instructions.generic.md
personal=.agents/instructions.personal.md
out=.agents/AGENTS.md
# Bytes. Every session loads the output, so it may not grow unseen.
limit=12000
rerun="run bash scripts/build-instructions.sh and stage all three files under .agents/"

fail() {
  echo "build-instructions: $1" >&2
  exit 1
}

mode=write
case "$#:${1-}" in
  0:) ;;
  1:--check) mode=check ;;
  1:--check-staged) mode=staged ;;
  *) echo "usage: build-instructions.sh [--check | --check-staged]" >&2; exit 2 ;;
esac

worktree_file() { cat -- "$1"; }
staged_file() { git cat-file blob ":$1"; }

join() { # reader
  printf '%s\n' \
    '<!-- Generated: edit instructions.{generic,personal}.md, then run' \
    'scripts/build-instructions.sh. -->' \
    '' \
    && "$1" "$generic" && echo && "$1" "$personal"
}

if [ "$mode" = staged ]; then
  for f in "$generic" "$personal"; do
    size=$(git cat-file -s ":$f" 2>/dev/null) && [ "$size" -gt 0 ] \
      || fail "$f is missing or empty in the index"
  done
  want=$(join staged_file | git hash-object --stdin) || fail "cannot join the staged sources"
  have=$(git rev-parse --verify -q ":$out") || fail "$out is not in the index; $rerun"
  [ "$want" = "$have" ] || fail "the staged $out is not the join of the staged sources; $rerun"
  exit 0
fi

cd "$(dirname "${BASH_SOURCE[0]}")/.." || fail "cannot reach the repository"
for f in "$generic" "$personal"; do
  [ -f "$f" ] && [ -r "$f" ] && [ -s "$f" ] || fail "$f is missing, unreadable or empty"
done

too_large() { # prints the message when the output is over the limit
  local size=$(($(wc -c <"$out")))
  [ "$size" -gt "$limit" ] \
    && echo "$out is $size bytes, over the limit of $limit; move a rule only some tasks reach behind a pointer"
}

if [ "$mode" = check ]; then
  join worktree_file | cmp -s - "$out" \
    || fail "$out differs from its sources; run bash scripts/build-instructions.sh"
  over=$(too_large) && fail "$over"
  exit 0
fi

tmp=
trap '[ -z "$tmp" ] || rm -f -- "$tmp"' EXIT
tmp=$(mktemp .agents/.AGENTS.md.XXXXXX) || fail "cannot make a temporary file"
join worktree_file >"$tmp" && chmod 644 "$tmp" && mv -f -- "$tmp" "$out" \
  || fail "could not write $out"
tmp=
over=$(too_large) && echo "build-instructions: warning: $over" >&2
exit 0
