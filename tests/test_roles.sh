#!/usr/bin/env bash
# Offline tests of bin/finndaemon-server and bin/finndaemon-workstation (v2.1 build 2026-12-08): two clearly named scripts, each
# start|stop|status [SERVICE...], check, logs [SERVICE] [-n N]; the FIRST output line is SERVER or WORKSTATION; thin wrappers over `finndaemon`,
# which is a STUB here (it only records its arguments). No real daemon, sudo, launchctl or systemctl is touched.
# Run:  bash tests/test_roles.sh   (and /bin/bash tests/test_roles.sh)
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/roletest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "${T:?}"' EXIT
export CALLS="$T/calls"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; [ -z "${ROLEDEBUG:-}" ] || { echo "---- out:"; cat "$T/out"; echo "---- calls:"; cat "$CALLS"; }; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
mkfd() {   # mkfd DIR: a prefix bin with the stub finndaemon and both scripts
  mkdir -p "$1/bin"
  printf '#!/bin/sh\necho "finndaemon $*" >> "$CALLS"\ncase "$*" in *"${STUB_FAIL_ON:-@@none@@}"*) exit 1 ;; esac\necho "stubfd: $*"\nexit "${STUB_RC:-0}"\n' > "$1/bin/finndaemon"
  cp "$ROOT/bin/finndaemon-server" "$ROOT/bin/finndaemon-workstation" "$1/bin/" 2>/dev/null
  chmod +x "$1/bin/"* 2>/dev/null
}
SUPP="$T/sup"; LEG="$T/leg"
mkfd "$SUPP"; mkdir -p "$SUPP/share/libexec" "$SUPP/var/run"; : > "$SUPP/share/libexec/supervisor.sh"   # a supervisor prefix (macOS modes B and C)
mkfd "$LEG"                                                                                              # no supervisor: the legacy finndaemon
run() { : > "$CALLS"; "$@" > "$T/out" 2> "$T/err"; }
SRVS="$SUPP/bin/finndaemon-server"; WSS="$SUPP/bin/finndaemon-workstation"
calls() { cat "$CALLS" | tr '\n' '|'; }

echo "# the role is the first line"
for s in "$SRVS:SERVER" "$WSS:WORKSTATION"; do
  w="${s%%:*}"; r="${s##*:}"
  for c in "start" "stop" "status" "check" "logs events" "--help" "bogus"; do
    run bash $w $c
    check "$(basename "$w") $c: the first output line is exactly $r" '[ "$(head -n 1 "$T/out")" = "'"$r"'" ]'
  done
done
bash "$SRVS" > "$T/out" 2>"$T/err"; rc=$?
check "no verb: usage on stderr, exit 2, the role line still first" '[ $rc -eq 2 ] && [ "$(head -n 1 "$T/out")" = SERVER ] && grep -q "finndaemon-server start" "$T/err"'

echo "# the Server set over the supervisor"
run bash "$SRVS" start
check "start: PostgreSQL on demand, EventHub, DataFeeder, NewsFeeder, Screener, Registrar-Hub, Predictor, Desk, Proxy (finndaemon orders them)" '[ "$(calls)" = "finndaemon start postgres events data news screener registrar-hub predictor desk proxy|" ]'
run bash "$SRVS" status;  check "status: the same set" '[ "$(calls)" = "finndaemon status postgres events data news screener registrar-hub predictor desk proxy|" ]'
run bash "$SRVS" stop;    check "stop: the same set" '[ "$(calls)" = "finndaemon stop postgres events data news screener registrar-hub predictor desk proxy|" ]'
run bash "$SRVS" check;   check "check: the same set" '[ "$(calls)" = "finndaemon check postgres events data news screener registrar-hub predictor desk proxy|" ]'
run bash "$SRVS" start desk screener
check "named services are passed through, only those" '[ "$(calls)" = "finndaemon start desk screener|" ]'
run bash "$SRVS" start events-local; rc=$?
check "a Workstation service is refused here with the name of the other script, finndaemon is not called" '[ $rc -eq 2 ] && grep -q "finndaemon-workstation" "$T/err" && [ ! -s "$CALLS" ]'
run bash "$SRVS" start nonsense; rc=$?
check "an unknown service is refused and the list is shown" '[ $rc -eq 2 ] && grep -q "events" "$T/err" && [ ! -s "$CALLS" ]'
STUB_RC=1 run bash "$SRVS" status; rc=$?
check "the exit code of finndaemon is the exit code of the script" '[ $rc -eq 1 ]'

