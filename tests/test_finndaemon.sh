#!/usr/bin/env bash
# Offline tests for bin/finndaemon (workstation mode, with stubbed `trading` and `curl`; nothing is started). Run: bash tests/test_finndaemon.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
F="$HERE/../bin/finndaemon"
T="$(mktemp -d "${TMPDIR:-/tmp}/findtest.XXXXXX")"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mkdir -p "$T/trading/bin" "$T/feeders" "$T/home" "$T/stubs"
printf '#!/bin/sh\necho "trading $*"\n' > "$T/trading/bin/trading"; chmod +x "$T/trading/bin/trading"
# curl stub: health of the ports listed in $UP (space separated) is ready, the others refuse
cat > "$T/stubs/curl" <<'EOS'
#!/bin/sh
for a in "$@"; do case "$a" in http://127.0.0.1:*) url="$a" ;; esac; done
p="${url#http://127.0.0.1:}"; p="${p%%/*}"
case " $UP " in *" $p "*) echo '{"status": "ready"}' ;; *) exit 7 ;; esac
EOS
chmod +x "$T/stubs/curl"
mkdir -p "$T/hm"
run() { PATH="$T/stubs:$PATH" HOME="$T/hm" TRADING_DIR="$T/trading" FEEDERS_DIR="$T/feeders" FINNDAEMON_HOME="$T/home" UP="${UP:-}" "$F" --mode workstation "$@"; }

check "bash syntax" 'bash -n "$F"'
out="$(run --dry-run start)"
check "start all: events, data, feeds in order" '[ "$(echo "$out" | grep -c "^+ ")" -eq 3 ] && echo "$out" | grep "^+ " | tr "\n" " " | grep -q "start events.*start data.*start feeds"'
check "start all: the engine is never started" '! echo "$out" | grep -q "start engine"'
check "waker not started when not installed or not configured" 'echo "$out" | grep -q "waker: not installed"'
out="$(run --dry-run stop)"
check "stop all runs in reverse order" 'echo "$out" | grep "^+ " | tr "\n" " " | grep -q "stop feeds.*stop data.*stop events"'
out="$(run --dry-run start news)"
check "a named service only; news maps to trading feeds" '[ "$(echo "$out" | grep -c "^+ ")" -eq 1 ] && echo "$out" | grep -q "start feeds"'
out="$(run --dry-run start feeds)"
check "alias feeds works" 'echo "$out" | grep -q "start feeds"'
out="$(run --dry-run start engine)"
check "engine only when named" 'echo "$out" | grep -q "start engine"'
out="$(run --dry-run restart data)"
check "restart = stop then start" 'echo "$out" | grep "^+ " | tr "\n" " " | grep -q "stop data.*start data"'

UP="8701 8703 8704" run status >"$T/s1" 2>&1; rc=$?
check "status all up: exit 0 and shows ready" '[ "$rc" -eq 0 ] && grep -q "events *running *ready" "$T/s1" && grep -q "news *running *ready" "$T/s1"'
UP="8703 8704" run status >"$T/s2" 2>&1; rc=$?
check "status with news down: exit 1 and shows down" '[ "$rc" -eq 1 ] && grep -q "news *down" "$T/s2"'
UP="" run status data >"$T/s3" 2>&1
check "status of one service lists only it" '[ "$(grep -c "^data" "$T/s3")" -eq 1 ] && ! grep -q "^events" "$T/s3"'
check "unknown argument is refused" '! run bogus >/dev/null 2>&1'
check "no command prints usage and fails" '! run >/dev/null 2>&1'

# the Registrar: no daemon, so start/stop never touch it; status reports `registrar doctor` when it is installed
RGB="$T/feeders/Registrar/.venv/bin"
UP="8701 8703 8704" run status > "$T/r0" 2>&1; rc=$?
check "status with the Registrar not installed: a 'not installed' row, exit code unaffected" '[ $rc -eq 0 ] && grep -q "^registrar *not installed" "$T/r0"'
mkdir -p "$RGB"
cat > "$RGB/registrar" <<'EOS'
#!/bin/sh
[ "$1" = doctor ] || exit 2
echo "OK   connect: as registrar_app (postgresql://u:SECRETPW@h/db)"
[ -n "$RG_WARN" ] && echo "WARN rules: no rules"
[ -n "$RG_FAIL" ] && echo "FAIL append-only: broken"
[ -n "$RG_FAIL" ] && exit 1
exit 0
EOS
chmod +x "$RGB/registrar"
UP="8701 8703 8704" run status > "$T/r1" 2>&1; rc=$?
check "status with a healthy Registrar: 'doctor ok', exit 0, and nothing the doctor printed is echoed (no DSN, no password)" \
  '[ $rc -eq 0 ] && grep -q "^registrar *doctor ok" "$T/r1" && ! grep -q "SECRETPW\|postgresql://" "$T/r1"'
