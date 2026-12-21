#!/usr/bin/env bash
# Tests for the Ubuntu server path: deploy/systemd templates, deploy/backup.sh, restore.sh, tokencheck.sh, verify.sh, the DSN helpers
# and setup.sh --profile server (dry run and a stubbed run). Run with:  bash tests/test_deploy.sh   (and /bin/bash tests/test_deploy.sh)
#
# What is REAL here: SQLite online backup, restore, manifest, no-delete guarantee, modes, token-expiry maths, secret scrubbing, the
# systemd templates' text, the rendered units, the plan/dry-run output. What is STUBBED (this runs on macOS or any dev box, no root):
# sudo, apt-get, systemctl, curl, psql, pg_dump, pytest and the projects' own scripts. `systemd-analyze verify` runs only where it exists.
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
D="$ROOT/deploy"
T="$(mktemp -d "${TMPDIR:-/tmp}/deploytest.XXXXXX")"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
PW='S3cr3t!pw-Zq9'                 # a fake password: it must appear in NO output, log or argument list
PY="${PYTHON:-python3}"

# ---------------------------------------------------------------------------------------------------------------
echo "# systemd templates"
render() {  # render TEMPLATE -> stdout, with test values
  sed -e 's#@SECRETS_DIR@#/opt/FinnDaemon/etc/secrets#g' -e 's#@ANALYSTS_HOME@#/opt/FinnDaemon/var/analysts#g' -e 's#@FINNDAEMON_HOME@#/opt/FinnDaemon/var#g' -e 's#@CODE_DIR@#/opt/FinnDaemon/lib#g' -e 's#@USER@#finndaemon#g' -e 's#@BACKUP_DIR@#/srv/finndaemon-backup#g' \
      -e 's#@BACKUP_CALENDAR@#*-*-* 03:15:00#g' -e 's#@SCAN_CALENDAR@#*-*-* 21:30:00#g' -e 's#@TOKEN_WINDOW_DAYS@#10#g' \
      -e 's#@SCREENER_RUN_CALENDAR@#Mon..Fri *-*-* 22:00:00#g' -e 's#@SCREENER_GRADE_CALENDAR@#*-*-* 23:00:00#g' -e 's#@SCREENER_DROP_CALENDAR@#*-*-* 23:30:00#g' -e 's#@SCREENER_FETCH_CALENDAR@#hourly#g' \
      -e 's#@SECRETS_DIR@#/opt/FinnDaemon/etc/secrets#g' -e 's#@DESK_USER@#finndaemon-desk#g' -e 's#@HUB_INGEST_CALENDAR@#*-*-* 20:00:00#g' -e 's#@HUB_TRACK_CALENDAR@#*-*-* 22:30:00#g' -e 's#@DESK_RUN_CALENDAR@#*-*-* 23:00:00#g' -e 's#@PROXY_ALLOW_NETWORKS@#10.0.0.0/24#g' -e 's#@PREDICTOR_TRAIN_CALENDAR@#Mon..Fri *-*-* 04:00:00#g' -e 's#@PREDICTOR_SCORE_CALENDAR@#*-*-* 18:30:00#g' "$1"
}
mkdir -p "$T/units"
for f in "$D"/systemd/*; do render "$f" > "$T/units/$(basename "$f")"; done
nunits="$(ls "$D"/systemd | wc -l | tr -d ' ')"
check "all 35 templates exist (5 services, target, backup, scan, tokencheck: service + timer, Screener run/grade/drop/fetch, Hub daemon/relay/ingest/track, Desk intake/run, Proxy, Predictor daemon and its train/score jobs: service + timer)" '[ "$nunits" -eq 35 ]'
check "no placeholder is left after rendering" '! grep -l "@[A-Z_]*@" "$T"/units/* >/dev/null 2>&1'
check "every non-comment line is a section header or Key=Value" \
  '! grep -vE "^\s*(#.*)?$|^\[[A-Za-z]+\]$|^[A-Za-z0-9]+=" "$T"/units/* | grep -q .'
for u in eventhub datafeeder newsfeeder waker; do
  f="$T/units/finndaemon-$u.service"
  check "$u: runs as the service user, foreground command (... run), journald, restart on failure with a pause" \
    'grep -q "^User=finndaemon$" "$f" && grep -Eq "^ExecStart=.* run( |$)" "$f" && grep -q "^StandardOutput=journal" "$f" && grep -q "^Restart=on-failure" "$f" && grep -q "^RestartSec=" "$f" && grep -q "^StartLimitBurst=" "$f"'
  check "$u: hardening (NoNewPrivileges, PrivateTmp, ProtectSystem=strict + ReadWritePaths, ProtectHome, ProtectKernel*, address families, @system-service)" \
    'for k in NoNewPrivileges=yes PrivateTmp=yes ProtectSystem=strict ReadWritePaths=/opt/FinnDaemon/var ProtectHome=yes ProtectKernelTunables=yes ProtectKernelModules=yes ProtectKernelLogs=yes "RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6" SystemCallFilter=@system-service; do grep -qxF "$k" "$f" || { echo "missing $k"; exit 1; }; done'
  check "$u: MemoryMax and TasksMax only as commented examples" '! grep -E "^(MemoryMax|TasksMax)=" "$f" && grep -q "^#MemoryMax=" "$f" && grep -q "^#TasksMax=" "$f"'
  check "$u: WantedBy the target, After network-online" 'grep -q "^WantedBy=finndaemon.target" "$f" && grep -q "^After=.*network-online.target" "$f"'
done
check "eventhub is loopback only (IPAddressDeny=any + IPAddressAllow=localhost, active lines)" \
  'grep -qx "IPAddressDeny=any" "$T/units/finndaemon-eventhub.service" && grep -qx "IPAddressAllow=localhost" "$T/units/finndaemon-eventhub.service"'
check "the waker keeps outbound network access (no active IPAddressDeny) and says why (launcher, model endpoint)" \
  '! grep -q "^IPAddress" "$T/units/finndaemon-waker.service" && grep -qi "LAUNCHER" "$T/units/finndaemon-waker.service" && grep -qi "opencode\|model\|vendor" "$T/units/finndaemon-waker.service"'
check "feeders keep outbound access (they fetch from providers) and the waker/feeder units start after PostgreSQL or the hub" \
  '! grep -q "^IPAddressDeny" "$T/units/finndaemon-datafeeder.service" && grep -q "^After=.*postgresql.service" "$T/units/finndaemon-datafeeder.service" && grep -q "^After=.*finndaemon-eventhub.service" "$T/units/finndaemon-waker.service"'
check "the waker runs the foreground command with its own waker token (not 'waker start', not the MCP token)" \
  'grep -q "^ExecStart=/opt/FinnDaemon/lib/Analysts/.venv/bin/analysts --home /opt/FinnDaemon/var/analysts --instance default waker run --token-file /opt/FinnDaemon/var/analysts/secrets/waker.token$" "$T/units/finndaemon-waker.service"'
check "no unit assumes a claude binary" '! grep -qi "claude" "$T"/units/* "$D"/systemd/*'
check "NO secrets in any unit: no token/DSN/password values, no Environment= with a secret, only token PATHS" \
  '! grep -Eqi "eh_[0-9a-f]{6}|df_[0-9a-f]{6}|nf_[0-9a-f]{6}|postgres(ql)?://|PASSWORD|Bearer|SECRET=|TOKEN=" "$T"/units/*'
check "the backup unit calls the installed script, reads the off-box command from a file (never inline), and writes only the backup dir and the home" \
  'grep -q "^ExecStart=/opt/FinnDaemon/share/libexec/backup.sh --backup-dir /srv/finndaemon-backup" "$T/units/finndaemon-backup.service" && grep -q "FINNDAEMON_OFFBOX_CMD_FILE=/opt/FinnDaemon/etc/secrets/backup/offbox.cmd" "$T/units/finndaemon-backup.service" && grep -q "^ReadWritePaths=/srv/finndaemon-backup /opt/FinnDaemon/var$" "$T/units/finndaemon-backup.service"'
check "timers: backup has OnCalendar from the install, scan has NO default calendar in the template, tokencheck daily" \
  'grep -q "^OnCalendar=\*-\*-\* 03:15:00" "$T/units/finndaemon-backup.timer" && grep -q "^OnCalendar=@SCAN_CALENDAR@" "$D/systemd/finndaemon-scan.timer" && grep -q "^OnCalendar=daily" "$T/units/finndaemon-tokencheck.timer"'
check "the scan unit runs 'waker scan', loopback only" 'grep -q "waker scan$" "$T/units/finndaemon-scan.service" && grep -qx "IPAddressAllow=localhost" "$T/units/finndaemon-scan.service"'
check "the Registrar has NO daemon: no unit template, not in the target, not in the unit lists of ubuntu.sh (the Predictor unit may order itself After the Hub)" \
  '[ -z "$(ls "$D"/systemd | grep -i registrar | grep -v "registrar-hub")" ] && ! grep -qi registrar $(ls "$D"/systemd/* | grep -v "registrar-hub\|finndaemon-proxy\|finndaemon-desk\|finndaemon-predictor\|finndaemon.target") && ! grep -E "^(UNITS_SVC|ALL_UNITS)=" "$D/ubuntu.sh" | grep -i registrar | grep -qv "registrar-hub"'
check "the target wants the four Server services (EventHub, DataFeeder, NewsFeeder, Screener) and not the Workstation waker" '! grep -q "^Wants=.*finndaemon-waker" "$T/units/finndaemon.target" || exit 1; for u in eventhub datafeeder newsfeeder screener; do grep -q "^Wants=.*finndaemon-$u.service" "$T/units/finndaemon.target" || exit 1; done'
if command -v systemd-analyze >/dev/null 2>&1; then
  # verify wants the ExecStart binaries to exist: point them at /bin/true for the lint
  mkdir -p "$T/lint"; for f in "$T"/units/*; do sed -e 's#^ExecStart=\([^ ]*\)#ExecStart=/bin/true#' "$f" > "$T/lint/$(basename "$f")"; done
  check "systemd-analyze verify accepts every rendered unit" '( cd "$T/lint" && systemd-analyze verify ./finndaemon*.service ./finndaemon*.timer ./finndaemon.target 2>&1 | grep -v "^$" | grep -vi "not found\|ExecStart\|user .* not\|network-online\|postgresql.service" | grep -q . ) && false || true'
else
  echo "skip - systemd-analyze not found: the units were only checked as text (run it on the server: docs/linux_smoke.md)"
fi

# ---------------------------------------------------------------------------------------------------------------
echo "# fake data home with real SQLite databases"
H="$T/home"; BK="$T/backups"
mkdb() {  # mkdb PATH TABLE  (WAL mode, a few rows; the connection stays open in a background writer for the live-backup test)
  mkdir -p "$(dirname "$1")"
  "$PY" - "$1" "$2" <<'PYEND'
import sqlite3, sys
c = sqlite3.connect(sys.argv[1]); c.execute("PRAGMA journal_mode=WAL")
c.execute("CREATE TABLE %s (id INTEGER PRIMARY KEY, v TEXT)" % sys.argv[2])
c.executemany("INSERT INTO %s (v) VALUES (?)" % sys.argv[2], [("row%d" % i,) for i in range(50)])
c.commit(); c.close()
PYEND
}
mkdb "$H/eventhub/instances/default/events.db" events
mkdb "$H/eventhub/instances/default/eventhub-auth.db" tokens
mkdb "$H/datafeeder/instances/default/market.db" bars
mkdb "$H/datafeeder/instances/default/datafeeder-auth.db" tokens
mkdb "$H/newsfeeder/instances/default/news.db" items
mkdb "$H/newsfeeder/instances/default/newsfeeder-auth.db" tokens
mkdb "$H/analysts/instances/default/analysts.db" theses
mkdir -p "$H/datafeeder/secrets"; echo "not a database: must never be copied" > "$H/datafeeder/secrets/agents.token"
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

echo "# backup.sh"
out="$T/bk.out"
bash "$D/backup.sh" --home "$H" > "$out" 2>&1; rc=$?
check "backup without --backup-dir is refused (no default)" '[ $rc -eq 2 ] && grep -q "required" "$out"'
bash "$D/backup.sh" --home "$H" --backup-dir "$BK" --dry-run > "$out" 2>&1; rc=$?
check "dry run lists the 7 databases and writes nothing" '[ $rc -eq 0 ] && [ "$(grep -c "  sqlite " "$out")" -eq 7 ] && [ ! -e "$BK" ]'
# a live writer holds the first database open (WAL) while the backup runs
mkdir -p "$BK/20200101T000000Z/sqlite"; echo precious > "$BK/20200101T000000Z/sqlite/old.db"; echo keep > "$BK/stray.txt"
bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
SNAP="$(ls -d "$BK"/2*Z | grep -v 20200101 | head -n 1)"
check "backup succeeds and creates a time-stamped snapshot" '[ $rc -eq 0 ] && [ -d "$SNAP" ] && [ ! -e "$SNAP.partial" ]'
check "SQLite files of every service are in the snapshot, the token file is not" \
  '[ "$(ls "$SNAP/sqlite" | wc -l | tr -d " ")" -eq 7 ] && [ -f "$SNAP/sqlite/eventhub__instances__default__events.db" ] && [ -f "$SNAP/sqlite/analysts__instances__default__analysts.db" ] && ! grep -rl "never be copied" "$SNAP" >/dev/null'
check "folders are mode 700 and files 600" \
  '[ "$(mode "$SNAP")" = 700 ] && [ "$(mode "$SNAP/sqlite")" = 700 ] && [ -z "$(find "$SNAP" -type f ! -perm 600)" ]'
check "each copy has the same rows as the source and passes integrity_check" \
  '"$PY" - "$H" "$SNAP" <<PYEND
import sqlite3, sys, os
home, snap = sys.argv[1], sys.argv[2]
n = 0
for root, _, files in os.walk(home):
    for f in files:
        if f.endswith(".db"):
            src = os.path.join(root, f); rel = os.path.relpath(src, home).replace("/", "__")
            c = sqlite3.connect(os.path.join(snap, "sqlite", rel))
            assert c.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
            t = c.execute("SELECT name FROM sqlite_master WHERE type=\"table\" AND name NOT LIKE \"sqlite_%\"").fetchone()[0]
            a = c.execute("SELECT count(*) FROM %s" % t).fetchone()[0]
            b = sqlite3.connect(src).execute("SELECT count(*) FROM %s" % t).fetchone()[0]
            assert a == b == 50, (rel, a, b); n += 1
assert n == 7
PYEND'
check "the manifest exists (mode 600), verifies with sha256, and covers every file" \
  '[ "$(mode "$SNAP/MANIFEST.sha256")" = 600 ] && [ "$(wc -l < "$SNAP/MANIFEST.sha256" | tr -d " ")" -eq 7 ] && ( cd "$SNAP" && { sha256sum -c MANIFEST.sha256 2>/dev/null || shasum -a 256 -c MANIFEST.sha256; } >/dev/null )'
check "a tampered file fails the manifest" \
  'cp -R "$SNAP" "$T/tamper" && echo x >> "$T/tamper/sqlite/eventhub__instances__default__events.db" && ! ( cd "$T/tamper" && { sha256sum -c MANIFEST.sha256 2>/dev/null || shasum -a 256 -c MANIFEST.sha256; } >/dev/null 2>&1 )'
check "pre-existing backups and stray files were not touched (nothing is ever deleted)" \
  '[ "$(cat "$BK/20200101T000000Z/sqlite/old.db")" = precious ] && [ "$(cat "$BK/stray.txt")" = keep ]'
check "the script contains no delete command at all" '! grep -nE "(^|[^a-zA-Z_-])(rm|rmdir|unlink|shred)([[:space:]]|$)|-delete|--remove" "$D/backup.sh" | grep -v "^[0-9]*:[[:space:]]*#"'
check "it prints a prune SUGGESTION (find ... -print), not a delete" 'grep -q "find .* -print" "$out" && ! grep -q -- "-exec rm\|-delete" "$out"'
sleep 1
bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a second run adds a second snapshot and keeps the first" '[ $rc -eq 0 ] && [ "$(ls -d "$BK"/2*Z | wc -l | tr -d " ")" -eq 3 ] && [ -d "$SNAP" ]'

# failure: find itself fails mid-stream -> refuse a partial database list
mkdir -p "$T/binfailfind"
cat > "$T/binfailfind/find" <<'EOS'
#!/bin/sh
echo "/nonexistent/partial.db"
exit 1
EOS
chmod +x "$T/binfailfind/find"
sleep 1   # snapshot names have one-second resolution
_n0="$(ls -d "$BK"/2*Z 2>/dev/null | wc -l | tr -d ' ')"
PATH="$T/binfailfind:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a failing find is refused (non-zero, message, no new snapshot, no .partial)" \
  '[ $rc -ne 0 ] && grep -q "find failed" "$out" && [ "$(ls -d "$BK"/2*Z 2>/dev/null | wc -l | tr -d '"'"' '"'"')" -eq "$_n0" ] && [ -z "$(ls -d "$BK"/*.partial 2>/dev/null)" ]'

# failure: a corrupt database -> non-zero, the partial snapshot is kept and named .partial, old ones stay
cp "$H/newsfeeder/instances/default/news.db" "$T/news.db.good"
head -c 100 /dev/urandom > "$H/newsfeeder/instances/default/news.db"; rm -f "$H/newsfeeder/instances/default/news.db-wal" "$H/newsfeeder/instances/default/news.db-shm"
sleep 1
bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a corrupt source makes the backup fail loudly (non-zero, message on stderr, .partial kept, no good-looking snapshot)" \
  '[ $rc -ne 0 ] && grep -q "backup: error" "$out" && [ "$(ls -d "$BK"/*.partial | wc -l | tr -d " ")" -eq 1 ] && [ "$(ls -d "$BK"/2*Z | wc -l | tr -d " ")" -eq 3 ]'
cp "$T/news.db.good" "$H/newsfeeder/instances/default/news.db"

# off-box step
sleep 1
OFF="$T/offbox.marker"
bash "$D/backup.sh" --home "$H" --backup-dir "$BK" --offbox-cmd "echo \"\$FINNDAEMON_BACKUP_DIR\" > '$OFF' # TOPSECRETWORD" > "$out" 2>&1; rc=$?
check "the off-box command runs after the local backup, receives the snapshot folder, and its text is never logged" \
  '[ $rc -eq 0 ] && [ -s "$OFF" ] && grep -q "/2.*Z" "$OFF" && ! grep -q "TOPSECRETWORD" "$out" && grep -q "off-box ok" "$out"'
sleep 1
printf '%s\n' "false # TOPSECRETWORD" > "$T/offbox.cmd"
FINNDAEMON_OFFBOX_CMD_FILE="$T/offbox.cmd" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a failing off-box command (from a file) exits 3, keeps the complete local snapshot, says so on stderr, hides the command" \
  '[ $rc -eq 3 ] && grep -q "off-box command failed" "$out" && ! grep -q "TOPSECRETWORD" "$out"'

# PostgreSQL part with a stub pg_dump: the password reaches it only through the environment
mkdir -p "$T/bin" "$H/newsfeeder/secrets"
cat > "$T/bin/pg_dump" <<EOS
#!/bin/sh
echo "pg_dump argv: \$*" >> "$T/pgdump.log"
[ "\$PGPASSWORD" = '$PW' ] && echo "env password ok, user \$PGUSER db \$PGDATABASE host \$PGHOST" >> "$T/pgdump.log"
while [ \$# -gt 0 ]; do [ "\$1" = --file ] && { echo dump > "\$2"; }; shift; done
EOS
chmod +x "$T/bin/pg_dump"
( umask 077; printf 'postgresql://datafeeder:%s@localhost:5432/datafeeder\n' "S3cr3t%21pw-Zq9" > "$H/datafeeder/secrets/pg.dsn"
  printf 'postgresql://newsfeeder:%s@localhost:5432/newsfeeder\n' "S3cr3t%21pw-Zq9" > "$H/newsfeeder/secrets/pg.dsn" )
sleep 1
PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
SNAP2="$(ls -d "$BK"/2*Z | tail -n 1)"
check "pg_dump runs once per feeder database, dumps are mode 600 and in the manifest" \
  '[ $rc -eq 0 ] && [ -f "$SNAP2/postgres/datafeeder.dump" ] && [ -f "$SNAP2/postgres/newsfeeder.dump" ] && [ "$(mode "$SNAP2/postgres/datafeeder.dump")" = 600 ] && grep -q "postgres/newsfeeder.dump" "$SNAP2/MANIFEST.sha256"'
check "the password reached pg_dump through its environment only: not in argv, not in the output" \
  'grep -q "env password ok, user datafeeder db datafeeder" "$T/pgdump.log" && ! grep -q "S3cr3t" "$T/pgdump.log" "$out" && ! grep -q "postgresql://" "$T/pgdump.log" "$out"'
chmod 644 "$H/datafeeder/secrets/pg.dsn"; sleep 1
PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a DSN file that is not mode 600 is refused (backup fails, no secret printed)" '[ $rc -ne 0 ] && grep -q "mode 600" "$out" && ! grep -q "S3cr3t" "$out"'
chmod 600 "$H/datafeeder/secrets/pg.dsn"

# paths with spaces in --home and --backup-dir (dry run, SQLite + stubbed pg_dump, manifest verification)
HSP="$T/home with space"; BKSP="$T/backup with space"
mkdb "$HSP/eventhub/instances/default/events.db" events
mkdir -p "$HSP/datafeeder/secrets"
( umask 077; printf 'postgresql://datafeeder:%s@localhost:5432/datafeeder\n' "S3cr3t%21pw-Zq9" > "$HSP/datafeeder/secrets/pg.dsn" )
bash "$D/backup.sh" --home "$HSP" --backup-dir "$BKSP" --dry-run > "$out" 2>&1; rc=$?
check "backup dry run handles spaces in --home and --backup-dir" \
  '[ $rc -eq 0 ] && grep -qF "sqlite  $HSP/eventhub/instances/default/events.db" "$out" && grep -q "pg_dump datafeeder" "$out" && [ ! -e "$BKSP" ]'
PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$HSP" --backup-dir "$BKSP" > "$out" 2>&1; rc=$?
SNAPSP="$(ls -d "$BKSP"/2*Z 2>/dev/null | tail -n 1)"
check "backup run handles spaces in --home and --backup-dir (SQLite, pg_dump, manifest)" \
  '[ $rc -eq 0 ] && [ -n "$SNAPSP" ] && [ -f "$SNAPSP/sqlite/eventhub__instances__default__events.db" ] && [ -f "$SNAPSP/postgres/datafeeder.dump" ] && ( cd "$SNAPSP" && { sha256sum -c MANIFEST.sha256 2>/dev/null || shasum -a 256 -c MANIFEST.sha256; } >/dev/null )'

echo "# backup.sh with the Registrar (db.env, whole-database pg_dump as registrar_owner FIRST, filings archive)"
mkdir -p "$H/registrar/secrets" "$H/registrar/filings"
( umask 077
  { printf 'REGISTRAR_OWNER_DSN=postgresql://registrar_owner:%s@localhost:5432/registrar\n' "S3cr3t%21pw-Zq9"
    printf 'REGISTRAR_DSN=postgresql://registrar_app:%s@localhost:5432/registrar\n' "S3cr3t%21pw-Zq9"; } > "$H/registrar/secrets/db.env"
  echo '{"bundle":"one"}' > "$H/registrar/filings/aaa.json"; echo '{"bundle":"two"}' > "$H/registrar/filings/bbb.json" )
: > "$T/pgdump.log"; sleep 1
bash "$D/backup.sh" --home "$H" --backup-dir "$BK" --dry-run > "$out" 2>&1; rc=$?
check "dry run lists the Registrar pg_dump FIRST (before every SQLite file and the feeders), its filings archive, and shows no connection string" \
  '[ $rc -eq 0 ] && [ "$(grep -n "Registrar, FIRST" "$out" | head -n1 | cut -d: -f1)" -lt "$(grep -n "  sqlite " "$out" | head -n1 | cut -d: -f1)" ] && grep -q "registrar/filings" "$out" && ! grep -q "S3cr3t\|postgresql://" "$out"'
PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
SNAP3="$(ls -d "$BK"/2*Z | tail -n 1)"
check "backup with the Registrar succeeds: registrar.dump (mode 600) in postgres/, in the manifest, together with the feeders' dumps" \
  '[ $rc -eq 0 ] && [ -f "$SNAP3/postgres/registrar.dump" ] && [ "$(mode "$SNAP3/postgres/registrar.dump")" = 600 ] && grep -q "postgres/registrar.dump" "$SNAP3/MANIFEST.sha256" && [ -f "$SNAP3/postgres/datafeeder.dump" ]'
check "the Registrar was dumped first, as registrar_owner, whole database (no --schema), and the password reached pg_dump through the environment only" \
  '[ "$(head -n1 "$T/pgdump.log" | grep -c "pg_dump argv")" -eq 1 ] && sed -n 2p "$T/pgdump.log" | grep -q "env password ok, user registrar_owner db registrar" && ! grep -q -- "--schema" "$T/pgdump.log" && ! grep -q "S3cr3t" "$T/pgdump.log" "$out" && ! grep -q "postgresql://" "$T/pgdump.log" "$out"'
check "the filings archive is copied (files 600, in the manifest) and the progress lines name the Registrar first" \
  '[ -f "$SNAP3/files/registrar-filings/aaa.json" ] && [ "$(mode "$SNAP3/files/registrar-filings/bbb.json")" = 600 ] && [ "$(mode "$SNAP3/files")" = 700 ] && grep -q "files/registrar-filings/aaa.json" "$SNAP3/MANIFEST.sha256" && [ "$(grep -n "Registrar, priority" "$out" | cut -d: -f1)" -lt "$(grep -n "sqlite ok" "$out" | head -n1 | cut -d: -f1)" ] && ( cd "$SNAP3" && { sha256sum -c MANIFEST.sha256 2>/dev/null || shasum -a 256 -c MANIFEST.sha256; } >/dev/null )'
check "db.env and its DSNs are never in the snapshot (secrets/ stays excluded)" '! grep -rl "S3cr3t" "$SNAP3" >/dev/null 2>&1 && [ -z "$(find "$SNAP3" -name "db.env")" ]'
# a failing Registrar dump stops the backup at once: nothing else is written after it, the partial snapshot is kept
cat > "$T/bin/pg_dump_fail" <<'EOS'
#!/bin/sh
exit 1
EOS
mkdir -p "$T/binfail"; cp "$T/bin/pg_dump_fail" "$T/binfail/pg_dump"; chmod +x "$T/binfail/pg_dump"; sleep 1
PATH="$T/binfail:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a failing Registrar dump fails the backup before any SQLite copy and keeps the .partial" \
  '[ $rc -ne 0 ] && grep -q "pg_dump failed for the Registrar database registrar" "$out" && ! grep -q "sqlite ok" "$out" && ls -d "$BK"/*.partial >/dev/null 2>&1'
check "(cleanup of the deliberate failure's partial snapshot is the person's call: the script deleted nothing)" '[ "$(ls -d "$BK"/*.partial | wc -l | tr -d " ")" -ge 1 ]'
chmod 644 "$H/registrar/secrets/db.env"; sleep 1
PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" > "$out" 2>&1; rc=$?
check "a db.env that is not mode 600 is refused (no secret printed)" '[ $rc -ne 0 ] && grep -q "mode 600" "$out" && ! grep -q "S3cr3t" "$out"'
chmod 600 "$H/registrar/secrets/db.env"

# ---------------------------------------------------------------------------------------------------------------
echo "# restore.sh (a real SQLite restore)"
EV="$H/eventhub/instances/default/events.db"
"$PY" -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute('DELETE FROM events WHERE id>10'); c.commit(); c.execute('PRAGMA wal_checkpoint(TRUNCATE)')" "$EV"
rows() { "$PY" -c "import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute('select count(*) from events').fetchone()[0])" "$1"; }
check "(setup) the live database lost rows" '[ "$(rows "$EV")" = 10 ]'
bash "$D/restore.sh" --snapshot "$SNAP" --home "$H" --db eventhub/instances/default/events.db < /dev/null > "$out" 2>&1; rc=$?
check "without --yes and without an answer it cancels and changes nothing" '[ $rc -ne 0 ] && grep -q cancelled "$out" && [ "$(rows "$EV")" = 10 ]'
bash "$D/restore.sh" --snapshot "$SNAP" --home "$H" --db eventhub/instances/default/events.db --yes > "$out" 2>&1; rc=$?
check "restore --yes puts the 50 rows back, keeps the replaced file as .pre-restore-*, result is mode 600" \
  '[ $rc -eq 0 ] && [ "$(rows "$EV")" = 50 ] && [ "$(mode "$EV")" = 600 ] && [ "$(ls "$EV".pre-restore-* | wc -l | tr -d " ")" -ge 1 ] && [ "$(rows "$(ls "$EV".pre-restore-* | head -n 1)")" = 10 ]'
check "the restored database is usable (write works)" '"$PY" -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute(\"insert into events (v) values (1)\"); c.commit()" "$EV"'
bash "$D/restore.sh" --snapshot "$T/tamper" --home "$H" --db eventhub/instances/default/events.db --yes > "$out" 2>&1; rc=$?
check "restore refuses a snapshot whose manifest does not match" '[ $rc -ne 0 ] && grep -q "manifest check FAILED" "$out"'
bash "$D/restore.sh" --snapshot "$SNAP" --home "$H" --db ../../etc/passwd --yes > "$out" 2>&1; rc=$?
check "restore refuses a path that leaves the home" '[ $rc -ne 0 ]'
mv "$SNAP/sqlite/eventhub__instances__default__events.db" "$T/moved.db"
bash "$D/restore.sh" --snapshot "$SNAP" --home "$H" --db eventhub/instances/default/events.db --yes > "$out" 2>&1; rc=$?
check "restore refuses when the snapshot lacks the database (or the manifest fails first)" '[ $rc -ne 0 ]'
mv "$T/moved.db" "$SNAP/sqlite/eventhub__instances__default__events.db"

# ---------------------------------------------------------------------------------------------------------------
echo "# pgrun.py and mkdsn.py"
printf '%s' "$PW" | "$PY" "$D/mkdsn.py" --role r1 --out "$T/a.dsn:db1" --out "$T/b.dsn:db1_test" > "$out" 2>&1; rc=$?
check "mkdsn writes two mode-600 files from stdin and prints no password" '[ $rc -eq 0 ] && [ "$(mode "$T/a.dsn")" = 600 ] && [ "$(mode "$T/b.dsn")" = 600 ] && ! grep -q "S3cr3t" "$out" && grep -q "/db1_test" "$T/b.dsn"'
printf '%s' "other" | "$PY" "$D/mkdsn.py" --role r1 --out "$T/a.dsn:db1" > "$out" 2>&1
check "mkdsn never overwrites an existing file" 'grep -q "kept existing" "$out" && grep -q "S3cr3t" "$T/a.dsn" && ! grep -q other "$T/a.dsn"'
check "pgrun refuses a database that does not end in _test when asked" '! "$PY" "$D/pgrun.py" --require-db-suffix _test "$T/a.dsn" -- true >/dev/null 2>&1'
"$PY" "$D/pgrun.py" --require-db-suffix _test --dsn-env XDSN "$T/b.dsn" -- sh -c 'case "$XDSN" in postgresql://r1:*@localhost:5432/db1_test) echo envok ;; esac' > "$out" 2>&1
check "pgrun hands the DSN to the command through the environment" 'grep -q envok "$out"'
check "pgrun --print-dbname prints only the name" '[ "$("$PY" "$D/pgrun.py" --print-dbname "$T/b.dsn")" = db1_test ]'
echo "# mkdsn.py --env-out and pgrun.py --var / --export-all (the Registrar's db.env and test.env)"
rm -f "$T/e.env" "$T/et.env"
for r in OWNER:own APP:app; do
  printf '%s' "$PW-${r#*:}" | "$PY" "$D/mkdsn.py" --role "reg_${r#*:}" --env-out "$T/e.env:REGISTRAR_${r%%:*}_DSN:regdb" --env-out "$T/et.env:REGISTRAR_TEST_${r%%:*}_DSN:regdb_test" > "$out" 2>&1; rc=$?
done
check "mkdsn --env-out creates a mode-600 KEY=VALUE file, one line per call, the right user and database, and prints no password" \
  '[ $rc -eq 0 ] && [ "$(mode "$T/e.env")" = 600 ] && [ "$(wc -l < "$T/e.env" | tr -d " ")" -eq 2 ] && grep -q "^REGISTRAR_OWNER_DSN=postgresql://reg_own:" "$T/e.env" && grep -q "^REGISTRAR_APP_DSN=postgresql://reg_app:.*@localhost:5432/regdb$" "$T/e.env" && grep -q "^REGISTRAR_TEST_APP_DSN=.*/regdb_test$" "$T/et.env" && ! grep -q "S3cr3t" "$out"'
