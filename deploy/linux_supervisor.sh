#!/usr/bin/env bash
# linux_supervisor.sh: the `finndaemon` pidfile supervisor for Linux modes B
# and C (design.md 4.14; D55). Reached as `bin/finndaemon --prefix P
# start|stop|status|check|logs [SERVICE...]` (a copy inside an installed
# prefix needs no --prefix; it is share/libexec/supervisor.sh). On-demand,
# never at login; no login linger is needed. Bash 3.2 compatible.
#
#   Server part       /opt/FinnDaemon-<version> (symlink /opt/FinnDaemon)
#   Workstation part  $HOME/FinnDaemon
#   Services          the supervisor starts each daemon with nohup, writes a
#                     pid file in <prefix>/var/run, logs to <prefix>/var/log,
#                   and health-checks /v1/health before the next service
# Services, in start order:  postgres events events-local data news screener
#   registrar-hub predictor desk proxy      (stop is the reverse)
#   postgres      PostgreSQL on demand (pgdemand.sh; no apt). start leaves a
#                  server that is already running alone; stop stops only a
#                  server THIS supervisor started (marker var/run/postgres.started).
#   events        EventHub 8704      events-local  private EventHub (instance local) 8714
#   data DataFeeder 8703     news NewsFeeder 8701     screener 8705  registrar-hub 8707  desk 8706  predictor 8708  proxy (only when installed)
# Each daemon is started directly: no systemd, no launchd, no login agents.
# pid file PREFIX/var/run/<service>.pid, log PREFIX/var/log/<service>.log.
# stop sends SIGTERM and verifies the process is gone (never kill -9).
# Jobs are not installed here: the owner uses systemd --user timers, or runs
# the jobs themselves.
#
# Options: --prefix P  --ws-prefix W (default $HOME/FinnDaemon)  --dry-run  --backup-dir D (for the backup job)
# Environment: EVENTS_PORT DATA_PORT NEWS_PORT SCREENER_PORT HUB_PORT DESK_PORT PREDICTOR_PORT LOCAL_HUB_PORT,
#   FINNDAEMON_WAIT_S (30), INFRA_UID
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SRV="${FINNDAEMON_PREFIX:-}"; WS="${FINNDAEMON_WS_PREFIX:-$HOME/FinnDaemon}"
DRY=0; BK=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) SRV="${2:-}"; shift ;; --ws-prefix) WS="${2:-}"; shift ;;
    --dry-run) DRY=1 ;; --backup-dir) BK="${2:-}"; shift ;;
    -h|--help) sed -n '3,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) break ;;
  esac
  shift
done
CMD="${1:-}"; [ $# -eq 0 ] || shift
die() { echo "finndaemon: $*" >&2; exit 2; }
[ -n "$SRV" ] || die "the Server prefix is needed: --prefix /opt/FinnDaemon-<version> (or FINNDAEMON_PREFIX)"
[ -d "$SRV" ] || die "$SRV does not exist: install first (./setup.sh --mode C --dry-run shows the plan)"
CODE="$SRV/lib"; HV="$SRV/var"; WV="$WS/var"
RUN="$HV/run"; LOGD="$HV/log"
WAIT_S="${FINNDAEMON_WAIT_S:-30}"
LA="${INFRA_LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}"; UIDN="${INFRA_UID:-$(id -u)}"

EVENTS_PORT="${EVENTS_PORT:-8704}"; DATA_PORT="${DATA_PORT:-8703}"
NEWS_PORT="${NEWS_PORT:-8701}"; SCREENER_PORT="${SCREENER_PORT:-8705}"
HUB_PORT="${HUB_PORT:-8707}"; DESK_PORT="${DESK_PORT:-8706}"; PREDICTOR_PORT="${PREDICTOR_PORT:-8708}"
LOCAL_HUB_PORT="${LOCAL_HUB_PORT:-8714}"
ALL="postgres events events-local data news screener registrar-hub predictor desk proxy"
FAILED=0

# ---- the table of services -----------------------------------------------------------------
port_of() { case "$1" in events) echo "$EVENTS_PORT" ;; events-local) echo "$LOCAL_HUB_PORT" ;; data) echo "$DATA_PORT" ;; news) echo "$NEWS_PORT" ;; screener) echo "$SCREENER_PORT" ;; registrar-hub) echo "$HUB_PORT" ;; predictor) echo "$PREDICTOR_PORT" ;; desk) echo "$DESK_PORT" ;; *) echo "" ;; esac; }
exe_of() { case "$1" in events|events-local) echo "$CODE/EventHub/.venv/bin/eventhub" ;; data) echo "$CODE/DataFeeder/.venv/bin/datafeeder" ;; news) echo "$CODE/NewsFeeder/.venv/bin/newsfeeder" ;;
  screener) echo "$CODE/Screener/.venv/bin/screener" ;; registrar-hub) echo "$CODE/Registrar/.venv/bin/registrar" ;; predictor) echo "$CODE/Predictor/.venv/bin/predictor" ;;
  desk) echo "$CODE/Desk/.venv/bin/desk" ;; proxy) echo "$CODE/Proxy/.venv/bin/finnproxy" ;; esac; }
