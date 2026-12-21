#!/usr/bin/env bash
# Offline tests for the Screener (S5) install side: Screener/install.sh, setup.sh, requirements.lock, scripts/create_pg_role.sql,
# the systemd templates (in Screener/deploy/systemd and their copies in deploy/systemd), backup.sh and bin/finndaemon.
# No network, no sudo, no systemd, no installs. Run: bash tests/test_screener.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SC="${SCREENER_DIR:-$ROOT/../Screener}"
D="$ROOT/deploy"
T="$(mktemp -d "${TMPDIR:-/tmp}/sctest.XXXXXX")"; trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
PW='S3cr3t!pw-Zq9'

echo "# Screener install files"
for f in install.sh setup.sh; do check "Screener/$f exists, is executable, parses" '[ -x "$SC/$f" ] && bash -n "$SC/$f"'; done
check "requirements.lock: flat, every line an exact == pin, psycopg and pytest present" \
  '[ -f "$SC/requirements.lock" ] && ! grep -vE "^(#.*|[A-Za-z0-9_.-]+==[0-9][A-Za-z0-9.]*)?$" "$SC/requirements.lock" | grep -q . && grep -q "^psycopg==" "$SC/requirements.lock" && grep -q "^psycopg-binary==" "$SC/requirements.lock" && grep -q "^pytest==" "$SC/requirements.lock"'
check "requirements.lock pins agree with pyproject (psycopg, pytest)" \
  'for p in "psycopg\[binary\]==3.3.8:psycopg==3.3.8" "pytest==9.1.1:pytest==9.1.1"; do grep -q "${p%%:*}" "$SC/pyproject.toml" && grep -q "^${p##*:}" "$SC/requirements.lock" || exit 1; done'
out="$(bash "$SC/install.sh" --help 2>&1)"
check "install.sh --help documents --with-tests, --python, --dry-run" 'echo "$out" | grep -q -- "--with-tests" && echo "$out" | grep -q -- "--python" && echo "$out" | grep -q -- "--dry-run"'
PYB="$(command -v python3.12 || true)"
if [ -n "$PYB" ]; then
  out="$(bash "$SC/install.sh" --dry-run --with-tests --python "$PYB" 2>&1)"; rc=$?
  check "install.sh --dry-run --with-tests: lists the venv, the lock and the test extra, creates nothing, no sudo" \
    '[ $rc -eq 0 ] && echo "$out" | grep -q "requirements.lock" && echo "$out" | grep -q "\.\[test\]" && ! echo "$out" | grep -q "sudo "'
fi
check "install.sh refuses an unknown option" '! bash "$SC/install.sh" --bogus >/dev/null 2>&1'
check "install.sh never runs sudo (it only prints the apt line for you)" '! grep -Eq "^[[:space:]]*(run )?sudo " "$SC/install.sh"'
mkdir -p "$T/fakehome"
out="$(bash "$SC/setup.sh" --home "$T/fakehome/sc" --dry-run 2>&1)"; rc=$?
check "setup.sh --dry-run creates nothing and prints the commands" '[ $rc -eq 0 ] && [ ! -e "$T/fakehome/sc" ] && echo "$out" | grep -q "pg.dsn" && echo "$out" | grep -q "tokens create"'
# a stub .venv/bin/screener so the real run is possible without installing anything
mkdir -p "$T/stubsc"; cp "$SC/setup.sh" "$T/stubsc/setup.sh"; mkdir -p "$T/stubsc/.venv/bin"; printf '#!/bin/sh\necho "$*" >> "%s/stubsc/calls"\nexit 0\n' "$T" > "$T/stubsc/.venv/bin/screener"; chmod +x "$T/stubsc/.venv/bin/screener"
out="$(bash "$T/stubsc/setup.sh" --home "$T/fakehome/sc" 2>&1)"; rc=$?
check "setup.sh: creates the home and secrets/ (mode 700), and secrets/ stays EMPTY (it writes no secret)" \
  '[ $rc -eq 0 ] && [ -d "$T/fakehome/sc/secrets" ] && [ "$(mode "$T/fakehome/sc/secrets")" = 700 ] && [ -z "$(ls -A "$T/fakehome/sc/secrets")" ] && [ -z "$(find "$T/fakehome/sc" -type f)" ]'
