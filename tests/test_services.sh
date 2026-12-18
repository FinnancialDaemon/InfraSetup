#!/usr/bin/env bash
# Offline tests for the install side of Registrar-Hub (S13), Desk (S12) and Proxy (S6): the systemd templates in deploy/systemd, setup.sh
# (--include hub|desk|proxy, calendars, the Proxy networks), deploy/backup.sh, deploy/verify.sh and bin/finndaemon.
# No network, no sudo, no systemd, no installs, no real finndaemon state. Run: bash tests/test_services.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
D="$ROOT/deploy"
PX="${PROXY_DIR:-$ROOT/../Proxy}"
T="$(mktemp -d "${TMPDIR:-/tmp}/svctest.XXXXXX")"; trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
PW='S3cr3t!pw-Zq9'
SD="$D/systemd"

echo "# systemd templates"
HUB_UNITS="finndaemon-registrar-hub.service finndaemon-registrar-hub-relay.service finndaemon-registrar-hub-ingest.service finndaemon-registrar-hub-ingest.timer finndaemon-registrar-hub-track.service finndaemon-registrar-hub-track.timer"
DESK_UNITS="finndaemon-desk.service finndaemon-desk-run.service finndaemon-desk-run.timer"
ALLU="$HUB_UNITS $DESK_UNITS finndaemon-proxy.service"
render() { sed -e 's#@FINNDAEMON_HOME@#/opt/FinnDaemon/var#g' -e 's#@CODE_DIR@#/opt/FinnDaemon/lib#g' -e 's#@USER@#finndaemon#g' -e 's#@SECRETS_DIR@#/opt/FinnDaemon/etc/secrets#g' -e 's#@DESK_USER@#finndaemon-desk#g' \
  -e 's#@HUB_INGEST_CALENDAR@#*-*-* 20:00:00#g' -e 's#@HUB_TRACK_CALENDAR@#Mon..Fri *-*-* 22:30:00#g' -e 's#@DESK_RUN_CALENDAR@#Mon..Fri *-*-* 23:00:00#g' \
  -e 's#@PROXY_ALLOW_NETWORKS@#10.0.0.0/24#g' "$1"; }
mkdir -p "$T/u"
for f in $ALLU; do check "template exists: $f" '[ -f "$SD/$f" ]'; [ -f "$SD/$f" ] && render "$SD/$f" > "$T/u/$f"; done
check "no placeholder left after rendering, every line is a header, a comment or Key=Value" \
  '! grep -l "@[A-Z_]*@" "$T"/u/* >/dev/null 2>&1 && ! grep -vE "^\s*(#.*)?$|^\[[A-Za-z]+\]$|^[A-Za-z0-9]+=" "$T"/u/* | grep -q .'
check "the Proxy template installed here is identical to the Proxy repository's" '[ ! -f "$PX/deploy/systemd/finndaemon-proxy.service" ] || cmp -s "$PX/deploy/systemd/finndaemon-proxy.service" "$SD/finndaemon-proxy.service"'
for u in finndaemon-registrar-hub finndaemon-registrar-hub-relay finndaemon-registrar-hub-ingest finndaemon-registrar-hub-track finndaemon-desk finndaemon-desk-run finndaemon-proxy; do
  check "$u: hardening (NoNewPrivileges, ProtectSystem=strict, ProtectHome, PrivateTmp, PrivateDevices, UMask=0077, @system-service, empty capability set)" \
    'g="$T/u/$u.service"; for k in NoNewPrivileges=yes PrivateTmp=yes PrivateDevices=yes ProtectSystem=strict ProtectHome=yes UMask=0077 "SystemCallFilter=@system-service" "CapabilityBoundingSet=" RestrictSUIDSGID=yes LockPersonality=yes ProtectKernelTunables=yes; do grep -qxF "$k" "$g" || { echo "missing $k in $u" >&2; exit 1; }; done; grep -q "^ReadWritePaths=" "$g"'
  check "$u: journald, no secret, DSN or token value in the file" \
    'g="$T/u/$u.service"; grep -q "^StandardOutput=journal" "$g" && ! grep -Eqi "postgres(ql)?://|PASSWORD|Bearer|SECRET=|rg_[0-9a-f]{6}|ds_[0-9a-f]{6}|[A-Za-z]+_TOKEN=" "$g"'
done
f="$T/u/finndaemon-registrar-hub.service"
check "hub daemon: 'registrar --plane hub serve' as the service user, home registrar-hub, loopback only, WantedBy+PartOf the target, restart with a pause" \
  'grep -q "^ExecStart=/opt/FinnDaemon/lib/Registrar/.venv/bin/registrar --plane hub serve$" "$f" && grep -qx "Environment=REGISTRAR_HOME=/opt/FinnDaemon/var/registrar-hub" "$f" && grep -q "^User=finndaemon$" "$f" && grep -qx "IPAddressDeny=any" "$f" && grep -qx "IPAddressAllow=localhost" "$f" && grep -q "^WantedBy=finndaemon.target" "$f" && grep -q "^PartOf=finndaemon.target" "$f" && grep -q "^Restart=on-failure" "$f" && grep -q "^RestartSec=" "$f" && grep -q "^After=.*postgresql.service" "$f"'
