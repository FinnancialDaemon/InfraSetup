#!/usr/bin/env bash
# Tests for ../setup.sh. No network, no installs, no real data: four throwaway git repos with stub install.sh / setup.sh /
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
  mkdir -p "$d/.venv/bin"   # EventHub's CLI, logged (the EVENTHUB env is logged too: where it points)
  printf '#!/bin/sh\necho "eventhub $*" >> "$LOG"\n' > "$d/.venv/bin/eventhub"
  printf '#!/bin/sh\necho "datafeeder $*" >> "$LOG"\n' > "$d/.venv/bin/datafeeder"
  printf '#!/bin/sh\necho "newsfeeder $*" >> "$LOG"\n' > "$d/.venv/bin/newsfeeder"
  printf '#!/bin/sh\necho "analysts $*" >> "$LOG"\n' > "$d/.venv/bin/analysts"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/bin/trading" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
mk DataFeeder; mk NewsFeeder; mk EventHub; mk Analysts; mk agentic_trading

run() {  # run ARGS... : fresh HOME unless HOME_KEEP=1; stdin closed
  [ "${HOME_KEEP:-0}" = 1 ] || { rm -rf "$T/home"; mkdir -p "$T/home"; }
  : > "$LOG"
  env -u TRADING_HOME -u FINDAEMON_HOME HOME="$T/home" LOG="$LOG" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" TRADING_URL="$T/src/agentic_trading" \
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
check "feeders and EventHub cloned" '[ -d "$T/home/FinnancialDaemon/DataFeeder/.git" ] && [ -d "$T/home/FinnancialDaemon/NewsFeeder/.git" ] && [ -d "$T/home/FinnancialDaemon/EventHub/.git" ] && [ -d "$T/home/FinnancialDaemon/Analysts/.git" ]'
check "trading cloned" '[ -d "$T/home/agentic_trading/.git" ]'
check "DataFeeder gets the shared token name and its own file" \
  'grep -q "setup.sh --non-interactive --home $T/home/.findaemon/datafeeder --token-name agents --token-file $T/home/.findaemon/datafeeder/secrets/agents.token --backend sqlite --contact me@example.com --start" "$LOG"'
check "NewsFeeder gets the same token name" \
  'grep -q "setup.sh --non-interactive --home $T/home/.findaemon/newsfeeder --token-name agents --token-file $T/home/.findaemon/newsfeeder/secrets/agents.token" "$LOG"'
check "EventHub is installed with its defaults (the MCP extra comes with it; no --no-mcp) and set up SQLite-only; its setup makes trading's consumer token; no MCP flag without --register-mcp" \
  'grep -q "^install.sh $" "$LOG" && grep -q "^setup.sh --non-interactive --home $T/home/.findaemon/eventhub --token-name trading --token-file $T/home/.findaemon/eventhub/secrets/eventhub.token --start$" "$LOG"'
check "EventHub gets a publish token per feeder, bound to its source, in the feeder's own secrets" \
  'grep -q "^eventhub --home $T/home/.findaemon/eventhub tokens create datafeeder-publish --scopes publish --source datafeeder --file $T/home/.findaemon/datafeeder/secrets/eventhub-publish.token" "$LOG" && grep -q "^eventhub --home $T/home/.findaemon/eventhub tokens create newsfeeder-publish --scopes publish --source newsfeeder --file $T/home/.findaemon/newsfeeder/secrets/eventhub-publish.token" "$LOG"'
check "EventHub never gets the shared token name, and without --register-mcp no MCP flag and no mcp token" \
  '! grep "^setup.sh .*/eventhub " "$LOG" | grep -q -- "register-mcp\|agents" && ! grep -q "tokens create mcp" "$LOG" && ! grep -q -- "--no-mcp" "$LOG"'
check "no token value is ever printed" '! grep -q "eh_[0-9a-f]\{8\}" "$T/out"'
check "trading is initialised and gets its price token" \
  'grep -q "^trading init --instance paper" "$LOG" && grep -q "^trading data tokens create trading --file $T/home/.trading/secrets/datafeeder.token" "$LOG"'
check "doctor runs last" '[ "$(tail -n1 "$LOG")" = "trading doctor" ]'
check "sqlite run does not ask for the postgres extra" '! grep -q "with-postgres" "$LOG"'

# 3. a second run keeps what exists
HOME_KEEP=1 run --yes; rc=$?
check "re-run succeeds" '[ $rc -eq 0 ]'
check "re-run keeps the clones" '[ "$(grep -c "already at" "$T/out")" -eq 5 ]'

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
  'grep -q "^eventhub --home $EHH tokens create mcp --scopes read --file $EHH/secrets/mcp.token$" "$LOG"'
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
  '[ $rc -eq 0 ] && grep -q "tokens create mcp --scopes read --file $EHH/secrets/mcp.token" "$T/out" && grep -q -- "--register-mcp-run" "$T/out" && [ ! -s "$LOG" ]'

# 3e. Analysts, the fifth project: tokens made at the owning services' CLIs with the least scopes
ANH="$T/home/.findaemon/analysts"; FDH="$T/home/.findaemon"
run --yes --skip trading; rc=$?
check "Analysts is cloned and installed, then set up with its own home (non-interactive)" \
  '[ $rc -eq 0 ] && grep -q "^setup.sh --non-interactive --home $ANH$" "$LOG"'
check "Analysts set up AFTER EventHub and the feeders (its tokens need their services)" \
  '[ "$(grep -n "^setup.sh .*/analysts$" "$LOG" | cut -d: -f1)" -gt "$(grep -n "^setup.sh .*/eventhub\( \|$\)" "$LOG" | cut -d: -f1)" ]'
check "Analysts read tokens come from the feeders' own CLIs, with each service's default read scope (NewsFeeder's is read:untrusted, the only one its routes accept), under the names the Analysts docs use" \
  'grep -q "^datafeeder --home $FDH/datafeeder tokens create analysts --file $ANH/secrets/datafeeder.token$" "$LOG" && grep -q "^newsfeeder --home $FDH/newsfeeder tokens create analysts --file $ANH/secrets/newsfeeder.token$" "$LOG"'
check "EventHub: a READ-ONLY token for the MCP tools and a separate read,ack token for the waker (agents never hold ack)" \
  'grep -q "^eventhub --home $FDH/eventhub tokens create analysts --scopes read --file $ANH/secrets/eventhub.token$" "$LOG" && grep -q "^eventhub --home $FDH/eventhub tokens create waker --scopes read,ack --file $ANH/secrets/waker.token$" "$LOG" && ! grep -q "scopes read,ack --file $ANH/secrets/eventhub.token" "$LOG"'
check "no Registrar clone or step" '! grep -qi registrar "$LOG" && [ ! -e "$T/home/FinnancialDaemon/Registrar" ]'
check "no token value in the output (Analysts run)" '! grep -q "eh_[0-9a-f]\{8\}\|df_[0-9a-f]\{8\}\|nf_[0-9a-f]\{8\}" "$T/out"'
run --yes --skip analysts --skip trading; rc=$?
check "--skip analysts: no clone, no setup, no Analysts tokens" '[ $rc -eq 0 ] && [ ! -e "$T/home/FinnancialDaemon/Analysts" ] && ! grep -q "analysts" "$LOG"'
run --yes --skip eventhub --skip trading; rc=$?
check "EventHub skipped: Analysts gets feeder tokens but no EventHub tokens" '[ $rc -eq 0 ] && grep -q "tokens create analysts --file $ANH/secrets/datafeeder.token" "$LOG" && ! grep -q "waker" "$LOG"'
mkdir -p "$ANH/secrets"; : > "$ANH/secrets/waker.token"
HOME_KEEP=1 run --yes --skip trading; rc=$?
check "an existing waker.token is kept, the others still made" '[ $rc -eq 0 ] && ! grep -q "tokens create waker" "$LOG" && grep -q "tokens create analysts --scopes read --file $ANH/secrets/eventhub.token" "$LOG"'
run --yes --dry-run --skip trading; rc=$?
check "dry run shows the Analysts steps and runs nothing" '[ $rc -eq 0 ] && grep -q "Analysts" "$T/out" && grep -q "tokens create waker --scopes read,ack" "$T/out" && [ ! -s "$LOG" ]'
run --yes --register-mcp --skip trading; rc=$?
check "register-mcp: Analysts gets --register-mcp-run on the non-server path" 'grep "^setup.sh .*/analysts " "$LOG" | grep -q -- "--register-mcp-run"'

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
env -u TRADING_HOME -u FINDAEMON_HOME HOME="$T/home" LOG="$LOG" DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" \
  TRADING_URL="$T/src/agentic_trading" bash "$SETUP" < "$T/answers" > "$T/out" 2>&1; rc=$?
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

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
