#!/usr/bin/env bash
# PostgreSQL for the macOS install (mode C): Homebrew postgresql@N, its normal cluster, left untouched. We only create databases and roles in it.
#   macos_pg.sh [--dry-run] [--approve-brew] [--pg-version N] [--port N] --srv PREFIX [--ws WSPREFIX] --lib CODEDIR [--components "A B ..."] detect | install | roles
#   detect   the Homebrew PostgreSQL formula in use (an installed one wins), or the owner's install steps when there is none (nothing is installed)
#   install  `brew install postgresql@N` ONLY with --approve-brew; without it the steps are printed and nothing runs
#   roles    start the server on demand if it is down (pgdemand.sh, no brew services), then per component the project's own scripts/create_pg_role.sql
#            as the Homebrew superuser (you); the passwords are typed at psql's hidden prompt, asked once more to write the DSN file, never printed.
#            DSN files go to PREFIX/etc/secrets/<component>/ (mode 600, user-owned; an existing file is kept). Components: datafeeder newsfeeder screener
#            predictor registrar-hub desk registrar-personal. The personal Registrar (the Workstation's) gets its OWN database registrar_personal and its
#            own five roles registrar_personal_owner|app|ro|release|predictor in the SAME cluster (the Registrar's role script with
#            -v role_prefix=registrar_personal): roles are cluster-wide and the Hub already owns the plain names. DSN files in WSPREFIX/etc/secrets/registrar/:
#            db.env (REGISTRAR_OWNER_DSN REGISTRAR_DSN REGISTRAR_RO_DSN REGISTRAR_PREDICTOR_DSN) and release.env (REGISTRAR_RELEASE_DSN only), mode 600,
#            never overwritten. No second cluster, no _test database; `registrar migrate` is not run here.
#            RECEIPT: before each component's script runs, every role and database it will create is looked up in the cluster and recorded in
#            PREFIX/etc/install.receipt (mode 600) as `role NAME created|pre-existing` / `database NAME created|pre-existing` (plus `pgport N`). A name
#            already recorded is never rewritten (a re-run does not turn `created` into `pre-existing`, nor the reverse). deploy/uninstall_macos.sh
#            drops only what the receipt says `created`. The scripts below ALTER an existing role and re-grant on an existing database either way.
# Bash 3.2 compatible. Test hooks: INFRA_PG_PASSWORD (a password for the prompts), INFRA_UNAME_S.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DRY=0; APPROVE=0; PGV=""; PORT="${PGPORT:-5432}"; SRV=""; WS="${FINNDAEMON_WS_PREFIX:-$HOME/FinnDaemon}"; LIB=""; COMPS="datafeeder newsfeeder screener predictor registrar-hub desk registrar-personal"; CMD=""
die() { echo "macos_pg: $*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;; --approve-brew) APPROVE=1 ;;
    --pg-version) PGV="${2:-}"; shift ;; --port) PORT="${2:-}"; shift ;;
    --srv) SRV="${2:-}"; shift ;; --ws) WS="${2:-}"; shift ;; --lib) LIB="${2:-}"; shift ;; --components) COMPS="${2:-}"; shift ;;
    detect|install|roles) CMD="$1" ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
