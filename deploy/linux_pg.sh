#!/usr/bin/env bash
# PostgreSQL for the Linux install (mode C): the system postgresql-N apt
# package, its cluster, left untouched. We only create databases and roles.
#   linux_pg.sh [--dry-run] [--generate-passwords] [--approve-sudo]
#               [--pg-version N] [--port N] --srv PREFIX [--ws WSPREFIX]
#               --lib CODEDIR [--components "A B ..."] detect | install | roles
#   detect   the installed postgresql-N apt package (if any); prints the owner's
#            install steps when there is none (nothing is installed)
#   install  `sudo apt-get install postgresql-17 postgresql-client-17` ONLY with
#            --approve-sudo; without it the steps are printed and nothing runs
#   roles    start the cluster on demand (sudo pg_ctlcluster N main start if down;
#            --approve-sudo required when not root, otherwise the command is
#            printed and the script dies), then per component the project's own scripts/create_pg_role.sql as
#            the postgres superuser. Passwords at psql's hidden prompt, written
#            to etc/secrets/<component>/ (mode 600, never overwritten).
#            Components: datafeeder newsfeeder screener predictor registrar-hub desk
#            registrar-personal. Same DSN files, roles and receipt format 2 as
#            deploy/macos_pg.sh (shared helpers: pwgen.py, mkdsn.py).
#   --generate-passwords  opt-in: random passwords made here (never typed, shown or
#            logged; SCRAM verifiers piped through psql's stdin). desk_owner gets
#            NO password. Without it the password is asked once (hidden, typed twice).
# Bash 3.2 compatible. Test hooks: INFRA_PG_PASSWORD, INFRA_UNAME_S, STUB_EXEC.
# Receives the same receipt-format-2 helpers as macos_pg.sh (shared below).
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; DEPLOY="$HERE"; ROOT="$(cd "$HERE/.." && pwd)"
DRY=0; GEN=0; APPROVE=0; PGV=""; PORT="${PGPORT:-5432}"; SRV=""; WS="${FINNDAEMON_WS_PREFIX:-$HOME/FinnDaemon}"; LIB=""; COMPS="datafeeder newsfeeder screener predictor registrar-hub desk registrar-personal"; CMD=""
AFTER_ORIG=""; IN_AFTER=0
ADMIN="postgres"
die() {
  echo "linux_pg: $*" >&2
  [ -z "${RC_TMP:-}" ] || rm -f "$RC_TMP"
  [ -z "$AFTER_ORIG" ] || [ "$*" = "$AFTER_ORIG" ] || echo "linux_pg: (the DBA script had failed first: $AFTER_ORIG; the receipt state for that component is UNKNOWN: check the cluster by hand before any uninstall --drop-databases)" >&2
  exit 1
}
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;; --generate-passwords) GEN=1 ;; --approve-sudo) APPROVE=1 ;;
    --pg-version) PGV="${2:-}"; shift ;; --port) PORT="${2:-}"; shift ;;
    --srv) SRV="${2:-}"; shift ;; --ws) WS="${2:-}"; shift ;; --lib) LIB="${2:-}"; shift ;; --components) COMPS="${2:-}"; shift ;;
    detect|install|roles) CMD="$1" ;;
    -h|--help) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
  shift
done
[ -n "$CMD" ] || die "a command: detect | install | roles"
case "$PORT" in ''|*[!0-9]*) die "--port takes a number" ;; esac
case "$PGV" in ''|[0-9][0-9]) ;; *) die "--pg-version takes a major version such as 17" ;; esac
PG_INSTALLED=""; PG_FOUND=""
if command -v dpkg >/dev/null 2>&1; then
  for p in postgresql-17 postgresql-16 postgresql-15 postgresql-14; do
    if dpkg -s "$p" >/dev/null 2>&1; then PG_FOUND="$p"; break; fi
  done
fi
WANT="${PGV:-17}"
[ -n "$PG_FOUND" ] && { PG_INSTALLED="$PG_FOUND"; USED="${PG_FOUND#postgresql-}"; } || USED="$WANT"
UNAME_S="${INFRA_UNAME_S:-$(uname -s)}"
run() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }
PSQL=psql; PSQLA=("$PSQL" -X -q -h localhost -p "$PORT" -U "$ADMIN" -d postgres -v ON_ERROR_STOP=1)

