#!/usr/bin/env bash
# postinstall_help.sh: the guide printed at the end of an install (macOS and Linux/WSL alike). Prints text only: it reads nothing, starts nothing,
# changes nothing, so it is safe in a dry run.
#   postinstall_help.sh --platform macos|linux --role server|workstation|full --bin DIR [--ws-bin DIR] [--backup-dir DIR] [--infra DIR] [--systemd]
#     --bin      the folder with finndaemon and finndaemon-server (the Server side; the single bin of a legacy Linux install)
#     --ws-bin   the folder with finndaemon-workstation (macOS mode C / B)
#     --systemd  Linux: the Server runs under systemd (every start, stop asks sudo and prints the command first)
# Bash 3.2 compatible.
set -u
PLAT=""; ROLE=""; BIN=""; WSBIN=""; BK=""; INFRA=""; SYSD=0
while [ $# -gt 0 ]; do
  case "$1" in
    --platform) PLAT="${2:-}"; shift 2 ;;
    --role) ROLE="${2:-}"; shift 2 ;;
    --bin) BIN="${2:-}"; shift 2 ;;
    --ws-bin) WSBIN="${2:-}"; shift 2 ;;
    --backup-dir) BK="${2:-}"; shift 2 ;;
    --infra) INFRA="${2:-}"; shift 2 ;;
    --systemd) SYSD=1; shift ;;
    *) echo "postinstall_help.sh: unknown option $1" >&2; exit 2 ;;
  esac
done
case "$PLAT" in macos|linux) ;; *) echo "postinstall_help.sh: --platform macos|linux" >&2; exit 2 ;; esac
case "$ROLE" in server|workstation|full) ;; *) echo "postinstall_help.sh: --role server|workstation|full" >&2; exit 2 ;; esac
[ -n "$BIN" ] || { echo "postinstall_help.sh: --bin DIR" >&2; exit 2; }
F="$BIN/finndaemon"

echo "   HOW TO RUN WHAT WAS INSTALLED (nothing was started by the installer; every command below is yours to run)"
echo
echo "   1. Start"
if [ "$ROLE" != workstation ]; then
  if [ "$PLAT" = linux ] && [ "$SYSD" = 1 ]; then
    echo "      Server (systemd; each sudo command is printed first):"
  else
    echo "      Server:"
  fi
  echo "        $BIN/finndaemon-server start        the whole Server set, in dependency order: postgres, events, data, news, screener, registrar-hub, predictor, desk"
  echo "        $F start screener                   one service (its dependencies are not started for you; a failure stops the chain, later services are skipped)"
fi
if [ "$ROLE" != server ] && [ -n "$WSBIN" ]; then
  echo "      Workstation:"
  echo "        $WSBIN/finndaemon-workstation start   postgres (the personal Registrar database), events-local (private EventHub 8714), waker"
fi
if [ "$ROLE" = full ] || [ "$ROLE" = workstation ] || [ "$PLAT" = macos ]; then
  echo "      Everything of this machine in one go:   $F start"
fi
echo "        PostgreSQL is ON DEMAND: start/stop it with   $F pg start|stop|status   (jobs never start it; a PostgreSQL the installer did not start is never stopped by it)"
echo "        A slow machine: FINNDAEMON_WAIT_S=60 $F start NAME   (the default wait for a service to answer is 30 s)"
echo
echo "   2. Is it up? (read-only, any time)"
echo "        $F status                  process, health, port of each service; exit 1 when something is down"
echo "        $F status screener         one service"
echo "        $F check                   the operational check: PASS / WARN / FAIL / SKIP rows; exit 1 only on FAIL"
if [ "$PLAT" = macos ]; then
  [ -n "$INFRA" ] && echo "        $INFRA/deploy/smoke_macos.sh --prefix $(dirname "$BIN")      the smoke test: health, 401 without a token, loopback only, read-only probes"
else
  [ -n "$INFRA" ] && echo "        $INFRA/setup.sh --verify               services, health, roles and the test suites; docs/linux_smoke.md lists the manual smoke steps"
fi
if [ "$ROLE" = workstation ]; then echo "        $F logs NAME               the last log lines of one service"
else echo "        $F logs NAME               the last log lines of one service (by role: finndaemon-server logs NAME -n 100)"; fi
echo "      What the rows mean:"
echo "        - the Screener says WARN \"no active profile yet\" until you activate a screening profile: it is up and healthy, it just makes no ideas yet"
echo "        - SKIP \"not installed\" is a component you did not choose, not an error"
echo "        - FAIL \"not healthy on port N\" with the daemon not started: run the start command of step 1 and check again"
echo
echo "   3. Stop"
if [ "$ROLE" != workstation ]; then echo "        $BIN/finndaemon-server stop       the Server set, in reverse order"; fi
if [ "$ROLE" != server ] && [ -n "$WSBIN" ]; then echo "        $WSBIN/finndaemon-workstation stop"; fi
echo "        $F stop [NAME]             everything, or one service; it verifies each process is gone and never kills -9 for you"
echo "        $F restart NAME            stop and start one service (needed after a settings change)"
echo
echo "   4. After the first start"
echo "        - run  $F check  until no row is FAIL, then make your own settings (the numbers are yours: nothing was defaulted)"
echo "        - give every token you create a lifetime (--ttl N) and a file you name; tokens are never printed"
if [ "$PLAT" = macos ]; then
  echo "        - back up before any change:   $(dirname "$BIN")/share/libexec/backup.sh --backup-dir ${BK:-DIR} --home $(dirname "$BIN")/var"
  echo "        - take it all away again:      ${INFRA:-$(dirname "$BIN")}/bin/finndaemon-uninstall  (shows the plan first; --execute does it; --backup-dir DIR)"
else
  echo "        - back up before any change:   see docs/deploy_ubuntu.md (Backups); the uninstall is   $INFRA/setup.sh uninstall   (shows the plan first)"
fi
echo "        - run the installer again at any time: it skips what is done and keeps what exists (to redo one step, delete its line from install.steps)"
