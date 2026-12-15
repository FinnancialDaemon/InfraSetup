#!/usr/bin/env bash
# Offline tests of deploy/deskhosts.sh against the REAL Desk settings code (the sibling Desk checkout, FINND_REPOS to move it). No model, no network.
# Run:  bash tests/test_deskhosts.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
DSRC="${FINND_REPOS:-$ROOT/..}/Desk/src"; PY="$(command -v python3.12 || true)"
[ -d "$DSRC/desk" ] && [ -n "$PY" ] || { echo "SKIP: needs the Desk checkout and python3.12"; exit 0; }
T="$(mktemp -d "${TMPDIR:-/tmp}/dhtest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
mkdir -p "$T/bin" "$T/clis"
printf '#!/bin/sh\nPYTHONDONTWRITEBYTECODE=1 PYTHONPATH="%s" exec "%s" -m desk "$@"\n' "$DSRC" "$PY" > "$T/bin/desk"
for p in claude codex muse; do printf '#!/bin/sh\necho ran >> "%s/ran"\n' "$T" > "$T/clis/$p"; done
# agy and opencode answer `models` with a list (a listing is not a run); anything else counts as a run
printf '#!/bin/sh\n[ "$1" = models ] && { [ -n "${STUB_NOLIST:-}" ] && exit 1; printf "Fetching available models...\\ngemini-x-high\\tGemini X (High)\\nclaude-y-high\\tClaude Y (High)\\nother-z\\tOther Z\\n"; exit 0; }\necho ran >> "%s/ran"\n' "$T" > "$T/clis/agy"
printf '#!/bin/sh\n[ "$1" = models ] && { printf "groq/model-a\\ngroq/model-b\\n"; exit 0; }\necho ran >> "%s/ran"\n' "$T" > "$T/clis/opencode"
chmod +x "$T/bin/desk" "$T/clis/"*
run() { printf "$1" | PATH="$T/clis:/usr/bin:/bin" bash "$ROOT/deploy/deskhosts.sh" "$T/bin/desk" "$T/home" "$T/sec" "$T/work" > "$T/out" 2>&1; }
val() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$T/home/settings.json" "$1" 2>/dev/null; }
reset() { rm -rf "$T/home" "$T/sec" "$T/work"; mkdir -p "$T/home"; }

