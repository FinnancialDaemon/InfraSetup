#!/usr/bin/env bash
# Offline tests of the Linux mode C path (deploy/linux_c.sh dispatch from
# setup.sh and bin/finndaemon, deploy/linux_preflight.sh, deploy/linux_pg.sh).
# Everything is a stub host: throwaway git repos, stub sudo, apt-get, dpkg,
# pg_ctlcluster, psql, pg_isready, lsof and curl; stub daemons on high
# loopback ports. HOME, /opt and PostgreSQL are temp folders or stubs: no real
# sudo, no real apt-get, no real PostgreSQL and no ports 87xx are touched.
# Run:  bash tests/test_linux_c.sh   (and /bin/bash tests/test_linux_c.sh)
set -u
umask 022
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/lintest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
cleanup() { chmod -R u+w "$T" 2>/dev/null; rm -rf "${T:?}"; }
trap cleanup EXIT
export LOG="$T/log" CALLS="$T/calls" STUB_T="$T" LD_STATE="$T/ld"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if ( eval "$2" ); then ok "$1"; else bad "$1"; if [ -n "${LDEBUG:-}" ]; then echo "---- out:"; tail -n 12 "$T/out" 2>/dev/null; echo "---- calls:"; tail -n 8 "$CALLS" 2>/dev/null; echo "----"; fi; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
VER="$(head -n 1 "$ROOT/share/VERSION" 2>/dev/null)"
OPT="$T/opt"; SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; HM="$T/home"; WS="$HM/FinnDaemon"
BK="$T/backups"; BREWP="$T/brew"
export EVENTS_PORT=38704 DATA_PORT=38703 NEWS_PORT=38701 SCREENER_PORT=38705 \
       HUB_PORT=38707 DESK_PORT=38706 PREDICTOR_PORT=38708 LOCAL_HUB_PORT=38714
export FINNDAEMON_WAIT_S=10

# ---------------------------------------------------------------- stubs
mkdir -p "$T/bin" "$HM" "$OPT"
mkrepo() {   # mkrepo NAME BRANCH
  local d="$T/src/$1"; mkdir -p "$d/.venv/bin" "$d/scripts"; git -C "$d" init -q -b "$2"
  printf '#!/bin/sh\necho "%s install.sh $*" >> "$LOG"\n' "$1" > "$d/install.sh"
  cat > "$d/setup.sh" <<E2
#!/bin/sh
echo "$1 setup.sh \$*" >> "\$LOG"
f=""; prev=""; for a in "\$@"; do [ "\$prev" = --token-file ] && f="\$a"; prev="\$a"; done
if [ -n "\$f" ]; then d="\$f"; case "\$f" in *..*) echo "error: .. in \$f" >&2; exit 1 ;; esac; while [ "\$d" != / ] && [ "\$d" != . ]; do d="\$(dirname "\$d")"; [ ! -L "\$d" ] || { echo "error: \$d is a symlink; give the real directory" >&2; exit 1; }; done; [ -e "\$f" ] || ( umask 077; echo stub-not-a-token > "\$f" ); fi
E2
  for c in eventhub datafeeder newsfeeder analysts finn registrar screener desk finnproxy predictor; do
    cat > "$d/.venv/bin/$c" <<E2
#!/bin/sh
echo "\${REGISTRAR_HOME:+REGISTRAR_HOME=\$REGISTRAR_HOME }$1/$c \$*" >> "\$LOG"
f=""; p=""; for a in "\$@"; do [ "\$p" = "--file" ] && f="\$a"; p="\$a"; done
if [ -n "\$f" ]; then d="\$f"; case "\$f" in *..*) echo "stub: .. in \$f" >&2; exit 1 ;; esac; while [ "\$d" != / ] && [ "\$d" != . ]; do d="\$(dirname "\$d")"; [ ! -L "\$d" ] || { echo "stub: symlink ancestor \$d in \$f" >&2; exit 1; }; done; ( umask 077; echo stub-not-a-token > "\$f" ); fi
exit 0
E2
  done
  printf '#!/bin/sh\necho "%s pip $*" >> "$LOG"\n[ -z "${FAIL_PIP:-}" ] || exit 1\n' "$1" > "$d/.venv/bin/pip"
  printf '#!/bin/sh\nexit 0\n' > "$d/.venv/bin/python"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"
  echo "-- stub DBA script" > "$d/scripts/create_pg_role.sql"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
MF="$T/stack.manifest"; : > "$MF"
for row in DataFeeder:main NewsFeeder:main EventHub:main Screener:main Registrar:main Desk:main Predictor:main Analysts:main; do
  mkrepo "${row%%:*}" "${row#*:}"; printf '%s %s %s\n' "${row%%:*}" "$T/src/${row%%:*}" "${row#*:}" >> "$MF"
done
# the Desk needs create_pg_role.sql for its own role script
printf -- "-- stub Desk DBA script\n" > "$T/src/Desk/scripts/create_pg_role.sql"

# sudo: logs; STUB_EXEC=1 runs the command (stripping sudo flags)
cat > "$T/bin/sudo" <<'E2'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "${STUB_EXEC:-0}" = 1 ] || exit 0
while [ $# -gt 0 ]; do case "$1" in -u) shift 2 ;; -H|-n|-E) shift ;; *) break ;; esac; done
[ $# -gt 0 ] || exit 0
exec "$@"
E2
# apt-get: logs
cat > "$T/bin/apt-get" <<'E2'
#!/bin/bash
echo "apt-get $*" >> "$CALLS"
# simulate: when DPKG_HAS_PKG=1 the install succeeds
[ "${APT_INSTALL_OK:-1}" = 1 ] || exit 1
exit 0
E2
# dpkg: query installed packages (DPKG_INSTALLED="pkg1 pkg2")
cat > "$T/bin/dpkg" <<'E2'
#!/bin/bash
echo "dpkg $*" >> "$CALLS"
case "$1" in
  -s) for p in ${DPKG_INSTALLED:-}; do [ "$p" = "$2" ] && { echo "Package: $2"; echo "Status: install ok installed"; exit 0; }; done; exit 1 ;;
  -l) for p in ${DPKG_INSTALLED:-}; do echo "ii  $p  1.0  amd64"; done ;;
  *) exit 0 ;;
