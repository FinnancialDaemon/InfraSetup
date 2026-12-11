#!/usr/bin/env bash
# Offline tests of deploy/deskhosts.sh against the REAL Desk settings code (the sibling Desk checkout, FINND_REPOS to move it). No model, no network.
# Run:  bash tests/test_deskhosts.sh
set -u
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
for p in claude agy codex muse; do printf '#!/bin/sh\necho ran >> "%s/ran"\n' "$T" > "$T/clis/$p"; done
chmod +x "$T/bin/desk" "$T/clis/"*
run() { printf "$1" | PATH="$T/clis:/usr/bin:/bin" bash "$ROOT/deploy/deskhosts.sh" "$T/bin/desk" "$T/home" "$T/sec" "$T/work" > "$T/out" 2>&1; }
val() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))' "$T/home/settings.json" "$1" 2>/dev/null; }
reset() { rm -rf "$T/home" "$T/sec" "$T/work"; mkdir -p "$T/home"; }

reset; run '\n\n'; rc=$?
check "Enter twice: both skipped, nothing stored" '[ $rc -eq 0 ] && [ ! -e "$T/home/settings.json" ] && [ ! -e "$T/sec" ]'
# analyst: API; counsel: agent number 2 (agy)
reset; run 'a\nanthropic\nm-one\nhttps://api.example.com/v1/chat\n600\nSECRETKEY1\nb\n2\ngoogle\nm-two\nagy -p --model m-two\nhttps://g.example.com\n300\n\n'; rc=$?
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
reset; run 'b\n1\nanthropic\nm\n\n\n'
check "no command line: skipped, nothing stored (nothing is defaulted)" '[ ! -e "$T/home/settings.json" ]'
reset; run 'a\nanthropic\nm\nhttps://a.example.com\n60\ntwo words\n\n'
check "a key with a space is not written" '[ ! -e "$T/sec/analyst.token" ] && [ -z "$(val analyst_host)" ]'
echo "passed: $pass, failed: $fail"; [ "$fail" -eq 0 ]