# ---- detect / install -------------------------------------------------------------------
install_steps() {
  echo "PostgreSQL is not installed through apt here. Your steps (nothing is run for you):"
  echo "  sudo apt-get update && sudo apt-get install postgresql-${WANT} postgresql-client-${WANT}"
  echo "  then re-run, or start it on demand with:  finndaemon pg start"
  echo "  (or pass --approve-sudo to let setup.sh run the install command)"
}
case "$CMD" in
  detect)
    if [ -n "$PG_INSTALLED" ]; then echo "PostgreSQL (apt): $PG_INSTALLED installed (version in use: $USED)"; exit 0; fi
    install_steps; exit 1 ;;
  install)
    if [ -n "$PG_INSTALLED" ]; then echo "PostgreSQL (apt) postgresql-$USED is already installed: nothing to install"; exit 0; fi
    if [ "$APPROVE" != 1 ]; then install_steps; echo "not installed: --approve-sudo was not given"; exit 1; fi
    run apt-get update
    run apt-get install "postgresql-${WANT}" "postgresql-client-${WANT}" || die "apt-get install failed"
    exit 0 ;;
esac
# ---- roles ------------------------------------------------------------------------------
[ -n "$SRV" ] && [ -n "$LIB" ] || die "roles needs --srv PREFIX and --lib CODEDIR"
if [ -z "$PG_INSTALLED" ]; then
  install_steps
  if [ "$DRY" -eq 1 ]; then echo "(dry run) once PostgreSQL is installed the roles below would be made"; else die "no PostgreSQL to make roles in"; fi
fi
# start the cluster on demand if it is down (pg_ctlcluster directly; never
# enables at boot). When not root on Linux, sudo pg_ctlcluster is used only
# with --approve-sudo; without it the exact sudo command is printed as an
# instruction and the script dies (fail-closed: it never runs sudo unapproved).
WAS_UP=0
if command -v pg_isready >/dev/null 2>&1; then pg_isready -q -h localhost -p "$PORT" 2>/dev/null && WAS_UP=1; fi
if [ "$WAS_UP" = 0 ] && [ "$DRY" -eq 0 ]; then
  if [ "$UNAME_S" = Linux ] && [ "$(id -u)" != 0 ]; then
    if [ "$APPROVE" = 1 ]; then
      run sudo pg_ctlcluster "$USED" main start || die "PostgreSQL did not start"
    else
      echo "   needs sudo (administrator rights): sudo pg_ctlcluster $USED main start"
      die "PostgreSQL is down: start it with the sudo command above, then re-run (or pass --approve-sudo)"
    fi
  else
    run pg_ctlcluster "$USED" main start || die "PostgreSQL did not start"
  fi
  if [ "$DRY" = 0 ]; then
    i=0
    while [ "$i" -lt "${PGDEMAND_WAIT_S:-30}" ]; do
      pg_isready -q -h localhost -p "$PORT" 2>/dev/null && break
      i=$((i + 1)); sleep 1
    done
  fi