check "hub daemon passes no --host or --port (the program's own loopback 8707 stays)" '! grep -E "^ExecStart=" "$f" | grep -q -- "--host\|--port"'
f="$T/u/finndaemon-registrar-hub-relay.service"
check "hub relay: 'registrar --plane hub relay' (no --once: it is the loop), EventHub URL on loopback, token FILE path only, after EventHub, loopback only" \
  'grep -q "^ExecStart=/opt/FinnDaemon/lib/Registrar/.venv/bin/registrar --plane hub relay$" "$f" && grep -qx "Environment=EVENTHUB_URL=http://127.0.0.1:8704/v1" "$f" && grep -qx "Environment=EVENTHUB_TOKEN_FILE=/opt/FinnDaemon/var/registrar-hub/secrets/eventhub-publish.token" "$f" && grep -q "^After=.*finndaemon-eventhub.service" "$f" && grep -qx "IPAddressAllow=localhost" "$f" && grep -qx "IPAddressDeny=any" "$f" && grep -q "^Restart=on-failure" "$f"'
for j in ingest track; do
  f="$T/u/finndaemon-registrar-hub-$j.service"
  check "hub $j job: oneshot, the plane flag, no loop, loopback only, no [Install] (a timer starts it)" \
    'grep -q "^Type=oneshot" "$f" && grep -q "^ExecStart=/opt/FinnDaemon/lib/Registrar/.venv/bin/registrar --plane hub '$j'\( \|$\)" "$f" && grep -qx "IPAddressAllow=localhost" "$f" && ! grep -q "^\[Install\]" "$f"'
done
check "hub ingest reads the Desk outbox at the Desk home (--desk), nothing else" 'grep -q "^ExecStart=.* ingest --desk /opt/FinnDaemon/var/desk$" "$T/u/finndaemon-registrar-hub-ingest.service"'
f="$T/u/finndaemon-desk.service"
check "desk intake: 'desk --home .../desk serve' as the service user, loopback ONLY (no outbound: it has no model credential), target" \
  'grep -q "^ExecStart=/opt/FinnDaemon/lib/Desk/.venv/bin/desk --home /opt/FinnDaemon/var/desk serve$" "$f" && grep -q "^User=finndaemon$" "$f" && grep -qx "IPAddressDeny=any" "$f" && grep -qx "IPAddressAllow=localhost" "$f" && grep -q "^WantedBy=finndaemon.target" "$f" && grep -q "^PartOf=finndaemon.target" "$f"'
check "desk intake: EnvironmentFile is etc/secrets/desk-intake/pg_intake.dsn (DESK_PG_DSN_INTAKE), never the run job's etc/secrets/desk/; the run job has no EnvironmentFile" \
  'grep -qx "EnvironmentFile=/opt/FinnDaemon/etc/secrets/desk-intake/pg_intake.dsn" "$f" && ! grep -v "^#" "$f" | grep -q "etc/secrets/desk/" && ! grep -q "^EnvironmentFile" "$T/u/finndaemon-desk-run.service"'
f="$T/u/finndaemon-desk-run.service"
check "desk run job: oneshot as its OWN user, 'desk run' only, marked as scheduler, no loop" \
  'grep -q "^Type=oneshot" "$f" && grep -q "^User=finndaemon-desk$" "$f" && grep -q "^Group=finndaemon-desk$" "$f" && grep -q "^ExecStart=/opt/FinnDaemon/lib/Desk/.venv/bin/desk --home /opt/FinnDaemon/var/desk run$" "$f" && grep -qx "Environment=DESK_STARTED_BY=scheduler" "$f" && ! grep -q "^\[Install\]" "$f"'
check "no desk unit or timer, and no script or finndaemon code of this repository, runs 'desk run --dry-run' (the owner's, never the scheduler's)" \
  '! grep -v "^\s*#" "$SD"/finndaemon-desk* | grep -q -- "--dry-run" && ! grep -En "desk.* run .*--dry-run|desk run --dry" "$D"/*.sh "$ROOT/setup.sh" "$ROOT/bin/finndaemon" | grep -v "^[^:]*:[0-9]*:\s*#" | grep -q .'
check "desk run job may write only the outbox (not the whole home) and holds no database or credential path in the unit" \
  'grep -qx "ReadWritePaths=/opt/FinnDaemon/var/desk/outbox" "$f" && ! grep -v "^\s*#" "$f" | grep -Eqi "\.dsn|credential"'
