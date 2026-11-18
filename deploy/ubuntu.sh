# shellcheck shell=bash
# Ubuntu server path for setup.sh (sourced, not run): detection, apt prerequisites, PostgreSQL + TimescaleDB, the service
# account and its folders, the least-privilege PostgreSQL roles (the projects' own DBA scripts), systemd units and removal.
# Bash 3.2 compatible. Uses setup.sh's helpers (run, say, note, step, ask, yesno, die) and variables.
#
# Every step that needs administrator rights is first QUEUED (plan_add), then shown as a numbered list, and runs only after you
# approve it (or --approve-sudo is given). With --dry-run the list is shown and nothing runs.

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBDIR="/usr/local/lib/findaemon"
UNIT_DIR="${INFRA_UNIT_DIR:-/etc/systemd/system}"   # INFRA_UNIT_DIR: for the tests only
PLAN_DESC=(); PLAN_CMD=()

plan_reset() { PLAN_DESC=(); PLAN_CMD=(); }
plan_add() {   # plan_add CMD ARGS...   (no redirections or pipes: each is one command, quoted safely)
  local q; q="$(printf '%q ' "$@")"
  PLAN_DESC[${#PLAN_DESC[@]}]="$*"; PLAN_CMD[${#PLAN_CMD[@]}]="$q"
}
plan_fn() { PLAN_DESC[${#PLAN_DESC[@]}]="$1"; PLAN_CMD[${#PLAN_CMD[@]}]="$2"; }   # plan_fn "what it does" function_name
approve() {   # approve "title": 0 = go. Dry run: always shown, never run (returns 1)
  if [ "$DRY" -eq 1 ]; then note "(dry run: not executed)"; return 1; fi
  if [ "$APPROVE_SUDO" -eq 1 ]; then note "--approve-sudo given: running them"; return 0; fi
  if [ "$YES" -eq 1 ]; then die "$1 needs administrator rights and --yes does not approve them. Add --approve-sudo after reading the list above, or run the steps yourself."; fi
  yesno "Run these steps with sudo?" n || die "not run: $1. Nothing was changed by this step."
}
plan_run() {   # plan_run "title"
  local n=${#PLAN_DESC[@]} i
  if [ "$n" -eq 0 ]; then note "$1: nothing to do"; plan_reset; return 0; fi
  say ""; say "   $1: $n step(s)"
  for ((i = 0; i < n; i++)); do printf '     %2d. %s\n' $((i + 1)) "${PLAN_DESC[$i]}"; done
  if approve "$1"; then
    for ((i = 0; i < n; i++)); do eval "${PLAN_CMD[$i]}" || die "step failed: ${PLAN_DESC[$i]}"; done
  fi
  plan_reset
}
asvc() { if [ "$SERVER" = 1 ]; then run sudo -u "$SVC_USER" -H "$@"; else run "$@"; fi; }   # a command as the service user
svc_test() { if [ "$DRY" -eq 1 ]; then return 1; fi; sudo -u "$SVC_USER" test "$@" 2>/dev/null; }

have_pkg() { dpkg -s "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------------------------------------------------------
detect_ubuntu() {
  local rel="${INFRA_OS_RELEASE:-/etc/os-release}"
  UB_ID=""; UB_VERSION=""; UB_CODENAME=""
  if [ -r "$rel" ]; then
    UB_ID="$(. "$rel" 2>/dev/null; echo "${ID:-}")"; UB_VERSION="$(. "$rel" 2>/dev/null; echo "${VERSION_ID:-}")"
    UB_CODENAME="$(. "$rel" 2>/dev/null; echo "${VERSION_CODENAME:-}")"
  fi
  [ "$UB_ID" = ubuntu ] || die "the server path supports Ubuntu 22.04 or 24.04 (this is '${UB_ID:-unknown}'); use --postgres existing and your own service setup"
  case "$UB_VERSION" in 22.04|24.04) ;; *) die "Ubuntu $UB_VERSION is not supported; use an LTS: 22.04 or 24.04" ;; esac
  note "Ubuntu $UB_VERSION ($UB_CODENAME)"
  if [ "$UB_VERSION" = 22.04 ]; then
    note "22.04 ships Python 3.10: Python 3.12 would come from the deadsnakes PPA (asked below)"
  else
    note "24.04 ships Python 3.12 in its own archive"
  fi
  if [ -d /run/systemd/system ] || [ "${INFRA_FORCE_SYSTEMD:-}" = 1 ]; then HAVE_SYSTEMD=1; else HAVE_SYSTEMD=0; fi   # INFRA_FORCE_SYSTEMD: tests only
  [ "$OS" = wsl2 ] && HAVE_SYSTEMD=0
  note "systemd: $([ "$HAVE_SYSTEMD" = 1 ] && echo running || echo 'not running (fine for --dry-run; --systemd needs it)')"
  PGV="${INFRA_PG_VERSION:-16}"
  local d; d="$(dpkg -l 2>/dev/null | awk '/^ii +postgresql-[0-9]+ /{print $2}' | sed 's/postgresql-//' | sort -n | tail -n 1)" || true
  if [ -n "$d" ]; then PGV="$d"; note "PostgreSQL $PGV is already installed: its version is used for the TimescaleDB package"; fi
}

# step A: apt prerequisites (+ the deadsnakes PPA on 22.04, only if you agree)
server_prereqs() {
  step "A. Server prerequisites (apt)"
  plan_reset
  local pkgs="" p
  for p in ca-certificates curl gnupg git python3 python3.12 python3.12-venv; do
    if [ "$p" = python3.12 ] || [ "$p" = python3.12-venv ]; then
      [ "$PY_FOUND" = 1 ] && continue
    fi
    have_pkg "$p" || pkgs="$pkgs $p"
  done
  if [ "$PY_FOUND" = 0 ] && [ "$UB_VERSION" = 22.04 ]; then
    say "   Python 3.12 is not in Ubuntu 22.04. The usual source is the deadsnakes PPA: a community-run repository (ppa:deadsnakes/ppa)"
    say "   whose packages install as root. Alternatives: build Python 3.12 yourself, or use Ubuntu 24.04 (Python 3.12 is in its archive)."
    local ok=0
    if [ "$ALLOW_DEADSNAKES" -eq 1 ]; then ok=1
    elif [ "$DRY" -eq 1 ]; then ok=1; note "(dry run: shown as if you agreed)"
    elif [ "$YES" -eq 1 ]; then die "Python 3.12 is missing and --yes does not add a PPA: add --allow-deadsnakes, or install Python 3.12 yourself"
    elif yesno "Add the deadsnakes PPA?" n; then ok=1; fi
    [ "$ok" -eq 1 ] || die "Python 3.12 is required. Install it yourself, then run this again."
    have_pkg software-properties-common || plan_add apt-get install -y software-properties-common
    plan_add add-apt-repository -y ppa:deadsnakes/ppa
  fi
  if [ -n "$pkgs" ] || [ "${#PLAN_DESC[@]}" -gt 0 ]; then
    # sudo is prepended below
    plan_add apt-get update
    # shellcheck disable=SC2086
    [ -n "$pkgs" ] && plan_add apt-get install -y $pkgs
  fi
  sudoize_plan
  plan_run "apt prerequisites"
}
sudoize_plan() {   # put sudo in front of every queued command that does not start with a function or a non-root tool
  local i
  for ((i = 0; i < ${#PLAN_DESC[@]}; i++)); do
    case "${PLAN_CMD[$i]}" in
      sudo\ *|curl\ *|pg_*|ud_*) ;;
      *) PLAN_DESC[$i]="sudo ${PLAN_DESC[$i]}"; PLAN_CMD[$i]="sudo ${PLAN_CMD[$i]}" ;;
    esac
  done
}

# step B: PostgreSQL from the PGDG apt repository (+ TimescaleDB), localhost only
pg_set_listen() { printf "ALTER SYSTEM SET listen_addresses = 'localhost';\n" | sudo -u postgres psql -X -q -v ON_ERROR_STOP=1 -d postgres >/dev/null; }
pg_set_preload() {
  local cur; cur="$(sudo -u postgres psql -X -At -d postgres -c 'SHOW shared_preload_libraries')"
  case ",$cur," in *,timescaledb,*) return 0 ;; esac
  [ -n "$cur" ] && cur="$cur,"
  printf "ALTER SYSTEM SET shared_preload_libraries = '%stimescaledb';\n" "$cur" | sudo -u postgres psql -X -q -v ON_ERROR_STOP=1 -d postgres >/dev/null
}
pg_wait() { local i=0; while [ $i -lt 30 ]; do pg_isready -q -h localhost -p 5432 2>/dev/null && return 0; sleep 1; i=$((i + 1)); done; die "PostgreSQL did not answer on localhost:5432 within 30 s (journalctl -u postgresql)"; }

server_postgres() {
  step "B. PostgreSQL $PGV$([ "$TSDB" = 1 ] && echo ' + TimescaleDB') (PGDG apt repository)"
  plan_reset
  say "   Sources: apt.postgresql.org (PostgreSQL Global Development Group)$([ "$TSDB" = 1 ] && echo ' and packagecloud.io/timescale (Timescale, Inc.)'). Keys are pinned per repository with signed-by."
  local fresh=0
  if ! have_pkg "postgresql-$PGV"; then
    if [ ! -f /etc/apt/sources.list.d/pgdg.list ]; then
      printf 'deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt %s-pgdg main\n' "$UB_CODENAME" > "$WORK/pgdg.list"
      plan_add curl -fsSL -o "$WORK/pgdg.asc" https://www.postgresql.org/media/keys/ACCC4CF8.asc
      plan_add install -d -m 755 /usr/share/postgresql-common/pgdg
      plan_add install -m 644 "$WORK/pgdg.asc" /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc
      plan_add install -m 644 "$WORK/pgdg.list" /etc/apt/sources.list.d/pgdg.list
    fi
    plan_add apt-get update
    plan_add apt-get install -y "postgresql-$PGV" "postgresql-client-$PGV"
    fresh=1
  fi
  if [ "$TSDB" = 1 ] && ! have_pkg "timescaledb-2-postgresql-$PGV"; then
    if [ ! -f /etc/apt/sources.list.d/timescaledb.list ]; then
      printf 'deb [signed-by=/usr/share/keyrings/timescaledb.gpg] https://packagecloud.io/timescale/timescaledb/ubuntu/ %s main\n' "$UB_CODENAME" > "$WORK/timescaledb.list"
      plan_add curl -fsSL -o "$WORK/timescale.asc" https://packagecloud.io/timescale/timescaledb/gpgkey
      plan_add gpg --dearmor --yes -o /usr/share/keyrings/timescaledb.gpg "$WORK/timescale.asc"
      plan_add install -m 644 "$WORK/timescaledb.list" /etc/apt/sources.list.d/timescaledb.list
    fi
    plan_add apt-get update
    plan_add apt-get install -y "timescaledb-2-postgresql-$PGV"
    fresh=1
  fi
  plan_fn "sudo -u postgres psql -c \"ALTER SYSTEM SET listen_addresses = 'localhost'\"   (the database listens on this machine only)" pg_set_listen
  [ "$TSDB" = 1 ] && plan_fn "sudo -u postgres psql -c \"ALTER SYSTEM SET shared_preload_libraries = 'timescaledb'\"   (appended to any value already there)" pg_set_preload
  if [ "$OS" = wsl2 ]; then plan_add service postgresql restart; else plan_add systemctl enable postgresql; plan_add systemctl restart postgresql; fi
  plan_fn "wait until pg_isready answers on localhost:5432" pg_wait
  [ "$fresh" = 0 ] && note "PostgreSQL $PGV$([ "$TSDB" = 1 ] && echo ' and TimescaleDB') packages are already installed; only the settings below are (re)asserted"
  sudoize_plan
  plan_run "PostgreSQL"
}

# step C: the service account, its folders, and the helper scripts the units call
server_account() {
  step "C. Service account and folders"
  plan_reset
  local me grp p
  me="$(id -un)"; grp="$(id -gn)"
  if ! id "$SVC_USER" >/dev/null 2>&1; then
    plan_add useradd --system --user-group --home-dir "$FD_HOME" --no-create-home --shell /usr/sbin/nologin "$SVC_USER"
  fi
  plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME"
  for p in datafeeder newsfeeder eventhub analysts registrar; do
    case "$p" in datafeeder) [ $SKIP_DF -eq 1 ] && continue ;; newsfeeder) [ $SKIP_NF -eq 1 ] && continue ;;
      eventhub) [ $SKIP_EH -eq 1 ] && continue ;; analysts) [ $SKIP_AN -eq 1 ] && continue ;; registrar) [ $SKIP_RG -eq 1 ] && continue ;; esac
    plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/$p"
    plan_add install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/$p/secrets"
  done
  plan_add install -d -m 755 -o "$me" -g "$grp" "$FEEDERS_DIR"
  plan_add install -d -m 755 "$LIBDIR"
  for p in backup.sh restore.sh verify.sh tokencheck.sh sqlite_backup.py pgrun.py mkdsn.py; do
    plan_add install -m 755 "$DEPLOY_DIR/$p" "$LIBDIR/$p"
  done
  sudoize_plan
  plan_run "service account and folders"
}

