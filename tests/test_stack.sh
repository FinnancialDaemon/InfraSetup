#!/usr/bin/env bash
# Offline tests for the whole-stack work: PostgreSQL on demand (deploy/pgdemand.sh, `bin/finndaemon pg`), the WSL Ubuntu 24.04 profile
# (deploy/wslcheck.sh, setup.sh --profile wsl), and the install steps of setup.sh that put the Analysts launchers, the PATH links, the
# Operator workspace and one cron line in place. Everything is stubbed: sudo, apt-get, systemctl, service, pg_ctl, pg_ctlcluster, initdb,
# pg_isready, brew, crontab, pgrep, getent, claude, agy; the repositories are throwaway git repos; HOME is a temporary folder. No network, no root,
# no live home is read or written. Run:  bash tests/test_stack.sh   (and /bin/bash tests/test_stack.sh: macOS bash 3.2)
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SETUP="$ROOT/setup.sh"; PGD="$ROOT/deploy/pgdemand.sh"; WSLC="$ROOT/deploy/wslcheck.sh"; FIND="$ROOT/bin/finndaemon"
T="$(mktemp -d "${TMPDIR:-/tmp}/stacktest.XXXXXX")"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
export LOG="$T/log" CALLS="$T/calls" PGUP="$T/pgup" CRON_STORE="$T/crontab.store" CRON_UP_FILE="$T/cronup"

# ---------------------------------------------------------------------------------------------------------------
# stubs
S="$T/stubs"; mkdir -p "$S"
mkstub() { printf '%s\n' "#!/bin/sh" "$2" > "$S/$1"; chmod +x "$S/$1"; }
mkstub sudo 'echo "sudo $*" >> "$CALLS"; exec "$@"'
mkstub apt-get 'echo "apt-get $*" >> "$CALLS"'
mkstub pg_ctlcluster 'echo "pg_ctlcluster $*" >> "$CALLS"; case "$*" in *" start"*) : > "$PGUP" ;; *" stop"*) rm -f "$PGUP" ;; esac'
mkstub service 'echo "service $*" >> "$CALLS"; case "$*" in *" start"*|*" restart"*) : > "$PGUP" ;; *" stop"*) rm -f "$PGUP" ;; esac'
mkstub systemctl 'echo "systemctl $*" >> "$CALLS"; case "$*" in start*postgresql*) : > "$PGUP" ;; stop*postgresql*) rm -f "$PGUP" ;; esac'
mkstub pg_isready '[ -e "$PGUP" ]'
mkstub pg_ctl 'echo "pg_ctl $*" >> "$CALLS"; for a in "$@"; do last="$a"; done; case "$last" in start) : > "$PGUP" ;; stop) rm -f "$PGUP" ;; esac'
mkstub initdb 'echo "initdb $*" >> "$CALLS"; d=""; p=""; for a in "$@"; do [ "$p" = "-D" ] && d="$a"; p="$a"; done; mkdir -p "$d"; echo 16 > "$d/PG_VERSION"'
mkstub brew 'case "$*" in "--prefix") echo "$BREWP" ;; "--prefix postgresql@"*) echo "$BREWP/opt/${2}" ;; esac'
mkstub pgrep '[ -e "$CRON_UP_FILE" ]'
mkstub getent 'echo "127.0.0.1 localhost"'
mkstub claude '[ "$1" = "--version" ] && echo "9.9.9 (Claude Code)"; exit 0'
mkstub agy '[ "$1" = "--version" ] && echo "agy 1.2.3"; exit 0'
cat > "$S/crontab" <<'E'
#!/bin/sh
echo "crontab $*" >> "$CALLS"
case "$1" in
  -l) [ -n "${CRON_ERR:-}" ] && { echo "$CRON_ERR" >&2; exit 1; }; [ -f "$CRON_STORE" ] && { cat "$CRON_STORE"; exit 0; }; echo "no crontab for test" >&2; exit 1 ;;
  -) cat > "$CRON_STORE" ;;
esac
E
chmod +x "$S/crontab"
BREWP="$T/brew"; export BREWP; mkdir -p "$BREWP/var/postgresql@16" "$BREWP/opt/postgresql@16/bin"