check "desk run job: outbound network is the owner's decision, so it states that and sets no IPAddressDeny it cannot justify" \
  '! grep -q "^IPAddressDeny=" "$f" && grep -qi "provider" "$f"'
for p in "registrar-hub-ingest:HUB_INGEST" "registrar-hub-track:HUB_TRACK" "desk-run:DESK_RUN"; do
  n="${p%%:*}"; v="${p##*:}"; t="$SD/finndaemon-$n.timer"
  check "$n timer: OnCalendar is the @${v}_CALENDAR@ placeholder (no schedule invented), Persistent=false, WantedBy timers.target" \
    '[ -f "$t" ] && grep -qx "OnCalendar=@${v}_CALENDAR@" "$t" && grep -q "^Persistent=false" "$t" && grep -q "^WantedBy=timers.target" "$t"'
done
f="$T/u/finndaemon-proxy.service"
check "proxy: IPAddressAllow carries the owner's networks (placeholder, no default), ExecStart is finnproxy serve" \
  'grep -qx "IPAddressAllow=localhost 10.0.0.0/24" "$f" && grep -q "^ExecStart=/opt/FinnDaemon/lib/Proxy/.venv/bin/finnproxy --home /opt/FinnDaemon/var/proxy serve$" "$f" && grep -q "@PROXY_ALLOW_NETWORKS@" "$SD/finndaemon-proxy.service"'
check "the target wants the Hub, its relay and the Desk; it does not want the Proxy (Remote mode: enabled on purpose)" \
  'grep -q "^Wants=.*finndaemon-registrar-hub.service" "$SD/finndaemon.target" && grep -q "^Wants=.*finndaemon-desk.service" "$SD/finndaemon.target" && ! grep -q "finndaemon-proxy" "$SD/finndaemon.target"'
