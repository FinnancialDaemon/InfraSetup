#!/usr/bin/env bash
# Tests for ../setup.sh. No network, no installs, no real data: four throwaway git repos with stub install.sh / setup.sh /
# bin/trading that only record their arguments, and a temporary HOME. Run with:  bash tests/test_setup.sh
# (try it with /bin/bash too: macOS ships bash 3.2 and setup.sh must keep working there).
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETUP="$HERE/../setup.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/infratest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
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
  mkdir -p "$d/.venv/bin"   # EventHub's CLI, logged (the EVENTHUB env is logged too: where it points)
  printf '#!/bin/sh\necho "eventhub $*" >> "$LOG"\n' > "$d/.venv/bin/eventhub"
  printf '#!/bin/sh\necho "datafeeder $*" >> "$LOG"\n' > "$d/.venv/bin/datafeeder"
  printf '#!/bin/sh\necho "newsfeeder $*" >> "$LOG"\n' > "$d/.venv/bin/newsfeeder"
  printf '#!/bin/sh\necho "analysts $*" >> "$LOG"\n' > "$d/.venv/bin/analysts"
  # the Registrar has no install.sh/setup.sh: setup.sh builds its venv itself (python, pip) and runs its CLI (migrate, doctor)
  printf '#!/bin/sh\necho "registrar $* home=$REGISTRAR_HOME" >> "$LOG"\n' > "$d/.venv/bin/registrar"
  printf '#!/bin/sh\necho "pip $*" >> "$LOG"\n' > "$d/.venv/bin/pip"
  printf '#!/bin/sh\nexit 0\n' > "$d/.venv/bin/python"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"
  mkdir -p "$d/scripts"; echo "-- stub DBA script" > "$d/scripts/create_pg_role.sql"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/bin/trading" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
mk DataFeeder; mk NewsFeeder; mk EventHub; mk Analysts; mk Registrar; mk agentic_trading

run() {  # run ARGS... : fresh HOME unless HOME_KEEP=1; stdin closed
  [ "${HOME_KEEP:-0}" = 1 ] || { rm -rf "$T/home"; mkdir -p "$T/home"; }
  : > "$LOG"
  env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" --token-ttl 30d "$@" ${RUN_EXTRA---feeder-instance default --no-check} </dev/null > "$T/out" 2>&1
}

# claude and agy are stubs here: the person's own logins are never touched
mkdir -p "$T/clis"; printf '#!/bin/sh\nexit 1\n' > "$T/clis/claude"; printf '#!/bin/sh\nexit 0\n' > "$T/clis/agy"; chmod +x "$T/clis/"*
PATH="$T/clis:$PATH"; export PATH

# 1. dry run changes nothing
run --yes --dry-run; rc=$?
check "dry run succeeds" '[ $rc -eq 0 ]'
check "the install ends with the how-to-run guide (start, status, check, logs, stop)" 'for w in "HOW TO RUN WHAT WAS INSTALLED" "finndaemon start" "finndaemon status" "finndaemon check" "finndaemon logs" "finndaemon stop"; do grep -q -- "$w" "$T/out" || { echo "missing: $w"; exit 1; }; done'
check "dry run clones nothing" '[ ! -e "$T/home/FinnancialDaemon" ] && [ ! -e "$T/home/agentic_trading" ]'
check "dry run runs no project script" '[ ! -s "$LOG" ]'

# 1b. the wizard asks for the EODHD key once and fills both feeders; --yes does not ask
rm -rf "$T/home"; mkdir -p "$T/home"; : > "$LOG"
printf 'n\n\n\n\n\n\n\nn\nn\nn\ny\nTYPEDKEY9\n' | env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" INFRA_PIPED_KEY=1 \
  DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" --token-ttl 30d --feeder-instance default --no-check > "$T/out" 2>&1; rc=$?
check "wizard: the typed EODHD key lands in both feeder homes, never in the output or the argument log" '[ $rc -eq 0 ] && [ "$(cat "$T/home/.findaemon/datafeeder/secrets/eodhd.token" 2>/dev/null)" = TYPEDKEY9 ] && [ "$(cat "$T/home/.findaemon/newsfeeder/secrets/eodhd.token" 2>/dev/null)" = TYPEDKEY9 ] && ! grep -q TYPEDKEY9 "$T/out" "$LOG"'
check "wizard: the logins are checked and a logged-out claude does not stop the install" 'grep -q "claude auth login" "$T/out" && grep -q "agy login" "$T/out"'
run --yes --contact me@example.com; rc=$?
check "--yes does not ask for the key and writes none" '[ $rc -eq 0 ] && grep -q -- "--yes: not asked" "$T/out" && [ ! -e "$T/home/.findaemon/datafeeder/secrets/eodhd.token" ]'

rm -rf "$T/home"; mkdir -p "$T/home"; : > "$LOG"
printf 'n\n\n\n\n\n\n\nn\nn\nn\ny\nNOTAKEY9\n' | env -u TRADING_HOME -u FINNDAEMON_HOME -u INFRA_PIPED_KEY HOME="$T/home" LOG="$LOG" \
  DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" --token-ttl 30d --feeder-instance default --no-check > "$T/out" 2>&1; rc=$?
check "piped input is never taken as the EODHD key" '[ $rc -eq 0 ] && grep -q "no terminal: not asked" "$T/out" && [ ! -e "$T/home/.findaemon/datafeeder/secrets/eodhd.token" ]'

rm -rf "$T/home"; mkdir -p "$T/home"; : > "$LOG"
run --yes --skip datafeeder --skip trading; rc=$?
check "DataFeeder skipped: the NewsFeeder key step still runs" '[ $rc -eq 0 ] && grep -q "== EODHD API key" "$T/out" && grep -q "newsfeeder" "$T/out"'

# 2. SQLite flow
run --yes --contact me@example.com --start; rc=$?
check "sqlite run succeeds" '[ $rc -eq 0 ]'
check "feeders and EventHub cloned" '[ -d "$T/home/FinnancialDaemon/DataFeeder/.git" ] && [ -d "$T/home/FinnancialDaemon/NewsFeeder/.git" ] && [ -d "$T/home/FinnancialDaemon/EventHub/.git" ] && [ -d "$T/home/FinnancialDaemon/Analysts/.git" ]'
check "trading cloned" '[ -d "$T/home/agentic_trading/.git" ]'
check "DataFeeder gets the shared token name and its own file" \
  'grep -q "setup.sh --non-interactive --home $T/home/.findaemon/datafeeder --token-name agents --token-file $T/home/.findaemon/datafeeder/secrets/agents.token --backend sqlite --contact me@example.com --start" "$LOG"'
check "NewsFeeder gets the same token name" \
  'grep -q "setup.sh --non-interactive --home $T/home/.findaemon/newsfeeder --token-name agents --token-file $T/home/.findaemon/newsfeeder/secrets/agents.token" "$LOG"'
check "EventHub is installed with its defaults (the MCP extra comes with it; no --no-mcp) and set up SQLite-only; its setup makes trading's consumer token; no MCP flag without --register-mcp" \
  'grep -q "^install.sh $" "$LOG" && grep -q "^setup.sh --non-interactive --home $T/home/.findaemon/eventhub --token-name trading --token-file $T/home/.findaemon/eventhub/secrets/eventhub.token --start$" "$LOG"'
check "EventHub gets a publish token per feeder, bound to its source, in the feeder's own secrets" \
  'grep -q "^eventhub --home $T/home/.findaemon/eventhub tokens create datafeeder-publish --scopes publish --source datafeeder --ttl 30d --file $T/home/.findaemon/datafeeder/secrets/eventhub-publish.token" "$LOG" && grep -q "^eventhub --home $T/home/.findaemon/eventhub tokens create newsfeeder-publish --scopes publish --source newsfeeder --ttl 30d --file $T/home/.findaemon/newsfeeder/secrets/eventhub-publish.token" "$LOG"'
check "EventHub never gets the shared token name, and without --register-mcp no MCP flag and no mcp token" \
  '! grep "^setup.sh .*/eventhub " "$LOG" | grep -q -- "register-mcp\|agents" && ! grep -q "tokens create mcp" "$LOG" && ! grep -q -- "--no-mcp" "$LOG"'
check "no token value is ever printed" '! grep -q "eh_[0-9a-f]\{8\}" "$T/out"'
check "trading is initialised and gets its price token" \
  'grep -q "^trading init --instance paper" "$LOG" && grep -q "^trading data tokens create trading --ttl 30d --file $T/home/.trading/secrets/datafeeder.token" "$LOG"'
check "doctor runs last" '[ "$(tail -n1 "$LOG")" = "trading doctor" ]'
check "sqlite run does not ask for the postgres extra" '! grep -q "with-postgres" "$LOG"'