RG_WARN=1 UP="8701 8703 8704" run status > "$T/r2" 2>&1; rc=$?
check "a doctor WARN is shown but is not a failure" '[ $rc -eq 0 ] && grep -q "^registrar *doctor WARN" "$T/r2"'
RG_FAIL=1 UP="8701 8703 8704" run status > "$T/r3" 2>&1; rc=$?
check "a doctor FAIL makes status exit 1" '[ $rc -eq 1 ] && grep -q "^registrar *doctor FAIL" "$T/r3"'
RG_FAIL=1 UP="" run status registrar > "$T/r4" 2>&1; rc=$?
check "status registrar shows that row alone (no feeder row, so a down feeder does not matter)" '[ $rc -eq 1 ] && [ "$(grep -c "^registrar" "$T/r4")" -eq 1 ] && ! grep -q "^events\|^data\|^news" "$T/r4"'
out="$(run --dry-run start registrar)"
check "start registrar: a note, no command, nothing started" '[ "$(echo "$out" | grep -c "^+ ")" -eq 0 ] && echo "$out" | grep -q "registrar: no daemon"'
out="$(run --dry-run stop registrar)"
check "stop registrar: a note and no command" '[ "$(echo "$out" | grep -c "^+ ")" -eq 0 ] && echo "$out" | grep -q "nothing to stop"'
out="$(run --dry-run start)"
check "start all never starts the Registrar (still exactly events, data, feeds)" '[ "$(echo "$out" | grep -c "^+ ")" -eq 3 ] && ! echo "$out" | grep -v "registrar-hub: not installed" | grep -qi "registrar"'
out="$(run --dry-run restart data registrar)"
check "restart data registrar: only data is restarted" '[ "$(echo "$out" | grep -c "^+ ")" -eq 2 ] && echo "$out" | grep -q "no daemon"'


# ---- instances: which one each daemon serves, and the warning when the CLI default is another store ----------------------
mkdir -p "$T/fakes" "$T/feeders/DataFeeder/.venv/bin" "$T/feeders/NewsFeeder/.venv/bin" "$T/feeders/EventHub/.venv/bin" "$T/feeders/Analysts/.venv/bin"
printf '#!/bin/sh\nsleep 60\n' > "$T/fakes/datafeeder-daemon"; chmod +x "$T/fakes/datafeeder-daemon"
"$T/fakes/datafeeder-daemon" >/dev/null 2>&1 & DPID=$!
trap 'pkill -P $DPID 2>/dev/null; kill $DPID 2>/dev/null; rm -rf "$T"' EXIT
mkdir -p "$T/home/datafeeder/instances/paper/run"; echo "$DPID" > "$T/home/datafeeder/instances/paper/run/datafeeder.pid"
mkdir -p "$T/home/newsfeeder/instances/paper/run"; echo 999999 > "$T/home/newsfeeder/instances/paper/run/newsfeeder.pid"   # a dead pid: not running
UP="8701 8703 8704" run status > "$T/i1" 2>&1
check "status prints the instance each live daemon serves (paper for data; a stale pid file shows nothing)" \
  'head -n1 "$T/i1" | grep -q "instance" && grep -q "^data  *running  *ready  *8703  *paper" "$T/i1" && grep -q "^news  *running  *ready  *8701  *-$" "$T/i1"'
check "status warns when the CLI default instance (default) differs from the instance the daemon serves, naming the fix" \
  'grep -q "^WARN data: the daemon serves instance .paper. but datafeeder defaults to instance .default. (a separate store): pass --instance paper to every datafeeder command, or export DATAFEEDER_INSTANCE=paper" "$T/i1" && ! grep -q "^WARN news" "$T/i1"'
DATAFEEDER_INSTANCE=paper UP="8701 8703 8704" run status > "$T/i2" 2>&1
check "no warning once the CLI default is the daemon's instance (DATAFEEDER_INSTANCE=paper)" '! grep -q "^WARN data" "$T/i2"'
UP="8701 8703 8704" run status data > "$T/i3" 2>&1
check "a named service: instance column, no operational table" 'grep -q "^data .*paper" "$T/i3" && ! grep -q "operational check" "$T/i3"'