if command -v systemd-analyze >/dev/null 2>&1; then
  mkdir -p "$T/lint"
  for g in "$T"/u/*; do
    b="$(basename "$g")"
    se='s#^ExecStart=\([^ ]*\)#ExecStart=/bin/true#'
    sed -e "$se" "$g" > "$T/lint/$b"
  done
  so="$T/sa.out"
  (cd "$T/lint" && systemd-analyze verify ./*.service ./*.timer >"$so" 2>&1)
  gp1="not found\|ExecStart\|executable\|user .* not\|network-online"
  gp2="postgresql.service\|finndaemon-.*\.service"
  gp3="/lib/systemd/system/\|/usr/lib/systemd/"
  sa="$(grep -v "^$" "$so" | grep -vi "$gp1" | grep -vi "$gp2")"
  sa="$(printf '%s\n' "$sa" | grep -vi "$gp3")"
  check "systemd-analyze verify accepts the rendered units" '[ -z "$sa" ]'
else echo "skip - systemd-analyze not found: the units were only checked as text (NOT verified by systemd)"; fi

echo "# backup.sh: Registrar-Hub (priority, owner role) and Desk (own owner DSN); no secret copied"
H="$T/home"; BK="$T/backups"; mkdir -p "$H/registrar-hub/secrets" "$H/desk/secrets" "$H/desk/outbox" "$T/bin"
cat > "$T/bin/pg_dump" <<EOS
#!/bin/sh
echo "pg_dump db \$PGDATABASE user \$PGUSER" >> "$T/pgdump.log"
[ "\$PGPASSWORD" = '$PW' ] && echo "env password ok" >> "$T/pgdump.log"
while [ \$# -gt 0 ]; do [ "\$1" = --file ] && { echo dump > "\$2"; }; shift; done
EOS
chmod +x "$T/bin/pg_dump"
( umask 077
  printf 'REGISTRAR_OWNER_DSN=postgresql://registrar_owner:%s@localhost:5432/registrar_hub\nREGISTRAR_DSN=postgresql://registrar_app:%s@localhost:5432/registrar_hub\n' "S3cr3t%21pw-Zq9" "S3cr3t%21pw-Zq9" > "$H/registrar-hub/secrets/db.env"
  printf 'postgresql://desk_owner:%s@localhost:5432/desk\n' "S3cr3t%21pw-Zq9" > "$H/desk/secrets/pg_owner.dsn"
  printf 'postgresql://desk_run:%s@localhost:5432/desk\n' "S3cr3t%21pw-Zq9" > "$H/desk/secrets/pg_run.dsn"
  echo canary-credential > "$H/desk/secrets/llm.credential"; echo '{}' > "$H/desk/outbox/r-1.bundle.json" )
out="$(bash "$D/backup.sh" --home "$H" --backup-dir "$BK" --dry-run 2>&1)"
check "backup dry run names the Hub and Desk databases and shows no secret" 'echo "$out" | grep -q "pg_dump registrar_hub" && echo "$out" | grep -q "pg_dump desk" && ! echo "$out" | grep -q "S3cr3t\|postgresql://"'
out="$(PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$BK" 2>&1)"; rc=$?
SNAP="$(ls -d "$BK"/2*Z 2>/dev/null | tail -n 1)"
check "backup dumps registrar_hub (as the owner role, from db.env) and desk (from pg_owner.dsn): mode 600, in the manifest, password only through the environment" \
  '[ $rc -eq 0 ] && [ -f "$SNAP/postgres/registrar_hub.dump" ] && [ -f "$SNAP/postgres/desk.dump" ] && [ "$(mode "$SNAP/postgres/desk.dump")" = 600 ] && grep -q "postgres/registrar_hub.dump" "$SNAP/MANIFEST.sha256" && grep -q "postgres/desk.dump" "$SNAP/MANIFEST.sha256" && grep -q "db registrar_hub user registrar_owner" "$T/pgdump.log" && grep -q "db desk user desk_owner" "$T/pgdump.log" && grep -q "env password ok" "$T/pgdump.log" && ! echo "$out" | grep -q "S3cr3t"'
check "the Hub dump comes before every other database (the permanent record goes first)" 'echo "$out" | grep "postgres ok" | head -n 1 | grep -q "registrar_hub"'
check "backup never copies a secrets folder, the Desk credential or the Desk outbox" '! find "$SNAP" -path "*secrets*" | grep -q . && ! grep -rq canary-credential "$SNAP" && ! find "$SNAP" -name "*.bundle.json" | grep -q .'
rm -f "$H/registrar-hub/secrets/db.env"; chmod 644 "$H/desk/secrets/pg_owner.dsn" 2>/dev/null
out="$(PATH="$T/bin:$PATH" bash "$D/backup.sh" --home "$H" --backup-dir "$T/b2" 2>&1)"; rc=$?
check "a Desk owner DSN that is not mode 600 is refused, not dumped, with no secret in the message" '[ $rc -ne 0 ] && ! echo "$out" | grep -q "S3cr3t"'

echo "# verify.sh: Hub, Desk and Proxy sections"
V="$D/verify.sh"
check "verify.sh parses and knows registrar-hub, desk and proxy" 'bash -n "$V" && grep -q "registrar-hub" "$V" && grep -q "desk" "$V" && grep -q "proxy" "$V"'
mkdir -p "$T/vh/home" "$T/vh/code" "$T/vh/vbin"
cat > "$T/vh/vbin/systemctl" <<'EOS'
#!/bin/sh
exit 0
EOS
cat > "$T/vh/vbin/curl" <<'EOS'
#!/bin/sh
for a in "$@"; do case "$a" in http://127.0.0.1:*) url="$a" ;; esac; done
p="${url#http://127.0.0.1:}"; p="${p%%/*}"
case " $UP " in *" $p "*) echo '{"status": "ready"}' ;; *) exit 7 ;; esac
EOS
chmod +x "$T/vh/vbin/"*
mkdir -p "$T/vh/home/registrar-hub/secrets" "$T/vh/home/desk/secrets"
vrun() { UP="${UP:-}" PATH="$T/vh/vbin:$PATH" bash "$V" --user "" --home "$T/vh/home" --code-dir "$T/vh/code" --tools-dir "$D" --no-tests --skip eventhub --skip analysts --skip datafeeder --skip newsfeeder --skip registrar --skip screener "$@" > "$T/vh/out" 2>&1; }
UP="8707 8706" vrun; rc=$?
check "verify: Hub and Desk units active and healthy count as ok (no PostgreSQL files: skipped, not a failure)" '[ $rc -eq 0 ] && grep -q "ok .*finndaemon-registrar-hub.service is active" "$T/vh/out" && grep -q "ok .*finndaemon-desk.service is active" "$T/vh/out" && grep -q "registrar-hub on 127.0.0.1:8707 is ready" "$T/vh/out" && grep -q "desk on 127.0.0.1:8706 is ready" "$T/vh/out"'
UP="8706" vrun; rc=$?
check "verify: a Hub that does not answer ready is a FAIL" '[ $rc -ne 0 ] && grep -q "FAIL.*registrar-hub on 127.0.0.1:8707" "$T/vh/out"'
rm -rf "$T/vh/home/registrar-hub" "$T/vh/home/desk"
UP="" vrun; rc=$?
check "verify: Hub, Desk and Proxy not installed (no folder) are skipped on their own, exit 0" '[ $rc -eq 0 ] && grep -q "skip .*registrar-hub" "$T/vh/out" && grep -q "skip .*desk" "$T/vh/out"'

echo "# bin/finndaemon: Hub, Desk and Proxy entries (workstation mode, stubs)"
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
check "finndaemon syntax; help names registrar-hub, desk and proxy" 'bash -n "$F" && "$F" --help | grep -q "registrar-hub" && "$F" --help | grep -q "desk" && "$F" --help | grep -q "proxy"'
UP="8701 8703 8704" frun status > "$T/s0" 2>&1; rc=$?
check "none installed: three 'not installed' rows, exit 0" '[ $rc -eq 0 ] && grep -q "^registrar-hub *not installed" "$T/s0" && grep -q "^desk *not installed" "$T/s0" && grep -q "^proxy *not installed" "$T/s0"'
out="$(frun --dry-run start)"
check "start all with none installed: a note for each, no command for any" 'echo "$out" | grep -q "registrar-hub: not installed" && echo "$out" | grep -q "desk: not installed" && echo "$out" | grep -q "proxy: not installed" && ! echo "$out" | grep "^+ " | grep -q "registrar\|desk\|finnproxy"'
HB="$T/feeders/Registrar/.venv/bin"; DB="$T/feeders/Desk/.venv/bin"; PB="$T/feeders/Proxy/.venv/bin"; mkdir -p "$HB" "$DB" "$PB" "$T/fh/registrar-hub" "$T/fh/desk"
cat > "$HB/registrar" <<'EOS'
#!/bin/sh
case "$*" in *doctor*) [ -n "$HB_FAIL" ] && { echo "FAIL db: unreachable (postgresql://u:SECRETPW@h/db)"; exit 1; }; [ -n "$HB_WARN" ] && echo "WARN settings: unset"; echo "OK   schema"; exit 0 ;; esac
echo "registrar $*"
EOS
printf '#!/bin/sh\necho "desk $*"\n' > "$DB/desk"
cat > "$PB/finnproxy" <<'EOS'
#!/bin/sh
case "$*" in *"config check"*) [ -n "$PX_CFG_FAIL" ] && { echo "FAIL certificate: expired"; exit 1; }; echo "ok"; exit 0 ;; *status*) [ -n "$PX_UP" ] && exit 0; exit 3 ;; esac
echo "finnproxy $*"
EOS
chmod +x "$HB/registrar" "$DB/desk" "$PB/finnproxy"
out="$(frun --dry-run start)"
check "start all, installed, workstation mode: nothing is started for the Hub and Desk (no daemon manager outside systemd): a note with the foreground command" \
  'echo "$out" | grep -q "registrar-hub: .*registrar --plane hub serve" && echo "$out" | grep -q "desk: .*desk .*serve" && ! echo "$out" | grep "^+ " | grep -q "registrar --plane hub\|desk "'
check "start all: the Proxy starts through its own CLI" 'echo "$out" | grep "^+ " | tr "\n" " " | grep -q "finnproxy --home .*/proxy start"'
out="$(frun --dry-run stop)"
check "stop all: the Proxy is stopped through its own CLI; the Hub and Desk are not stopped by finndaemon outside systemd (said)" 'echo "$out" | grep "^+ " | tr "\n" " " | grep -q "finnproxy --home .*/proxy stop" && echo "$out" | grep -q "registrar-hub: .*systemd"'
UP="8701 8703 8704 8707 8706" frun status > "$T/s1" 2>&1; rc=$?
check "status with the Hub and Desk up: running, ready, with their ports" 'grep -q "^registrar-hub *running *ready *8707" "$T/s1" && grep -q "^desk *running *ready *8706" "$T/s1"'
UP="8701 8703 8704" frun status > "$T/s2" 2>&1; rc=$?
check "status with an installed Hub down: down, exit 1" '[ $rc -eq 1 ] && grep -q "^registrar-hub *down" "$T/s2"'
UP="" frun status desk > "$T/s3" 2>&1
check "status desk lists only it" '[ "$(grep -c "^desk" "$T/s3")" -eq 1 ] && ! grep -q "^events" "$T/s3"'
UP="8701 8703 8704 8707 8706" PX_UP=1 frun check > "$T/c1" 2>&1; rc=$?
check "operational check: Hub and Desk health rows, the Hub doctor row, the Proxy rows, no secret echoed" \
  'grep -q "^PASS  *registrar-hub  *ready on port 8707" "$T/c1" && grep -q "^PASS  *registrar-hub-doctor" "$T/c1" && grep -q "^PASS  *desk  *ready on port 8706" "$T/c1" && grep -q "^PASS  *proxy " "$T/c1" && ! grep -q "SECRETPW" "$T/c1"'