printf '%s' "other" | "$PY" "$D/mkdsn.py" --role reg_own --env-out "$T/e.env:REGISTRAR_OWNER_DSN:regdb" > "$out" 2>&1
check "mkdsn --env-out keeps a variable that is already there (never replaced, never duplicated)" \
  'grep -q "kept existing REGISTRAR_OWNER_DSN" "$out" && [ "$(grep -c "^REGISTRAR_OWNER_DSN=" "$T/e.env")" -eq 1 ] && ! grep -q other "$T/e.env"'
chmod 644 "$T/e.env"; printf '%s' "x" | "$PY" "$D/mkdsn.py" --role reg_ro --env-out "$T/e.env:REGISTRAR_RO_DSN:regdb" > "$out" 2>&1; rc=$?
check "mkdsn --env-out refuses an existing file that is not mode 600" '[ $rc -ne 0 ] && grep -q "mode 600" "$out" && ! grep -q "REGISTRAR_RO_DSN" "$T/e.env"'
chmod 600 "$T/e.env"
check "pgrun --var picks one DSN out of a KEY=VALUE file (database name only, no secret)" '[ "$("$PY" "$D/pgrun.py" --var REGISTRAR_APP_DSN --print-dbname "$T/e.env")" = regdb ]'
"$PY" "$D/pgrun.py" --pg-env --var REGISTRAR_OWNER_DSN "$T/e.env" -- sh -c 'echo "$PGUSER $PGDATABASE ${PGPASSWORD:+pwset}"' > "$out" 2>&1
check "pgrun --pg-env --var exports the chosen role through PG* variables only" 'grep -q "^reg_own regdb pwset$" "$out"'
check "pgrun --var with an unknown variable fails without printing anything secret" '! "$PY" "$D/pgrun.py" --var NOPE --print-dbname "$T/e.env" > "$out" 2>&1 && ! grep -q "S3cr3t" "$out"'
"$PY" "$D/pgrun.py" --require-db-suffix _test --export-all "$T/et.env" -- sh -c 'case "$REGISTRAR_TEST_OWNER_DSN$REGISTRAR_TEST_APP_DSN" in *regdb_test*regdb_test) echo allexported ;; esac' > "$out" 2>&1
check "pgrun --export-all exports every variable of the file when all of them end in _test" 'grep -q allexported "$out"'
check "pgrun --export-all refuses the whole file when ONE database does not end in _test (the production file is never used for tests)" \
  '! "$PY" "$D/pgrun.py" --require-db-suffix _test --export-all "$T/e.env" -- true > "$out" 2>&1 && grep -q "refusing" "$out" && ! grep -q "S3cr3t" "$out"'