fi
if [ "$WAS_UP" = 0 ] && [ "$DRY" -eq 0 ] && [ -d "$SRV/var/run" ]; then : > "$SRV/var/run/postgres.started"; fi
RECEIPT="$SRV/etc/install.receipt"
pg_has() {
  local sql out LC_ALL=C
  case "$1" in role|database) ;; *) die "pg_has: unknown kind '$1'" ;; esac
  case "$2" in ''|*[!a-z0-9_]*) die "will not look up a name with unexpected characters: $2" ;; esac
  if [ "$1" = role ]; then sql="select 1 from pg_catalog.pg_roles where rolname = '$2'"; else sql="select 1 from pg_catalog.pg_database where datname = '$2'"; fi
  out="$("${PSQLA[@]}" -At -c "$sql")" || {
    if [ "$IN_AFTER" = 1 ]; then die "could not ask PostgreSQL whether $1 $2 exists after the DBA script: the receipt state of $1 $2 is UNKNOWN (it may exist and not be recorded; check the cluster by hand before any uninstall --drop-databases)"
    else die "could not ask PostgreSQL whether $1 $2 exists: stopped before the DBA script (nothing was recorded or changed for it)"; fi
  }
  case "$out" in 1) return 0 ;; '') return 1 ;; *) die "PostgreSQL gave an unexpected answer while asking whether $1 $2 exists: stopped (nothing is guessed; $([ "$IN_AFTER" = 1 ] && echo "the receipt state of $1 $2 is UNKNOWN" || echo "the receipt state of $1 $2 is not changed"))" ;; esac
}
RC_MARK="# receipt-format 2: created = proven absent before the DBA script and present after it; any other name is kept out of every drop"
RC_MARK_RE='^# receipt-format 2:'
RC_PEND=(); RC_TMP=""
rc_cleanup() { [ -z "$RC_TMP" ] || rm -f "$RC_TMP"; RC_TMP=""; }
rc_trap() {
  local sig="$1" code="$2" old act="" ignored=0 new
  trap -p "$sig" > "$RC_TMP" 2>/dev/null || return 1
  old="$(cat "$RC_TMP" 2>/dev/null)" || return 1
  if [ -n "$old" ]; then eval "set -- $old"; act="${3:-}"; [ -n "$act" ] || [ "$sig" = EXIT ] || ignored=1; fi
  [ "$ignored" -eq 0 ] || return 0
  new='RC_Q=$?; rc_cleanup; (exit "$RC_Q")'
  [ -z "$act" ] || new="$new"$'\n'"$act"
  [ "$code" = - ] || new="$new"$'\n'"exit $code"
  trap "$new" "$sig"
}
RC_TRAPPED=0
rc_port_of() {
  local n g
  n="$(printf '%s\n' "$1" | awk '$1 == "pgport"' | wc -l | tr -d ' ')"
  g="$(printf '%s\n' "$1" | grep -cxE 'pgport [0-9]+')"
  [ "$n" = 1 ] && [ "$g" = 1 ] || return 1
  printf '%s\n' "$1" | sed -n 's/^pgport \([0-9][0-9]*\)$/\1/p'
}
rc_newtmp() {
  [ ! -L "$SRV/etc" ] || die "$SRV/etc is a symbolic link: refusing to write the receipt"
  [ ! -L "$RECEIPT" ] || die "$RECEIPT is a symbolic link: refusing to read or write it"
  RC_TMP="${RECEIPT}.$$.rc$$"; ( umask 077; : > "$RC_TMP" ) || { RC_TMP=""; die "could not make a temporary file next to $RECEIPT"; }
  if [ "$RC_TRAPPED" = 0 ]; then
    { rc_trap EXIT - && rc_trap INT 130 && rc_trap TERM 143; } || die "could not install the clean-up traps for the receipt's temporary file"
    RC_TRAPPED=1
  fi
}
rc_commit() {
  chmod 600 "$RC_TMP" || die "could not set mode 600 on $RECEIPT"
  mv -f "$RC_TMP" "$RECEIPT" || die "could not write $RECEIPT"
  RC_TMP=""
}
rc_status() {
  awk -v k="$1" -v n="$2" '$1 == k && $2 == n { for (i = 3; i <= NF; i++) if ($i == "pre-existing") p = 1; if ($0 == k " " n " created") c = 1 } END { if (p) print "pre-existing"; else if (c) print "created" }' "$RECEIPT"
}
rc_nlines() { awk -v k="$1" -v n="$2" '$1 == k && $2 == n { c++ } END { print c + 0 }' "$RECEIPT"; }
rc_check_file() {
  local v
  [ ! -L "$SRV/etc" ] || die "$SRV/etc is a symbolic link: refusing to read or write the receipt"
  [ ! -L "$RECEIPT" ] || die "$RECEIPT is a symbolic link: refusing to read or write it"
  [ ! -e "$RECEIPT" ] || [ -f "$RECEIPT" ] || die "$RECEIPT is not a regular file"
  [ -e "$RECEIPT" ] || return 0
  v="$(rc_port_of "$(cat "$RECEIPT")")" || die "$RECEIPT must hold exactly one line 'pgport NUMBER' (none, several or a malformed one found): refusing (move it aside if it is not yours)"
  [ "$v" = "$PORT" ] || die "$RECEIPT was made for the cluster on port $v, this run uses port $PORT: refusing (the uninstaller would drop on the wrong cluster)"
}
rc_set() {
  local st; rc_check_file
  st="$(rc_status "$1" "$2" 2>/dev/null)"; [ "$3" != created ] || [ "$st" != pre-existing ] || set -- "$1" "$2" pre-existing
  rc_newtmp
  awk -v k="$1" -v n="$2" '!($1 == k && $2 == n)' "$RECEIPT" > "$RC_TMP" && echo "$1 $2 $3" >> "$RC_TMP" || die "could not write $RECEIPT"
  rc_commit
}
rc_ensure() {
  rc_check_file
  if [ ! -e "$RECEIPT" ]; then
    rc_newtmp
    { echo "# finndaemon install receipt: what this install created in PostgreSQL versus found already there (deploy/uninstall_linux.sh drops only 'created')" && echo "$RC_MARK" && echo "pgport $PORT"; } > "$RC_TMP" || die "could not write $RECEIPT"
    rc_commit
  elif ! grep -q "$RC_MARK_RE" "$RECEIPT"; then
    echo "linux_pg: $RECEIPT is from an earlier build: its unproven 'created' lines are kept as 'pre-existing'" >&2
    rc_newtmp
    { echo "$RC_MARK" && awk '($1 == "role" || $1 == "database") && $NF == "created" { $NF = "pre-existing" } { print }' "$RECEIPT"; } > "$RC_TMP" || die "could not write $RECEIPT"
    rc_commit
  fi
}
receipt_before() {
  local t k n
  RC_PEND=()
  if [ "$DRY" -eq 1 ]; then for t in "$@"; do echo "(dry run) would look up ${t%%:*} ${t#*:} before the DBA script and record created or pre-existing after it in $RECEIPT"; done; return 0; fi
  [ -d "$SRV/etc" ] || die "$SRV/etc is missing: cannot write $RECEIPT"
  rc_check_file
  for t in "$@"; do
    k="${t%%:*}"; n="${t#*:}"
    if pg_has "$k" "$n"; then RC_PEND+=("$k:$n:present"); else RC_PEND+=("$k:$n:absent"); fi
  done
  rc_ensure
}
receipt_after() {
  local e k n pre cur
  [ "$DRY" -eq 0 ] || return 0
  IN_AFTER=1
  rc_check_file
  for e in ${RC_PEND[@]+"${RC_PEND[@]}"}; do
    pre="${e##*:}"; e="${e%:*}"; k="${e%%:*}"; n="${e#*:}"
    cur="$(rc_status "$k" "$n")" || die "could not read $RECEIPT: the receipt state of $k $n is UNKNOWN"
    case "$cur" in ''|created|pre-existing) ;; *) die "unexpected receipt state '$cur' for $k $n" ;; esac
    [ -z "$cur" ] || [ "$(rc_nlines "$k" "$n")" = 1 ] || rc_set "$k" "$n" "$cur"
    if pg_has "$k" "$n"; then
      if [ "$pre" = present ]; then [ -n "$cur" ] || rc_set "$k" "$n" pre-existing
      else [ -n "$cur" ] || rc_set "$k" "$n" created; fi
    elif [ -n "$cur" ]; then
      if [ "$cur" != pre-existing ]; then
        echo "linux_pg: $k $n is recorded '$cur' but is not in the cluster now: recorded pre-existing" >&2
        rc_set "$k" "$n" pre-existing
      fi
    fi
  done
  IN_AFTER=0; RC_PEND=()
}
after_die() { AFTER_ORIG="$*"; receipt_after; die "$@"; }
ask_pw() {
  local tries=0 pw=""
  if [ "$GEN" = 1 ]; then
    pw="$(python3 "$DEPLOY/pwgen.py" gen)" && [ -n "$pw" ] || { echo "could not generate a password for role $1" >&2; PW=""; return 1; }
    printf '%s' "$pw" | python3 "$DEPLOY/pwgen.py" alter "$1" | "${PSQLA[@]}" -f - >/dev/null || { echo "could not set the generated password of role $1" >&2; PW=""; return 1; }
    PW="$pw"
    return 0
  fi
  while [ "$tries" -lt 3 ]; do
    if [ -n "${INFRA_PG_PASSWORD:-}" ]; then pw="$INFRA_PG_PASSWORD"
    else printf 'Type the same password of role %s once more, hidden (it goes into a mode-600 DSN file): ' "$1" >&2; IFS= read -r -s pw </dev/tty 2>/dev/null || read -r -s pw; echo >&2; fi
    if [ -n "$pw" ] && PGPASSWORD="$pw" "$PSQL" -X -At -h localhost -p "$PORT" -U "$1" -d "$2" -c 'select 1' >/dev/null 2>&1; then PW="$pw"; return 0; fi
    echo "that password does not connect as role $1; try again" >&2; tries=$((tries + 1))
  done
  PW=""; return 1
}
mkdsn() { local role="$1"; shift; printf '%s' "$PW" | python3 "$DEPLOY/mkdsn.py" --role "$role" --host localhost --port "$PORT" "$@" >/dev/null || die "could not write the DSN file(s) of $role"; PW=""; }
one_role() {
  local c="$1" proj="$2" n="$3" sec="$SRV/etc/secrets/$1" script="$LIB/$2/scripts/create_pg_role.sql" have=0 pw=()
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found: the $proj checkout must exist first"
  [ -f "$sec/pg.dsn" ] && have=1
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "$proj: psql will ask for a password for the new role '$n' (hidden, typed twice)"; }
  receipt_before "role:$n" "database:$n"
  run "${PSQLA[@]}" -v "role=$n" -v "dbname=$n" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the DBA script failed for $n"
  receipt_after
  receipt_before "database:${n}_test"
  run "${PSQLA[@]}" -v "role=$n" -v "dbname=${n}_test" -f "$script" || after_die "the DBA script failed for ${n}_test"
  receipt_after
  if [ "$have" = 0 ]; then
    if [ "$DRY" -eq 1 ]; then echo "(dry run) then the password is asked once more and written to $sec/pg.dsn and pg-test.dsn (mode 600)"; return 0; fi
    ask_pw "$n" "$n" || die "could not confirm the password for $n; re-run: it asks again"
    mkdsn "$n" --out "$sec/pg.dsn:$n" --out "$sec/pg-test.dsn:${n}_test"; echo "$proj: DSN files written (mode 600, not shown) in $sec"
  else echo "$proj: $sec/pg.dsn already exists (kept); grants re-asserted"; fi
}
hub_roles() {
  local db=registrar_hub sec="$SRV/etc/secrets/registrar-hub" script="$LIB/Registrar/scripts/create_pg_role.sql" have=0 pw=() r role var tvar file tmp
  [ -f "$sec/db.env" ] && [ -f "$sec/release.env" ] && [ -f "$sec/test.env" ] && have=1
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found: the Registrar checkout must exist first"
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "Registrar-Hub: psql will ask for the passwords of FIVE roles (hidden, each typed twice)"; }
  receipt_before role:registrar_owner role:registrar_app role:registrar_ro role:predictor_app role:registrar_release role:registrar_filer role:registrar_tracker "database:$db"
  run "${PSQLA[@]}" -v "dbname=$db" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the DBA script failed for $db"
  receipt_after
  receipt_before "database:${db}_test"
  run "${PSQLA[@]}" -v "dbname=${db}_test" -f "$script" || after_die "the DBA script failed for ${db}_test"
  receipt_after
  if [ "$have" = 1 ]; then echo "Registrar-Hub: $sec/db.env, release.env and test.env already exist (kept); grants re-asserted"; return 0; fi
  if [ "$DRY" -eq 1 ]; then echo "(dry run) then each role's password is asked once more and written to $sec/db.env, $sec/release.env and $sec/test.env (mode 600)"; return 0; fi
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
personal_roles() {
  local db=registrar_personal pre=registrar_personal sec="$WS/etc/secrets/registrar" script="$LIB/Registrar/scripts/create_pg_role.sql" have=0 pw=() r role var file tmp
  [ -f "$sec/db.env" ] && [ -f "$sec/release.env" ] && have=1
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found: the Registrar checkout must exist first"
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "personal Registrar: psql will ask for the passwords of FIVE roles ${pre}_* (hidden, each typed twice), in database $db of the existing cluster on port $PORT"; }
  receipt_before "role:${pre}_owner" "role:${pre}_app" "role:${pre}_ro" "role:${pre}_release" "role:${pre}_predictor" "database:$db"
  run "${PSQLA[@]}" -v "dbname=$db" -v "role_prefix=$pre" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the DBA script failed for $db"
  receipt_after
  if [ "$have" = 1 ]; then echo "personal Registrar: $sec/db.env and release.env already exist (kept, never overwritten); grants re-asserted"; return 0; fi
  if [ "$DRY" -eq 1 ]; then echo "(dry run) then each role's password is asked once more and written to $WS/var/registrar/secrets/db.env and release.env (mode 600)"; return 0; fi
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
  if [ "$have" = 0 ] && { [ -f "$sec/pg_run.dsn" ] || [ -f "$isec/pg_intake.dsn" ]; }; then
    if [ "$GEN" = 1 ]; then echo "Desk: a partial DSN from an earlier try is replaced with a freshly generated one"; rm -f "$sec/pg_run.dsn" "$isec/pg_intake.dsn"
    elif [ "$DRY" = 1 ]; then echo "(dry run) would warn: only one of $sec/pg_run.dsn and $isec/pg_intake.dsn exists (an earlier try stopped half way): remove it, then re-run (the passwords are asked again)"; return 0
    else die "only one of $sec/pg_run.dsn and $isec/pg_intake.dsn exists (an earlier try stopped half way): remove it, then re-run (the passwords are asked again)"
    fi
  fi
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found"
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "Desk: psql will ask for the passwords of THREE roles (hidden, each typed twice)"; }
  receipt_before role:desk_owner role:desk_intake role:desk_run "database:$db"
  run "${PSQLA[@]}" -v "dbname=$db" "${args[@]}" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the Desk DBA script failed"
  receipt_after
  receipt_before "database:${db}_test"
  run "${PSQLA[@]}" -v "dbname=${db}_test" "${args[@]}" -f "$script" || after_die "the Desk DBA script failed for ${db}_test"
  receipt_after
  if [ "$have" = 1 ]; then echo "Desk: pg_run.dsn and pg_intake.dsn already exist (kept); no password was reset"; return 0; fi
  if [ "$DRY" -eq 1 ]; then echo "(dry run) then the password of desk_run is asked once more into $sec/pg_run.dsn and desk_intake's into $isec/pg_intake.dsn as DESK_PG_DSN_INTAKE=... (mode 600); pg_owner.dsn is NOT written (the DDL owner's connection stays yours)"; return 0; fi
  if [ "$GEN" = 1 ]; then
    ask_pw desk_intake "$db" || die "could not set the password for desk_intake"
    mkdsn desk_intake --env-out "$isec/pg_intake.dsn:DESK_PG_DSN_INTAKE:$db"
    ask_pw desk_run "$db" || die "could not set the password for desk_run"
    mkdsn desk_run --out "$sec/pg_run.dsn:$db"
    echo "Desk: pg_run.dsn and pg_intake.dsn written (mode 600, not shown); pg_owner.dsn is NOT written: make it yourself where you run the Desk's DDL (desk_owner has NO password with --generate-passwords: set one yourself when you need it)"
  else
    ask_pw desk_run "$db" || die "could not set the password for desk_run"
    mkdsn desk_run --out "$sec/pg_run.dsn:$db"
    ask_pw desk_intake "$db" || die "could not set the password for desk_intake"
    mkdsn desk_intake --env-out "$isec/pg_intake.dsn:DESK_PG_DSN_INTAKE:$db"
    echo "Desk: pg_run.dsn and pg_intake.dsn written (mode 600, not shown); pg_owner.dsn is NOT written (the DDL owner's connection stays yours)"
  fi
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
echo "result: roles done (postgresql-$USED on port $PORT)"
