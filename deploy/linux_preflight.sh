#!/usr/bin/env bash
# Read-only preflight of a Linux install (mode C; design.md 4.14, D54/D55).
# Changes nothing: no sudo, no apt-get, no pg_ctlcluster, no install. Only
# reports the state of the host so the owner can decide.
#   linux_preflight.sh [--mode C] [--backup-dir DIR] [--min-disk-gb N]
#   (also: bin/finndaemon doctor --mode C [--min-disk-gb N])
#   --min-disk-gb N   WARN (never FAIL) when less than N GB are free on the
#                     prefix disk or the PostgreSQL data disk. No default.
# Rows: PASS | WARN | FAIL | INFO, then `result:`; exit 1 only on FAIL.
# The old-home migration plan is printed, never run.
# Environment for tests: INFRA_UNAME_S, INFRA_OPT_ROOT (/opt), PYTHON (python3.12),
#   PORTS, PORTS_DOWN (space-separated busy ports), HOME, PGPORT.
# Bash 3.2 compatible.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
MODE=C; BK=""; MINGB=""; HAVE_MINGB=0
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) MODE="${2:-}"; shift ;;
    --backup-dir) BK="${2:-}"; shift ;;
    --min-disk-gb) MINGB="${2:-}"; HAVE_MINGB=1; "$HERE/mindisk.sh" validate "$MINGB" 2>/dev/null || exit 2; HAVE_MINGB=1; [ $# -lt 2 ] || shift ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "linux_preflight: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
[ "$MODE" = C ] || { echo "linux_preflight: only --mode C is built (Linux: Server and Workstation on this host)" >&2; exit 2; }
OPT="${INFRA_OPT_ROOT:-/opt}"; UN="${INFRA_UNAME_S:-$(uname -s)}"
VER="$(head -n 1 "$HERE/../share/VERSION" 2>/dev/null)"; [ -n "$VER" ] || VER="X"
SRV="$OPT/FinnDaemon-${VER}"; LINK="$OPT/FinnDaemon"; WS="$HOME/FinnDaemon"
# ports of design.md 4.1 (DataFeeder 8703, NewsFeeder 8701, EventHub 8704,
# Screener 8705, Desk intake 8706, Registrar-Hub 8707, Predictor 8708,
# private EventHub 8714) and live instances (+100)
PORTS="${PORTS:-8701 8703 8704 8705 8706 8707 8708 8714 8801 8803 8804 8805}"
P=0; W=0; F=0
row() { printf '%-5s %-16s %s\n' "$1" "$2" "$3"; case "$1" in PASS) P=$((P + 1)) ;; WARN) W=$((W + 1)) ;; FAIL) F=$((F + 1)) ;; esac; }
have() { command -v "$1" >/dev/null 2>&1; }

echo "Linux preflight, mode C (read-only)"
printf '%-5s %-16s %s\n' result item detail
if [ "$UN" = Linux ]; then row PASS os "Linux"; else row FAIL os "this is $UN: the Linux path is for Linux"; fi
PYB="${PYTHON:-python3.12}"
if have "$PYB"; then
  v="$("$PYB" -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null)"
  if [ "$v" = 3.12 ]; then row PASS python3.12 "$(command -v "$PYB")"; else row FAIL python3.12 "$(command -v "$PYB") is Python ${v:-?}, not 3.12"; fi
else row FAIL python3.12 "not found (owner step: install python3.12; nothing is installed for you)"; fi
if have git; then row PASS git "$(command -v git)"; else row FAIL git "not found (owner step: install git)"; fi
if have curl; then row PASS curl "$(command -v curl)"; else row FAIL curl "not found (owner step: install curl; needed for the Proxy)"; fi
# PostgreSQL: installed packages and reachability (read-only calls)
pgv=""
if command -v dpkg >/dev/null 2>&1; then
  for p in postgresql-17 postgresql-16 postgresql-15 postgresql-14; do
    if dpkg -s "$p" >/dev/null 2>&1; then pgv="$p"; break; fi
  done
fi
if [ -n "$pgv" ]; then row PASS postgresql "$pgv installed"; else row WARN postgresql "no postgresql-N package (owner step: install postgresql-17; nothing is installed for you)"; fi
if have pg_isready && pg_isready -q -h localhost -p "${PGPORT:-5432}" 2>/dev/null; then row PASS pg-reachable "answering on localhost:${PGPORT:-5432}"; else row WARN pg-reachable "not answering on localhost:${PGPORT:-5432} (on demand by design: bin/finndaemon pg start)"; fi
# ports
for p in $PORTS; do
  if have lsof; then
    o="$(lsof -nP -iTCP:"$p" -sTCP:LISTEN 2>/dev/null | awk 'NR == 2 { print $1 " pid " $2 }')"
    if [ -n "$o" ]; then row WARN "port-$p" "in use by $o (a live daemon? a new daemon cannot start on this port until it is stopped; nothing is stopped for you)"; else row PASS "port-$p" "free"; fi
  else row WARN "port-$p" "lsof not found: cannot tell"; fi