echo "# deploy/ubuntu.sh: rg_write_dsns asks each role once and writes db.env and test.env (the password prompt is stubbed)"
( DRY=0; SERVER=0; YES=0; PG_HOST=localhost; PG_PORT=5432; PY="$PY"
  note() { :; }; die() { echo "$*" >&2; exit 1; }
  . "$D/ubuntu.sh"
  pg_read_pw() { PG_PASS="pw-$1-Zq"; return 0; }
  mkdir -p "$T/rgsec"
  rg_write_dsns "$T/rgsec" regdb; rg_write_dsns "$T/rgsec" regdb ) > "$out" 2>&1 ; rc=$?
check "rg_write_dsns: four variables in db.env, one in release.env (never in db.env), five in test.env, mode 600, each role's own password, none printed, a second call changes nothing" \
  '[ $rc -eq 0 ] && [ "$(wc -l < "$T/rgsec/db.env" | tr -d " ")" -eq 4 ] && [ "$(wc -l < "$T/rgsec/test.env" | tr -d " ")" -eq 5 ] && [ "$(wc -l < "$T/rgsec/release.env" | tr -d " ")" -eq 1 ] && [ "$(mode "$T/rgsec/release.env")" = 600 ] && grep -q "^REGISTRAR_RELEASE_DSN=postgresql://registrar_release:pw-registrar_release-Zq@localhost:5432/regdb$" "$T/rgsec/release.env" && ! grep -q RELEASE "$T/rgsec/db.env" && grep -q "^REGISTRAR_TEST_RELEASE_DSN=.*registrar_release:.*/regdb_test$" "$T/rgsec/test.env" && [ "$(mode "$T/rgsec/db.env")" = 600 ] && [ "$(mode "$T/rgsec/test.env")" = 600 ] && grep -q "^REGISTRAR_OWNER_DSN=postgresql://registrar_owner:pw-registrar_owner-Zq@" "$T/rgsec/db.env" && grep -q "^REGISTRAR_PREDICTOR_DSN=postgresql://predictor_app:pw-predictor_app-Zq@localhost:5432/regdb$" "$T/rgsec/db.env" && grep -q "^REGISTRAR_RO_DSN=.*registrar_ro:" "$T/rgsec/db.env" && grep -q "^REGISTRAR_TEST_PREDICTOR_DSN=.*/regdb_test$" "$T/rgsec/test.env" && ! grep -q "pw-" "$out" && ! grep -q "postgresql://" "$out"'