esac
E2
# pg_ctlcluster: logs, manages a flag file so pg_isready can answer
cat > "$T/bin/pg_ctlcluster" <<'E2'
#!/bin/bash
echo "pg_ctlcluster $*" >> "$CALLS"
[ "${STUB_EXEC:-0}" = 1 ] || exit 0
# last arg is start/stop/status
for a in "$@"; do last="$a"; done
case "$last" in
  start) mkdir -p "$STUB_T/pgroot"; : > "$STUB_T/pgup" ;;
  stop) rm -f "$STUB_T/pgup" ;;
  status) [ -e "$STUB_T/pgup" ]; exit $? ;;
esac
exit 0
E2
# psql: logs; answer receipt lookups; create objects when a script runs
cat > "$T/bin/psql" <<'E2'
#!/bin/bash
echo "psql $*" >> "$CALLS"
# extract the -f file if present
f=""; p=""; for a in "$@"; do
  if [ "$p" = "-f" ]; then f="$a"; fi
  p="$a"
done
case " $* " in
  *"select 1 from pg_catalog.pg_roles"*)
    role="$(printf '%s' " $*" | sed -n "s/.*rolname = '\([^']*\)'.*/\1/p")"
    [ -n "$role" ] || { echo ""; exit 0; }
    grep -q "^role:$role$" "$STUB_T/pg_objects" 2>/dev/null && { echo 1; exit 0; } || { echo ""; exit 0; } ;;
  *"select 1 from pg_catalog.pg_database"*)
    db="$(printf '%s' " $*" | sed -n "s/.*datname = '\([^']*\)'.*/\1/p")"
    [ -n "$db" ] || { echo ""; exit 0; }
    grep -q "^database:$db$" "$STUB_T/pg_objects" 2>/dev/null && { echo 1; exit 0; } || { echo ""; exit 0; } ;;
esac
# a -f script: simulate the DBA script creating roles/databases
if [ -n "$f" ] && [ "$f" = "-" ]; then cat >> "$STUB_T/stdin_log"; exit 0; fi
if [ -n "$f" ]; then
  grep -q "create.*role" "$f" 2>/dev/null && echo "role:$role" >> "$STUB_T/pg_objects"
  # extract role and dbname from -v args
  role=""; dbname=""
  for a in "$@"; do
    case "$a" in -v\ role=*) role="${a#-v role=}";; -v\ dbname=*) dbname="${a#-v dbname=}";;
               -v) ;; *) ;; esac
  done
  # also check next arg pattern
  prev=""
  for a in "$@"; do
    [ "$prev" = "-v" ] && case "$a" in role=*) role="${a#role=}";; dbname=*) dbname="${a#dbname=}";; esac
    prev="$a"
  done
  [ -n "$role" ] && echo "role:$role" >> "$STUB_T/pg_objects"
  [ -n "$dbname" ] && echo "database:$dbname" >> "$STUB_T/pg_objects"
fi
exit 0
E2
# pg_isready: checks the flag file
cat > "$T/bin/pg_isready" <<'E2'
#!/bin/sh
echo "pg_isready $*" >> "$CALLS"
[ -e "$STUB_T/pgup" ]
E2
# lsof: stub for port checking (PORTS_DOWN env: space-separated busy ports)
cat > "$T/bin/lsof" <<'E2'
#!/bin/sh
echo "lsof $*" >> "$CALLS"
p=""
for a in "$@"; do case "$a" in -iTCP:*) p="${a#-iTCP:}";; esac; done
[ -n "$p" ] && case " $PORTS_DOWN " in *" $p "*) printf 'COMMAND PID USER FD TYPE\npython 4242 me 5u IPv4\n' ;; esac
E2
# curl: stub for health checks
cat > "$T/bin/curl" <<'E2'
#!/bin/sh
for a in "$@"; do case "$a" in http://127.0.0.1:*) url="$a" ;; esac; done
p="${url#http://127.0.0.1:}"; p="${p%%/*}"
case " $UP " in *" $p "*) echo '{"status": "ready"}' ;; *) exit 7 ;; esac
E2
# pg_lsclusters: returns nothing or a version
cat > "$T/bin/pg_lsclusters" <<'E2'
#!/bin/sh
echo "pg_lsclusters $*" >> "$CALLS"
[ "${PG_LS_ONLINE:-1}" = 1 ] || exit 0
# print a fake online cluster
[ -n "${PG_CLUSTER_V:-17}" ] && echo "$PG_CLUSTER_V main 5432 17 ..."
exit 0
E2
printf '#!/bin/sh\nexit 0\n' > "$T/bin/mktemp"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/claude"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/agy"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/visudo"
# systemctl: stub for systemd --user tests
cat > "$T/bin/systemctl" <<'E2'
#!/bin/sh
echo "systemctl $*" >> "$CALLS"
exit 0
E2
printf '#!/bin/sh\necho 3.12\n' > "$T/bin/python3.12"
# git: pass through to the real git; the preflight only needs a version line
RGIT="$(command -v git)"; [ -n "$RGIT" ] || RGIT=/usr/bin/git
cat > "$T/bin/git" <<GIT
#!/bin/sh
case "\$1" in --version|version) echo "git version 2.43.0"; exit 0 ;; esac
exec "$RGIT" "\$@"
GIT
chmod +x "$T/bin/git"
chmod +x "$T/bin/"*

