#!/usr/bin/env bash
# The commit check of a Jarvis vault: scripts/setup-vault.sh copies this file to the vault's
# .git/hooks/pre-commit. It refuses a commit that stages anything under machine/ (removing it is
# allowed), a private key header, or text in which gitleaks finds a secret. It never prints a
# matched value.
set -uo pipefail
# Bytes, not characters: under a UTF-8 locale grep and sed give up on a binary file.
export LC_ALL=C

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

# An app such as Obsidian starts Git with a short PATH, so look where gitleaks is usually installed.
gitleaks=$(command -v gitleaks) || gitleaks=""
for dir in /opt/homebrew/bin /usr/local/bin; do
  [ -n "$gitleaks" ] || [ ! -x "$dir/gitleaks" ] || gitleaks=$dir/gitleaks
done
[ -n "$gitleaks" ] ||
  refuse "gitleaks is not on PATH, in /opt/homebrew/bin or in /usr/local/bin, so the staged text cannot be scanned.
Install it (macOS: brew install gitleaks; otherwise https://github.com/gitleaks/gitleaks#installing), then commit again."

# added [<path>]: every line the commit adds, binary files included, whatever the person's Git
# settings for colour and diff tools. gitleaks' own Git mode skips binary files, SVG and PDF, and
# reads nothing when color.ui is always. A blank line follows each line, since gitleaks reads in
# blocks and cuts them only at blank lines. It sees no file name, so its few rules tied to one, such
# as Kubernetes Secrets in YAML, do not apply.
added() {
  git diff --cached --no-color --no-ext-diff --no-textconv --no-renames --text -U0 -- "$@" | sed -n '/^+/{s///;G;p;}'
}
# clean [<path>]: no secret and no key header is added; a scan that fails is not clean.
clean() {
  local st
  added "$@" | "$gitleaks" stdin --redact --no-banner >/dev/null 2>&1 || return 1
  added "$@" | grep -a -E -e '-----BEGIN [A-Z0-9 ]*PRIVATE KEY' >/dev/null
  st=("${PIPESTATUS[@]}")
  [ "${st[0]}" = 0 ] && [ "${st[1]}" = 1 ]
}

clean && exit 0
found=""
while IFS= read -r -d '' file; do
  clean ":(top,literal)$file" || found="$found
  $file"
done < <(git diff --cached --name-only --no-renames --diff-filter=d -z)
refuse "a secret or a private key is in the staged text, or the scan failed (it needs a gitleaks that has 'stdin', 8.19 or newer):$found"
