#!/usr/bin/env bash
# Tests for scripts/setup-vault.sh and the vault's commit check, scripts/vault-pre-commit.sh.
#
# Every case runs in a temporary folder with its own HOME and Git configuration. The commit check's
# logic is tested with a stand-in gitleaks on PATH, so it runs where gitleaks is not installed; the
# last cases use the real one, and are reported as skipped where there is none. Fake secrets are put
# together at run time, so that this repository's own scans stay quiet.
#
# SETUP=<path> and HOOK=<path> run another copy of either script, e.g. a mutant, to show that the
# cases fail when what they guard is broken.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

# Hermetic: no caller's Git environment or identity reaches the sandbox.
for v in $(compgen -e | grep -E '^GIT_'); do unset "$v"; done
unset XDG_CONFIG_HOME

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
real_gitleaks=$(command -v gitleaks || true)
# Remove the sandbox on exit unless JARVIS_TEST_KEEP=1; see tests/bootstrap.sh for why the traps
# come before mktemp.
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
root=$(mktemp -d "${TMPDIR:-/tmp}/vault-test.XXXXXX") && [ -n "$root" ] || exit 1
real_root=$(cd -P "$root" && pwd -P) && [ -n "$real_root" ] || exit 1
root=$real_root
echo "sandboxes: $root"

export HOME="$root/home" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$root/scripts" "$root/bin"
printf '[user]\n\tname = Test\n\temail = test@example.invalid\n' >"$HOME/.gitconfig"
cp "${SETUP:-$repo/scripts/setup-vault.sh}" "$root/scripts/setup-vault.sh"
cp "${HOOK:-$repo/scripts/vault-pre-commit.sh}" "$root/scripts/vault-pre-commit.sh"
setup="$root/scripts/setup-vault.sh"
src="$root/scripts/vault-pre-commit.sh"

# The stand-in: it knows one kind of token, and prints what it found, value and all, to show that the
# commit check passes none of it on. STUB_OLD=1 is a gitleaks without `stdin`.
cat >"$root/bin/gitleaks" <<'STUB'
#!/usr/bin/env bash
[ "${STUB_OLD:-0}" = 0 ] && [ "${1-}" = stdin ] || { echo 'unknown command'; exit 1; }
printf '%s\n' "$*" >"$HOME/stub-args"
found=$(grep -a -E 'gh[p]_[A-Za-z0-9]{36}') || exit 0
printf 'Finding:     %s\nRuleID:      stub-token\nFile:        note.md\n' "$found"
exit 1
STUB
chmod +x "$root/bin/gitleaks"
base_path=$PATH
export PATH="$root/bin:$PATH"

token="gh""p_aB3dE5fG7hJ9kL1mN2pQ4rS6tU8vW0xY1zA3"
key_header="-----BEGIN ""OPENSSH PRIVATE"" KEY-----"

fails=0
total=0
log="$root/log"
ok()  { total=$((total + 1)); echo "ok   $1"; }
bad() { total=$((total + 1)); fails=$((fails + 1)); echo "FAIL $1"; [ -f "$log" ] && sed 's/^/     /' "$log" | head -14; }
expect() { local name=$1; shift; if "$@"; then ok "$name"; else bad "$name"; fi; }

run() { bash "$setup" "$@" >"$log" 2>&1 </dev/null; code=$?; }
exits() { [ "$code" = "$1" ]; }
has() { grep -qF -- "$1" "$log"; }
hasnot() { ! grep -qF -- "$1" "$log"; }
same() { [ "$1" = "$2" ]; }

