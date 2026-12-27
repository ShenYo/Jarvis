#!/usr/bin/env bash
# Run one test suite in CI: bash .github/run-suite.sh <suite> [argument...]
#
# A pull request that changes only documents runs only the suites that read
# them. A document is a file that is_document names; anything else, a renamed or
# deleted file included, runs every suite. So does any doubt about what changed.
#
# A suite that is not in `readers` runs without the documents, so one that starts
# to need them fails on the next change to code. That misses two kinds of read,
# so list such a suite by hand: one that accepts a missing file, and one that
# takes the document from Git, such as a clone of this checkout.
#
# It deletes files from the checkout, so it runs only in GitHub Actions.
set -euo pipefail

readers=" guard-corpus maintained-skills review-round "
is_document() {
  case "$1" in
    docs/*.md|README.md|README.zh-TW.md|CHANGELOG.md) return 0 ;;
    *) return 1 ;;
  esac
}

[ "${GITHUB_ACTIONS:-}" = true ] || { echo "run-suite: only for GitHub Actions; run bash tests/<suite>.sh" >&2; exit 2; }
suite=$1
shift
case "$readers" in
  *" $suite "*) exec bash "tests/$suite.sh" "$@" ;;
esac

# On a pull request, HEAD is the merge commit and HEAD^1 its base.
only_documents() {
  local list f n=0
  [ "${GITHUB_EVENT_NAME:-}" = pull_request ] || return 1
  git fetch -q --depth=2 origin "$GITHUB_SHA" || return 1
  git rev-parse -q --verify 'HEAD^2' >/dev/null || return 1
  list=$(git diff --no-ext-diff --no-renames --name-only 'HEAD^1' HEAD) || return 1
  while IFS= read -r f; do
    is_document "$f" || return 1
    n=$((n + 1))
  done <<< "$list"
  [ "$n" -gt 0 ]
}
if only_documents; then
  echo "skipped: only documents changed, and $suite does not read them"
  exit 0
fi

git ls-files -z | while IFS= read -r -d '' f; do
  if is_document "$f"; then rm -- "$f"; fi
done
exec bash "tests/$suite.sh" "$@"
