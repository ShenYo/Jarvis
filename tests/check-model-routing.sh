#!/usr/bin/env bash
# Behaviour tests for scripts/check-model-routing.py.
#
# The script compares the model table in a routing document with what the
# `claude`, `codex` and `agy` CLIs offer, and with `npm view` for versions. CI
# has none of those CLIs, so each case puts fakes first on PATH and points the
# script at a fixture routing document. The fake `claude` records any `-p`
# call; a case that does not set LIVE=1 must record none. The --live cases
# use the fakes too, never a real CLI. Each case asserts the exit status and
# the printed lines, and a "!" pattern must NOT appear.
#
# SCRIPT_UNDER_TEST=<path> runs another copy of the script, so a mutated copy
# can be shown to fail this test.
#
# The sandbox is removed on exit (pass, fail or interrupt); set
# JARVIS_TEST_KEEP=1 to keep it for debugging (its path is printed).
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="${SCRIPT_UNDER_TEST:-$repo/scripts/check-model-routing.py}"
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
root=$(mktemp -d "${TMPDIR:-/tmp}/model-routing-test.XXXXXX") && [ -n "$root" ] || exit 1
echo "sandboxes: $root"

fails=0
total=0

# A Codex catalog entry: slug, visibility, description.
entry() { printf '{"slug":"%s","visibility":"%s","description":"%s"}' "$1" "$2" "$3"; }
# catalog <entry>...: the JSON `codex debug models` prints.
catalog() {
  local IFS=,
  printf '{"models":[%s]}\n' "$*"
}
good_catalog() {
  catalog "$(entry gpt-a list 'Fast')" "$(entry gpt-b list 'Balanced')" \
    "$(entry gpt-c list 'Strong')" "$(entry gpt-d list 'Top')"
}
good_agy() {
  printf 'gem-id-1\tGemini Display One\ngem-id-2\tGemini Display Two\n'
}

# doc <file> [todo-tier] [skip-tier]: a routing document whose rows are fast,
# default, strong, escalation; the Codex cell of todo-tier says TODO, and the
# row of skip-tier is left out. agy cells mix an id and a display name.
doc() {
  local file=$1 todo=${2:-} skip=${3:-} tier cell agy cl
  {
    echo "# Fixture"
    echo "<!-- routing-table:begin -->"
    echo "| Tier | Claude Code | Codex CLI | agy |"
    echo "| --- | --- | --- | --- |"
    for tier in fast default strong escalation; do
      [ "$tier" = "$skip" ] && continue
      case $tier in
        fast) cell='`gpt-a`, effort `medium`'; agy='`gem-id-1`'; cl='`haiku`' ;;
        default) cell='`gpt-b`, effort `medium`'; agy='`Gemini Display Two`'; cl='`sonnet`' ;;
        strong) cell='`gpt-c`, effort `high`'; agy='`gem-id-2`'; cl='`opus`' ;;
        escalation) cell='`gpt-d`, effort `high`'; agy='`Gemini Display One`'; cl='`fable`' ;;
      esac
      [ "$tier" = "$todo" ] && cell="$cell, TODO"
      echo "| \`$tier\` | $cl | $cell | $agy |"
    done
    echo "<!-- routing-table:end -->"
  } >"$file"
}

# fixture <name>: fakes and default data under $root/<name>. Callers then
# overwrite codex.json, codex.err, agy.tsv, the versions, or doc.md.
fixture() {
  local d="$root/$1" b="$root/$1/bin"
  mkdir -p "$b"
  good_catalog >"$d/codex.json"
  : >"$d/codex.err"
  good_agy >"$d/agy.tsv"
  echo "claude 2.0.0" >"$d/claude.ver"
  echo "codex-cli 1.0.0" >"$d/codex.ver"
  echo OK >"$d/probe.ans"
  echo 0 >"$d/probe.rc"
  echo 0 >"$d/agy.rc"
  echo "2.0.0" >"$d/npm.claude"
  echo "1.0.0" >"$d/npm.codex"
  doc "$d/doc.md"
  cat >"$b/claude" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
  --version) cat "$FAKE_DIR/claude.ver" ;;
  *) echo "$*" >>"$FAKE_DIR/claude.calls"; cat "$FAKE_DIR/probe.ans"; exit "$(cat "$FAKE_DIR/probe.rc")" ;;