# 3. a second run keeps what exists
HOME_KEEP=1 run --yes; rc=$?
check "re-run succeeds" '[ $rc -eq 0 ]'
check "re-run keeps the clones" '[ "$(grep -c "already at" "$T/out")" -eq 5 ]'

# 3a. a step that is already installed and configured is skipped (install.steps; DataFeeder, NewsFeeder, EventHub here)
FDH="$T/home/.findaemon"
check "the earlier run recorded its finished steps in install.steps" 'grep -q "^datafeeder " "$FDH/install.steps" && grep -q "^newsfeeder " "$FDH/install.steps" && grep -q "^eventhub " "$FDH/install.steps"'
# what the real component setups leave behind (the stubs only log): their token files
mkdir -p "$FDH/datafeeder/secrets" "$FDH/newsfeeder/secrets" "$FDH/eventhub/secrets"
for f in datafeeder/secrets/agents.token newsfeeder/secrets/agents.token eventhub/secrets/eventhub.token datafeeder/secrets/eventhub-publish.token newsfeeder/secrets/eventhub-publish.token; do : > "$FDH/$f"; done
HOME_KEEP=1 run --yes; rc=$?
check "re-run: those three steps are skipped (said so, their setup.sh not run), and the others still run" \
  '[ $rc -eq 0 ] && grep -Eq "datafeeder: already installed and configured: skipped \((not running|running on [0-9]+)" "$T/out" && grep -q "eventhub: already installed and configured: skipped" "$T/out" && ! grep -q "^setup.sh .*--home $FDH/datafeeder " "$LOG" && ! grep -q "^setup.sh .*--home $FDH/newsfeeder " "$LOG" && ! grep -q "^setup.sh .*--home $FDH/eventhub " "$LOG" && grep -q "^setup.sh .*--home $T/home/.analysts" "$LOG"'
printf '#!/bin/sh\n[ "$1" = --help ] && exit 1\necho "newsfeeder $*" >> "$LOG"\n' > "$T/home/FinnancialDaemon/NewsFeeder/.venv/bin/newsfeeder"   # a program that no longer runs (its --help fails)
HOME_KEEP=1 run --yes; rc=$?
check "a program that no longer runs: that step is done again, the others stay skipped" '[ $rc -eq 0 ] && grep -q "^setup.sh .*--home $FDH/newsfeeder " "$LOG" && ! grep -q "^setup.sh .*--home $FDH/datafeeder " "$LOG"'
printf '#!/bin/sh\necho "newsfeeder $*" >> "$LOG"\n' > "$T/home/FinnancialDaemon/NewsFeeder/.venv/bin/newsfeeder"; chmod +x "$T/home/FinnancialDaemon/NewsFeeder/.venv/bin/newsfeeder"
grep -v "^datafeeder " "$FDH/install.steps" > "$T/steps.new"; cat "$T/steps.new" > "$FDH/install.steps"
HOME_KEEP=1 run --yes; rc=$?
check "removing a line from install.steps redoes exactly that step" '[ $rc -eq 0 ] && grep -q "^setup.sh .*--home $FDH/datafeeder " "$LOG" && ! grep -q "^setup.sh .*--home $FDH/eventhub " "$LOG" && grep -q "^datafeeder " "$FDH/install.steps"'
HOME_KEEP=1 run --yes --dry-run; rc=$?
check "the dry run says which steps would be skipped and changes nothing (only the read-only --help of each program is run)" '[ $rc -eq 0 ] && grep -q "datafeeder: already installed and configured: would be skipped" "$T/out" && ! grep -qv -- "--help$" "$LOG"'
HOME_KEEP=1 run --yes --start; rc=$?
check "--start never skips: a requested start must happen" '! grep -q "already installed and configured" "$T/out"'
# leave the shared home as the later sections expect it: no step records, none of the token files made by hand above
rm -f "$FDH/install.steps" "$T/home/.analysts/install.steps" "$FDH/datafeeder/secrets/agents.token" "$FDH/newsfeeder/secrets/agents.token" "$FDH/eventhub/secrets/eventhub.token" "$FDH/datafeeder/secrets/eventhub-publish.token" "$FDH/newsfeeder/secrets/eventhub-publish.token"

# 3b. existing publish token files are never recreated (the consumer token file is EventHub's own setup.sh's business)
mkdir -p "$T/home/.findaemon/datafeeder/secrets" "$T/home/.findaemon/eventhub/secrets"
: > "$T/home/.findaemon/datafeeder/secrets/eventhub-publish.token"; : > "$T/home/.findaemon/eventhub/secrets/eventhub.token"
HOME_KEEP=1 run --yes; rc=$?
check "existing publish and consumer token files are kept" \
  '[ $rc -eq 0 ] && ! grep -q "tokens create datafeeder-publish" "$LOG" && grep -q "tokens create newsfeeder-publish" "$LOG"'

# 3c. --skip eventhub, and skipping a feeder drops its publish token
run --yes --skip eventhub; rc=$?
check "--skip eventhub skips EventHub and every token for it" '[ $rc -eq 0 ] && ! grep -q "eventhub" "$LOG" && [ ! -e "$T/home/FinnancialDaemon/EventHub" ]'
run --yes --skip newsfeeder; rc=$?
check "skipping NewsFeeder drops its publish token only" '! grep -q "newsfeeder-publish" "$LOG" && grep -q "datafeeder-publish" "$LOG"'
run --yes --skip trading; rc=$?
check "skipping trading drops the consumer token only" '! grep -q "/eventhub/secrets/eventhub.token" "$LOG" && grep -q "publish --source datafeeder" "$LOG"'
run --yes --dry-run --skip trading; rc=$?
check "dry run shows EventHub and the hub port, runs nothing" '[ $rc -eq 0 ] && grep -q "EventHub" "$T/out" && grep -q 8704 "$T/out" && [ ! -s "$LOG" ]'

# 3d. --register-mcp: the read-only mcp token is created first, then EventHub's own setup registers; trading's token is not reused
EHH="$T/home/.findaemon/eventhub"
run --yes --register-mcp --skip trading; rc=$?
check "register-mcp: EventHub setup gets --register-mcp-run, like the feeders" \
  '[ $rc -eq 0 ] && grep "^setup.sh .*/eventhub " "$LOG" | grep -q -- "--register-mcp-run$" && [ "$(grep -c -- "--register-mcp-run" "$LOG")" -eq 4 ]'
check "register-mcp: a read-only mcp token is created at secrets/mcp.token" \
  'grep -q "^eventhub --home $EHH tokens create mcp --scopes read --ttl 30d --file $EHH/secrets/mcp.token$" "$LOG"'
check "register-mcp: the mcp token is created BEFORE EventHub's setup.sh runs" \
  '[ "$(grep -n "tokens create mcp" "$LOG" | cut -d: -f1)" -lt "$(grep -n "^setup.sh .*/eventhub " "$LOG" | cut -d: -f1)" ]'
run --yes --register-mcp; rc=$?
check "register-mcp: trading's consumer token file is never reused as the mcp token" \
  '[ $rc -eq 0 ] && ! grep -q "tokens create mcp .*eventhub.token" "$LOG" && ! grep -q "^eventhub .*tokens create trading" "$LOG"'
check "register-mcp: no token value in the output" '! grep -q "eh_[0-9a-f]\{8\}" "$T/out"'
mkdir -p "$EHH/secrets"; : > "$EHH/secrets/mcp.token"
HOME_KEEP=1 run --yes --register-mcp; rc=$?
check "register-mcp: an existing mcp token file is kept" '[ $rc -eq 0 ] && ! grep -q "tokens create mcp" "$LOG" && grep -q "already exists" "$T/out" && grep "^setup.sh .*/eventhub " "$LOG" | grep -q -- "--register-mcp-run"'
run --yes --register-mcp --skip eventhub; rc=$?
check "register-mcp with EventHub skipped: no mcp token, EventHub untouched" '[ $rc -eq 0 ] && ! grep -q "tokens create mcp" "$LOG" && ! grep -q "/eventhub " "$LOG"'
run --yes --dry-run --register-mcp --skip trading; rc=$?
check "dry run with --register-mcp shows the mcp token step and the flag, runs nothing" \
  '[ $rc -eq 0 ] && grep -q "tokens create mcp --scopes read --ttl 30d --file $EHH/secrets/mcp.token" "$T/out" && grep -q -- "--register-mcp-run" "$T/out" && [ ! -s "$LOG" ]'

# 3e. Analysts, the fifth project: tokens made at the owning services' CLIs with the least scopes
ANH="$T/home/.analysts"; FDH="$T/home/.findaemon"
run --yes --skip trading; rc=$?
check "Analysts is cloned and installed, then set up with its own home (non-interactive)" \
  '[ $rc -eq 0 ] && grep -q "^setup.sh --non-interactive --home $ANH$" "$LOG"'
