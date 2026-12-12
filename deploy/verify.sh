#!/usr/bin/env bash
# Verify a FinnancialDaemon server: services active, health endpoints "ready", PostgreSQL roles connect, and the PostgreSQL +
# TimescaleDB test suites of DataFeeder and NewsFeeder pass against a THROWAWAY database (<db>_test), never the production one.
#
#   deploy/verify.sh [--home DIR] [--code-dir DIR] [--user NAME] [--tools-dir DIR] [--skip NAME]... [--no-tests]
#     --home       data home (default $FINNDAEMON_HOME or /opt/FinnDaemon/var)
#     --code-dir   where the checkouts are (default /opt/FinnDaemon/lib)
#     --user       the service user that owns the secrets; commands that read them run as it with sudo (default finndaemon;
#                  empty string = run as the current user, for a single-user setup)
#     --skip NAME  datafeeder, newsfeeder, eventhub, screener, predictor, registrar-hub, desk, proxy, analysts or registrar (screener, predictor, registrar-hub, desk and proxy are
#                  skipped on their own when <home>/<name> does not exist)
#     --no-tests   skip the test suites (they take a minute)
#   The test DSNs are read from <home>/<feeder>/secrets/pg-test.dsn (mode 600, made by setup.sh from the DBA role script with
#   dbname <db>_test) and handed to pytest through the environment (DATAFEEDER_TEST_PG_DSN / NEWSFEEDER_TEST_PG_DSN) by
#   pgrun.py. Nothing prints a DSN or a password; pytest output is scrubbed of postgresql:// strings.
#   The Registrar (PostgreSQL only, no daemon, so no service or health check): its role connects (REGISTRAR_DSN from
#   <home>/registrar/secrets/db.env), `registrar doctor` has no FAIL, and its test suite runs on <db>_test with the five
#   REGISTRAR_TEST_*_DSN variables from <home>/registrar/secrets/test.env (every one must name a database ending in _test).
# Exit 0 only when nothing failed. Bash 3.2 compatible.
set -u
# compat (D43): the pre-2.1 variable names are read for one release; FINNDAEMON_* wins when both are set
for _v in HOME CODE_DIR USER BACKUP_DIR BACKUP_ROOT OFFBOX_CMD_FILE; do eval "[ -n \"\${FINNDAEMON_$_v:-}\" ] || [ -z \"\${FINDAEMON_$_v:-}\" ] || export FINNDAEMON_$_v=\"\$FINDAEMON_$_v\""; done   # compat
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOME_DIR="${FINNDAEMON_HOME:-/opt/FinnDaemon/var}"; CODE="/opt/FinnDaemon/lib"; SVC="finndaemon"; TOOLS=""; TESTS=1
SKIP=" "; PY="${PYTHON:-python3}"
while [ $# -gt 0 ]; do
  case "$1" in
    --home) HOME_DIR="$2"; shift ;;
    --code-dir) CODE="$2"; shift ;;
    --user) SVC="$2"; shift ;;
    --tools-dir) TOOLS="$2"; shift ;;
    --skip) SKIP="$SKIP$2 "; shift ;;
    --no-tests) TESTS=0 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "verify: unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
if [ -z "$TOOLS" ]; then if [ -f /opt/FinnDaemon/share/libexec/pgrun.py ] && [ -n "$SVC" ]; then TOOLS=/opt/FinnDaemon/share/libexec; else TOOLS="$HERE"; fi; fi