home_of() { case "$1" in events-local) echo "$WS/var/eventhub-local" ;; events) echo "$HV/eventhub" ;; data) echo "$HV/datafeeder" ;; news) echo "$HV/newsfeeder" ;; registrar-hub) echo "$HV/registrar-hub" ;; desk) echo "$HV/desk" ;; predictor) echo "$HV/predictor" ;; proxy) echo "$HV/proxy" ;; *) echo "$HV/$1" ;; esac; }
argv_of() {   # sets ARGV (the command after the executable)
  local h; h="$(home_of "$1")"
  case "$1" in
    events|data|news) ARGV=(--home "$h" run) ;;
    events-local) ARGV=(--home "$h" --instance local --port "$LOCAL_HUB_PORT" run) ;;
    screener|predictor|desk|proxy) ARGV=(--home "$h" serve) ;;
    registrar-hub) ARGV=(--plane hub serve) ;;
  esac
}
installed() { case "$1" in postgres) return 0 ;; esac; [ -x "$(exe_of "$1")" ] && [ -d "$(home_of "$1")" ]; }
pidfile() { echo "$RUN/$1.pid"; }
logfile() { echo "$LOGD/$1.log"; }
not_zombie() { local s; [ -r "/proc/$1/stat" ] || return 0; s="$(cat "/proc/$1/stat" 2>/dev/null)" || return 0; s="${s##*) }"; [ "${s%% *}" != Z ]; }
pid_alive() { local f p; f="$(pidfile "$1")"; [ -f "$f" ] || return 1; p="$(head -n 1 "$f" 2>/dev/null)"; case "$p" in ''|*[!0-9]*) return 1 ;; esac; kill -0 "$p" 2>/dev/null && not_zombie "$p"; }
pid_of() { head -n 1 "$(pidfile "$1")" 2>/dev/null; }

# ---- health -------------------------------------------------------------------
health() {   # the "status" word of /v1/health (public), or "-"
  local p; p="$(port_of "$1")"; [ -n "$p" ] || { echo "-"; return; }
  curl -s -m 4 "http://127.0.0.1:$p/v1/health" 2>/dev/null | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin); w=d.get("status","-")
    # each daemon says "up" in its own word: the Registrar-Hub is always "analysis_not_advice"
    # (its health body adds healthy: true), the Desk says "ok"
    if (sys.argv[1] == "registrar-hub" and w == "analysis_not_advice" and d.get("healthy") is True) or (sys.argv[1] == "desk" and w == "ok"): w = "ready"
    print(w)
except Exception: print("-")' "$1" 2>/dev/null || echo "-"
}

# ---- PostgreSQL on demand (same marker file logic as deploy/supervisor.sh) -----
PGSHOW=""; PGO=()
if [ -f "$SRV/etc/postgres.env" ]; then
  v="$(sed -n 's/^PGPORT=//p' "$SRV/etc/postgres.env" | tail -n 1)"; [ -z "$v" ] || { PGO+=(--port "$v"); PGSHOW="$v"; }
  v="$(sed -n 's/^PG_VERSION=//p' "$SRV/etc/postgres.env" | tail -n 1)"; [ -z "$v" ] || PGO+=(--pg-version "$v")