esac
FAKE
  cat >"$b/codex" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
  --version) cat "$FAKE_DIR/codex.ver" ;;
  debug) cat "$FAKE_DIR/codex.err" >&2; cat "$FAKE_DIR/codex.json" ;;
  *) echo "$*" >>"$FAKE_DIR/codex.calls"; cat "$FAKE_DIR/probe.ans"; exit "$(cat "$FAKE_DIR/probe.rc")" ;;
esac
FAKE
  cat >"$b/agy" <<'FAKE'
#!/usr/bin/env bash
cat "$FAKE_DIR/agy.tsv"
exit "$(cat "$FAKE_DIR/agy.rc")"
FAKE
  cat >"$b/npm" <<'FAKE'
#!/usr/bin/env bash
case "${2:-}" in
  *claude-code) cat "$FAKE_DIR/npm.claude" ;;
  *codex) cat "$FAKE_DIR/npm.codex" ;;
esac
FAKE
  chmod +x "$b"/*
}

# expect <name> <want-exit> <pattern>... : run the script on the fixture and
# check the exit status and that every extended-regex pattern matches a line
# of output; a pattern starting with "!" must match none. With LIVE=1 the
# script gets --live; otherwise the fake `claude` must never have been asked
# to answer a prompt.
expect() {
  local name=$1 want_exit=$2 d="$root/$1" got p bad="" live=()
  shift 2
  total=$((total + 1))
  [ "${LIVE:-}" = 1 ] && live=(--live)
  FAKE_DIR="$d" PATH="$d/bin:$PATH" python3 "$script" ${live[@]+"${live[@]}"} "$d/doc.md" >"$d/out.log" 2>&1
  got=$?
  [ "$got" = "$want_exit" ] || bad="exit $got, want $want_exit"
  for p in "$@"; do
    if [ "${p:0:1}" = "!" ]; then
      ! grep -Eq -- "${p:1}" "$d/out.log" || bad="$bad; unwanted /${p:1}/"
    else
      grep -Eq -- "$p" "$d/out.log" || bad="$bad; missing /$p/"
    fi
  done
  [ "${LIVE:-}" = 1 ] || [ ! -e "$d/claude.calls" ] || bad="$bad; claude was asked to answer: $(head -1 "$d/claude.calls")"
  if [ -z "$bad" ]; then
    echo "ok   $name: exit $want_exit"
  else
    echo "FAIL $name: ${bad#; }"
    sed 's/^/     /' "$d/out.log" | head -30
    fails=$((fails + 1))
  fi
}

# Everything offered and current: PASS rows, the fast row included, Claude
# rows UNVERIFIED because no --live.
fixture good
expect good 0 \
  '^PASS +codex fast +gpt-a' '^PASS +codex default' '^PASS +codex strong' '^PASS +codex escalation' \
  '^PASS +agy fast +gem-id-1' '^PASS +agy default' '^PASS +agy strong' '^PASS +agy escalation' \
  '^UNVERIFIED +claude fast' '^UNVERIFIED +claude default' '^UNVERIFIED +claude strong' \
  '^UNVERIFIED +claude escalation' '^PASS +claude version' '^PASS +codex version' \
  '!^FAIL' '!^PASS +claude (fast|default|strong|escalation)'

# A Codex slug missing from the catalog fails its row only.
fixture codex-missing
catalog "$(entry gpt-a list x)" "$(entry gpt-b list x)" "$(entry gpt-c list x)" >"$root/codex-missing/codex.json"
expect codex-missing 1 '^FAIL +codex escalation +gpt-d not offered' '^PASS +codex fast' '!^UNVERIFIED +codex +could not'

# The same slug missing, but its cell says TODO: UNVERIFIED, no failure.
fixture codex-todo
catalog "$(entry gpt-a list x)" "$(entry gpt-b list x)" "$(entry gpt-c list x)" >"$root/codex-todo/codex.json"
doc "$root/codex-todo/doc.md" escalation
expect codex-todo 0 '^UNVERIFIED +codex escalation +gpt-d: TODO' '!^FAIL' '!^PASS +codex escalation'

# A hidden model and a Legacy one warn, and only warn.
fixture codex-stale
catalog "$(entry gpt-a list x)" "$(entry gpt-b hide x)" "$(entry gpt-c list 'Legacy model, avoid')" \
  "$(entry gpt-d list x)" >"$root/codex-stale/codex.json"
expect codex-stale 0 '^WARN +codex default +gpt-b' '^WARN +codex strong +gpt-c' \
  '!^PASS +codex default' '!^PASS +codex strong' '!^FAIL' '^PASS +codex fast' '^PASS +codex escalation'

# Noise on stderr does not stop the valid stdout from being read.
fixture codex-stderr
echo "warning: something noisy {not json}" >"$root/codex-stderr/codex.err"
expect codex-stderr 0 '^PASS +codex fast' '^PASS +codex escalation' '!^UNVERIFIED +codex +could not'

# Unparseable stdout: one UNVERIFIED line for Codex, not a pass or a fail.
fixture codex-junk
echo "this is not json" >"$root/codex-junk/codex.json"
expect codex-junk 0 '^UNVERIFIED +codex +could not read' '!^PASS +codex (fast|default|strong|escalation)' '!^FAIL +codex'

# Valid JSON of the wrong shape is unreadable too.
fixture codex-shape
echo '{"nope":[]}' >"$root/codex-shape/codex.json"
expect codex-shape 0 '^UNVERIFIED +codex +could not read' '!^PASS +codex (fast|default|strong|escalation)' '!^FAIL +codex'

# An agy model that is not offered fails.
fixture agy-missing
printf 'gem-id-1\tGemini Display One\n' >"$root/agy-missing/agy.tsv"
expect agy-missing 1 '^FAIL +agy strong +gem-id-2 not offered' '^PASS +agy fast' '^PASS +agy escalation'

# An agy model matches by id (fast, strong) and by display name (default,
# escalation).
fixture agy-names
expect agy-names 0 '^PASS +agy fast +gem-id-1' '^PASS +agy default +Gemini Display Two' \
  '^PASS +agy strong +gem-id-2' '^PASS +agy escalation +Gemini Display One'

# A tier row deleted from the table fails for every CLI.
fixture tier-deleted
doc "$root/tier-deleted/doc.md" "" strong
expect tier-deleted 1 '^FAIL +Claude Code strong +no model in the table' \
  '^FAIL +Codex CLI strong +no model in the table' '^FAIL +agy strong +no model in the table' \
  '^PASS +codex fast' '^PASS +codex escalation'

# The first tier row is read, not skipped as a header: dropping it from the
# table fails, and present it passes (the good case).
fixture first-row
doc "$root/first-row/doc.md" "" fast
expect first-row 1 '^FAIL +agy fast +no model in the table' '!^PASS +agy fast'

# A local CLI older than npm's newest warns and does not fail.
fixture version-lag
echo "2.1.0" >"$root/version-lag/npm.claude"
echo "1.0.5" >"$root/version-lag/npm.codex"
expect version-lag 0 '^WARN +claude version +2.0.0 < 2.1.0' '^WARN +codex version +1.0.0 < 1.0.5' \
  '!^FAIL' '!^PASS +(claude|codex) version'

# Claude rows are UNVERIFIED without --live (expect also asserts no `claude -p`).
fixture claude-unverified
expect claude-unverified 0 '^UNVERIFIED +claude fast +haiku' '^UNVERIFIED +claude escalation +fable' \
  '!^PASS +claude (fast|default|strong|escalation)' '!^FAIL +claude'

# A failing `agy models` is UNVERIFIED even when it printed something.
fixture agy-exit
echo 1 >"$root/agy-exit/agy.rc"
expect agy-exit 0 '^UNVERIFIED +agy +could not read' '!^PASS +agy' '!^FAIL'

# An `agy models` that prints nothing is UNVERIFIED, not a failure.
fixture agy-empty
: >"$root/agy-empty/agy.tsv"
expect agy-empty 0 '^UNVERIFIED +agy +could not read' '!^PASS +agy' '!^FAIL'

# A CLI whose version cannot be read is UNVERIFIED, not a pass.
fixture version-unknown
echo "claude (no number)" >"$root/version-unknown/claude.ver"
expect version-unknown 0 '^UNVERIFIED +claude version' '^PASS +codex version' '!^PASS +claude version' '!^FAIL'

# A local CLI newer than npm's is current.
fixture version-ahead
echo "2.1.338" >"$root/version-ahead/claude.ver"
echo "2.1.337" >"$root/version-ahead/npm.claude"
expect version-ahead 0 '^PASS +claude version +2.1.338' '!^WARN' '!^FAIL'

# Versions compare as numbers: 2.1.9 is older than 2.1.10.
fixture version-numeric
echo "2.1.9" >"$root/version-numeric/claude.ver"
echo "2.1.10" >"$root/version-numeric/npm.claude"
expect version-numeric 0 '^WARN +claude version +2.1.9 < 2.1.10' '!^PASS +claude version' '!^FAIL'

# A cell with no backticked model fails for that CLI and tier only.
fixture no-model-cell
sed 's/^| `default` .*/| `default` | none | none | none |/' "$root/no-model-cell/doc.md" >"$root/no-model-cell/doc.new"
mv "$root/no-model-cell/doc.new" "$root/no-model-cell/doc.md"
expect no-model-cell 1 '^FAIL +Claude Code default +no model in the table' \
  '^FAIL +Codex CLI default +no model in the table' '^FAIL +agy default +no model in the table' \
  '!^FAIL +(Claude Code|Codex CLI|agy) (fast|strong|escalation)' '!^PASS +(codex|agy) default' '^PASS +codex fast'