# ---- the operational check ---------------------------------------------------------------------------------------------
CALLS="$T/calls"; : > "$CALLS"; export CALLS
cat > "$T/feeders/DataFeeder/.venv/bin/datafeeder" <<'EOS'
#!/bin/sh
echo "datafeeder $*" >> "$CALLS"
while [ $# -gt 0 ]; do case "$1" in --home|--instance|--port) shift 2 ;; *) break ;; esac; done
case "$1" in
  symbols) printf '%-8s %6s bars  %s .. %s  quote -\n' AAPL 2271 2017-11-06 2026-11-17 MSFT 400 2025-04-01 2026-11-17 ;;
  watch) printf 'AAPL\nMSFT\n%s\n' "${DF_EXTRA_WATCH:-}" ;;
esac
EOS
cat > "$T/feeders/NewsFeeder/.venv/bin/newsfeeder" <<'EOS'
#!/bin/sh
echo "newsfeeder $*" >> "$CALLS"
echo "${NF_LINE:-storage: sqlite (news.db); 674 items; enabled sources: sec_press}"
[ -n "$NF_FAIL" ] && echo "  sec_press   600 items  FAILING x3"
exit 0
EOS
cat > "$T/feeders/Analysts/.venv/bin/analysts" <<'EOS'
#!/bin/sh
if [ -n "$WK_JSON" ]; then echo "$WK_JSON"; else echo '{"running": false, "launcher_set": false, "rules": 0}'; fi
EOS
cat > "$RGB/registrar" <<'EOS'
#!/bin/sh
case "$1 $2" in
  "doctor ") echo "OK   connect: as registrar_app (postgresql://u:SECRETPW@h/db)"; [ -n "$RG_FAIL" ] && { echo "FAIL append-only: broken"; exit 1; }; exit 0 ;;
  "rules show") if [ -n "$RG_NORULES" ]; then echo "no rules yet: x"; else echo "version 3 (2026-11-17 22:00Z) EXAMPLE"; fi ;;
  "gate show") if [ -n "$RG_NOGATE" ]; then echo "no gate yet: x"; else echo "gate 2 (2026-11-17 22:00Z) hash abc ok: r"; fi ;;
  *) exit 2 ;;
esac
EOS
chmod +x "$T/feeders/DataFeeder/.venv/bin/datafeeder" "$T/feeders/NewsFeeder/.venv/bin/newsfeeder" "$T/feeders/Analysts/.venv/bin/analysts" "$RGB/registrar"
UP="8701 8703 8704" run check > "$T/c1" 2>&1; rc=$?
check "check: one table with PASS rows for healthy services, data history depth, news crawling, registrar doctor, rules and gate; exit 0" \
  '[ $rc -eq 0 ] && grep -q "^PASS  events .*instance" "$T/c1" && grep -q "^PASS  data-history .*2 symbols stored (watched: 2), history from 2017-11-06; shortest: MSFT since 2025-04-01 (400 bars)" "$T/c1" && grep -q "^PASS  news-crawl .*674 items" "$T/c1" && grep -q "^PASS  registrar .*doctor ok" "$T/c1" && grep -q "^PASS  rules .*version 3" "$T/c1" && grep -q "^PASS  gate .*gate 2" "$T/c1" && grep -q "^result: .* 0 FAIL" "$T/c1"'
check "check: the waker not configured is a WARN saying it needs your decision (nothing invented), the engine is SKIP (frozen)" \
  'grep -q "^WARN  waker .*not configured (needs your decision" "$T/c1" && grep -q "^SKIP  engine" "$T/c1"'
check "check: every datafeeder/newsfeeder call uses the instance the daemon serves (--instance paper for data) and only reads (symbols, watch list, status)" \
  'grep "^datafeeder" "$CALLS" | grep -q -- "--home $T/home/datafeeder --instance paper symbols" && ! grep "^datafeeder" "$CALLS" | grep -v " symbols\| watch list" | grep -q . && ! grep -q "start\|stop\|collect\|tokens\|enable" "$CALLS"'