fi
PGD=("$HERE/pgdemand.sh" ${PGO[@]+"${PGO[@]}"})
[ "$DRY" -eq 0 ] || PGD+=(--dry-run)
pg_start() {
  if "${PGD[@]}" status >/dev/null 2>&1; then say "postgres: already running (left as is)"; return 0; fi
  "${PGD[@]}" start || return 1
  [ "$DRY" -eq 1 ] || { mkdir -p "$RUN"; : > "$RUN/postgres.started"; }
}
pg_stop() {
  if [ ! -f "$RUN/postgres.started" ]; then say "postgres: left running (this supervisor did not start it)"; return 0; fi
  "${PGD[@]}" stop || return 1
  [ "$DRY" -eq 1 ] || rm -f "$RUN/postgres.started"
}

# ---- process management (nohup + pidfile; SIGTERM only, never kill -9) --------
say() { echo "$*"; }
run() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }

up_ok() {   # up_ok SERVICE HEALTH: ready; a fresh Screener has no profile yet
  [ "$2" = ready ] || { [ "$1" = screener ] && [ "$2" = no_active_profile ]; }
}
wait_health() {   # wait_health SERVICE: ready within WAIT_S seconds
  local i=0 p; p="$(port_of "$1")"
  if [ -z "$p" ]; then sleep 2; pid_alive "$1"; return; fi
  while [ "$i" -lt "$WAIT_S" ]; do up_ok "$1" "$(health "$1")" && return 0; sleep 1; i=$((i + 1)); done
  return 1
}

start_process() {   # start_process SERVICE: start the daemon directly
  local s="$1" exe h p envf env
  exe="$(exe_of "$s")"; h="$(home_of "$s")"; p="$(port_of "$s")"
  argv_of "$s"
  env=(); env+=(FINDDAEMON_HOME="$HV" PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1)
  [ "$s" != registrar-hub ] || env+=(REGISTRAR_HOME="$h")
  envf=""
  [ "$s" != desk ] || envf="$SRV/etc/secrets/desk-intake/pg_intake.dsn"
  echo "+ nohup $exe ${ARGV[*]} > $(logfile "$s") 2>&1 &   (pid file $(pidfile "$s"))"
  [ "$DRY" -eq 1 ] && return 0
  mkdir -p "$RUN" "$LOGD"
  rm -f "$(pidfile "$s")"
  if [ -n "$envf" ] && [ -f "$envf" ]; then
    # source the EnvironmentFile, then run the daemon with those vars
    set -a; . "$envf"; set +a
    env FINNDAEMON_HOME="$HV" PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 \
      ${REGISTRAR_HOME:+REGISTRAR_HOME="$REGISTRAR_HOME"} \
      ${DESK_PG_DSN_INTAKE:+DESK_PG_DSN_INTAKE="$DESK_PG_DSN_INTAKE"} \
      nohup "$exe" "${ARGV[@]}" > "$(logfile "$s")" 2>&1 &
  else
    env FINNDAEMON_HOME="$HV" PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1 \
      ${REGISTRAR_HOME:+REGISTRAR_HOME="$REGISTRAR_HOME"} \
      nohup "$exe" "${ARGV[@]}" > "$(logfile "$s")" 2>&1 &
  fi
  echo $! > "$(pidfile "$s")"
}