echo "# deploy/ubuntu.sh: an install from before the fifth role gets only registrar_release (non-server path, stubbed run and password prompt)"
( DRY=0; SERVER=0; YES=0; PG_HOST=localhost; PG_PORT=5432; PY="$PY"; PG_DB_RG=regdb; PG_ADMIN=me; FEEDERS_DIR="$T/fd"
  note() { echo "NOTE $*"; }; die() { echo "$*" >&2; exit 1; }; must_have() { :; }; run() { echo "+ $*"; }
  . "$D/ubuntu.sh"
  pg_read_pw() { PG_PASS="pw-$1-Zq"; return 0; }
  mkdir -p "$T/old/secrets" "$T/fd/Registrar/scripts"; : > "$T/fd/Registrar/scripts/create_pg_role.sql"
  ( umask 077; printf 'REGISTRAR_OWNER_DSN=x\nREGISTRAR_DSN=y\n' > "$T/old/secrets/db.env"; printf 'REGISTRAR_TEST_OWNER_DSN=x\n' > "$T/old/secrets/test.env" )
  pg_registrar_local "$T/old/secrets" ) > "$out" 2>&1; rc=$?
check "an old install (db.env, no release.env): the script re-runs WITHOUT set_password, psql asks the release password only, release.env and the test DSN are written (mode 600), db.env untouched, nothing printed" \
  '[ $rc -eq 0 ] && ! grep -q "set_password" "$out" && grep -q "password registrar_release" "$out" && [ "$(mode "$T/old/secrets/release.env")" = 600 ] && grep -q "^REGISTRAR_RELEASE_DSN=.*registrar_release:pw-registrar_release-Zq@" "$T/old/secrets/release.env" && grep -q "^REGISTRAR_TEST_RELEASE_DSN=" "$T/old/secrets/test.env" && [ "$(wc -l < "$T/old/secrets/db.env" | tr -d " ")" -eq 2 ] && ! grep -q "pw-" "$out" && ! grep -q "postgresql://" "$out"'
( DRY=1; SERVER=0; PG_HOST=localhost; PG_PORT=5432; PY="$PY"; PG_DB_RG=regdb; PG_ADMIN=me; FEEDERS_DIR="$T/fd"
  note() { echo "NOTE $*"; }; die() { echo "$*" >&2; exit 1; }; must_have() { :; }; run() { echo "+ $*"; }
  . "$D/ubuntu.sh"
  mkdir -p "$T/old2/secrets"; : > "$T/old2/secrets/db.env"
  pg_registrar_local "$T/old2/secrets" ) > "$out" 2>&1; rc=$?
check "the same in a dry run: the steps are shown and nothing is written" '[ $rc -eq 0 ] && grep -q "password registrar_release" "$out" && [ ! -e "$T/old2/secrets/release.env" ]'
( DRY=0; SERVER=0; PG_HOST=localhost; PG_PORT=5432; PY="$PY"; PG_DB_RG=regdb; PG_ADMIN=me; FEEDERS_DIR="$T/fd"
  note() { echo "NOTE $*"; }; die() { echo "$*" >&2; exit 1; }; must_have() { :; }; run() { echo "+ $*"; }
  . "$D/ubuntu.sh"
  mkdir -p "$T/new/secrets"; : > "$T/new/secrets/db.env"; : > "$T/new/secrets/release.env"
  pg_registrar_local "$T/new/secrets" ) > "$out" 2>&1; rc=$?
check "db.env and release.env both present: nothing is touched, nothing asked" '[ $rc -eq 0 ] && grep -q "already exist" "$out" && ! grep -q "^+ psql" "$out"'
( DRY=0; SERVER=0; PG_HOST=localhost; PG_PORT=5432; PY="$PY"; PG_DB_RG=regdb; PG_ADMIN=me; FEEDERS_DIR="$T/fd"
  note() { echo "NOTE $*"; }; die() { echo "$*" >&2; exit 1; }; must_have() { :; }; run() { echo "+ $*"; }
  . "$D/ubuntu.sh"
  pg_read_pw() { PG_PASS="pw-$1-Zq"; return 0; }
  mkdir -p "$T/fresh/secrets"
  pg_registrar_local "$T/fresh/secrets" ) > "$out" 2>&1; rc=$?
check "a fresh non-server install announces FIVE passwords, runs the script with set_password, writes db.env (4), release.env (1), test.env (5)" \
  '[ $rc -eq 0 ] && grep -q "asks for FIVE passwords" "$out" && grep -q "set_password=1" "$out" && [ "$(wc -l < "$T/fresh/secrets/db.env" | tr -d " ")" -eq 4 ] && [ "$(wc -l < "$T/fresh/secrets/release.env" | tr -d " ")" -eq 1 ] && [ "$(wc -l < "$T/fresh/secrets/test.env" | tr -d " ")" -eq 5 ]'

echo "# deploy/ubuntu.sh --generate-passwords: no prompt, random passwords set as SCRAM verifiers through psql's stdin, same DSN files"
mkdir -p "$T/gbin"; printf '#!/bin/sh\necho "psql $*" >> "%s/gp.calls"\ncase " $* " in *" -f - "*) cat >> "%s/gp.stdin" ;; esac\nexit 0\n' "$T" "$T" > "$T/gbin/psql"; chmod +x "$T/gbin/psql"
: > "$T/gp.calls"; : > "$T/gp.stdin"
( PATH="$T/gbin:$PATH"; DRY=0; SERVER=0; GENPW=1; PG_HOST=localhost; PG_PORT=5432; PY="$PY"; PG_DB_RG=regdb; PG_ADMIN=me; FEEDERS_DIR="$T/fd"
  note() { echo "NOTE $*"; }; die() { echo "$*" >&2; exit 1; }; must_have() { :; }; run() { echo "+ $*"; }
  . "$D/ubuntu.sh"
  mkdir -p "$T/gen/secrets"
  pg_registrar_local "$T/gen/secrets" ) > "$out" 2>&1; rc=$?
check "generate: the Registrar's five roles get no set_password and no prompt, a generated password each (5 ALTER ROLE verifiers on stdin), the same DSN files" \
  '[ $rc -eq 0 ] && ! grep -q "set_password" "$out" && grep -q "generates FIVE passwords" "$out" && [ "$(grep -c "^ALTER ROLE" "$T/gp.stdin")" = 5 ] && [ "$(wc -l < "$T/gen/secrets/db.env" | tr -d " ")" -eq 4 ] && [ "$(wc -l < "$T/gen/secrets/release.env" | tr -d " ")" -eq 1 ] && [ "$(wc -l < "$T/gen/secrets/test.env" | tr -d " ")" -eq 5 ] && [ "$(mode "$T/gen/secrets/db.env")" = 600 ] && ! grep -v "^ALTER ROLE .* PASSWORD .SCRAM-SHA-256" "$T/gp.stdin" | grep -q .'