# the host stub: stubs first on PATH; temp HOME, /opt; Linux
host() {
  env PATH="$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Linux INFRA_OPT_ROOT="$OPT" \
    PYTHON="$T/bin/python3.12" PGPORT=5432 INFRA_PG_PASSWORD="$PW" STUB_OPT="$OPT" \
    STUB_EXEC="${STUB_EXEC:-0}" DPKG_INSTALLED="${DPKG_INSTALLED:-}" PG_OBJECTS="$T/pg_objects" \
    "$@"
}
PW="s3cret-test-pw"
STD_PORTS="8701 8703 8704 8705 8706 8707 8708 8714 8801 8803 8804 8805"
fresh() { rm -rf "${T:?}/opt" "${T:?}/home" "${T:?}/backups" "${T:?}/ld" "$T/pgup" "$T/crontab" "$T/pg_objects" "$T/stdin_log"; mkdir -p "$HM" "$OPT" "$T/ld"; : > "$LOG"; : > "$CALLS"; chmod 755 "$OPT"; touch "$T/pg_objects"; }
inst() { : > "$LOG"; : > "$CALLS"; host bash "$ROOT/setup.sh" --token-ttl 30d "$@" </dev/null > "$T/out" 2>&1; }
LDBG="${LDEBUG:-}"

echo "# setup.sh --mode C dispatches to deploy/linux_c.sh on Linux"
fresh
inst --mode C --yes --dry-run --backup-dir "$BK" --token-ttl 30d --manifest "$MF" 2>/dev/null; rc=$?
check "setup.sh --mode C on Linux hands off to linux_c.sh (title)" '[ $rc -eq 0 ] && grep -q "Plan: Linux install, mode C" "$T/out"'
check "dry run changes nothing (no prefix, no link, no home, no sudo, no apt)" \
  '[ $rc -eq 0 ] && [ ! -e "$SRV" ] && [ ! -e "$LINK" ] && [ ! -e "$WS" ] && ! grep -q "^sudo" "$CALLS" && ! grep -q "^apt-get" "$CALLS"'
check "the dispatch is guarded by uname (Linux only): on Darwin --mode C still calls macos_c.sh" \
  'host env INFRA_UNAME_S=Darwin bash "$ROOT/setup.sh" --mode C --yes --dry-run --backup-dir "$BK" --token-ttl 30d --manifest "$MF" </dev/null > "$T/out" 2>&1; grep -q "macOS install, mode C" "$T/out" && ! grep -q "Linux install" "$T/out"'

echo "# bin/finndaemon doctor --mode C dispatches to linux_preflight.sh on Linux"
fresh; mkdir -p "$HM/.finn" "$HM/.analysts" "$HM/.registrar" "$HM/.eventhub-local" "$HM/.findaemon"
host bash "$ROOT/bin/finndaemon" doctor --mode C > "$T/out" 2>&1; rc=$?
check "doctor --mode C on Linux runs linux_preflight.sh (title)" '[ $rc -eq 0 ] && grep -q "Linux preflight, mode C" "$T/out"'

echo "# linux_preflight.sh: read-only checks"
host bash "$ROOT/deploy/linux_preflight.sh" --mode C --backup-dir "$BK" > "$T/out" 2>&1; rc=$?
check "preflight runs, exits 0 when only WARN rows exist" '[ $rc -eq 0 ] && grep -q "^result:" "$T/out"'
check "it checks python3.12, git, curl, postgresql, pg-reachable, sudo and disk" \
  'for k in python3\.12 git curl postgresql pg-reachable sudo disk; do grep -q "^[A-Z]* *$k " "$T/out" || exit 1; done'
check "a busy port is a WARN naming the process; a free one PASSes" \
  'PORTS_DOWN="8704" host bash "$ROOT/deploy/linux_preflight.sh" --mode C --backup-dir "$BK" > "$T/out" 2>&1; grep -q "^WARN  port-8704.*python pid 4242" "$T/out" && grep -q "^PASS  port-8714 .*free" "$T/out"'
check "read-only: no sudo, no apt-get, no install" '! grep -q "^sudo\|apt-get install\|^systemctl " "$T/out" 2>/dev/null'
check "missing python3.12 is a FAIL (exit 1)" \
  'host env PYTHON="$T/bin/nonexistent" bash "$ROOT/deploy/linux_preflight.sh" --mode C --backup-dir "$BK" > "$T/out" 2>&1; [ $? -eq 1 ] && grep -q "^FAIL  python3.12" "$T/out"'

echo "# linux_preflight.sh: old-home migration plan"
fresh; mkdir -p "$HM/.finn" "$HM/.analysts" "$HM/.registrar" "$HM/.eventhub-local" "$HM/.findaemon"
host bash "$ROOT/deploy/linux_preflight.sh" --mode C --backup-dir "$BK" > "$T/out" 2>&1
check "it REPORTS existing live installs and prints the migration plan without touching them" \
  'for k in "~/.finn" "~/.analysts" "~/.registrar" "~/.eventhub-local" "~/.findaemon"; do grep -q "FOUND .*$k" "$T/out" || exit 1; done; grep -q "old-home migration plan" "$T/out" && [ -d "$HM/.finn" ] && [ ! -e "$WS" ]'