check "check: nothing the doctor printed (DSN, password) reaches the output" '! grep -q "SECRETPW\|postgresql://" "$T/c1"'
UP="8701 8703 8704" DF_EXTRA_WATCH=NVDA run check > "$T/c2" 2>&1; rc=$?
check "check: a watched symbol with no stored bars is a WARN naming it (exit stays 0)" '[ $rc -eq 0 ] && grep -q "^WARN  data-history .*watched without bars: NVDA" "$T/c2"'
UP="8701 8703 8704" NF_LINE="storage: sqlite (news.db); 0 items; enabled sources: none" run check > "$T/c3" 2>&1
check "check: no news sources enabled -> WARN not configured (needs your decision), never a default" 'grep -q "^WARN  news-crawl .*not configured (needs your decision" "$T/c3"'
UP="8701 8703 8704" NF_LINE="storage: sqlite (news.db); 0 items; enabled sources: sec_press" run check > "$T/c4" 2>&1
check "check: sources enabled but no items yet -> WARN" 'grep -q "^WARN  news-crawl .*no items yet" "$T/c4"'
UP="8701 8703 8704" NF_FAIL=1 run check > "$T/c5" 2>&1; rc=$?
check "check: a FAILING source is a WARN, not a FAIL" '[ $rc -eq 0 ] && grep -q "^WARN  news-crawl .*FAILING" "$T/c5"'
UP="8701 8703 8704" RG_NORULES=1 RG_NOGATE=1 run check > "$T/c6" 2>&1; rc=$?
check "check: no rules / no gate recorded -> WARN (your decisions), exit 0" '[ $rc -eq 0 ] && grep -q "^WARN  rules .*needs your decision" "$T/c6" && grep -q "^WARN  gate .*needs your decision" "$T/c6"'
UP="8701 8703 8704" WK_JSON='{"running": false, "launcher_set": true, "rules": 2}' run check > "$T/c7" 2>&1; rc=$?
check "check: a configured waker that is not running is a FAIL (exit 1)" '[ $rc -eq 1 ] && grep -q "^FAIL  waker .*configured" "$T/c7"'
UP="8701 8703 8704" WK_JSON='{"running": true, "launcher_set": true, "rules": 2}' run check > "$T/c8" 2>&1; rc=$?
check "check: a running waker is PASS" '[ $rc -eq 0 ] && grep -q "^PASS  waker" "$T/c8"'
UP="8701 8703 8704" RG_FAIL=1 run check > "$T/c9" 2>&1; rc=$?
check "check: a Registrar doctor FAIL is a FAIL row and exit 1" '[ $rc -eq 1 ] && grep -q "^FAIL  registrar" "$T/c9"'
UP="8703 8704" run check > "$T/c10" 2>&1; rc=$?
check "check: an installed service that is down is a FAIL (news), exit 1" '[ $rc -eq 1 ] && grep -q "^FAIL  news .*bin/finndaemon start news" "$T/c10"'
UP="8701 8703 8704" run --instance live check > "$T/c11" 2>&1
check "check --instance NAME overrides the detected instance in every CLI call" 'tail -n 3 "$CALLS" | grep -q -- "--instance live" || grep "^datafeeder" "$CALLS" | tail -n 1 | grep -q -- "--instance live"'
UP="8701 8703 8704" run status > "$T/c12" 2>&1; rc=$?
check "status (no service named) ends with the operational table; a WARN keeps exit 0" '[ $rc -eq 0 ] && grep -q "^operational check" "$T/c12" && grep -q "^result: " "$T/c12"'
UP="8701 8703 8704" RG_FAIL=1 run status > "$T/c13" 2>&1; rc=$?
check "status: a FAIL in the operational table makes exit 1" '[ $rc -eq 1 ]'
rm -rf "$T/feeders/DataFeeder" "$T/feeders/NewsFeeder" "$T/feeders/Analysts" "$T/feeders/EventHub"
UP="8701 8703 8704" run check > "$T/c14" 2>&1; rc=$?
check "components that are not installed are SKIP, never FAIL" '[ $rc -eq 0 ] && grep -q "^SKIP  data-history" "$T/c14" && grep -q "^SKIP  news-crawl" "$T/c14" && grep -q "^SKIP  waker" "$T/c14"'
out="$(REGISTRAR_HOME="$T/elsewhere" run --dry-run check 2>&1)"
check "check also works under --dry-run (it only reads) and prints no secret" '! echo "$out" | grep -q "SECRETPW\|postgresql://"'