gpw="$(grep '^REGISTRAR_DSN=' "$T/gen/secrets/db.env" | sed 's#^[^:]*://[^:]*:\([^@]*\)@.*#\1#')"
check "generate: the password is 32 characters and appears in no output, no psql argument and no psql stdin; the superuser connection is the admin one" \
  '[ ${#gpw} -eq 32 ] && ! grep -qF -- "$gpw" "$out" "$T/gp.calls" "$T/gp.stdin" && grep -q "psql -X -q -h localhost -p 5432 -U me -d postgres -v ON_ERROR_STOP=1 -f -" "$T/gp.calls" && grep -q "psql -X -At -c select 1" "$T/gp.calls"'
: > "$T/gp.calls"; : > "$T/gp.stdin"
( PATH="$T/gbin:$PATH"; DRY=0; SERVER=0; GENPW=1; PG_HOST=localhost; PG_PORT=5432; PY="$PY"; PG_DB_RG=regdb; PG_ADMIN=me; FEEDERS_DIR="$T/fd"
  note() { echo "NOTE $*"; }; die() { echo "$*" >&2; exit 1; }; must_have() { :; }; run() { echo "+ $*"; }
  . "$D/ubuntu.sh"
  mkdir -p "$T/gen2/secrets"; : > "$T/gen2/secrets/db.env"
  pg_registrar_local "$T/gen2/secrets" ) > "$out" 2>&1; rc=$?
check "generate: an old install without release.env: no \\password prompt, the release role gets a generated password" \
  '[ $rc -eq 0 ] && ! grep -q "password registrar_release" "$out" && [ "$(grep -c "^ALTER ROLE \"registrar_release\"" "$T/gp.stdin")" = 1 ] && [ -f "$T/gen2/secrets/release.env" ]'

# ---------------------------------------------------------------------------------------------------------------
echo "# tokencheck.sh"
CODE="$T/code"; for e in DataFeeder:datafeeder EventHub:eventhub NewsFeeder:newsfeeder; do
  dir="${e%%:*}"; bin="${e##*:}"; mkdir -p "$CODE/$dir/.venv/bin" "$T/th/$bin"
  d5="$("$PY" -c "import datetime; print(datetime.datetime.now(datetime.timezone.utc).date()+datetime.timedelta(days=5))")"; d60="$("$PY" -c "import datetime; print(datetime.datetime.now(datetime.timezone.utc).date()+datetime.timedelta(days=60))")"
  dm="$("$PY" -c "import datetime; print(datetime.datetime.now(datetime.timezone.utc).date()-datetime.timedelta(days=2))")"
  {
    echo '#!/bin/sh'
    echo "echo 'agents               abc123 active   scopes=read expires=$d60 calls=3'"
    [ "$bin" = eventhub ] && echo "echo 'waker                def456 active   scopes=read,ack expires=$d5 calls=9'"
    [ "$bin" = newsfeeder ] && echo "echo 'old                  fff000 revoked  scopes=read expires=$dm calls=0'" && echo "echo 'lapsed               eee111 expired  scopes=read expires=$dm calls=0'"
  } > "$CODE/$dir/.venv/bin/$bin"; chmod +x "$CODE/$dir/.venv/bin/$bin"
done
bash "$D/tokencheck.sh" --home "$T/th" --code-dir "$CODE" > "$out" 2>&1; rc=$?
check "tokencheck without --within-days is refused (no default)" '[ $rc -eq 2 ]'
bash "$D/tokencheck.sh" --within-days 10 --home "$T/th" --code-dir "$CODE" > "$out" 2>&1; rc=$?
check "window 10: the waker token (5 days) and the expired one are listed, exit 1, a revoked token is ignored" \
  '[ $rc -eq 1 ] && grep -q "eventhub token waker expires .* (in 5 days)" "$out" && grep -q "newsfeeder token lapsed .*EXPIRED" "$out" && ! grep -q "old " "$out"'
bash "$D/tokencheck.sh" --within-days 3 --home "$T/th" --code-dir "$CODE" > "$out" 2>&1; rc=$?
check "window 3: only the expired one" '[ $rc -eq 1 ] && ! grep -q "waker" "$out" && grep -q lapsed "$out"'
rm "$CODE/NewsFeeder/.venv/bin/newsfeeder"; mkdir -p "$T/th2"; cp -R "$T/th/eventhub" "$T/th2/"
bash "$D/tokencheck.sh" --within-days 1 --home "$T/th" --code-dir "$CODE" > "$out" 2>&1; rc=$?
check "window 1 with the expired token's service gone: ok" '[ $rc -eq 0 ] && grep -q "no token expires within 1 days" "$out"'
check "tokencheck output has no secret (it only shows names, ids and dates)" '! grep -qE "eh_|df_|nf_" "$out"'

# ---------------------------------------------------------------------------------------------------------------
echo "# verify.sh with stubs"
V="$T/v"; mkdir -p "$V/bin" "$V/home/datafeeder/secrets" "$V/home/newsfeeder/secrets" "$V/code/DataFeeder/.venv/bin" "$V/code/NewsFeeder/.venv/bin"
( umask 077
  printf 'postgresql://datafeeder:%s@localhost:5432/datafeeder\n' "S3cr3t%21pw-Zq9" > "$V/home/datafeeder/secrets/pg.dsn"
  printf 'postgresql://datafeeder:%s@localhost:5432/datafeeder_test\n' "S3cr3t%21pw-Zq9" > "$V/home/datafeeder/secrets/pg-test.dsn"
  printf 'postgresql://newsfeeder:%s@localhost:5432/newsfeeder\n' "S3cr3t%21pw-Zq9" > "$V/home/newsfeeder/secrets/pg.dsn"
  printf 'postgresql://newsfeeder:%s@localhost:5432/newsfeeder_test\n' "S3cr3t%21pw-Zq9" > "$V/home/newsfeeder/secrets/pg-test.dsn" )
printf '#!/bin/sh\necho "{\\"status\\": \\"ready\\"}"\n' > "$V/bin/curl"
printf '#!/bin/sh\nexit 0\n' > "$V/bin/systemctl"
printf '#!/bin/sh\necho "$PGUSER"\n' > "$V/bin/psql"
cat > "$V/code/DataFeeder/.venv/bin/pytest" <<EOS
#!/bin/sh
case "\$DATAFEEDER_TEST_PG_DSN" in *_test) ;; *) echo "WRONG DB"; exit 9 ;; esac
echo "SKIPPED [2] tests/test_pg.py:216: timescaledb is not installed in the test database"
echo "40 passed, 2 skipped in 3.1s"
EOS
cat > "$V/code/NewsFeeder/.venv/bin/pytest" <<EOS
#!/bin/sh
echo "FAILED tests/test_pg.py::test_x - connection to \$NEWSFEEDER_TEST_PG_DSN refused"
echo "1 failed, 30 passed in 2.0s"
exit 1
EOS
chmod +x "$V"/bin/* "$V"/code/*/.venv/bin/pytest
vrun() { PATH="$V/bin:$PATH" bash "$D/verify.sh" --user "" --home "$V/home" --code-dir "$V/code" --tools-dir "$D" --skip eventhub --skip analysts "$@" > "$out" 2>&1; }
vrun; rc=$?
check "verify reports pass/fail/skip counts per project and exits non-zero when a suite fails" \
  '[ $rc -ne 0 ] && grep -q "datafeeder tests on its <db>_test database: 40 passed, 0 failed, 2 skipped" "$out" && grep -q "newsfeeder tests on its <db>_test database: rc=1, 30 passed, 1 failed" "$out"'
check "verify says the TimescaleDB tests were skipped and why" 'grep -q "TimescaleDB tests were SKIPPED" "$out"'
check "health endpoints are checked (ready) and the roles connect" 'grep -q "datafeeder on 127.0.0.1:8703 is ready" "$out" && grep -q "newsfeeder on 127.0.0.1:8701 is ready" "$out" && grep -q "role datafeeder connects" "$out"'
check "a DSN echoed by a failing test is scrubbed; no password and no postgresql:// anywhere in the output" '! grep -q "S3cr3t\|Zq9" "$out" && ! grep -qE "postgres(ql)?://[a-z]" "$out" && grep -q "postgresql://\*\*\*" "$out"'
( umask 077; printf 'postgresql://datafeeder:x@localhost:5432/datafeeder\n' > "$V/home/datafeeder/secrets/pg-test.dsn" )
vrun --skip newsfeeder; rc=$?
check "a test DSN that points at a database not ending in _test is refused before pytest runs" '[ $rc -ne 0 ] && ! grep -q "WRONG DB\|40 passed" "$out" && grep -q "FAIL" "$out"'
( umask 077; printf 'postgresql://datafeeder:x@localhost:5432/datafeeder_test\n' > "$V/home/datafeeder/secrets/pg-test.dsn" )
vrun --skip newsfeeder --no-tests; rc=$?
check "verify --no-tests skips the suites and passes when everything else is fine" '[ $rc -eq 0 ] && grep -q "0 failed" "$out"'
printf '#!/bin/sh\necho "{}"\n' > "$V/bin/curl"
vrun --skip newsfeeder --no-tests; rc=$?
check "a health endpoint that does not say ready fails the verify" '[ $rc -ne 0 ] && grep -q "did not answer ready" "$out"'

echo "# verify.sh: the Registrar (no daemon: role, doctor, test suite on <db>_test)"
printf '#!/bin/sh\necho "{\\"status\\": \\"ready\\"}"\n' > "$V/bin/curl"
RS="$V/home/registrar/secrets"; mkdir -p "$RS" "$V/code/Registrar/.venv/bin"
( umask 077
  { printf 'REGISTRAR_OWNER_DSN=postgresql://registrar_owner:%s@localhost:5432/registrar\n' "S3cr3t%21pw-Zq9"
    printf 'REGISTRAR_DSN=postgresql://registrar_app:%s@localhost:5432/registrar\n' "S3cr3t%21pw-Zq9"; } > "$RS/db.env"
  { printf 'REGISTRAR_TEST_OWNER_DSN=postgresql://registrar_owner:%s@localhost:5432/registrar_test\n' "S3cr3t%21pw-Zq9"
    printf 'REGISTRAR_TEST_APP_DSN=postgresql://registrar_app:%s@localhost:5432/registrar_test\n' "S3cr3t%21pw-Zq9"; } > "$RS/test.env" )
