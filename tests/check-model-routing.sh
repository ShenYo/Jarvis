#!/usr/bin/env bash
# Behaviour tests for scripts/check-model-routing.py.
#
# The script compares the model table in a routing document with what the
# `claude`, `codex` and `agy` CLIs offer, and with `npm view` for versions. CI
# has none of those CLIs, so each case puts fakes first on PATH and points the
# script at a fixture routing document. The fake `claude` records any `-p`
# call; no case passes --live, so none may be recorded. Each case asserts the
# exit status and the printed lines, and a "!" pattern must NOT appear.
#
# SCRIPT_UNDER_TEST=<path> runs another copy of the script, so a mutated copy
# can be shown to fail this test.
#
# Sandboxes are left in place; see tests/claude-guard.sh for why.
set -uo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="${SCRIPT_UNDER_TEST:-$repo/scripts/check-model-routing.py}"
root=$(mktemp -d "${TMPDIR:-/tmp}/model-routing-test.XXXXXX")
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
  echo "2.0.0" >"$d/npm.claude"
  echo "1.0.0" >"$d/npm.codex"
  doc "$d/doc.md"
  cat >"$b/claude" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
  --version) cat "$FAKE_DIR/claude.ver" ;;
  *) echo "$*" >>"$FAKE_DIR/claude.calls"; echo OK ;;
esac
FAKE
  cat >"$b/codex" <<'FAKE'
#!/usr/bin/env bash
case "${1:-}" in
  --version) cat "$FAKE_DIR/codex.ver" ;;
  debug) cat "$FAKE_DIR/codex.err" >&2; cat "$FAKE_DIR/codex.json" ;;
  *) echo "$*" >>"$FAKE_DIR/codex.calls"; echo OK ;;
esac
FAKE
  cat >"$b/agy" <<'FAKE'
#!/usr/bin/env bash
cat "$FAKE_DIR/agy.tsv"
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
# of output; a pattern starting with "!" must match none. The fake `claude`
# must also never have been asked to answer a prompt.
expect() {
  local name=$1 want_exit=$2 d="$root/$1" got p bad=""
  shift 2
  total=$((total + 1))
  FAKE_DIR="$d" PATH="$d/bin:$PATH" python3 "$script" "$d/doc.md" >"$d/out.log" 2>&1
  got=$?
  [ "$got" = "$want_exit" ] || bad="exit $got, want $want_exit"
  for p in "$@"; do
    if [ "${p:0:1}" = "!" ]; then
      ! grep -Eq -- "${p:1}" "$d/out.log" || bad="$bad; unwanted /${p:1}/"
    else
      grep -Eq -- "$p" "$d/out.log" || bad="$bad; missing /$p/"
    fi
  done
  [ ! -e "$d/claude.calls" ] || bad="$bad; claude was asked to answer: $(head -1 "$d/claude.calls")"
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

echo
if [ "$fails" -gt 0 ]; then echo "$fails of $total failed"; exit 1; fi
echo "all $total passed"