# ---- cron row: tagged, untagged (made by hand), none, crontab failing ---------------------------------------------------
printf '#!/bin/sh\n[ "$1" = -l ] || exit 2\n[ -n "$CRON_FAIL" ] && exit 1\n[ -f "$CRON_FILE" ] && cat "$CRON_FILE"\n' > "$T/stubs/crontab"; chmod +x "$T/stubs/crontab"
printf '#!/bin/sh\nexit 0\n' > "$T/stubs/pgrep"; chmod +x "$T/stubs/pgrep"
export CRON_FILE="$T/cron.tab"; AS="$T/hm/.analysts/bin/daily_after_close.sh"
cronrow() { UP="8701 8703 8704" INFRA_UNAME_S=Darwin run check 2>&1 | grep "^[A-Z]* *cron "; }
printf '30 17 * * 1-5 %s >/dev/null 2>&1\n' "$AS" > "$CRON_FILE"
check "cron row: an untagged line that runs <analysts home>/bin/daily_after_close.sh is PASS with 'untagged entry (made by hand)'" 'cronrow | grep -q "^PASS  cron .*untagged entry (made by hand)"'
printf "30 17 * * 1-5 '%s'  # findaemon:daily_after_close\n" "$AS" > "$CRON_FILE"
check "cron row: a tagged line is PASS without the untagged note" 'cronrow | grep -q "^PASS  cron " && ! cronrow | grep -q untagged'
printf '# 30 17 * * 1-5 %s\n0 1 * * * /usr/bin/other # %s\n' "$AS" "$AS" > "$CRON_FILE"
check "cron row: the script only in comments (whole-line or trailing) is not an entry: WARN no entry" 'cronrow | grep -q "^WARN  cron *no daily_after_close entry"'
printf '30 17 * * 1-5 /somewhere/else/daily_after_close.sh\n' > "$CRON_FILE"
check "cron row: another script path is not recognised" 'cronrow | grep -q "^WARN  cron *no daily_after_close entry"'
rm -f "$CRON_FILE"
check "cron row: no crontab: WARN no entry" 'cronrow | grep -q "^WARN  cron *no daily_after_close entry"'
CRON_FAIL=1 cronrow >/dev/null; export CRON_FAIL=1
check "cron row: crontab -l failing: WARN, never a crash" 'cronrow | grep -q "^WARN  cron *no daily_after_close entry"'
unset CRON_FAIL
rm -f "$T/stubs/crontab" "$T/stubs/pgrep"

echo "# pg after the global flags, symlinked install, postgres target, no leaked variable"
mkdir -p "$T/pgs"
printf '#!/bin/sh\necho "pgdemand $*"\n' > "$T/pgs/pgdemand.sh"; chmod +x "$T/pgs/pgdemand.sh"
# a copy of the tool whose deploy/pgdemand.sh is a recorder, reached through a symlink chain (relative, then absolute)
mkdir -p "$T/inst/bin" "$T/inst/deploy" "$T/links"
cp "$F" "$T/inst/bin/finndaemon"; cp "$T/pgs/pgdemand.sh" "$T/inst/deploy/pgdemand.sh"
ln -s ../inst/bin/finndaemon "$T/links/hop1"; ln -s "$T/links/hop1" "$T/links/hop2"
out="$("$T/links/hop2" --dry-run pg start 2>&1)"
check "--dry-run before pg reaches the pg branch and is passed on; INFRA_DIR is resolved through two symlinks" '[ "$out" = "pgdemand --dry-run start" ]'
out="$("$T/links/hop2" --mode workstation --dry-run pg status 2>&1)"
check "pg after --mode X --dry-run is found too" '[ "$out" = "pgdemand --dry-run status" ]'
out="$("$T/links/hop1" pg --dry-run start 2>&1)"
check "pg first, flag after (the old form) still works" '[ "$out" = "pgdemand --dry-run start" ]'
out="$("$T/links/hop2" pg 2>&1)"
check "pg alone reaches the helper" '[ "${out% }" = "pgdemand" ]'
check "no global 'd' left by row_tokens (declared local)" 'sed -n "/^row_tokens()/,/^}/p" "$F" | grep -q "local .*\bd\b"'
# postgres row: the target comes from PGHOST/PGPORT, else launchers.env, else localhost:5432
mkdir -p "$T/pgh/.analysts/config" "$T/pgh/.registrar/secrets"; echo "REGISTRAR_DSN=x" > "$T/pgh/.registrar/secrets/db.env"; chmod 600 "$T/pgh/.registrar/secrets/db.env"
mkdir -p "$T/pgh/FinnancialDaemon/Registrar/.venv/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/pgh/FinnancialDaemon/Registrar/.venv/bin/registrar"; chmod +x "$T/pgh/FinnancialDaemon/Registrar/.venv/bin/registrar"
cat > "$T/stubs/pg_isready" <<'EOS'
#!/bin/sh
echo "pg_isready $*" >> "$PGCALLS"
exit 1
EOS
chmod +x "$T/stubs/pg_isready"; export PGCALLS="$T/pgcalls"
pgrun() { : > "$PGCALLS"; env -u PGHOST -u PGPORT PATH="$T/stubs:$PATH" HOME="$T/pgh" TRADING_DIR="$T/trading" FEEDERS_DIR="$T/pgh/FinnancialDaemon" FINNDAEMON_HOME="$T/pgh/fh" ANALYSTS_HOME="$T/pgh/.analysts" REGISTRAR_HOME="$T/pgh/.registrar" UP="" "$@" "$F" --mode workstation check > "$T/pgout" 2>&1; }
pgrun env
check "no PGHOST/PGPORT anywhere: pg_isready -h localhost -p 5432" 'grep -q "^pg_isready -q -h localhost -p 5432" "$PGCALLS"'
printf 'PGHOST=/tmp/pg-me\nPGPORT=5433\n' > "$T/pgh/.analysts/config/launchers.env"
pgrun env
check "PGHOST/PGPORT of launchers.env (a user cluster) are the target" 'grep -q "^pg_isready -q -h /tmp/pg-me -p 5433" "$PGCALLS"'
pgrun env PGHOST=/run/x PGPORT=5440
check "the environment wins over launchers.env" 'grep -q "^pg_isready -q -h /run/x -p 5440" "$PGCALLS"'
rm -f "$T/pgh/.analysts/config/launchers.env"

