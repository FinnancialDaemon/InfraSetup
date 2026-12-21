# shellcheck shell=bash
# Ubuntu server path for setup.sh (sourced, not run): detection, apt prerequisites, PostgreSQL + TimescaleDB, the service
# account and its folders, the least-privilege PostgreSQL roles (the projects' own DBA scripts), systemd units and removal.
# Bash 3.2 compatible. Uses setup.sh's helpers (run, say, note, step, ask, yesno, die) and variables.
#
# Every step that needs administrator rights is first QUEUED (plan_add), then shown as a numbered list, and runs only after you
# approve it (or --approve-sudo is given). With --dry-run the list is shown and nothing runs.

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBDIR="${SRV_PREFIX:-/opt/FinnDaemon}/share/libexec"   # the helper scripts live inside the prefix (share/libexec)
UNIT_DIR="${INFRA_UNIT_DIR:-/etc/systemd/system}"   # INFRA_UNIT_DIR: for the tests only
PLAN_DESC=(); PLAN_CMD=()

SUDOERS_DIR="${INFRA_SUDOERS_DIR:-/etc/sudoers.d}"   # INFRA_SUDOERS_DIR: for the tests only
ud_s11_files() {
  local o="$DEPLOY_DIR/operator" d="$LIBDIR/operator" h
  sudo install -m 644 "$o/policy.py" "$o/policy.toml" "$d/" || return 1
  sudo install -m 644 "$DEPLOY_DIR/../agents/server-operator.md" "$d/server-operator.md" || return 1
  h="$(shasum -a 256 "$o/policy.toml" | cut -d' ' -f1)"; printf '%s  policy.toml\n' "$h" > "$WORK/policy.toml.sha256"
  sudo install -m 644 "$WORK/policy.toml.sha256" "$d/policy.toml.sha256" || return 1
  sudo install -m 755 "$DEPLOY_DIR/../bin/server-operator" "$PFX/bin/server-operator"
}
ud_s11_sudoers() {   # the whitelist is a file in the prefix (root-owned); /etc/sudoers.d only holds a link to it
  local f="$WORK/finndaemon-sysop.sudoers"
  "$PY" "$DEPLOY_DIR/operator/policy.py" sudoers --policy "$DEPLOY_DIR/operator/policy.toml" --user "$SYSOP_USER" > "$f" || return 1
  visudo -cf "$f" >/dev/null || { echo "the generated sudoers file did not pass visudo -cf: nothing was installed" >&2; return 1; }
  sudo install -m 440 -o root -g "$ROOT_GRP" "$f" "$PFX/share/sudoers/finndaemon-sysop" || return 1
  sudo ln -sfn "$SRV_LINK/share/sudoers/finndaemon-sysop" "$SUDOERS_DIR/finndaemon-sysop"
}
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
  [ "$UB_ID" = ubuntu ] || die "the server path (and the wsl profile) supports Ubuntu 22.04 or 24.04 (this is '${UB_ID:-unknown}'); use --postgres existing and your own service setup"
  case "$UB_VERSION" in 22.04|24.04) ;; *) die "Ubuntu $UB_VERSION is not supported; use an LTS: 22.04 or 24.04" ;; esac
  note "Ubuntu $UB_VERSION ($UB_CODENAME)"
  if [ "$UB_VERSION" = 22.04 ]; then
    note "22.04 ships Python 3.10: Python 3.12 would come from the deadsnakes PPA (asked below)"
  else
    note "24.04 ships Python 3.12 in its own archive"
  fi
  # systemd is probed, not assumed absent on WSL: WSL with systemd=true in /etc/wsl.conf has the runtime folder like any systemd machine
  if [ -d "${INFRA_SYSTEMD_RUNTIME:-/run/systemd/system}" ] || [ "${INFRA_FORCE_SYSTEMD:-}" = 1 ]; then HAVE_SYSTEMD=1; else HAVE_SYSTEMD=0; fi   # INFRA_*: tests only
  note "systemd: $([ "$HAVE_SYSTEMD" = 1 ] && echo running || echo 'not running (fine for --dry-run; --systemd needs it)')"
  case "$UB_VERSION" in 22.04) PG_ARCHIVE_V=14 ;; *) PG_ARCHIVE_V=16 ;; esac   # what the Ubuntu archive itself ships
  PGV="${PG_VERSION_OPT:-${INFRA_PG_VERSION:-$PG_ARCHIVE_V}}"
  local d; d="$(dpkg -l 2>/dev/null | awk '/^ii +postgresql-[0-9]+ /{print $2}' | sed 's/postgresql-//' | sort -n | tail -n 1)" || true
  if [ -n "$d" ] && [ -z "$PG_VERSION_OPT" ]; then PGV="$d"; note "PostgreSQL $PGV is already installed: its version is used for the TimescaleDB package"; fi
}

# step A: apt prerequisites (+ the deadsnakes PPA on 22.04, only if you agree)
server_prereqs() {
  step "A. Prerequisites (apt)"
  plan_reset
  local pkgs="" p
  # PREREQ_EXTRA: the wsl profile adds cron and, when it installs PostgreSQL, the postgresql packages (nothing extra on the server path)
  for p in ca-certificates curl gnupg git python3 python3.12 python3.12-venv ${PREREQ_EXTRA:-}; do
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
  # the wsl profile installing PostgreSQL: a version other than the archive's comes from PGDG (shown and approved like every sudo step)
  if [ "$PROFILE" = wsl ] && [ "$PG_MODE" = install ]; then
    have_pkg "postgresql-$PGV" || PG_FRESH=1
    [ "$PGV" = "$PG_ARCHIVE_V" ] || { say "   PostgreSQL $PGV is not in the Ubuntu $UB_VERSION archive (it ships $PG_ARCHIVE_V): it comes from apt.postgresql.org (PGDG), key pinned with signed-by."; have_pkg "postgresql-$PGV" || plan_pgdg_repo; }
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
      sudo\ *|curl\ *|pg_*|ud_*|command\ *) ;;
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

