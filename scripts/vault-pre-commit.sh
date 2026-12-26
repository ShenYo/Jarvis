#!/usr/bin/env bash
# The commit check of a Jarvis vault: scripts/setup-vault.sh copies this file to the vault's
# .git/hooks/pre-commit. It refuses a commit that stages anything under machine/ (removing it is
# allowed), a staged file that holds a private key header, or staged content in which gitleaks finds
# a secret. It never prints a matched value.
set -uo pipefail

refuse() {
  printf 'COMMIT REFUSED: %s\n' "$1" >&2
  echo "Nothing was committed. A vault holds no secrets: take the value out, or unstage the file." >&2
  exit 1
}

# machine/ stays on this computer, whatever the ignore rules say (git add -f, an edited .gitignore).
# icase: macOS opens Machine/ and machine/ as one folder.
machine=$(git diff --cached --name-only --no-renames --diff-filter=d -- ':(top,icase)machine') ||
  refuse "could not list the staged files"
[ -z "$machine" ] || refuse "machine/ stays on this computer, but these are staged:
$machine"

header='-----BEGIN [A-Z0-9 ]*PRIVATE KEY'
git diff --cached --name-only --no-renames --diff-filter=d >/dev/null || refuse "could not list the staged files"
while IFS= read -r -d '' file; do
  git grep --cached -qaE -e "$header" -- ":(top,literal)$file"
  case $? in
    0) refuse "a private key header is in: $file" ;;
    1) ;;
    *) refuse "could not read the staged file: $file" ;;
  esac
done < <(git diff --cached --name-only --no-renames --diff-filter=d -z)

# An app such as Obsidian starts Git with a short PATH, so look where gitleaks is usually installed.
gitleaks=$(command -v gitleaks) || gitleaks=""
for dir in /opt/homebrew/bin /usr/local/bin; do
  [ -n "$gitleaks" ] || [ ! -x "$dir/gitleaks" ] || gitleaks=$dir/gitleaks
done
[ -n "$gitleaks" ] ||
  refuse "gitleaks is not installed, so the staged content cannot be scanned.
Install it (macOS: brew install gitleaks; otherwise https://github.com/gitleaks/gitleaks#installing), then commit again."

# gitleaks 8.19 replaced `protect --staged` with `git --pre-commit --staged`.
help=$("$gitleaks" --help 2>&1) || refuse "$gitleaks does not run"
case $help in
  *$'\n  git '*) scan=(git --pre-commit --staged) ;;
  *) scan=(protect --staged) ;;
esac
if ! out=$("$gitleaks" "${scan[@]}" --redact --verbose --no-banner --no-color 2>&1); then
  # Only where each finding is. Its context lines could show a second value on the same line.
  while IFS= read -r line; do
    case $line in
      RuleID:* | File:* | Line:* | *" ERR "* | *" FTL "* | *" WRN "*) printf '%s\n' "$line" >&2 ;;
    esac
  done <<<"$out"
  refuse "gitleaks found a secret in the staged content, or failed (see above)"
fi
exit 0