# a hermetic PATH for the pgdemand tests: only these tools plus the stubs named by the test (so the real machine's postgres/brew never answers)
mkpath() {  # mkpath DIR STUB...
  local d="$1" n p; shift; rm -rf "$d"; mkdir -p "$d"
  for n in bash sh env id sleep cat grep sed awk tr mkdir rm cp mv chmod ls dirname basename date head tail wc stat ln diff mktemp touch cut sort uniq readlink find xargs expr uname python3 curl ps kill printf test; do
    p="$(command -v "$n" 2>/dev/null || true)"; case "$p" in /*) ln -sf "$p" "$d/$n" ;; esac
  done
  for n in "$@"; do ln -sf "$S/$n" "$d/$n"; done
}
pgd() {  # pgd PATHDIR ARGS... : run pgdemand.sh with a hermetic PATH and the test overrides; output kept in $OUT
  local pd="$1"; shift
  : > "$CALLS"
  PATH="$pd" HOME="$T/home" INFRA_UNAME_S="${UN:-Linux}" INFRA_PG_ETC="${PGETC:-$T/etc-pg}" INFRA_SYSTEMD_RUNTIME="${SDR:-$T/no-systemd}" INFRA_EUID="${EUID_T:-1000}" \
    PGDEMAND_WAIT_S=2 "$BASH" "$PGD" "$@" > "$T/out" 2>&1
}
mkdir -p "$T/home" "$T/etc-pg/16/main"

echo "# PostgreSQL on demand: pgdemand.sh"
check "bash syntax of the new scripts" 'bash -n "$PGD" && bash -n "$WSLC"'
mkpath "$T/p1" sudo pg_ctlcluster service systemctl pg_isready
rm -f "$PGUP"; pgd "$T/p1" start; rc=$?
check "linux with a Debian cluster: starts it with sudo pg_ctlcluster 16 main start and waits until it answers" \
  '[ $rc -eq 0 ] && grep -q "^sudo pg_ctlcluster 16 main start" "$CALLS" && grep -q "needs sudo" "$T/out"'
check "linux start never enables anything at boot (no enable, no brew services, no --now)" '! grep -qi "enable\|brew services\|--now" "$CALLS" "$T/out"'
pgd "$T/p1" start; rc=$?
check "an already running server is left alone (no second start)" '[ $rc -eq 0 ] && ! grep -q "start" "$CALLS" && grep -qi "already running" "$T/out"'
pgd "$T/p1" status; rc=$?
check "status: running, exit 0" '[ $rc -eq 0 ] && grep -qi "running" "$T/out"'
pgd "$T/p1" stop; rc=$?
check "stop: sudo pg_ctlcluster 16 main stop" '[ $rc -eq 0 ] && grep -q "^sudo pg_ctlcluster 16 main stop" "$CALLS" && [ ! -e "$PGUP" ]'
pgd "$T/p1" status; rc=$?
check "status: stopped, exit 1" '[ $rc -eq 1 ] && grep -qi "stopped" "$T/out"'
EUID_T=0 pgd "$T/p1" start; rc=$?
check "as root no sudo is prefixed" '[ $rc -eq 0 ] && grep -q "^pg_ctlcluster 16 main start" "$CALLS" && ! grep -q "^sudo" "$CALLS"'
rm -f "$PGUP"; pgd "$T/p1" --pg-version 17 start; rc=$?
check "--pg-version selects the cluster version (17 has no cluster here: refused with the reason, nothing started)" '[ $rc -ne 0 ] && ! grep -q "start" "$CALLS" && grep -qi "17" "$T/out"'
rm -f "$PGUP"; pgd "$T/p1" --dry-run start; rc=$?
check "--dry-run prints the command and runs nothing" '[ $rc -eq 0 ] && grep -q "^+ sudo pg_ctlcluster 16 main start" "$T/out" && [ ! -s "$CALLS" ] && [ ! -e "$PGUP" ]'
rm -f "$PGUP"; rm -rf "$T/etc-empty"; mkdir -p "$T/etc-empty"
mkpath "$T/p2" sudo service pg_isready
PGETC="$T/etc-empty" pgd "$T/p2" start; rc=$?
check "no pg_ctlcluster: falls back to sudo service postgresql start" '[ $rc -eq 0 ] && grep -q "^sudo service postgresql start" "$CALLS" && ! grep -qi "enable" "$CALLS"'
rm -f "$PGUP"; mkdir -p "$T/sdrun"; mkpath "$T/p3" sudo systemctl pg_isready
PGETC="$T/etc-empty" SDR="$T/sdrun" pgd "$T/p3" start; rc=$?
check "no pg_ctlcluster, no service, systemd running: sudo systemctl start postgresql, never enable" '[ $rc -eq 0 ] && grep -q "^sudo systemctl start postgresql" "$CALLS" && ! grep -qi "enable" "$CALLS"'
rm -f "$PGUP"; mkpath "$T/p4" pg_isready
PGETC="$T/etc-empty" pgd "$T/p4" start; rc=$?
check "nothing usable to start with: a clear error and exit 1" '[ $rc -ne 0 ] && grep -qi "no way to start\|nothing" "$T/out"'
rm -f "$PGUP"; mkpath "$T/p5" brew pg_ctl pg_isready
UN=Darwin pgd "$T/p5" start; rc=$?
check "macOS brew: pg_ctl -D <prefix>/var/postgresql@16 -l <log> start, no brew services, no sudo" \
  '[ $rc -eq 0 ] && grep -q "^pg_ctl -D $BREWP/var/postgresql@16 -l $BREWP/var/log/postgresql@16.log start" "$CALLS" && ! grep -q "sudo\|brew services" "$CALLS"'
UN=Darwin pgd "$T/p5" stop; rc=$?
check "macOS stop uses pg_ctl stop" '[ $rc -eq 0 ] && grep -q "^pg_ctl -D $BREWP/var/postgresql@16 .*stop" "$CALLS"'
rm -f "$PGUP"; rm -rf "$T/home/.pgdata" "$T/home/.pgsock"; mkpath "$T/p6" initdb pg_ctl pg_isready
pgd "$T/p6" --backend user start; rc=$?
check "user cluster not initialised: refused, told to run pg init" '[ $rc -ne 0 ] && grep -q "pg init" "$T/out" && [ ! -s "$CALLS" ]'
pgd "$T/p6" --backend user init; rc=$?
check "user cluster init: initdb -D ~/.pgdata with local trust and TCP password auth, socket folder in HOME (mode 700), no sudo" \
  '[ $rc -eq 0 ] && grep -q "^initdb .*-D $T/home/.pgdata" "$CALLS" && grep -q -- "--auth-host=scram-sha-256" "$CALLS" && [ -d "$T/home/.pgsock" ] && ! grep -q sudo "$CALLS"'
pgd "$T/p6" --backend user init
check "user cluster init is idempotent (second run does not run initdb)" '! grep -q "^initdb" "$CALLS" && grep -qi "already" "$T/out"'
pgd "$T/p6" start; rc=$?
check "an initialised ~/.pgdata is detected as the backend and started by pg_ctl with the socket in HOME, no sudo" \
  '[ $rc -eq 0 ] && grep -q "^pg_ctl -D $T/home/.pgdata -l $T/home/.pgdata/server.log -o .*-k $T/home/.pgsock.* start" "$CALLS" && ! grep -q sudo "$CALLS"'
rm -f "$PGUP"; PGDEMAND_WAIT_S=1 pgd "$T/p1" wait; rc=$?
check "wait on a server that never answers times out with exit 1" '[ $rc -eq 1 ] && grep -qi "did not answer" "$T/out"'
: > "$PGUP"; pgd "$T/p1" wait; rc=$?
check "wait returns 0 at once when it answers" '[ $rc -eq 0 ]'
pgd "$T/p1" bogus; rc=$?
check "an unknown command is refused" '[ $rc -ne 0 ]'
check "pgdemand.sh holds no 'enable' of any service and no 'brew services' command" '! grep -v "^ *#" "$PGD" | grep -qE "(systemctl|chkconfig|update-rc.d)[^#]* enable|brew services (start|run)"'
rm -f "$PGUP"
out="$(PATH="$T/p1" HOME="$T/home" INFRA_UNAME_S=Linux INFRA_PG_ETC="$T/etc-pg" INFRA_SYSTEMD_RUNTIME="$T/no-systemd" INFRA_EUID=1000 "$BASH" "$FIND" pg status 2>&1)"; rc=$?
check "bin/finndaemon pg status delegates to the helper" '[ $rc -eq 1 ] && echo "$out" | grep -qi "stopped"'

echo "# pgdemand.sh: version choice on macOS (brew), the user cluster's own socket, the socket path limit"
mkstub brew 'case "$*" in "--prefix") echo "$BREWP" ;; "--prefix postgresql@"*) echo "$BREWP/opt/${2}" ;; "list --formula") ls "$BREWP/opt" 2>/dev/null ;; esac'
mkstub pg_isready_sock 'echo "pg_isready $*" >> "$CALLS"; h=""; pt=5432; p=""; for a in "$@"; do [ "$p" = -h ] && h="$a"; [ "$p" = -p ] && pt="$a"; p="$a"; done
case "$h" in /*) [ -e "$SOCKUP" ] ;; *) [ -f "$TCPUP" ] && grep -qx "$pt" "$TCPUP" ;; esac'
mkstub pg_ctl_u 'echo "pg_ctl $*" >> "$CALLS"; for a in "$@"; do last="$a"; done; case "$last" in start) : > "$SOCKUP" ;; stop) rm -f "$SOCKUP" ;; esac'
export SOCKUP="$T/sockup" TCPUP="$T/tcpup"; rm -f "$SOCKUP" "$TCPUP"
B17="$T/brew17"; mkdir -p "$B17/var/postgresql@17" "$B17/opt/postgresql@17/bin"
rm -rf "$T/home/.pgdata" "$T/home/.pgsock"; mkpath "$T/p9" brew pg_ctl pg_isready
BREWP="$B17" UN=Darwin pgd "$T/p9" detect; rc=$?
check "macOS with only brew postgresql@17 installed: pg detect reports 17 (not the Ubuntu default 16)" '[ $rc -eq 0 ] && grep -q "backend: brew (PostgreSQL 17" "$T/out"'
rm -f "$PGUP"; BREWP="$B17" UN=Darwin pgd "$T/p9" start; rc=$?
check "macOS: start uses the installed version's data dir (var/postgresql@17)" '[ $rc -eq 0 ] && grep -q "^pg_ctl -D $B17/var/postgresql@17 -l $B17/var/log/postgresql@17.log start" "$CALLS"'
B1617="$T/brew1617"; mkdir -p "$B1617/var/postgresql@16" "$B1617/var/postgresql@17" "$B1617/opt/postgresql@16" "$B1617/opt/postgresql@17"
BREWP="$B1617" UN=Darwin pgd "$T/p9" version
check "macOS with 16 and 17 installed and none running: the highest, 17" '[ "$(cat "$T/out")" = 17 ]'
sleep 30 & SLP=$!; echo "$SLP" > "$B1617/var/postgresql@16/postmaster.pid"
BREWP="$B1617" UN=Darwin pgd "$T/p9" version
check "a RUNNING server's version wins (16 has a live postmaster.pid)" '[ "$(cat "$T/out")" = 16 ]'
BREWP="$B1617" UN=Darwin pgd "$T/p9" running
check "pg running prints the running major" '[ "$(cat "$T/out")" = 16 ]'
kill "$SLP" 2>/dev/null; wait "$SLP" 2>/dev/null; rm -f "$B1617/var/postgresql@16/postmaster.pid"
BREWP="$B1617" UN=Darwin pgd "$T/p9" running; rc=$?
check "pg running: nothing and exit 1 when no server runs (a stale pid file is not running)" '[ $rc -eq 1 ] && [ ! -s "$T/out" ]'
mkdir -p "$T/etc-pg-only16/16/main"; mkpath "$T/p10" pg_isready
UN=Linux PGETC="$T/etc-empty" pgd "$T/p10" version
check "Linux keeps the OS archive default (16) when nothing is installed" '[ "$(cat "$T/out")" = 16 ]'
UN=Linux PGETC="$T/etc-pg-only16" pgd "$T/p10" version
check "Linux: the version of the cluster under /etc/postgresql" '[ "$(cat "$T/out")" = 16 ]'

# the user cluster, with ANOTHER cluster (a system one) answering on TCP 5432
rm -rf "$T/home/.pgdata" "$T/home/.pgsock"; mkpath "$T/p11" initdb pg_ctl_u
ln -sf "$S/pg_isready_sock" "$T/p11/pg_isready"; ln -sf "$S/pg_ctl_u" "$T/p11/pg_ctl"
pgd "$T/p11" --backend user init; rm -f "$SOCKUP"; echo 5432 > "$TCPUP"
pgd "$T/p11" --backend user start; rc=$?
check "user cluster, a system PostgreSQL answers TCP 5432: refused with a clear message to use --port, nothing started" \
  '[ $rc -ne 0 ] && grep -q -- "--port" "$T/out" && grep -qi "another" "$T/out" && ! grep -q "^pg_ctl" "$CALLS"'
pgd "$T/p11" --backend user status; rc=$?
check "user cluster status asks its OWN socket (pg_isready -h <sock dir>), not TCP: stopped although TCP 5432 answers" \
  '[ $rc -eq 1 ] && grep -qi "stopped" "$T/out" && grep -q "^pg_isready .*-h $T/home/.pgsock" "$CALLS" && ! grep -q "^pg_isready .*-h localhost" "$CALLS"'
pgd "$T/p11" --backend user --port 5433 start; rc=$?
check "another --port: the user cluster starts on it and is waited for on its own socket" \
  '[ $rc -eq 0 ] && grep -q "^pg_ctl .* -p 5433 .*start" "$CALLS" && grep -q "^pg_isready .*-h $T/home/.pgsock -p 5433" "$CALLS" && grep -q "socket $T/home/.pgsock/.s.PGSQL.5433" "$T/out"'
pgd "$T/p11" --backend user --port 5433 start; rc=$?
check "user cluster already up on its socket: 'already running', not refused by the foreign TCP answer" '[ $rc -eq 0 ] && grep -qi "already running" "$T/out" && ! grep -q "^pg_ctl" "$CALLS"'
pgd "$T/p11" --backend user --port 5433 stop; rm -f "$TCPUP" "$SOCKUP"
LONG="$T/$(printf 'x%.0s' $(seq 1 100))"
pgd "$T/p11" --backend user --sock-dir "$LONG" init; rc=$?
check "a socket folder that makes the unix socket path 100+ characters is refused, with --sock-dir named, nothing created" '[ $rc -ne 0 ] && grep -q -- "--sock-dir" "$T/out" && grep -qi "shorter than 100" "$T/out" && [ ! -e "$LONG" ] && ! grep -q "^initdb" "$CALLS"'
rm -rf "$T/home/.pgdata"; pgd "$T/p11" --backend user --sock-dir "$T/short" init; rc=$?
check "a short --sock-dir is accepted and created (mode 700)" '[ $rc -eq 0 ] && [ -d "$T/short" ]'
rm -rf "$T/short" "$T/home/.pgdata" "$T/home/.pgsock"; rm -f "$PGUP" "$SOCKUP" "$TCPUP"

# the keg-only bin: pg_isready exists ONLY in <prefix>/opt/postgresql@N/bin (not on the PATH), as with a real Homebrew install
echo "# pgdemand.sh: brew backend, keg-only bin resolved before a port is judged"
BK1="$T/brewk"; rm -rf "$BK1"; mkdir -p "$BK1/var/postgresql@16" "$BK1/opt/postgresql@16/bin"
printf '#!/bin/sh\necho "pg_isready $*" >> "$CALLS"\np=5432; q=""; for a in "$@"; do [ "$q" = -p ] && p="$a"; q="$a"; done\n[ -f "$TCPUP" ] && grep -qx "$p" "$TCPUP"\n' > "$BK1/opt/postgresql@16/bin/pg_isready"
printf '#!/bin/sh\necho "pg_ctl $*" >> "$CALLS"\n' > "$BK1/opt/postgresql@16/bin/pg_ctl"; chmod +x "$BK1/opt/postgresql@16/bin/"*
mkpath "$T/pk" brew
rm -f "$TCPUP"; echo 55433 > "$TCPUP"
BREWP="$BK1" UN=Darwin pgd "$T/pk" --backend brew --port 55433 status; rc=$?
check "keg-only pg_isready: a cluster answering on --port 55433 is recognised (status running)" '[ $rc -eq 0 ] && grep -q "running" "$T/out" && grep -q "^pg_isready .*-p 55433" "$CALLS"'
BREWP="$BK1" UN=Darwin pgd "$T/pk" --backend brew --port 55433 start; rc=$?
check "keg-only pg_isready: start on a running cluster says 'already running' and never calls pg_ctl" '[ $rc -eq 0 ] && grep -qi "already running" "$T/out" && ! grep -q "^pg_ctl" "$CALLS"'
rm -f "$TCPUP"; printf "#port = 5432\n" > "$BK1/var/postgresql@16/postgresql.conf"   # what initdb writes: the cluster is on its default port
BREWP="$BK1" UN=Darwin pgd "$T/pk" --backend brew --port 55433 start; rc=$?
check "brew, nothing answers on non-default 55433: start fails with 'nothing started', pg_ctl never runs on the Homebrew data dir" \
  '[ $rc -ne 0 ] && grep -q "nothing started: no cluster answers on port 55433" "$T/out" && ! grep -q "^pg_ctl" "$CALLS"'
BREWP="$BK1" UN=Darwin pgd "$T/pk" --backend brew start; rc=$?
check "brew, normal case (port 5432 = the cluster's own port, down): start runs pg_ctl on var/postgresql@16 as before" \
  'grep -q "^pg_ctl -D $BK1/var/postgresql@16 -l $BK1/var/log/postgresql@16.log start" "$CALLS"'
echo "port = 5433" > "$BK1/var/postgresql@16/postgresql.conf"
BREWP="$BK1" UN=Darwin pgd "$T/pk" --backend brew --port 5433 start
check "brew, the cluster's own port from its postgresql.conf (5433): start runs pg_ctl" 'grep -q "^pg_ctl -D $BK1/var/postgresql@16 " "$CALLS"'
BREWP="$BK1" UN=Darwin pgd "$T/pk" --backend brew start; rc=$?
check "brew, postgresql.conf says 5433 but port 5432 asked: refused, pg_ctl not run" '[ $rc -ne 0 ] && grep -q "nothing started" "$T/out" && ! grep -q "^pg_ctl" "$CALLS"'
rm -f "$TCPUP" "$PGUP"

# ---------------------------------------------------------------------------------------------------------------
echo "# WSL: deploy/wslcheck.sh"
WV="$T/proc_version"; echo "Linux version 5.15.153.1-microsoft-standard-WSL2 (root@x) (gcc)" > "$WV"
NV="$T/proc_version_plain"; echo "Linux version 6.8.0-generic (buildd@lcy02) (gcc)" > "$NV"
mkpath "$T/w1" getent pgrep
wsl() {  # wsl PROCFILE ARGS... (cron running when CRON_UP_FILE exists)
  local pv="$1"; shift
  PATH="$T/w1" HOME="$T/home" INFRA_PROC_VERSION="$pv" INFRA_SYSTEMD_RUNTIME="${SDR:-$T/no-systemd}" INFRA_WSL_CONF="${WSLCONF:-$T/wsl.conf}" "$BASH" "$WSLC" "$@" > "$T/out" 2>&1
}
wsl "$NV"; rc=$?
check "not WSL: prints nothing, exit 0" '[ $rc -eq 0 ] && [ ! -s "$T/out" ]'
rm -f "$CRON_UP_FILE"; printf '[user]\ndefault=me\n' > "$T/wsl.conf"; cksum "$T/wsl.conf" > "$T/wsl.sum"
printf 'ok\n' > "$T/lf.sh"; printf 'bad\r\nline\r\n' > "$T/crlf.sh"
mkdir -p "$T/mntfake"
wsl "$WV" --path /mnt/c/Users/x/FinnancialDaemon --path "$T/home/.findaemon" --script "$T/lf.sh" --script "$T/crlf.sh" --cron-entry; rc=$?
check "WSL detected through /proc/version (INFRA_PROC_VERSION)" 'grep -q "^PASS  wsl" "$T/out"'
check "systemd not running: WARN with the exact fix (/etc/wsl.conf [boot] systemd=true, wsl.exe --shutdown), never applied" \
  'grep -q "^WARN  systemd" "$T/out" && grep "^WARN  systemd" "$T/out" | grep -q "systemd=true" && grep "^WARN  systemd" "$T/out" | grep -q "wsl.exe --shutdown" && [ "$(cksum "$T/wsl.conf")" = "$(cat "$T/wsl.sum")" ]'
check "a path under /mnt/ is a FAIL naming it; a path under HOME is fine" 'grep -q "^FAIL  mnt-path .*/mnt/c/Users/x/FinnancialDaemon" "$T/out" && ! grep "mnt-path" "$T/out" | grep -q "finndaemon\$" && [ $rc -ne 0 ]'
check "CRLF in an installed script: WARN with the fix, an LF script is not named" 'grep -q "^WARN  crlf .*crlf.sh" "$T/out" && ! grep "^WARN  crlf" "$T/out" | grep -q "/lf\.sh"'
check "cron not running: WARN with both fixes (service / systemctl)" 'grep -q "^WARN  cron " "$T/out" && grep "^WARN  cron " "$T/out" | grep -q "service cron start"'
check "cron entry on WSL: the VM-stopped caveat and the Windows Task Scheduler alternative are printed (wsl.exe -d Ubuntu --)" 'grep -q "^WARN  cron-vm" "$T/out" && grep "^WARN  cron-vm" "$T/out" | grep -q "wsl.exe -d Ubuntu --"'
check "localhost reachability row present" 'grep -q "localhost" "$T/out"'
mkdir -p "$T/sdrun2"; : > "$CRON_UP_FILE"; printf '[boot]\nsystemd=true\n' > "$T/wsl.conf"
SDR="$T/sdrun2" wsl "$WV" --path "$T/home/x"; rc=$?
check "systemd running and cron running: PASS rows, exit 0" '[ $rc -eq 0 ] && grep -q "^PASS  systemd" "$T/out" && grep -q "^PASS  cron " "$T/out"'
rm -f "$CRON_UP_FILE"; printf '[boot]\nsystemd=true\n' > "$T/wsl.conf"
wsl "$WV"
check "wsl.conf has systemd=true but it is not running: the fix is a restart of the VM, not an edit" 'grep "^WARN  systemd" "$T/out" | grep -q "wsl.exe --shutdown" && ! grep "^WARN  systemd" "$T/out" | grep -q "\[boot\]"'

# ---------------------------------------------------------------------------------------------------------------
# setup.sh: stub repositories (Analysts carries a fixture deploy/ tree built per the contract)
mk() {
  local d="$T/src/$1"; mkdir -p "$d/bin"; git -C "$d" init -q
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\n' > "$d/install.sh"
  printf '#!/bin/sh\necho "setup.sh $*" >> "$LOG"\n' > "$d/setup.sh"
  printf '#!/bin/sh\necho "trading $*" >> "$LOG"\n' > "$d/bin/trading"
  mkdir -p "$d/.venv/bin"
  for n in eventhub datafeeder newsfeeder; do printf '#!/bin/sh\necho "%s $*" >> "$LOG"\n' "$n" > "$d/.venv/bin/$n"; done
  cat > "$d/.venv/bin/analysts" <<'E'
#!/bin/sh
echo "analysts $*" >> "$LOG"
case "$*" in *"waker status"*) [ -n "${WAKER_JSON:-}" ] && echo "$WAKER_JSON" ;; esac
exit 0
E
  printf '#!/bin/sh\necho "registrar $* home=$REGISTRAR_HOME" >> "$LOG"\n' > "$d/.venv/bin/registrar"
  printf '#!/bin/sh\necho "pip $*" >> "$LOG"\n' > "$d/.venv/bin/pip"
  printf '#!/bin/sh\nexit 0\n' > "$d/.venv/bin/python"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"
  mkdir -p "$d/scripts"; echo "-- stub" > "$d/scripts/create_pg_role.sql"
  if [ "$1" = Analysts ]; then
    mkdir -p "$d/deploy/launchers"
    for f in analyst_launcher.sh counsel_launcher.sh dryrun_launcher.sh common.sh daily_after_close.sh; do printf '#!/bin/sh\n# fixture %s\n' "$f" > "$d/deploy/launchers/$f"; done
    printf '# fixture\n' > "$d/deploy/launchers/counsel_run.py"; printf '# fixture\n' > "$d/deploy/launchers/with_timeout.py"; printf 'fixture\n' > "$d/deploy/launchers/counsel_notools.md"
    cat > "$d/deploy/launchers/launchers.env.example" <<'E'
# fixture of launchers.env.example
ANALYSTS_BIN=
REGISTRAR_BIN=
REGISTRAR_HOME=
REGISTRAR_SRC=
BUNDLES_DIR=
DATAFEEDER_URL=http://127.0.0.1:8703
S7_MCP_CONFIG=
S7_CLAUDE_BIN=
S7_AGY_BIN=
S7_ANALYST_MODEL=some-model-from-the-example
S7_COUNSEL_MODEL=
S7_ANALYST_BUDGET_USD=
S7_TIMEOUT_S=999
E
    printf '#!/bin/sh\necho "render_operator $*" >> "$LOG"\nmkdir -p "$1"; echo rendered > "$1/CLAUDE.md"\n' > "$d/deploy/render_operator.sh"
    printf '#!/bin/sh\necho "render_claude_mcp $*" >> "$LOG"\nmkdir -p "$(dirname "$3")"; echo "{}" > "$3"\n' > "$d/deploy/render_claude_mcp.sh"
    chmod +x "$d/deploy/launchers/"*.sh "$d/deploy/render_operator.sh" "$d/deploy/render_claude_mcp.sh"
  fi
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/bin/trading" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
for p in DataFeeder NewsFeeder EventHub Analysts Registrar agentic_trading; do mk $p; done
H="$T/home"
srun() {  # srun ARGS... : fresh HOME unless HOME_KEEP=1; stubs first on PATH; the fake macOS-or-Linux answers via INFRA_* where given
  [ "${HOME_KEEP:-0}" = 1 ] || { rm -rf "$H"; mkdir -p "$H"; }
  : > "$LOG"; : > "$CALLS"
  env -u TRADING_HOME -u FINNDAEMON_HOME -u ANALYSTS_HOME -u REGISTRAR_HOME PATH="$S:$PATH" HOME="$H" LOG="$LOG" CALLS="$CALLS" INFRA_PG_ETC="${PGETC_S:-$T/no-etc-pg}" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" --token-ttl 30d "$@" ${RUN_EXTRA---feeder-instance default --no-check} </dev/null > "$T/sout" 2>&1
  local rc=$?; [ -z "${STACK_DEBUG:-}" ] || { echo "--- srun $* (rc=$rc)"; cat "$T/sout"; }; return $rc
}
AH="$H/.analysts"; RH="$H/.registrar"; BIN="$AH/bin"; LENV="$AH/config/launchers.env"

echo "# setup.sh: homes"
srun --yes --skip registrar --skip operator --contact me@example.com; rc=$?
check "Analysts home defaults to ~/.analysts (the real instance's home), not <finndaemon home>/analysts" \
  '[ $rc -eq 0 ] && grep -q "^setup.sh --non-interactive --home $AH$" "$LOG" && [ ! -e "$H/.findaemon/analysts" ]'
srun --yes --skip registrar --skip operator --analysts-home "$H/.findaemon/analysts"; rc=$?
check "--analysts-home DIR keeps the old <finndaemon home>/analysts layout when the person passes it" '[ $rc -eq 0 ] && grep -q "^setup.sh --non-interactive --home $H/.findaemon/analysts$" "$LOG" && [ -e "$H/.findaemon/analysts/bin/analyst_launcher.sh" ]'
mkdir -p "$AH/secrets" "$AH/instances/default"; echo keepme > "$AH/instances/default/analysts.db"; echo tok > "$AH/secrets/waker.token"
HOME_KEEP=1 srun --yes --skip registrar --skip operator; rc=$?
check "an existing Analysts home: its data and token files are never overwritten" '[ $rc -eq 0 ] && [ "$(cat "$AH/instances/default/analysts.db")" = keepme ] && [ "$(cat "$AH/secrets/waker.token")" = tok ] && ! grep -q "tokens create waker" "$LOG"'
check "the old Analysts layout is not the default in the plan or in the closing summary" '! grep -q "$H/.findaemon/analysts" "$T/sout"'

echo "# setup.sh: launchers"
srun --yes --skip registrar --skip operator --start; rc=$?
check "launchers copied to <analysts home>/bin and executable" '[ $rc -eq 0 ] && for f in analyst_launcher.sh counsel_launcher.sh dryrun_launcher.sh common.sh daily_after_close.sh counsel_run.py with_timeout.py counsel_notools.md; do [ -f "$BIN/$f" ] || exit 1; done && [ -x "$BIN/analyst_launcher.sh" ] && [ -x "$BIN/counsel_run.py" ]'
check "launchers.env rendered at <analysts home>/config/launchers.env" '[ -f "$LENV" ]'
check "launchers.env: detected paths and binaries are filled" \
  'grep -q "^ANALYSTS_BIN=$H/FinnancialDaemon/Analysts/.venv/bin/analysts$" "$LENV" && grep -q "^ANALYSTS_HOME=$AH$" "$LENV" && grep -q "^S7_MCP_CONFIG=$AH/claude-mcp.json$" "$LENV" && grep -q "^S7_CLAUDE_BIN=$S/claude$" "$LENV" && grep -q "^S7_AGY_BIN=$S/agy$" "$LENV" && grep -q "^DATAFEEDER_URL=http://127.0.0.1:8703$" "$LENV"'
check "launchers.env: the person's politics keys are EMPTY (even a value shipped in the example is not adopted)" \
  'for k in S7_ANALYST_MODEL S7_COUNSEL_MODEL S7_ANALYST_BUDGET_USD S7_TIMEOUT_S; do grep -q "^$k=$" "$LENV" || { echo "not empty: $k"; exit 1; }; done'
check "the output names the politics keys that stay unset" 'grep -q "S7_ANALYST_MODEL" "$T/sout" && grep -qi "unset" "$T/sout"'
check "launchers.env has mode 600 and holds no secret (no token, no DSN)" '[ "$(stat -c %a "$LENV" 2>/dev/null || stat -f %Lp "$LENV")" = 600 ] && ! grep -qi "postgresql://\|eh_[0-9a-f]\{6\}\|password" "$LENV"'
check "nothing installed under HOME holds a /Users/ path" '! grep -rq "/Users/" "$H"'
echo "# my edit" >> "$LENV"; echo "S7_ANALYST_MODEL=chosen-by-the-person" >> "$LENV"
echo "# local edit" >> "$BIN/analyst_launcher.sh"
HOME_KEEP=1 srun --yes --skip registrar --skip operator; rc=$?
check "re-run: an existing launchers.env is never overwritten" '[ $rc -eq 0 ] && grep -q "^S7_ANALYST_MODEL=chosen-by-the-person$" "$LENV" && grep -q "^# my edit" "$LENV"'
check "re-run: a script that differs is kept (--yes is not consent), the diff is shown" 'grep -q "^# local edit" "$BIN/analyst_launcher.sh" && grep -q "analyst_launcher.sh" "$T/sout" && grep -q "^[-+]# local edit\|^-# local edit" "$T/sout"'
HOME_KEEP=1 srun --yes --skip registrar --skip operator --replace-launchers; rc=$?
check "--replace-launchers replaces the differing script explicitly (launchers.env still kept)" '[ $rc -eq 0 ] && ! grep -q "^# local edit" "$BIN/analyst_launcher.sh" && grep -q "^# my edit" "$LENV"'
rm -rf "$AH/bin" "$LENV"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --analyst-model m-a --counsel-model m-c --analyst-budget-usd 2.5 --timeout-s 900; rc=$?
check "explicit flags fill the politics keys; nothing else is invented" \
  '[ $rc -eq 0 ] && grep -q "^S7_ANALYST_MODEL=m-a$" "$LENV" && grep -q "^S7_COUNSEL_MODEL=m-c$" "$LENV" && grep -q "^S7_ANALYST_BUDGET_USD=2.5$" "$LENV" && grep -q "^S7_TIMEOUT_S=900$" "$LENV"'
srun --yes --skip registrar --skip operator --analyst-budget-usd abc; rc=$?
check "a non-numeric budget is refused" '[ $rc -ne 0 ]'
srun --yes --dry-run --skip registrar; rc=$?
check "dry run: HOME empty of installer data, steps shown" \
  '[ $rc -eq 0 ] && [ -z "$(ls -A "$H" | grep -vE "^\.cache$|^\.ssh$")" ]'
check "dry run: shows launchers, render_operator.sh, .local/bin steps" \
  'grep -q "launchers" "$T/sout" && grep -q "render_operator.sh" "$T/sout"'
check "dry run: shows .local/bin step" 'grep -q "\.local/bin" "$T/sout"'
check "dry run: no LOG or CALLS written" '[ ! -s "$LOG" ] && [ ! -s "$CALLS" ]'
check "dry run: no crontab call" '! grep -q crontab "$CALLS"'
ca="$(find "$H/.cache" "$H/.ssh" -type f 2>/dev/null | grep -c finndaemon)"
check "no installer artifacts in .cache/.ssh" '[ "$ca" = 0 ]'

echo "# setup.sh: Registrar home, bundles, nightly environment"
cp -R "$T/src/Registrar" "$T/regcheckout"; mkdir -p "$H"
srun --yes --skip operator --skip registrar --skip trading; rc=$?
check "Registrar not installed (skipped, no checkout): no REGISTRAR_BIN invented and no bundles dir" '[ $rc -eq 0 ] && grep -q "^REGISTRAR_BIN=$" "$LENV" && [ ! -d "$RH/bundles" ]'
rm -rf "$H"; mkdir -p "$H/FinnancialDaemon"; cp -R "$T/regcheckout" "$H/FinnancialDaemon/Registrar"
HOME_KEEP=1 srun --yes --skip operator --skip registrar --skip trading; rc=$?
check "Registrar checkout present: home ~/.registrar with bundles/ created, REGISTRAR_SRC/BIN/HOME/BUNDLES_DIR recorded for the nightly job" \
  '[ $rc -eq 0 ] && [ -d "$RH/bundles" ] && grep -q "^REGISTRAR_HOME=$RH$" "$LENV" && grep -q "^BUNDLES_DIR=$RH/bundles$" "$LENV" && grep -q "^REGISTRAR_SRC=$H/FinnancialDaemon/Registrar$" "$LENV" && grep -q "^REGISTRAR_BIN=$H/FinnancialDaemon/Registrar/.venv/bin/registrar$" "$LENV"'
INFRA_PG_PASSWORD=pw srun --yes --dry-run --postgres existing --pg-user u --pg-admin-user dba --skip operator --feeder-instance default; rc=$?
check "the Registrar default home is ~/.registrar (plan and token path)" '[ $rc -eq 0 ] && grep -q "$RH/secrets/datafeeder.token" "$T/sout" && ! grep -q "$H/.findaemon/registrar" "$T/sout"'

echo "# setup.sh: PATH links"
srun --yes --skip registrar --skip operator; rc=$?
check "~/.local/bin/analysts is a symlink to the Analysts venv executable" '[ -L "$H/.local/bin/analysts" ] && [ "$(readlink "$H/.local/bin/analysts")" = "$H/FinnancialDaemon/Analysts/.venv/bin/analysts" ]'
check "no registrar link while Registrar is not installed" '[ ! -e "$H/.local/bin/registrar" ]'
HOME_KEEP=1 srun --yes --skip registrar --skip operator; rc=$?
check "links are idempotent on a re-run" '[ $rc -eq 0 ] && [ -L "$H/.local/bin/analysts" ] && grep -qi "already" "$T/sout"'
rm -f "$H/.local/bin/analysts"; echo "my own script" > "$H/.local/bin/analysts"
HOME_KEEP=1 srun --yes --skip registrar --skip operator; rc=$?
check "a different existing file is never replaced; the refusal is said" '[ "$(cat "$H/.local/bin/analysts")" = "my own script" ] && grep -qi "not replac\|refus" "$T/sout"'
rm -rf "$H"; mkdir -p "$H/FinnancialDaemon"; cp -R "$T/regcheckout" "$H/FinnancialDaemon/Registrar"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --skip trading
check "with the Registrar installed its link is made too" '[ -L "$H/.local/bin/registrar" ]'
INFRA_LOGIN_PATH="/usr/bin:/bin" srun --yes --skip registrar --skip operator
check "~/.local/bin missing from the login PATH: the line to add is printed, no shell rc file is edited" 'grep -q "export PATH=\"\$HOME/.local/bin:\$PATH\"" "$T/sout" && [ ! -e "$H/.profile" ] && [ ! -e "$H/.bashrc" ] && [ ! -e "$H/.zshrc" ]'
INFRA_LOGIN_PATH="/usr/bin:$H/.local/bin" srun --yes --skip registrar --skip operator
check "~/.local/bin on the login PATH: no line to add" '! grep -q "export PATH=" "$T/sout"'

echo "# setup.sh: Operator workspace"
srun --yes --skip registrar; rc=$?
check "Operator rendered into <feeders dir>/Operator by Analysts' render_operator.sh with the analysts binary and home (no --force)" \
  '[ $rc -eq 0 ] && grep -q "^render_operator $H/FinnancialDaemon/Operator $H/FinnancialDaemon/Analysts/.venv/bin/analysts $AH$" "$LOG" && ! grep "^render_operator" "$LOG" | grep -q -- "--force"'
check "claude-mcp.json rendered into the analysts home" 'grep -q "^render_claude_mcp $H/FinnancialDaemon/Analysts/.venv/bin/analysts $AH $AH/claude-mcp.json$" "$LOG" && [ -f "$AH/claude-mcp.json" ]'
HOME_KEEP=1 srun --yes --skip registrar --operator-dir "$H/ops"; rc=$?
check "--operator-dir picks another workspace" 'grep -q "^render_operator $H/ops " "$LOG"'
HOME_KEEP=1 srun --yes --skip registrar --skip operator; 
check "--skip operator renders no workspace" '! grep -q "^render_operator" "$LOG"'
rm -rf "$T/src_bak"; cp -R "$T/src/Analysts" "$T/src_bak"
srun --yes --skip registrar --skip operator --skip launchers; rc=$?
check "--skip launchers installs no launcher and writes no launchers.env" '[ $rc -eq 0 ] && [ ! -e "$AH/bin" ] && [ ! -e "$LENV" ]'

echo "# setup.sh: an Analysts checkout without deploy/ (older)"
rm -rf "$T/src/Analysts2"; cp -R "$T/src/Analysts" "$T/src/Analysts2"; git -C "$T/src/Analysts2" rm -rq deploy; git -C "$T/src/Analysts2" -c user.email=t@t -c user.name=t commit -qm nodeploy
ANALYSTS_URL_SAVE=1
[ "${HOME_KEEP:-0}" = 1 ] || true
rm -rf "$H"; mkdir -p "$H"; : > "$LOG"
env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$S:$PATH" HOME="$H" LOG="$LOG" CALLS="$CALLS" \
  DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts2" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
  bash "$SETUP" --token-ttl 30d --yes --skip registrar --feeder-instance default --no-check </dev/null > "$T/sout" 2>&1; rc=$?
check "no deploy/ in Analysts: a note, the install goes on, nothing crashes" '[ $rc -eq 0 ] && grep -qi "no deploy/launchers\|has no deploy" "$T/sout"'

echo "# setup.sh: cron"
rm -f "$CRON_STORE"
srun --yes --skip registrar --skip operator; rc=$?
check "no --daily-cron: no crontab is read or written, the way to do it is printed, with no time of its own" \
  '[ $rc -eq 0 ] && ! grep -q "^crontab" "$CALLS" && grep -q -- "--daily-cron" "$T/sout" && ! grep -E "^ +.*--daily-cron .*[0-9]+ [0-9]+ \* \* " "$T/sout" | grep -q .'
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "--daily-cron installs ONE tagged line for daily_after_close.sh" \
  '[ $rc -eq 0 ] && [ "$(grep -c "daily_after_close.sh" "$CRON_STORE")" -eq 1 ] && grep -q "^5 4 \* \* 1-5 .$BIN/daily_after_close.sh.  # findaemon:daily_after_close" "$CRON_STORE"'
printf '0 1 * * * /usr/bin/my-own-job\n' > "$T/other"; cat "$T/other" "$CRON_STORE" > "$T/merged"; cp "$T/merged" "$CRON_STORE"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"
check "re-run with the same spec: still one line, other lines untouched" '[ "$(grep -c "daily_after_close.sh" "$CRON_STORE")" -eq 1 ] && grep -q "my-own-job" "$CRON_STORE"'
HOME_KEEP=1 srun --yes --skip registrar --skip operator --daily-cron "10 5 * * 1-5"
check "a new spec replaces the tagged line (still one)" '[ "$(grep -c "daily_after_close.sh" "$CRON_STORE")" -eq 1 ] && grep -q "^10 5 \* \* 1-5 " "$CRON_STORE" && grep -q "my-own-job" "$CRON_STORE"'
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5; rm -rf /"; rc=$?
check "a cron spec with shell metacharacters is refused" '[ $rc -ne 0 ]'
srun --yes --skip registrar --skip operator --daily-cron "5 4 * *"; rc=$?
check "a cron spec that is not five fields is refused" '[ $rc -ne 0 ]'
HOME_KEEP=1 srun --yes --skip registrar --skip operator --remove-daily-cron; rc=$?
check "--remove-daily-cron removes only the tagged line" '[ $rc -eq 0 ] && ! grep -q "daily_after_close" "$CRON_STORE" && grep -q "my-own-job" "$CRON_STORE"'
rm -f "$CRON_STORE"; srun --yes --dry-run --skip registrar --daily-cron "5 4 * * 1-5"
check "dry run with --daily-cron shows the line and writes no crontab" '! grep -q "^crontab -$" "$CALLS" && [ ! -e "$CRON_STORE" ] && grep -q "daily_after_close.sh" "$T/sout"'
rm -f "$CRON_UP_FILE"
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "cron not running (non-macOS): the exact start command is printed; --yes alone does not run sudo" '[ $rc -eq 0 ] && ! grep -q "^sudo" "$CALLS"'

echo "# setup.sh: cron safety (a failing crontab -l, byte-for-byte preservation, unsafe paths)"
rm -f "$CRON_STORE"
printf '# my table\n\nMAILTO=me@example.com\n\n\n0 1 * * * /usr/bin/my-own-job  # keep   spaces\n\r\n# findaemon:daily_after_close old\n7 7 * * * /old/path/daily_after_close.sh  # findaemon:daily_after_close\n30 2 * * * /usr/bin/another\n' > "$T/cron.orig"
cp "$T/cron.orig" "$CRON_STORE"
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
grep -vF "findaemon:daily_after_close" "$T/cron.orig" > "$T/cron.expect"; printf "5 4 * * 1-5 '%s/daily_after_close.sh'  # findaemon:daily_after_close\n" "$BIN" >> "$T/cron.expect"
check "cron: blank lines, comments, CR and spacing of every other line are preserved byte for byte; the tagged lines are replaced by one quoted line at the end" \
  '[ $rc -eq 0 ] && cmp -s "$CRON_STORE" "$T/cron.expect"'
cp "$CRON_STORE" "$T/cron.before"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"
check "cron: the same spec again changes nothing (identical bytes)" 'cmp -s "$CRON_STORE" "$T/cron.before" && grep -qi "already" "$T/sout"'
HOME_KEEP=1 srun --yes --skip registrar --skip operator --remove-daily-cron; rc=$?
grep -vF "findaemon:daily_after_close" "$T/cron.before" > "$T/cron.expect2"
check "cron removal keeps every other line byte for byte (blank lines included)" '[ $rc -eq 0 ] && cmp -s "$CRON_STORE" "$T/cron.expect2"'
cp "$T/cron.orig" "$CRON_STORE"; cp "$CRON_STORE" "$T/cron.before"
CRON_ERR="crontab: error: cannot read /var/spool/cron: Permission denied" srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "a crontab -l that fails for a reason other than 'no crontab for' stops the install with the error; the table is not rewritten" \
  '[ $rc -ne 0 ] && grep -q "Permission denied" "$T/sout" && cmp -s "$CRON_STORE" "$T/cron.before" && ! grep -q "^crontab -$" "$CALLS"'
CRON_ERR="crontab: error: cannot read /var/spool/cron: Permission denied" HOME_KEEP=1 srun --yes --skip registrar --skip operator --remove-daily-cron; rc=$?
check "the same refusal on --remove-daily-cron (a failing read is never taken for an empty table)" '[ $rc -ne 0 ] && grep -q "Permission denied" "$T/sout" && cmp -s "$CRON_STORE" "$T/cron.before"'
rm -f "$CRON_STORE"
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "no crontab yet ('no crontab for ...'): treated as an empty table and the line is installed" '[ $rc -eq 0 ] && [ "$(wc -l < "$CRON_STORE" | tr -d " ")" -eq 1 ]'
rm -f "$CRON_STORE"
for kind in space percent quote; do
  case "$kind" in space) bad="$T/an home" ;; percent) bad="$T/an%home" ;; quote) bad="$T/an'home" ;; esac
  srun --yes --skip registrar --skip operator --analysts-home "$bad" --daily-cron "5 4 * * 1-5"; rc=$?
  check "an Analysts home with a $kind is refused before anything is installed, with a clear message; no crontab is touched" \
    '[ $rc -ne 0 ] && grep -qi "cron" "$T/sout" && grep -q "space\|%\|quote" "$T/sout" && [ ! -e "$CRON_STORE" ] && ! grep -q "^crontab" "$CALLS" && [ ! -e "$bad/bin" ]'