check "Analysts set up AFTER EventHub and the feeders (its tokens need their services)" \
  '[ "$(grep -n "^setup.sh .*/\.analysts$" "$LOG" | cut -d: -f1)" -gt "$(grep -n "^setup.sh .*/eventhub\( \|$\)" "$LOG" | cut -d: -f1)" ]'
check "Analysts read tokens come from the feeders' own CLIs, with each service's default read scope (NewsFeeder's is read:untrusted, the only one its routes accept), under the names the Analysts docs use" \
  'grep -q "^datafeeder --home $FDH/datafeeder tokens create analysts --ttl 30d --file $ANH/secrets/datafeeder.token$" "$LOG" && grep -q "^newsfeeder --home $FDH/newsfeeder tokens create analysts --ttl 30d --file $ANH/secrets/newsfeeder.token$" "$LOG"'
check "EventHub: a READ-ONLY token for the MCP tools and a separate read,ack token for the waker (agents never hold ack)" \
  'grep -q "^eventhub --home $FDH/eventhub tokens create analysts --scopes read --ttl 30d --file $ANH/secrets/eventhub.token$" "$LOG" && grep -q "^eventhub --home $FDH/eventhub tokens create waker --scopes read,ack --ttl 30d --file $ANH/secrets/waker.token$" "$LOG" && ! grep -q "scopes read,ack --file $ANH/secrets/eventhub.token" "$LOG"'
check "EventHub: the publish token (source manual) that 'analysts idea submit|request' reads; without it \"any ideas?\" fails on a fresh install" \
  'grep -q "^eventhub --home $FDH/eventhub tokens create eventhub-manual --scopes publish --source manual --ttl 30d --file $ANH/secrets/eventhub-manual.token$" "$LOG"'
check "SQLite storage: the Registrar (PostgreSQL only) is skipped with the reason, nothing cloned or run" '! grep -qi registrar "$LOG" && [ ! -e "$T/home/FinnancialDaemon/Registrar" ] && grep -q "Registrar *skipped: needs PostgreSQL" "$T/out"'
check "no token value in the output (Analysts run)" '! grep -q "eh_[0-9a-f]\{8\}\|df_[0-9a-f]\{8\}\|nf_[0-9a-f]\{8\}" "$T/out"'
run --yes --skip analysts --skip trading; rc=$?
check "--skip analysts: no clone, no setup, no Analysts tokens" '[ $rc -eq 0 ] && [ ! -e "$T/home/FinnancialDaemon/Analysts" ] && ! grep -q "analysts" "$LOG"'
run --yes --skip eventhub --skip trading; rc=$?
check "EventHub skipped: Analysts gets feeder tokens but no EventHub tokens" '[ $rc -eq 0 ] && grep -q "tokens create analysts --ttl 30d --file $ANH/secrets/datafeeder.token" "$LOG" && ! grep -q "waker" "$LOG" && ! grep -q "eventhub-manual" "$LOG"'
mkdir -p "$ANH/secrets"; : > "$ANH/secrets/waker.token"
HOME_KEEP=1 run --yes --skip trading; rc=$?
check "an existing waker.token is kept, the others still made" '[ $rc -eq 0 ] && ! grep -q "tokens create waker" "$LOG" && grep -q "tokens create analysts --scopes read --ttl 30d --file $ANH/secrets/eventhub.token" "$LOG"'
run --yes --dry-run --skip trading; rc=$?
check "dry run shows the Analysts steps and runs nothing" '[ $rc -eq 0 ] && grep -q "Analysts" "$T/out" && grep -q "tokens create waker --scopes read,ack" "$T/out" && [ ! -s "$LOG" ]'
run --yes --register-mcp --skip trading; rc=$?
check "register-mcp: Analysts gets --register-mcp-run on the non-server path" 'grep "^setup.sh .*/\.analysts " "$LOG" | grep -q -- "--register-mcp-run"'

# 4. PostgreSQL on an existing server
INFRA_PG_PASSWORD='p@ss:w/rd#1' run --yes --postgres existing --pg-host db.example --pg-port 5433 --pg-user fin --timescaledb --skip trading; rc=$?
check "postgres run succeeds" '[ $rc -eq 0 ]'
check "feeders are told to use postgres, create the database and the extension" \
  'grep -q -- "--backend postgres .*--pg-create-database --pg-timescaledb" "$LOG"'
check "NewsFeeder gets postgres but no timescale flag" \
  'grep "newsfeeder --token-name\|home .*newsfeeder .*--backend postgres" "$LOG" | grep -vq -- "--pg-timescaledb"'
check "feeders install the postgres extra, EventHub does not (SQLite only)" '[ "$(grep -c "install.sh --with-postgres" "$LOG")" -eq 2 ] && [ "$(grep -c "^install.sh $" "$LOG")" -eq 2 ] && ! grep "home .*/eventhub " "$LOG" | grep -q postgres'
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
env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" \
  TRADING_URL="$T/src/agentic_trading" bash "$SETUP" --token-ttl 30d --no-check < "$T/answers" > "$T/out" 2>&1; rc=$?
check "wizard (SQLite, custom token name) succeeds" '[ $rc -eq 0 ]'
check "wizard used the typed token name" 'grep -q -- "--token-name mytoken" "$LOG"'

# 7. NewsFeeder example sources chosen from its shipped list (NF_PICK = LIST:SECONDS, NF_ALLOW_SRC=1 also allows their hosts)
NF_PICK="sec_press,fed_monetary:900 bls_cpi:1800" NF_ALLOW_SRC=1 run --yes --contact me@example.com; rc=$?
check "example sources run succeeds" '[ $rc -eq 0 ]'
check "NewsFeeder gets each --enable-sources entry as typed" \
  'grep "^setup.sh .*newsfeeder" "$LOG" | grep -q -- "--enable-sources sec_press,fed_monetary:900 --enable-sources bls_cpi:1800"'
check "NewsFeeder gets --allow-source-domains when asked" 'grep "^setup.sh .*newsfeeder" "$LOG" | grep -q -- "--allow-source-domains"'
check "DataFeeder gets no source flags" '! grep "^setup.sh .*datafeeder" "$LOG" | grep -q -- "--enable-sources\|--allow-source-domains"'
NF_PICK="all:900" run --yes --contact me@example.com; rc=$?
check "example sources without the allow flag allow no host" '! grep "^setup.sh .*newsfeeder" "$LOG" | grep -q -- "--allow-source-domains"'
run --yes --contact me@example.com; rc=$?
check "no NF_PICK: no source flag at all (nothing is chosen for you)" '! grep "^setup.sh" "$LOG" | grep -q -- "--enable-sources\|--enable-source "'

# 7b. model menus (askmodels.sh): asked only at a terminal, only for a model flag that was not given; never with --yes or --dry-run
INFRA_PG_PASSWORD=x run --dry-run --postgres existing --pg-host db.example --pg-user fin --skip registrar --skip trading; rc=$?
check "dry run: the plan says the Analyst and Counsel models would be asked from numbered menus, and nothing is run" \
  '[ $rc -eq 0 ] && grep -q "would ask which model the Analyst (claude) and the Counsel (agy) use" "$T/out" && ! grep -q "askmodels" "$LOG"'
INFRA_PG_PASSWORD=x run --yes --postgres existing --pg-host db.example --pg-user fin --skip registrar --skip trading; rc=$?
check "--yes: the models are not asked and the output says how to give them" 'grep -q -- "--yes: not asked; pass --analyst-model / --counsel-model" "$T/out"'
INFRA_PG_PASSWORD=x run --dry-run --analyst-model a-model --counsel-model c-model --postgres existing --pg-host db.example --pg-user fin --skip registrar --skip trading; rc=$?
check "both model flags given: the menus are not offered at all" '[ $rc -eq 0 ] && ! grep -q "would ask which model" "$T/out"'
INFRA_PG_PASSWORD=x run --dry-run --analyst-model a-model --postgres existing --pg-host db.example --pg-user fin --skip registrar --skip trading; rc=$?
check "one model flag given: the other is still offered" '[ $rc -eq 0 ] && grep -q "would ask which model" "$T/out"'