# state <dir> [--no-git]: everything under it: links by target, files by mode and content.
state() { (cd "$1" && find . | sort | while IFS= read -r f; do
  if [ "${2:-}" = --no-git ]; then case $f in ./.git|./.git/*) continue ;; esac; fi
  if [ -L "$f" ]; then printf '%s -> %s\n' "$f" "$(readlink "$f")"
  elif [ -f "$f" ]; then printf '%s %s %s\n' "$f" "$([ -x "$f" ] && echo x || echo -)" "$(cksum <"$f")"
  else printf '%s dir\n' "$f"; fi; done); }

installed() { cmp -s "$src" "$1/.git/hooks/pre-commit" && [ -x "$1/.git/hooks/pre-commit" ]; }

echo "== a new vault"
v="$root/new vault"
run "$v"
expect "a missing folder with a space in its name: exit 0" exits 0
for f in projects/.gitkeep general/.gitkeep personal/.gitkeep machine templates/overview.md templates/epic.md templates/story.md \
  templates/lesson.md Home.md RULES.md .gitignore; do
  expect "creates $f" test -e "$v/$f"
done
for t in overview epic story lesson; do
  keys=$(sed -n '2,/^---$/s/^\([a-z]*\):.*/\1/p' "$v/templates/$t.md" | tr '\n' ' ')
  want="type project status updated sources tags "
  [ "$t" != story ] || want="type project epic status updated sources tags "
  expect "templates/$t.md has the fixed keys" same "$keys" "$want"
done
for f in Home.md RULES.md; do
  expect "$f puts an epic beside the folder of its stories" grep -qF 'epics/<epic>.md' "$v/$f"
done
expect "RULES.md keeps an epic to one project" grep -qF "holds that project's stories only" "$v/RULES.md"
expect "RULES.md says what an ended epic leaves in the overview" grep -qF 'it keeps one line, marked as ended' "$v/RULES.md"
expect "templates/overview.md links a story in its epic's folder" \
  grep -qF '[[projects/<owner>/<repo>/epics/<epic>/<story>\|' "$v/templates/overview.md"
expect "templates/epic.md gives each story a heading with its link" \
  grep -qF '### [[projects/<owner>/<repo>/epics/<epic>/<story>|' "$v/templates/epic.md"
for f in timeline decision; do expect "no template for a separate $f" test ! -e "$v/templates/$f.md"; done
expect "nothing in a new vault names a separate timeline or decisions folder" \
  test -z "$(grep -rlE 'timeline|decisions/' "$v" --include='*.md')"
expect "a story opens with what holds now" same "$(grep -m1 '^## ' "$v/templates/story.md")" "## What holds now"
expect "Home.md allows the owner's language" grep -q 'my own language' "$v/Home.md"
expect ".gitignore holds the four rules" same "$(grep -v '^#' "$v/.gitignore" | tr '\n' ' ')" \
  "/machine/ .obsidian/workspace*.json .trash/ .DS_Store "
expect "the branch is main" same "$(git -C "$v" symbolic-ref --short HEAD)" main
expect "no remote" same "$(git -C "$v" remote)" ""
expect "no commit" same "$(git -C "$v" rev-list --all)" ""
expect "the commit check is installed" installed "$v"
expect "it says what the owner does next" has 'PRIVATE GitHub repository'
expect "and names Obsidian" has 'Obsidian'
before=$(state "$v")
run "$v"
expect "a second run: exit 0" exits 0
expect "a second run changes nothing" same "$(state "$v")" "$before"

mkdir "$root/empty"
run "$root/empty"
expect "an empty folder becomes a vault" test -f "$root/empty/Home.md"
expect "with the commit check" installed "$root/empty"

mkdir "$root/target" && ln -s target "$root/link"
run "$root/link"
expect "a symlinked path is resolved" has "created a vault in $root/target"
expect "the link is still a link" test -L "$root/link"

echo "== --check"
mv "$v/RULES.md" "$root/rules.aside"
run --check "$v"
expect "without RULES.md: exit 1" exits 1
expect "naming it" has 'PROBLEM  RULES.md is missing'
mv "$root/rules.aside" "$v/RULES.md"
before=$(state "$v")
run --check "$v"
expect "a good vault: exit 0" exits 0
expect "it changes nothing" same "$(state "$v")" "$before"
run --check "$root/link"
expect "through a symlink: exit 0" exits 0
run --check "$root/nowhere"
expect "a missing path: exit 1" exits 1
expect "and it is not created" test ! -e "$root/nowhere"
mkdir "$root/check-empty"
run --check "$root/check-empty"
expect "an empty folder: exit 1" exits 1
expect "and it stays empty" same "$(ls -A "$root/check-empty")" ""
mv "$v/.git/hooks/pre-commit" "$root/hook.kept"
run --check "$v"
expect "no commit check: exit 1" exits 1
expect "it does not install one" test ! -e "$v/.git/hooks/pre-commit"
printf '#!/bin/sh\nexit 0\n' >"$v/.git/hooks/pre-commit"; chmod +x "$v/.git/hooks/pre-commit"
run --check "$v"
expect "another pre-commit: exit 1" exits 1
cp "$root/hook.kept" "$v/.git/hooks/pre-commit"; chmod -x "$v/.git/hooks/pre-commit"
run --check "$v"
expect "a commit check that is not executable: exit 1" exits 1
run "$v"
expect "a run makes it executable again" installed "$v"
cp "$v/.gitignore" "$root/ignore.kept"
grep -v machine "$root/ignore.kept" >"$v/.gitignore"
run --check "$v"
expect "no machine/ rule: exit 1" exits 1
printf '/machine/\n' >"$root/global-ignore"
git config --global core.excludesFile "$root/global-ignore"
run --check "$v"
expect "a rule in the person's global ignore file does not count" exits 1
git config --global --unset core.excludesFile
printf '/machine/\n' >>"$v/.git/info/exclude"
run --check "$v"
expect "nor does one in .git/info/exclude" exits 1
cp "$root/ignore.kept" "$v/.gitignore"
git -C "$v" config core.hooksPath "$root/elsewhere"
run --check "$v"
expect "core.hooksPath elsewhere: exit 1" exits 1
run "$v"
expect "and a run says the check will not run: exit 1" exits 1
expect "naming core.hooksPath" has 'core.hooksPath'
git -C "$v" config --unset core.hooksPath
run --check "$v"
expect "all restored: exit 0" exits 0

echo "== the commit check, with the stand-in gitleaks"
commit() { git -C "$v" commit -qm test >"$log" 2>&1 </dev/null; code=$?; }
stage() { mkdir -p "$(dirname "$v/$1")"; printf '%s\n' "$2" >"$v/$1"; git -C "$v" add -f -- "$1"; }
unstage() { git -C "$v" rm -q --cached -f -- "$1" >/dev/null 2>&1; rm -f -- "${v:?}/${1:?}"; }
git -C "$v" add -A; commit
expect "the new vault's first commit is accepted" exits 0
stage general/note.md "a clean note"; commit
expect "a clean note is accepted" exits 0
expect "gitleaks was given the text on stdin, redacted" grep -qF 'stdin --redact' "$HOME/stub-args"
stage general/old.md "clean"; STUB_OLD=1 commit
expect "a gitleaks that cannot scan stdin is refused, not trusted" exits 1
expect "and it says which one is needed" has '8.19'
# Git itself failing while the check reads the staged text: it must not count as clean.
mkdir -p "$root/badgit"
printf '#!/usr/bin/env bash\ncase " $* " in *" --text "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" >"$root/badgit/git"
chmod +x "$root/badgit/git"
(cd "$v" && PATH="$root/badgit:$PATH" bash "$src") >"$log" 2>&1 </dev/null; code=$?
expect "a failing git diff is refused" exits 1
printf '#!/usr/bin/env bash\ncase " $* " in *" --name-only "*) exit 128 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" >"$root/badgit/git"
(cd "$v" && PATH="$root/badgit:$PATH" bash "$src") >"$log" 2>&1 </dev/null; code=$?
expect "a failing file listing is refused" exits 1

stage "general/a key.md" "$key_header"; commit
expect "a private key header is refused" exits 1
expect "naming the file" has 'general/a key.md'
unstage "general/a key.md"
for lc in C en_US.UTF-8 C.UTF-8; do
  printf 'x\377\376\0 an image\n%s\n' "$lc" >"$v/general/image"; git -C "$v" add general/image; LC_ALL=$lc commit
  expect "a clean binary file is accepted, locale $lc" exits 0
  printf 'x\377\376\0%s\n' "$key_header" >"$v/general/blob"; git -C "$v" add general/blob; LC_ALL=$lc commit
  expect "and in a binary file, locale $lc" exits 1
  unstage general/blob
done

stage general/token.md "token: $token"; commit
expect "a token is refused" exits 1
expect "naming the file" has 'general/token.md'
expect "and only that one" hasnot 'general/old.md'
expect "the token is not printed" hasnot "$token"
unstage general/token.md

# A token that is in the history already: the commit that takes it out must pass.
mv "$v/.git/hooks/pre-commit" "$root/hook.aside"
stage general/leak.md "token: $token"; commit
mv "$root/hook.aside" "$v/.git/hooks/pre-commit"
stage general/leak.md "taken out"; commit
expect "taking a committed token out is accepted" exits 0

stage machine/ssh.md "a key's file name"; commit
expect "anything under machine/ is refused" exits 1
expect "naming it" has 'machine/ssh.md'
unstage machine/ssh.md
stage Machine/ssh.md "a key's file name"; commit
expect "whatever its letter case" exits 1
unstage Machine/ssh.md
# A file under machine/ that got into Git before: made with the check put aside for that one commit.
mv "$v/.git/hooks/pre-commit" "$root/hook.aside"
stage machine/old.md "tracked by mistake"; commit
mv "$root/hook.aside" "$v/.git/hooks/pre-commit"
git -C "$v" rm -q --cached machine/old.md; commit
expect "taking a file under machine/ out of Git is accepted" exits 0

# The installed check, with its two folders pointed into the sandbox, and a PATH without gitleaks.
mkdir -p "$root/short" "$root/usual"
for t in git bash sed grep; do ln -s "$(command -v "$t")" "$root/short/$t"; done
sed -e "s|/opt/homebrew/bin|$root/usual|g" -e "s|/usr/local/bin|$root/usual-2|g" "$src" >"$v/.git/hooks/pre-commit"
short_commit() { PATH="$root/short" "$root/short/git" -C "$v" commit -qm test >"$log" 2>&1 </dev/null; code=$?; }
stage general/short.md "clean"; short_commit
expect "with no gitleaks the commit is refused" exits 1
expect "and it says how to install it" has 'brew install gitleaks'
cp "$root/bin/gitleaks" "$root/usual/gitleaks"; : >"$HOME/stub-args"; short_commit
expect "gitleaks is found outside a short PATH" exits 0
expect "and run" test -s "$HOME/stub-args"

echo "== an existing vault"
e="$root/existing"
git clone -q "$v" "$e"
mv "$e/templates" "$e/RULES.md" "$root/"; printf '.DS_Store\n' >"$e/.gitignore"
before=$(state "$e" --no-git)
run "$e"
expect "exit 0" exits 0
expect "no vault file is written or changed" same "$(state "$e" --no-git)" "$before"
expect "the commit check is installed" installed "$e"
expect "it says machine/ is missing" has 'missing  folder machine/'
expect "and templates/" has 'missing  folder templates/'
expect "and RULES.md" has 'missing  RULES.md'
expect "and the ignore rules" has 'missing  ignore rule /machine/'
expect "but not the one that is there" hasnot 'missing  ignore rule .DS_Store'
before=$(state "$e")
run "$e"
expect "a second run changes nothing" same "$(state "$e")" "$before"
printf '#!/bin/sh\n# mine\nexit 0\n' >"$e/.git/hooks/pre-commit"
before=$(state "$e")
run "$e"
expect "a different pre-commit: exit 1" exits 1
expect "it says so" has 'different hook'
expect "and leaves it" same "$(state "$e")" "$before"

echo "== anything else is refused"
refused() { # <name> <path>
  local before
  : >"$log"
  before=$(state "$root")
  bash "$setup" "$2" >/dev/null 2>&1 </dev/null; code=$?
  expect "$1: exit 1" exits 1
  : >"$log"
  expect "$1: nothing changes" same "$(state "$root")" "$before"
}
mkdir "$root/other" && echo mine >"$root/other/file"
refused "a folder with other files" "$root/other"
mkdir -p "$root/plain/projects" "$root/plain/general"
refused "projects/ without Git" "$root/plain"
git init -q "$root/code" && echo x >"$root/code/x"
refused "a Git repository without Home.md or projects/" "$root/code"
mkdir -p "$root/code/sub/projects"
refused "a folder inside a repository" "$root/code/sub"
mkdir "$root/code/empty"
refused "an empty folder inside a repository" "$root/code/empty"
refused "a missing folder inside a repository" "$root/code/new/vault"
git init -q "$root/mono" && mkdir "$root/mono/projects"
refused "a repository that only has projects/" "$root/mono"
mkdir -p "$root/cd/rel" "$root/here/rel"
(cd "$root/here" && CDPATH="$root/cd" bash "$setup" rel) >"$log" 2>&1 </dev/null; code=$?
expect "CDPATH does not redirect a relative path" test -f "$root/here/rel/Home.md"
expect "and the other folder stays empty" same "$(ls -A "$root/cd/rel")" ""
refused "a file" "$root/other/file"
ln -s "$root/gone" "$root/dangling"
refused "a dangling link" "$root/dangling"
run; expect "no path: exit 2" exits 2
run --check; expect "--check with no path: exit 2" exits 2
run --force "$v"; expect "an unknown option: exit 2" exits 2

echo "== the real gitleaks"
if [ -z "$real_gitleaks" ]; then
  if [ -n "${REQUIRE_GITLEAKS:-}" ]; then bad "gitleaks is installed, as REQUIRE_GITLEAKS says it must be"
  else echo "skip the real gitleaks is not installed here"; fi
else
  PATH="$(dirname "$real_gitleaks"):$base_path"
  v="$root/real"
  run "$v"
  git -C "$v" add -A; commit
  expect "the new vault passes it" exits 0
  stage general/note.md "a clean note about a commit"; commit
  expect "a clean note is accepted" exits 0
  stage general/token.md "token: $token"; commit
  expect "a made-up token is refused" exits 1
  expect "naming the file" has 'general/token.md'
  expect "the token is not printed" hasnot "$token"
  unstage general/token.md
  for f in general/a.svg general/a.pdf general/package-lock.json; do
    stage "$f" "token: $token"; commit
    expect "and in $f" exits 1
    unstage "$f"
  done
  printf 'x\377\0 %s\n' "$token" >"$v/general/blob"; git -C "$v" add general/blob; commit
  expect "and in a binary file" exits 1
  unstage general/blob
  git -C "$v" config color.ui always; git -C "$v" config color.diff always
  stage general/token.md "token: $token"; commit
  expect "and with Git's colour always on" exits 1
  unstage general/token.md
  stage general/key.md "$key_header"; commit
  expect "a made-up private key is refused" exits 1
fi

echo
if [ "$fails" = 0 ]; then echo "all $total passed"; else echo "$fails of $total FAILED"; exit 1; fi