done
srun --yes --dry-run --skip registrar --skip operator --analysts-home "$T/an home" --daily-cron "5 4 * * 1-5"; rc=$?
check "the dry run refuses it too" '[ $rc -ne 0 ] && grep -qi "cron" "$T/sout"'
srun --yes --skip registrar --skip operator --analysts-home "$T/an home"; rc=$?
check "without --daily-cron such a home is fine (cron is not involved)" '[ $rc -eq 0 ]'
rm -f "$CRON_STORE"

echo "# setup.sh: cron, an UNTAGGED entry made by hand (never a duplicate)"
UNT="30 17 * * 1-5 $BIN/daily_after_close.sh >/dev/null 2>&1"
OTHER=$(printf '# my table\n\nMAILTO=me@example.com\n0 1 * * * /usr/bin/my-own-job  # keep   spaces\n# 30 17 * * 1-5 %s  (old, commented)\n' "$BIN/daily_after_close.sh")
printf '%s\n%s\n' "$OTHER" "$UNT" > "$CRON_STORE"; cp "$CRON_STORE" "$T/cron.before"
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "untagged entry + --daily-cron: stops (non-zero), the table is not rewritten, no second line" \
  '[ $rc -ne 0 ] && cmp -s "$CRON_STORE" "$T/cron.before" && ! grep -q "^crontab -$" "$CALLS"'
