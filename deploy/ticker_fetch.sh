#!/usr/bin/env bash
# ticker_fetch.sh — D71/D73 + D75 (2026-12-20/21): fetch bars and news for
# PENDING screener ticker requests. Before the stop->lookup batch, a read-only
# REST check against DataFeeder skips any symbol already in a list (universe,
# priority, benchmarks) or already holding >= requests.min_bars bars. Only
# symbols in no list and short of bars go through the single-writer
# stop->lookup+watch->start batch. Screener never calls another component's
# CLI (R2/R4): this job lives at the installer/OS layer, reads `screener
# requests list`, and finishes `screener coverage`, which settles requests
# whose data now exists. Approval (adding the symbol to a screened list) stays
# manual — the owner's (A6).
#
# Scheduled by the installer (cron line tagged finndaemon:screener-fetch,
# hourly; systemd finndaemon-screener-fetch.timer on systemd hosts).
# Safe to run by hand. Exit 0 always unless the screener CLI itself is broken;
# one bad symbol does not stop the batch.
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
    *) echo "ticker_fetch: unknown argument: $1" >&2; exit 2 ;;
  esac
done
SC="$CODE_DIR/Screener/.venv/bin/screener"
DF="$CODE_DIR/DataFeeder/.venv/bin/datafeeder"
NF="$CODE_DIR/NewsFeeder/.venv/bin/newsfeeder"
SC_HOME="$FINNDAEMON_HOME/screener"
DF_HOME="$FINNDAEMON_HOME/datafeeder"
NF_HOME="$FINNDAEMON_HOME/newsfeeder"
LOGDIR="$SC_HOME/instances/$INSTANCE/logs"
RUNDIR="$SC_HOME/instances/$INSTANCE/run"
LOG="$LOGDIR/ticker_fetch.log"
STATE="$RUNDIR/ticker_fetched.txt"
PY="${PYTHON:-python3}"
[ -x "$SC" ] && [ -x "$DF" ] && [ -x "$NF" ] || {
  echo "ticker_fetch: a component CLI is missing under $CODE_DIR" >&2
  exit 1; }
mkdir -p "$LOGDIR" "$RUNDIR"
say() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$LOG"; }
exec 9>"$RUNDIR/ticker_fetch.lock"
flock -n 9 || exit 0  # another fetch is running: skip
touch "$STATE"

# D75: read-only DataFeeder REST inputs (token value never printed or logged).
DF_BASE="$("$SC" --home "$SC_HOME" --instance "$INSTANCE" config show \
  2>>"$LOG" | awk -v k="datafeeder.url" '$1==k {print $2; exit}')"
[ -z "$DF_BASE" ] && DF_BASE="http://127.0.0.1:8703"
MIN_BARS="$("$SC" --home "$SC_HOME" --instance "$INSTANCE" config show \
  2>>"$LOG" | awk -v k="requests.min_bars" '$1==k {print $2; exit}')"
case "$MIN_BARS" in ''|unset) MIN_BARS="0" ;; esac
DF_TOKEN=""
while read -r tf; do
  [ -n "$tf" ] || continue
  [ -r "$tf" ] || continue
  [ "$(head -c3 "$tf" 2>/dev/null)" = "df_" ] && {
    DF_TOKEN="$(cat "$tf")"; break; }
# -L: in a mode-C prefix var/<c>/secrets is a symlink to etc/secrets/<c>;
# without -L the token scan finds nothing and the D75 skip never triggers.
done < <(find -L "$FINNDAEMON_HOME" -type f -name '*.token' \
  -path '*/secrets/*' 2>/dev/null)

# D75: one REST pass for list names, one for members, one for symbol bars.
LISTED=""; SYMBARS=""
if [ -n "$DF_TOKEN" ]; then
  AUTH="Authorization: Bearer $DF_TOKEN"
  LISTED="$(curl -s -m 5 -H "$AUTH" "$DF_BASE/v1/lists" 2>/dev/null \
    | "$PY" -c 'import sys,json
