#!/usr/bin/env bash
# wslcheck.sh: checks that matter on WSL (Windows Subsystem for Linux). Prints nothing and exits 0 when this is not WSL.
# One line per finding: `RESULT item detail` with RESULT PASS, WARN or FAIL. Exit 1 only when a FAIL was printed. Read-only: it never
# edits /etc/wsl.conf, never starts anything, never installs. Every WARN carries the exact fix for you to run.
#
#   wslcheck.sh [--path DIR]... [--script FILE]... [--cron-entry]
#     --path DIR     a home or checkout the install uses: under /mnt/ (a Windows drive, mounted 0777) it is a FAIL
#     --script FILE  an installed script: CRLF line endings are a WARN
#     --cron-entry   a cron line is installed: print the "WSL's VM stops" caveat and the Windows Task Scheduler alternative
# Environment (tests only): INFRA_PROC_VERSION (/proc/version), INFRA_SYSTEMD_RUNTIME (/run/systemd/system), INFRA_WSL_CONF (/etc/wsl.conf).
# Bash 3.2 compatible.
set -u
PV="${INFRA_PROC_VERSION:-/proc/version}"; SDR="${INFRA_SYSTEMD_RUNTIME:-/run/systemd/system}"; WCONF="${INFRA_WSL_CONF:-/etc/wsl.conf}"
PATHS=(); SCRIPTS=(); CRON_ENTRY=0; FAILS=0
while [ $# -gt 0 ]; do
  case "$1" in
    --path) PATHS[${#PATHS[@]}]="${2:-}"; shift ;;
    --script) SCRIPTS[${#SCRIPTS[@]}]="${2:-}"; shift ;;
    --cron-entry) CRON_ENTRY=1 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "wslcheck: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done
grep -qi microsoft "$PV" 2>/dev/null || exit 0

row() { printf '%-5s %-14s %s\n' "$1" "$2" "$3"; [ "$1" = FAIL ] && FAILS=$((FAILS + 1)); return 0; }

row PASS wsl "WSL detected ($(grep -io 'wsl[0-9]*' "$PV" 2>/dev/null | head -n 1 | tr '[:lower:]' '[:upper:]'))"

# systemd: probe the runtime, do not assume
if [ -d "$SDR" ]; then row PASS systemd "running (systemctl and units work)"
elif [ -r "$WCONF" ] && awk '/^\[boot\]/{b=1;next} /^\[/{b=0} b && /^[[:space:]]*systemd[[:space:]]*=[[:space:]]*true/{f=1} END{exit !f}' "$WCONF"; then
  row WARN systemd "$WCONF has systemd=true but systemd is not running: from Windows run 'wsl.exe --shutdown' and open the distribution again (nothing was edited)"
else
  row WARN systemd "not running. Without it 'service' is used for PostgreSQL and cron (works). To get systemd, YOU add to $WCONF the lines [boot] and systemd=true (sudo editor), then run 'wsl.exe --shutdown' in Windows; this installer never edits that file"
fi

# homes and checkouts must not live on a Windows drive
for p in ${PATHS[@]+"${PATHS[@]}"}; do
  case "$p" in
    /mnt/*) row FAIL mnt-path "$p is under /mnt/ (a Windows drive, mounted with mode 0777: the 600 token checks fail and it is slow). Move it under your Linux home, e.g. \$HOME/FinnancialDaemon" ;;
  esac
done

# cron
if pgrep -x cron >/dev/null 2>&1; then row PASS cron "running"
else row WARN cron "not running. With systemd: sudo systemctl start cron. Without: sudo service cron start (cron does not start with the distribution by itself)"
fi
if [ "$CRON_ENTRY" = 1 ]; then
  row WARN cron-vm "WSL's virtual machine stops when idle and cron stops with it: the job runs only while a WSL window or process keeps it alive. Alternative: a Windows Task Scheduler task running 'wsl.exe -d Ubuntu -- <the same script path>' (it starts the VM)"
fi

# CRLF in installed scripts (a script saved on Windows fails with /usr/bin/env: 'bash\r')
for f in ${SCRIPTS[@]+"${SCRIPTS[@]}"}; do
  [ -f "$f" ] || continue
  if LC_ALL=C grep -q "$(printf '\r')" "$f" 2>/dev/null; then
    row WARN crlf "$f has Windows (CRLF) line endings and will not run. Fix: sed -i 's/\\r\$//' $f   (and add a .gitattributes with '*.sh text eol=lf' to the repository)"
  fi
done

# localhost
if getent hosts localhost >/dev/null 2>&1; then
  row PASS localhost "localhost resolves; services listen on 127.0.0.1 and Windows reaches them on localhost by default (localhostForwarding in %UserProfile%\\.wslconfig)"
else
  row WARN localhost "localhost does not resolve: add '127.0.0.1 localhost' to /etc/hosts"
fi
[ "$FAILS" -eq 0 ]