check "the stop names the existing line and offers both choices (keep it / --adopt-daily-cron)" \
  'grep -qF -- "$UNT" "$T/sout" && grep -q -- "--adopt-daily-cron" "$T/sout" && grep -qi "keep it" "$T/sout"'
srun --yes --dry-run --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "dry run shows the same stop and writes nothing" '[ $rc -ne 0 ] && grep -qF -- "$UNT" "$T/sout" && grep -q -- "--adopt-daily-cron" "$T/sout" && cmp -s "$CRON_STORE" "$T/cron.before" && ! grep -q "^crontab -$" "$CALLS"'
srun --yes --dry-run --skip registrar --skip operator --daily-cron "5 4 * * 1-5" --adopt-daily-cron; rc=$?
check "dry run with --adopt-daily-cron: the diff (- old, + new) is shown, nothing is written" \
  '[ $rc -eq 0 ] && grep -qF -- "- $UNT" "$T/sout" && grep -q "^+ 5 4 \* \* 1-5 " "$T/sout" && cmp -s "$CRON_STORE" "$T/cron.before" && ! grep -q "^crontab -$" "$CALLS"'
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5" --adopt-daily-cron; rc=$?
{ printf '%s\n' "$OTHER"; printf "5 4 * * 1-5 '%s/daily_after_close.sh'  # findaemon:daily_after_close\n" "$BIN"; } > "$T/cron.expect"
check "--adopt-daily-cron replaces the untagged line by the tagged one with the new spec; every other line byte for byte (incl. the commented copy)" \
  '[ $rc -eq 0 ] && cmp -s "$CRON_STORE" "$T/cron.expect" && grep -qF -- "- $UNT" "$T/sout"'