[ -n "$CMD" ] || die "a command: detect | install | roles"
case "$PORT" in ''|*[!0-9]*) die "--port takes a number" ;; esac
case "$PGV" in ''|[0-9][0-9]) ;; *) die "--pg-version takes a major version such as 17" ;; esac
run() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }
PGD=("$HERE/pgdemand.sh" --backend brew --port "$PORT"); [ -z "$PGV" ] || PGD+=(--pg-version "$PGV")
USED="$("${PGD[@]}" version 2>/dev/null)"
BP=""; command -v brew >/dev/null 2>&1 && BP="$(brew --prefix 2>/dev/null)"
INSTALLED="$([ -n "$BP" ] && ls -d "$BP"/var/postgresql@* 2>/dev/null | sed 's#.*/postgresql@##' | sort -n | tr '\n' ' ')"
WANT="${PGV:-17}"
install_steps() {
  echo "PostgreSQL is not installed through Homebrew here. Your steps (nothing is run for you):"
  echo "  brew install postgresql@$WANT"
  echo "  then re-run, or start it on demand with:  bin/finndaemon pg start"
  echo "  (or pass --approve-brew to setup.sh to let it run the first command)"
}
case "$CMD" in
  detect)
    if [ -n "$INSTALLED" ]; then echo "PostgreSQL (Homebrew): installed majors: ${INSTALLED}-> using postgresql@$USED (an installed or running one is never replaced)"; exit 0; fi
    install_steps; exit 1 ;;
  install)
    if [ -n "$INSTALLED" ]; then echo "PostgreSQL (Homebrew) postgresql@${USED} is already installed: nothing to install"; exit 0; fi
    [ -n "$BP" ] || die "Homebrew was not found; install it first (https://brew.sh), then brew install postgresql@$WANT"
    if [ "$APPROVE" != 1 ]; then install_steps; echo "not installed: --approve-brew was not given"; exit 1; fi
    run brew install "postgresql@$WANT" || die "brew install failed"
    exit 0 ;;
esac
# ---- roles ---------------------------------------------------------------------------------------------------------------------------------
[ -n "$SRV" ] && [ -n "$LIB" ] || die "roles needs --srv PREFIX and --lib CODEDIR"
if [ -z "$INSTALLED" ]; then
  install_steps
  if [ "$DRY" -eq 1 ]; then echo "(dry run) once PostgreSQL is installed the roles below would be made"; INSTALLED="$WANT"; USED="$WANT"; else die "no PostgreSQL to make roles in"; fi