# The escalation row is required like the others.
fixture escalation-deleted
doc "$root/escalation-deleted/doc.md" "" escalation
expect escalation-deleted 1 '^FAIL +Claude Code escalation +no model in the table' \
  '^FAIL +Codex CLI escalation +no model in the table' '^FAIL +agy escalation +no model in the table' \
  '^PASS +codex strong'

# A TODO cell whose model the CLI does offer is a pass.
fixture todo-offered
doc "$root/todo-offered/doc.md" fast
sed 's/^\(| `default` .*`Gemini Display Two`\) |$/\1, TODO |/' "$root/todo-offered/doc.md" >"$root/todo-offered/doc.new"
mv "$root/todo-offered/doc.new" "$root/todo-offered/doc.md"
grep -q 'Display Two`, TODO' "$root/todo-offered/doc.md" || echo "fixture todo-offered: agy TODO not applied" >&2
expect todo-offered 0 '^PASS +codex fast +gpt-a' '^PASS +agy default +Gemini Display Two' \
  '!^UNVERIFIED +(codex|agy)' '!^FAIL'

# agy matches whole names: "Gemini 4 Neon" is not "Gemini 4 Neon (High)".
fixture agy-substring
printf 'gem-id-1\tGemini 4 Neon (High)\ngem-id-2\tGemini Display Two\n' >"$root/agy-substring/agy.tsv"
sed 's/`gem-id-1`/`Gemini 4 Neon`/' "$root/agy-substring/doc.md" >"$root/agy-substring/doc.new"
mv "$root/agy-substring/doc.new" "$root/agy-substring/doc.md"
expect agy-substring 1 '^FAIL +agy fast +Gemini 4 Neon not offered' '^PASS +agy strong'