# 8. Registrar, the sixth project: PostgreSQL only; five roles by its DBA script with hidden password prompts; db.env (four DSNs), release.env (one), test.env (five), mode 600;
#    migrate as owner, then doctor; a DataFeeder token made by DataFeeder's own CLI; no daemon
RGH="$T/home/.registrar"
INFRA_PG_PASSWORD='p@ss:w/rd#1' run --yes --dry-run --postgres existing --pg-host db.example --pg-user fin --pg-db-registrar regdb --pg-admin-user dba --skip trading; rc=$?
check "dry run with PostgreSQL shows every Registrar step and runs nothing" \
  '[ $rc -eq 0 ] && [ ! -s "$LOG" ] && [ ! -e "$T/home/FinnancialDaemon" ] && grep -q "^== Registrar" "$T/out" && grep -q "git clone .*Registrar" "$T/out" && grep -q -- "-m venv .*Registrar/.venv" "$T/out" && grep -q "pip install --quiet -e .*Registrar" "$T/out" && grep -q "psql .* -U dba .*-v dbname=regdb -v set_password=1 -f .*Registrar/scripts/create_pg_role.sql" "$T/out" && grep -q "psql .*-v dbname=regdb_test -f " "$T/out" && grep -q "registrar migrate" "$T/out" && grep -q "registrar doctor" "$T/out" && grep -q "tokens create registrar --ttl 30d --file $RGH/secrets/datafeeder.token" "$T/out"'
check "dry run: migrate comes before doctor, and the token after both; no unit, start or waker is planned for the Registrar" \
  '[ "$(grep -n "registrar migrate" "$T/out" | head -n1 | cut -d: -f1)" -lt "$(grep -n "registrar doctor" "$T/out" | head -n1 | cut -d: -f1)" ] && [ "$(grep -n "registrar doctor" "$T/out" | head -n1 | cut -d: -f1)" -lt "$(grep -n "tokens create registrar" "$T/out" | head -n1 | cut -d: -f1)" ] && ! grep -i "^+ .*registrar" "$T/out" | grep -qi "systemctl\|--start\|waker"'
check "dry run: the plan names the database and says no daemon, and no password or DSN is printed" \
  'grep -q "Registrar .*regdb + regdb_test" "$T/out" && grep -q "no daemon" "$T/out" && ! grep -q "p@ss\|p%40ss\|w/rd" "$T/out" && ! grep -q "postgresql://" "$T/out"'
INFRA_PG_PASSWORD=x run --yes --dry-run --postgres existing --pg-host db.example --pg-user fin --skip registrar --skip trading; rc=$?
check "--skip registrar: no Registrar step in the plan" '[ $rc -eq 0 ] && ! grep -q "git clone .*Registrar" "$T/out" && grep -q "Registrar *skipped" "$T/out"'
INFRA_PG_PASSWORD=x run --yes --postgres existing --pg-host db.example --pg-user fin --skip trading; rc=$?
check "a real --yes run cannot type the five passwords: the Registrar is skipped with that reason, the rest runs" \
  '[ $rc -eq 0 ] && grep -q "Registrar *skipped: its five roles ask for passwords" "$T/out" && ! grep -qi registrar "$LOG" && [ ! -e "$T/home/FinnancialDaemon/Registrar" ]'
INFRA_PG_PASSWORD=x run --yes --postgres existing --pg-host db.example --pg-user fin --pg-admin-user 'x;y' --dry-run; rc=$?
check "an unsafe --pg-admin-user is refused" '[ $rc -ne 0 ] && grep -q "lowercase letters" "$T/out"'
INFRA_PG_PASSWORD=x run --yes --postgres existing --pg-host db.example --pg-user fin --pg-db-registrar 'a;b' --dry-run; rc=$?
check "an unsafe --pg-db-registrar is refused" '[ $rc -ne 0 ] && grep -q "lowercase letters" "$T/out"'
run --yes --skip bogus; rc=$?
check "--skip lists registrar among the valid parts" '[ $rc -ne 0 ] && grep -q "registrar" "$T/out"'

# a real run through the wizard path (stdin answers): a stub psql stands in for the server; five hidden passwords come from stdin
mkdir -p "$T/stubs"
cat > "$T/stubs/psql" <<'E'
#!/bin/sh
echo "psql $* [PGUSER=$PGUSER PGDATABASE=$PGDATABASE PGPASSWORD=${PGPASSWORD:+set}]" >> "$LOG"
exit 0
E
chmod +x "$T/stubs/psql"
printf '\n\n\n\n\n\n\n\n\nn\ny\nPW-owner-Zq1\nPW-app-Zq2\nPW-ro-Zq3\nPW-pred-Zq4\nPW-rel-Zq5\n' > "$T/answers2"
rm -rf "${T:?}/home"; mkdir -p "$T/home"; : > "$LOG"
env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$T/stubs:$PATH" HOME="$T/home" LOG="$LOG" INFRA_PG_PASSWORD='p@ss:w/rd#1' \
  DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" --token-ttl 30d --no-check --postgres existing --pg-host localhost --pg-port 5432 --pg-user fin --timescaledb --contact me@example.com --start --register-mcp --skip trading < "$T/answers2" > "$T/out" 2>&1; rc=$?
check "wizard run with PostgreSQL succeeds and clones the Registrar" '[ $rc -eq 0 ] && [ -d "$T/home/FinnancialDaemon/Registrar/.git" ]'
check "Registrar: the stub venv is kept, editable install, DBA script run twice (database and _test) as the superuser, passwords asked only for the first" \
  'grep -q "^pip install --quiet -e $T/home/FinnancialDaemon/Registrar$" "$LOG" && [ "$(grep -c "^psql .*-d postgres .*create_pg_role.sql" "$LOG")" -eq 2 ] && grep -q "^psql .*-v dbname=registrar -v set_password=1 -f " "$LOG" && grep -q "^psql .*-v dbname=registrar_test -f " "$LOG" && ! grep "dbname=registrar_test" "$LOG" | grep -q set_password'
check "Registrar: db.env holds the four DSN names, mode 600, database registrar, each role's own user" \
  '[ "$(stat -c %a "$RGH/secrets/db.env" 2>/dev/null || stat -f %Lp "$RGH/secrets/db.env")" = 600 ] && grep -q "^REGISTRAR_OWNER_DSN=postgresql://registrar_owner:.*@localhost:5432/registrar$" "$RGH/secrets/db.env" && grep -q "^REGISTRAR_DSN=postgresql://registrar_app:" "$RGH/secrets/db.env" && grep -q "^REGISTRAR_RO_DSN=postgresql://registrar_ro:" "$RGH/secrets/db.env" && grep -q "^REGISTRAR_PREDICTOR_DSN=postgresql://predictor_app:" "$RGH/secrets/db.env" && [ "$(wc -l < "$RGH/secrets/db.env" | tr -d " ")" -eq 4 ]'
check "Registrar: test.env has REGISTRAR_TEST_{OWNER,APP,RO,PREDICTOR,RELEASE}_DSN on registrar_test, mode 600" \
  '[ "$(stat -c %a "$RGH/secrets/test.env" 2>/dev/null || stat -f %Lp "$RGH/secrets/test.env")" = 600 ] && for k in OWNER APP RO PREDICTOR RELEASE; do grep -q "^REGISTRAR_TEST_${k}_DSN=postgresql://.*/registrar_test$" "$RGH/secrets/test.env" || exit 1; done'
check "Registrar: release.env holds REGISTRAR_RELEASE_DSN alone (registrar_release, its own password), mode 600; db.env has no release DSN" \
  '[ "$(stat -c %a "$RGH/secrets/release.env" 2>/dev/null || stat -f %Lp "$RGH/secrets/release.env")" = 600 ] && [ "$(wc -l < "$RGH/secrets/release.env" | tr -d " ")" -eq 1 ] && grep -q "^REGISTRAR_RELEASE_DSN=postgresql://registrar_release:PW-rel-Zq5@localhost:5432/registrar$" "$RGH/secrets/release.env" && ! grep -qi release "$RGH/secrets/db.env"'
check "Registrar: each password is the one typed for that role" 'grep -q "registrar_owner:PW-owner-Zq1@" "$RGH/secrets/db.env" && grep -q "registrar_app:PW-app-Zq2@" "$RGH/secrets/db.env" && grep -q "registrar_ro:PW-ro-Zq3@" "$RGH/secrets/db.env" && grep -q "predictor_app:PW-pred-Zq4@" "$RGH/secrets/db.env"'
check "Registrar: migrate then doctor run with REGISTRAR_HOME set, then DataFeeder's own CLI makes the token (default read scope); all after the roles" \
  'grep -q "^registrar migrate home=$RGH$" "$LOG" && grep -q "^registrar doctor home=$RGH$" "$LOG" && grep -q "^datafeeder --home $T/home/.findaemon/datafeeder --instance paper tokens create registrar --ttl 30d --file $RGH/secrets/datafeeder.token$" "$LOG" && [ "$(grep -n "^psql .*create_pg_role" "$LOG" | tail -n1 | cut -d: -f1)" -lt "$(grep -n "^registrar migrate" "$LOG" | cut -d: -f1)" ] && [ "$(grep -n "^registrar doctor" "$LOG" | cut -d: -f1)" -lt "$(grep -n "tokens create registrar" "$LOG" | cut -d: -f1)" ]'