for l in json.load(sys.stdin).get("lists",[]):
    print(l.get("name",""))' 2>/dev/null)"
  : > "$RUNDIR/listed_symbols.txt"
  for ln in $LISTED; do
    [ -n "$ln" ] || continue
    curl -s -m 5 -H "$AUTH" "$DF_BASE/v1/lists/$ln" 2>/dev/null \
      | "$PY" -c 'import sys,json
for s in json.load(sys.stdin).get("symbols",[]):
    print(s.get("symbol",""))' 2>/dev/null
  done >> "$RUNDIR/listed_symbols.txt"
  LISTED="$(sort -u "$RUNDIR/listed_symbols.txt" 2>/dev/null | tr '\n' ' ')"
  SYMBARS="$(curl -s -m 5 -H "$AUTH" "$DF_BASE/v1/symbols" 2>/dev/null \
    | "$PY" -c 'import sys,json
for s in json.load(sys.stdin).get("symbols",[]):
    print(s.get("symbol",""), s.get("bars",0))' 2>/dev/null)"
fi

# D75: return 0 (skip fetch) when the symbol is listed or has enough bars.
skip_symbol() {
  local sym="$1"
  [ -z "$DF_TOKEN" ] && return 1
  if [ -n "$LISTED" ]; then
    case " $LISTED " in
      *" $sym "*) return 0 ;;
    esac
  fi
  if [ -n "$SYMBARS" ] && [ "$MIN_BARS" -gt 0 ] 2>/dev/null; then
    local b
    b="$(printf '%s\n' "$SYMBARS" | awk -v s="$sym" '$1==s {print $2; exit}')"
    [ -n "$b" ] && [ "$b" -ge "$MIN_BARS" ] 2>/dev/null && return 0
  fi
  return 1
}

pending="$("$SC" --home "$SC_HOME" --instance "$INSTANCE" \
  --json requests list 2>>"$LOG" | "$PY" -c 'import sys, json
try: d = json.load(sys.stdin)
except ValueError: sys.exit(0)
rows = d if isinstance(d, list) else d.get("requests", [])
print("\n".join(r["symbol"] for r in rows
  if isinstance(r, dict) and r.get("state") == "pending"))' 2>>"$LOG")" \
  || pending=""
[ -z "$pending" ] && { say "no pending requests"; exit 0; }
todo=()
while IFS= read -r sym; do
  [ -n "$sym" ] || continue
  grep -qxF -- "$sym" "$STATE" && continue
  if skip_symbol "$sym"; then
    say "skip $sym: listed or bars >= $MIN_BARS"
    continue
  fi
  todo+=("$sym")
done <<EOF
$pending
EOF
[ ${#todo[@]} -eq 0 ] && { say "nothing new to fetch"; exit 0; }
say "fetching: ${todo[*]}"
if [ "$DRY" = 1 ]; then
  say "(dry run: nothing was stopped, fetched or started)"
  exit 0; fi
"$DF" --home "$DF_HOME" --instance "$INSTANCE" stop >>"$LOG" 2>&1
"$NF" --home "$NF_HOME" --instance "$INSTANCE" stop >>"$LOG" 2>&1
for sym in "${todo[@]}"; do
  "$DF" --home "$DF_HOME" --instance "$INSTANCE" lookup "$sym" --yes \
    >>"$LOG" 2>&1 \
    && "$DF" --home "$DF_HOME" --instance "$INSTANCE" watch add "$sym" \
    >>"$LOG" 2>&1 \
    || say "datafeeder: $sym FAILED (see above)"
  "$NF" --home "$NF_HOME" --instance "$INSTANCE" watch add "$sym" \
    >>"$LOG" 2>&1
  "$NF" --home "$NF_HOME" --instance "$INSTANCE" lookup "$sym" >>"$LOG" 2>&1 \
    || say "newsfeeder: $sym lookup FAILED (see above)"
  printf '%s\n' "$sym" >> "$STATE"
done
"$DF" --home "$DF_HOME" --instance "$INSTANCE" start >>"$LOG" 2>&1
"$NF" --home "$NF_HOME" --instance "$INSTANCE" start >>"$LOG" 2>&1
"$SC" --home "$SC_HOME" --instance "$INSTANCE" coverage >>"$LOG" 2>&1 \
  || say "coverage failed"
say "done: ${todo[*]}"
exit 0