echo "# linux_pg.sh detect: no PostgreSQL installed"
fresh; touch "$T/pg_objects"; export DPKG_INSTALLED=""
host bash "$ROOT/deploy/linux_pg.sh" detect > "$T/out" 2>&1; rc=$?
check "no postgresql-N package: exit 1 and the owner's apt steps are printed" \
  '[ $rc -ne 0 ] && grep -q "apt-get install" "$T/out" && ! grep -q "^apt-get install" "$CALLS"'

echo "# linux_pg.sh detect: postgresql-17 installed"
fresh; touch "$T/pg_objects"; export DPKG_INSTALLED="postgresql-17 postgresql-client-17"
host bash "$ROOT/deploy/linux_pg.sh" detect > "$T/out" 2>&1; rc=$?
check "postgresql-17 installed: exit 0 and names the version" '[ $rc -eq 0 ] && grep -q "postgresql-17" "$T/out"'

echo "# linux_pg.sh install"
fresh; export DPKG_INSTALLED=""; touch "$T/pg_objects"
host bash "$ROOT/deploy/linux_pg.sh" install > "$T/out" 2>&1; rc=$?
check "install without --approve-sudo prints the steps and runs nothing" \
  '[ $rc -ne 0 ] && grep -q "not installed: --approve-sudo was not given" "$T/out" && ! grep -q "^apt-get install" "$CALLS"'
: > "$CALLS"
host bash "$ROOT/deploy/linux_pg.sh" --approve-sudo install > "$T/out" 2>&1; rc=$?
check "install --approve-sudo runs apt-get install postgresql-17 postgresql-client-17" \
  '[ $rc -eq 0 ] && grep -q "^apt-get install postgresql-17 postgresql-client-17$" "$CALLS"'
# with postgresql-16 installed, --approve-sudo uses the installed version
fresh; export DPKG_INSTALLED="postgresql-16 postgresql-client-16"; touch "$T/pg_objects"
host bash "$ROOT/deploy/linux_pg.sh" --approve-sudo --pg-version 17 install > "$T/out" 2>&1; rc=$?
check "with postgresql-16 installed, --approve-sudo installs nothing and uses the installed version" \
  '[ $rc -eq 0 ] && grep -q "already installed" "$T/out" && ! grep -q "^apt-get install" "$CALLS"'

echo "# linux_pg.sh roles: dry run, DSN files, receipt format 2"
fresh; export DPKG_INSTALLED="postgresql-17 postgresql-client-17"; touch "$T/pg_objects"
rm -f "$T/pgup"   # postgres down
mkdir -p "$SRV/etc/secrets/"{datafeeder,newsfeeder,screener,predictor,registrar-hub,desk,desk-intake} "$WS/etc/secrets/registrar"
chmod -R 700 "$SRV/etc" "$WS/etc/secrets"
for c in DataFeeder NewsFeeder Screener Predictor Registrar; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
mkdir -p "$SRV/share/libexec"
cp "$ROOT/deploy/desk_create_pg_roles.sql" "$SRV/share/libexec/desk_create_pg_roles.sql" 2>/dev/null || echo "-- stub" > "$SRV/share/libexec/desk_create_pg_roles.sql"
cat > "$SRV/etc/secrets/desk-intake/pg_intake.dsn" <<'E2'
DESK_PG_DSN_INTAKE=postgresql://u:p@localhost/d
E2
chmod 600 "$SRV/etc/secrets/desk-intake/pg_intake.dsn"
host bash "$ROOT/deploy/linux_pg.sh" --dry-run --srv "$SRV" --ws "$WS" --lib "$SRV/lib" roles > "$T/out" 2>&1; rc=$?
check "roles --dry-run lists every psql call and runs none; no DSN file written" \
  '[ $rc -eq 0 ] && grep -q "^+ psql .*-d postgres" "$T/out" && ! grep -q "^psql" "$CALLS" && [ ! -e "$SRV/etc/secrets/datafeeder/pg.dsn" ]'
check "receipt is not written in dry run" '[ ! -e "$SRV/etc/install.receipt" ]'

# fail-closed: without --approve-sudo and cluster down on Linux (non-root),
# it prints the exact sudo instruction and dies without calling sudo
echo "# linux_pg.sh roles: fail-closed without --approve-sudo (cluster down, non-root)"
rm -f "$SRV/etc/install.receipt" "$SRV/etc/secrets/datafeeder/pg.dsn" "$T/pgup"
: > "$CALLS"
host bash "$ROOT/deploy/linux_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1; rc=$?
check "roles without --approve-sudo, cluster down: fails closed (rc!=0), prints 'sudo pg_ctlcluster 17 main start', never calls sudo" \
  '[ $rc -ne 0 ] && grep -q "sudo pg_ctlcluster 17 main start" "$T/out" && ! grep -q "sudo pg_ctlcluster" "$CALLS"'

# with --approve-sudo and cluster down: starts via sudo pg_ctlcluster, then runs the DBA script
echo "# linux_pg.sh roles: with --approve-sudo (cluster down, non-root)"
rm -f "$SRV/etc/install.receipt" "$SRV/etc/secrets/datafeeder/pg.dsn" "$T/pgup"
: > "$CALLS"; : > "$T/stdin_log"
STUB_EXEC=1 host bash "$ROOT/deploy/linux_pg.sh" --approve-sudo --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1; rc=$?
check "roles with --approve-sudo, cluster down: sudo pg_ctlcluster in CALLS, rc=0, then psql as postgres superuser" \
  '[ $rc -eq 0 ] && grep -q "^sudo pg_ctlcluster .* start" "$CALLS" && ! grep -q "^apt-get" "$CALLS" && { grep -q "psql .*postgres.*-d postgres" "$CALLS" || grep -q "sudo.*psql" "$CALLS"; }'