start_one() {
  local s="$1" o p h
  if [ "$s" = postgres ]; then pg_start; return; fi
  installed "$s" || { say "$s: not installed: nothing to start"; return 0; }
  p="$(port_of "$s")"
  if [ "$DRY" -eq 0 ] && pid_alive "$s"; then
    if [ -z "$p" ] || up_ok "$s" "$(health "$s")"; then
      say "$s: already running (pid $(pid_of "$s")): left as is (stop it first to replace it)"
      return 0
    fi
    echo "$s: FAIL its process (pid $(pid_of "$s")) is alive but port $p is not ready"
    return 1
  fi
  if [ "$DRY" -eq 0 ] && [ -n "$p" ]; then
    o="$(port_owner "$s")"; h="$(health "$s")"
    if [ -n "$o" ] || [ "$h" != "-" ]; then
      echo "$s: FAIL port $p is held by ${o:-another process answering /v1/health ($h)}: not started"
      return 1
    fi
  fi
  start_process "$s" || { echo "$s: FAIL could not start"; return 1; }
  [ "$DRY" -eq 1 ] && return 0
  if wait_health "$s"; then
    say "$s: started (pid $(pid_of "$s")$([ -n "$p" ] && echo ", port $p"))"
    return 0
  fi
  echo "$s: FAIL did not become healthy within ${WAIT_S}s"
  stop_one "$s" || true
  if [ -f "$(logfile "$s")" ]; then echo "last lines of $(logfile "$s"):"; tail -n 10 "$(logfile "$s")" | sed 's/^/   /'; fi
  case "$WAIT_S" in ''|*[!0-9]*) n=60 ;; *) n=$((WAIT_S * 2)) ;; esac
  echo "to wait longer, run: FINNDAEMON_WAIT_S=$n bin/finndaemon start $s"
  return 1
}

port_owner() { command -v lsof >/dev/null 2>&1 && lsof -nP -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | awk 'NR == 2 { $1=$1; print $1 " pid " $2 }' || true; }

stop_one() {
  local s="$1" i=0 pid p
  if [ "$s" = postgres ]; then pg_stop; return; fi
  installed "$s" || { say "$s: not installed: nothing to stop"; return 0; }
  if [ "$DRY" -eq 0 ] && ! pid_alive "$s" && [ "$(health "$s")" = "-" ]; then
    say "$s: not running"; rm -f "$(pidfile "$s")"; return 0
  fi
  pid="$(pid_of "$s")"; p="$(port_of "$s")"
  echo "+ kill $pid   ($(pidfile "$s"))"
  [ "$DRY" -eq 1 ] && return 0
  if [ -n "$pid" ] && [ -n "$p" ]; then kill -0 "$pid" 2>/dev/null || true; fi
  if [ -n "$pid" ]; then
    kill -TERM "$pid" 2>/dev/null || true
    while [ "$i" -lt "$WAIT_S" ]; do pid_alive "$s" || break; sleep 1; i=$((i + 1)); done
  fi
  if pid_alive "$s"; then
    echo "$s: FAIL still running (pid $(pid_of "$s")) after SIGTERM: stop it by hand (kill $(pid_of "$s")), it is not killed for you"
    return 1
  fi
  rm -f "$(pidfile "$s")"
  if [ -n "$p" ] && [ "$(health "$s")" != "-" ]; then
    echo "$s: FAIL its process is gone but port $p still answers (another process?)"
    return 1
  fi
  say "$s: stopped${pid:+ (process $pid gone)}"
}