# An agy Orchestrator cell fails even when agy models lists its display name.
fixture agy-orchestrator-name
printf 'gem-id-1\tGemini Display One\ngem-id-2\tGemini Display Two\ngemini-pro-orchestrator-argon\tOrchestrator (Argon)\n' >"$root/agy-orchestrator-name/agy.tsv"
sed 's/`gem-id-2`/`Orchestrator (Argon)`/' "$root/agy-orchestrator-name/doc.md" >"$root/agy-orchestrator-name/doc.new"
mv "$root/agy-orchestrator-name/doc.new" "$root/agy-orchestrator-name/doc.md"
expect agy-orchestrator-name 1 '^FAIL +agy strong +Orchestrator \(Argon\):.*section 4' '!^PASS +agy strong' '^PASS +agy fast' '^PASS +agy default' '^PASS +agy escalation'

# An agy Orchestrator cell fails even when agy models lists its model id.
fixture agy-orchestrator-id
printf 'gem-id-1\tGemini Display One\ngem-id-2\tGemini Display Two\ngemini-pro-orchestrator-argon\tOrchestrator (Argon)\n' >"$root/agy-orchestrator-id/agy.tsv"
sed 's/`gem-id-2`/`gemini-pro-orchestrator-argon`/' "$root/agy-orchestrator-id/doc.md" >"$root/agy-orchestrator-id/doc.new"
mv "$root/agy-orchestrator-id/doc.new" "$root/agy-orchestrator-id/doc.md"
expect agy-orchestrator-id 1 '^FAIL +agy strong +gemini-pro-orchestrator-argon:.*section 4' '!^PASS +agy strong' '^PASS +agy fast' '^PASS +agy default' '^PASS +agy escalation'