# ---- start waker: it needs its own consumer token (read,ack); the CLI's default file is the read-only one ----------------
mkdir -p "$T/feeders/Analysts/.venv/bin" "$T/hm/.analysts/secrets"
cat > "$T/feeders/Analysts/.venv/bin/analysts" <<'EOS'
#!/bin/sh
echo '{"running": false, "launcher_set": true, "rules": 1}'
EOS
chmod +x "$T/feeders/Analysts/.venv/bin/analysts"
echo wk > "$T/hm/.analysts/secrets/waker.token"; chmod 600 "$T/hm/.analysts/secrets/waker.token"
out="$(run --dry-run start waker 2>&1)"
check "start waker passes the waker token file" 'echo "$out" | grep -q "^+ .*analysts --home $T/hm/.analysts waker start --token-file $T/hm/.analysts/secrets/waker.token$"'
rm "$T/hm/.analysts/secrets/waker.token"
out="$(run --dry-run start waker 2>&1)"; rc=$?
check "start waker without a waker.token: not started, said why, exit 1" '[ $rc -eq 1 ] && ! echo "$out" | grep -q "waker start --" && ! echo "$out" | grep -q "^+ .*waker start" && echo "$out" | grep -q "waker: not started:.*waker.token"'
rm -rf "$T/feeders/Analysts"

# ---- the waker in the all-in-one commands, and its paused state (it controls the Analyst and Counsel) --------------------
mkdir -p "$T/feeders/Analysts/.venv/bin" "$T/hm/.analysts/secrets"
cat > "$T/feeders/Analysts/.venv/bin/analysts" <<'EOS'
#!/bin/sh
echo "{\"running\": ${WK_RUN:-false}, \"paused\": ${WK_PAUSED:-false}, \"launcher_set\": true, \"rules\": 1}"
EOS
chmod +x "$T/feeders/Analysts/.venv/bin/analysts"; echo wk > "$T/hm/.analysts/secrets/waker.token"; chmod 600 "$T/hm/.analysts/secrets/waker.token"
check "start all and stop all include a configured waker (last to start, first to stop)" \
  '[ "$(run --dry-run start 2>&1 | grep "^+ " | tail -1 | grep -c "waker start --token-file")" = 1 ] && [ "$(run --dry-run stop 2>&1 | grep "^+ " | head -1 | grep -c "waker stop")" = 1 ]'