check "Registrar: no start, no daemon, no MCP flag; the feeders keep their --start" '! grep "^registrar \|^pip " "$LOG" | grep -q -- "--start\|register-mcp\|waker" && grep -q "setup.sh .*datafeeder .*--start" "$LOG"'
check "Registrar: no password, DSN or token value in the output or the log (the typed passwords reached only the mode-600 files)" \
  '! grep -q "PW-owner\|PW-app\|PW-ro\|PW-pred\|PW-rel\|Zq[1-5]\|p@ss\|w/rd" "$T/out" "$LOG" && ! grep -q "postgresql://" "$T/out" "$LOG"'
check "Registrar: the psql stub got the password only through the environment (PGPASSWORD set, never in argv)" 'grep "^psql .*select 1" "$LOG" | grep -q "PGPASSWORD=set" && ! grep "^psql" "$LOG" | grep -q "Zq"'
check "Registrar: the final summary names the token and db.env paths and says the Registrar reads that token path by default (no DATAFEEDER_TOKEN_FILE export), never a value" \
  'grep -q "$RGH/secrets/datafeeder.token" "$T/out" && grep -q "$RGH/secrets/db.env" "$T/out" && ! grep -q "DATAFEEDER_TOKEN_FILE" "$T/out" && grep -q "uses that path by default" "$T/out"'
# second run: db.env exists, nothing is asked or rewritten
: > "$LOG"
env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$T/stubs:$PATH" HOME="$T/home" LOG="$LOG" INFRA_PG_PASSWORD='p@ss:w/rd#1' \
  DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" --token-ttl 30d --no-check --postgres existing --pg-host localhost --pg-port 5432 --pg-user fin --timescaledb --contact me@example.com --register-mcp --skip trading < <(printf '\n\n\n\n\n\n\n\n\nn\ny\n') > "$T/out" 2>&1; rc=$?
check "re-run: existing db.env and release.env are kept (no roles touched, no password asked), migrate still runs (idempotent)" \
  '[ $rc -eq 0 ] && grep -q "db.env and release.env already exist (kept" "$T/out" && ! grep -q "^psql .*create_pg_role" "$LOG" && grep -q "^registrar migrate" "$LOG" && [ "$(wc -l < "$RGH/secrets/db.env" | tr -d " ")" -eq 4 ]'


# 9. one instance for every feeder call; your tickers with ~9 years of history (cboe), the Registrar's EXAMPLE politics, the first run,
#    --operate (bin/finndaemon start all) and the final operational check. The stubs below keep state in files, like the real CLIs.
export DF_STATE="$T/dfstate" RG_STATE="$T/rgstate"; mkdir -p "$DF_STATE" "$RG_STATE"
cat > "$T/src/DataFeeder/.venv/bin/datafeeder" <<'E'
#!/bin/sh
echo "datafeeder $*" >> "$LOG"
while [ $# -gt 0 ]; do case "$1" in --home|--instance|--port) shift 2 ;; *) break ;; esac; done
case "$1" in
  symbols) cat "$DF_STATE/symbols" 2>/dev/null ;;
  status) if [ -e "$DF_STATE/running" ]; then echo "daemon: running (pid 1, port 8703)"; else echo "daemon: not running (datafeeder start)"; fi ;;
  stop) rm -f "$DF_STATE/running" ;;
  start) touch "$DF_STATE/running" ;;
  watch) [ "$2" = list ] && cat "$DF_STATE/watch" 2>/dev/null ;;
esac
exit 0
E
cat > "$T/src/Registrar/.venv/bin/registrar" <<'E'
#!/bin/sh
echo "registrar $* home=$REGISTRAR_HOME" >> "$LOG"
case "$1 $2" in
  "rules show") if [ -e "$RG_STATE/shown" ]; then cat "$RG_STATE/shown"; elif [ -e "$RG_STATE/rules" ]; then echo "version 1 (2026-11-18 10:00Z) EXAMPLE"; else echo "no rules yet: x"; fi ;;
  "rules add") touch "$RG_STATE/rules"; echo "rules version 1 added" ;;
  "gate show") if [ -e "$RG_STATE/gate" ]; then echo "gate 1 (2026-11-18 10:00Z) hash abc ok: reason"; else echo "no gate yet: x"; fi ;;
  "gate set") touch "$RG_STATE/gate"; echo "gate 1 recorded" ;;
esac
exit 0
E
printf '#!/bin/sh\necho "predictor $* home=$REGISTRAR_HOME url=$DATAFEEDER_URL" >> "$LOG"\n' > "$T/src/Registrar/.venv/bin/predictor"
mkdir -p "$T/src/Registrar/examples"; echo '{"_note": "EXAMPLE"}' > "$T/src/Registrar/examples/predictor_inputs_example.json"; echo '{"criteria": []}' > "$T/src/Registrar/examples/gate_example.json"
chmod +x "$T/src/Registrar/.venv/bin/"* "$T/src/DataFeeder/.venv/bin/datafeeder"
for r in Registrar DataFeeder; do git -C "$T/src/$r" add -A; git -C "$T/src/$r" -c user.email=t@t -c user.name=t commit -qm stubs; done
LONG="$(python3 -c 'import datetime; print(datetime.date.today() - datetime.timedelta(days=3290))')"
SHORT="$(python3 -c 'import datetime; print(datetime.date.today() - datetime.timedelta(days=400))')"
sym_line() { printf '%-8s %6s bars  %s .. %s  quote -\n' "$1" 2000 "$2" 2026-11-17; }
{ sym_line AAPL "$SHORT"; sym_line MSFT "$LONG"; sym_line SPY "$LONG"; sym_line ES:FUT:2026-12 "$LONG"; } > "$DF_STATE/symbols"
mkdir -p "$T/curlstub"; cat > "$T/curlstub/curl" <<'E'
#!/bin/sh
for a in "$@"; do case "$a" in http://127.0.0.1:*) url="$a" ;; esac; done
p="${url#http://127.0.0.1:}"; p="${p%%/*}"
case " $UP " in *" $p "*) echo '{"status": "ready"}' ;; *) exit 7 ;; esac
E
chmod +x "$T/curlstub/curl"; ORIG_PATH="$PATH"
dfl() { grep "^datafeeder " "$LOG"; }
lineno() { grep -n -- "$1" "$LOG" | head -n1 | cut -d: -f1; }

# 9a. instance: the trading instance (paper) is the default for every feeder call, token and daemon; --feeder-instance default restores the programs' own
RUN_EXTRA="--no-check" run --yes --skip trading; rc=$?
check "feeders: setup.sh, every token CLI call and EventHub get --instance paper (the instance bin/trading start serves)" \
  '[ $rc -eq 0 ] && grep -q "^setup.sh --non-interactive --home $T/home/.findaemon/datafeeder --instance paper " "$LOG" && grep -q "^setup.sh --non-interactive --home $T/home/.findaemon/newsfeeder --instance paper " "$LOG" && grep -q "^setup.sh --non-interactive --home $T/home/.findaemon/eventhub --instance paper" "$LOG" && [ -n "$(dfl)" ] && ! dfl | grep -v -- "--instance paper" | grep -q . && ! grep "^eventhub \|^newsfeeder " "$LOG" | grep -v -- "--instance paper" | grep -q .'
RUN_EXTRA="--no-check --feeder-instance default" run --yes --skip trading; rc=$?
check "--feeder-instance default: no --instance anywhere (the programs' own default)" '[ $rc -eq 0 ] && ! grep -q -- "--instance" "$LOG"'
RUN_EXTRA="--no-check --feeder-instance live" run --yes --skip trading; rc=$?
check "--feeder-instance NAME is used everywhere, and a bad name is refused" '[ $rc -eq 0 ] && ! dfl | grep -v -- "--instance live" | grep -q . && ! RUN_EXTRA="--feeder-instance Bad_Name" run --yes --dry-run'

# 9b. history: domain, provider with backfill, THEN collect once, then stop / backfill / start; only the short symbol is backfilled
touch "$DF_STATE/running"
RUN_EXTRA="--no-check" run --yes --skip trading --symbols "aapl, msft"; rc=$?
check "history: allow domain < enable provider (86400, 3300 days) < watch < collect once < stop < collect backfill < start" \
  '[ $rc -eq 0 ] && a=$(lineno "domains allow cdn-api.cboe.com") && b=$(lineno "providers enable cboe --interval 86400 --backfill-days 3300") && c=$(lineno "watch add AAPL MSFT") && d=$(lineno "collect once") && e=$(lineno " stop") && f=$(lineno "collect backfill") && g=$(lineno " start") && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && [ "$c" -lt "$d" ] && [ "$d" -lt "$e" ] && [ "$e" -lt "$f" ] && [ "$f" -lt "$g" ]'
