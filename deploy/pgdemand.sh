#!/usr/bin/env bash
# pgdemand.sh: PostgreSQL ON DEMAND. Start, stop and ask a local PostgreSQL by hand, so it does not run at boot or login.
# Reached as `bin/finndaemon pg start|stop|status|wait|init|detect`. It never enables anything at boot and never runs `brew services`.
#
#   pgdemand.sh [--dry-run] [--backend NAME] [--pg-version N] [--data-dir DIR] [--sock-dir DIR] [--port N] CMD
#   CMD: start | stop | status | wait | init | detect | version
#   version prints the PostgreSQL major this machine would use (see default_version); `running` prints the major of a RUNNING brew/Debian
#   server, or nothing (exit 1).
#
# Backends (detected in this order, or forced with --backend / PGDEMAND_BACKEND):
#   user      a cluster you own in ~/.pgdata (made by `pg init`: initdb, socket in ~/.pgsock); started with pg_ctl. NO sudo. Its state is asked on
#             its OWN socket (not on TCP, where another cluster may answer); if another cluster holds the port it refuses: use --port N. The
#             socket path <dir>/.s.PGSQL.<port> must be shorter than 100 characters (--sock-dir DIR chooses a shorter folder).
#   brew      macOS Homebrew: pg_ctl -D $(brew --prefix)/var/postgresql@N -l <log> start. NO sudo.
#   cluster   Debian/Ubuntu packages (also WSL): sudo pg_ctlcluster N main start. It works with or without systemd (with systemd it hands the
#             job to the postgresql@N-main unit). Preferred over `systemctl start postgresql`, because that meta unit stays "active (exited)"
#             after a manual stop and a second `start` would then do nothing.
#   service   no pg_ctlcluster: sudo service postgresql start
#   systemctl neither of the above but systemd runs: sudo systemctl start postgresql
# The sudo-using backends say so and print the exact command first. As root no sudo is added.
#
# Environment (tests and unusual machines): PG_VERSION, PGDEMAND_PORT (5432), PGDEMAND_WAIT_S (30), PGDEMAND_USER_DIR (~/.pgdata),
# PGDEMAND_SOCK_DIR (~/.pgsock), INFRA_UNAME_S, INFRA_PG_ETC (/etc/postgresql), INFRA_SYSTEMD_RUNTIME (/run/systemd/system), INFRA_EUID.
# Bash 3.2 compatible. Never prints a password or a connection string.
set -u
DRY=0; BACKEND="${PGDEMAND_BACKEND:-}"; PGV="${PG_VERSION:-}"; PORT="${PGDEMAND_PORT:-5432}"; WAIT_S="${PGDEMAND_WAIT_S:-30}"
UDIR="${PGDEMAND_USER_DIR:-$HOME/.pgdata}"; USOCK="${PGDEMAND_SOCK_DIR:-$HOME/.pgsock}"; CMD=""
UNAME="${INFRA_UNAME_S:-$(uname -s)}"; PGETC="${INFRA_PG_ETC:-/etc/postgresql}"; SDRT="${INFRA_SYSTEMD_RUNTIME:-/run/systemd/system}"

usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "pg: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --backend) BACKEND="${2:-}"; shift ;;
    --pg-version) PGV="${2:-}"; shift ;;
    --data-dir) UDIR="${2:-}"; shift ;;
    --sock-dir) USOCK="${2:-}"; shift ;;
    --port) PORT="${2:-}"; shift ;;
    --timeout) WAIT_S="${2:-}"; shift ;;
    -h|--help) usage; exit 0 ;;
    start|stop|status|wait|init|detect|version|running) [ -z "$CMD" ] || die "one command at a time"; CMD="$1" ;;
    *) echo "pg: unknown argument: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$CMD" ] || { usage; exit 2; }
case "$PORT" in ''|*[!0-9]*) die "--port takes a number" ;; esac
case "$WAIT_S" in ''|*[!0-9]*) die "--timeout takes seconds" ;; esac
case "$PGV" in ''|[0-9]|[0-9][0-9]) ;; *) die "--pg-version takes a major version such as 16" ;; esac