# An agy Orchestrator cell fails even when marked TODO and unoffered.
fixture agy-orchestrator-todo
sed 's/`gem-id-2`/`Orchestrator (Future)`, TODO/' "$root/agy-orchestrator-todo/doc.md" >"$root/agy-orchestrator-todo/doc.new"
mv "$root/agy-orchestrator-todo/doc.new" "$root/agy-orchestrator-todo/doc.md"
expect agy-orchestrator-todo 1 '^FAIL +agy strong +Orchestrator \(Future\):.*section 4' '!^UNVERIFIED +agy strong' '!^PASS +agy strong' '^PASS +agy fast'

# An agy Orchestrator cell fails even when `agy models` cannot be read.
fixture agy-orchestrator-norun
echo 1 >"$root/agy-orchestrator-norun/agy.rc"
sed 's/`gem-id-2`/`Orchestrator (Argon)`/' "$root/agy-orchestrator-norun/doc.md" >"$root/agy-orchestrator-norun/doc.new"
mv "$root/agy-orchestrator-norun/doc.new" "$root/agy-orchestrator-norun/doc.md"
expect agy-orchestrator-norun 1 '^FAIL +agy strong +Orchestrator \(Argon\):.*section 4' '^UNVERIFIED +agy +could not read'

# --live: a probe that answers OK passes (fakes only).
fixture live-ok
LIVE=1 expect live-ok 0 '^PASS +claude fast +haiku' '^PASS +claude escalation +fable' \
  '^PASS +codex fast +gpt-a' '^PASS +codex escalation +gpt-d' '!^UNVERIFIED +claude' '!^FAIL'
if [ ! -s "$root/live-ok/claude.calls" ] || [ ! -s "$root/live-ok/codex.calls" ]; then
  echo "FAIL live-ok: --live did not call the fake claude and codex"
  fails=$((fails + 1))
fi

# --live: an answer without OK fails, even with exit 0.
fixture live-nope
echo NOPE >"$root/live-nope/probe.ans"
LIVE=1 expect live-nope 1 '^FAIL +claude fast +haiku' '^FAIL +claude escalation' \
  '^FAIL +codex fast +gpt-a did not answer' '^FAIL +codex escalation' '!^PASS +(claude|codex) (fast|default|strong|escalation)'

# --live: a probe that exits nonzero fails, even if it printed OK.
fixture live-exit
echo 1 >"$root/live-exit/probe.rc"
LIVE=1 expect live-exit 1 '^FAIL +claude fast +haiku' '^FAIL +claude escalation' \
  '^FAIL +codex fast +gpt-a did not answer' '^FAIL +codex escalation' '!^PASS +(claude|codex) (fast|default|strong|escalation)'

# A tier listed twice fails.
fixture tier-twice
sed 's/^<!-- routing-table:end -->/| `fast` | `haiku` | `gpt-a` | `gem-id-1` |\
&/' "$root/tier-twice/doc.md" >"$root/tier-twice/doc.new"
mv "$root/tier-twice/doc.new" "$root/tier-twice/doc.md"
expect tier-twice 1 "^FAIL +table +tier 'fast' appears twice"

# A row with fewer cells than the header fails.
fixture short-row
sed '/^| `strong`/s/ `gem-id-2` |$//' "$root/short-row/doc.md" >"$root/short-row/doc.new"
mv "$root/short-row/doc.new" "$root/short-row/doc.md"
expect short-row 1 "^FAIL +table +row 'strong' has 3 cells, the header 4"

# A column the script does not know fails.
fixture unknown-column
sed 's/^| Tier .*/| Tier | Claude Code | Codex CLI | agy | Gemini CLI |/' "$root/unknown-column/doc.md" >"$root/unknown-column/doc.new"
mv "$root/unknown-column/doc.new" "$root/unknown-column/doc.md"
expect unknown-column 1 "^FAIL +table +unknown column 'Gemini CLI'"

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