echo "# the Workstation set over the supervisor (only what finndaemon knows; the rest is reported)"
run bash "$WSS" start
check "start: the personal database (PostgreSQL) and the private EventHub go to finndaemon" '[ "$(calls)" = "finndaemon start postgres events-local|" ]'
check "the Waker and the Operator Tools are reported as unknown to this finndaemon, by name, and skipped" 'grep -q "^waker: .*finndaemon does not know" "$T/out" && grep -q "^operator-tools: .*finndaemon does not know" "$T/out"'
run bash "$WSS" status; check "status: the same two services, same reports" '[ "$(calls)" = "finndaemon status postgres events-local|" ] && grep -q "^waker: " "$T/out"'
run bash "$WSS" stop
check "stop with no name: only the private EventHub; PostgreSQL is NOT stopped (it also serves the Server components on a one-machine install) and the note says how to stop it" '[ "$(calls)" = "finndaemon stop events-local|" ] && grep -qi "left running.*also serves the Server" "$T/out" && grep -q "finndaemon-workstation stop postgres" "$T/out"'
run bash "$WSS" stop postgres
check "stop postgres, named: it is stopped, with the warning" '[ "$(calls)" = "finndaemon stop postgres|" ] && grep -qi "also serves the Server" "$T/out"'
run bash "$WSS" check;  check "check: the same two" '[ "$(calls)" = "finndaemon check postgres events-local|" ]'
run bash "$WSS" start waker; rc=$?
check "naming only an unknown service calls finndaemon with nothing and reports it (exit 0 for a report, not a failure)" '[ ! -s "$CALLS" ] && grep -q "^waker: " "$T/out" && [ $rc -eq 0 ]'
run bash "$WSS" start desk; rc=$?
check "a Server service is refused here with the name of the other script" '[ $rc -eq 2 ] && grep -q "finndaemon-server" "$T/err" && [ ! -s "$CALLS" ]'
run bash "$WSS" start events-local
check "naming one service passes only it" '[ "$(calls)" = "finndaemon start events-local|" ]'

echo "# logs"
run bash "$SRVS" logs events -n 5
check "logs SERVICE -n N goes to finndaemon logs" '[ "$(calls)" = "finndaemon logs events -n 5|" ]'
run bash "$SRVS" logs -n 3
check "logs with no service: every service of the set that has a log, each under a heading, with the same -n" '[ "$(calls)" = "finndaemon logs events -n 3|finndaemon logs data -n 3|finndaemon logs news -n 3|finndaemon logs screener -n 3|finndaemon logs registrar-hub -n 3|finndaemon logs predictor -n 3|finndaemon logs desk -n 3|finndaemon logs proxy -n 3|" ] && grep -q "^== events" "$T/out"'
run bash "$WSS" logs
check "workstation logs with no service: events-local only (PostgreSQL has no supervisor log; the unknown ones are reported)" '[ "$(calls)" = "finndaemon logs events-local|" ] && grep -q "^waker: " "$T/out"'
run bash "$SRVS" logs events -n x; rc=$?
check "-n takes a number" '[ $rc -eq 2 ] && [ ! -s "$CALLS" ]'
run bash "$SRVS" logs postgres; rc=$?
check "logs postgres says where the PostgreSQL log is (finndaemon pg status) instead of failing" '[ $rc -eq 0 ] && grep -q "finndaemon pg status" "$T/out" && [ ! -s "$CALLS" ]'

echo "# without a supervisor prefix (Linux: the older finndaemon)"
LS="$LEG/bin/finndaemon-server"; LW="$LEG/bin/finndaemon-workstation"
run bash "$LS" start
check "server start: PostgreSQL by finndaemon pg start, then the services finndaemon knows" '[ "$(calls)" = "finndaemon pg start|finndaemon start events data news screener registrar-hub predictor desk proxy|" ]'
run bash "$LS" stop
check "server stop: the services, then PostgreSQL" '[ "$(calls)" = "finndaemon stop events data news screener registrar-hub predictor desk proxy|finndaemon pg stop|" ]'
run bash "$LW" start
check "workstation start: pg start and the Waker; the private EventHub is reported unknown (no supervisor); Operator Tools reported" '[ "$(calls)" = "finndaemon pg start|finndaemon start waker|" ] && grep -q "^events-local: .*finndaemon does not know" "$T/out" && grep -q "^operator-tools: " "$T/out"'
run bash "$LS" logs events -n 4
check "logs: this finndaemon has no logs command: the journal command is printed, finndaemon is not called" '[ ! -s "$CALLS" ] && grep -q "journalctl -u finndaemon-eventhub" "$T/out" && grep -q -- "-n 4" "$T/out"'
run bash "$LS" status events
check "status of a named service: no pg call" '[ "$(calls)" = "finndaemon status events|" ]'