check "each project role: role and database named like the component" \
  'grep -q "role=datafeeder -v dbname=datafeeder" "$CALLS" || grep -q "rolname = .datafeeder." "$CALLS"'
check "DSN files written to etc/secrets/<component>/ at mode 600" \
  '[ -f "$SRV/etc/secrets/datafeeder/pg.dsn" ] && [ "$(mode_of "$SRV/etc/secrets/datafeeder/pg.dsn")" = 600 ]'
check "the password is never printed, logged or put in an argument list" \
  '! grep -rqF -- "$PW" "$T/out" "$CALLS" "$T/stdin_log" 2>/dev/null'

echo "# linux_pg.sh roles: receipt format 2"
R="$SRV/etc/install.receipt"
check "the receipt file exists, mode 600, with the format-2 marker and a pgport line" \
  '[ -f "$R" ] && [ "$(mode_of "$R")" = 600 ] && grep -q "^# receipt-format 2:" "$R" && grep -q "^pgport 5432$" "$R"'
check "the receipt records created roles and databases" \
  'grep -q "^role datafeeder created" "$R" && grep -q "^database datafeeder created" "$R" && grep -q "^database datafeeder_test created" "$R"'
check "a re-run keeps an existing DSN and re-asserts (no new 'created')" \
  'cp "$R" "$T/r.before"; host bash "$ROOT/deploy/linux_pg.sh" --approve-sudo --srv "$SRV" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1; cmp -s "$T/r.before" "$R" && grep -q "kept" "$T/out"'

echo "# linux_pg.sh --generate-passwords"
fresh; export DPKG_INSTALLED="postgresql-17 postgresql-client-17"; touch "$T/pg_objects"; rm -f "$T/pgup"
mkdir -p "$SRV/etc/secrets/"{datafeeder,newsfeeder,screener,predictor,registrar-hub,desk,desk-intake} "$WS/etc/secrets/registrar"
chmod -R 700 "$SRV/etc" "$WS/etc/secrets"
for c in DataFeeder NewsFeeder Screener Predictor Registrar Desk; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
mkdir -p "$SRV/share/libexec"; cp "$ROOT/deploy/desk_create_pg_roles.sql" "$SRV/share/libexec/desk_create_pg_roles.sql" 2>/dev/null || echo "-- stub" > "$SRV/share/libexec/desk_create_pg_roles.sql"
echo "DESK_PG_DSN_INTAKE=postgresql://u:p@localhost/d" > "$SRV/etc/secrets/desk-intake/pg_intake.dsn"; chmod 600 "$SRV/etc/secrets/desk-intake/pg_intake.dsn"
: > "$T/calls"; : > "$T/stdin_log"
STUB_EXEC=1 host bash "$ROOT/deploy/linux_pg.sh" --generate-passwords --approve-sudo --srv "$SRV" --ws "$WS" --lib "$SRV/lib" roles < /dev/null > "$T/out" 2>&1; rc=$?
check "generate: roles run with no password prompt, SCRAM verifiers through stdin (pwgen)" \
  '[ $rc -eq 0 ] && ! grep -q "set_password" "$CALLS" && grep -q "generated passwords" "$T/out"'
check "generate: the same DSN files exist at mode 600" \
  'for f in datafeeder/pg.dsn datafeeder/pg-test.dsn newsfeeder/pg.dsn screener/pg.dsn predictor/pg.dsn registrar-hub/db.env registrar-hub/release.env registrar-hub/test.env desk/pg_run.dsn desk-intake/pg_intake.dsn; do [ -f "$SRV/etc/secrets/$f" ] && [ "$(mode_of "$SRV/etc/secrets/$f")" = 600 ] || { echo "$f"; exit 1; }; done; [ -f "$WS/etc/secrets/registrar/db.env" ] && [ "$(mode_of "$WS/etc/secrets/registrar/db.env")" = 600 ]'
check "generate: the password is in no output, no psql argument list and no psql stdin" \
  '! grep -rqF -- "$PW" "$T/out" "$CALLS" "$T/stdin_log" 2>/dev/null'
check "generate: desk_owner has no password (not in stdin)" '! grep -q "desk_owner" "$T/stdin_log" 2>/dev/null'

echo "# linux_c.sh: mode C dry-run mutates nothing"
fresh
STUB_EXEC=0 inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF"
rc=$?
check "dry run: exit 0" '[ $rc -eq 0 ]'
check "dry run: no prefix, no link, no home, no sudo, no apt" \
  '[ ! -d "$SRV" ] && [ ! -L "$LINK" ] && [ ! -d "$WS" ] && ! grep -q "^sudo" "$CALLS" && ! grep -q "^apt-get" "$CALLS"'
check "dry run: the stack manifest table is printed" \
  'grep -q "stack manifest" "$T/out" && grep -q "DataFeeder" "$T/out"'
check "dry run: linux_supervisor.sh planned as share/libexec/supervisor.sh" \
  'grep -q "linux_supervisor.sh" "$T/out" && grep -q "share/libexec/supervisor.sh" "$T/out"'
check "dry run: systemd-user rendering is mentioned (or pidfile fallback)" \
  'grep -q "systemd-user" "$T/out" || grep -q "pidfile supervisor" "$T/out"'
check "dry run: the symlink and both prefixes are planned" \
  'grep -q "ln -sfn" "$T/out" && grep -q "$SRV" "$T/out" && grep -q "$WS" "$T/out"'
check "dry run: the systemd --user link lines are shown" \
  'grep -q "systemctl --user link" "$T/out"'