plan_pgdg_repo() {   # queue the PGDG apt repository (key pinned with signed-by) unless it is configured already
  if [ ! -f /etc/apt/sources.list.d/pgdg.list ]; then
    printf 'deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt %s-pgdg main\n' "$UB_CODENAME" > "$WORK/pgdg.list"
    plan_add curl -fsSL -o "$WORK/pgdg.asc" https://www.postgresql.org/media/keys/ACCC4CF8.asc
    plan_add install -d -m 755 /usr/share/postgresql-common/pgdg
    plan_add install -m 644 "$WORK/pgdg.asc" /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc
    plan_add install -m 644 "$WORK/pgdg.list" /etc/apt/sources.list.d/pgdg.list
  fi
}

server_postgres() {
  step "B. PostgreSQL $PGV$([ "$TSDB" = 1 ] && echo ' + TimescaleDB') (PGDG apt repository)"
  plan_reset
  say "   Sources: apt.postgresql.org (PostgreSQL Global Development Group)$([ "$TSDB" = 1 ] && echo ' and packagecloud.io/timescale (Timescale, Inc.)'). Keys are pinned per repository with signed-by."
  local fresh=0 pgfresh=0
  if ! have_pkg "postgresql-$PGV"; then
    plan_pgdg_repo
    plan_add apt-get update
    plan_add apt-get install -y "postgresql-$PGV" "postgresql-client-$PGV"
    fresh=1; pgfresh=1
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
  # ON DEMAND is the default: PostgreSQL is started now (the roles need it) but not enabled at boot; --postgres-boot keeps the old behaviour.
  # Without systemd (WSL) `service` is used. Start it later with: bin/finndaemon pg start
  if [ "$HAVE_SYSTEMD" = 0 ]; then plan_add service postgresql restart
  elif [ "$PG_BOOT" = 1 ]; then plan_add systemctl enable postgresql; plan_add systemctl restart postgresql
  else
    plan_add systemctl restart postgresql
    [ "$pgfresh" = 1 ] && plan_add systemctl disable postgresql   # only the installation this run made: an existing one keeps its boot behaviour
  fi
  plan_fn "wait until pg_isready answers on localhost:5432" pg_wait
  if [ "$PG_BOOT" = 0 ] && [ "$HAVE_SYSTEMD" = 1 ]; then
    if [ "$pgfresh" = 1 ]; then note "PostgreSQL stays on demand: it is NOT enabled at boot, so after a reboot start it first (bin/finndaemon pg start) or the finndaemon units that need it fail; --postgres-boot changes that"
    else note "PostgreSQL $PGV was already installed: whether it starts at boot is left untouched (not disabled here). If it does not start at boot, the finndaemon units that need it fail after a reboot until you start it (bin/finndaemon pg start)"; fi
  fi
  [ "$fresh" = 0 ] && note "PostgreSQL $PGV$([ "$TSDB" = 1 ] && echo ' and TimescaleDB') packages are already installed; only the settings below are (re)asserted"
  sudoize_plan
  plan_run "PostgreSQL"
}