WK_RUN=true UP="8701 8703 8704" run status waker > "$T/w1" 2>&1; rc=$?
check "status: a running waker says running" '[ $rc -eq 0 ] && grep -q "^waker *running " "$T/w1" && ! grep -q "^waker.*paused" "$T/w1"'
WK_RUN=true WK_PAUSED=true UP="8701 8703 8704" run status waker > "$T/w2" 2>&1; rc=$?
check "status: a paused waker says so (it launches nothing), exit 0 since the pause is the person's" '[ $rc -eq 0 ] && grep -q "^waker *running, paused" "$T/w2"'
WK_PAUSED=true UP="8701 8703 8704" run status waker > "$T/w3" 2>&1; rc=$?
check "status: stopped and paused says both" '[ $rc -eq 1 ] && grep -q "^waker *stopped, paused" "$T/w3"'
WK_RUN=true WK_PAUSED=true UP="8701 8703 8704" run check > "$T/w4" 2>&1
check "check: running but paused is a WARN naming the command to resume" 'grep -q "^WARN  waker .*PAUSED.*analysts waker resume" "$T/w4" && ! grep -q "^PASS  waker" "$T/w4"'
WK_PAUSED=true UP="8701 8703 8704" run check > "$T/w5" 2>&1
check "check: stopped and paused names both commands" 'grep -q "^FAIL  waker .*bin/finndaemon start waker.*analysts waker resume" "$T/w5"'
out="$(WK_PAUSED=true run --dry-run start waker 2>&1)"
check "start of a paused waker says it stays paused, and never resumes it by itself" 'echo "$out" | grep -q "paused.*analysts waker resume" && ! echo "$out" | grep -q "^+ .*waker resume"'
rm -rf "$T/feeders/Analysts" "$T/hm/.analysts/secrets/waker.token"

# ---- stop and start tell the truth about daemons this script (and trading) did not start --------------------------------
RT="$T/real"; mkdir -p "$RT/trading/bin" "$RT/feeders/DataFeeder/.venv/bin" "$RT/stubs" "$RT/hm"
cp "$T/stubs/curl" "$RT/stubs/curl"; sed -i.bak 's/case " \$UP "/case " $(cat "$UPFILE") "/' "$RT/stubs/curl"
# trading only knows what it started itself: it stops "feeds", and says "not running" for the rest while they go on
cat > "$RT/trading/bin/trading" <<'EOS'
#!/bin/sh
echo "trading $*" >> "$LOG"
case "$1 $2" in
  "stop feeds") sed -i.bak 's/8701//' "$UPFILE"; echo "feeds: stopped" ;;
  stop*) echo "$2: not running" ;;
  start*) echo "started $2" ;;
esac
EOS
cat > "$RT/feeders/DataFeeder/.venv/bin/datafeeder" <<'EOS'
#!/bin/sh
echo "datafeeder $*" >> "$LOG"
case "$*" in *" stop") [ -n "$STUBBORN" ] || sed -i.bak 's/8703//' "$UPFILE" ;; esac
EOS
chmod +x "$RT/trading/bin/trading" "$RT/feeders/DataFeeder/.venv/bin/datafeeder"
real() { PATH="$RT/stubs:$PATH" HOME="$RT/hm" TRADING_DIR="$RT/trading" FEEDERS_DIR="$RT/feeders" FINNDAEMON_HOME="$RT/home" UPFILE="$RT/up" LOG="$RT/log" "$F" --mode workstation "$@"; }
echo "8701 8703" > "$RT/up"; : > "$RT/log"
out="$(real stop data news 2>&1)"; rc=$?
check "stop: a daemon trading does not know is stopped with its own program, on its home and port" \
  '[ $rc -eq 0 ] && grep -q "^datafeeder --home $RT/home/datafeeder .*--port 8703 stop$" "$RT/log" && ! grep -q 8703 "$RT/up"'
check "stop: one trading did stop is not stopped twice" 'grep -q "^trading stop feeds" "$RT/log" && [ "$(grep -c " stop$" "$RT/log")" -eq 1 ]'
echo "8703" > "$RT/up"; : > "$RT/log"
out="$(STUBBORN=1 real stop data 2>&1)"; rc=$?
check "stop: still answering afterwards is said plainly and exits 1" '[ $rc -eq 1 ] && echo "$out" | grep -q "data: STILL answering on port 8703"'
echo "8703" > "$RT/up"; : > "$RT/log"
out="$(real start data 2>&1)"; rc=$?
check "start: an answering daemon is reported already running; nothing claims to have started it" \
  '[ $rc -eq 0 ] && echo "$out" | grep -q "data: already running on port 8703" && ! grep -q "start data" "$RT/log" && ! echo "$out" | grep -q "started data"'