euid() { printf '%s' "${INFRA_EUID:-$(id -u)}"; }
SUDO=""; [ "$(euid)" = 0 ] || SUDO="sudo"

brew_prefix() { have brew && brew --prefix 2>/dev/null; return 0; }
brew_versions() {   # the majors of the Homebrew postgresql@N formulae installed (data dirs under <prefix>/var, or the formula list), one per line
  local bp d v
  bp="$(brew_prefix)"
  { [ -n "$bp" ] && for d in "$bp"/var/postgresql@*; do [ -d "$d" ] && basename "$d"; done
    have brew && brew list --formula 2>/dev/null | grep '^postgresql@[0-9][0-9]*$'
    true; } | sed -n 's/^postgresql@\([0-9][0-9]*\)$/\1/p' | sort -un
}
live_pid_file() {   # live_pid_file PIDFILE: its first line is the pid of a live process
  local pid; [ -f "$1" ] || return 1
  pid="$(head -n 1 "$1" 2>/dev/null)"; case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  kill -0 "$pid" 2>/dev/null
}
running_version() {   # the major of a RUNNING server: a brew data dir with a live postmaster.pid (macOS), or an Online cluster (pg_lsclusters)
  local bp v
  if [ "$UNAME" = Darwin ]; then
    bp="$(brew_prefix)"
    for v in $(brew_versions | sort -rn); do
      [ -n "$bp" ] && live_pid_file "$bp/var/postgresql@$v/postmaster.pid" && { printf '%s' "$v"; return 0; }
    done
  elif have pg_lsclusters; then
    v="$(pg_lsclusters --no-header 2>/dev/null | awk '$4 == "online" { print $1 }' | sort -rn | head -n 1)"
    [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  fi
  return 1
}
default_version() {   # a RUNNING server's major wins; else macOS: the highest installed Homebrew postgresql@N; else the highest cluster under
  local d v best=""   # /etc/postgresql; else 16 (what Ubuntu 24.04 ships). Mechanism only: no version is preferred beyond what is installed.
  v="$(running_version)" && [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  if [ "$UNAME" = Darwin ]; then
    v="$(brew_versions | sort -rn | head -n 1)"
    [ -n "$v" ] && { printf '%s' "$v"; return 0; }
  else
    for d in "$PGETC"/*/main; do
      [ -d "$d" ] || continue
      v="$(basename "$(dirname "$d")")"
      case "$v" in ''|*[!0-9]*) continue ;; esac
      { [ -z "$best" ] || [ "$v" -gt "$best" ]; } && best="$v"
    done
  fi
  printf '%s' "${best:-16}"
}
[ -n "$PGV" ] || PGV="$(default_version)"

detect_backend() {
  if [ -n "$BACKEND" ]; then printf '%s' "$BACKEND"; return 0; fi
  if [ -f "$UDIR/PG_VERSION" ]; then echo user; return 0; fi
  if [ "$UNAME" = Darwin ]; then echo brew; return 0; fi
  if have pg_ctlcluster && ls -d "$PGETC"/*/main >/dev/null 2>&1; then echo cluster; return 0; fi
  if have service; then echo service; return 0; fi
  if have systemctl && { [ -d "$SDRT" ] || [ "${INFRA_FORCE_SYSTEMD:-}" = 1 ]; }; then echo systemctl; return 0; fi
  return 1
}

run() {   # run CMD...: print it, run it unless --dry-run; sudo-using commands say so first
  local needs=0
  [ "$1" = sudo ] && needs=1
  [ "$needs" = 1 ] && echo "   needs sudo (administrator rights): $*"
  echo "+ $*"
  [ "$DRY" = 1 ] && return 0
  "$@"
}

own_sock_path() { printf '%s/.s.PGSQL.%s' "$USOCK" "$PORT"; }
tcp_up() { have pg_isready && pg_isready -q -h localhost -p "$PORT" 2>/dev/null; }
sock_up() { have pg_isready && pg_isready -q -h "$USOCK" -p "$PORT" 2>/dev/null; }   # the user cluster's OWN socket
running() { if [ "${BE:-}" = user ]; then sock_up; else tcp_up; fi; }
where() { if [ "${BE:-}" = user ]; then printf 'socket %s' "$(own_sock_path)"; else printf 'localhost:%s' "$PORT"; fi; }
sock_len_ok() {   # a unix socket path must stay under the OS limit (104 on macOS, 108 on Linux); we keep it under 100
  [ "${#USOCK}" -le 80 ] && [ "$(printf '%s' "$(own_sock_path)" | wc -c | tr -d ' ')" -lt 100 ]
}
check_sock_len() {
  sock_len_ok || die "the socket path $(own_sock_path) is $(printf '%s' "$(own_sock_path)" | wc -c | tr -d ' ') characters: a unix socket path must be shorter than 100. Use a shorter folder: --sock-dir DIR (for example /tmp/pg-$(id -un))"
}

brew_paths() {   # sets BP (prefix), BDATA, BLOG; puts the formula's bin first on PATH when it exists
  have brew || die "Homebrew was not found (brew); install PostgreSQL with 'brew install postgresql@$PGV' or use --backend user"
  BP="$(brew --prefix 2>/dev/null)"; [ -n "$BP" ] || die "brew --prefix gave nothing"
  BDATA="$BP/var/postgresql@$PGV"; BLOG="$BP/var/log/postgresql@$PGV.log"
  local fb; fb="$(brew --prefix "postgresql@$PGV" 2>/dev/null)/bin"
  [ -d "$fb" ] && PATH="$fb:$PATH"
  return 0
}

do_wait() {
  local i=0
  [ "$DRY" = 1 ] && { echo "(dry run: not waiting)"; return 0; }
  while [ "$i" -lt "$WAIT_S" ]; do
    running && { echo "postgresql: answering on $(where)"; return 0; }
    sleep 1; i=$((i + 1))
  done
  echo "pg: PostgreSQL did not answer on $(where) within $WAIT_S s (look at its log: $(log_hint))" >&2
  return 1
}
log_hint() {
  case "${BE:-}" in
    user) echo "$UDIR/server.log" ;; brew) echo "${BLOG:-the brew log}" ;;
    *) echo "/var/log/postgresql/ or journalctl -u postgresql" ;;
  esac
}