check "setup.sh prints the token and DSN commands with the file paths, and sets no politics" \
  'echo "$out" | grep -q "datafeeder.token" && echo "$out" | grep -q "eventhub-publish.token" && echo "$out" | grep -q "pg.dsn" && echo "$out" | grep -q "config set" && echo "$out" | grep -qi "profile example"'
bash "$T/stubsc/setup.sh" --home "$T/fakehome/sc" >/dev/null 2>&1
check "setup.sh is re-runnable" '[ $? -eq 0 ]'
check "setup.sh rejects a bad instance name and a bad port" '! bash "$T/stubsc/setup.sh" --home "$T/fakehome/x" --instance "Bad Name" >/dev/null 2>&1 && ! bash "$T/stubsc/setup.sh" --home "$T/fakehome/x" --port 99999 >/dev/null 2>&1'
check "setup.sh never calls the screener program or psql (the stub recorded no call)" '[ ! -s "$T/stubsc/calls" ]'
check "create_pg_role.sql: least privilege (NOSUPERUSER NOCREATEDB ...), no password literal, own schema" \
  'grep -q "NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS" "$SC/scripts/create_pg_role.sql" && ! grep -qi "password '"'"'" "$SC/scripts/create_pg_role.sql" && grep -q "CREATE SCHEMA IF NOT EXISTS" "$SC/scripts/create_pg_role.sql"'

echo "# Screener systemd units"
render() { sed -e 's#@FINNDAEMON_HOME@#/opt/FinnDaemon/var#g' -e 's#@CODE_DIR@#/opt/FinnDaemon/lib#g' -e 's#@USER@#finndaemon#g' \
  -e 's#@SCREENER_RUN_CALENDAR@#Mon..Fri *-*-* 22:00:00#g' -e 's#@SCREENER_GRADE_CALENDAR@#*-*-* 23:00:00#g' -e 's#@SCREENER_DROP_CALENDAR@#*-*-* 23:30:00#g' -e 's#@SCREENER_FETCH_CALENDAR@#hourly#g' "$1"; }
mkdir -p "$T/u"
for f in "$D"/systemd/finndaemon-screener*; do render "$f" > "$T/u/$(basename "$f")"; done
check "seven templates: daemon + run, grade, drop (service and timer each)" '[ "$(ls "$SC"/deploy/systemd | wc -l | tr -d " ")" -eq 7 ]'
# v2.1 rename (deliberate update): the Screener repository still carries the v2.0 names (findaemon-*, FINDAEMON_*, /opt/findaemon, /var/lib/findaemon); the copies here are the same files after InfraSetup's rename
v21() { sed -e 's#/opt/findaemon/#/opt/FinnDaemon/lib/#g' -e 's#/opt/findaemon\b#/opt/FinnDaemon/lib#g' -e 's#/var/lib/findaemon\b#/opt/FinnDaemon/var#g' -e 's#FINDAEMON_#FINNDAEMON_#g' -e 's#findaemon#finndaemon#g' "$1"; }
check "the copies installed by InfraSetup are the Screener's templates after the v2.1 rename" 'for f in "$SC"/deploy/systemd/*; do b="$(basename "$f")"; v21 "$f" | cmp -s - "$D/systemd/finnd${b#find}" || exit 1; done'
check "no placeholder left after rendering, every line is a header or Key=Value" '! grep -l "@[A-Z_]*@" "$T"/u/* >/dev/null 2>&1 && ! grep -vE "^\s*(#.*)?$|^\[[A-Za-z]+\]$|^[A-Za-z0-9]+=" "$T"/u/* | grep -q .'
f="$T/u/finndaemon-screener.service"
check "daemon: runs 'screener ... serve' as the service user, journald, restart with a pause, WantedBy the target" \
  'grep -q "^ExecStart=/opt/FinnDaemon/lib/Screener/.venv/bin/screener --home /opt/FinnDaemon/var/screener serve$" "$f" && grep -q "^User=finndaemon$" "$f" && grep -q "^StandardOutput=journal" "$f" && grep -q "^Restart=on-failure" "$f" && grep -q "^RestartSec=" "$f" && grep -q "^WantedBy=finndaemon.target" "$f" && grep -q "^PartOf=finndaemon.target" "$f"'