# ---- status, check, logs -----------------------------------------------------------------
do_status() {
  local s state h
  printf '%-14s %-14s %-8s %-6s %s\n' service state health port pid
  for s in $LIST; do
    if [ "$s" = postgres ]; then
      if "${PGD[@]}" status >/dev/null 2>&1; then state=running; else state=down; FAILED=1; fi
      printf '%-14s %-14s %-8s %-6s %s\n' postgres "$state" - "${PGSHOW:-5432}" -
      continue
    fi
    if ! installed "$s"; then
      printf '%-14s %-14s %-8s %-6s %s\n' "$s" "not installed" - - -
      continue
    fi
    h="$(health "$s")"
    if pid_alive "$s"; then state=running
    elif [ "$h" != "-" ]; then state="running (other)"
    else state=down; fi
    if [ "$state" = down ] || { [ -n "$(port_of "$s")" ] && ! up_ok "$s" "$h"; }; then FAILED=1; fi
    printf '%-14s %-14s %-8s %-6s %s\n' "$s" "$state" "$h" "$(port_of "$s")" "$(pid_of "$s" | grep . || echo -)"
  done
}
do_check() {
  local s h p bind badb
  echo "operational check (Linux, pidfile supervisor)"
  printf '%-5s %-16s %s\n' result item detail
  for s in $LIST; do
    if [ "$s" = postgres ]; then
      if "${PGD[@]}" status >/dev/null 2>&1; then crow PASS postgres "answering (on demand)"
      else crow WARN postgres "not running (on demand by design: bin/finndaemon pg start, or finndaemon start postgres)"; fi
      continue
    fi
    installed "$s" || { crow SKIP "$s" "not installed"; continue; }
    p="$(port_of "$s")"; h="$(health "$s")"
    if [ -z "$p" ]; then
      if pid_alive "$s"; then crow PASS "$s" "running (no health port known)"
      else crow FAIL "$s" "not running; bin/finndaemon start $s"; fi
      continue
    fi
    if [ "$h" = ready ]; then crow PASS "$s" "ready on port $p"
    elif up_ok "$s" "$h"; then crow WARN "$s" "up on port $p, no active profile yet (Screener makes no ideas until activated)"
    else crow FAIL "$s" "not healthy on port $p (health: $h); bin/finndaemon start $s"; continue; fi
    bind="$(port_owner "$s")"
    if [ -n "$bind" ]; then
      badb=""
      for bb in $bind; do
        case "$bb" in 127.0.0.1:*|"[::1]:"*|localhost:*) ;; *) badb="$badb $bb" ;; esac
      done
      if [ -z "$badb" ]; then crow PASS "$s-bind" "loopback only ($bind)"
      else crow FAIL "$s-bind" "listens beyond loopback:$badb (127.0.0.1, ::1, localhost)"; fi
    fi
  done
  echo "result: $CP PASS, $CW WARN, $CF FAIL, $CS SKIP"; [ "$CF" -eq 0 ]
}
CP=0; CW=0; CF=0; CS=0
crow() { printf '%-5s %-16s %s\n' "$1" "$2" "$3"; case "$1" in PASS) CP=$((CP + 1)) ;; WARN) CW=$((CW + 1)) ;; FAIL) CF=$((CF + 1)) ;; SKIP) CS=$((CS + 1)) ;; esac; }
do_logs() {
  local s="${1:-}" n=50; shift 2>/dev/null
  [ -n "$s" ] || die "logs needs a service: $ALL"
  case " $ALL " in *" $s "*) ;; *) die "unknown service '$s' ($ALL)" ;; esac
  [ "$s" != postgres ] || die "postgres logs: the PostgreSQL server log (see: bin/finndaemon pg status)"
  while [ $# -gt 0 ]; do case "$1" in -n) n="${2:-50}"; shift ;; esac; shift; done
  case "$n" in ''|*[!0-9]*) die "-n takes a number" ;; esac
  [ -f "$(logfile "$s")" ] || { echo "$s: no log yet ($(logfile "$s"))"; return 0; }
  tail -n "$n" "$(logfile "$s")"
}

# ---- dispatch -----------------------------------------------------------------
case "$CMD" in
  start|stop|status|check)
    LIST=""; if [ $# -eq 0 ]; then LIST="$ALL"
    else for s in "$@"; do
        [ "$s" = all ] && { LIST="$ALL"; continue; }
        case " $ALL " in *" $s "*) LIST="$LIST $s" ;; *) die "unknown service '$s' ($ALL, all)" ;; esac
      done; fi
    ORD=""; for s in $ALL; do case " $LIST " in *" $s "*) ORD="$ORD $s" ;; esac; done
    REV=""; for s in $ORD; do REV="$s $REV"; done
    LIST="$ORD" ;;
esac
case "$CMD" in
  start) for s in $ORD; do start_one "$s" || { FAILED=1; echo "start stopped at $s: the services after it depend on it"; break; }; done ;;
  stop)  for s in $REV; do
      if [ "$s" = postgres ] && [ "$FAILED" -ne 0 ]; then echo "postgres: left running: a service above did not stop"; continue; fi
      stop_one "$s" || FAILED=1
    done ;;
  status) do_status ;;
  check) do_check; exit $? ;;
  logs) do_logs "$@" ;;
  *) die "usage: finndaemon --prefix P start|stop|status|check|logs [SERVICE...]" ;;
esac
exit "$FAILED"