done
# disk (reported, no threshold)
fk="$(df -k "$HOME" 2>/dev/null | awk 'NR == 2 { print $4 }')"; [ -n "$fk" ] && row PASS disk "$((fk / 1024 / 1024)) GiB free where $HOME is (reported only; no minimum is defined)" || row WARN disk "could not read free space"
if [ "$HAVE_MINGB" = 1 ]; then
  pgd=""
  "$HERE/mindisk.sh" rows "$MINGB" "prefix=$SRV" ${pgd:+"postgres=$pgd"} 2>/dev/null
fi
# sudo and /opt: availability only, never run
if have sudo; then row PASS sudo "present (used once, with your approval, to create $SRV; never run by this check)"; else row FAIL sudo "not found: the Server prefix under $OPT cannot be created"; fi
if [ -d "$OPT" ] && [ -w "$OPT" ]; then row PASS opt "$OPT is writable by you (no sudo needed)"; elif [ -d "$OPT" ]; then row PASS opt "$OPT exists, owned by root: one sudo step creates $SRV"; else row WARN opt "$OPT does not exist (the sudo step would create it)"; fi
# existing new-layout installs
if [ -e "$SRV" ]; then row WARN prefix "$SRV already exists (an install re-run keeps what exists)"; else row PASS prefix "$SRV is free"; fi
if [ -L "$LINK" ]; then row WARN link "$LINK points at $(readlink "$LINK") (an install beside it never flips it; ./setup.sh upgrade does)"; elif [ -e "$LINK" ]; then row FAIL link "$LINK exists and is not a symlink"; fi
[ -e "$WS" ] && row WARN ws-prefix "$WS already exists (kept)" || row PASS ws-prefix "$WS is free"
# live installs of the old layout: REPORT, never touched
echo; echo "existing live installs (reported only; nothing here is read into, moved, stopped or changed)"
found=0
for h in .finn .analysts .registrar .eventhub-local .findaemon .trading; do
  if [ -d "$HOME/$h" ]; then found=1; printf 'FOUND %-16s %s (%s)\n' "~/$h" "$HOME/$h" "$(du -sk "$HOME/$h" 2>/dev/null | awk '{ printf "%.1f MiB", $1 / 1024 }')"; fi
done
tab="$(crontab -l 2>/dev/null)"
if printf '%s\n' "$tab" | grep -q 'findaemon:daily_after_close\|daily_after_close'; then found=1; echo "FOUND crontab         a daily schedule entry (daily_after_close) is installed: it keeps running at its time; remove it yourself only when you move the schedule"; fi
if have systemctl; then l="$(systemctl list-units --user 2>/dev/null | grep -i 'finn\|findaemon' | tr '\n' ' ')"; [ -z "$l" ] || { found=1; echo "FOUND systemd-user    running services: $l"; }; fi
[ "$found" = 1 ] || echo "none found"
echo; echo "result: $P PASS, $W WARN, $F FAIL"
# the migration plan: printed, never run
bk="${BK:-<--backup-dir>}"
if [ "$found" = 1 ]; then
  echo; echo "old-home migration plan (printed for you; mode C keeps the Workstation homes in $WS/var and the Server data in $SRV/var; a live install keeps working where it is until you copy)"
  for spec in ".analysts:analysts:$WS/var/analysts:ANALYSTS_HOME" ".registrar:registrar:$WS/var/registrar:REGISTRAR_HOME" ".finn:finn:$WS/var/finn:FINN_HOME" \
              ".eventhub-local:eventhub-local:$WS/var/eventhub-local:" ".findaemon:findaemon:$SRV/var:FINNDAEMON_HOME"; do
    h="${spec%%:*}"; spec="${spec#*:}"; name="${spec%%:*}"; spec="${spec#*:}"; dest="${spec%%:*}"; var="${spec#*:}"
    [ -d "$HOME/$h" ] || continue
    echo "  $HOME/$h  ->  $dest"
    echo "     backup:  mkdir -p -m 700 $bk/old-homes && cp -a $HOME/$h $bk/old-homes/$name"
    echo "     copy:    mkdir -p $dest && cp -a $HOME/$h/. $dest/"
    echo "     verify:  diff -r $HOME/$h $dest"
    if [ -n "$var" ]; then echo "     or keep it in place:  export $var=$HOME/$h"; elif [ "$h" = .eventhub-local ]; then echo "     or keep it in place:  setup.sh --local-hub-home $HOME/$h"; fi
  done
  echo "  stop the old daemons before copying their databases; the backup copies hold tokens and connection strings: keep $bk mode 700"
fi
[ "$F" -eq 0 ]