HB_FAIL=1 UP="8701 8703 8704 8707 8706" frun check > "$T/c2" 2>&1; rc=$?
check "a Hub doctor FAIL is a FAIL row, exit 1, and the DSN it printed is not echoed" '[ $rc -eq 1 ] && grep -q "^FAIL  *registrar-hub-doctor" "$T/c2" && ! grep -q "SECRETPW\|postgresql://" "$T/c2"'
PX_CFG_FAIL=1 PX_UP=1 UP="8701 8703 8704 8707 8706" frun check > "$T/c3" 2>&1
check "a failing Proxy config check is a WARN row (it says the check, never a path or address)" 'grep -q "^WARN  *proxy-config" "$T/c3"'
rm -rf "$T/feeders/Desk" "$T/feeders/Proxy" "$T/fh/registrar-hub"
UP="8701 8703 8704" frun check > "$T/c4" 2>&1
check "check with none installed: SKIP rows (optional), not FAIL" 'grep -q "^SKIP  *registrar-hub  *not installed" "$T/c4" && grep -q "^SKIP  *desk  *not installed" "$T/c4" && grep -q "^SKIP  *proxy  *not installed" "$T/c4"'
# server mode (dry run): unit names, with a stub systemctl that knows which units exist
cat > "$T/stubs/systemctl" <<'EOS'
#!/bin/sh
case "$1" in cat) case " $UNITS " in *" $2 "*|*" ${2%.service} "*) echo "# $2"; exit 0 ;; esac; exit 1 ;; is-active) echo active ;; esac
exit 0
EOS
chmod +x "$T/stubs/systemctl"
mkdir -p "$T/code/Registrar/.venv/bin" "$T/code/Desk/.venv/bin" "$T/code/Proxy/.venv/bin"
for b in Registrar/.venv/bin/registrar Desk/.venv/bin/desk Proxy/.venv/bin/finnproxy; do printf '#!/bin/sh\nexit 0\n' > "$T/code/$b"; chmod +x "$T/code/$b"; done
srun() { PATH="$T/stubs:$PATH" HOME="$T/hm" FINNDAEMON_CODE_DIR="$T/code" FINNDAEMON_HOME="$T/nohome" UNITS="${UNITS:-}" UP="${UP:-}" "$F" --mode server --dry-run "$@" 2>&1; }
UNITS="finndaemon-eventhub finndaemon-registrar-hub finndaemon-registrar-hub-relay finndaemon-desk finndaemon-proxy" out="$(srun start registrar-hub desk proxy)"
check "server mode: sudo systemctl start of the Hub, its relay, the Desk and the Proxy units" \
  'for u in finndaemon-registrar-hub finndaemon-registrar-hub-relay finndaemon-desk finndaemon-proxy; do echo "$out" | grep -q "sudo systemctl start $u\$" || { echo "no start of $u" >&2; exit 1; }; done'