do_init() {   # a cluster owned by you, no sudo
  have initdb || die "initdb was not found: install the PostgreSQL server binaries first (brew install postgresql@$PGV, or apt install postgresql-$PGV postgresql-client-$PGV)"
  check_sock_len
  if [ -f "$UDIR/PG_VERSION" ]; then echo "pg init: $UDIR is already a cluster (kept)"; else
    run initdb -D "$UDIR" -U "$(id -un)" -E UTF8 --auth-local=trust --auth-host=scram-sha-256 || die "initdb failed"
  fi
  if [ "$DRY" = 1 ]; then echo "+ mkdir -p -m 700 $USOCK"; else mkdir -p "$USOCK"; chmod 700 "$USOCK"; fi
  echo "pg init: socket folder $USOCK; it listens on localhost only; start it with: bin/finndaemon pg start$([ "$USOCK" = "$HOME/.pgsock" ] || echo " (give the same --sock-dir)")"
}

brew_own_port() {   # the port the Homebrew cluster in BDATA listens on: the last uncommented "port" line of its postgresql.conf, else 5432
  local v   # (initdb writes that file, so every real cluster has it; no file at all = not a real cluster here: nothing to compare with, print nothing)
  [ -f "$BDATA/postgresql.conf" ] || return 0
  v="$(sed -n 's/^[[:space:]]*port[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$BDATA/postgresql.conf" | tail -n 1)"
  printf '%s' "${v:-5432}"
}
BE="$(detect_backend)" || BE=""
# Homebrew's PostgreSQL is keg-only: its bin (pg_isready, pg_ctl) is not on the PATH until brew_paths adds it. Do that BEFORE any command
# judges a port, or a cluster that answers would look down (pg_isready missing) and a start would follow.
if [ "$BE" = brew ] && have brew; then brew_paths; fi
if [ "$CMD" = detect ]; then
  if [ -n "$BE" ]; then echo "backend: $BE (PostgreSQL $PGV, port $PORT)"; exit 0; fi
  echo "backend: none (no pg_ctlcluster, service or systemd, no ~/.pgdata)"; exit 1