check "daemon: after PostgreSQL, EventHub and DataFeeder; loopback only (active IPAddressDeny/Allow)" \
  'grep -q "^After=.*postgresql.service" "$f" && grep -q "^After=.*finndaemon-eventhub.service" "$f" && grep -q "^After=.*finndaemon-datafeeder.service" "$f" && grep -qx "IPAddressDeny=any" "$f" && grep -qx "IPAddressAllow=localhost" "$f"'
for u in screener screener-run screener-grade screener-drop; do
  check "$u: hardening (NoNewPrivileges, ProtectSystem=strict, ProtectHome, PrivateTmp, UMask=0077, @system-service)" \
    'g="$T/u/finndaemon-$u.service"; for k in NoNewPrivileges=yes PrivateTmp=yes ProtectSystem=strict ReadWritePaths=/opt/FinnDaemon/var ProtectHome=yes UMask=0077 "SystemCallFilter=@system-service" "CapabilityBoundingSet="; do grep -qxF "$k" "$g" || exit 1; done'
done
for j in run grade drop; do
  g="$T/u/finndaemon-screener-$j.service"
  check "$j job: oneshot, runs 'screener $j' (no loop), exit 3 counts as done, loopback only" \
    'grep -q "^Type=oneshot" "$g" && grep -q "^ExecStart=/opt/FinnDaemon/lib/Screener/.venv/bin/screener --home /opt/FinnDaemon/var/screener $j$" "$g" && grep -q "^SuccessExitStatus=3" "$g" && grep -qx "IPAddressAllow=localhost" "$g"'
done
check "timers: OnCalendar is a placeholder in the template (no schedule invented), Persistent=false, WantedBy timers.target" \
  'for j in run grade drop; do t="$D/systemd/finndaemon-screener-$j.timer"; grep -qE "^OnCalendar=@SCREENER_[A-Z]+_CALENDAR@$" "$t" && grep -q "^Persistent=false" "$t" && grep -q "^WantedBy=timers.target" "$t" || exit 1; done'