NFAIL=0; NOK=0; NSKIP=0
ok()   { NOK=$((NOK + 1)); echo "ok    - $*"; }
bad()  { NFAIL=$((NFAIL + 1)); echo "FAIL  - $*"; }
skp()  { NSKIP=$((NSKIP + 1)); echo "skip  - $*"; }
skipped() { case "$SKIP" in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
as_svc() { if [ -z "$SVC" ] || [ "$(id -un)" = "$SVC" ]; then "$@"; else sudo -u "$SVC" "$@"; fi; }
scrub() { sed -E 's#postgres(ql)?://[^[:space:]"'"'"']*#postgresql://***#g'; }
as_svc test -d "$HOME_DIR/screener" 2>/dev/null || SKIP="${SKIP}screener "
for o in registrar-hub desk proxy predictor; do as_svc test -d "$HOME_DIR/$o" 2>/dev/null || SKIP="${SKIP}$o "; done

echo "== services"
for u in eventhub:eventhub datafeeder:datafeeder newsfeeder:newsfeeder screener:screener registrar-hub:registrar-hub desk:desk proxy:proxy predictor:predictor waker:analysts; do
  unit="${u%%:*}"; proj="${u##*:}"
  skipped "$proj" && { skp "finndaemon-$unit (skipped)"; continue; }
  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active --quiet "finndaemon-$unit.service" 2>/dev/null; then ok "finndaemon-$unit.service is active"
    else bad "finndaemon-$unit.service is not active (journalctl -u finndaemon-$unit -n 50)"; fi
  else skp "finndaemon-$unit: systemctl not found"; fi
done

echo "== health (must say ready)"
for e in eventhub:8704 newsfeeder:8701 datafeeder:8703 screener:8705 predictor:8708 registrar-hub:8707 desk:8706; do
  proj="${e%%:*}"; port="${e##*:}"
  skipped "$proj" && { skp "$proj health (skipped)"; continue; }
  body="$(curl -fsS --max-time 5 "http://127.0.0.1:$port/v1/health" 2>/dev/null || true)"
  if printf '%s' "$body" | grep -Eq '"status": *"ready"' || { [ "$proj" = registrar-hub ] && printf '%s' "$body" | grep -Eq '"status": *"analysis_not_advice"' && printf '%s' "$body" | grep -Eq '"healthy": *true'; } || { [ "$proj" = desk ] && printf '%s' "$body" | grep -Eq '"status": *"ok"'; }; then ok "$proj on 127.0.0.1:$port is ready"
  elif [ "$proj" = screener ] && printf '%s' "$body" | grep -Eq '"status": *"no_active_profile"'; then ok "screener on 127.0.0.1:$port is up, no active profile yet (it makes no ideas until one is activated)"
  else bad "$proj on 127.0.0.1:$port did not answer ready"; fi
done

echo "== PostgreSQL roles and test suites"
for e in datafeeder:DATAFEEDER:DataFeeder newsfeeder:NEWSFEEDER:NewsFeeder screener:SCREENER:Screener; do
  proj="${e%%:*}"; rest="${e#*:}"; envp="${rest%%:*}"; dir="${rest##*:}"
  skipped "$proj" && { skp "$proj postgres (skipped)"; continue; }
  sec="$HOME_DIR/$proj/secrets"
  if ! as_svc test -f "$sec/pg.dsn" 2>/dev/null; then skp "$proj: no PostgreSQL connection file ($sec/pg.dsn): SQLite backend"; continue; fi
  who="$(as_svc "$PY" "$TOOLS/pgrun.py" --pg-env "$sec/pg.dsn" -- psql -X -At --no-password -c 'select current_user' 2>/dev/null)"
  if [ -n "$who" ]; then ok "$proj: role $who connects to its database"; else bad "$proj: the role cannot connect (pg_isready; journalctl -u postgresql)"; fi
  [ "$TESTS" -eq 1 ] || { skp "$proj test suite (--no-tests)"; continue; }
  if ! as_svc test -f "$sec/pg-test.dsn" 2>/dev/null; then bad "$proj: $sec/pg-test.dsn is missing (re-run setup.sh --server to create the <db>_test database)"; continue; fi
  pt="$CODE/$dir/.venv/bin/pytest"
  if [ ! -x "$pt" ]; then bad "$proj: $pt not found (run $dir/install.sh --with-tests --with-postgres)"; continue; fi
  out="$(mktemp "${TMPDIR:-/tmp}/verify.XXXXXX")"; chmod 600 "$out"
  ( cd "$CODE/$dir" && as_svc env PYTHONDONTWRITEBYTECODE=1 "$PY" "$TOOLS/pgrun.py" --require-db-suffix _test --dsn-env "${envp}_TEST_PG_DSN" "$sec/pg-test.dsn" -- \
      "$pt" -q -p no:cacheprovider -rs ) > "$out" 2>&1
  rc=$?
  summary="$(grep -E '^(=+ )?[0-9]+ (passed|failed|skipped|error)|passed|failed' "$out" | tail -n 1 | scrub)"
  passed="$(printf '%s' "$summary" | grep -Eo '[0-9]+ passed' | grep -Eo '[0-9]+' || echo 0)"
  failed="$(printf '%s' "$summary" | grep -Eo '[0-9]+ failed' | grep -Eo '[0-9]+' || echo 0)"
  skippedn="$(printf '%s' "$summary" | grep -Eo '[0-9]+ skipped' | grep -Eo '[0-9]+' || echo 0)"
  if [ "$rc" -eq 0 ] && [ -n "$summary" ]; then ok "$proj tests on its <db>_test database: $passed passed, $failed failed, $skippedn skipped"
  else bad "$proj tests on its <db>_test database: rc=$rc, $passed passed, $failed failed, $skippedn skipped"; grep -E '^(FAILED|ERROR)' "$out" | scrub | head -n 20; fi
  ts="$(grep -i 'SKIPPED.*timescale' "$out" | scrub | head -n 1)"
  if [ "$proj" = datafeeder ]; then
    if [ -n "$ts" ]; then echo "      TimescaleDB tests were SKIPPED: the extension is not in the test database ($ts)"
    elif [ "$rc" -eq 0 ]; then echo "      TimescaleDB tests ran (no skip for the extension)"; fi
  fi
  rm -f "$out"
done

echo "== Registrar-Hub, Desk and Proxy (PostgreSQL files, doctor, config check; read-only)"
if skipped registrar-hub; then skp "registrar-hub PostgreSQL (skipped)"
else
  hsec="$HOME_DIR/registrar-hub/secrets"; hbin="$CODE/Registrar/.venv/bin"
  if ! as_svc test -f "$hsec/db.env" 2>/dev/null; then skp "registrar-hub: no $hsec/db.env"
  else
    who="$(as_svc "$PY" "$TOOLS/pgrun.py" --pg-env --var REGISTRAR_DSN "$hsec/db.env" -- psql -X -At --no-password -c 'select current_user' 2>/dev/null)"
    if [ -n "$who" ]; then ok "registrar-hub: role $who connects to its database"; else bad "registrar-hub: the role cannot connect (pg_isready; journalctl -u postgresql)"; fi
    if [ -x "$hbin/registrar" ]; then
      dout="$(as_svc env REGISTRAR_HOME="$HOME_DIR/registrar-hub" "$hbin/registrar" --plane hub doctor 2>&1 | scrub)"
      dfail="$(printf '%s\n' "$dout" | grep -c '^FAIL')"
      if [ "$dfail" -eq 0 ] && [ -n "$dout" ]; then ok "registrar-hub doctor: no FAIL"; else bad "registrar-hub doctor: $dfail FAIL"; fi
      printf '%s\n' "$dout" | grep -E '^(FAIL|WARN)' | head -n 20 | sed 's/^/      /'
    fi
  fi
fi
if skipped desk; then skp "desk PostgreSQL (skipped)"
else
  dik="$(cd "$HOME_DIR/.." 2>/dev/null && pwd)/etc/secrets/desk-intake/pg_intake.dsn"
  if as_svc test -f "$dik" 2>/dev/null; then
    who="$(as_svc "$PY" "$TOOLS/pgrun.py" --pg-env --var DESK_PG_DSN_INTAKE "$dik" -- psql -X -At --no-password -c 'select current_user' 2>/dev/null)"
    if [ -n "$who" ]; then ok "desk: role $who connects to its database"; else bad "desk: the intake role cannot connect (pg_isready; journalctl -u postgresql)"; fi
  else skp "desk: no PostgreSQL connection file (the Desk's database setup is not built here): the owner provides etc/secrets/desk-intake/pg_intake.dsn"; fi
fi
if skipped proxy; then skp "proxy config check (skipped)"
elif [ -x "$CODE/Proxy/.venv/bin/finnproxy" ]; then
  if as_svc "$CODE/Proxy/.venv/bin/finnproxy" --home "$HOME_DIR/proxy" config check >/dev/null 2>&1; then ok "proxy: finnproxy config check passes"; else bad "proxy: finnproxy config check failed (run it by hand: finnproxy --home $HOME_DIR/proxy config check)"; fi
else skp "proxy: finnproxy not found under $CODE/Proxy"; fi

echo "== Registrar (PostgreSQL only; no daemon, no health endpoint)"
if skipped registrar; then skp "registrar (skipped)"
else
  rsec="$HOME_DIR/registrar/secrets"; rbin="$CODE/Registrar/.venv/bin"
  if ! as_svc test -f "$rsec/db.env" 2>/dev/null; then skp "registrar: not installed (no $rsec/db.env)"
  else
    who="$(as_svc "$PY" "$TOOLS/pgrun.py" --pg-env --var REGISTRAR_DSN "$rsec/db.env" -- psql -X -At --no-password -c 'select current_user' 2>/dev/null)"
    if [ -n "$who" ]; then ok "registrar: role $who connects to its database"; else bad "registrar: the role cannot connect (pg_isready; journalctl -u postgresql)"; fi
    if [ -x "$rbin/registrar" ]; then
      dout="$(as_svc env REGISTRAR_HOME="$HOME_DIR/registrar" "$rbin/registrar" doctor 2>&1 | scrub)"
      dfail="$(printf '%s\n' "$dout" | grep -c '^FAIL')"; dwarn="$(printf '%s\n' "$dout" | grep -c '^WARN')"
      if [ "$dfail" -eq 0 ] && [ -n "$dout" ]; then ok "registrar doctor: no FAIL ($dwarn warning(s))"; else bad "registrar doctor: $dfail FAIL"; fi
      printf '%s\n' "$dout" | grep -E '^(FAIL|WARN)' | head -n 20 | sed 's/^/      /'
    else bad "registrar: $rbin/registrar not found (re-run setup.sh)"; fi
    if [ "$TESTS" -eq 1 ]; then
      if ! as_svc test -f "$rsec/test.env" 2>/dev/null; then bad "registrar: $rsec/test.env is missing (re-run setup.sh --server to create the <db>_test database)"
      elif [ ! -x "$rbin/pytest" ]; then bad "registrar: $rbin/pytest not found (install with the test extra: pip install -e '.[test]')"
      else
        out="$(mktemp "${TMPDIR:-/tmp}/verify.XXXXXX")"; chmod 600 "$out"
        ( cd "$CODE/Registrar" && as_svc env PYTHONDONTWRITEBYTECODE=1 "$PY" "$TOOLS/pgrun.py" --require-db-suffix _test --export-all "$rsec/test.env" -- \
            "$rbin/pytest" -q -p no:cacheprovider -rs ) > "$out" 2>&1
        rc=$?
        summary="$(grep -E '^(=+ )?[0-9]+ (passed|failed|skipped|error)|passed|failed' "$out" | tail -n 1 | scrub)"
        passed="$(printf '%s' "$summary" | grep -Eo '[0-9]+ passed' | grep -Eo '[0-9]+' || echo 0)"
        failed="$(printf '%s' "$summary" | grep -Eo '[0-9]+ failed' | grep -Eo '[0-9]+' || echo 0)"
        skippedn="$(printf '%s' "$summary" | grep -Eo '[0-9]+ skipped' | grep -Eo '[0-9]+' || echo 0)"
        if [ "$rc" -eq 0 ] && [ -n "$summary" ]; then ok "registrar tests on its <db>_test database: $passed passed, $failed failed, $skippedn skipped"
        else bad "registrar tests on its <db>_test database: rc=$rc, $passed passed, $failed failed, $skippedn skipped"; grep -E '^(FAILED|ERROR)' "$out" | scrub | head -n 20; fi
        [ "$skippedn" -gt 0 ] && echo "      $skippedn Registrar test(s) were skipped (the Postgres tests skip when the test database is unreachable)"
        rm -f "$out"
      fi
    else skp "registrar test suite (--no-tests)"; fi
  fi
fi

echo "== layout and permissions (design.md 4.10)"
PFX_DIR="$(cd "$HOME_DIR/.." 2>/dev/null && pwd)"
if [ -d "$PFX_DIR/etc/secrets" ] && [ -f "$TOOLS/layout.sh" ]; then
  if lout="$(bash "$TOOLS/layout.sh" check --prefix "$PFX_DIR" --kind server ${INFRA_NO_OWNER:+--no-owner} 2>&1)"; then ok "layout of $PFX_DIR: folders, owners and modes as the blueprint says"
  else bad "layout of $PFX_DIR"; printf '%s\n' "$lout" | grep '^FAIL' | head -n 20 | sed 's/^/      /'; fi
else skp "layout check (no $PFX_DIR/etc/secrets: not a prefix install)"; fi

echo
echo "verify: $NOK ok, $NFAIL failed, $NSKIP skipped"
[ "$NFAIL" -eq 0 ]