fi
if [ "$CMD" = version ]; then printf '%s\n' "$PGV"; exit 0; fi
if [ "$CMD" = running ]; then v="$(running_version)" || exit 1; printf '%s\n' "$v"; exit 0; fi
if [ "$CMD" = init ]; then BE="${BACKEND:-user}"; do_init; exit 0; fi

if [ "$CMD" = status ]; then
  if ! have pg_isready; then echo "postgresql: unknown (pg_isready is not installed)"; exit 3; fi
  if running; then echo "postgresql: running ($(where), backend ${BE:-unknown})"; exit 0; fi
  echo "postgresql: stopped ($(where); start it on demand: bin/finndaemon pg start)"; exit 1
fi
if [ "$CMD" = wait ]; then do_wait; exit $?; fi

[ -n "$BE" ] || die "no way to start PostgreSQL here: no ~/.pgdata cluster (pg init), no pg_ctlcluster/service/systemd. Install it first (docs/wsl_ubuntu24.md) or use --backend"

case "$CMD" in
  start)
    if running; then echo "postgresql: already running on $(where)"; exit 0; fi
    if [ "$BE" = user ]; then
      check_sock_len
      tcp_up && die "localhost:$PORT is answered by ANOTHER PostgreSQL cluster (not $UDIR, whose socket is silent), so this one cannot listen there. Choose another port for it: --port N (for example 5433); then give every DSN that port"
    fi
    case "$BE" in
      cluster)
        [ -d "$PGETC/$PGV/main" ] || die "no cluster $PGV/main under $PGETC (installed: $(ls "$PGETC" 2>/dev/null | tr '\n' ' ')); use --pg-version"
        run $SUDO pg_ctlcluster "$PGV" main start || die "pg_ctlcluster failed" ;;
      service) run $SUDO service postgresql start || die "service postgresql start failed" ;;
      systemctl) run $SUDO systemctl start postgresql || die "systemctl start postgresql failed" ;;
      user)
        [ -f "$UDIR/PG_VERSION" ] || die "$UDIR is not initialised: run 'bin/finndaemon pg init' first"
        mkdir -p "$USOCK" 2>/dev/null
        run pg_ctl -D "$UDIR" -l "$UDIR/server.log" -o "-k $USOCK -p $PORT -c listen_addresses=localhost" start || die "pg_ctl start failed (see $UDIR/server.log)" ;;
      brew)
        brew_paths
        [ -d "$BDATA" ] || die "$BDATA not found: brew install postgresql@$PGV first (or --pg-version, or --backend user)"
        OWN="$(brew_own_port)"
        [ -z "$OWN" ] || [ "$PORT" = "$OWN" ] || die "nothing started: no cluster answers on port $PORT; this script only starts the Homebrew cluster on its own port ($OWN, $BDATA)"
        run pg_ctl -D "$BDATA" -l "$BLOG" start || die "pg_ctl start failed (see $BLOG)" ;;
      *) die "unknown backend '$BE' (user, brew, cluster, service, systemctl)" ;;
    esac
    do_wait ;;
  stop)
    case "$BE" in
      cluster) run $SUDO pg_ctlcluster "$PGV" main stop || die "pg_ctlcluster stop failed" ;;
      service) run $SUDO service postgresql stop || die "service postgresql stop failed" ;;
      systemctl) run $SUDO systemctl stop postgresql || die "systemctl stop postgresql failed" ;;
      user) run pg_ctl -D "$UDIR" -m fast stop || die "pg_ctl stop failed" ;;
      brew) brew_paths; run pg_ctl -D "$BDATA" -m fast stop || die "pg_ctl stop failed" ;;
      *) die "unknown backend '$BE'" ;;
    esac ;;
esac
exit 0