check "no unit holds a secret, a DSN or a token value" '! grep -Eqi "postgres(ql)?://|PASSWORD|Bearer|SECRET=|TOKEN=|sc_[0-9a-f]{6}" "$T"/u/*'
check "the target wants the Screener" 'grep -q "^Wants=.*finndaemon-screener.service" "$D/systemd/finndaemon.target"'
if command -v systemd-analyze >/dev/null 2>&1; then
  mkdir -p "$T/lint"
  for g in "$T"/u/*; do
    b="$(basename "$g")"
    se='s#^ExecStart=\([^ ]*\)#ExecStart=/bin/true#'
    sed -e "$se" "$g" > "$T/lint/$b"
  done
  so="$T/sa.out"
  (cd "$T/lint" && systemd-analyze verify ./finndaemon-screener* >"$so" 2>&1)
  gp1="not found\|ExecStart\|executable"
  gp2="/lib/systemd/system/\|/usr/lib/systemd/"
  sa="$(grep -v "^$" "$so" | grep -vi "$gp1" | grep -vi "$gp2")"
  check "systemd-analyze accepts the Screener units" '[ -z "$sa" ]'
else echo "skip - systemd-analyze not found: the Screener units were only checked as text"; fi

echo "# backup.sh: the Screener database is dumped like the feeders' (its own DSN, no secret in the output)"
H="$T/home"; BK="$T/backups"; mkdir -p "$H/screener/secrets" "$T/bin"
cat > "$T/bin/pg_dump" <<EOS
#!/bin/sh
echo "pg_dump db \$PGDATABASE user \$PGUSER" >> "$T/pgdump.log"
[ "\$PGPASSWORD" = '$PW' ] && echo "env password ok" >> "$T/pgdump.log"
while [ \$# -gt 0 ]; do [ "\$1" = --file ] && { echo dump > "\$2"; }; shift; done
EOS
chmod +x "$T/bin/pg_dump"
( umask 077; printf 'postgresql://screener:%s@localhost:5432/screener\n' "S3cr3t%21pw-Zq9" > "$H/screener/secrets/pg.dsn" )
out="$(bash "$D/backup.sh" --home "$H" --backup-dir "$BK" --dry-run 2>&1)"
check "backup dry run names the Screener database and shows no secret" 'echo "$out" | grep -q "pg_dump screener" && ! echo "$out" | grep -q "S3cr3t\|postgresql://"'
out="$(PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" 2>&1)"; rc=$?
SNAP="$(ls -d "$BK"/2*Z 2>/dev/null | tail -n 1)"
check "backup dumps the Screener database: screener.dump mode 600, in the manifest, password only through the environment" \
  '[ $rc -eq 0 ] && [ -f "$SNAP/postgres/screener.dump" ] && [ "$(mode "$SNAP/postgres/screener.dump")" = 600 ] && grep -q "postgres/screener.dump" "$SNAP/MANIFEST.sha256" && grep -q "env password ok" "$T/pgdump.log" && ! echo "$out" | grep -q "S3cr3t" && ! find "$SNAP" -name "*.dsn" | grep -q .'
check "backup never copies the Screener's secrets folder" '! find "$SNAP" -path "*secrets*" | grep -q .'

echo "# bin/finndaemon: Screener entries (workstation mode, stubs)"
F="$ROOT/bin/finndaemon"
mkdir -p "$T/trading/bin" "$T/feeders" "$T/hm" "$T/stubs" "$T/fh"
printf '#!/bin/sh\necho "trading $*"\n' > "$T/trading/bin/trading"; chmod +x "$T/trading/bin/trading"
cat > "$T/stubs/curl" <<'EOS'
#!/bin/sh
for a in "$@"; do case "$a" in http://127.0.0.1:*) url="$a" ;; esac; done
p="${url#http://127.0.0.1:}"; p="${p%%/*}"
case " $UP " in *" $p "*) echo '{"status": "ready"}' ;; *) exit 7 ;; esac
EOS
chmod +x "$T/stubs/curl"
frun() { PATH="$T/stubs:$PATH" HOME="$T/hm" TRADING_DIR="$T/trading" FEEDERS_DIR="$T/feeders" FINNDAEMON_HOME="$T/fh" UP="${UP:-}" "$F" --mode workstation "$@"; }
check "finndaemon syntax; help names the Screener" 'bash -n "$F" && "$F" --help | grep -q "screener"'
UP="8701 8703 8704" frun status > "$T/s0" 2>&1; rc=$?
check "Screener not installed: status row says so and is not a failure (exit 0)" '[ $rc -eq 0 ] && grep -q "^screener *not installed" "$T/s0"'
out="$(frun --dry-run start)"
check "start all with no Screener installed: a note, no command for it" 'echo "$out" | grep -q "screener: not installed" && ! echo "$out" | grep "^+ " | grep -q screener'
out="$(frun --dry-run stop screener)"
check "stop screener, not installed: a note" 'echo "$out" | grep -q "screener: not installed"'
SB="$T/feeders/Screener/.venv/bin"; mkdir -p "$SB"
cat > "$SB/screener" <<'EOS'
#!/bin/sh
case "$*" in *doctor*) [ -n "$SC_FAIL" ] && { echo "FAIL db: unreachable (postgresql://u:SECRETPW@h/db)"; exit 1; }; [ -n "$SC_WARN" ] && echo "WARN profile: none active"; echo "OK   schema"; exit 0 ;; esac
echo "screener $*"
EOS
chmod +x "$SB/screener"
out="$(frun --dry-run start)"
check "start all with the Screener installed: it starts after news and before the waker, via its own CLI (--home screener ... start)" \
  'echo "$out" | grep "^+ " | tr "\n" " " | grep -q "start events.*start data.*start feeds.*screener --home .*/screener start"'