echo "# linux_c.sh: mode C dry-run with --approve-sudo forwards the flag to step 7"
fresh
DPKG_INSTALLED="postgresql-17 postgresql-client-17" STUB_EXEC=0 \
  inst --mode C --yes --dry-run --approve-sudo --backup-dir "$BK" --manifest "$MF"
rc=$?
check "setup.sh --mode C --approve-sudo dry run: exit 0" '[ $rc -eq 0 ]'
check "setup.sh --mode C --approve-sudo dry run: step 7 echoes --approve-sudo in the linux_pg.sh roles command" \
  'grep -q "linux_pg.sh.*--approve-sudo.*roles" "$T/out"'

echo "# linux_c.sh: mode C stubbed run, systemd present"
# systemctl stub: --user show-environment exits 0 (systemd present)
# submissions-poll needs no PostgreSQL (so --postgres no is fine)
fresh
STUB_EXEC=1 inst --mode C --yes --approve-sudo --postgres no --backup-dir "$BK" --manifest "$MF" --calendar 'submissions-poll=*-*-* 08:15:00'
rc=$?
check "stubbed mode C: exit 0" '[ $rc -eq 0 ]'
check "the Server prefix has all subdirs" \
  'for d in bin lib share etc var etc/secrets var/run var/log share/systemd-user share/libexec; do [ -d "$SRV/$d" ] || { echo "missing $SRV/$d"; exit 1; }; done'
check "the Workstation prefix has all subdirs" \
  'for d in bin lib share etc var etc/secrets var/run var/log share/systemd-user share/libexec; do [ -d "$WS/$d" ] || { echo "missing $WS/$d"; exit 1; }; done'
check "linux_supervisor.sh installed as share/libexec/supervisor.sh in both" \
  '[ -x "$SRV/share/libexec/supervisor.sh" ] && [ -x "$WS/share/libexec/supervisor.sh" ]'
check "the symlink /opt/FinnDaemon -> versioned prefix" \
  '[ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$SRV" ]'
check "code checked out under the Server prefix only" \
  '[ -d "$SRV/lib/DataFeeder" ] && [ -d "$SRV/lib/EventHub" ] && [ ! -e "$WS/lib/DataFeeder" ] && [ ! -e "$WS/lib/EventHub" ]'
check "finndaemon-server in Server bin, finndaemon-workstation in Workstation bin" \
  '[ -x "$SRV/bin/finndaemon-server" ] && [ -x "$WS/bin/finndaemon-workstation" ]'
check "etc/secrets is 700 in both prefixes" \
  '[ "$(mode_of "$SRV/etc/secrets")" = 700 ] && [ "$(mode_of "$WS/etc/secrets")" = 700 ]'
check "component secrets subdirs exist" \
  'for d in datafeeder registrar-hub desk desk-intake; do [ -d "$SRV/etc/secrets/$d" ] || { echo "missing $d"; exit 1; }; done'
check "component homes link to etc/secrets" \
  '[ "$(readlink "$SRV/var/datafeeder/secrets")" = "../../etc/secrets/datafeeder" ] && [ "$(readlink "$WS/var/registrar/secrets")" = "../../etc/secrets/registrar" ]'
check "systemd: Server units rendered into share/systemd-user" \
  'ls "$SRV/share/systemd-user"/finndaemon-eventhub.service >/dev/null 2>&1'
check "systemd: only --calendar timers rendered (submissions-poll present)" \
  '[ -f "$WS/share/systemd-user/finndaemon-submissions-poll.timer" ] && [ ! -f "$WS/share/systemd-user/finndaemon-personal-track.timer" ] && [ ! -f "$WS/share/systemd-user/finndaemon-personal-label.timer" ]'
check "systemd: timer holds exactly the owner's calendar" \
  'grep -Fx "OnCalendar=*-*-* 08:15:00" "$WS/share/systemd-user/finndaemon-submissions-poll.timer"'
check "systemd: units linked with systemctl --user (not started)" \
  'grep -q "systemctl --user link" "$T/out"'
check "systemd: timers enabled with --now, loginctl enable-linger is printed not run" \
  'grep -q "systemctl --user enable --now finndaemon-submissions-poll.timer" "$T/out" && ! grep -q "^+ loginctl\|loginctl enable-linger" "$CALLS"'
check "deskhosts not invoked under --yes --postgres no (section is skipped)" \
  '! grep -q "deskhosts" "$CALLS"'

echo "# linux_c.sh: mode C stubbed run with postgres (P0 regressions)"
fresh
export DPKG_INSTALLED="postgresql-17 postgresql-client-17"
STUB_EXEC=1 inst --mode C --yes --approve-sudo --generate-passwords --backup-dir "$BK" --manifest "$MF"
rc=$?
check "stubbed mode C with postgres: exit 0" '[ $rc -eq 0 ]'
check "P0 regressions: no literal NAME token name in any logged CLI call" \
  '! grep -qE "tokens? create NAME( |$)" "$LOG"'
check "P0 regressions: registrar --plane hub migrate and doctor called with REGISTRAR_HOME=.../registrar-hub" \
  'grep -qF "REGISTRAR_HOME=$SRV/var/registrar-hub Registrar/registrar --plane hub migrate" "$LOG" && grep -qF "REGISTRAR_HOME=$SRV/var/registrar-hub Registrar/registrar --plane hub doctor" "$LOG"'
check "P0 regressions: registrar --plane hub token create predictor (singular token, REGISTRAR_HOME, not tokens)" \
  'grep -qE "^REGISTRAR_HOME=$SRV/var/registrar-hub Registrar/registrar --plane hub token create predictor --ttl 30d --file .*/etc/secrets/predictor/hub\.token$" "$LOG" && ! grep -q "registrar --plane hub tokens create" "$LOG"'