check "history: backfill names the cboe provider, the window, and only the symbol whose history is short (never MSFT, whose history is long enough)" \
  'grep -q "collect backfill --days 3300 --provider cboe AAPL$" "$LOG" && ! grep "collect backfill" "$LOG" | grep -q MSFT'
check "history: every datafeeder call carries the same --instance paper; the daemon is running again at the end; the Yahoo adapter is never enabled" \
  '! dfl | grep -v -- "--instance paper" | grep -q . && [ -e "$DF_STATE/running" ] && ! grep -qi yahoo "$LOG"'
check "history: DataFeeder setup.sh did not start the daemon itself (the provider must exist before the first collect)" '! grep "^setup.sh .*/datafeeder " "$LOG" | grep -q -- "--start"'
check "history: no benchmark without the Registrar, no secret in the output" '! grep -q "watch add .*SPY" "$LOG" && ! grep -q "df_[0-9a-f]\{8\}" "$T/out"'
# nothing short and a stopped daemon: no stop, no backfill, no start
{ sym_line AAPL "$LONG"; sym_line MSFT "$LONG"; } > "$DF_STATE/symbols"; rm -f "$DF_STATE/running"
RUN_EXTRA="--no-check" run --yes --skip trading --symbols aapl,msft; rc=$?
check "history: every symbol long enough: no backfill, no stop, no start (a stopped daemon stays stopped without --start)" \
  '[ $rc -eq 0 ] && ! grep -q "collect backfill\| stop$\| start$" "$LOG" && grep -q "collect once" "$LOG" && [ ! -e "$DF_STATE/running" ]'
{ sym_line AAPL "$SHORT"; sym_line MSFT "$LONG"; sym_line SPY "$LONG"; sym_line ES:FUT:2026-12 "$LONG"; } > "$DF_STATE/symbols"
RUN_EXTRA="--no-check" run --yes --dry-run --symbols aapl --history-days 2000; rc=$?
check "history dry run: the plan and the commands are shown (window from --history-days), nothing runs" \
  '[ $rc -eq 0 ] && [ ! -s "$LOG" ] && grep -q "providers enable cboe --interval 86400 --backfill-days 2000" "$T/out" && grep -q "domains allow cdn-api.cboe.com" "$T/out" && grep -q "DataFeeder history: AAPL" "$T/out"'
RUN_EXTRA="--no-check" run --yes --symbols aapl --skip datafeeder --skip trading; rc=$?
check "--symbols with DataFeeder skipped is ignored with a note" '[ $rc -eq 0 ] && grep -q "symbols ignored" "$T/out" && ! grep -q "cboe" "$LOG"'
check "bad ticker / window refused" '! RUN_EXTRA="" run --yes --dry-run --symbols "a;b" && ! RUN_EXTRA="" run --yes --dry-run --symbols aapl --history-days ten'