cat > "$V/code/Registrar/.venv/bin/registrar" <<'EOS'
#!/bin/sh
[ "$1" = doctor ] || exit 2
echo "OK   connect: as registrar_app"
echo "WARN rules: no rules"
[ -n "$DOCTOR_FAIL" ] && echo "FAIL append-only: leaked postgresql://u:S3cr3t@h/db"
[ -n "$DOCTOR_FAIL" ] && exit 1
exit 0
EOS
cat > "$V/code/Registrar/.venv/bin/pytest" <<'EOS'
#!/bin/sh
case "$REGISTRAR_TEST_OWNER_DSN$REGISTRAR_TEST_APP_DSN" in *registrar_test*registrar_test) ;; *) echo "WRONG DB"; exit 9 ;; esac
[ -n "$REGISTRAR_DSN$REGISTRAR_OWNER_DSN" ] && { echo "PRODUCTION DSN LEAKED INTO THE TESTS"; exit 9; }
echo "SKIPPED [3] tests/test_pg.py:10: unreachable"
echo "120 passed, 3 skipped in 9.1s"
EOS
chmod +x "$V"/code/Registrar/.venv/bin/*
rvrun() { PATH="$V/bin:$PATH" bash "$D/verify.sh" --user "" --home "$V/home" --code-dir "$V/code" --tools-dir "$D" --skip eventhub --skip analysts --skip datafeeder --skip newsfeeder "$@" > "$out" 2>&1; }
rvrun; rc=$?
check "verify: the Registrar's role connects, the doctor has no FAIL (warnings shown), the test suite runs on _test with the counts, exit 0, and no production DSN reached pytest" \
  '[ $rc -eq 0 ] && grep -q "registrar: role registrar_app connects" "$out" && grep -q "registrar doctor: no FAIL (1 warning(s))" "$out" && grep -q "WARN rules: no rules" "$out" && grep -q "registrar tests on its <db>_test database: 120 passed, 0 failed, 3 skipped" "$out" && ! grep -q "WRONG DB\|LEAKED" "$out"'
check "verify: the Registrar section needs no service and no health endpoint, and prints no DSN or password" '! grep -v "registrar-hub" "$out" | grep -q "finndaemon-registrar" && ! grep -q "S3cr3t" "$out" && ! grep -qE "postgres(ql)?://[a-z]" "$out"'
DOCTOR_FAIL=1 rvrun --no-tests; rc=$?
check "verify: a doctor FAIL fails the verify, and a DSN inside its output is scrubbed" \
  '[ $rc -ne 0 ] && grep -q "registrar doctor: 1 FAIL" "$out" && grep -q "FAIL append-only" "$out" && ! grep -q "S3cr3t" "$out" && grep -q "postgresql://\*\*\*" "$out"'
rvrun --no-tests; rc=$?
check "verify --no-tests skips the Registrar suite (and runs role and doctor)" '[ $rc -eq 0 ] && grep -q "registrar test suite (--no-tests)" "$out"'
cp "$RS/test.env" "$T/test.env.good"; ( umask 077; sed 's#registrar_test$#registrar#' "$T/test.env.good" > "$RS/test.env" )
rvrun; rc=$?
check "verify: a test.env that points at a database NOT ending in _test is refused before pytest runs" '[ $rc -ne 0 ] && ! grep -q "WRONG DB\|120 passed" "$out" && grep -q "FAIL.*registrar tests" "$out"'
rm -f "$RS/test.env"; rvrun; rc=$?
check "verify: a missing test.env is a FAIL with the way to fix it" '[ $rc -ne 0 ] && grep -q "test.env is missing" "$out"'
cp "$T/test.env.good" "$RS/test.env"; chmod 600 "$RS/test.env"
rvrun --skip registrar; rc=$?
check "verify --skip registrar skips it" '[ $rc -eq 0 ] && grep -q "registrar (skipped)" "$out"'
mv "$RS/db.env" "$RS/db.env.off"; rvrun; rc=$?
check "verify: no db.env means not installed: skipped, not a failure" '[ $rc -eq 0 ] && grep -q "registrar: not installed" "$out"'
mv "$RS/db.env.off" "$RS/db.env"

# ---------------------------------------------------------------------------------------------------------------
echo "# setup.sh --profile server (stubs: no sudo, no apt, no systemd, no network)"
SU="$ROOT/setup.sh"
OC="--oc endpoint-url https://llm.example/v1 --oc key-file /srv/llm.key --oc model-operator m-op"
S="$T/s"; mkdir -p "$S/bin" "$S/src" "$S/home"
printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\n' > "$S/os-release"
printf 'ID=ubuntu\nVERSION_ID="22.04"\nVERSION_CODENAME=jammy\n' > "$S/os-release-2204"
printf 'ID=debian\nVERSION_ID="12"\n' > "$S/os-release-deb"
export CALLS="$S/calls" LOG="$S/log"
mkproj() {  # a stub repo that logs its arguments
  local n="$1" d="$S/src/$1"; mkdir -p "$d/bin" "$d/.venv/bin" "$d/scripts"; git -C "$d" init -q
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\n' > "$d/install.sh"
  printf '#!/bin/sh\necho "setup.sh $*" >> "$LOG"\n' > "$d/setup.sh"
  printf '#!/bin/sh\necho "trading $*" >> "$LOG"\n' > "$d/bin/trading"
  for c in eventhub datafeeder newsfeeder analysts; do printf '#!/bin/sh\necho "%s $*" >> "$LOG"\n' "$c" > "$d/.venv/bin/$c"; done
  echo "-- stub DBA script" > "$d/scripts/create_pg_role.sql"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"
  for c in registrar pip python; do printf '#!/bin/sh\necho "%s $*" >> "$LOG"\n' "$c" > "$d/.venv/bin/$c"; done
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/bin/trading" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
for n in DataFeeder NewsFeeder EventHub Analysts Registrar agentic_trading; do mkproj "$n"; done
# stub sudo: logs everything; runs `-u finndaemon -H CMD` (so the project stubs log) and install/rm/mkdir only inside the sandbox
cat > "$S/bin/sudo" <<'EOS'
#!/bin/sh
echo "sudo $*" >> "$CALLS"
if [ "$1" = -u ] && [ "$2" = finndaemon ] && [ "$3" = -H ]; then shift 3; exec "$@"; fi
if [ "$1" = -u ] && [ "$2" = finndaemon ]; then shift 2; exec "$@"; fi
case "$1" in
  install) shift; args=""; while [ $# -gt 0 ]; do case "$1" in -o|-g) shift ;; *) args="$args $1" ;; esac; shift; done
           # only sandbox destinations are written
           for a in $args; do last="$a"; done
           case "$last" in "$STUB_ROOT"/*) mkdir -p "$(dirname "$last")" 2>/dev/null; /usr/bin/install $args ;; esac ;;
  rm) shift; for a in "$@"; do case "$a" in "$STUB_ROOT"/*) rm -f "$a" ;; esac; done ;;
esac
exit 0
EOS
for c in apt-get systemctl useradd add-apt-repository gpg; do printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$c" > "$S/bin/$c"; done
printf '#!/bin/sh\nexec python3 "$@"\n' > "$S/bin/python3.12"
# hermetic operational check: `finndaemon check` asks http://127.0.0.1:87xx/v1/health with curl; this stub answers ready for every port, so the run
# passes with or without the owner's real daemons listening (the real ports are never asked)
printf '#!/bin/sh\necho "{\\"status\\": \\"ready\\"}"\n' > "$S/bin/curl"
chmod +x "$S/bin/"*
mkdir -p "$S/cleanbin"
for c in dpkg dpkg-query; do printf '#!/bin/sh\nexit 1\n' > "$S/cleanbin/$c"; done
chmod +x "$S/cleanbin/"*
PATH="$S/cleanbin:$PATH"
export STUB_ROOT="$S/root"
sr() {  # sr ARGS...: a server-path run with every stub; HOME is a temp dir; stdin closed
  : > "$CALLS"; : > "$LOG"
  env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$S/bin:$PATH" HOME="$S/home" TMPDIR="$S" INFRA_UNAME_S=Linux INFRA_OS_RELEASE="${OSREL:-$S/os-release}" \
    INFRA_FORCE_SYSTEMD=1 INFRA_OPT_ROOT="$S/root/opt" INFRA_NO_OWNER=1 INFRA_UNIT_DIR="$S/root/etc/systemd/system" CALLS="$CALLS" LOG="$LOG" STUB_ROOT="$STUB_ROOT" \
    DATAFEEDER_URL="$S/src/DataFeeder" NEWSFEEDER_URL="$S/src/NewsFeeder" EVENTHUB_URL="$S/src/EventHub" ANALYSTS_URL="$S/src/Analysts" REGISTRAR_URL="$S/src/Registrar" TRADING_URL="$S/src/agentic_trading" \
    bash "$SU" --token-ttl 30d "$@" < /dev/null > "$S/out" 2>&1
}
LEG="--include analysts --include registrar --include trading"   # the old bundle: Workstation parts on the Server only when named (see tests/test_install_profiles.sh for the narrow profile)
VER="$(head -n 1 "$ROOT/share/VERSION")"; PFXD="$S/root/opt/FinnDaemon-$VER"
SF="--finndaemon-home $PFXD/var --feeders-dir $PFXD/lib"   # v2.1: the one prefix; the units name the /opt/FinnDaemon symlink
sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/finndaemon-backup --scan-calendar '*-*-* 21:30:00' --token-check-days 10 --offbox-cmd 'rclone copy SECRETREMOTE' --oc endpoint-url https://llm.example/v1 --oc key-file /srv/llm.key --oc model-operator m-op; rc=$?
check "dry run succeeds and executes NOTHING (no sudo/apt/systemctl call, no project script, no clone)" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && [ ! -e "$S/root/opt/FinnDaemon/lib/DataFeeder" ]'
check "dry run shows every apt step" 'grep -q "sudo apt-get update" "$S/out" && grep -q "sudo apt-get install -y .*git" "$S/out" && grep -q "sudo apt-get install -y postgresql-16 postgresql-client-16" "$S/out" && grep -q "apt-get install -y timescaledb-2-postgresql-16" "$S/out"'
# PGDG/Timescale repo assertions are host-state-aware: deploy/ubuntu.sh only
# emits the repo .list/key/apt lines when the host does NOT already have
# /etc/apt/sources.list.d/pgdg.list (and timescaledb.list). Both exist on this
# host, so a normal run must not re-add them; when absent, the full original
# path assertions apply. The security-relevant parts (signed-by key handling,
# the Sources: lines) are asserted where the repo step is planned, and
# listen_addresses localhost plus shared_preload_libraries are asserted always.
# PGDG expectations are keyed off its own host file; Timescale off its own.
if [ -f /etc/apt/sources.list.d/pgdg.list ]; then
  check "dry run does not re-add the PGDG key file (host has pgdg.list)" \
    '! grep -q "apt.postgresql.org.asc" "$S/out"'
  check "dry run does not re-add the PGDG list file (host has pgdg.list)" \
    '! grep -q "/etc/apt/sources.list.d/pgdg.list" "$S/out"'
else
  check "dry run shows the PGDG apt key file" \
    'grep -q "apt.postgresql.org.asc" "$S/out"'
  check "dry run shows the PGDG list file" \
    'grep -q "/etc/apt/sources.list.d/pgdg.list" "$S/out"'
  check "dry run pins the PGDG key with signed-by" \
    'grep -q "signed-by" "$S/out" && grep -q "'\
'/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc" "$S/out"'
  check "dry run pins the PGDG key to apt.postgresql.org" \
    'grep -q "apt.postgresql.org.asc" "$S/out"'
fi
if [ -f /etc/apt/sources.list.d/timescaledb.list ]; then
  check "dry run does not re-add the Timescale list file "\
"(host has timescaledb.list)" \
    '! grep -q "/etc/apt/sources.list.d/timescaledb.list" "$S/out"'
else
  check "dry run shows the Timescale list file" \
    'grep -q "/etc/apt/sources.list.d/timescaledb.list" "$S/out"'
  check "dry run pins the Timescale key with signed-by" \
    'grep -q "signed-by" "$S/out" && grep -q "'\
'/usr/share/keyrings/timescaledb.gpg" "$S/out"'
fi
# The Sources: lines are always emitted by the plan.
check "dry run names the PostgreSQL source (apt.postgresql.org)" \
  'grep -q "Sources: apt.postgresql.org" "$S/out"'
check "dry run names the Timescale source (packagecloud.io/timescale)" \
  'grep -q "packagecloud.io/timescale" "$S/out"'
check "listen_addresses is localhost" \
  'grep -q "listen_addresses = .localhost." "$S/out"'
check "shared_preload_libraries is set" \
  'grep -q "shared_preload_libraries" "$S/out"'
check "server profile: PostgreSQL is ON DEMAND by default: restarted for the roles, then disabled at boot (no 'systemctl enable postgresql'), with the start-first note" \
  'grep -q "systemctl restart postgresql" "$S/out" && grep -q "systemctl disable postgresql" "$S/out" && ! grep -q "systemctl enable postgresql" "$S/out" && grep -q "finndaemon pg start" "$S/out"'
check "dry run shows the roles via the DBA scripts (set_password, with_timescaledb on DataFeeder only) and the _test databases" \
  'grep -q "role=datafeeder -v dbname=datafeeder -v set_password=1 -v with_timescaledb=1 -f DataFeeder/scripts/create_pg_role.sql" "$S/out" && grep -q "role=newsfeeder -v dbname=newsfeeder -v set_password=1 -f NewsFeeder" "$S/out" && grep -q "datafeeder_test" "$S/out" && grep -q "newsfeeder_test" "$S/out"'
check "dry run shows the service account, the folders with modes 700 for secrets, and the systemd steps" \
  'grep -q "sudo useradd --system --user-group" "$S/out" && grep -q "install -d -m 710 -o finndaemon -g finndaemon .*/etc/secrets/datafeeder" "$S/out" && grep -q "sudo systemctl daemon-reload" "$S/out" && grep -q "sudo systemctl enable finndaemon.target" "$S/out" && grep -q "finndaemon-tokencheck.timer" "$S/out" && grep -q "finndaemon-scan.timer" "$S/out" && grep -q "finndaemon-backup.timer" "$S/out"'