fi
ADMIN="$(id -un)"; DEPLOY="$HERE"
# Homebrew's versioned postgresql@N formulae are keg-only: their psql is not on PATH
PSQL=psql; [ -n "$BP" ] && [ -x "$BP/opt/postgresql@$USED/bin/psql" ] && PSQL="$BP/opt/postgresql@$USED/bin/psql"
[ -z "$BP" ] || [ ! -d "$BP/opt/postgresql@$USED/bin" ] || PATH="$BP/opt/postgresql@$USED/bin:$PATH"
PSQLA=("$PSQL" -X -q -h localhost -p "$PORT" -U "$ADMIN" -d postgres -v ON_ERROR_STOP=1)
WAS_UP=0; "$HERE/pgdemand.sh" --backend brew --port "$PORT" status >/dev/null 2>&1 && WAS_UP=1
run "${PGD[@]}" start || die "PostgreSQL did not start"
# a server started here is recorded as ours, so `finndaemon stop` stops it and does not leave it running
if [ "$WAS_UP" = 0 ] && [ "$DRY" -eq 0 ] && [ -d "$SRV/var/run" ]; then : > "$SRV/var/run/postgres.started"; fi
RECEIPT="$SRV/etc/install.receipt"
pg_has() {   # pg_has role|database NAME: 0 = it exists in the cluster, 1 = it does not; a cluster that cannot be asked stops the install (nothing is guessed)
  local sql out
  case "$2" in ''|*[!a-z0-9_]*) die "will not look up a name with unexpected characters: $2" ;; esac
  if [ "$1" = role ]; then sql="select 1 from pg_roles where rolname = '$2'"; else sql="select 1 from pg_database where datname = '$2'"; fi
  out="$("${PSQLA[@]}" -At -c "$sql")" || die "could not ask PostgreSQL whether $1 $2 exists: stopped before the DBA script (nothing was recorded or changed for it)"
  [ "$out" = 1 ]
}
receipt_note() {   # receipt_note role:NAME|database:NAME ...: record created / pre-existing BEFORE the script that may create it (a name already recorded keeps its first record)
  local t k n st
  if [ "$DRY" -eq 1 ]; then for t in "$@"; do echo "(dry run) would look up ${t%%:*} ${t#*:} and record created or pre-existing in $RECEIPT"; done; return 0; fi
  [ -d "$SRV/etc" ] || die "$SRV/etc is missing: cannot write $RECEIPT"
  [ -f "$RECEIPT" ] || ( umask 077; { echo "# finndaemon install receipt: what this install created in PostgreSQL versus found already there (deploy/uninstall_macos.sh drops only 'created')"; echo "pgport $PORT"; } > "$RECEIPT" ) || die "could not write $RECEIPT"
  for t in "$@"; do
    k="${t%%:*}"; n="${t#*:}"
    grep -q "^$k $n " "$RECEIPT" && continue
    if pg_has "$k" "$n"; then st=pre-existing; else st=created; fi
    echo "$k $n $st" >> "$RECEIPT" || die "could not write $RECEIPT"
  done
  chmod 600 "$RECEIPT"
}
ask_pw() {   # ask_pw ROLE DB: the password once more (hidden), proven by connecting; sets PW
  local tries=0 pw=""
  while [ "$tries" -lt 3 ]; do
    if [ -n "${INFRA_PG_PASSWORD:-}" ]; then pw="$INFRA_PG_PASSWORD"
    else printf 'Type the same password of role %s once more, hidden (it goes into a mode-600 DSN file): ' "$1" >&2; IFS= read -r -s pw </dev/tty; echo >&2; fi
    if [ -n "$pw" ] && PGPASSWORD="$pw" "$PSQL" -X -At -h localhost -p "$PORT" -U "$1" -d "$2" -c 'select 1' >/dev/null 2>&1; then PW="$pw"; return 0; fi
    echo "that password does not connect as role $1; try again" >&2; tries=$((tries + 1))
  done
  PW=""; return 1
}
mkdsn() { local role="$1"; shift; printf '%s' "$PW" | python3 "$DEPLOY/mkdsn.py" --role "$role" --host localhost --port "$PORT" "$@" >/dev/null || die "could not write the DSN file(s) of $role"; PW=""; }
one_role() {   # one_role COMPONENT PROJECT NAME: role and database NAME (the project's script), DSNs pg.dsn and pg-test.dsn
  local c="$1" proj="$2" n="$3" sec="$SRV/etc/secrets/$1" script="$LIB/$2/scripts/create_pg_role.sql" have=0 pw=()
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found: the $proj checkout must exist first"
  [ -f "$sec/pg.dsn" ] && have=1
  receipt_note "role:$n" "database:$n" "database:${n}_test"
  [ "$have" = 0 ] && pw=(-v set_password=1) && echo "$proj: psql will ask for a password for the new role '$n' (hidden, typed twice)"
  run "${PSQLA[@]}" -v "role=$n" -v "dbname=$n" ${pw[@]+"${pw[@]}"} -f "$script" || die "the DBA script failed for $n"
  run "${PSQLA[@]}" -v "role=$n" -v "dbname=${n}_test" -f "$script" || die "the DBA script failed for ${n}_test"
  if [ "$have" = 0 ]; then
    if [ "$DRY" -eq 1 ]; then echo "(dry run) then the password is asked once more and written to $sec/pg.dsn and pg-test.dsn (mode 600)"; return 0; fi
    ask_pw "$n" "$n" || die "could not confirm the password for $n; re-run: it asks again"
    mkdsn "$n" --out "$sec/pg.dsn:$n" --out "$sec/pg-test.dsn:${n}_test"; echo "$proj: DSN files written (mode 600, not shown) in $sec"
  else echo "$proj: $sec/pg.dsn already exists (kept); grants re-asserted"; fi
}
hub_roles() {   # the Registrar's five roles in database registrar_hub; db.env, release.env, test.env (written together, only when all five passwords were confirmed)
  local db=registrar_hub sec="$SRV/etc/secrets/registrar-hub" script="$LIB/Registrar/scripts/create_pg_role.sql" have=0 pw=() r role var tvar file tmp
  [ -f "$sec/db.env" ] && [ -f "$sec/release.env" ] && [ -f "$sec/test.env" ] && have=1
  receipt_note role:registrar_owner role:registrar_app role:registrar_ro role:predictor_app role:registrar_release role:registrar_filer role:registrar_tracker "database:$db" "database:${db}_test"
  [ "$have" = 0 ] && pw=(-v set_password=1) && echo "Registrar-Hub: psql will ask for the passwords of FIVE roles (hidden, each typed twice)"
  run "${PSQLA[@]}" -v "dbname=$db" ${pw[@]+"${pw[@]}"} -f "$script" || die "the DBA script failed for $db"
  run "${PSQLA[@]}" -v "dbname=${db}_test" -f "$script" || die "the DBA script failed for ${db}_test"
  if [ "$have" = 1 ]; then echo "Registrar-Hub: $sec/db.env, release.env and test.env already exist (kept); grants re-asserted"; return 0; fi
  if [ "$DRY" -eq 1 ]; then echo "(dry run) then each role's password is asked once more and written to $sec/db.env, release.env and test.env (mode 600)"; return 0; fi
  tmp="$sec/.new.$$"; rm -rf "$tmp"; mkdir -m 700 "$tmp" || die "could not make $tmp"
  [ -f "$sec/db.env" ] && echo "Registrar-Hub: a partial $sec/db.env from an earlier try is replaced only when all five passwords are confirmed"
  for r in registrar_owner:REGISTRAR_OWNER_DSN:REGISTRAR_TEST_OWNER_DSN:db.env registrar_app:REGISTRAR_DSN:REGISTRAR_TEST_APP_DSN:db.env \
           registrar_ro:REGISTRAR_RO_DSN:REGISTRAR_TEST_RO_DSN:db.env predictor_app:REGISTRAR_PREDICTOR_DSN:REGISTRAR_TEST_PREDICTOR_DSN:db.env \
           registrar_release:REGISTRAR_RELEASE_DSN:REGISTRAR_TEST_RELEASE_DSN:release.env; do
    role="${r%%:*}"; r="${r#*:}"; var="${r%%:*}"; r="${r#*:}"; tvar="${r%%:*}"; file="${r#*:}"
    ask_pw "$role" "$db" || { rm -rf "$tmp"; die "could not confirm the password for $role; nothing was written; re-run: it asks again"; }
    mkdsn "$role" --env-out "$tmp/$file:$var:$db" --env-out "$tmp/test.env:$tvar:${db}_test"
  done
  for file in db.env release.env test.env; do mv -f "$tmp/$file" "$sec/$file" || die "could not move $file"; done
  rm -rf "$tmp"
  echo "Registrar-Hub: db.env, release.env and test.env written (mode 600, not shown) in $sec"
}
personal_roles() {   # the personal Registrar: database registrar_personal and five roles registrar_personal_* in the SAME cluster; db.env and release.env in the Workstation prefix
  local db=registrar_personal pre=registrar_personal sec="$WS/etc/secrets/registrar" script="$LIB/Registrar/scripts/create_pg_role.sql" have=0 pw=() r role var file tmp
  [ -f "$sec/db.env" ] && [ -f "$sec/release.env" ] && have=1
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found: the Registrar checkout must exist first"
  receipt_note "role:${pre}_owner" "role:${pre}_app" "role:${pre}_ro" "role:${pre}_release" "role:${pre}_predictor" "database:$db"
  [ "$have" = 0 ] && pw=(-v set_password=1) && echo "personal Registrar: psql will ask for the passwords of FIVE roles ${pre}_* (hidden, each typed twice), in database $db of the existing cluster on port $PORT"
  run "${PSQLA[@]}" -v "dbname=$db" -v "role_prefix=$pre" ${pw[@]+"${pw[@]}"} -f "$script" || die "the DBA script failed for $db"
  if [ "$have" = 1 ]; then echo "personal Registrar: $sec/db.env and release.env already exist (kept, never overwritten); grants re-asserted. registrar --role-prefix registrar_personal_ migrate follows in the Registrar step"; return 0; fi
  if [ "$DRY" -eq 1 ]; then echo "(dry run) then each role's password is asked once more and written to $sec/db.env and release.env (mode 600); registrar --role-prefix registrar_personal_ migrate follows in the Registrar step"; return 0; fi
  [ -d "$sec" ] || ( umask 077; mkdir -p "$sec" ) || die "could not make $sec"
  tmp="$sec/.new.$$"; rm -rf "$tmp"; mkdir -m 700 "$tmp" || die "could not make $tmp"
  [ -f "$sec/db.env" ] && echo "personal Registrar: a partial $sec/db.env from an earlier try is replaced only when all five passwords are confirmed"
  for r in owner:REGISTRAR_OWNER_DSN:db.env app:REGISTRAR_DSN:db.env ro:REGISTRAR_RO_DSN:db.env predictor:REGISTRAR_PREDICTOR_DSN:db.env release:REGISTRAR_RELEASE_DSN:release.env; do
    role="${pre}_${r%%:*}"; r="${r#*:}"; var="${r%%:*}"; file="${r#*:}"
    ask_pw "$role" "$db" || { rm -rf "$tmp"; die "could not confirm the password for $role; nothing was written; re-run: it asks again"; }
    mkdsn "$role" --env-out "$tmp/$file:$var:$db"
  done
  for file in db.env release.env; do mv -f "$tmp/$file" "$sec/$file" || die "could not move $file"; done
  rm -rf "$tmp"
  echo "personal Registrar: db.env and release.env written (mode 600, not shown) in $sec; database $db, roles ${pre}_owner|app|ro|release|predictor; registrar --role-prefix registrar_personal_ migrate follows in the Registrar step"
}
desk_roles() {
  local db=desk script="$DEPLOY/desk_create_pg_roles.sql" sec="$SRV/etc/secrets/desk" isec="$SRV/etc/secrets/desk-intake" args have=0 pw=()
  args=(-v owner_role=desk_owner -v intake_role=desk_intake -v run_role=desk_run)
  [ -f "$sec/pg_run.dsn" ] && [ -f "$isec/pg_intake.dsn" ] && have=1
  if [ "$have" = 0 ] && { [ -f "$sec/pg_run.dsn" ] || [ -f "$isec/pg_intake.dsn" ]; }; then die "only one of $sec/pg_run.dsn and $isec/pg_intake.dsn exists (an earlier try stopped half way): remove it, then re-run (the passwords are asked again)"; fi
  receipt_note role:desk_owner role:desk_intake role:desk_run "database:$db" "database:${db}_test"
  [ "$have" = 0 ] && pw=(-v set_password=1) && echo "Desk: psql will ask for the passwords of THREE roles (hidden, each typed twice)"
  run "${PSQLA[@]}" -v "dbname=$db" "${args[@]}" ${pw[@]+"${pw[@]}"} -f "$script" || die "the Desk DBA script failed"
  run "${PSQLA[@]}" -v "dbname=${db}_test" "${args[@]}" -f "$script" || die "the Desk DBA script failed for ${db}_test"
  if [ "$have" = 1 ]; then echo "Desk: pg_run.dsn and pg_intake.dsn already exist (kept); no password was reset"; return 0; fi
  if [ "$DRY" -eq 1 ]; then echo "(dry run) then the password of desk_run is asked once more into $sec/pg_run.dsn and desk_intake's into $isec/pg_intake.dsn as DESK_PG_DSN_INTAKE=... (mode 600); pg_owner.dsn is NOT written (the DDL owner's connection stays yours)"; return 0; fi
  ask_pw desk_run "$db" || die "could not confirm the password for desk_run"; mkdsn desk_run --out "$sec/pg_run.dsn:$db"
  ask_pw desk_intake "$db" || die "could not confirm the password for desk_intake"; mkdsn desk_intake --env-out "$isec/pg_intake.dsn:DESK_PG_DSN_INTAKE:$db"
  echo "Desk: pg_run.dsn and pg_intake.dsn written (mode 600, not shown); pg_owner.dsn is NOT written: make it yourself where you run the Desk's DDL (its password was set in this run; desk_owner is yours)"
}
for c in $COMPS; do
  case "$c" in
    datafeeder) one_role datafeeder DataFeeder datafeeder ;;
    newsfeeder) one_role newsfeeder NewsFeeder newsfeeder ;;
    screener) one_role screener Screener screener ;;
    predictor) one_role predictor Predictor predictor ;;
    registrar-hub) hub_roles ;;
    desk) desk_roles ;;
    registrar-personal) personal_roles ;;
    *) die "unknown component '$c'" ;;
  esac
done