# step D: roles with the projects' DBA scripts, run by the PostgreSQL superuser; DSN files in each secrets dir (mode 600)
dba_script() { printf '%s/%s/scripts/create_pg_role.sql' "$FEEDERS_DIR" "$1"; }
pg_admin_stdin() {   # the SQL on stdin, as the PostgreSQL superuser the calling step uses (PG_ADMIN_VIA: sudo = `sudo -u postgres`, psql = $PG_ADMIN over the network or socket)
  if [ "${PG_ADMIN_VIA:-sudo}" = sudo ]; then sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -f -
  else psql -X -q -h "${PG_ADMIN_HOST:-${PG_HOST:-localhost}}" -p "${PG_PORT:-5432}" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -f -; fi
}
pg_read_pw() {   # asks twice-free: psql asked for it already; we need it once more to write the DSN file; verified by connecting
  local tries=0 pw=""
  if [ "${GENPW:-0}" = 1 ]; then   # --generate-passwords: a random password, set as a SCRAM verifier through psql's stdin (deploy/pwgen.py), then proven by connecting like a typed one
    pw="$(python3 "$DEPLOY_DIR/pwgen.py" gen)" && [ -n "$pw" ] || { note "could not generate a password for role $1"; PG_PASS=""; return 1; }
    printf '%s' "$pw" | python3 "$DEPLOY_DIR/pwgen.py" alter "$1" | pg_admin_stdin >/dev/null || { note "could not set the generated password of role $1"; PG_PASS=""; return 1; }
    if PGHOST="${PG_HOST:-localhost}" PGPORT="${PG_PORT:-5432}" PGUSER="$1" PGDATABASE="$2" PGPASSWORD="$pw" psql -X -At -c 'select 1' >/dev/null 2>&1; then PG_PASS="$pw"; return 0; fi
    note "the generated password does not connect as role $1"; PG_PASS=""; return 1
  fi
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
  PG_ADMIN_VIA=sudo
  script="$(dba_script "$proj")"; sec="$FD_HOME/$low/secrets"; dsn="$sec/pg.dsn"; dsnt="$sec/pg-test.dsn"
  [ -f "$script" ] || die "$script not found: the $proj checkout must exist before the roles are made"
  [ "$proj" = DataFeeder ] && [ "$TSDB" = 1 ] && extra=(-v with_timescaledb=1)
  local have=0; svc_test -f "$dsn" && have=1
  local pwflag=(); [ "$have" = 0 ] && [ "${GENPW:-0}" != 1 ] && pwflag=(-v set_password=1)
  [ "$have" = 0 ] && { [ "${GENPW:-0}" = 1 ] && note "$proj: a generated password for the new role '$db' (random, never shown or typed)" || note "$proj: psql will now ask you for a password for the new role '$db' (hidden, typed twice)"; }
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
# The Registrar has FIVE roles in one database (owner, app, ro, predictor, release), made by its own scripts/create_pg_role.sql.
# After the script, each role's password is asked once more (hidden), verified by connecting, and written to mode-600 KEY=VALUE files by
# deploy/mkdsn.py: secrets/db.env (REGISTRAR_OWNER_DSN, REGISTRAR_DSN, REGISTRAR_RO_DSN, REGISTRAR_PREDICTOR_DSN), secrets/release.env (ONLY
# REGISTRAR_RELEASE_DSN: the release role is never in db.env, see the Registrar's docs/usage.md 4a) and secrets/test.env
# (REGISTRAR_TEST_{OWNER,APP,RO,PREDICTOR,RELEASE}_DSN, database <db>_test). No password is in an argument list or a file but those.
rg_write_one() {   # rg_write_one SECRETS_DIR DBNAME ROLE VAR FILE TESTVAR : ask one role's password, check it, write its DSN to FILE and the test DSN to test.env
  local sec="$1" db="$2" role="$3" var="$4" file="$5" tvar="$6" mk
  if [ "$SERVER" = 1 ]; then mk=(sudo -u "$SVC_USER" "$LIBDIR/mkdsn.py"); else mk=("$PY" "$DEPLOY_DIR/mkdsn.py"); fi
  note "Registrar: now the password of role '$role' again"
  pg_read_pw "$role" "$db" || die "could not confirm the password for $role; re-run: it will ask again"
  printf '%s' "$PG_PASS" | "${mk[@]}" --role "$role" --host "${PG_HOST:-localhost}" --port "${PG_PORT:-5432}" \
    --env-out "$sec/$file:$var:$db" --env-out "$sec/test.env:$tvar:${db}_test" >/dev/null || die "could not write the DSN files"
  PG_PASS=""
}
rg_write_dsns() {   # rg_write_dsns SECRETS_DIR DBNAME
  local sec="$1" db="$2" r role var tvar file
  for r in registrar_owner:REGISTRAR_OWNER_DSN:REGISTRAR_TEST_OWNER_DSN:db.env registrar_app:REGISTRAR_DSN:REGISTRAR_TEST_APP_DSN:db.env \
           registrar_ro:REGISTRAR_RO_DSN:REGISTRAR_TEST_RO_DSN:db.env predictor_app:REGISTRAR_PREDICTOR_DSN:REGISTRAR_TEST_PREDICTOR_DSN:db.env \
           registrar_release:REGISTRAR_RELEASE_DSN:REGISTRAR_TEST_RELEASE_DSN:release.env; do
    role="${r%%:*}"; r="${r#*:}"; var="${r%%:*}"; r="${r#*:}"; tvar="${r%%:*}"; file="${r#*:}"
    rg_write_one "$sec" "$db" "$role" "$var" "$file" "$tvar"
  done
  note "Registrar: db.env, release.env and test.env written (mode 600, not shown) in $sec"
}
rg_write_release() {   # an install that predates the fifth role: its password is set at psql's hidden prompt by the caller, then its DSN is written here
  rg_write_one "$1" "$2" registrar_release REGISTRAR_RELEASE_DSN release.env REGISTRAR_TEST_RELEASE_DSN
  note "Registrar: release.env written (mode 600, not shown) in $1; REGISTRAR_TEST_RELEASE_DSN added to test.env"
}
pg_make_registrar() {   # server path: pg_make_registrar DBNAME [SECRETS_DIR]  (the Hub passes its own)
  local db="$1" script sec have=0 pwflag=()
  PG_ADMIN_VIA=sudo
  script="$(dba_script Registrar)"; sec="${2:-$FD_HOME/registrar/secrets}"
  [ -f "$script" ] || die "$script not found: the Registrar checkout must exist before its roles are made"
  svc_test -f "$sec/db.env" && have=1
  [ "$have" = 0 ] && [ "${GENPW:-0}" != 1 ] && pwflag=(-v set_password=1)
  [ "$have" = 0 ] && { [ "${GENPW:-0}" = 1 ] && note "Registrar: generated passwords for the FIVE roles (random, never shown or typed)" || note "Registrar: psql will now ask you for the passwords of FIVE roles (hidden, each typed twice)"; }
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" ${pwflag[@]+"${pwflag[@]}"} -f - < "$script" || die "the DBA script failed for $db"
  # throwaway database for the test suite: same five roles, never the production database
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "dbname=${db}_test" -f - < "$script" || die "the DBA script failed for ${db}_test"
  if [ "$have" = 0 ]; then rg_write_dsns "$sec" "$db"
  else
    note "Registrar: $sec/db.env already exists (kept); grants re-asserted"
    if ! svc_test -f "$sec/release.env"; then
      note "Registrar: $sec/release.env is missing (an install from before the fifth role, registrar_release): psql asks for ITS password only (hidden, typed twice); the other four are not touched"
      [ "${GENPW:-0}" = 1 ] || sudo -u postgres psql -X -d postgres -v ON_ERROR_STOP=1 -c '\password registrar_release' || die "could not set the password of registrar_release"
      rg_write_release "$sec" "$db"
    fi
    svc_test -f "$sec/test.env" || note "WARNING: $sec/test.env is missing; verify cannot run the Registrar test suite until it exists (remove db.env to be asked for the passwords again)"
  fi
}
# The personal Registrar of mode C: its OWN database registrar_personal and five roles registrar_personal_owner|app|ro|release|predictor in the one existing
# cluster (the Registrar's role script with -v role_prefix=registrar_personal); db.env (REGISTRAR_OWNER_DSN, REGISTRAR_DSN, REGISTRAR_RO_DSN, REGISTRAR_PREDICTOR_DSN)
# and release.env (REGISTRAR_RELEASE_DSN only), mode 600, never overwritten; no _test database and no test.env.
rg_write_dsns_prefixed() {   # rg_write_dsns_prefixed SECRETS_DIR DBNAME PREFIX
  local sec="$1" db="$2" pre="$3" r role var file mk
  if [ "$SERVER" = 1 ]; then mk=(sudo -u "$SVC_USER" "$LIBDIR/mkdsn.py"); else mk=("$PY" "$DEPLOY_DIR/mkdsn.py"); fi
  for r in owner:REGISTRAR_OWNER_DSN:db.env app:REGISTRAR_DSN:db.env ro:REGISTRAR_RO_DSN:db.env predictor:REGISTRAR_PREDICTOR_DSN:db.env release:REGISTRAR_RELEASE_DSN:release.env; do
    role="${pre}_${r%%:*}"; r="${r#*:}"; var="${r%%:*}"; file="${r#*:}"
    note "Registrar: now the password of role '$role' again"
    pg_read_pw "$role" "$db" || die "could not confirm the password for $role; re-run: it will ask again"
    printf '%s' "$PG_PASS" | "${mk[@]}" --role "$role" --host "${PG_HOST:-localhost}" --port "${PG_PORT:-5432}" --env-out "$sec/$file:$var:$db" >/dev/null || die "could not write the DSN files"
    PG_PASS=""
  done
  note "Registrar: db.env and release.env written (mode 600, not shown) in $sec; database $db, roles ${pre}_owner|app|ro|release|predictor"
}
pg_registrar_personal() {   # mode C: pg_registrar_personal SECRETS_DIR
  local sec="$1" db="$PG_DB_RG" pre="$PG_DB_RG" script="$FEEDERS_DIR/Registrar/scripts/create_pg_role.sql" h="${PG_ADMIN_HOST:-${PG_HOST:-localhost}}" pt="${PG_PORT:-5432}"
  PG_ADMIN_VIA=psql
  if [ -e "$sec/db.env" ] && [ -e "$sec/release.env" ]; then note "Registrar: $sec/db.env and release.env already exist (kept, never overwritten; no roles are touched)"; return 0; fi
  note "Registrar: psql runs scripts/create_pg_role.sql with -v role_prefix=$pre as the superuser '$PG_ADMIN' on $h:$pt (the existing server, no second cluster) and $([ "${GENPW:-0}" = 1 ] || echo 'asks for FIVE passwords (hidden, each typed twice)')$([ "${GENPW:-0}" != 1 ] || echo 'generates FIVE passwords (random, never shown or typed)')"
  must_have "$script"
  run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" -v "role_prefix=$pre" $([ "${GENPW:-0}" = 1 ] || echo -v set_password=1) -f "$script"
  if [ "$DRY" -eq 1 ]; then note "(dry run) then each role's password is asked once more and written to $sec/db.env and release.env (mode 600); registrar --role-prefix registrar_personal_ migrate follows in the Registrar step"; return 0; fi
  ( umask 077; mkdir -p "$sec" )
  rg_write_dsns_prefixed "$sec" "$db" "$pre"
}
pg_registrar_local() {   # non-server path: the same five roles, made by a PostgreSQL superuser through psql (no sudo)
  [ "${PG_PERSONAL:-0}" = 0 ] || { pg_registrar_personal "$1"; return; }
  PG_ADMIN_VIA=psql
  local sec="$1" db="$PG_DB_RG" script="$FEEDERS_DIR/Registrar/scripts/create_pg_role.sql" h="${PG_ADMIN_HOST:-${PG_HOST:-localhost}}" pt="${PG_PORT:-5432}"   # PG_ADMIN_HOST: a socket folder on the wsl profile (peer auth)
  if [ -e "$sec/db.env" ]; then
    if [ -e "$sec/release.env" ]; then note "Registrar: $sec/db.env and release.env already exist (kept; no roles are touched)"; return 0; fi
    note "Registrar: $sec/db.env already exists (kept) but release.env does not (an install from before the fifth role, registrar_release): the script runs again WITHOUT password prompts (idempotent), then psql asks for the release role's password only (hidden, typed twice)"
    must_have "$script"
    run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" -f "$script"
    run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=${db}_test" -f "$script"
    [ "${GENPW:-0}" = 1 ] || run psql -X -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -c '\password registrar_release'
    if [ "$DRY" -eq 1 ]; then note "(dry run) then that password is asked once more and written to $sec/release.env and test.env (mode 600)"; return 0; fi
    rg_write_release "$sec" "$db"; return 0
  fi
  note "Registrar: psql runs scripts/create_pg_role.sql as the superuser '$PG_ADMIN' on $h:$pt and $([ "${GENPW:-0}" = 1 ] || echo 'asks for FIVE passwords (hidden, each typed twice)')$([ "${GENPW:-0}" != 1 ] || echo 'generates FIVE passwords (random, never shown or typed)')"
  must_have "$script"
  run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" $([ "${GENPW:-0}" = 1 ] || echo -v set_password=1) -f "$script"
  run psql -X -q -h "$h" -p "$pt" -U "$PG_ADMIN" -d postgres -v ON_ERROR_STOP=1 -v "dbname=${db}_test" -f "$script"
  if [ "$DRY" -eq 1 ]; then note "(dry run) then each role's password is asked once more and written to $sec/db.env, release.env and test.env (mode 600)"; return 0; fi
  ( umask 077; mkdir -p "$sec" )
  rg_write_dsns "$sec" "$db"
}
pg_make_desk() {   # the Desk's database and its three roles (script in this repository); DSN files: owner and run in desk/ (finndaemon-desk), intake in desk-intake/ (finndaemon)
  local db=desk script="$DEPLOY_DIR/desk_create_pg_roles.sql" sec="$PFX/etc/secrets/desk" isec="$PFX/etc/secrets/desk-intake" r
  PG_ADMIN_VIA=sudo
  [ -f "$script" ] || die "$script not found"
  [ "${GENPW:-0}" = 1 ] && note "Desk: generated passwords for desk_run and desk_intake (random, never shown or typed); desk_owner gets none (yours: set one when you need it)" || note "Desk: psql will now ask you for the passwords of THREE roles (hidden, each typed twice)"
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "dbname=$db" -v owner_role=desk_owner -v intake_role=desk_intake -v run_role=desk_run $([ "${GENPW:-0}" = 1 ] || echo -v set_password=1) -f - < "$script" || die "the Desk DBA script failed"
  sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 -v "dbname=${db}_test" -v owner_role=desk_owner -v intake_role=desk_intake -v run_role=desk_run -f - < "$script" || die "the Desk DBA script failed for ${db}_test"
  for r in run:desk_run; do
    pg_read_pw "${r#*:}" "$db" || die "could not confirm the password for ${r#*:}; re-run: it will ask again"
    printf '%s' "$PG_PASS" | sudo -u "$DESK_USER" "$LIBDIR/mkdsn.py" --role "${r#*:}" --out "$sec/pg_${r%%:*}.dsn:$db" >/dev/null || die "could not write pg_${r%%:*}.dsn"
    PG_PASS=""
  done
  # the intake: its own folder, owned by the service user; the file is KEY=VALUE because the unit loads it with EnvironmentFile (DESK_PG_DSN_INTAKE)
  pg_read_pw desk_intake "$db" || die "could not confirm the password for desk_intake; re-run: it will ask again"
  printf '%s' "$PG_PASS" | sudo -u "$SVC_USER" "$LIBDIR/mkdsn.py" --role desk_intake --env-out "$isec/pg_intake.dsn:DESK_PG_DSN_INTAKE:$db" >/dev/null || die "could not write pg_intake.dsn"
  PG_PASS=""
  note "Desk: pg_owner.dsn is NOT written: it is the DDL owner's connection and the run job (finndaemon-desk) can read everything in $sec; make it yourself where you run the Desk's DDL, outside that folder. pg_run.dsn written (mode 600, not shown) in $sec; pg_intake.dsn (DESK_PG_DSN_INTAKE=..., mode 600, not shown) in $isec. The Desk's tables are made by its own DDL (src/desk/ddl.py): not run here"
}
server_roles() {
  step "D. PostgreSQL roles (least privilege: one per feeder, five for the Registrar)"
  plan_reset
  say "   Each role is made by the project's own scripts/create_pg_role.sql, run as the PostgreSQL superuser: LOGIN only, no CREATEDB/CREATEROLE,"
  say "   CONNECT+CREATE on its own database; a second database <db>_test is made for the test suites (the role is the same)."
  [ $SKIP_DF -eq 0 ] && plan_fn "sudo -u postgres psql -v role=$PG_DB_DF -v dbname=$PG_DB_DF -v set_password=1$([ "$TSDB" = 1 ] && echo ' -v with_timescaledb=1') -f DataFeeder/scripts/create_pg_role.sql   (then the same for ${PG_DB_DF}_test)" "pg_make_role DataFeeder $PG_DB_DF datafeeder"
  [ $SKIP_NF -eq 0 ] && plan_fn "sudo -u postgres psql -v role=$PG_DB_NF -v dbname=$PG_DB_NF -v set_password=1 -f NewsFeeder/scripts/create_pg_role.sql   (then the same for ${PG_DB_NF}_test)" "pg_make_role NewsFeeder $PG_DB_NF newsfeeder"
  [ $SKIP_SC -eq 0 ] && plan_fn "sudo -u postgres psql -v role=$PG_DB_SC -v dbname=$PG_DB_SC -v set_password=1 -f Screener/scripts/create_pg_role.sql   (then the same for ${PG_DB_SC}_test)" "pg_make_role Screener $PG_DB_SC screener"
  [ $SKIP_RG -eq 0 ] && plan_fn "sudo -u postgres psql -v dbname=$PG_DB_RG -v set_password=1 -f Registrar/scripts/create_pg_role.sql   (five roles registrar_owner, registrar_app, registrar_ro, predictor_app, registrar_release, five hidden password prompts; then the same for ${PG_DB_RG}_test)" "pg_make_registrar $PG_DB_RG"
  [ $SKIP_HB -eq 0 ] && plan_fn "sudo -u postgres psql -v dbname=$PG_DB_HB -v set_password=1 -f Registrar/scripts/create_pg_role.sql   (Registrar-Hub: the same script and role names, database $PG_DB_HB; hidden password prompts; then the same for ${PG_DB_HB}_test)" "pg_make_registrar $PG_DB_HB $(printf '%q' "$FD_HOME/registrar-hub/secrets")"
  [ $SKIP_PR -eq 0 ] && plan_fn "sudo -u postgres psql -v role=predictor -v dbname=predictor -v set_password=1 -f Predictor/scripts/create_pg_role.sql   (the Predictor repository's own script, as the feeders; then the same for predictor_test; pg.dsn and pg-test.dsn written to its secrets)" "pg_make_role Predictor predictor predictor"
  [ $SKIP_DK -eq 0 ] && plan_fn "sudo -u postgres psql -v dbname=desk -v owner_role=desk_owner -v intake_role=desk_intake -v run_role=desk_run -v set_password=1 -f deploy/desk_create_pg_roles.sql   (database desk and the three roles, no table; three hidden password prompts; then the same for desk_test); then the password of desk_run once more into $PFX/etc/secrets/desk/pg_run.dsn (mode 600, owned by $DESK_USER, the run job's folder); pg_owner.dsn is NOT written (the run job could read it and connect as the DDL owner: the owner makes it by hand elsewhere); the password of desk_intake into $PFX/etc/secrets/desk-intake/pg_intake.dsn as DESK_PG_DSN_INTAKE=... (mode 600, owned by $SVC_USER; the intake unit loads it with EnvironmentFile)" pg_make_desk
  if [ "$DRY" -eq 0 ] && [ "$YES" -eq 1 ] && [ "${#PLAN_DESC[@]}" -gt 0 ]; then die "creating the roles asks for passwords on the terminal (psql's hidden prompt); run without --yes for this step"; fi
  plan_run "PostgreSQL roles"
}

# ---------------------------------------------------------------------------------------------------------------
# systemd
UNITS_SVC="eventhub datafeeder newsfeeder screener predictor registrar-hub registrar-hub-relay desk proxy waker"
sed_esc() {   # a value for the replacement side of s#..#..#: backslash, & and the delimiter are escaped; a newline is refused (it would add a directive to a root-owned unit)
  case "$1" in *"
"*) die "a value that goes into a unit file contains a newline: refused" ;; esac
  printf '%s' "$1" | sed -e 's/[\\&#]/\\&/g'
}
render_unit() {   # render_unit TEMPLATE DEST
  local a h c sd bd bc sc ds hi ht dr px sr sg sdr ptc psc
  a="$(sed_esc "$UNIT_AN_HOME")"; h="$(sed_esc "$UNIT_HOME")"; c="$(sed_esc "$UNIT_CODE")"; sd="$(sed_esc "${UNIT_SECRETS:-}")"
  bd="$(sed_esc "$BACKUP_DIR")"; bc="$(sed_esc "$BACKUP_CAL")"; sc="$(sed_esc "$SCAN_CAL")"; ds="$(sed_esc "$DESK_USER")"
  hi="$(sed_esc "$HB_ING_CAL")"; ht="$(sed_esc "$HB_TRK_CAL")"; dr="$(sed_esc "$DK_RUN_CAL")"; px="$(sed_esc "$PX_NETS")"
  sr="$(sed_esc "$SC_RUN_CAL")"; sg="$(sed_esc "$SC_GRADE_CAL")"; sdr="$(sed_esc "$SC_DROP_CAL")"; sf="$(sed_esc "$SC_FETCH_CAL")"; ptc="$(sed_esc "${PR_TRAIN_CAL:-}")"; psc="$(sed_esc "${PR_SCORE_CAL:-}")"
  sed -e "s#@ANALYSTS_HOME@#$a#g" -e "s#@FINNDAEMON_HOME@#$h#g" -e "s#@SECRETS_DIR@#$sd#g" -e "s#@CODE_DIR@#$c#g" -e "s#@USER@#$(sed_esc "$SVC_USER")#g" \
      -e "s#@BACKUP_DIR@#$bd#g" -e "s#@BACKUP_CALENDAR@#$bc#g" -e "s#@SCAN_CALENDAR@#$sc#g" \
      -e "s#@TOKEN_WINDOW_DAYS@#${TOKEN_DAYS:-0}#g" \
      -e "s#@DESK_USER@#$ds#g" -e "s#@HUB_INGEST_CALENDAR@#$hi#g" -e "s#@HUB_TRACK_CALENDAR@#$ht#g" -e "s#@DESK_RUN_CALENDAR@#$dr#g" -e "s#@PROXY_ALLOW_NETWORKS@#$px#g" \
      -e "s#@SCREENER_RUN_CALENDAR@#$sr#g" -e "s#@SCREENER_GRADE_CALENDAR@#$sg#g" -e "s#@SCREENER_DROP_CALENDAR@#$sdr#g" -e "s#@SCREENER_FETCH_CALENDAR@#$sf#g" -e "s#@PREDICTOR_TRAIN_CALENDAR@#$ptc#g" -e "s#@PREDICTOR_SCORE_CALENDAR@#$psc#g" "$1" > "$2"
}
unit_wanted() {   # does this unit apply with the chosen --skip flags?
  case "$1" in
    eventhub) [ $SKIP_EH -eq 0 ] ;; datafeeder) [ $SKIP_DF -eq 0 ] ;; newsfeeder) [ $SKIP_NF -eq 0 ] ;; screener) [ $SKIP_SC -eq 0 ] ;; predictor) [ $SKIP_PR -eq 0 ] ;;
    registrar-hub|registrar-hub-relay) [ $SKIP_HB -eq 0 ] ;; desk) [ $SKIP_DK -eq 0 ] ;; proxy) [ $SKIP_PX -eq 0 ] ;;
    waker) [ $SKIP_AN -eq 0 ] && [ $SKIP_EH -eq 0 ] ;;
  esac
}
unit_ready() {   # units that exist but are enabled only when the owner's prerequisite file exists (never a failing unit by our own doing)
  case "$1" in
    registrar-hub-relay) svc_test -f "$FD_HOME/registrar-hub/secrets/eventhub-publish.token" ;;
    desk) svc_test -f "$PFX/etc/secrets/desk-intake/pg_intake.dsn" ;;
    proxy) svc_test -f "$FD_HOME/proxy/proxy.toml" ;;
    *) return 0 ;;
  esac
}
unit_why() { case "$1" in registrar-hub-relay) echo "the EventHub publish token file $FD_HOME/registrar-hub/secrets/eventhub-publish.token (the owner makes it after registering the kinds)" ;; desk) echo "$PFX/etc/secrets/desk-intake/pg_intake.dsn (DESK_PG_DSN_INTAKE=..., mode 600, owner $SVC_USER): written when the Desk roles are made (a run with PostgreSQL), or by the owner" ;; proxy) echo "$FD_HOME/proxy/proxy.toml (the owner writes it)" ;; esac; }
server_systemd() {
  step "E. systemd units (kept in $PFX/share/systemd, registered with systemctl link)"
  modes_unit_vars
  plan_reset
  local u files="" f
  modes_under_home "$FEEDERS_DIR" && die "systemd units run with ProtectHome=yes: put the checkouts outside /home (the default /opt/FinnDaemon/lib), not $FEEDERS_DIR"
  modes_under_home "$FD_HOME" && die "the data home must be outside /home for the units (the default /opt/FinnDaemon/var)"
  mkdir -p "$WORK/units"
  for u in $UNITS_SVC; do unit_wanted "$u" && { render_unit "$DEPLOY_DIR/systemd/finndaemon-$u.service" "$WORK/units/finndaemon-$u.service"; files="$files finndaemon-$u.service"; }; done
  render_unit "$DEPLOY_DIR/systemd/finndaemon.target" "$WORK/units/finndaemon.target"; files="$files finndaemon.target"
  if [ -n "$BACKUP_DIR" ]; then
    for f in finndaemon-backup.service finndaemon-backup.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
    plan_add install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$BACKUP_DIR"
    if [ -n "$OFFBOX_CMD" ]; then
      ( umask 077; printf '%s\n' "$OFFBOX_CMD" > "$WORK/offbox.cmd" )
      plan_add install -m 600 -o "$SVC_USER" -g "$SVC_USER" "$WORK/offbox.cmd" "$PFX/etc/secrets/backup/offbox.cmd"
      note "off-box command: stored in $PFX/etc/secrets/backup/offbox.cmd ($SVC_USER, mode 600), not in any unit, not shown here"
    fi
  fi
  if [ -n "$SCAN_CAL" ] && unit_wanted waker; then
    for f in finndaemon-scan.service finndaemon-scan.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
  fi
  # Screener job timers: D73 (2026-12-20) the calendars have owner-approved defaults; "none" skips one; the service units come with the timer
  for j in run grade drop fetch; do
    cal=""; case "$j" in run) cal="$SC_RUN_CAL" ;; grade) cal="$SC_GRADE_CAL" ;; drop) cal="$SC_DROP_CAL" ;; fetch) cal="$SC_FETCH_CAL" ;; esac
    [ "$cal" = none ] && cal=""
    if [ -n "$cal" ] && unit_wanted screener; then
      for f in finndaemon-screener-$j.service finndaemon-screener-$j.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
    fi
  done
  # Predictor train and score jobs: only for a calendar the owner gave (no default schedule exists); the job service comes with its timer
  for j in train score; do
    cal=""; case "$j" in train) cal="$PR_TRAIN_CAL" ;; score) cal="$PR_SCORE_CAL" ;; esac
    if [ -n "$cal" ] && unit_wanted predictor; then
      for f in finndaemon-predictor-$j.service finndaemon-predictor-$j.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
    fi
  done
  # Hub ingest/track and Desk run: only for a calendar the owner gave (no default schedule); the job service comes with its timer
  for j in "registrar-hub-ingest|$HB_ING_CAL|hub" "registrar-hub-track|$HB_TRK_CAL|hub" "desk-run|$DK_RUN_CAL|desk"; do   # | cannot occur in a calendar (validated)
    jn="${j%%|*}"; jr="${j#*|}"; jcal="${jr%|*}"; jown="${jr##*|}"
    if [ -n "$jcal" ]; then
      case "$jown" in hub) [ $SKIP_HB -eq 0 ] || continue ;; desk) [ $SKIP_DK -eq 0 ] || continue ;; esac
      for f in finndaemon-$jn.service finndaemon-$jn.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
    fi
  done
  if [ -n "$TOKEN_DAYS" ]; then
    for f in finndaemon-tokencheck.service finndaemon-tokencheck.timer; do render_unit "$DEPLOY_DIR/systemd/$f" "$WORK/units/$f"; files="$files $f"; done
  fi
  for f in $files; do plan_add install -m 644 -o root -g root "$WORK/units/$f" "$PFX/share/systemd/$f"; done
  if [ "$DEFER_LINKS" = 1 ]; then
    note "$SRV_LINK points at an older prefix: the units are kept in $PFX/share/systemd but NOT linked, enabled or started now; ./setup.sh upgrade --mode A links them after the flip"
    sudoize_plan; plan_run "systemd units (files only)"; return 0
  fi
  for f in $files; do plan_add systemctl link "$SRV_LINK/share/systemd/$f"; done   # the units stay in the prefix; only the link is outside
  plan_add systemctl daemon-reload
  local en="finndaemon.target"
  for u in $UNITS_SVC; do
    unit_wanted "$u" || continue
    if unit_ready "$u"; then en="$en finndaemon-$u.service"; else note "finndaemon-$u.service is installed but NOT enabled: it waits for $(unit_why "$u")"; fi
  done
  for j in registrar-hub-ingest registrar-hub-track desk-run; do case "$files" in *finndaemon-$j.timer*) en="$en finndaemon-$j.timer" ;; esac; done
  case "$files" in *finndaemon-backup.timer*) en="$en finndaemon-backup.timer" ;; esac
  case "$files" in *finndaemon-scan.timer*) en="$en finndaemon-scan.timer" ;; esac
  for j in run grade drop fetch; do case "$files" in *finndaemon-screener-$j.timer*) en="$en finndaemon-screener-$j.timer" ;; esac; done
  for j in train score; do case "$files" in *finndaemon-predictor-$j.timer*) en="$en finndaemon-predictor-$j.timer" ;; esac; done
  case "$files" in *finndaemon-tokencheck.timer*) en="$en finndaemon-tokencheck.timer" ;; esac
  # shellcheck disable=SC2086
  plan_add systemctl enable $en
  if [ "$START" = 1 ]; then
    # shellcheck disable=SC2086
    plan_add systemctl start finndaemon.target $(printf '%s\n' $en | grep '\.timer$' | tr '\n' ' ')
  else
    note "units are enabled but NOT started (add --start, or: sudo systemctl start finndaemon.target)"
  fi
  sudoize_plan
  plan_run "systemd units"
  if [ -z "$BACKUP_DIR" ]; then note "no backup timer: pass --backup-dir DIR to get one (no default)"; fi
  for j in run grade drop fetch; do case "$j" in run) cal="$SC_RUN_CAL" ;; grade) cal="$SC_GRADE_CAL" ;; drop) cal="$SC_DROP_CAL" ;; fetch) cal="$SC_FETCH_CAL" ;; esac
    [ "$cal" = none ] && cal=""
    if [ $SKIP_SC -eq 0 ] && [ -z "$cal" ]; then note "no Screener $j timer: pass --screener-$j-calendar 'EXPR' (systemd OnCalendar; defaults exist per D73 — 'none' skips one)"; fi; done
  [ $SKIP_PR -eq 0 ] && [ -z "$PR_TRAIN_CAL" ] && note "no Predictor train timer: pass --predictor-train-calendar 'EXPR' (systemd OnCalendar) when you want one (no default; train exits 4 until the owner's settings exist anyway)"
  [ $SKIP_PR -eq 0 ] && [ -z "$PR_SCORE_CAL" ] && note "no Predictor score timer: pass --predictor-score-calendar 'EXPR' (systemd OnCalendar) when you want one (no default)"
  [ $SKIP_HB -eq 0 ] && [ -z "$HB_ING_CAL" ] && note "no Hub ingest timer: pass --hub-ingest-calendar 'EXPR' (systemd OnCalendar) when you want one (no default; ingest refuses until max_filing_lag_sessions is set)"
  [ $SKIP_HB -eq 0 ] && [ -z "$HB_TRK_CAL" ] && note "no Hub track timer: pass --hub-track-calendar 'EXPR' when you want one (no default)"
  [ $SKIP_DK -eq 0 ] && [ -z "$DK_RUN_CAL" ] && note "no Desk run timer: pass --desk-run-calendar 'EXPR' when you want one (no default; the run job refuses until the owner's settings, profile and a dry run exist; a dry run is never scheduled)"
  if [ -z "$SCAN_CAL" ]; then note "no scan timer: pass --scan-calendar 'EXPR' (systemd OnCalendar) when you want one (no default)"; fi
}