# step D: roles with the projects' DBA scripts, run by the PostgreSQL superuser; DSN files in each secrets dir (mode 600)
dba_script() { printf '%s/%s/scripts/create_pg_role.sql' "$FEEDERS_DIR" "$1"; }
pg_read_pw() {   # asks twice-free: psql asked for it already; we need it once more to write the DSN file; verified by connecting
  local tries=0 pw=""
  while [ $tries -lt 3 ]; do
    ask_secret "Type that same password once more, hidden (it goes into the mode-600 DSN file and is checked by connecting):"; pw="$REPLY"
    if [ -n "$pw" ] && PGHOST="${PG_HOST:-localhost}" PGPORT="${PG_PORT:-5432}" PGUSER="$1" PGDATABASE="$2" PGPASSWORD="$pw" psql -X -At -c 'select 1' >/dev/null 2>&1; then
      PG_PASS="$pw"; return 0
    fi
    note "that password does not connect as role $1; try again"; tries=$((tries + 1))
  done
  PG_PASS=""; return 1
}
pg_make_role() {   # pg_make_role PROJECT(DataFeeder|NewsFeeder) DBNAME LOWER
  local proj="$1" db="$2" low="$3" script sec dsn dsnt extra=()
  script="$(dba_script "$proj")"; sec="$FD_HOME/$low/secrets"; dsn="$sec/pg.dsn"; dsnt="$sec/pg-test.dsn"
  [ -f "$script" ] || die "$script not found: the $proj checkout must exist before the roles are made"
  [ "$proj" = DataFeeder ] && [ "$TSDB" = 1 ] && extra=(-v with_timescaledb=1)
  local have=0; svc_test -f "$dsn" && have=1
  local pwflag=(); [ "$have" = 0 ] && pwflag=(-v set_password=1)
  [ "$have" = 0 ] && note "$proj: psql will now ask you for a password for the new role '$db' (hidden, typed twice)"
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "role=$db" -v "dbname=$db" ${pwflag[@]+"${pwflag[@]}"} ${extra[@]+"${extra[@]}"} -f - < "$script" || die "the DBA script failed for $db"
  # throwaway database for the test suites: same role, never the production database
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "role=$db" -v "dbname=${db}_test" ${extra[@]+"${extra[@]}"} -f - < "$script" || die "the DBA script failed for ${db}_test"
  if [ "$have" = 0 ]; then
    pg_read_pw "$db" "$db" || die "could not confirm the password for $db; re-run: it will ask again"
    printf '%s' "$PG_PASS" | sudo -u "$SVC_USER" "$LIBDIR/mkdsn.py" --role "$db" --out "$dsn:$db" --out "$dsnt:${db}_test" >/dev/null || die "could not write the DSN files"
    PG_PASS=""
    note "$proj: DSN files written (mode 600, not shown): $dsn and $dsnt"
  else
    note "$proj: $dsn already exists (kept); grants re-asserted"
    if ! svc_test -f "$dsnt"; then note "WARNING: $dsnt is missing; verify cannot run the test suite until it exists (remove $dsn to be asked for the password again)"; fi
  fi
}
# The Registrar has FOUR roles in one database (owner, app, ro, predictor), made by its own scripts/create_pg_role.sql.
# After the script, each role's password is asked once more (hidden), verified by connecting, and written to two mode-600
# KEY=VALUE files by deploy/mkdsn.py: secrets/db.env (REGISTRAR_OWNER_DSN, REGISTRAR_DSN, REGISTRAR_RO_DSN, REGISTRAR_PREDICTOR_DSN)
# and secrets/test.env (REGISTRAR_TEST_{OWNER,APP,RO,PREDICTOR}_DSN, database <db>_test). No password is in an argument list or a file but those.
rg_write_dsns() {   # rg_write_dsns SECRETS_DIR DBNAME
  local sec="$1" db="$2" r role var tvar mk
  if [ "$SERVER" = 1 ]; then mk=(sudo -u "$SVC_USER" "$LIBDIR/mkdsn.py"); else mk=("$PY" "$DEPLOY_DIR/mkdsn.py"); fi
  for r in registrar_owner:REGISTRAR_OWNER_DSN:REGISTRAR_TEST_OWNER_DSN registrar_app:REGISTRAR_DSN:REGISTRAR_TEST_APP_DSN \
           registrar_ro:REGISTRAR_RO_DSN:REGISTRAR_TEST_RO_DSN predictor_app:REGISTRAR_PREDICTOR_DSN:REGISTRAR_TEST_PREDICTOR_DSN; do
    role="${r%%:*}"; var="${r#*:}"; tvar="${var#*:}"; var="${var%%:*}"
    note "Registrar: now the password of role '$role' again"
    pg_read_pw "$role" "$db" || die "could not confirm the password for $role; re-run: it will ask again"
    printf '%s' "$PG_PASS" | "${mk[@]}" --role "$role" --host "${PG_HOST:-localhost}" --port "${PG_PORT:-5432}" \
      --env-out "$sec/db.env:$var:$db" --env-out "$sec/test.env:$tvar:${db}_test" >/dev/null || die "could not write the DSN files"
    PG_PASS=""
  done
  note "Registrar: db.env and test.env written (mode 600, not shown) in $sec"
}
pg_make_registrar() {   # server path: pg_make_registrar DBNAME
  local db="$1" script sec have=0 pwflag=()
  script="$(dba_script Registrar)"; sec="$FD_HOME/registrar/secrets"
  [ -f "$script" ] || die "$script not found: the Registrar checkout must exist before its roles are made"
  svc_test -f "$sec/db.env" && have=1
  [ "$have" = 0 ] && pwflag=(-v set_password=1)
  [ "$have" = 0 ] && note "Registrar: psql will now ask you for the passwords of four roles (hidden, each typed twice)"
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" ${pwflag[@]+"${pwflag[@]}"} -f - < "$script" || die "the DBA script failed for $db"
  # throwaway database for the test suite: same four roles, never the production database
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "dbname=${db}_test" -f - < "$script" || die "the DBA script failed for ${db}_test"
  if [ "$have" = 0 ]; then rg_write_dsns "$sec" "$db"
  else
    note "Registrar: $sec/db.env already exists (kept); grants re-asserted"
    svc_test -f "$sec/test.env" || note "WARNING: $sec/test.env is missing; verify cannot run the Registrar test suite until it exists (remove db.env to be asked for the passwords again)"
  fi
}
pg_registrar_local() {   # non-server path: the same four roles, made by a PostgreSQL superuser through psql (no sudo)
  local sec="$1" db="$PG_DB_RG" script="$FEEDERS_DIR/Registrar/scripts/create_pg_role.sql" h="${PG_HOST:-localhost}" pt="${PG_PORT:-5432}"
  if [ -e "$sec/db.env" ]; then note "Registrar: $sec/db.env already exists (kept; no roles are touched)"; return 0; fi
  note "Registrar: psql runs scripts/create_pg_role.sql as the superuser '$PG_ADMIN' on $h:$pt and asks for four passwords (hidden, each typed twice)"
  must_have "$script"
  run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" -v set_password=1 -f "$script"
  run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=${db}_test" -f "$script"
  if [ "$DRY" -eq 1 ]; then note "(dry run) then each role's password is asked once more and written to $sec/db.env and test.env (mode 600)"; return 0; fi
  ( umask 077; mkdir -p "$sec" )
  rg_write_dsns "$sec" "$db"
}
server_roles() {
  step "D. PostgreSQL roles (least privilege: one per feeder, four for the Registrar)"
  plan_reset
  say "   Each role is made by the project's own scripts/create_pg_role.sql, run as the PostgreSQL superuser: LOGIN only, no CREATEDB/CREATEROLE,"
  say "   CONNECT+CREATE on its own database; a second database <db>_test is made for the test suites (the role is the same)."
  [ $SKIP_DF -eq 0 ] && plan_fn "sudo -u postgres psql -v role=$PG_DB_DF -v dbname=$PG_DB_DF -v set_password=1$([ "$TSDB" = 1 ] && echo ' -v with_timescaledb=1') -f DataFeeder/scripts/create_pg_role.sql   (then the same for ${PG_DB_DF}_test)" "pg_make_role DataFeeder $PG_DB_DF datafeeder"
  [ $SKIP_NF -eq 0 ] && plan_fn "sudo -u postgres psql -v role=$PG_DB_NF -v dbname=$PG_DB_NF -v set_password=1 -f NewsFeeder/scripts/create_pg_role.sql   (then the same for ${PG_DB_NF}_test)" "pg_make_role NewsFeeder $PG_DB_NF newsfeeder"
  [ $SKIP_RG -eq 0 ] && plan_fn "sudo -u postgres psql -v dbname=$PG_DB_RG -v set_password=1 -f Registrar/scripts/create_pg_role.sql   (four roles registrar_owner, registrar_app, registrar_ro, predictor_app, four hidden password prompts; then the same for ${PG_DB_RG}_test)" "pg_make_registrar $PG_DB_RG"
  if [ "$DRY" -eq 0 ] && [ "$YES" -eq 1 ]; then die "creating the roles asks for passwords on the terminal (psql's hidden prompt); run without --yes for this step"; fi
  plan_run "PostgreSQL roles"
}

