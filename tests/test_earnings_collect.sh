#!/usr/bin/env bash
# tests/test_earnings_collect.sh: offline tests for earnings_collect.sh
# Stubs the DataFeeder CLI under a throwaway CODE_DIR; never touches /opt,
# live daemons, crontab or real DataFeeder code. Bash 3.2 compatible.
# Run: bash tests/test_earnings_collect.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME FINNDAEMON_CODE_DIR
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$ROOT/deploy/earnings_collect.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/ecoltest.XXXXXX")"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# fresh ID: isolated FINNDAEMON_HOME + stub datafeeder. Sets HOME_T, CODE_T,
# CALLS_T. The stub appends its full arg list to $DF_CALLS (one line/call);
# with DF_FAIL=1 the `earnings collect` subcommand exits non-zero.
HOME_T=""; CODE_T=""; CALLS_T=""
fresh() {
  local n="$1"
  HOME_T="$T/$n/home"; CODE_T="$T/$n/code"; CALLS_T="$T/$n/calls"
  mkdir -p "$HOME_T" "$CODE_T/DataFeeder/.venv/bin"
  : > "$CALLS_T"
  cat > "$CODE_T/DataFeeder/.venv/bin/datafeeder" <<'EOF'
#!/bin/sh
# Stub DataFeeder CLI for tests (never the real /opt binary).
: "${DF_CALLS:?DF_CALLS unset}"
printf '%s\n' "$*" >> "$DF_CALLS"
case "$*" in
  *"earnings"*"collect"*)
    [ "${DF_FAIL:-0}" = 1 ] && exit 1
    ;;
esac
exit 0
EOF
  chmod +x "$CODE_T/DataFeeder/.venv/bin/datafeeder"
}
# run ARGS...: env-washes the script (stub code dir, isolated home, DF_CALLS).
run() {
  FINNDAEMON_HOME="$HOME_T" DF_CALLS="$CALLS_T" \
    bash "$SCRIPT" --code-dir "$CODE_T" "$@"
}
# cmd STR: print the subcommand keyword of a datafeeder call line.
cmd() { case "${1:-}" in
  *earnings*collect*) echo collect ;;
  *stop)              echo stop ;;
  *start)             echo start ;;
  *)                  echo other ;;
esac; }
c1() { cmd "$(sed -n 1p "$CALLS_T")"; }
c2() { cmd "$(sed -n 2p "$CALLS_T")"; }
c3() { cmd "$(sed -n 3p "$CALLS_T")"; }

echo "# earnings_collect.sh: dry run"
fresh dryrun
out="$(run --dry-run 2>&1)"; rc=$?
check "dry-run exits 0" '[ $rc -eq 0 ]'
check "dry-run prints the plan" \
  'echo "$out" | grep -q "dry run: earnings collect"'
check "dry-run says nothing was stopped/started" \
  'echo "$out" | grep -q "nothing was stopped"'
check "dry-run: stub datafeeder records no stop/start/collect" \
  '[ ! -s "$CALLS_T" ]'
check "dry-run: takes no lock (lockfile not created)" \
  '[ ! -e "$HOME_T/screener/instances/paper/run/ticker_fetch.lock" ]'
check "dry-run: writes no log (say not called)" \
  '[ ! -e "$HOME_T/screener/instances/paper/logs/earnings_collect.log" ]'
check "dry-run plan shows --provider nasdaq after universe, before days-back" \
  'echo "$out" | grep -q -- "--list universe --provider nasdaq --days-back 7"'
check "dry-run plan ties --days-ahead to value 120, then --json" \
  'echo "$out" | grep -A1 -- "--days-ahead" | grep -q "120" && \
   echo "$out" | grep -q -- "--json"'
check "dry-run plan pins flock -w 900 9" \
  'echo "$out" | grep -q "flock -w 900 9"'

echo "# earnings_collect.sh: normal run (stop -> collect -> start)"
fresh normal
run >/dev/null 2>&1; rc=$?
check "normal run exits 0" '[ $rc -eq 0 ]'
check "normal run: stub datafeeder called exactly 3 times" \
  '[ "$(wc -l < "$CALLS_T")" -eq 3 ]'
check "call 1 is datafeeder stop" '[ "$(c1)" = stop ]'
check "call 2 is earnings collect" '[ "$(c2)" = collect ]'
check "call 3 is datafeeder start (via EXIT trap)" '[ "$(c3)" = start ]'
check "collect call has --provider nasdaq after universe" \
  'grep -q -- "--list universe --provider nasdaq --days-back 7" "$CALLS_T"'