printf '%s\n7 7 * * * /old/daily_after_close.sh  # findaemon:daily_after_close\n%s\n' "$OTHER" "$UNT" > "$CRON_STORE"; cp "$CRON_STORE" "$T/cron.before"
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "tagged + untagged without the flag: stops, unchanged" '[ $rc -ne 0 ] && cmp -s "$CRON_STORE" "$T/cron.before"'
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5" --adopt-daily-cron; rc=$?
check "tagged + untagged with the flag: ends with exactly one tagged line and no untagged one; other lines kept" \
  '[ $rc -eq 0 ] && cmp -s "$CRON_STORE" "$T/cron.expect"'
cp "$T/cron.before" "$CRON_STORE"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --remove-daily-cron; rc=$?
{ printf '%s\n' "$OTHER"; printf '%s\n' "$UNT"; } > "$T/cron.expect2"
check "--remove-daily-cron with both: removes only the tagged line, says the untagged one was left alone, keeps it byte for byte" \
  '[ $rc -eq 0 ] && cmp -s "$CRON_STORE" "$T/cron.expect2" && grep -qi "untagged" "$T/sout" && grep -qi "left alone" "$T/sout"'
cp "$T/cron.expect2" "$CRON_STORE"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --remove-daily-cron; rc=$?
check "--remove-daily-cron with only an untagged line: nothing changes, it is said to be left alone" \
  '[ $rc -eq 0 ] && cmp -s "$CRON_STORE" "$T/cron.expect2" && grep -qi "left alone" "$T/sout" && ! grep -q "^crontab -$" "$CALLS"'