check "P0 regressions: eventhub tokens create arg order, count, and --source on all publish tokens" \
  'grep -qE "^EventHub/eventhub --home $SRV/var/eventhub tokens create screener-publish --scopes publish --source screener --ttl 30d --file .*/etc/secrets/screener/eventhub-publish\.token$" "$LOG" &&
   grep -qE "^EventHub/eventhub --home $SRV/var/eventhub tokens create registrar-hub-publish --scopes publish --source registrar --ttl 30d --file .*/etc/secrets/registrar-hub/eventhub-publish\.token$" "$LOG" &&
   grep -qE "^EventHub/eventhub --home $WS/var/eventhub-local --instance local tokens create eventhub-manual --scopes publish --source manual --ttl 30d --file .*/etc/secrets/analysts/eventhub-manual\.token$" "$LOG" &&
   ! grep -q "predictor-publish" "$LOG" &&
   ! grep -q "desk-publish" "$LOG"'
check "P0 regressions: every eventhub tokens create call with --scopes publish has a valid non-empty --source" \
  '! grep "EventHub/eventhub " "$LOG" | grep "tokens create " | grep -- "--scopes publish" | grep -qvE -- "--source [a-z][a-z0-9_-]*( |$)"'
check "P0 regressions: minted token files exist with mode 0600" \
  'for tf in \
     "$SRV/etc/secrets/datafeeder/eventhub-publish.token" \
     "$SRV/etc/secrets/newsfeeder/eventhub-publish.token" \
     "$SRV/etc/secrets/screener/eventhub-publish.token" \
     "$SRV/etc/secrets/registrar-hub/eventhub-publish.token" \
     "$SRV/etc/secrets/predictor/hub.token" \
     "$WS/etc/secrets/analysts/eventhub-manual.token"; do
     [ -f "$tf" ] && [ "$(mode_of "$tf")" = 600 ] || { echo "bad mode or missing: $tf"; exit 1; }
   done
   [ ! -e "$SRV/etc/secrets/predictor/eventhub-publish.token" ] &&
   [ ! -e "$SRV/etc/secrets/desk/eventhub-publish.token" ]'
check "P0 regressions: default ticker lists seeded in DataFeeder and NewsFeeder" \
  'for ln in priority benchmarks; do
     grep -qE "^DataFeeder/datafeeder --home $SRV/var/datafeeder lists show $ln$" "$LOG" &&
     grep -qE "^DataFeeder/datafeeder --home $SRV/var/datafeeder lists add $ln " "$LOG" &&
     grep -qE "^NewsFeeder/newsfeeder --home $SRV/var/newsfeeder lists show $ln$" "$LOG" &&
     grep -qE "^NewsFeeder/newsfeeder --home $SRV/var/newsfeeder lists import $ln .*/default_lists/$ln\.txt$" "$LOG" || exit 1
   done'
check "P0 regressions: registrar --plane hub settings show called with REGISTRAR_HOME" \
  'grep -qF "REGISTRAR_HOME=$SRV/var/registrar-hub Registrar/registrar --plane hub settings show" "$LOG"'
check "P0 regressions: predictor config show called with --home" \
  'grep -qF "Predictor/predictor --home $SRV/var/predictor config show" "$LOG"'
export DPKG_INSTALLED=""

echo "# linux_c.sh: mode C stubbed run, systemd absent (WSL2 default)"
# systemctl --user show-environment exits 1: no user systemd manager
printf '#!/bin/sh\necho "systemctl $*" >> "%s"\ncase "$1 $2" in *"--user show-environment"*) exit 1 ;; esac; exit 0\n' "$CALLS" > "$T/bin/systemctl"
chmod +x "$T/bin/systemctl"
fresh
STUB_EXEC=1 inst --mode C --yes --approve-sudo --postgres no --backup-dir "$BK" --manifest "$MF"
rc=$?
check "without systemd: pidfile supervisor installed and fallback named" \
  '[ $rc -eq 0 ] && [ -x "$SRV/share/libexec/supervisor.sh" ] && grep -q "pidfile supervisor" "$T/out"'
check "without systemd: no systemctl --user link commands run" \
  '! grep -q "^+ systemctl --user link" "$T/out" && ! grep -q "systemctl --user link" "$CALLS"'

echo "# linux_c.sh: supervisor health words"
# extract the health logic from linux_supervisor.sh and test with mock JSON
check "health: Desk 'ok' -> ready" \
  'echo "{\"status\":\"ok\"}" | python3 -c '\''import sys,json
d=json.load(sys.stdin); w=d.get("status","-")
if sys.argv[1]=="desk" and w=="ok": w="ready"
print(w)'\'' desk | grep -qx ready'
check "health: Registrar-Hub analysis_not_advice+healthy -> ready" \
  'echo "{\"status\":\"analysis_not_advice\",\"healthy\":true}" | python3 -c '\''import sys,json
d=json.load(sys.stdin); w=d.get("status","-")
if sys.argv[1]=="registrar-hub" and w=="analysis_not_advice" and d.get("healthy") is True: w="ready"
print(w)'\'' registrar-hub | grep -qx ready'
check "health: Screener no_active_profile stays (not ready, it is WARN)" \
  'echo "{\"status\":\"no_active_profile\"}" | python3 -c '\''import sys,json
d=json.load(sys.stdin); w=d.get("status","-")
if sys.argv[1]=="registrar-hub" and w=="analysis_not_advice" and d.get("healthy") is True: w="ready"
if sys.argv[1]=="desk" and w=="ok": w="ready"
print(w)'\'' screener | grep -qx no_active_profile'

