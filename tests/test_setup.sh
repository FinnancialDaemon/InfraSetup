#!/usr/bin/env bash
# Tests for ../setup.sh. No network, no installs, no real data: three throwaway git repos with stub install.sh / setup.sh /
# bin/trading that only record their arguments, and a temporary HOME. Run with:  bash tests/test_setup.sh
# (try it with /bin/bash too: macOS ships bash 3.2 and setup.sh must keep working there).
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP="$HERE/../setup.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/infratest.XXXXXX")"
trap 'rm -rf "$T"' EXIT
export LOG="$T/log"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mk() {  # a stub repo that logs its arguments; the feeders' setup.sh also logs the mode of the --pg-dsn-file
  local d="$T/src/$1"; mkdir -p "$d/bin"; git -C "$d" init -q
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\n' > "$d/install.sh"
  cat > "$d/setup.sh" <<'E'
#!/bin/sh
echo "setup.sh $*" >> "$LOG"
prev=""; for a in "$@"; do
  if [ "$prev" = "--pg-dsn-file" ]; then echo "dsn-mode $(stat -c %a "$a" 2>/dev/null || stat -f %Lp "$a")" >> "$LOG"; fi
  prev="$a"; done
E
  printf '#!/bin/sh\necho "trading $*" >> "$LOG"\n' > "$d/bin/trading"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/bin/trading"
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
mk DataFeeder; mk NewsFeeder; mk agentic_trading

run() {  # run ARGS... : fresh HOME unless HOME_KEEP=1; stdin closed
  [ "${HOME_KEEP:-0}" = 1 ] || { rm -rf "$T/home"; mkdir -p "$T/home"; }
  : > "$LOG"
  env -u TRADING_HOME -u FINDAEMON_HOME HOME="$T/home" LOG="$LOG" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" "$@" </dev/null > "$T/out" 2>&1
}

# 1. dry run changes nothing
run --yes --dry-run; rc=$?
check "dry run succeeds" '[ $rc -eq 0 ]'
check "dry run clones nothing" '[ ! -e "$T/home/FinnancialDaemon" ] && [ ! -e "$T/home/agentic_trading" ]'
check "dry run runs no project script" '[ ! -s "$LOG" ]'

# 2. SQLite flow
run --yes --contact me@example.com --start; rc=$?
check "sqlite run succeeds" '[ $rc -eq 0 ]'
check "feeders cloned" '[ -d "$T/home/FinnancialDaemon/DataFeeder/.git" ] && [ -d "$T/home/FinnancialDaemon/NewsFeeder/.git" ]'
check "trading cloned" '[ -d "$T/home/agentic_trading/.git" ]'
check "DataFeeder gets the shared token name and its own file" \
  'grep -q "setup.sh --non-interactive --home $T/home/.findaemon/datafeeder --token-name agents --token-file $T/home/.findaemon/datafeeder/secrets/agents.token --backend sqlite --contact me@example.com --start" "$LOG"'
check "NewsFeeder gets the same token name" \
  'grep -q "setup.sh --non-interactive --home $T/home/.findaemon/newsfeeder --token-name agents --token-file $T/home/.findaemon/newsfeeder/secrets/agents.token" "$LOG"'
check "trading is initialised and gets its price token" \
  'grep -q "^trading init --instance paper" "$LOG" && grep -q "^trading data tokens create trading --file $T/home/.trading/secrets/datafeeder.token" "$LOG"'
check "doctor runs last" '[ "$(tail -n1 "$LOG")" = "trading doctor" ]'
check "sqlite run does not ask for the postgres extra" '! grep -q "with-postgres" "$LOG"'

# 3. a second run keeps what exists
HOME_KEEP=1 run --yes; rc=$?
check "re-run succeeds" '[ $rc -eq 0 ]'
check "re-run keeps the clones" '[ "$(grep -c "already at" "$T/out")" -eq 3 ]'

# 4. PostgreSQL on an existing server
INFRA_PG_PASSWORD='p@ss:w/rd#1' run --yes --postgres existing --pg-host db.example --pg-port 5433 --pg-user fin --timescaledb --skip trading; rc=$?
check "postgres run succeeds" '[ $rc -eq 0 ]'
check "feeders are told to use postgres, create the database and the extension" \
  'grep -q -- "--backend postgres .*--pg-create-database --pg-timescaledb" "$LOG"'
check "NewsFeeder gets postgres but no timescale flag" \
  'grep "newsfeeder --token-name\|home .*newsfeeder .*--backend postgres" "$LOG" | grep -vq -- "--pg-timescaledb"'
check "feeders install the postgres extra" '[ "$(grep -c "install.sh --with-postgres" "$LOG")" -eq 2 ]'
check "the connection string is passed as a private file (mode 600)" '[ "$(grep -c "dsn-mode 600" "$LOG")" -eq 2 ]'
check "the password never appears in the output or the log" '! grep -q "p@ss\|p%40ss\|w/rd" "$T/out" "$LOG"'
check "--skip trading skips trading" '! grep -q "^trading " "$LOG"'

# 5. refusals
INFRA_PG_PASSWORD=x run --yes --postgres existing --pg-user 'x;drop' --skip trading; rc=$?
check "unsafe role name refused" '[ $rc -ne 0 ] && grep -q "lowercase letters" "$T/out"'
run --yes --postgres existing --pg-user fin --skip trading; rc=$?
check "missing password refused with --yes" '[ $rc -ne 0 ] && grep -q "password is needed" "$T/out"'
run --yes --token-name 'Bad Name' --skip trading; rc=$?
check "bad token name refused" '[ $rc -ne 0 ]'
run --yes --postgres bogus; rc=$?
check "bad --postgres value refused" '[ $rc -ne 0 ]'

# 6. the wizard (answers piped in order): postgres yes, existing server, host/port/user/pass/dbs, timescale no, ...
printf 'n\n\n\n\n\nmytoken\n\nn\nn\nn\ny\n' > "$T/answers"
rm -rf "$T/home"; mkdir -p "$T/home"; : > "$LOG"
env -u TRADING_HOME -u FINDAEMON_HOME HOME="$T/home" LOG="$LOG" DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" \
  TRADING_URL="$T/src/agentic_trading" bash "$SETUP" < "$T/answers" > "$T/out" 2>&1; rc=$?
check "wizard (SQLite, custom token name) succeeds" '[ $rc -eq 0 ]'
check "wizard used the typed token name" 'grep -q -- "--token-name mytoken" "$LOG"'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