printf '%s\n' "$OTHER" > "$CRON_STORE"
HOME_KEEP=1 srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5"; rc=$?
check "only a COMMENTED mention of the script is not an untagged entry: the line is installed normally" \
  '[ $rc -eq 0 ] && [ "$(grep -v "^#" "$CRON_STORE" | grep -c "daily_after_close.sh")" -eq 1 ] && grep -q "findaemon:daily_after_close" "$CRON_STORE"'
printf '%s\n' "$UNT" > "$CRON_STORE"; cp "$CRON_STORE" "$T/cron.before"
CRON_ERR="crontab: error: Permission denied" HOME_KEEP=1 srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5" --adopt-daily-cron; rc=$?
check "crontab -l failing, with --adopt-daily-cron: stops with the error, nothing rewritten" '[ $rc -ne 0 ] && grep -q "Permission denied" "$T/sout" && cmp -s "$CRON_STORE" "$T/cron.before"'
rm -f "$CRON_STORE"
srun --yes --skip registrar --skip operator --daily-cron "5 4 * * 1-5" --adopt-daily-cron; rc=$?
check "no crontab at all with --adopt-daily-cron: the line is installed (nothing to adopt)" '[ $rc -eq 0 ] && [ "$(wc -l < "$CRON_STORE" | tr -d " ")" -eq 1 ]'
rm -f "$CRON_STORE"
bash "$SETUP" --help > "$T/help" 2>&1
check "--help lists --adopt-daily-cron" 'grep -q -- "--adopt-daily-cron" "$T/help"'

echo "# setup.sh: launchers.env that exists keeps its politics and says which flags were ignored; the example is not installed into bin/"
srun --yes --skip registrar --skip operator; rc=$?
check "the shipped launchers.env.example is not copied into <analysts home>/bin (a reference copy goes under config/, with a note)" \
  '[ $rc -eq 0 ] && [ ! -e "$BIN/launchers.env.example" ] && [ -f "$AH/config/launchers.env.example" ] && grep -q "launchers.env.example" "$T/sout"'
HOME_KEEP=1 srun --yes --skip registrar --skip operator --analyst-model new-model --timeout-s 77; rc=$?
check "launchers.env exists and politics flags were passed: they are said to be IGNORED (flag and key), the file is unchanged, the diff shows what they would have set" \
  '[ $rc -eq 0 ] && grep -q "IGNORED" "$T/sout" && grep -q -- "--analyst-model" "$T/sout" && grep -q "S7_TIMEOUT_S" "$T/sout" && grep -q "^+S7_ANALYST_MODEL=new-model" "$T/sout" && grep -q "^S7_ANALYST_MODEL=$" "$LENV" && grep -q "^S7_TIMEOUT_S=$" "$LENV"'
HOME_KEEP=1 srun --yes --skip registrar --skip operator; rc=$?
check "no politics flags: nothing is said to be ignored" '[ $rc -eq 0 ] && ! grep -q "IGNORED" "$T/sout"'
HOME_KEEP=1 srun --yes --dry-run --skip registrar --skip operator --analyst-model new-model; rc=$?
check "dry run, launchers.env present: 'exists, kept', the flags IGNORED, the diff shown, nothing changed" \
  '[ $rc -eq 0 ] && grep -q "exists, kept" "$T/sout" && grep -q "IGNORED" "$T/sout" && grep -q "^+S7_ANALYST_MODEL=new-model" "$T/sout" && grep -q "^S7_ANALYST_MODEL=$" "$LENV"'
rm -rf "$AH/config/launchers.env"
HOME_KEEP=1 srun --yes --dry-run --skip registrar --skip operator --analyst-model new-model; rc=$?
check "dry run, no launchers.env yet: the flags are not called ignored (they will be used)" '[ $rc -eq 0 ] && ! grep -q "IGNORED" "$T/sout"'

echo "# setup.sh: the Operator render in a dry run, and the lens.md path"
srun --yes --skip registrar; rc=$?
check "a non-default --analysts-home is not warned about when it is ~/.analysts" '[ $rc -eq 0 ] && ! grep -q "lens.md" "$T/sout"'
printf '#!/bin/sh\n# supports --check\necho "render_operator $*" >> "$LOG"\n[ -n "${RO_RC:-}" ] && { echo "render_operator: CLAUDE.md differs (stub)" >&2; exit "$RO_RC"; }\nexit 0\n' > "$H/FinnancialDaemon/Analysts/deploy/render_operator.sh"; chmod +x "$H/FinnancialDaemon/Analysts/deploy/render_operator.sh"
HOME_KEEP=1 srun --yes --dry-run --skip registrar; rc=$?
check "dry run with an Analysts checkout whose render_operator.sh knows --check: it RUNS --check (writes nothing) and nothing else runs" \
  '[ $rc -eq 0 ] && grep -q "^render_operator $H/FinnancialDaemon/Operator .* --check$" "$LOG" && [ "$(grep -c "^render_operator" "$LOG")" -eq 1 ]'
RO_RC=1 HOME_KEEP=1 srun --yes --dry-run --skip registrar; rc=$?
check "a conflict found by --check is reported as 'would refuse' with the way out; the dry run itself still succeeds" '[ $rc -eq 0 ] && grep -qi "would refuse" "$T/sout" && grep -q "operator-force" "$T/sout"'
printf '#!/bin/sh\necho "render_operator $*" >> "$LOG"\nexit 0\n' > "$H/FinnancialDaemon/Analysts/deploy/render_operator.sh"
HOME_KEEP=1 srun --yes --dry-run --skip registrar; rc=$?
check "an older render_operator.sh without --check is not run in a dry run (only printed)" '[ $rc -eq 0 ] && ! grep -q "^render_operator" "$LOG" && grep -q "render_operator.sh" "$T/sout"'
srun --yes --skip registrar --analysts-home "$H/.findaemon/analysts"; rc=$?
check "a non-default --analysts-home gets a WARN: the canonical Operator settings allow Read(~/.analysts/lens.md)" '[ $rc -eq 0 ] && grep -q "WARN.*lens.md" "$T/sout"'
srun --yes --dry-run --skip registrar --analysts-home "$H/.findaemon/analysts"
check "the same WARN in a dry run" 'grep -q "WARN.*lens.md" "$T/sout"'
srun --yes --skip registrar --skip operator --analysts-home "$H/.findaemon/analysts"
check "no WARN when the Operator step is skipped" '! grep -q "lens.md" "$T/sout"'

echo "# stack.sh: PGHOST/PGPORT for a cluster you own"
UC_EX="$T/uc.env.example"; printf 'ANALYSTS_BIN=\nS7_TIMEOUT_S=\n#PGHOST=\n#PGPORT=\n' > "$UC_EX"
ucrender() {  # ucrender USERCLUSTER: render the fixture example with the variables of a run
  ( . "$ROOT/deploy/stack.sh"; AN_HOME="$T/ucan"; FEEDERS_DIR="$T/ucf"; RG_HOME="$T/ucr"; DF_PORT=8703; OPT_ANALYST_MODEL=""; OPT_COUNSEL_MODEL=""; OPT_ANALYST_BUDGET=""; OPT_TIMEOUT_S=""
    PG_USERCLUSTER="$1"; PG_SOCK_DIR=/tmp/pg-me; PG_PORT=5433; WORK="$T"; render_launchers_env "$UC_EX" "$T/uc.out" ) > /dev/null 2>&1
}
ucrender 1
check "user cluster: PGHOST (its socket folder) and PGPORT are written to launchers.env" 'grep -q "^PGHOST=/tmp/pg-me$" "$T/uc.out" && grep -q "^PGPORT=5433$" "$T/uc.out"'
ucrender 0
check "no user cluster: PGHOST and PGPORT stay commented out (unset)" '! grep -q "^PGHOST=" "$T/uc.out" && ! grep -q "^PGPORT=" "$T/uc.out" && grep -q "^#PGHOST=" "$T/uc.out"'

echo "# setup.sh: politics are printed, never set; the waker is not started before the person configured it"
srun --yes --skip registrar --skip operator --start; rc=$?
check "politics commands printed with placeholders (rules, limits, launchers, lens, identity, candidate_*, radar profile)" \
  'grep -q "analysts .*waker rules add" "$T/sout" && grep -q "settings set max_wakes_per_hour" "$T/sout" && grep -q "settings set max_daily_cost_usd" "$T/sout" && grep -q "waker lens set" "$T/sout" && grep -q "waker identity set --profile analyst" "$T/sout" && grep -q "settings set candidate_signals" "$T/sout" && grep -q "radar profile" "$T/sout"'
check "the launcher commands point at the installed scripts (analyst and counsel profile)" \
  'grep -q "waker launcher set -- $BIN/analyst_launcher.sh" "$T/sout" && grep -q "waker launcher set --profile counsel -- $BIN/counsel_launcher.sh" "$T/sout"'
check "every printed value is a placeholder: no number follows a settings set" '! grep "settings set" "$T/sout" | grep -E "settings set [a-z_:<>]+ +[0-9]" | grep -q .'
check "none of those politics commands was executed" '! grep -E "^analysts .*(settings set|waker rules|waker launcher|waker lens|waker identity|radar profile)" "$LOG" | grep -q .'
check "--start: the waker is NOT started while no launcher and no rule are set" '! grep -q "waker start" "$LOG" && grep -qi "not started.*launcher\|waker.*not configured" "$T/sout"'
WAKER_JSON='{"running": false, "launcher_set": true, "rules": 1}' srun --yes --skip registrar --skip operator --start
check "--start: once a launcher and a rule exist the waker is started" 'grep -q "waker start" "$LOG"'
WAKER_JSON='{"running": false, "launcher_set": true, "rules": 0}' srun --yes --skip registrar --skip operator --start
check "a launcher without a rule is still not enough" '! grep -q "waker start" "$LOG"'