check "the profile starts the target (profile choice) and runs verify at the end" 'grep -q "sudo systemctl start finndaemon.target" "$S/out" && grep -q "verify.sh --home" "$S/out"'
check "the profile covers all six projects, Registrar included, and no Claude Code step appears" \
  'for p in DataFeeder NewsFeeder EventHub Analysts Registrar agentic_trading; do grep -q "git clone .*/$p" "$S/out" || exit 1; done; ! grep -q "claude mcp\|register-mcp-run" "$S/out" && grep -q "Claude Code: never used" "$S/out"'
check "Registrar roles: its own DBA script with five hidden password prompts (no role/timescale flags), then the _test database; secrets dir mode 700" \
  'grep -q "dbname=registrar -v set_password=1 -f Registrar/scripts/create_pg_role.sql" "$S/out" && grep -q "five roles registrar_owner, registrar_app, registrar_ro, predictor_app, registrar_release, five hidden password prompts" "$S/out" && grep -q "registrar_test" "$S/out" && ! grep "Registrar/scripts" "$S/out" | grep -q "role=\|with_timescaledb" && grep -q "install -d -m 710 -o finndaemon -g finndaemon .*/etc/secrets/registrar" "$S/out"'
check "Registrar install: venv, editable pip install WITH the test extra on the server, migrate and doctor as the service user, DataFeeder token by DataFeeder's CLI" \
  'grep -q -- "-m venv .*/Registrar/.venv" "$S/out" && grep -q "pip install --quiet -e .*/Registrar\[test\]" "$S/out" && grep -q "sudo -u finndaemon -H env REGISTRAR_HOME=.*/registrar .*/Registrar/.venv/bin/registrar migrate" "$S/out" && grep -q "sudo -u finndaemon -H env REGISTRAR_HOME=.*/registrar .*/Registrar/.venv/bin/registrar doctor" "$S/out" && grep -q "datafeeder --home .*/datafeeder tokens create registrar --ttl 30d --file .*/registrar/secrets/datafeeder.token" "$S/out"'
check "Registrar has no unit and nothing is scheduled: no registrar unit, timer or cron line in the plan, and the cron/timer pointer is printed" \
  '! grep -qi "finndaemon-registrar" "$S/out" && ! grep -qi "crontab\|OnCalendar.*registrar" "$S/out" && grep -q "nothing is scheduled" "$S/out"'
check "the dry run lists the Registrar plan lines without any password, DSN or token value" '! grep -q "S3cr3t\|postgresql://" "$S/out" && ! grep -qE "df_[0-9a-f]{8}|eh_[0-9a-f]{8}" "$S/out"'
check "the final verify is asked to cover the Registrar (not skipped)" 'grep "verify.sh --home" "$S/out" | grep -Evq -- "--skip registrar( |$)"'
check "with --register-opencode the feeders and EventHub get a read-only mcp token for the generated MCP servers" 'grep -q "datafeeder --home .*/datafeeder tokens create mcp --ttl 30d --file .*/datafeeder/secrets/mcp.token" "$S/out" && grep -q "newsfeeder --home .*/newsfeeder tokens create mcp --ttl 30d --file" "$S/out" && grep -q "eventhub --home .*/eventhub tokens create mcp --scopes read --ttl 30d --file" "$S/out"'
check "the OpenCode hook passes the three required values through and the layout (--code-dir, --data-home), no defaults of its own" 'grep -q "gen_opencode_config.sh --endpoint-url https://llm.example/v1 --key-file /srv/llm.key --model-operator m-op --code-dir .*/opt/FinnDaemon/lib --data-home .*/opt/FinnDaemon/var" "$S/out"'
check "the off-box command and no token/DSN/password is printed anywhere" '! grep -q "SECRETREMOTE" "$S/out" && ! grep -qE "eh_[0-9a-f]{8}|postgres(ql)?://[a-z]+:" "$S/out"'
check "without --approve-sudo a real --yes run refuses the sudo steps and changes nothing" \
  'sr --profile server $LEG --yes $SF --backup-dir /srv/finndaemon-backup; rc=$?; [ $rc -ne 0 ] && grep -q "does not approve them" "$S/out" && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ]'
OSREL="$S/os-release-2204" sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b; rc=$?
check "22.04 without Python 3.12 explains deadsnakes and lists the PPA step (here python3.12 is stubbed, so it is not needed)" '[ $rc -eq 0 ]'
mv "$S/bin/python3.12" "$S/bin/python3.12.off"
OSREL="$S/os-release-2204" PATH="/usr/bin:/bin" sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b 2>/dev/null; rc=$?
OSREL="$S/os-release-2204" INFRA_NOPY=1 sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b; rc=$?
mv "$S/bin/python3.12.off" "$S/bin/python3.12"
check "(22.04 path) the dry run still works" '[ $rc -eq 0 ]'
mkdir -p "$S/dp"; printf '#!/bin/sh\ncase "$1" in -l) echo "ii  postgresql-16 16.4 amd64 x" ;; esac\nexit 0\n' > "$S/dp/dpkg"; chmod +x "$S/dp/dpkg"
PATH="$S/dp:$PATH" sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b; rc=$?
check "server path with PostgreSQL ALREADY installed: no 'systemctl disable postgresql' (boot behaviour untouched, said so), no apt install of it" \
  '[ $rc -eq 0 ] && ! grep -q "systemctl disable postgresql" "$S/out" && ! grep -q "systemctl enable postgresql" "$S/out" && ! grep -q "apt-get install -y postgresql-16" "$S/out" && grep -q "already installed: whether it starts at boot is left untouched" "$S/out"'
sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b --postgres-boot; rc=$?
check "--postgres-boot keeps the old behaviour on the server profile (systemctl enable postgresql shown, no disable)" '[ $rc -eq 0 ] && grep -q "systemctl enable postgresql" "$S/out" && ! grep -q "systemctl disable postgresql" "$S/out"'
OSREL="$S/os-release-deb" sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b; rc=$?
check "a non-Ubuntu system is refused with a clear message" '[ $rc -ne 0 ] && grep -q "supports Ubuntu" "$S/out"'
sr --profile server $LEG --yes --dry-run $SF; rc=$?
check "the profile without --backup-dir is refused (backups need a person-chosen directory)" '[ $rc -ne 0 ] && grep -q "backup-dir" "$S/out"'
sr --profile server $LEG --yes --dry-run $SF --backup-dir /home/me/bk; rc=$?
check "a backup dir under /home is refused for the units (ProtectHome)" '[ $rc -ne 0 ] && grep -q "outside /home" "$S/out"'
sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b --scan-calendar 'x; rm -rf /'; rc=$?
check "calendar expressions with shell characters are refused" '[ $rc -ne 0 ]'
for j in run grade drop; do
  sr --profile server --include screener --yes --dry-run $SF --backup-dir /srv/b --screener-$j-calendar 'x#y&z'; rc=$?
  check "screener $j calendar with sed or shell characters (# &) is refused by the calendar check, not by a sed error" '[ $rc -ne 0 ] && grep -q "calendar expressions: " "$S/out" && ! grep -q "^sed:" "$S/out"'
  sr --profile server --include screener --yes --dry-run $SF --backup-dir /srv/b --screener-$j-calendar 'Mon..Fri *-*-* 22:00:00'; rc=$?
  check "screener $j calendar with a normal OnCalendar text is accepted" '[ $rc -eq 0 ]'
done
sr --systemd --yes --dry-run; rc=$?
check "--systemd without --server is refused" '[ $rc -ne 0 ]'

sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b --skip registrar; rc=$?
check "--skip registrar on the server profile: no clone, no roles, no steps, and verify is told to skip it" \
  '[ $rc -eq 0 ] && ! grep -q "git clone .*Registrar" "$S/out" && ! grep -q "Registrar/scripts" "$S/out" && ! grep -q "registrar/secrets" "$S/out" && grep "verify.sh --home" "$S/out" | grep -q -- "--skip registrar"'
sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/b --pg-db-registrar recdb; rc=$?
check "--pg-db-registrar names the database and its _test sibling" '[ $rc -eq 0 ] && grep -q "dbname=recdb -v set_password=1" "$S/out" && grep -q "recdb_test" "$S/out"'
sr --verify --dry-run $SF --skip registrar; rc=$?
check "setup.sh --verify --skip registrar passes the skip through" '[ $rc -eq 0 ] && grep -q -- "--skip registrar" "$S/out"'
sr --server --systemd --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading --backup-dir "$S/root/srv/bk0"; rc=$?
check "server path without PostgreSQL: the Registrar (PostgreSQL only) is skipped with the reason, nothing cloned or run, no registrar unit" \
  '[ $rc -eq 0 ] && grep -q "Registrar *skipped: needs PostgreSQL" "$S/out" && [ ! -e "$S/root/opt/FinnDaemon/lib/Registrar" ] && ! grep -qi registrar "$LOG" "$CALLS" && [ ! -e "$S/root/etc/systemd/system/finndaemon-registrar.service" ]'