check "collect call carried the exact flags" \
  'grep -q -- "--list universe --provider nasdaq --days-back 7" "$CALLS_T" && \
    grep -q -- "--days-ahead 120 --json" "$CALLS_T"'
check "order is stop, collect, start" \
  '[ "$(c1)$(c2)$(c3)" = stopcollectstart ]'

echo "# earnings_collect.sh: failed collect still runs start"
fresh fail
DF_FAIL=1 run >/dev/null 2>&1; rc=$?
check "failed collect exits non-zero" '[ $rc -ne 0 ]'
check "failed collect: stub called stop then collect" \
  '[ "$(c1)" = stop ] && [ "$(c2)" = collect ]'
check "EXIT trap guarantee: start ran after the failure" '[ "$(c3)" = start ]'
check "collect failure logged" \
  'grep -q "earnings collect: FAILED" \
    "$HOME_T/screener/instances/paper/logs/earnings_collect.log"'

echo "# earnings_collect.sh: lock contention (flock -w)"
fresh lock
RUNDIR="$HOME_T/screener/instances/paper/run"
LOCKF="$RUNDIR/ticker_fetch.lock"
mkdir -p "$RUNDIR"
# Hold the stub lock in a background holder longer than the script waits.
ready="$T/lock_ready"
(
  exec 9>"$LOCKF"
  flock -n 9 || exit 1
  : > "$ready"
  sleep 3
) &
holder=$!
i=0
while [ ! -e "$ready" ] && [ $i -lt 50 ]; do
  i=$((i + 1)); sleep 0.1
done
check "lock holder acquired the stub lock" '[ -e "$ready" ]'
EARNINGS_FLOCK_WAIT=1 run >/dev/null 2>&1; rc=$?
wait "$holder" 2>/dev/null
check "contended run exits non-zero (flock -w timed out)" \
  '[ $rc -ne 0 ]'
check "contended run does NOT proceed unlocked (no datafeeder calls)" \
  '[ ! -s "$CALLS_T" ]'

echo "# earnings_collect.sh: lock wait-then-acquire (flock -w)"
fresh lockwait
RUNDIR="$HOME_T/screener/instances/paper/run"
LOCKF="$RUNDIR/ticker_fetch.lock"
mkdir -p "$RUNDIR"
# Hold the lock, release after ~1s; the script should wait then acquire.
(
  exec 9>"$LOCKF"
  flock -n 9 || exit 1
  sleep 1
) &
holder=$!
EARNINGS_FLOCK_WAIT=10 run >/dev/null 2>&1; rc=$?
wait "$holder" 2>/dev/null
check "wait-then-acquire exits 0" '[ $rc -eq 0 ]'
check "wait-then-acquire: ran stop/collect/start (did not skip)" \
  '[ "$(c1)" = stop ] && [ "$(c2)" = collect ] && [ "$(c3)" = start ]'

echo "# earnings_collect.sh: unknown flag"
fresh badflag
out="$(run --bogus 2>&1)"; rc=$?
check "unknown flag exits 2" '[ $rc -eq 2 ]'
check "unknown flag prints an error" \
  'echo "$out" | grep -q "unknown argument"'
check "unknown flag: stub datafeeder not called" \
  '[ ! -s "$CALLS_T" ]'

echo "# earnings_collect.sh: log file location"
fresh log
run >/dev/null 2>&1; rc=$?
LOGF="$HOME_T/screener/instances/paper/logs/earnings_collect.log"
check "normal run exits 0" '[ $rc -eq 0 ]'
check "log written at the expected path" '[ -f "$LOGF" ]'
check "log is non-empty" '[ -s "$LOGF" ]'
check "log records the collect start line" \
  'grep -q "earnings collect: start" "$LOGF"'
check "log does not mention a token" '! grep -qi "token" "$LOGF"'

echo "# earnings_collect.sh: sanity on the script itself"
check "script is executable and parses" \
  '[ -x "$SCRIPT" ] && bash -n "$SCRIPT"'
check "script references the same lock as ticker_fetch" \
  'grep -q "ticker_fetch.lock" "$SCRIPT"'
check "script uses the documented collect flags" \
  'grep -q -- "--list universe" "$SCRIPT" && \
    grep -q -- "--days-back 7" "$SCRIPT" && \
    grep -q -- "--days-ahead 120" "$SCRIPT"'

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