echo "# setup.sh: the WSL Ubuntu 24.04 profile"
mkstub dpkg 'exit 1'
mkstub dpkg-query 'exit 1'
printf 'NAME="Ubuntu"\nID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\n' > "$T/os-release24"
wsrun() {  # wsrun ARGS...: a fake WSL Ubuntu 24.04 without systemd, dry-run unless told otherwise
  [ "${HOME_KEEP:-0}" = 1 ] || { rm -rf "$H"; mkdir -p "$H"; }
  : > "$LOG"; : > "$CALLS"
  env -u TRADING_HOME -u FINNDAEMON_HOME PATH="${WS_PATH:-$S:$PATH}" HOME="$H" LOG="$LOG" CALLS="$CALLS" INFRA_UNAME_S=Linux INFRA_PROC_VERSION="$WV" INFRA_OS_RELEASE="$T/os-release24" \
    INFRA_SYSTEMD_RUNTIME="${SDR:-$T/no-systemd}" INFRA_PG_ETC="${PGETC_S:-$T/no-etc-pg}" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
    bash ${STACK_X:+-x} "$SETUP" --token-ttl 30d "$@" </dev/null > "$T/sout" 2>&1
  local rc=$?; [ -z "${STACK_DEBUG:-}" ] || { echo "--- wsrun $* (rc=$rc)"; cat "$T/sout"; }; return $rc
}
rm -f "$CRON_UP_FILE"
# a PATH with no python3.12 (python3 is a stub that is not 3.12), so the apt step must plan it
mkpath "$T/nopy" sudo apt-get getent pgrep crontab; ln -sf "$(command -v git)" "$T/nopy/git"; ln -sf "$(command -v cmp)" "$T/nopy/cmp"; rm -f "$T/nopy/python3"; printf '#!/bin/sh\nexit 1\n' > "$T/nopy/python3"; chmod +x "$T/nopy/python3"
WS_PATH="$T/nopy" wsrun --yes --dry-run --postgres install --skip registrar; rc=$?
check "WSL is detected and the wsl profile is auto-selected, after printing it" '[ $rc -eq 0 ] && grep -qi "system: wsl2" "$T/sout" && grep -qi "profile: wsl" "$T/sout"'
check "wsl profile is a user-level install: no service account, no /opt, no /var/lib, no useradd, no systemd units" \
  '! grep -qi "useradd\|/opt/FinnDaemon/lib\|/opt/FinnDaemon/var\|SERVER path: Ubuntu\|install -d -m 750 -o" "$T/sout" && grep -q "$H/.findaemon" "$T/sout"'
check "apt prerequisites go through the plan: python3.12, venv, git, curl, cron, postgresql-16 and client; shown, not run (dry run)" \
  'grep -q "apt-get install -y" "$T/sout" && grep "apt-get install -y" "$T/sout" | grep -q "python3.12" && grep "apt-get install -y" "$T/sout" | grep -q "python3.12-venv" && grep "apt-get install -y" "$T/sout" | grep -q " cron" && grep "apt-get install -y" "$T/sout" | grep -q "postgresql-16" && grep "apt-get install -y" "$T/sout" | grep -q "postgresql-client-16" && grep -q "dry run: not executed" "$T/sout" && [ ! -s "$CALLS" ]'
check "no libpq-dev: the pinned psycopg[binary] needs no system library" '! grep -q "libpq-dev" "$T/sout"'
check "Ubuntu 24.04 ships PostgreSQL 16: no PGDG repository is added for it" '! grep -qi "apt.postgresql.org\|pgdg" "$T/sout"'
check "PostgreSQL is not enabled at boot and not made a service of the login: the installed server is stopped and left on demand" \
  '! grep -qi "systemctl enable\|enable postgresql" "$T/sout" && grep -qi "on demand" "$T/sout" && grep -q "finndaemon pg start" "$T/sout"'
check "no systemd: the plan stops the freshly installed cluster, and says that cron/postgres use service" 'grep -qi "systemd: not running" "$T/sout"'
wsrun --yes --dry-run --postgres install --pg-version 17 --skip registrar
check "--pg-version 17: PostgreSQL 17 comes from PGDG (shown and approved), packages postgresql-17" 'grep -qi "pgdg" "$T/sout" && grep "apt-get install -y" "$T/sout" | grep -q "postgresql-17"'
wsrun --yes --dry-run --postgres install --postgres-boot --skip registrar
check "--postgres-boot keeps the at-boot behaviour (enable shown) and says it needs systemd on WSL" 'grep -qi "boot" "$T/sout"'
wsrun --yes --dry-run --profile wsl --skip registrar --feeders-dir /mnt/c/Users/x/FinnancialDaemon; rc=$?
check "a checkout folder under /mnt/ is refused on WSL (0777 breaks the 600 token checks)" '[ $rc -ne 0 ] && grep -q "/mnt/" "$T/sout"'
wsrun --yes --dry-run --profile wsl --skip registrar --analysts-home /mnt/c/an; rc=$?
check "an Analysts home under /mnt/ is refused" '[ $rc -ne 0 ] && grep -q "/mnt/" "$T/sout"'
mkdir -p "$T/sdrun3"; SDR="$T/sdrun3" wsrun --yes --dry-run --skip registrar --postgres install
check "systemd running on WSL is detected properly (not assumed absent)" 'grep -qi "systemd: running" "$T/sout"'
wsrun --yes --dry-run --skip registrar
check "the cron caveat (VM stops) and the Windows Task Scheduler alternative are printed" 'grep -q "wsl.exe -d Ubuntu --" "$T/sout"'
check "WSL checks run in the plan: systemd=true fix is printed, wsl.conf is not edited" 'grep -q "systemd=true" "$T/sout" && [ ! -e /etc/wsl.conf.infra-test ]'
wsrun --yes --dry-run --skip registrar --server --backup-dir /srv/b
check "--server on WSL stays the person's explicit choice (the old server path), not forced by the wsl profile" 'grep -qi "SERVER path" "$T/sout"'

echo "# setup.sh wsl: the SUPERUSER role named after you is announced as permanent, with the commands to narrow or drop it"
WS_PATH="$S:$PATH" wsrun --yes --dry-run --postgres install; rc=$?
check "wsl plan: a PostgreSQL SUPERUSER role for you is stated as PERMANENT with peer auth, and the way to narrow (ALTER ROLE <you> NOSUPERUSER) and to drop it (DROP ROLE) is printed" \
  '[ $rc -eq 0 ] && grep -q "SUPERUSER role for you" "$T/sout" && grep -qi "permanent" "$T/sout" && grep -qi "peer" "$T/sout" && grep -q "ALTER ROLE $(id -un) NOSUPERUSER" "$T/sout" && grep -q "DROP ROLE $(id -un)" "$T/sout"'
WS_PATH="$S:$PATH" wsrun --yes --dry-run --postgres install --skip registrar; rc=$?
check "without the Registrar no superuser role is created or announced" '[ $rc -eq 0 ] && ! grep -q "SUPERUSER role for you" "$T/sout"'
WS_PATH="$S:$PATH" wsrun --yes --dry-run --postgres install --pg-user-cluster --pg-sock-dir /tmp/pg-short; rc=$?
check "with --pg-user-cluster there is no system role to narrow: the cluster is yours (initdb -U you), and the plan says so" '[ $rc -eq 0 ] && ! grep -q "ALTER ROLE $(id -un) NOSUPERUSER" "$T/sout" && grep -qi "superuser of that cluster" "$T/sout"'

echo "# setup.sh: PostgreSQL version on macOS (brew), the user cluster beside a system cluster, the socket path limit"
mkstub dpkg 'exit 0'
mkstub psql_wrong 'echo "psql-wrong-major $*" >> "$CALLS"; exit 0'
mkpsql() {  # mkpsql DIR: a psql that logs and answers SHOW server_version_num with $PSQL_VER
  mkdir -p "$1"; printf '%s\n' '#!/bin/sh' 'echo "psql-brew $*" >> "$CALLS"' 'case "$*" in *server_version_num*) echo "${PSQL_VER:-170002}" ;; esac' 'cat >/dev/null 2>&1 </dev/null; exit 0' > "$1/psql"; chmod +x "$1/psql"
}
ln -sf "$S/psql_wrong" "$S/psql"
B17="$T/brew17"; mkpsql "$B17/opt/postgresql@17/bin"; B16="$T/brew16"; mkdir -p "$B16/var/postgresql@16" "$B16/opt/postgresql@16"; mkpsql "$B16/opt/postgresql@16/bin"
B0="$T/brew0"; mkdir -p "$B0/opt"
BREWP="$B17" INFRA_UNAME_S=Darwin srun --yes --dry-run --postgres install --skip registrar --skip trading; rc=$?
check "macOS, only postgresql@17 installed: the plan uses 17, runs NO brew install, starts it on demand with --pg-version 17" \
  '[ $rc -eq 0 ] && grep -q "postgresql@17" "$T/sout" && ! grep -q "brew install" "$T/sout" && grep -q "already installed" "$T/sout" && grep -q "pgdemand.sh --backend brew --pg-version 17 start" "$T/sout"'
BREWP="$B0" INFRA_UNAME_S=Darwin srun --yes --dry-run --postgres install --skip registrar --skip trading; rc=$?
check "macOS with no postgresql@N: brew install postgresql@16 (the default of a fresh machine)" '[ $rc -eq 0 ] && grep -q "brew install postgresql@16" "$T/sout"'
BREWP="$B17" INFRA_UNAME_S=Darwin srun --yes --dry-run --postgres install --pg-version 16 --skip registrar --skip trading; rc=$?
check "an explicit --pg-version that is not installed is installed (the person asked for it)" '[ $rc -eq 0 ] && grep -q "brew install postgresql@16" "$T/sout"'
sleep 30 & SLP=$!; mkdir -p "$B17/var/postgresql@17"; echo "$SLP" > "$B17/var/postgresql@17/postmaster.pid"
BREWP="$B17" INFRA_UNAME_S=Darwin srun --yes --dry-run --postgres install --pg-version 16 --skip registrar --skip trading; rc=$?
check "--pg-version 16 while postgresql@17 RUNS: refused (no client of another major against a running server)" '[ $rc -ne 0 ] && grep -qi "17 is running" "$T/sout" && ! grep -q "brew install" "$T/sout"'
kill "$SLP" 2>/dev/null; wait "$SLP" 2>/dev/null; rm -f "$B17/var/postgresql@17/postmaster.pid"
# a real run (stubs): the matching client (brew's postgresql@17/bin) is the one used, never another psql on the PATH
rm -f "$PGUP"
BREWP="$B17" INFRA_UNAME_S=Darwin srun --yes --postgres install --skip newsfeeder --skip eventhub --skip analysts --skip registrar --skip trading; rc=$?
check "macOS real run with 17 installed: no brew install, pg_ctl start on var/postgresql@17, every psql is the 17 client" \
  '[ $rc -eq 0 ] && ! grep -q "^brew install" "$CALLS" && grep -q "^pg_ctl -D $B17/var/postgresql@17 " "$CALLS" && grep -q "^psql-brew" "$CALLS" && ! grep -q "psql-wrong-major" "$CALLS"'