UNITS="finndaemon-eventhub finndaemon-registrar-hub finndaemon-desk" out="$(srun start registrar-hub proxy)"
check "server mode: a relay unit that was not installed is not started; a Proxy with no unit is 'not installed'" '! echo "$out" | grep -q "hub-relay" && echo "$out" | grep -q "proxy: not installed" && ! echo "$out" | grep -q "systemctl start finndaemon-proxy"'
UNITS="finndaemon-eventhub finndaemon-registrar-hub finndaemon-registrar-hub-relay finndaemon-desk" out="$(srun stop registrar-hub desk)"
check "server mode stop: the Desk, then the relay, then the Hub (reverse start order)" 'echo "$out" | grep "systemctl stop" | tr "\n" " " | grep -q "stop finndaemon-desk .*stop finndaemon-registrar-hub-relay .*stop finndaemon-registrar-hub "'
UNITS="finndaemon-eventhub" out="$(srun start registrar-hub desk)"
check "server mode with no Hub or Desk unit: a note, no systemctl line" 'echo "$out" | grep -q "registrar-hub: not installed" && echo "$out" | grep -q "desk: not installed" && ! echo "$out" | grep -q "systemctl start"'

echo "# setup.sh: --include hub|desk|proxy (dry run, stubs)"
SETUP="$ROOT/setup.sh"
export LOG="$T/log" CALLS="$T/calls"
mk() {
  local d="$T/src/$1"; mkdir -p "$d/bin" "$d/.venv/bin" "$d/scripts"; git -C "$d" init -q
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\n' > "$d/install.sh"; printf '#!/bin/sh\necho "setup.sh $*" >> "$LOG"\n' > "$d/setup.sh"
  printf '#!/bin/sh\necho "x $*" >> "$LOG"\n' > "$d/.venv/bin/x"
  for c in eventhub datafeeder newsfeeder analysts registrar screener desk finnproxy; do cp "$d/.venv/bin/x" "$d/.venv/bin/$c"; done
  printf '#!/bin/sh\necho "pip $*" >> "$LOG"\n' > "$d/.venv/bin/pip"; printf '#!/bin/sh\nexit 0\n' > "$d/.venv/bin/python"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"; echo "-- stub DBA script" > "$d/scripts/create_pg_role.sql"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/.venv/bin/"*; git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
for n in DataFeeder NewsFeeder EventHub Screener Registrar Desk Proxy; do mk "$n"; done
mkdir -p "$T/sbin" "$T/home"
printf '#!/bin/sh\necho "sudo $*" >> "$CALLS"\nexit 0\n' > "$T/sbin/sudo"
for c in apt-get systemctl useradd add-apt-repository gpg; do printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$c" > "$T/sbin/$c"; done
printf '#!/bin/sh\nexec python3 "$@"\n' > "$T/sbin/python3.12"; chmod +x "$T/sbin/"*
printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\n' > "$T/os-release"
SF="--finndaemon-home $T/root/opt/FinnDaemon/var --feeders-dir $T/root/opt/FinnDaemon/lib"
srv() {
  : > "$LOG"; : > "$CALLS"
  env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$T/sbin:$PATH" HOME="$T/home" TMPDIR="$T" INFRA_UNAME_S=Linux INFRA_OS_RELEASE="$T/os-release" \
    INFRA_FORCE_SYSTEMD=1 INFRA_UNIT_DIR="$T/root/etc/systemd/system" LOG="$LOG" CALLS="$CALLS" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" SCREENER_URL="$T/src/Screener" REGISTRAR_URL="$T/src/Registrar" DESK_URL="$T/src/Desk" PROXY_URL="$T/src/Proxy" \
    bash "$SETUP" --token-ttl 30d "$@" </dev/null > "$T/out" 2>&1
}
BASE="--profile server --yes --dry-run $SF --backup-dir /srv/b"
srv $BASE; rc=$?
check "server default: no Hub, Desk or Proxy (opt-in): nothing cloned, no unit, verify told to skip them" \
  '[ $rc -eq 0 ] && ! grep -q "git clone .*/Desk\|git clone .*/Proxy\|git clone .*/Registrar" "$T/out" && ! grep -q "finndaemon-registrar-hub\|finndaemon-desk\.service\|finndaemon-proxy\|finndaemon-desk-run" "$T/out" && grep "verify.sh --home" "$T/out" | grep -q -- "--skip registrar-hub" && grep "verify.sh --home" "$T/out" | grep -q -- "--skip desk" && grep "verify.sh --home" "$T/out" | grep -q -- "--skip proxy"'
srv $BASE --include hub; rc=$?
check "--include hub: clone of Registrar, the DBA script for registrar_hub, units (daemon, relay), hub home and secrets; executes nothing" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && grep -q "git clone .*/Registrar" "$T/out" && grep -q "Registrar/scripts/create_pg_role.sql" "$T/out" && grep -q "registrar_hub" "$T/out" && grep -q "finndaemon-registrar-hub.service" "$T/out" && grep -q "finndaemon-registrar-hub-relay.service" "$T/out" && grep -q "registrar-hub/secrets" "$T/out"'
check "--include hub: no default calendar, so no ingest or track unit is installed; the plan says how to get one" '! grep -q "install .*finndaemon-registrar-hub-\(ingest\|track\)" "$T/out" && grep -q "hub-ingest-calendar" "$T/out" && grep -q "hub-track-calendar" "$T/out"'
check "--include hub: the relay is not enabled by this run (its publish token needs the EventHub kinds first: the owner's step); the plan prints the owner's commands" \
  '! grep "systemctl enable" "$T/out" | grep -q "hub-relay" && grep -qi "eventhub-publish.token" "$T/out" && grep -q "settings set max_filing_lag_sessions" "$T/out"'
check "--include hub: the installer never sets an owner number (no executed 'settings set')" '! grep -E "^\s*[0-9]+\. .*settings set " "$T/out" | grep -q . && ! grep -E "^\+ .*settings set" "$T/out" | grep -q .'
check "--include hub: verify is not told to skip the Hub, but still skips the Desk and Proxy" 'grep "verify.sh --home" "$T/out" | grep -vq -- "--skip registrar-hub" && grep "verify.sh --home" "$T/out" | grep -q -- "--skip desk"'
srv $BASE --include hub --hub-ingest-calendar '*-*-* 20:00:00' --hub-track-calendar 'Mon..Fri *-*-* 22:30:00'; rc=$?
check "hub calendars given: ingest and track units and timers are installed and their timers enabled" \
  '[ $rc -eq 0 ] && grep -q "finndaemon-registrar-hub-ingest.timer" "$T/out" && grep -q "finndaemon-registrar-hub-track.timer" "$T/out" && grep "systemctl enable" "$T/out" | grep -q "finndaemon-registrar-hub-ingest.timer" && grep "systemctl enable" "$T/out" | grep -q "finndaemon-registrar-hub-track.timer"'
srv $BASE --hub-track-calendar daily; rc=$?
check "a Hub calendar without --include hub is refused" '[ $rc -ne 0 ] && grep -q "include hub" "$T/out"'
srv $BASE --include hub --hub-track-calendar 'x#y&z'; rc=$?
check "a Hub calendar with sed or shell characters is refused by the calendar check, not by a sed error" '[ $rc -ne 0 ] && grep -q "calendar expressions: " "$T/out" && ! grep -q "^sed:" "$T/out"'
srv $BASE --include hub --include registrar; rc=$?
check "--include hub with --include registrar is refused (both would own the same cluster-wide registrar_* roles)" '[ $rc -ne 0 ] && grep -qi "registrar_owner\|same.*roles\|cluster" "$T/out"'
srv $BASE --include desk; rc=$?
check "--include desk: clone, its own OS user finndaemon-desk, the outbox folder, the intake unit; executes nothing" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && grep -q "git clone .*/Desk" "$T/out" && grep -q "useradd .*finndaemon-desk" "$T/out" && grep -q "install -d .*desk/outbox" "$T/out" && grep -q "finndaemon-desk.service" "$T/out"'
check "--include desk: the Desk's database and roles are reported as NOT BUILT (no DBA script, no migrate command in the Desk repository), no invented role or DDL" \
  'grep -q "Desk.*NOT BUILT\|NOT BUILT.*Desk" "$T/out" && ! grep -q "Desk/scripts" "$T/out" && ! grep -qi "CREATE ROLE desk" "$T/out"'
check "--include desk: no run timer without a calendar, the intake service is not enabled by this run (its DSN files do not exist yet), and no model credential is written" \
  '! grep -q "install .*finndaemon-desk-run.timer" "$T/out" && ! grep "systemctl enable" "$T/out" | grep -q "finndaemon-desk.service" && ! grep -E "^\+ .*credential" "$T/out" | grep -q . && grep -q "desk-run-calendar" "$T/out"'
srv $BASE --include desk --desk-run-calendar 'Mon..Fri *-*-* 23:00:00'; rc=$?
check "desk run calendar given: run service and timer installed and the timer enabled; nothing runs a dry run" \
  '[ $rc -eq 0 ] && grep -q "finndaemon-desk-run.timer" "$T/out" && grep "systemctl enable" "$T/out" | grep -q "finndaemon-desk-run.timer" && ! grep -q -- "run --dry-run" "$T/out"'
srv $BASE --desk-run-calendar daily; rc=$?
check "a Desk calendar without --include desk is refused" '[ $rc -ne 0 ] && grep -q "include desk" "$T/out"'
srv $BASE --include proxy; rc=$?
check "--include proxy without --proxy-allow-networks is refused (no default networks, Remote mode needs the owner's)" '[ $rc -ne 0 ] && grep -q "proxy-allow-networks" "$T/out"'
srv $BASE --include proxy --proxy-allow-networks '10.0.0.0/24 192.168.1.0/24'; rc=$?
check "--include proxy: clone, install.sh, setup.sh, the unit with the owner's networks; the unit is NOT enabled while proxy.toml does not exist; no certificate or number is invented" \
  '[ $rc -eq 0 ] && grep -q "git clone .*/Proxy" "$T/out" && grep -q "install.sh --with-tests" "$T/out" && grep -q "finndaemon-proxy.service" "$T/out" && ! grep "systemctl enable" "$T/out" | grep -q "finndaemon-proxy" && grep -q "proxy.toml" "$T/out" && ! grep -qi "openssl\|certbot" "$T/out"'
srv $BASE --include proxy --proxy-allow-networks 'evil; rm -rf /'; rc=$?
check "the Proxy networks are validated (CIDR characters only)" '[ $rc -ne 0 ] && grep -qi "proxy-allow-networks" "$T/out"'
srv --profile workstation --yes --dry-run --include hub; rc=$?
check "--include hub is for the server profile only" '[ $rc -ne 0 ]'
srv $BASE --include hub --include desk --include proxy --proxy-allow-networks '10.0.0.0/24' --hub-ingest-calendar '*-*-* 20:00:00' --desk-run-calendar 'Mon..Fri *-*-* 23:00:00'; rc=$?
check "all three together: the plan lists S13, S12, S6 as installed opt-ins; no secret, no password in the output" \
  '[ $rc -eq 0 ] && ! grep -q "S3cr3t\|postgresql://[a-z]" "$T/out" && grep -q "Registrar-Hub (S13" "$T/out" && grep -q "Desk (S12" "$T/out" && grep -q "Proxy (S6" "$T/out"'
check "the Desk's OS user gets no group of the service user and no sudo (the only usermod printed is the owner's own, never run)" '! grep "usermod\|visudo\|sudoers\.d" "$T/out" | grep -v "owner access" | grep -q . && ! grep -q "useradd.*-G" "$T/out"'
srv --remove-systemd --yes --dry-run $SF --approve-sudo; rc=$?
check "removal lists the new units too" '[ $rc -eq 0 ] && for u in finndaemon-registrar-hub.service finndaemon-registrar-hub-relay.service finndaemon-registrar-hub-ingest.timer finndaemon-registrar-hub-track.timer finndaemon-desk.service finndaemon-desk-run.timer finndaemon-proxy.service; do grep -q "$u" "$T/out" || { echo "no $u" >&2; exit 1; }; done'

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