echo "" > "$RT/up"; : > "$RT/log"
real start data > /dev/null 2>&1
check "start: a daemon that is down is started" 'grep -q "^trading start data$" "$RT/log"'
echo "8703" > "$RT/up"; : > "$RT/log"
real restart data > /dev/null 2>&1
check "restart: stops it for real, then starts it" '! grep -q 8703 "$RT/up" && grep -q "^trading start data$" "$RT/log"'
out="$(real --dry-run stop data 2>&1)"
check "dry run stop: prints, checks and stops nothing" 'echo "$out" | grep -q "^+ .*trading stop data" && ! echo "$out" | grep -q "STILL"'

# ---- v2.0 Server mode: the Workstation's waker is not a Server component (design.md S8) --------------------------------
mkdir -p "$T/sv/stubs"
cat > "$T/sv/stubs/systemctl" <<'EOS'
#!/bin/sh
# `systemctl cat UNIT` succeeds for every unit except finndaemon-waker unless WAKER_UNIT=1; is-active says inactive
if [ "$1" = cat ]; then case "$2" in finndaemon-waker.service) [ "${WAKER_UNIT:-0}" = 1 ]; exit $? ;; *) exit 0 ;; esac; fi
[ "$1" = is-active ] && { echo inactive; exit 3; }
exit 0
EOS
chmod +x "$T/sv/stubs/systemctl"
sv() { PATH="$T/sv/stubs:$T/stubs:$PATH" HOME="$T/hm" FINNDAEMON_CODE_DIR="$T/nocode" FINNDAEMON_HOME="$T/nohome" UP="${UP:-}" "$F" --mode server "$@"; }
out="$(sv --dry-run start 2>&1)"
check "server mode, no waker unit installed: start all does not touch finndaemon-waker" '! echo "$out" | grep -q "finndaemon-waker" && echo "$out" | grep -q "systemctl start finndaemon-eventhub"'
out="$(sv --dry-run stop 2>&1)"
check "server mode, no waker unit installed: stop all does not touch finndaemon-waker" '! echo "$out" | grep -q "finndaemon-waker"'
out="$(sv check 2>&1)"
check "server mode, no waker unit installed: check says SKIP for the waker, never WARN or FAIL" 'echo "$out" | grep -q "^SKIP  waker" && ! echo "$out" | grep -Eq "^(WARN|FAIL)  waker"'
out="$(WAKER_UNIT=1 sv --dry-run start 2>&1)"
check "server mode, waker unit installed (--include analysts): start all still starts it" 'echo "$out" | grep -q "systemctl start finndaemon-waker"'
check "the Server target does not want the waker (design.md S8); the waker unit joins it only when installed" \
  '! grep -q "^Wants=.*finndaemon-waker" "$HERE/../deploy/systemd/finndaemon.target" && grep -q "^WantedBy=finndaemon.target" "$HERE/../deploy/systemd/finndaemon-waker.service"'

if [ -d /proc ] && command -v python3 >/dev/null 2>&1; then
  check "Linux zombie (state Z) in pidfile is treated as down by supervisor.sh" 'python3 - "$T" "$HERE/../deploy/supervisor.sh" <<\PY
import os, subprocess, sys
from pathlib import Path
t, sup = Path(sys.argv[1]) / "zsup", sys.argv[2]
(t / "lib/EventHub/.venv/bin").mkdir(parents=True)
ev = t / "lib/EventHub/.venv/bin/eventhub"
ev.write_text("#!/bin/sh\nexit 0\n"); ev.chmod(0o755)
(t / "var/eventhub").mkdir(parents=True)
(t / "var/run").mkdir(parents=True)
stub = t / "bin"; stub.mkdir()
for c in ("curl", "launchctl"):
    p = stub / c; p.write_text("#!/bin/sh\nexit 1\n"); p.chmod(0o755)
z = subprocess.Popen([sys.executable, "-c", "pass"])
try:
    os.waitid(os.P_PID, z.pid, os.WEXITED | os.WNOWAIT)
    (t / "var/run/events.pid").write_text(f"{z.pid}\n")
    env = {**os.environ, "PATH": str(stub) + ":" + os.environ.get("PATH", "")}
    r = subprocess.run(["bash", sup, "--prefix", str(t), "status", "events"], capture_output=True, text=True, env=env)
    assert r.returncode != 0 and "down" in r.stdout, (r.returncode, r.stdout, r.stderr)
finally:
    z.wait()
PY'
fi

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
