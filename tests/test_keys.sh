#!/usr/bin/env bash
# Offline tests of deploy/eodhdkey.sh and deploy/logincheck.sh, and of where the two installer paths call them.
# No network, no real claude/agy, temporary folders only. Run:  bash tests/test_keys.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
KEY="$ROOT/deploy/eodhdkey.sh"; LOGIN="$ROOT/deploy/logincheck.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/keytest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
F="$T/datafeeder/secrets/eodhd.token"
key() { printf "$1" | bash "$KEY" "$T/datafeeder" > "$T/out" 2>&1; }   # $1 is a printf format: the typed input

key 'abc123.XYZ\n'; rc=$?
check "a typed key is stored" '[ $rc -eq 0 ] && [ "$(cat "$F")" = abc123.XYZ ]'
check "key file is 600, its new folder 700" '[ "$(mode_of "$F")" = 600 ] && [ "$(mode_of "$T/datafeeder/secrets")" = 700 ]'
check "the key is never printed" '! grep -q "abc123" "$T/out"'
check "says how to enable the provider" 'grep -q "providers enable eodhd" "$T/out" && grep -q "domains allow eodhd.com" "$T/out"'
key 'other\n'; rc=$?
check "an existing key file is kept" '[ $rc -eq 0 ] && [ "$(cat "$F")" = abc123.XYZ ] && grep -q "kept" "$T/out"'
rm -rf "$T/datafeeder"; key '\n'; rc=$?
check "Enter skips: nothing created" '[ $rc -eq 0 ] && [ ! -e "$T/datafeeder" ] && grep -q "skipped" "$T/out"'
key ''; rc=$?
check "end of input skips" '[ $rc -eq 0 ] && [ ! -e "$T/datafeeder" ]'
key 'two words\ngood1\n'; rc=$?
check "a key with a space is refused and asked again" '[ $rc -eq 0 ] && [ "$(cat "$F")" = good1 ] && ! grep -q "two words" "$T/out"'
rm -rf "$T/datafeeder"; key 'bad key\n'; rc=$?
check "a refused key then end of input stores nothing" '[ $rc -eq 0 ] && [ ! -e "$F" ]'
mkdir -p "$T/etc" "$T/datafeeder"; chmod 710 "$T/etc"; ln -s ../etc "$T/datafeeder/secrets"; key 'k9\n'
check "a linked secrets folder is written through, its mode left alone" '[ "$(cat "$T/etc/eodhd.token")" = k9 ] && [ "$(mode_of "$T/etc")" = 710 ]'
rm -rf "$T/datafeeder"; : > "$T/datafeeder"; key 'k9\n'; rc=$?
check "a write failure exits non-zero" '[ $rc -ne 0 ]'

two() { printf "$1" | bash "$KEY" "$T/d1" "$T/n 1" > "$T/out" 2>&1; }
two 'both1\n'; rc=$?
check "one answer fills both homes (a path with a space)" '[ $rc -eq 0 ] && [ "$(cat "$T/d1/secrets/eodhd.token")" = both1 ] && [ "$(cat "$T/n 1/secrets/eodhd.token")" = both1 ]'
rm -rf "$T/n 1"; two 'second\n'
check "only the missing one is written, the other kept" '[ "$(cat "$T/d1/secrets/eodhd.token")" = both1 ] && [ "$(cat "$T/n 1/secrets/eodhd.token")" = second ]'
two ''; check "both present: nothing asked" '! grep -q "API key (hidden" "$T/out"'
printf 'nfkey\n' | bash "$KEY" "$T/only/newsfeeder" > "$T/out" 2>&1
check "NewsFeeder alone: stored, and no datafeeder command is suggested" '[ "$(cat "$T/only/newsfeeder/secrets/eodhd.token")" = nfkey ] && ! grep -q "datafeeder --home" "$T/out"'
printf 'x\n' | bash "$KEY" "$T/e1" "" > "$T/out" 2>&1; rc=$?
check "an empty home argument is a usage error, nothing written" '[ $rc -eq 2 ] && [ ! -e "$T/e1" ]'
mkdir -p "$T/w/datafeeder"; : > "$T/w/datafeeder/secrets"; printf 'x\n' | bash "$KEY" "$T/w/datafeeder" > "$T/out" 2>&1; rc=$?
check "a failed write suggests no provider command" '[ $rc -ne 0 ] && ! grep -q "providers enable" "$T/out"'
mkdir -p "$T/in" "$T/out_" "$T/none"
printf '#!/bin/sh\necho "claude $*" >> "%s/calls"\necho "person@example.com"\nexit 0\n' "$T" > "$T/in/claude"
printf '#!/bin/sh\nexit 1\n' > "$T/out_/claude"
printf '#!/bin/sh\necho "agy $*" >> "%s/calls"\n' "$T" > "$T/in/agy"
chmod +x "$T/in/claude" "$T/in/agy" "$T/out_/claude"
login() { PATH="$1:/usr/bin:/bin" bash "$LOGIN" </dev/null > "$T/out" 2>&1; }
: > "$T/calls"; login "$T/in"; rc=$?
check "logged in claude is reported, its output (account) not shown" '[ $rc -eq 0 ] && grep -q "claude: logged in" "$T/out" && ! grep -q "example.com" "$T/out"'
check "agy is never run; its login is said to be unchecked" '! grep -q "^agy" "$T/calls" && grep -q "agy login" "$T/out" && grep -q "not checked" "$T/out"'
login "$T/out_"; rc=$?
check "logged out claude: the command to run, install goes on" '[ $rc -eq 0 ] && grep -q "claude auth login" "$T/out"'
login "$T/none"; rc=$?
check "neither program: both reported missing, exit 0" '[ $rc -eq 0 ] && grep -q "claude: not found" "$T/out" && grep -q "agy: not found" "$T/out"'

check "setup.sh asks for the key outside server installs only" 'grep -q "eodhdkey.sh" "$ROOT/setup.sh"'
check "setup.sh and macos_c.sh check the logins" 'grep -q "logincheck.sh" "$ROOT/setup.sh" && grep -q "logincheck.sh" "$ROOT/deploy/macos_c.sh"'
check "macos_c.sh asks for the key" 'grep -q "eodhdkey.sh" "$ROOT/deploy/macos_c.sh"'
echo "passed: $pass, failed: $fail"; [ "$fail" -eq 0 ]