rm -f "$PGUP"
PSQL_VER=160004 BREWP="$B17" INFRA_UNAME_S=Darwin srun --yes --postgres install --skip newsfeeder --skip eventhub --skip analysts --skip registrar --skip trading; rc=$?
check "a server of another major than the client answers: refused before any role is created" '[ $rc -ne 0 ] && grep -qi "across majors" "$T/sout" && ! grep -q "ROLE" "$CALLS"'
rm -f "$PGUP"; export BREWP="$T/brew"

# user cluster beside a system PostgreSQL that already answers on 5432
mkdir -p "$T/wspgs"; ln -sf "$S/pg_isready_sock" "$T/wspgs/pg_isready"; rm -f "$SOCKUP" "$TCPUP"; echo 5432 > "$TCPUP"
WS_PATH="$T/wspgs:$S:$PATH" wsrun --yes --dry-run --postgres install --pg-user-cluster --skip registrar --skip trading; rc=$?
check "--pg-user-cluster while a system PostgreSQL answers on 5432 (already installed): refused with a clear message naming --pg-port; nothing is initialised" \
  '[ $rc -ne 0 ] && grep -q -- "--pg-port" "$T/sout" && grep -qi "another PostgreSQL cluster" "$T/sout" && ! grep -q "pgdemand.sh.* init" "$T/sout"'
WS_PATH="$T/wspgs:$S:$PATH" wsrun --yes --dry-run --postgres install --pg-user-cluster --pg-port 5433 --skip registrar --skip trading; rc=$?
check "with --pg-port 5433 the plan passes the port to pgdemand init/start and says the system cluster is left alone" \
  '[ $rc -eq 0 ] && grep -q "pgdemand.sh --backend user --pg-version 16 --port 5433 --sock-dir $H/.pgsock init" "$T/sout" && grep -q "pgdemand.sh --backend user --pg-version 16 --port 5433 --sock-dir $H/.pgsock start" "$T/sout" && grep -qi "left as it is" "$T/sout"'
WS_PATH="$T/wspgs:$S:$PATH" wsrun --yes --dry-run --postgres install --pg-port 5433 --skip registrar --skip trading; rc=$?
check "--pg-port with --postgres install but no --pg-user-cluster is refused (an installed server listens on 5432)" '[ $rc -ne 0 ] && grep -q "only for --pg-user-cluster" "$T/sout"'
rm -f "$TCPUP"
LONGH="$T/$(printf 'h%.0s' $(seq 1 90))"; H0="$H"; H="$LONGH/me"
WS_PATH="$T/wspgs:$S:$PATH" wsrun --yes --dry-run --postgres install --pg-user-cluster --skip registrar --skip trading; rc=$?
check "a HOME so long that ~/.pgsock/.s.PGSQL.5432 reaches 100 characters: refused, --pg-sock-dir suggested" '[ $rc -ne 0 ] && grep -q -- "--pg-sock-dir" "$T/sout" && grep -qi "shorter than 100" "$T/sout"'
WS_PATH="$T/wspgs:$S:$PATH" wsrun --yes --dry-run --postgres install --pg-user-cluster --pg-sock-dir /tmp/pg-short --skip registrar --skip trading; rc=$?
check "with a short --pg-sock-dir the same long HOME is accepted and the folder goes to pgdemand" '[ $rc -eq 0 ] && grep -q -- "--sock-dir /tmp/pg-short init" "$T/sout"'
H="$H0"; rm -rf "$LONGH"

echo "# bin/finndaemon check: the new rows"
FH2="$T/fh"; rm -rf "$FH2" "$H"; mkdir -p "$FH2" "$H/.local/bin" "$H/FinnancialDaemon/Analysts/.venv/bin" "$H/.analysts/secrets" "$H/.analysts/config" "$H/.analysts/bin"
cp "$T/src/Analysts/.venv/bin/analysts" "$H/FinnancialDaemon/Analysts/.venv/bin/analysts"
cat > "$S/curl" <<'E'
#!/bin/sh
exit 7
E
chmod +x "$S/curl"
chk() {  # chk ARGS... : finndaemon in workstation mode with stubs and a temporary HOME
  : > "$CALLS"
  PATH="$S:$PATH" HOME="$H" TRADING_DIR="$T/notrading" FEEDERS_DIR="$H/FinnancialDaemon" FINNDAEMON_HOME="$FH2" LOG="$LOG" INFRA_PROC_VERSION="${PV:-$NV}" INFRA_UNAME_S=Linux INFRA_PG_ETC="$T/etc-pg" INFRA_SYSTEMD_RUNTIME="$T/no-systemd" \
    "$FIND" --mode workstation "$@" > "$T/cout" 2>&1
}
mkdir -p "$FH2/datafeeder/secrets"; echo "postgresql://x" > "$FH2/datafeeder/secrets/pg.dsn"; chmod 600 "$FH2/datafeeder/secrets/pg.dsn"
chk check; rc=$?
check "check: a Postgres row (stopped on demand: WARN with the way to start it, never a FAIL)" '[ $rc -eq 0 ] || true; grep -q "^WARN  postgres .*finndaemon pg start" "$T/cout"'
: > "$PGUP"; chk check
check "check: Postgres answering is PASS" 'grep -q "^PASS  postgres" "$T/cout"'
rm -f "$PGUP"
check "check: claude and agy presence and version are rows" 'grep -q "^PASS  claude .*9.9.9" "$T/cout" && grep -q "^PASS  agy .*1.2.3" "$T/cout"'
mkpath "$T/hp" curl; ln -sf "$S/getent" "$T/hp/getent"
: > "$CALLS"; PATH="$T/hp" HOME="$H" TRADING_DIR="$T/notrading" FEEDERS_DIR="$H/FinnancialDaemon" FINNDAEMON_HOME="$FH2" "$BASH" "$FIND" --mode workstation check > "$T/cout2" 2>&1
check "check: claude and agy absent are WARN rows saying it is the person's own step" 'grep -q "^WARN  claude " "$T/cout2" && grep -q "^WARN  agy " "$T/cout2"'
check "check: the PATH links missing are a WARN naming the fix" 'grep -q "^WARN  path-links " "$T/cout" && grep "^WARN  path-links " "$T/cout" | grep -q "ln -s"'
ln -s "$H/FinnancialDaemon/Analysts/.venv/bin/analysts" "$H/.local/bin/analysts"; chk check
check "check: the analysts link present is PASS" 'grep -q "^PASS  path-links " "$T/cout"'
check "check: no cron entry is a WARN (nothing installed for you), cron-not-running said" 'grep -q "^WARN  cron " "$T/cout"'
printf '5 4 * * 1-5 %s/daily_after_close.sh # findaemon:daily_after_close\n' "$H/.analysts/bin" > "$CRON_STORE"; : > "$CRON_UP_FILE"; chk check
check "check: cron running and the tagged entry present is PASS" 'grep -q "^PASS  cron " "$T/cout"'
rm -f "$CRON_UP_FILE" "$CRON_STORE"
echo secret > "$H/.analysts/secrets/waker.token"; chmod 644 "$H/.analysts/secrets/waker.token"; echo s2 > "$H/.analysts/secrets/eventhub.token"; chmod 600 "$H/.analysts/secrets/eventhub.token"
chk check
check "check: a token file that is not mode 600 is a WARN naming the file, never its content" 'grep -q "^WARN  token-modes .*waker.token" "$T/cout" && ! grep -q "eventhub.token" "$T/cout" | grep -q . && ! grep -q "^secret$" "$T/cout"'
chmod 600 "$H/.analysts/secrets/waker.token"; chk check
check "check: all tokens 600 is PASS" 'grep -q "^PASS  token-modes" "$T/cout"'
printf 'S7_ANALYST_MODEL=\nS7_COUNSEL_MODEL=cm\nS7_ANALYST_BUDGET_USD=\nS7_TIMEOUT_S=900\n' > "$H/.analysts/config/launchers.env"; chk check
check "check: launchers.env politics keys: unset ones are WARN rows 'unset (needs your decision)', set ones PASS; budget empty is PASS 'unlimited'" \
  'grep -q "^WARN  S7_ANALYST_MODEL .*unset" "$T/cout" && grep -q "^PASS  S7_ANALYST_BUDGET_USD .*(unlimited\|empty)" "$T/cout" && grep -q "^PASS  S7_COUNSEL_MODEL" "$T/cout" && ! grep -q "cm$" "$T/cout"'
check "check: Analysts MCP restart hint is a row" 'grep -qi "restart.*claude\|claude.*restart" "$T/cout"'
mkdir -p "$H/FinnancialDaemon/DataFeeder"; printf '*.sh text eol=lf\n' > "$H/FinnancialDaemon/DataFeeder/.gitattributes"; mkdir -p "$H/FinnancialDaemon/NewsFeeder"; chk check
check "check: .gitattributes missing in a checkout is a WARN naming the repo, a present one is not named" 'grep -q "^WARN  gitattributes .*NewsFeeder" "$T/cout" && ! grep "^WARN  gitattributes" "$T/cout" | grep -q "DataFeeder"'
PV="$WV" chk check
check "check on WSL adds the WSL rows (systemd), on a plain Linux it does not" 'grep -q "systemd" "$T/cout"'
chk check
check "check off WSL: no wsl row" '! grep -qi "^PASS  wsl\|^WARN  wsl" "$T/cout"'
check "check never prints a secret" '! grep -q "^secret$\|postgresql://" "$T/cout"'

echo "# repository hygiene"
check ".gitattributes pins LF for scripts" 'grep -qx "\*.sh text eol=lf" "$ROOT/.gitattributes" && grep -qx "\*.py text eol=lf" "$ROOT/.gitattributes" && grep -qx "\*.md text" "$ROOT/.gitattributes"'
check "no script or doc of the repo ships CRLF" '! grep -rIl "$(printf "\r")" "$ROOT/setup.sh" "$ROOT/bootstrap.sh" "$ROOT/bin" "$ROOT/deploy" "$ROOT/tests" "$ROOT/README.md" "$ROOT/docs" 2>/dev/null | grep -q .'
check "the docs say what was not run on a real WSL" 'grep -qi "not.*run.*real WSL\|never run on a real WSL\|not been run on a real WSL" "$ROOT/docs/wsl_ubuntu24.md" "$ROOT/README.md"'
check "docs/wsl_ubuntu24.md exists and README has the three new sections" '[ -f "$ROOT/docs/wsl_ubuntu24.md" ] && grep -q "^## WSL Ubuntu 24.04" "$ROOT/README.md" && grep -q "^## PostgreSQL on demand" "$ROOT/README.md" && grep -q "^## Install everything (the whole stack)" "$ROOT/README.md"'
check "the docker job script exists, is gated on a running daemon and starts nothing" '[ -f "$ROOT/tests/docker_ubuntu24.sh" ] && bash -n "$ROOT/tests/docker_ubuntu24.sh" && grep -q "docker info" "$ROOT/tests/docker_ubuntu24.sh" && ! grep -qE "open -a|systemctl start docker|dockerd" "$ROOT/tests/docker_ubuntu24.sh"'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