# ---------------------------------------------------------------------------------------------------------------
# systemd
UNITS_SVC="eventhub datafeeder newsfeeder waker"
render_unit() {   # render_unit TEMPLATE DEST
  sed -e "s#@FINDAEMON_HOME@#$FD_HOME#g" -e "s#@CODE_DIR@#$FEEDERS_DIR#g" -e "s#@USER@#$SVC_USER#g" \
      -e "s#@BACKUP_DIR@#$BACKUP_DIR#g" -e "s#@BACKUP_CALENDAR@#$BACKUP_CAL#g" -e "s#@SCAN_CALENDAR@#$SCAN_CAL#g" \
      -e "s#@TOKEN_WINDOW_DAYS@#${TOKEN_DAYS:-0}#g" "$1" > "$2"
}
unit_wanted() {   # does this unit apply with the chosen --skip flags?
  case "$1" in
    eventhub) [ $SKIP_EH -eq 0 ] ;; datafeeder) [ $SKIP_DF -eq 0 ] ;; newsfeeder) [ $SKIP_NF -eq 0 ] ;;
    waker) [ $SKIP_AN -eq 0 ] && [ $SKIP_EH -eq 0 ] ;;
  esac
}
server_systemd() {
  step "E. systemd units"
  plan_reset
  local u files="" f
  case "$FEEDERS_DIR" in /home/*|/root/*) die "systemd units run with ProtectHome=yes: put the checkouts outside /home (the default /opt/findaemon), not $FEEDERS_DIR" ;; esac
  case "$FD_HOME" in /home/*|/root/*) die "the data home must be outside /home for the units (the default /var/lib/findaemon)" ;; esac
  mkdir -p "$WORK/units"
  for u in $UNITS_SVC; do unit_wanted "$u" && { render_unit "$DEPLOY_DIR/systemd/findaemon-$u.service" "$WORK/units/findaemon-$u.service"; files="$files findaemon-$u.service"; }; done
  render_unit "$DEPLOY_DIR/systemd/findaemon.target" "$WORK/units/findaemon.target"; files="$files findaemon.target"
  if [ -n "$BACKUP_DIR" ]; then
    for f in findaemon-backup.service findaemon-backup.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
    plan_add install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$BACKUP_DIR"
    plan_add install -d -m 755 /etc/findaemon
    if [ -n "$OFFBOX_CMD" ]; then
      printf '%s\n' "$OFFBOX_CMD" > "$WORK/offbox.cmd"; chmod 600 "$WORK/offbox.cmd"
      plan_add install -m 640 -o root -g "$SVC_USER" "$WORK/offbox.cmd" /etc/findaemon/offbox.cmd
      note "off-box command: stored in /etc/findaemon/offbox.cmd (root:$SVC_USER, mode 640), not in any unit, not shown here"
    fi
  fi
  if [ -n "$SCAN_CAL" ] && unit_wanted waker; then
    for f in findaemon-scan.service findaemon-scan.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
  fi
  if [ -n "$TOKEN_DAYS" ]; then
    for f in findaemon-tokencheck.service findaemon-tokencheck.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
  fi
  for f in $files; do plan_add install -m 644 -o root -g root "$WORK/units/$f" "$UNIT_DIR/$f"; done
  plan_add systemctl daemon-reload
  local en="findaemon.target"
  for u in $UNITS_SVC; do unit_wanted "$u" && en="$en findaemon-$u.service"; done
  case "$files" in *findaemon-backup.timer*) en="$en findaemon-backup.timer" ;; esac
  case "$files" in *findaemon-scan.timer*) en="$en findaemon-scan.timer" ;; esac
  case "$files" in *findaemon-tokencheck.timer*) en="$en findaemon-tokencheck.timer" ;; esac
  # shellcheck disable=SC2086
  plan_add systemctl enable $en
  if [ "$START" = 1 ]; then
    # shellcheck disable=SC2086
    plan_add systemctl start findaemon.target $(printf '%s\n' $en | grep '\.timer$' | tr '\n' ' ')
  else
    note "units are enabled but NOT started (add --start, or: sudo systemctl start findaemon.target)"
  fi
  sudoize_plan
  plan_run "systemd units"
  if [ -z "$BACKUP_DIR" ]; then note "no backup timer: pass --backup-dir DIR to get one (no default)"; fi
  if [ -z "$SCAN_CAL" ]; then note "no scan timer: pass --scan-calendar 'EXPR' (systemd OnCalendar) when you want one (no default)"; fi
}

ALL_UNITS="findaemon-backup.timer findaemon-scan.timer findaemon-tokencheck.timer findaemon.target findaemon-waker.service findaemon-newsfeeder.service findaemon-datafeeder.service findaemon-eventhub.service findaemon-backup.service findaemon-scan.service findaemon-tokencheck.service"
server_remove() {
  step "Remove the systemd units (data, users, backups and secrets are NOT touched)"
  plan_reset
  local u present=""
  for u in $ALL_UNITS; do
    if [ "$DRY" -eq 1 ] || [ -f "$UNIT_DIR/$u" ]; then present="$present $u"; fi
  done
  [ -n "$present" ] || { note "no findaemon units are installed"; return 0; }
  for u in $present; do
    case "$u" in *.service) case "$u" in findaemon-backup.service|findaemon-scan.service|findaemon-tokencheck.service) continue ;; esac ;; esac
    plan_add systemctl disable --now "$u"
  done
  for u in $present; do plan_add rm -f "$UNIT_DIR/$u"; done
  plan_add systemctl daemon-reload
  plan_add systemctl reset-failed
  sudoize_plan
  plan_run "removing the units"
  note "kept: the user $SVC_USER, $FD_HOME (data, secrets), the backup folder, /etc/findaemon, $LIBDIR"
  note "(unit files are configuration this installer wrote; they are the only files removed)"
}
