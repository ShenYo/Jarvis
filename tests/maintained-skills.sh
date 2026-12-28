#!/usr/bin/env bash
# Tests for the Skills written in this repository (the `maintained=` list in
# scripts/check-skill-lock.sh): each has valid front matter, the lock check
# accepts the real tree with that list, and sync-personal-skills.sh bridges
# each into Claude Code and Codex. The documents and sections ship-pr and
# pick-up name must exist too.
# Needs ruby, which macOS ships, for its YAML parser.
#
# Everything runs on copies in a sandbox, with HOME and CODEX_HOME pointed at
# it, so nothing reads or writes the real ~/.claude, ~/.codex or ~/.agents.
#
# SCRIPT_UNDER_TEST=<path> runs another copy of check-skill-lock.sh,
# SKILLS_SRC=<dir> checks another Skills directory, LOOP_DOC=<path> another
# review-loop.md, and NOTES_DOC=<path> another docs/session-notes.md, so a
# mutated copy can be shown to fail this test.
#
# The sandbox is removed on exit; set JARVIS_TEST_KEEP=1 to keep it.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="${SCRIPT_UNDER_TEST:-$repo/scripts/check-skill-lock.sh}"
skills="${SKILLS_SRC:-$repo/.agents/skills}"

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
root=$(mktemp -d "${TMPDIR:-/tmp}/maintained-skills-test.XXXXXX") && [ -n "$root" ] || exit 1
root=$(cd -P "$root" && pwd -P) || exit 1
echo "sandbox: $root"