ALL_UNITS="finndaemon-predictor.service finndaemon-predictor-train.timer finndaemon-predictor-score.timer finndaemon-predictor-train.service finndaemon-predictor-score.service finndaemon-registrar-hub-ingest.timer finndaemon-registrar-hub-track.timer finndaemon-desk-run.timer finndaemon-registrar-hub.service finndaemon-registrar-hub-relay.service finndaemon-registrar-hub-ingest.service finndaemon-registrar-hub-track.service finndaemon-desk.service finndaemon-desk-run.service finndaemon-proxy.service finndaemon-screener-run.timer finndaemon-screener-grade.timer finndaemon-screener-drop.timer finndaemon-screener-fetch.timer finndaemon-screener.service finndaemon-screener-run.service finndaemon-screener-grade.service finndaemon-screener-drop.service finndaemon-screener-fetch.service finndaemon-backup.timer finndaemon-scan.timer finndaemon-tokencheck.timer finndaemon.target finndaemon-waker.service finndaemon-newsfeeder.service finndaemon-datafeeder.service finndaemon-eventhub.service finndaemon-backup.service finndaemon-scan.service finndaemon-tokencheck.service"
server_remove() {
  step "Remove the systemd units (data, users, backups and secrets are NOT touched)"
  plan_reset
  local u present=""
  for u in $ALL_UNITS; do
    if [ "$DRY" -eq 1 ] || [ -e "$UNIT_DIR/$u" ] || [ -L "$UNIT_DIR/$u" ]; then present="$present $u"; fi
  done
  [ -n "$present" ] || { note "no finndaemon units are installed"; return 0; }
  for u in $present; do
    case "$u" in *.service) case "$u" in finndaemon-backup.service|finndaemon-scan.service|finndaemon-tokencheck.service|finndaemon-predictor-train.service|finndaemon-predictor-score.service|finndaemon-screener-run.service|finndaemon-screener-grade.service|finndaemon-screener-drop.service|finndaemon-screener-fetch.service|finndaemon-registrar-hub-ingest.service|finndaemon-registrar-hub-track.service|finndaemon-desk-run.service) continue ;; esac ;; esac
    plan_add systemctl disable --now "$u"
  done
  for u in $present; do plan_add rm -f "$UNIT_DIR/$u"; done
  plan_add systemctl daemon-reload
  plan_add systemctl reset-failed
  sudoize_plan
  plan_run "removing the units"
  [ $SKIP_S11 -eq 0 ] && note "kept (not removed silently): $SUDOERS_DIR/finndaemon-sysop, the user $SYSOP_USER, $PFX/bin/server-operator, $LIBDIR/operator and the action log; remove them by hand if you want them gone"
  note "kept: the user $SVC_USER, $FD_HOME (data, secrets), the backup folder, $PFX/etc, $LIBDIR"
  note "(unit files are configuration this installer wrote; they are the only files removed)"
}