reset; run '\n\n'; rc=$?
check "Enter twice: both skipped, nothing stored" '[ $rc -eq 0 ] && [ ! -e "$T/home/settings.json" ] && [ ! -e "$T/sec" ]'
# analyst: API; counsel: agent number 2 (agy)
reset; run 'a\nanthropic\nm-one\nhttps://api.example.com/v1/chat\n600\nSECRETKEY1\nb\n2\n4\nm-two\ngoogle\nagy -p --model m-two\nhttps://g.example.com\n300\n\n'; rc=$?
check "API analyst stored through the Desk's own CLI" '[ $rc -eq 0 ] && [ "$(val analyst_host)" = api ] && [ "$(val analyst_vendor)" = anthropic ] && [ "$(val host.analyst.model)" = m-one ] && [ "$(val host.analyst.time_limit_seconds)" = 600 ]'
check "its key is in a 600 file named in the settings, and in no output" '[ "$(cat "$T/sec/analyst.token")" = SECRETKEY1 ] && [ "$(mode_of "$T/sec/analyst.token")" = 600 ] && [ "$(val host.analyst.credential_file)" = "$T/sec/analyst.token" ] && ! grep -q SECRETKEY1 "$T/out" "$T/home/settings.json"'
check "agent counsel stored: program, command, empty working directory" '[ "$(val counsel_host)" = agy ] && [ "$(val host.counsel.command)" = "agy -p --model m-two" ] && [ "$(val host.counsel.workdir)" = "$T/work/counsel" ] && [ -d "$T/work/counsel" ]'
check "the Desk finds no host setting missing for either role" '! "$T/bin/desk" --home "$T/home" settings check 2>&1 | grep -qE "host\.|_host|_vendor"'
check "no agent program was run; codex and muse are named as unsupported" '[ ! -e "$T/ran" ] && grep -q "not supported by the Desk yet: codex muse" "$T/out"'
run ''; check "a second run keeps both roles" '[ "$(grep -c "already configured" "$T/out")" = 2 ]'
reset; run 'a\nanthropic\nm\nhttps://a.example.com\n60\nK1\na\nanthropic\n'
check "the same vendor for Counsel is refused" '[ "$(val analyst_host)" = api ] && [ -z "$(val counsel_host)" ] && grep -q "different vendors" "$T/out" && [ ! -e "$T/sec/counsel.token" ]'
reset; run 'a\nanthropic\nm\nhttp://public.example.com\n60\nK1\n\n'; rc=$?
check "an address the Desk refuses leaves the role inactive and writes no key" '[ $rc -eq 0 ] && [ -z "$(val analyst_host)" ] && [ ! -e "$T/sec/analyst.token" ]'
reset; run 'a\nanthropic\n--help\nhttps://a.example.com\n60\nK1\n\n'
check "an answer that looks like an option activates nothing" '[ -z "$(val analyst_host)" ] && [ ! -e "$T/sec/analyst.token" ]'
reset; run 'b\n1\n5\nm\n\n\n'
check "no command line: skipped, nothing stored (nothing is defaulted)" '[ ! -e "$T/home/settings.json" ]'
reset; run 'a\nanthropic\nm\nhttps://a.example.com\n60\ntwo words\n\n'
check "a key with a space is not written" '[ ! -e "$T/sec/analyst.token" ] && [ -z "$(val analyst_host)" ]'
echo "# model menus"
reset; run 'b\n1\n3\nclaude -p --output-format json --model claude-sonnet-5-5\nhttps://api.anthropic.com\n300\n\n\n'; rc=$?
check "claude: the menu lists the catalog (4 models) plus 'other', vendor comes from it and is not asked, the choice is stored" \
  '[ $rc -eq 0 ] && grep -q "1) claude-fable-5-2" "$T/out" && grep -q "4) claude-haiku-5-5" "$T/out" && grep -q "5) other: type a model id" "$T/out" && [ "$(val analyst_host)" = claude ] && [ "$(val host.analyst.model)" = claude-sonnet-5-5 ] && [ "$(val analyst_vendor)" = anthropic ] && ! grep -q "vendor of the model" "$T/out"'
check "no menu entry is preselected: Enter is documented as skip, and the program list names what was detected" 'grep -q "which program" "$T/out" && grep -q "Enter) skip\|Enter skips" "$T/out"'
reset; run 'b\n2\n1\nagy -p --model gemini-x-high\nhttps://g.example.com\n120\n\n\n'
check "agy: the menu is what \`agy models\` prints (header line dropped), vendor google derived from the id" \
  '[ "$(grep -c "^   [0-9])" "$T/out")" -ge 4 ] && grep -q "1) gemini-x-high  Gemini X (High)  \[google\]" "$T/out" && grep -q "2) claude-y-high  Claude Y (High)  \[anthropic\]" "$T/out" && ! grep -q "Fetching" "$T/out" && [ "$(val analyst_host)" = agy ] && [ "$(val analyst_vendor)" = google ] && [ "$(val host.analyst.model)" = gemini-x-high ] && [ ! -e "$T/ran" ]'
reset; run 'b\n3\n2\nvendorx\nopencode run -m groq/model-b\nhttps://g.example.com\n60\n\n\n'
check "opencode: the menu is its provider/model list; the vendor is not known from it, so it is asked" \
  '[ "$(val host.analyst.model)" = groq/model-b ] && [ "$(val analyst_vendor)" = vendorx ] && grep -q "vendor of the model" "$T/out"'