fails=0
total=0
ok()  { total=$((total + 1)); echo "ok   $1"; }
bad() { total=$((total + 1)); fails=$((fails + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/     /' "$2" | head -8; }

# The same list the lock check and scripts/doctor.sh read.
maintained=$(sed -n 's/^maintained="\(.*\)"$/\1/p' "$script")
if [ -z "${maintained// /}" ]; then
  bad "the script under test has a maintained= list"
  echo "$fails of $total failed"; exit 1
fi

# front_matter_error <file> <dir name>: prints why the front matter is not
# valid (nothing when it is). A YAML parser reads it, as a Skill loader does: a
# line-based check accepts an unquoted " #", which YAML cuts as a comment.
front_matter_error() {
  ruby -ryaml -e '
    file, dir = ARGV
    abort "no SKILL.md" unless File.file?(file)
    m = File.read(file, encoding: "UTF-8").match(/\A---\n(.*?)^---\n(.*)\z/m)
    abort "no front matter between two --- lines" unless m
    begin
      fm = YAML.safe_load(m[1])
    rescue Psych::Exception => e
      abort "not valid YAML: #{e.message}"
    end
    abort "not a YAML mapping" unless fm.is_a?(Hash)
    abort "name is #{fm["name"].inspect}, not #{dir.inspect}" unless fm["name"] == dir
    desc = fm["description"]
    abort "no description" unless desc.is_a?(String) && !desc.strip.empty?
    line = m[1][/^description:(.*)$/, 1].strip
    abort "quote the description: YAML does not read its line whole" if line !~ /\A["\x27>|]/ && line != desc
    abort "the body is empty" if m[2].strip.empty?
  ' "$1" "$2" 2>&1 || echo "(the check exited $?)"
}

# Every Skill written here is named in the list; the per-Skill cases below read
# that list, so one missing from it would otherwise drop out of them silently.
for name in session-notes-sync ship-pr pick-up session-notes session-notes-compact session-notes-wrap-up project-recap jarvis-update; do
  case " $maintained " in
    *" $name "*) ok "$name: is in the maintained list" ;;
    *) bad "$name: is in the maintained list" ;;
  esac
done

for name in $maintained; do
  err=$(front_matter_error "$skills/$name/SKILL.md" "$name")
  if [ -z "$err" ]; then ok "$name: front matter is valid"; else
    printf '%s\n' "$err" >"$root/fm.log"; bad "$name: front matter is valid" "$root/fm.log"; fi
done

# An idle save runs with nobody there: it must not write to the owner's vault.
if grep -q 'leave the vault alone' "$skills/session-notes-sync/SKILL.md"; then
  ok "session-notes-sync: a save a hook asked for leaves the vault alone"
else
  bad "session-notes-sync: a save a hook asked for leaves the vault alone"
fi

# What an idle save may not write to the story must outlast that save's trim.
if grep -q '^hold yet stays, with its reason' "$skills/session-notes-sync/SKILL.md" &&
  grep -q 'Story: none yet' "$skills/session-notes-sync/SKILL.md"; then
  ok "session-notes-sync: the trim keeps what the story does not hold yet"
else
  bad "session-notes-sync: the trim keeps what the story does not hold yet"
fi

# agy lists only the Skills a model may call, so project-recap must stay one.
if grep -q '^disable-model-invocation:' "$skills/project-recap/SKILL.md"; then
  bad "project-recap: the model may call it, so agy lists it"
else
  ok "project-recap: the model may call it, so agy lists it"
fi

# The overview's shape is in a file beside the Skill; without it, or without one
# of its sections, each run makes up its own.
template="$skills/project-recap/template.md"
if grep -q '^Fill in \[`template\.md`\](\./template\.md)' "$skills/project-recap/SKILL.md" &&
  [ -s "$template" ]; then
  ok "project-recap: it fills in the template beside it"
else
  bad "project-recap: it fills in the template beside it"
fi
for section in '# <Project>' '**Why it exists:**' '## How it fits together' '## Big items' \
  '## In progress' '## Coming up' '## Watch out for' '**Sources:**'; do
  if awk '/^```/ { inside = !inside; next } inside' "$template" 2>/dev/null |
    awk -v s="$section" 'index($0, s) == 1 { found = 1 } END { exit !found }'; then
    ok "project-recap: the template has $section"
  else
    bad "project-recap: the template has $section"
  fi
done

# A pull that changes the machine is the owner's to start.
if grep -q '^disable-model-invocation: true$' "$skills/jarvis-update/SKILL.md" &&
  grep -q 'allow_implicit_invocation: false' "$skills/jarvis-update/agents/openai.yaml"; then
  ok "jarvis-update: only the owner starts it"
else
  bad "jarvis-update: only the owner starts it"
fi

# ship-pr only points at documents, so each ~/.Jarvis path it names must be a
# file here, and each section its "Read:" lines quote a heading in the review
# loop.
loop_doc="${LOOP_DOC:-$repo/docs/dispatch/review-loop.md}"
missing=$(ruby -e '
  skill, doc = ARGV.first(2).map { |f| File.read(f, encoding: "UTF-8") }
  named = skill.scan(/^Read: .*?(?=\n\n)/m).flat_map { |r| r.gsub("\n", " ").scan(/"([^"]+)"/) }.flatten.uniq
  abort "no section is named" if named.empty?
  puts named.reject { |n| doc.match?(/^## #{Regexp.escape(n)}$/) }
  paths = skill.scan(%r{~/\.Jarvis/([^`\s)]+)}).flatten.uniq
  %w[review-loop prompt-templates].each do |d|
    abort "#{d}.md is not named by its path" unless paths.include?("docs/dispatch/#{d}.md")
  end
  puts paths.reject { |p| File.file?(File.join(ARGV[2], p)) }
' "$skills/ship-pr/SKILL.md" "$loop_doc" "$repo" 2>&1 || echo "(the check exited $?)")
if [ -z "$missing" ]; then ok "ship-pr: every document and section it names exists"; else
  printf '%s\n' "$missing" >"$root/sections.log"
  bad "ship-pr: every document and section it names exists" "$root/sections.log"; fi

# pick-up points at docs/session-notes.md and at session-notes, so each
# ~/.Jarvis path and relative link it names must resolve, each section its
# "Read:" line quotes must be a heading there, and the handoff step it relies
# on ("Picking up") must still be in the Handoff format.
notes_doc="${NOTES_DOC:-$repo/docs/session-notes.md}"
missing=$(ruby -e '
  skill, doc = ARGV.first(2).map { |f| File.read(f, encoding: "UTF-8") }
  named = skill.scan(/^Read: .*?(?=\n\n)/m).flat_map { |r| r.gsub("\n", " ").scan(/"([^"]+)"/) }.flatten.uniq
  abort "no section is named" if named.empty?
  puts named.reject { |n| doc.match?(/^\#{2,3} #{Regexp.escape(n)}$/) }
  format = doc[/^### Handoff format$.*?(?=^\#{2,3} )/m] || ""
  abort "the handoff format has no Picking up step" unless format.match?(/^- \*\*Picking up\.\*\*/)
  paths = skill.scan(%r{~/\.Jarvis/([^`\s)]+)}).flatten.uniq
  abort "docs/session-notes.md is not named by its path" unless paths.include?("docs/session-notes.md")
  puts paths.reject { |p| File.file?(File.join(ARGV[2], p)) }
  puts skill.scan(%r{\]\((\.\./[^)#]+)}).flatten.uniq.reject { |l| File.file?(File.join(ARGV[3], l)) }
' "$skills/pick-up/SKILL.md" "$notes_doc" "$repo" "$skills/pick-up" 2>&1 || echo "(the check exited $?)")
if [ -z "$missing" ]; then ok "pick-up: every document, link and section it names exists"; else
  printf '%s\n' "$missing" >"$root/pickup.log"
  bad "pick-up: every document, link and section it names exists" "$root/pickup.log"; fi

# The lock check accepts the tree: a repository holding copies of the script,
# the lock file and the Skills, so it runs without committing the working tree.
w="$root/lock"
mkdir -p "$w/scripts" "$w/.agents"
git init -q -b main "$w"
cp "$script" "$w/scripts/check-skill-lock.sh"
cp "$repo/.agents/.skill-lock.json" "$w/.agents/.skill-lock.json"
cp -R "$skills" "$w/.agents/skills"
git -C "$w" add -A
git -C "$w" -c user.name=t -c user.email=t@example.invalid commit -q -m "chore: seed"
bash "$w/scripts/check-skill-lock.sh" >"$root/lock.log" 2>&1
code=$?
if [ "$code" = 0 ]; then ok "the lock check passes on the Skills tree"; else
  bad "the lock check passes on the Skills tree (exit $code)" "$root/lock.log"; fi
for name in $maintained; do
  if grep -Fq "here      $name" "$root/lock.log"; then ok "$name: the lock check reports it as maintained here"; else
    bad "$name: the lock check reports it as maintained here" "$root/lock.log"; fi
done

# The bridge links each maintained Skill into both tools.
h="$root/home"
mkdir -p "$h/.Jarvis/.agents" "$h/.codex"
cp -R "$skills" "$h/.Jarvis/.agents/skills"
printf 'rules\n' >"$h/.Jarvis/.agents/AGENTS.md"
HOME="$h" CODEX_HOME="$h/.codex" bash "$repo/sync-personal-skills.sh" >"$root/sync.log" 2>&1
code=$?
if [ "$code" = 0 ]; then ok "the bridge runs clean in a sandbox home"; else
  bad "the bridge runs clean in a sandbox home (exit $code)" "$root/sync.log"; fi
for name in $maintained; do
  for tool in .claude .codex; do
    if [ -L "$h/$tool/skills/$name" ] &&
      [ "$(cd -P "$h/$tool/skills/$name" 2>/dev/null && pwd -P)" = "$h/.Jarvis/.agents/skills/$name" ]; then
      ok "$name: bridged into $tool"
    else
      bad "$name: bridged into $tool"
    fi
  done
done

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