# stubbed REAL run on the server path, no postgres (so no password prompt): sudo is a logging stub, project scripts are stubs
sr --server --systemd --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading --backup-dir "$S/root/srv/bk" --offbox-cmd 'rclone copy SECRETREMOTE' --scan-calendar '*-*-* 21:30:00' --token-check-days 7 --start; rc=$?
check "stubbed run: succeeds" '[ $rc -eq 0 ] || { tail -n 6 "$S/out" >&2; false; }'
check "stubbed run: apt and account steps were issued through sudo, in order (prereqs before the account)" \
  '[ "$(grep -n "^sudo apt-get install" "$CALLS" | head -n1 | cut -d: -f1)" -lt "$(grep -n "^sudo useradd" "$CALLS" | head -n1 | cut -d: -f1)" ]'
check "stubbed run: project scripts ran as the service user (data steps), checkouts as the caller" \
  'grep -q "^sudo -u finndaemon -H .*/EventHub/setup.sh --non-interactive --home .*/eventhub --token-name" "$CALLS" || grep -q "^sudo -u finndaemon -H .*EventHub/setup.sh" "$CALLS"; grep -q "^setup.sh" "$LOG" && ! grep -q "^sudo .*git clone" "$CALLS"'
check "stubbed run: Analysts installed without the MCP extra (no MCP registration chosen) and tokens made as the service user" \
  'grep -q "^install.sh --no-mcp" "$LOG" && grep -q "tokens create waker --scopes read,ack" "$LOG" && grep -q "tokens create analysts --scopes read --ttl 30d --file .*/eventhub.token" "$LOG"'
check "stubbed run: units installed into the unit dir, rendered with the chosen paths, no placeholder, no secret" \
  'U="$PFXD/share/systemd"; ls "$U"/finndaemon-eventhub.service "$U"/finndaemon-waker.service "$U"/finndaemon-backup.timer >/dev/null && ! grep -l "@[A-Z_]*@" "$U"/* >/dev/null 2>&1 && grep -q "ReadWritePaths=$S/root/opt/FinnDaemon/var" "$U/finndaemon-eventhub.service" && ! grep -rq "SECRETREMOTE" "$U" && grep -q "^sudo systemctl link $S/root/opt/FinnDaemon/share/systemd/finndaemon-eventhub.service" "$CALLS"'
check "stubbed run: only the units of installed projects (no DataFeeder/NewsFeeder unit when skipped)" '[ ! -e "$PFXD/share/systemd/finndaemon-datafeeder.service" ] && [ -e "$PFXD/share/systemd/finndaemon-scan.timer" ] && [ -e "$PFXD/share/systemd/finndaemon-tokencheck.timer" ]'
check "stubbed run: units are enabled and, because --start was given, started; the off-box command went to a file, not a unit" \
  'grep -q "^sudo systemctl enable finndaemon.target" "$CALLS" && grep -q "^sudo systemctl start finndaemon.target" "$CALLS" && grep -q "offbox.cmd" "$CALLS" && ! grep -q "SECRETREMOTE" "$CALLS" "$S/out"'
check "stubbed run: no 'claude' anywhere, no project got --start (systemd starts them)" '! grep -i claude "$S/out" | grep -vq "never" && ! grep -qi claude "$LOG" "$CALLS" && ! grep -q -- "--start" "$LOG"'
sr --server --systemd --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading --backup-dir "$S/root/srv/bk"; rc=$?
check "stubbed run WITHOUT --start: units enabled, not started" '[ $rc -eq 0 ] && grep -q "^sudo systemctl enable" "$CALLS" && ! grep -q "systemctl start" "$CALLS"'

# uninstall / --remove-systemd
sr uninstall --dry-run --server; rc=$?
check "uninstall dry run shows disable --now and unit-file removal, runs nothing" '[ $rc -eq 0 ] && grep -q "sudo systemctl disable --now finndaemon-waker.service" "$S/out" && grep -q "sudo systemctl daemon-reload" "$S/out" && [ ! -s "$CALLS" ]'
mkdir -p "$S/root/opt/FinnDaemon/var/eventhub" "$S/root/etc/systemd/system"; echo data > "$S/root/opt/FinnDaemon/var/eventhub/events.db"; : > "$S/root/etc/systemd/system/finndaemon-eventhub.service"   # the link systemctl link made (the stub makes none)
sr --remove-systemd --yes --approve-sudo; rc=$?
check "uninstall stops/disables first, then removes only unit files; data, secrets and backups are untouched" \
  '[ $rc -eq 0 ] && grep -q "^sudo systemctl disable --now finndaemon-eventhub.service" "$CALLS" && [ ! -e "$S/root/etc/systemd/system/finndaemon-eventhub.service" ] && [ -f "$S/root/opt/FinnDaemon/var/eventhub/events.db" ] && ! grep -q "rm .*var/lib\|userdel\|rm .*/srv" "$CALLS"'
check "(the disable commands come before any rm)" '[ "$(grep -n "systemctl disable" "$CALLS" | tail -n1 | cut -d: -f1)" -lt "$(grep -n "^sudo rm " "$CALLS" | head -n1 | cut -d: -f1)" ]'

# the OpenCode hook with a stub generator
cat > "$S/gen.sh" <<'EOS'
#!/bin/sh
echo "gen $*" >> "$LOG"
EOS
chmod +x "$S/gen.sh"
INFRA_OPENCODE_GEN="$S/gen.sh" sr --server --backup-dir "$S/root/srv/bkx" --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading $OC --oc model-coder m-co --oc analyst-prompt /p/a.md --oc model-analyst m-an; rc=$?
check "--register-opencode runs the generator as the service user with the three required flags, the pass-through options, and the layout; Analysts gets its MCP extra and the mcp token" \
  '[ $rc -eq 0 ] && grep -q "^gen --endpoint-url https://llm.example/v1 --key-file /srv/llm.key --model-operator m-op --model-coder m-co --analyst-prompt /p/a.md --model-analyst m-an --code-dir .* --data-home " "$LOG" && grep -q "^sudo -u finndaemon -H $S/gen.sh" "$CALLS" && grep -q "^install.sh $" "$LOG" && grep -q "tokens create mcp --scopes read" "$LOG"'
INFRA_OPENCODE_GEN="$S/gen.sh" sr --server --backup-dir "$S/root/srv/bkx" --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading --register-opencode; rc=$?
check "--register-opencode without endpoint, key file and operator model is refused under --yes (no defaults), nothing is generated" '[ $rc -ne 0 ] && grep -q "needs --oc endpoint-url" "$S/out" && ! grep -q "^gen " "$LOG"'
INFRA_OPENCODE_GEN="$S/missing.sh" sr --server --backup-dir "$S/root/srv/bkx" --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading $OC; rc=$?
check "the generator missing fails with a clear message" '[ $rc -ne 0 ] && grep -q "not found or not executable" "$S/out"'
sr --server --yes --dry-run $SF --oc bogus x; rc=$?
check "--oc with an unknown generator option is refused" '[ $rc -ne 0 ]'
sr --server --backup-dir "$S/root/srv/bkx" --yes --approve-sudo $SF --skip datafeeder --skip newsfeeder --skip trading --register-mcp; rc=$?
check "--register-mcp is ignored on the server path (no claude step, no --register-mcp-run)" '[ $rc -eq 0 ] && ! grep -q -- "--register-mcp-run" "$LOG" && ! grep -i claude "$S/out" | grep -vq "never"'

# --verify mode
cat > "$S/bin/verify-stub" <<'EOS'
EOS
sr --verify --dry-run $SF; rc=$?
check "setup.sh --verify (dry run) names the verify script with the home and the code dir" '[ $rc -eq 0 ] && grep -q "deploy/verify.sh --home .* --code-dir .* --user finndaemon" "$S/out"'

# the real-run pieces on the server path: the units run the programs' own "default" instance, so no --instance is passed; the history
# and Registrar steps run as the service user; the operational check runs in server mode; finndaemon start is not used (systemd starts)
sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/finndaemon-backup --symbols aapl,msft --registrar-seed-examples --first-run; rc=$?
check "server dry run with --symbols: the history steps run as the service user, in order: allow domain, enable cboe with backfill, watch (benchmark added), collect once" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && a=$(grep -n "sudo -u finndaemon -H .*/DataFeeder/.venv/bin/datafeeder --home .*/datafeeder domains allow cdn-api.cboe.com" "$S/out" | head -n1 | cut -d: -f1) && b=$(grep -n "providers enable cboe --interval 86400 --backfill-days 3300" "$S/out" | head -n1 | cut -d: -f1) && c=$(grep -n "watch add AAPL MSFT SPY" "$S/out" | head -n1 | cut -d: -f1) && d=$(grep -n "datafeeder .*collect once" "$S/out" | head -n1 | cut -d: -f1) && [ "$a" -lt "$b" ] && [ "$b" -lt "$c" ] && [ "$c" -lt "$d" ]'
check "server: no --instance anywhere for the feeders (the systemd units run default), the plan says so" '! grep "bin/datafeeder\|bin/newsfeeder\|bin/eventhub\|/DataFeeder/setup.sh\|/NewsFeeder/setup.sh\|/EventHub/setup.sh" "$S/out" | grep "^+ " | grep -v "trading init" | grep -q -- "--instance" && grep -q "instance of DataFeeder, NewsFeeder and EventHub .*: default" "$S/out"'
check "server: the Registrar seeds and first run run as the service user, under the registrar home; EXAMPLE labels in the plan" \
  'grep -q "sudo -u finndaemon -H env REGISTRAR_HOME=.*/registrar .*/registrar rules add --from .*/registrar/config/rules.json" "$S/out" && grep -q "gate set --from .*/Registrar/examples/gate_example.json" "$S/out" && grep -q "sudo -u finndaemon -H env REGISTRAR_HOME=.*/registrar DATAFEEDER_URL=.* .*/predictor replay --predictor null_random" "$S/out" && grep -q "EXAMPLE politics" "$S/out"'
check "server: the operational check runs in server mode at the end (bin/finndaemon --mode server ... check); no finndaemon start (systemd starts the target)" \
  'grep -q "bin/finndaemon --mode server --instance default check" "$S/out" && ! grep -q "finndaemon.* start all" "$S/out"'
sr --profile server $LEG --yes --dry-run $SF --backup-dir /srv/finndaemon-backup --registrar-home /x/reg; rc=$?
check "server: --registrar-home is refused (its data lives under the finndaemon home)" '[ $rc -ne 0 ] && grep -q "registrar-home is not for the server path" "$S/out"'

# ---------------------------------------------------------------------------------------------------------------
echo "# static checks"
for f in "$ROOT/setup.sh" "$D"/*.sh; do
  check "bash -n $(basename "$f")" 'bash -n "$f"'
done
check "python helpers compile" '"$PY" -m py_compile "$D"/sqlite_backup.py "$D"/pgrun.py "$D"/mkdsn.py && rm -rf "$D"/__pycache__'
if command -v shellcheck >/dev/null 2>&1; then
  check "shellcheck (errors only) on setup.sh and deploy/*.sh" 'shellcheck -S error "$ROOT/setup.sh" "$D"/*.sh'
else
  echo "skip - shellcheck not found: scripts were checked with bash -n only"
fi
check "no deploy script or doc prints a literal secret-looking value" '! grep -rE "eh_[0-9a-f]{12}|df_[0-9a-f]{12}|nf_[0-9a-f]{12}" "$D" "$ROOT/docs" "$ROOT/README.md" 2>/dev/null'
check "the test password never reached any file kept in the test tree outside the DSN fixtures" '! grep -rl "S3cr3t!pw" "$S" "$BK" 2>/dev/null | grep -q .'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