reset; run 'b\n2\n\n'
check "Enter at the model menu skips the role and stores nothing" '[ ! -e "$T/home/settings.json" ] && grep -q "skipped" "$T/out"'
reset; run 'b\n2\n9\n\n'
check "a number outside the menu skips the role (nothing guessed)" '[ ! -e "$T/home/settings.json" ]'
reset; STUB_NOLIST=1 run 'b\n2\nown-model\ngoogle\nagy -p --model own-model\nhttps://g.example.com\n60\n\n\n'
check "a program whose list fails falls back to typing the model id, as before" '[ "$(val host.analyst.model)" = own-model ] && grep -q "no model list" "$T/out"'
reset; run 'a\nanthropic\nm\nhttps://a.example.com\n60\nK1\nb\n2\n2\n\n'
check "the Counsel's menu marks entries of the Analyst's vendor as not allowed, and choosing one is refused" \
  '[ -n "$(val analyst_host)" ] && grep -q "2) claude-y-high  Claude Y (High)  \[anthropic\]  (not allowed: same vendor as the analyst)" "$T/out" && [ -z "$(val counsel_host)" ] && grep -q "different vendors" "$T/out"'
echo "# askmodels.sh (Linux / WSL): menus fill the two model flags"
mkdir -p "$T/clis2"; cp "$T/clis/agy" "$T/clis2/agy"
runm() { local in="$1"; shift; printf "$in" | PATH="${MPATH:-$T/clis}:/usr/bin:/bin" bash "$ROOT/deploy/askmodels.sh" "$@" > "$T/mout" 2> "$T/merr"; }
rm -f "$T/ran"
runm '3\n1\n' --analyst --counsel; rc=$?
check "both roles: claude catalog for the Analyst, agy list for the Counsel; stdout is exactly the two answers, every question on stderr" \
  '[ $rc -eq 0 ] && [ "$(cat "$T/mout")" = "analyst=claude-sonnet-5-5
counsel=gemini-x-high" ] && grep -q "3) claude-sonnet-5-5" "$T/merr" && grep -q "1) gemini-x-high" "$T/merr" && [ ! -e "$T/ran" ]'
runm '3\n2\n' --analyst --counsel; rc=$?
check "the Counsel menu marks the Analyst's vendor as not allowed and a choice of it is refused (no counsel line)" \
  '[ $rc -eq 0 ] && [ "$(cat "$T/mout")" = "analyst=claude-sonnet-5-5" ] && grep -q "2) claude-y-high  Claude Y (High)  \[anthropic\]  (not allowed: same vendor as the analyst)" "$T/merr" && grep -q "different vendors" "$T/merr"'
runm '1\n' --counsel; rc=$?
check "only the roles asked for are asked (--counsel alone: no Analyst question; the Analyst vendor is claude's)" \
  '[ $rc -eq 0 ] && [ "$(cat "$T/mout")" = "counsel=gemini-x-high" ] && ! grep -q "Analyst runs" "$T/merr" && grep -q "not allowed" "$T/merr"'
runm '\n\n' --analyst --counsel; rc=$?
check "Enter twice: nothing printed, both skipped with the reason" '[ $rc -eq 0 ] && [ ! -s "$T/mout" ] && [ "$(grep -c "skipped" "$T/merr")" = 2 ]'
runm '5\nmy-own_model.v1\n' --analyst; rc=$?
check "other: a typed model id is accepted when it is a plain model name" '[ "$(cat "$T/mout")" = "analyst=my-own_model.v1" ]'
runm '5\nbad model;rm\nanthropic\n' --analyst; rc=$?
check "a typed id with spaces or shell characters is refused" '[ ! -s "$T/mout" ] && grep -q "not a model name" "$T/merr"'
MPATH="$T/clis2" runm '1\n' --analyst --counsel; rc=$?
check "a missing claude is said and skipped (the Counsel is still asked)" '[ $rc -eq 0 ] && grep -q "claude was not found" "$T/merr" && [ "$(cat "$T/mout")" = "counsel=gemini-x-high" ]'
runm '' --bogus; rc=$?
check "an unknown option is a usage error" '[ $rc -eq 2 ]'
echo "passed: $pass, failed: $fail"; [ "$fail" -eq 0 ]