out="$(frun --dry-run stop)"
check "stop all stops the Screener first (reverse order)" 'echo "$out" | grep "^+ " | tr "\n" " " | grep -q "screener --home .*/screener stop.*stop feeds.*stop data.*stop events"'
UP="8701 8703 8704 8705" frun status > "$T/s1" 2>&1; rc=$?
check "status with the Screener up: running, ready, port 8705" '[ $rc -eq 0 ] && grep -q "^screener *running *ready *8705" "$T/s1"'
UP="8701 8703 8704" frun status > "$T/s2" 2>&1; rc=$?
check "status with an installed Screener down: down, exit 1" '[ $rc -eq 1 ] && grep -q "^screener *down" "$T/s2"'
UP="" frun status screener > "$T/s3" 2>&1
check "status screener lists only it" '[ "$(grep -c "^screener" "$T/s3")" -eq 1 ] && ! grep -q "^events" "$T/s3"'
UP="8701 8703 8704 8705" frun check > "$T/c1" 2>&1; rc=$?
check "operational check: Screener health row and a doctor row (ok), no secret echoed" 'grep -q "^PASS  *screener  *ready on port 8705" "$T/c1" && grep -q "^PASS  *screener-doctor" "$T/c1" && ! grep -q "SECRETPW" "$T/c1"'
SC_FAIL=1 UP="8701 8703 8704 8705" frun check > "$T/c2" 2>&1; rc=$?
check "a Screener doctor FAIL is a FAIL row, exit 1, and the DSN it printed is not echoed" '[ $rc -eq 1 ] && grep -q "^FAIL  *screener-doctor" "$T/c2" && ! grep -q "SECRETPW\|postgresql://" "$T/c2"'
SC_WARN=1 UP="8701 8703 8704 8705" frun check > "$T/c3" 2>&1
check "a Screener doctor WARN is a WARN row" 'grep -q "^WARN  *screener-doctor" "$T/c3"'
rm -rf "$T/feeders/Screener"
UP="8701 8703 8704" frun check > "$T/c4" 2>&1
check "check with no Screener installed: SKIP row (optional), not FAIL" 'grep -q "^SKIP  *screener  *not installed" "$T/c4"'
# server mode (stub systemctl/sudo are not needed for a dry run): the unit name
out="$(PATH="$T/stubs:$PATH" HOME="$T/hm" FINNDAEMON_CODE_DIR="$T/nocode" FINNDAEMON_HOME="$T/nohome" "$F" --mode server --dry-run start screener 2>&1)"
check "server mode with no Screener program: a note, no systemctl line" 'echo "$out" | grep -q "screener: not installed" && ! echo "$out" | grep -q "systemctl"'
mkdir -p "$T/code/Screener/.venv/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/code/Screener/.venv/bin/screener"; chmod +x "$T/code/Screener/.venv/bin/screener"
out="$(PATH="$T/stubs:$PATH" HOME="$T/hm" FINNDAEMON_CODE_DIR="$T/code" FINNDAEMON_HOME="$T/nohome" "$F" --mode server --dry-run start screener 2>&1)"
check "server mode with the Screener installed: sudo systemctl start finndaemon-screener" 'echo "$out" | grep -q "sudo systemctl start finndaemon-screener$"'

echo "# ticker_fetch.sh: D71/D75 deploy script"
check "ticker_fetch.sh: executable, parses, defines D75 skip_symbol" \
  '[ -x "$D/ticker_fetch.sh" ] && bash -n "$D/ticker_fetch.sh" && grep -q "^skip_symbol()" "$D/ticker_fetch.sh"'

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