# 9c. the Registrar's real run: PostgreSQL, hidden passwords from stdin as in section 8
runpg() {  # runpg ARGS...  (RUNPG_KEEP=1 keeps the home; UP lists the ports the curl stub reports ready)
  [ "${RUNPG_KEEP:-0}" = 1 ] || { rm -rf "${T:?}/home"; mkdir -p "$T/home"; }; : > "$LOG"
  local starts='n\n'; case " $* " in *" --start "*|*" --operate "*) starts="" ;; esac   # the "start the daemons?" question is asked unless given
  PATH="$T/curlstub:$T/stubs:$ORIG_PATH" env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" UP="${UP:-}" INFRA_PG_PASSWORD='p@ss:w/rd#1' \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" --token-ttl 30d --postgres existing --pg-host localhost --pg-port 5432 --pg-user fin --timescaledb --contact me@example.com --register-mcp "$@" < <(printf '\n\n\n\n\n\n\n\n\nn\n%by\nPW-owner-Zq1\nPW-app-Zq2\nPW-ro-Zq3\nPW-pred-Zq4\nPW-rel-Zq5\n' "$starts") > "$T/out" 2>&1
}
CFG="$RGH/config"; rm -rf "${RG_STATE:?}"/*
runpg --no-check --skip trading --feeder-instance paper --symbols aapl,msft; rc=$?
check "without --registrar-seed-examples nothing of the Registrar's politics is stored: no config dir, no rules add, no gate set" \
  '[ $rc -eq 0 ] && [ ! -e "$CFG" ] && ! grep -q "rules add\|gate set" "$LOG" && [ ! -e "$RG_STATE/rules" ] && [ ! -e "$RG_STATE/gate" ]'
check "the benchmark SPY is watched with the tickers when the Registrar is installed" 'grep -q "watch add AAPL MSFT SPY" "$LOG"'
runpg --no-check --skip trading --feeder-instance paper --symbols aapl,msft --registrar-seed-examples; rc=$?
check "seeds: universe.txt = what DataFeeder holds minus the benchmark (no SPY, no futures contract), generated from datafeeder symbols" \
  '[ $rc -eq 0 ] && grep -qx "AAPL" "$CFG/universe.txt" && grep -qx "MSFT" "$CFG/universe.txt" && ! grep -v "^#" "$CFG/universe.txt" | grep -q "SPY\|FUT" && head -n1 "$CFG/universe.txt" | grep -q "EXAMPLE"'
check "seeds: predictor.json is a copy of the Registrar's example, rules.json holds the user's example values" \
  'cmp -s "$CFG/predictor.json" "$T/home/FinnancialDaemon/Registrar/examples/predictor_inputs_example.json" && python3 -c "
import json,sys
d=json.load(open(sys.argv[1]))
assert d=={\"slippage_bps\":5,\"commission_per_order\":0,\"notional\":1000,\"track_sessions\":[1,5,20,60],\"adjustment\":\"as_traded\",\"min_sample\":30,\"provenance_required\":{\"analyst\":[],\"user\":[],\"earnings_filter\":[]}}, d" "$CFG/rules.json"'
check "seeds: rules stored with registrar rules add --from, the gate with gate set --from examples/gate_example.json --reason, both AFTER migrate and labelled EXAMPLE" \
  'grep -q "^registrar rules add --from $CFG/rules.json --note EXAMPLE" "$LOG" && grep -q "^registrar gate set --from $T/home/FinnancialDaemon/Registrar/examples/gate_example.json --reason EXAMPLE" "$LOG" && [ "$(lineno "^registrar migrate")" -lt "$(lineno "^registrar rules add")" ] && [ "$(lineno "^registrar rules add")" -lt "$(lineno "^registrar gate set")" ]'
check "seeds: the plan says they are examples, not recommendations; no password or DSN printed" \
  'grep -q "EXAMPLE politics" "$T/out" && ! grep -q "PW-\|Zq[1-4]\|postgresql://" "$T/out" "$LOG"'
echo "my own universe" > "$CFG/universe.txt"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper --symbols aapl,msft --registrar-seed-examples; rc=$?
check "seeds are idempotent: an existing file or a recorded rules/gate row is never overwritten or added again" \
  '[ $rc -eq 0 ] && [ "$(cat "$CFG/universe.txt")" = "my own universe" ] && ! grep -q "rules add\|gate set" "$LOG" && grep -q "rules: a version already exists" "$T/out" && grep -q "gate: one is already recorded" "$T/out"'
rm -rf "${RG_STATE:?}"/*; rm -f "$CFG/rules.json"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper --registrar-seed-examples; rc=$?
check "seeds: an existing predictor.json is kept; with the rows absent they are added from the (re)written rules.json" \
  '[ $rc -eq 0 ] && grep -q "predictor.json already exists" "$T/out" && grep -q "^registrar rules add" "$LOG" && grep -q "^registrar gate set" "$LOG"'
# a rules.json kept from before the origin earnings_filter: `registrar rules add` would refuse it, so it is not run and the step is printed
rm -rf "${RG_STATE:?}"/*
TWO='{"slippage_bps":7,"commission_per_order":0,"notional":1000,"track_sessions":[1],"adjustment":"as_traded","provenance_required":{"analyst":[],"user":[]}}'
printf '%s\n' "$TWO" > "$CFG/rules.json"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper --registrar-seed-examples; rc=$?
check "seeds: a kept two-key rules.json is not given to rules add; it stays as it was and the manual step names the key, the file and the command" \
  '[ $rc -eq 0 ] && ! grep -q "^registrar rules add" "$LOG" && [ "$(cat "$CFG/rules.json")" = "$TWO" ] && grep "MANUAL STEP" "$T/out" | grep "earnings_filter" | grep "$CFG/rules.json" | grep -q "rules add --from" && grep -q "^registrar gate set" "$LOG"'
touch "$RG_STATE/rules"; printf 'version 1 (2026-11-18 10:00Z) mine\n  %s\n' "$TWO" > "$RG_STATE/shown"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper --registrar-seed-examples; rc=$?
check "seeds: a stored two-key rules version is kept and the manual step says to add the key from \`rules show\`" \
  '[ $rc -eq 0 ] && ! grep -q "^registrar rules add" "$LOG" && grep -q "rules: a version already exists" "$T/out" && grep "MANUAL STEP" "$T/out" | grep "earnings_filter" | grep -q "rules show"'
rm -rf "${RG_STATE:?}"/*; touch "$RG_STATE/rules"; rm -f "$CFG/rules.json"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper --registrar-seed-examples; rc=$?
check "seeds: no manual step when the rules already state all three origins" '[ $rc -eq 0 ] && ! grep -q "MANUAL STEP.*earnings_filter" "$T/out"'
# the same two-key check runs, read-only, on EVERY Registrar setup (no --registrar-seed-examples)
rm -rf "${RG_STATE:?}"/*; touch "$RG_STATE/rules"; printf 'version 1 (2026-11-18 10:00Z) mine\n  %s\n' "$TWO" > "$RG_STATE/shown"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper; rc=$?
check "rules check without seeds: a stored two-key version gets the manual step; nothing is stored" \
  '[ $rc -eq 0 ] && grep "MANUAL STEP" "$T/out" | grep "earnings_filter" | grep -q "rules show" && ! grep -q "rules add\|gate set" "$LOG"'
rm -rf "${RG_STATE:?}"/*; printf '%s\n' "$TWO" > "$CFG/rules.json"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper; rc=$?
check "rules check without seeds: with nothing stored, a two-key rules.json gets the manual step; the file is kept and nothing is stored" \
  '[ $rc -eq 0 ] && grep "MANUAL STEP" "$T/out" | grep "earnings_filter" | grep -q "rules add --from $CFG/rules.json" && [ "$(cat "$CFG/rules.json")" = "$TWO" ] && ! grep -q "rules add\|gate set" "$LOG" && [ ! -e "$RG_STATE/rules" ]'
rm -f "$CFG/rules.json"; touch "$RG_STATE/rules"
RUNPG_KEEP=1 runpg --no-check --skip trading --feeder-instance paper; rc=$?
check "rules check without seeds: no manual step for rules that need none; the table is only read" \
  '[ $rc -eq 0 ] && grep -q "^registrar rules show" "$LOG" && ! grep -q "MANUAL STEP.*earnings_filter" "$T/out" && ! grep -q "rules add\|gate set" "$LOG"'
runpg --no-check --skip trading --yes --registrar-seed-examples --dry-run; rc=$?
check "dry run of the seeds: planned, nothing created" '[ $rc -eq 0 ] && [ ! -e "$T/home/.findaemon" ] && [ ! -s "$LOG" ]' || true

# first run: opt-in, after the start; the 2025 holdout stays sealed; needs the seeds and a DataFeeder that answers
rm -rf "${RG_STATE:?}"/*
UP="8703" runpg --no-check --skip trading --feeder-instance paper --symbols aapl --registrar-seed-examples --first-run; rc=$?
check "first run: replay null_random, replay rule_v0, walkforward, report, in that order, 2018-01-01..2024-12-31 (never 2025), outputs under <registrar home>/out" \
  '[ $rc -eq 0 ] && a=$(lineno "^predictor replay --predictor null_random") && b=$(lineno "^predictor replay --predictor rule_v0") && c=$(lineno "^predictor walkforward --predictor rule_v0") && d=$(lineno "^predictor report") && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && [ "$c" -lt "$d" ] && grep "^predictor" "$LOG" | grep -q -- "--from 2018-01-01 --to 2024-12-31" && ! grep "^predictor" "$LOG" | grep -q "2025" && grep "^predictor" "$LOG" | grep -q -- "--out $RGH/out/" && grep "^predictor" "$LOG" | grep -q "home=$RGH url=http://127.0.0.1:8703/v1"'
check "first run: after the seeds, and the output says it is a research hint, not evidence" '[ "$(lineno "^registrar gate set")" -lt "$(lineno "^predictor replay")" ] && grep -q "research hint on example inputs, not evidence" "$T/out"'
UP="" runpg --no-check --skip trading --feeder-instance paper --symbols aapl --registrar-seed-examples --first-run; rc=$?
check "first run is skipped, not failed, when DataFeeder does not answer" '[ $rc -eq 0 ] && ! grep -q "^predictor" "$LOG" && grep -q "first run skipped: DataFeeder does not answer" "$T/out"'
UP="8703" runpg --no-check --skip trading --feeder-instance paper --first-run; rc=$?
check "first run without seeds or your own files is skipped with the reason" '[ $rc -eq 0 ] && ! grep -q "^predictor" "$LOG" && grep -q "first run skipped: .*universe.txt" "$T/out"'
# --registrar-home: the Registrar's own home elsewhere (the machine where it ran by hand uses ~/.registrar)
UP="8703" runpg --no-check --skip trading --feeder-instance paper --registrar-home "$T/home/.registrar"; rc=$?
check "--registrar-home: db.env, the DataFeeder token and migrate/doctor all use that home" \
  '[ $rc -eq 0 ] && [ -f "$T/home/.registrar/secrets/db.env" ] && grep -q "^registrar migrate home=$T/home/.registrar$" "$LOG" && grep -q "tokens create registrar --ttl 30d --file $T/home/.registrar/secrets/datafeeder.token" "$LOG"'

# 9c2. starter ticker groups: offered, never imposed; each group = a DataFeeder list on the scan level; same instance and the same order
{ sym_line AAPL "$SHORT"; sym_line XOM "$LONG"; sym_line QQQ "$LONG"; sym_line _VIX "$LONG"; sym_line SPY "$LONG"; } > "$DF_STATE/symbols"; touch "$DF_STATE/running"
RUN_EXTRA="--no-check" run --yes --skip trading --suggested-tickers; rc=$?
check "suggested groups: eleven lists created, filled and assigned to the scan level, all on --instance paper" \
  '[ $rc -eq 0 ] && [ "$(grep -c "lists create " "$LOG")" -eq 11 ] && [ "$(grep -c "lists set-level .* scan$" "$LOG")" -eq 11 ] && grep -q "lists add indices _VIX$" "$LOG" && grep -q "lists add energy_power DUK NEE VST$" "$LOG" && grep -q "lists add oil_gas CVX XOM SHEL VLO$" "$LOG" && grep -q "lists add etfs SPY QQQ SOXX SOXL XSD XLV XLY XLP XLB XLF GLDM SPCX$" "$LOG" && grep -q "lists add autos TSLA$" "$LOG" && ! dfl | grep -v -- "--instance paper" | grep -q .'
check "suggested groups: provider with the backfill window BEFORE the lists, lists before collect once, then stop / collect backfill / start" \
  'b=$(lineno "providers enable cboe --interval 86400 --backfill-days 3300") && l=$(lineno "lists create energy_power") && d=$(lineno "collect once") && e=$(lineno " stop") && f=$(lineno "collect backfill") && g=$(lineno " start") && [ "$b" -lt "$l" ] && [ "$l" -lt "$d" ] && [ "$d" -lt "$e" ] && [ "$e" -lt "$f" ] && [ "$f" -lt "$g" ]'
check "suggested groups: tech now has P and ANT, oil_gas has VLO; IBDRY GC USTECH NDX VIX VLK are in no command" \
  'grep -q "lists add tech AAPL MSFT NBIS DELL ORCL HPQ AMZN CRWD GOOGL IBM META CSCO IREN P ANT$" "$LOG" && ! grep -E "(^| )(IBDRY|GC|USTECH|NDX|VIX|VLK)( |$)" "$LOG" | grep -q "lists \|watch add"'
check "suggested groups: labelled example, not a recommendation, with the Cboe US-listed-only note, in the plan" \
  'grep -q "EXAMPLE, NOT A RECOMMENDATION" "$T/out" && grep -q "US-listed stocks and ETFs only" "$T/out"'
RUN_EXTRA="--no-check" run --yes --skip trading --symbols aapl; rc=$?
check "no groups without --suggested-tickers (or the wizard): skipping adopts nothing" '[ $rc -eq 0 ] && ! grep -q "lists " "$LOG"'
printf 'mygroup: aapl, msft  # mine\n# a comment\nother nvda\n' > "$T/mine.txt"
RUN_EXTRA="--no-check" run --yes --skip trading --tickers-file "$T/mine.txt"; rc=$?
check "--tickers-file: the user's own groups become lists on the scan level (comments ignored, symbols upper-cased), nothing suggested" \
  '[ $rc -eq 0 ] && grep -q "lists add mygroup AAPL MSFT$" "$LOG" && grep -q "lists add other NVDA$" "$LOG" && [ "$(grep -c "lists create " "$LOG")" -eq 2 ] && ! grep -q "energy_power" "$LOG"'
check "--tickers-file: a missing file and a bad group name are refused" '! RUN_EXTRA="" run --yes --dry-run --tickers-file "$T/nope.txt" && printf "9bad AAPL\n" > "$T/bad.txt" && ! RUN_EXTRA="" run --yes --dry-run --tickers-file "$T/bad.txt"'
wiz() {  # wiz MENU_CHOICE [GROUP_NAMES]: the SQLite wizard, answers on stdin
  rm -rf "${T:?}/home"; mkdir -p "$T/home"; : > "$LOG"
  env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" --token-ttl 30d --no-check --skip trading --contact me@example.com --register-mcp --start --feeder-instance default < <(printf 'n\n\n\n\n\nmytoken\ny\n\n\n\n%s\n%s\n\n\n\n\n\ny\n' "$1" "${2:-}") > "$T/out" 2>&1
}
wiz 1; rc=$?
check "wizard: the groups are shown as an example; the first choice (Enter) skips: nothing is adopted" '[ $rc -eq 0 ] && grep -q "Starter ticker groups (EXAMPLE, NOT A RECOMMENDATION" "$T/out" && grep -q "energy_power DUK NEE VST" "$T/out" && ! grep -q "lists \|cboe" "$LOG"'
wiz 2; rc=$?
check "wizard: accept all adopts the eleven groups" '[ $rc -eq 0 ] && [ "$(grep -c "lists create " "$LOG")" -eq 11 ]'
wiz 3 "pharma autos"; rc=$?
check "wizard: pick groups adopts only the named ones" '[ $rc -eq 0 ] && [ "$(grep -c "lists create " "$LOG")" -eq 2 ] && grep -q "lists add pharma JNJ LLY PFE MRNA$" "$LOG" && grep -q "lists add autos TSLA$" "$LOG"'
wiz 4 "mine: aapl msft; two: nvda"; rc=$?
check "wizard: edit takes your own groups" '[ $rc -eq 0 ] && grep -q "lists add mine AAPL MSFT$" "$LOG" && grep -q "lists add two NVDA$" "$LOG" && [ "$(grep -c "lists create " "$LOG")" -eq 2 ]'
# the Registrar universe from the stock groups: everything except etfs, benchmark excluded
RG_RUN=1; rm -rf "${RG_STATE:?}"/*
runpg --no-check --skip trading --feeder-instance paper --suggested-tickers --registrar-seed-examples; rc=$?
check "universe.txt from the stock groups: XOM yes; the etfs group (QQQ), the indices group (_VIX) and the benchmark SPY no" \
  '[ $rc -eq 0 ] && grep -qx "XOM" "$CFG/universe.txt" && ! grep -v "^#" "$CFG/universe.txt" | grep -qx "QQQ\|SPY\|_VIX"'

# 9d. --operate: no per-project --start, one `bin/finndaemon start all` at the end (through trading's wrapper), engine never started
PATH="$T/curlstub:$ORIG_PATH" UP="" RUN_EXTRA="--no-check --feeder-instance default" run --yes --operate --contact me@example.com; rc=$?
check "--operate: no project setup gets --start, the daemons are started once at the end in order events, data, feeds, after trading doctor, the engine never" \
  '[ $rc -eq 0 ] && ! grep "^setup.sh" "$LOG" | grep -q -- "--start" && a=$(lineno "^trading start events") && b=$(lineno "^trading start data") && c=$(lineno "^trading start feeds") && d=$(lineno "^trading doctor") && [ "$d" -lt "$a" ] && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && ! grep -q "start engine" "$LOG" && ! grep -q "waker start" "$LOG"'
RUN_EXTRA="--no-check" run --yes --operate --skip trading; rc=$?
check "--operate without trading is refused (finndaemon starts through it)" '[ $rc -ne 0 ] && grep -q "do not skip trading" "$T/out"'
RUN_EXTRA="--feeder-instance default" run --yes --dry-run --operate; rc=$?
check "--operate dry run: shows the start and the check, runs nothing" '[ $rc -eq 0 ] && [ ! -s "$LOG" ] && grep -q "finndaemon.* start all" "$T/out" && grep -q "Operational check" "$T/out"'

# 9e. the final operational check (bin/finndaemon check) after --start: exit 1 only on FAIL
PATH="$T/curlstub:$ORIG_PATH" UP="8701 8703 8704" RUN_EXTRA="" run --yes --start --skip trading --feeder-instance paper; rc=$?
check "operational check: everything healthy -> a PASS table, setup exits 0 (WARNs for what needs your decision)" \
  '[ $rc -eq 0 ] && grep -q "^== Operational check" "$T/out" && grep -q "^PASS  events" "$T/out" && grep -q "^PASS  data " "$T/out" && grep -q "^PASS  news " "$T/out" && grep -q "^WARN  waker .*not configured" "$T/out" && grep -q "^result: .* 0 FAIL" "$T/out"'
PATH="$T/curlstub:$ORIG_PATH" UP="8703 8704" RUN_EXTRA="" run --yes --start --skip trading --feeder-instance paper; rc=$?
check "operational check: a service that is down is a FAIL and setup exits 1" '[ $rc -eq 1 ] && grep -q "^FAIL  news " "$T/out" && grep -q "at least one FAIL" "$T/out"'
RUN_EXTRA="" run --yes --skip trading --feeder-instance paper; rc=$?
check "without --start there is no operational check, and the way to run it is named" '[ $rc -eq 0 ] && ! grep -q "^== Operational check" "$T/out" && grep -q "bin/finndaemon check" "$T/out"'

# 99. --token-ttl: required, validated (Nd, 1d..90d), passed as --ttl to every tokens create
rawrun() { : > "$LOG"; rm -rf "$T/home"; mkdir -p "$T/home"; env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" \
  DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" "$@" --feeder-instance default --no-check </dev/null > "$T/out" 2>&1; }
rawrun --yes --dry-run; rc=$?
check "--token-ttl missing with --yes --dry-run: refused with one line naming --token-ttl, nothing run" '[ $rc -ne 0 ] && [ "$(grep -c -- "--token-ttl" "$T/out")" -ge 1 ] && [ ! -s "$LOG" ] && [ ! -e "$T/home/FinnancialDaemon" ]'
rawrun --yes --skip eventhub --skip analysts --skip registrar --skip trading --skip datafeeder --skip newsfeeder --dry-run; rc=$?
check "--token-ttl is not needed when no selected component creates tokens" '[ $rc -eq 0 ]'
for bad in 91d 0d 30 d 30h -5d 1.5d; do
  rawrun --yes --dry-run --token-ttl "$bad"; rc=$?
  check "--token-ttl $bad is refused naming the flag" '[ $rc -eq 2 ] && grep -q -- "--token-ttl" "$T/out" && [ ! -s "$LOG" ]'
done
# tokens_needed is exact: required only when a mk_token call really runs
rawrun --yes --dry-run --skip datafeeder --skip newsfeeder --skip eventhub --skip trading; rc=$?
check "--token-ttl not needed: analysts and registrar selected but DataFeeder, NewsFeeder and EventHub skipped (no mk_token runs)" '[ $rc -eq 0 ]'
rawrun --yes --dry-run --skip newsfeeder --skip eventhub --skip registrar --skip trading; rc=$?
check "--token-ttl required: analysts with DataFeeder selected makes a DataFeeder token" '[ $rc -ne 0 ] && grep -q -- "--token-ttl" "$T/out"'
# EOF at the wizard prompt: a one-line error naming --token-ttl, no endless loop
: > "$LOG"; rm -rf "$T/home"; mkdir -p "$T/home"
timeout 20 env -u TRADING_HOME -u FINNDAEMON_HOME HOME="$T/home" LOG="$LOG" DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" --feeder-instance default --no-check </dev/null > "$T/out" 2>&1; rc=$?
check "--token-ttl missing, stdin at EOF (no --yes): aborts at once naming --token-ttl, no endless loop" '[ $rc -ne 0 ] && [ $rc -ne 124 ] && grep -q -- "--token-ttl" "$T/out" && [ "$(grep -c "an answer is required" "$T/out")" -le 1 ]'
rawrun --yes --dry-run --token-ttl 90d --register-mcp; rc=$?
check "--token-ttl 90d is accepted and every tokens create in the dry run carries --ttl 90d" '[ $rc -eq 0 ] && grep -q "tokens create" "$T/out" && [ -z "$(grep "tokens create" "$T/out" | grep -v -- "--ttl 90d --file")" ]'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