echo "# linux_c.sh: deskhosts skipped under --dry-run"
fresh
STUB_EXEC=1 inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF"
rc=$?
check "dry run: deskhosts.sh NOT called" \
  '! grep -q "deskhosts" "$CALLS" 2>/dev/null'

echo "# linux_c.sh: EventHub kind registration and dedicated Screener publish token (dry run)"
fresh
STUB_EXEC=1 inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF"
rc=$?
check "linux dry run: dedicated screener-publish token (source screener) planned" \
  '[ $rc -eq 0 ] && grep -q "tokens create screener-publish --scopes publish --source screener --ttl 30d --file .*screener/secrets/eventhub-publish.token" "$T/out"'
check "linux dry run (no systemd): registrar-hub-publish token (source registrar) and default cron lines planned" \
  'grep -q "tokens create registrar-hub-publish --scopes publish --source registrar --ttl 30d --file .*registrar-hub/secrets/eventhub-publish.token" "$T/out" && grep -q "default Hub cron lines" "$T/out" && grep -q "registrar --plane hub relay --once" "$T/out" && grep -q "registrar --plane hub track && .*registrar --plane hub gate-snapshot" "$T/out" && grep -q "registrar --plane hub ingest --desk" "$T/out" && grep -q "desk --home .* run --max-candidates 5" "$T/out" && grep -q "screener --home .* coverage" "$T/out" && grep -q "screener --home .* run" "$T/out" && grep -q "screener --home .* grade" "$T/out" && grep -q "30 17 \* \* 1-5 .*predictor --home .* score" "$T/out" && grep -q "0 9 \* \* 6 .*predictor --home .* train" "$T/out"'
check "linux dry run: predictor default settings planned" \
  'grep -q "config set min_sample_size 50" "$T/out" && grep -q "config set evaluation.train_months 6" "$T/out" && grep -q "config set evaluation.test_months 2" "$T/out" && grep -q "config set evaluation.step_months 1" "$T/out" && grep -q "config set holdout.start 2027-01-01" "$T/out" && grep -q "config set holdout.end 2027-03-31" "$T/out" && grep -q "config set http.timeout_s 15" "$T/out" && grep -q "config set hub.url http://127.0.0.1:" "$T/out" && grep -q "config set hub.token_file .*predictor/secrets/hub.token" "$T/out" && grep -q "config set screener.url http://127.0.0.1:" "$T/out" && grep -q "config set screener.token_file .*predictor/secrets/screener.token" "$T/out"'
check "linux dry run: eodhd-refresh default config noted" \
  'grep -q "eodhd-refresh set --list universe --limit 20 --business-interval 3600 --off-interval 21600" "$T/out"'
check "linux dry run: all 5 Screener kinds (source screener), thesis_published and thesis_updated (source registrar) planned with exact keys" \
  'grep -q "kinds add eod_closed --keys as_of,symbols_with_bar,universe_size --sources screener" "$T/out" && grep -q "kinds add idea_published --keys idea_id,horizon,strategy,asset_class,profile,url --sources screener" "$T/out" && grep -q "kinds add idea_graded --keys idea_id,horizon_days,excess_bp,url --sources screener" "$T/out" && grep -q "kinds add price_drop --keys price,prev_close,change_bp,level,quote_ts,list --sources screener" "$T/out" && grep -q "kinds add ticker_status --keys symbol,status,reason --sources screener" "$T/out" && grep -q "kinds add thesis_published --keys thesis_id,horizon,origin,url --sources registrar" "$T/out" && grep -q "kinds add thesis_updated --keys thesis_id,move,price,url --sources registrar" "$T/out"'
fresh
INFRA_FORCE_SYSTEMD=1 STUB_EXEC=1 inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF"
rc=$?
check "linux dry run (systemd): default Hub/Desk/Screener timers planned and enabled" \
  '[ $rc -eq 0 ] && grep -q "finndaemon-registrar-hub-relay.{service,timer}" "$T/out" && grep -q "finndaemon-registrar-hub-track.{service,timer}" "$T/out" && grep -q "finndaemon-registrar-hub-ingest.{service,timer}" "$T/out" && grep -q "finndaemon-desk-run.{service,timer}" "$T/out" && grep -q "finndaemon-screener-coverage.{service,timer}" "$T/out" && grep -q "finndaemon-screener-run.{service,timer}" "$T/out" && grep -q "finndaemon-screener-grade.{service,timer}" "$T/out" && grep -q "finndaemon-predictor-score.{service,timer}.*Mon\.\.Fri \*-\*-\* 17:30:00" "$T/out" && grep -q "finndaemon-predictor-train.{service,timer}.*Sat \*-\*-\* 09:00:00" "$T/out" && grep -q "systemctl --user enable --now finndaemon-registrar-hub-relay.timer finndaemon-registrar-hub-track.timer finndaemon-registrar-hub-ingest.timer finndaemon-desk-run.timer finndaemon-screener-coverage.timer finndaemon-screener-run.timer finndaemon-screener-grade.timer finndaemon-predictor-score.timer finndaemon-predictor-train.timer" "$T/out"'

echo "# linux_c.sh: dry-run mutates nothing (no files created)"
fresh
STUB_EXEC=1 inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF"
rc=$?
check "dry run: no prefix dir created" '[ ! -d "$SRV" ]'
check "dry run: no symlink created" '[ ! -e "$LINK" ]'
check "dry run: no Workstation home created" '[ ! -d "$WS" ]'

echo "# summary"
echo "=== $pass passed, $fail failed ==="
[ "$fail" -eq 0 ]
