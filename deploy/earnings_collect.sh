#!/usr/bin/env bash
# earnings_collect.sh — WP6 (2026-12-22): collect earnings for the screener
# universe via DataFeeder. Stops DataFeeder, runs
# `datafeeder earnings collect --list universe --days-back 7 --days-ahead
# 120 --json`, then restarts DataFeeder. An EXIT trap guarantees
# `datafeeder start` always runs even if collect fails; the script exits
# non-zero when collect fails. Takes the same single-writer lock as the hourly
# ticker fetch job ($RUNDIR/ticker_fetch.lock, flock -w up to 900s) so the two
# jobs never run together. Safe to run by hand. Never prints a token.
# D84 (2026-12-22): collect passes --provider nasdaq.
# EODHD /api/calendar/earnings returned HTTP 403 on the EOD-prices tier, so
# the earnings calendar comes from Nasdaq. eodhd stays the only enabled
# bars provider.
set -u
FINNDAEMON_HOME="${FINNDAEMON_HOME:-$HOME/.findaemon}"
CODE_DIR="${FINNDAEMON_CODE_DIR:-$HOME/FinnancialDaemon}"
INSTANCE="${FINNDAEMON_INSTANCE:-paper}"
DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --home) FINNDAEMON_HOME="$2"; shift 2 ;;
    --code-dir) CODE_DIR="$2"; shift 2 ;;
    --instance) INSTANCE="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    *) echo "earnings_collect: unknown argument: $1" >&2; exit 2 ;;
  esac
done
DF="$CODE_DIR/DataFeeder/.venv/bin/datafeeder"
DF_HOME="$FINNDAEMON_HOME/datafeeder"
SC_HOME="$FINNDAEMON_HOME/screener"
LOGDIR="$SC_HOME/instances/$INSTANCE/logs"
RUNDIR="$SC_HOME/instances/$INSTANCE/run"
LOG="$LOGDIR/earnings_collect.log"
[ -x "$DF" ] || {
  echo "earnings_collect: datafeeder CLI is missing under $CODE_DIR" >&2
  exit 1; }
mkdir -p "$LOGDIR" "$RUNDIR"
say() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG"; }
start_df() {
  "$DF" --home "$DF_HOME" --instance "$INSTANCE" start >>"$LOG" 2>&1
}
if [ "$DRY" = 1 ]; then
  printf 'dry run: earnings collect (would not lock, stop or start)\n'
  printf '  home: %s\n' "$FINNDAEMON_HOME"
  printf '  code-dir: %s\n' "$CODE_DIR"
  printf '  instance: %s\n' "$INSTANCE"
  printf '  datafeeder: %s\n' "$DF"
  printf '  datafeeder home: %s\n' "$DF_HOME"
  printf '  command: %s --home %s --instance %s \\\n' \
    "$DF" "$DF_HOME" "$INSTANCE"
  ec_cmd='    earnings collect --list universe --provider nasdaq'
  printf '%s --days-back 7 --days-ahead \\\n' "$ec_cmd"
  printf '    120 \\\n'
  printf '    --json\n'
  printf '  log: %s\n' "$LOG"
  printf '  rundir: %s\n' "$RUNDIR"
  printf '  lock: %s (flock -w %s 9, not taken in dry run)\n' \
    "$RUNDIR/ticker_fetch.lock" "${EARNINGS_FLOCK_WAIT:-900}"
  ec_seq='  sequence: datafeeder stop -> earnings collect -> '
  printf '%sdatafeeder start\n' "$ec_seq"
  printf '  (exit 0: nothing was stopped, collected or started)\n'
  exit 0
fi
exec 9>"$RUNDIR/ticker_fetch.lock"
flock -w "${EARNINGS_FLOCK_WAIT:-900}" 9 || {
  rc=$?
  say "earnings collect: LOCK FAILED (rc=$rc)"
  exit "$rc"; }
say "earnings collect: start"
rc=0
trap '
  start_df
  sr=$?
  if [ "$sr" -ne 0 ]; then
    say "earnings collect: start FAILED (rc=$sr)"
    [ "$rc" -eq 0 ] && rc=$sr
  fi
  exit "$rc"
' EXIT
"$DF" --home "$DF_HOME" --instance "$INSTANCE" stop >>"$LOG" 2>&1 || {
  rc=$?
  say "earnings collect: stop FAILED (rc=$rc)"
}
if [ "$rc" -eq 0 ]; then
  "$DF" --home "$DF_HOME" --instance "$INSTANCE" earnings collect \
    --list universe --provider nasdaq --days-back 7 --days-ahead 120 --json \
    >>"$LOG" 2>&1 || rc=$?
  if [ "$rc" -ne 0 ]; then
    say "earnings collect: FAILED (rc=$rc)"
  fi
fi
exit "$rc"