echo "# review fixes: the older finndaemon (no supervisor)"
run bash "$LS" check postgres
check "check postgres runs the PostgreSQL check (pg status), it does not pass silently" '[ "$(calls)" = "finndaemon pg status|" ]'
STUB_FAIL_ON="pg start" run bash "$LS" start; rc=$?
check "start: when pg start fails no service is started and the exit code is non-zero" '[ $rc -ne 0 ] && [ "$(calls)" = "finndaemon pg start|" ]'
STUB_FAIL_ON="stop events" run bash "$LS" stop; rc=$?
check "stop: when a service fails to stop PostgreSQL is left running and the message says why" '[ $rc -ne 0 ] && ! grep -q "pg stop" "$CALLS" && grep -qi "postgres.*left running" "$T/out"'
mkdir -p "$T/lnkbin"; ln -s "$SUPP/bin/finndaemon" "$T/lnkbin/finndaemon"
FINNDAEMON_BIN="$T/lnkbin/finndaemon" run bash "$SRVS" start events
check "a finndaemon reached through a symlink: its prefix is resolved to the real one, so the supervisor set is used" 'FINNDAEMON_BIN="$T/lnkbin/finndaemon" run bash "$SRVS" start; [ "$(calls)" = "finndaemon start postgres events data news screener registrar-hub predictor desk proxy|" ]'
echo "# finding finndaemon, and what the scripts are not"
mkdir -p "$T/lone/bin"; cp "$ROOT/bin/finndaemon-workstation" "$T/lone/bin/"
mkdir -p "$T/opt/real"; mkfd "$T/opt/real"; ln -s "$T/opt/real" "$T/opt/FinnDaemon"; mkdir -p "$T/opt/real/share/libexec" "$T/opt/real/var/run"; : > "$T/opt/real/share/libexec/supervisor.sh"
INFRA_OPT_ROOT="$T/opt" run bash "$T/lone/bin/finndaemon-workstation" start
check "a Workstation script with no finndaemon beside it finds the Server prefix (/opt/FinnDaemon/bin/finndaemon) and works in supervisor mode" '[ "$(calls)" = "finndaemon start postgres events-local|" ]'
FINNDAEMON_PREFIX="$T/opt/real" INFRA_OPT_ROOT="$T/none" run bash "$T/lone/bin/finndaemon-workstation" status
check "FINNDAEMON_PREFIX names the prefix too" '[ "$(calls)" = "finndaemon status postgres events-local|" ]'
INFRA_OPT_ROOT="$T/none" run bash "$T/lone/bin/finndaemon-workstation" start; rc=$?
check "finndaemon not found: exit 2, the places searched are named, the role line is still first" '[ $rc -eq 2 ] && [ "$(head -n 1 "$T/out")" = WORKSTATION ] && grep -q "finndaemon not found" "$T/err"'
ln -s "$SUPP/bin/finndaemon-server" "$T/lnk"; run bash "$T/lnk" start
check "through a symlink the script still finds finndaemon next to the real script" '[ "$(calls)" = "finndaemon start postgres events data news screener registrar-hub predictor desk proxy|" ]'
check "thin: neither script calls sudo, launchctl, systemctl, kill or touches a secret" '! grep -v "^ *#" "$ROOT/bin/finndaemon-server" "$ROOT/bin/finndaemon-workstation" | grep -E "(^|[ ;(])(sudo|launchctl|systemctl|kill)( |$)|secrets|\.token|\.dsn"'
check "both scripts parse under bash and /bin/bash (3.2 on macOS) and are executable" 'for f in finndaemon-server finndaemon-workstation; do [ -x "$ROOT/bin/$f" ] && bash -n "$ROOT/bin/$f" && /bin/bash -n "$ROOT/bin/$f" || exit 1; done'
# (was: finndaemon byte-identical to 17e386c. 2026-12-11: finndaemon accepts a Screener with no active profile as up, so it changed on purpose;
# what this guard is for stays: the role scripts add no logic to finndaemon, it does not know them)
check "finndaemon does not know the role scripts (they stay thin wrappers over it)" '! grep -v "^ *#" "$ROOT/bin/finndaemon" | grep -q "finndaemon-server\|finndaemon-workstation"'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
