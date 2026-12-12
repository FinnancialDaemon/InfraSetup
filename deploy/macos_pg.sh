#!/usr/bin/env bash
# PostgreSQL for the macOS install (mode C): Homebrew postgresql@N, its normal cluster, left untouched. We only create databases and roles in it.
#   macos_pg.sh [--dry-run] [--approve-brew] [--generate-passwords] [--pg-version N] [--port N] --srv PREFIX [--ws WSPREFIX] --lib CODEDIR [--components "A B ..."] detect | install | roles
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
#            RECEIPT: every role and database a DBA script may create is looked up in the cluster right before it runs and again after it, and recorded in
#            PREFIX/etc/install.receipt (mode 600, written atomically) as `role NAME created|pre-existing` / `database NAME created|pre-existing` (plus
#            `pgport N`: exactly one line, strictly digits, which must match --port on a re-run). `created` ONLY when the name was absent before and present after; present before =
#            `pre-existing`; a script that failed or made nothing records nothing for it. deploy/uninstall_macos.sh drops only what the receipt says
#            `created`. The scripts below ALTER an existing role and re-grant on an existing database either way.
#   --generate-passwords  opt-in: no password prompt at all. Each role gets a random 32-character password made by deploy/pwgen.py, set as a SCRAM verifier
#            (psql reads the ALTER ROLE from stdin: no password in an argument, a variable of the SQL script, a log or the output) and written to the same
#            mode-600 DSN files. desk_owner (the DDL owner, yours) gets NO password: set one yourself when you need it. Without the flag nothing changes.
# Bash 3.2 compatible. Test hooks: INFRA_PG_PASSWORD (a password for the prompts), INFRA_UNAME_S.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
DRY=0; GEN=0; APPROVE=0; PGV=""; PORT="${PGPORT:-5432}"; SRV=""; WS="${FINNDAEMON_WS_PREFIX:-$HOME/FinnDaemon}"; LIB=""; COMPS="datafeeder newsfeeder screener predictor registrar-hub desk registrar-personal"; CMD=""
AFTER_ORIG=""   # set by after_die: the failure of the DBA script, kept when a later error (the receipt lookup) happens while recording what that script made
IN_AFTER=0      # 1 while receipt_after looks the names up again (a lookup failure then means the receipt state is UNKNOWN, not "nothing recorded")
die() {
  echo "macos_pg: $*" >&2
  [ -z "${RC_TMP:-}" ] || rm -f "$RC_TMP"   # a half-written receipt temp file never outlives a failed run, whatever trap the caller has
  [ -z "$AFTER_ORIG" ] || [ "$*" = "$AFTER_ORIG" ] || echo "macos_pg: (the DBA script had failed first: $AFTER_ORIG; the receipt state for that component is UNKNOWN: check the cluster by hand before any uninstall --drop-databases)" >&2
  exit 1
}
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;; --approve-brew) APPROVE=1 ;; --generate-passwords) GEN=1 ;;
    --pg-version) PGV="${2:-}"; shift ;; --port) PORT="${2:-}"; shift ;;
    --srv) SRV="${2:-}"; shift ;; --ws) WS="${2:-}"; shift ;; --lib) LIB="${2:-}"; shift ;; --components) COMPS="${2:-}"; shift ;;
    detect|install|roles) CMD="$1" ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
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
pg_has() {   # pg_has role|database NAME: 0 = it exists in the cluster, 1 = it does not; a cluster that cannot be asked, or that answers anything but 1 or nothing, stops the install
  local sql out LC_ALL=C
  case "$1" in role|database) ;; *) die "pg_has: unknown kind '$1' (role or database)" ;; esac
  case "$2" in ''|*[!a-z0-9_]*) die "will not look up a name with unexpected characters: $2" ;; esac
  if [ "$1" = role ]; then sql="select 1 from pg_catalog.pg_roles where rolname = '$2'"; else sql="select 1 from pg_catalog.pg_database where datname = '$2'"; fi
  out="$("${PSQLA[@]}" -At -c "$sql")" || {
    if [ "$IN_AFTER" = 1 ]; then die "could not ask PostgreSQL whether $1 $2 exists after the DBA script: the receipt state of $1 $2 is UNKNOWN (it may exist and not be recorded; check the cluster by hand before any uninstall --drop-databases)"
    else die "could not ask PostgreSQL whether $1 $2 exists: stopped before the DBA script (nothing was recorded or changed for it)"; fi
  }
  case "$out" in 1) return 0 ;; '') return 1 ;; *) die "PostgreSQL gave an unexpected answer while asking whether $1 $2 exists: stopped (nothing is guessed; $([ "$IN_AFTER" = 1 ] && echo "the receipt state of $1 $2 is UNKNOWN: check the cluster by hand before any uninstall --drop-databases" || echo "the receipt state of $1 $2 is not changed"))" ;; esac
}
# THE RECEIPT. A name is recorded `created` only when it was proven ABSENT before the DBA script ran and PRESENT after it; present before = `pre-existing`;
# absent after = nothing recorded (and a stale record of that name becomes `pre-existing`: a later live database of that name must never be droppable).
# receipt_before looks the names up (right before the script that may create them), receipt_after looks again and records. Once a name is `pre-existing` it is
# never rewritten to `created`. The file is rewritten atomically (private temp file from mktemp in the same folder, mode 600, mv); a symlinked receipt or
# etc/ is refused before every read-modify-write; the temp file is removed on exit, INT and TERM. Its pgport must equal this run's port.
# A receipt from the first build (no format marker) had `created` written BEFORE the script ran, unproven: its `created` lines become `pre-existing`.
# Residual risk (R2): the lookup is the last thing done before the psql that creates the name, and the scripts create the role and the database BEFORE they
# prompt for passwords, so the window is the time psql needs to start; an object made by someone else in exactly that window would still look created.
RC_MARK="# receipt-format 2: created = proven absent before the DBA script and present after it; any other name is kept out of every drop"
RC_MARK_RE='^# receipt-format 2:'
RC_PEND=(); RC_TMP=""
rc_cleanup() { [ -z "$RC_TMP" ] || rm -f "$RC_TMP"; RC_TMP=""; }
rc_trap() {   # rc_trap SIGNAL EXITCODE|-: run rc_cleanup on SIGNAL BEFORE whatever trap is already there (that one still runs, with the original $?). Uses RC_TMP (already made, next to the receipt) as the scratch file for `trap -p` (bash 3.2 prints the shell's traps only into a redirect in this shell, not from $(...)); returns 1 when it cannot read the old trap
  local sig="$1" code="$2" old act="" ignored=0 new
  trap -p "$sig" > "$RC_TMP" || return 1
  old="$(cat "$RC_TMP")" || return 1
  if [ -n "$old" ]; then eval "set -- $old"; act="${3:-}"; [ -n "$act" ] || [ "$sig" = EXIT ] || ignored=1; fi   # '' is "ignored" only for a signal: EXIT cannot be ignored, our clean-up is installed anyway
  [ "$ignored" -eq 0 ] || return 0   # a signal that is ignored (trap '' INT) stays ignored: a handler would end an ignored signal's run
  # the pieces are joined by newlines, so an old action that ends in ; or & or a comment still works; the first line keeps $? for the old action
  new='RC_Q=$?; rc_cleanup; (exit "$RC_Q")'   # the old action sees the original $? for EXIT, INT and TERM alike
  [ -z "$act" ] || new="$new"$'\n'"$act"
  [ "$code" = - ] || new="$new"$'\n'"exit $code"
  trap "$new" "$sig"
}
RC_TRAPPED=0
rc_port_of() {   # rc_port_of TEXT: the receipt's port; fails unless exactly ONE line starts with the word pgport and that line is exactly `pgport DIGITS` (the uninstaller has the same function)
  local n g
  n="$(printf '%s\n' "$1" | awk '$1 == "pgport"' | wc -l | tr -d ' ')"
  g="$(printf '%s\n' "$1" | grep -cxE 'pgport [0-9]+')"
  [ "$n" = 1 ] && [ "$g" = 1 ] || return 1
  printf '%s\n' "$1" | sed -n 's/^pgport \([0-9][0-9]*\)$/\1/p'
}
rc_newtmp() {   # a private temp file next to the receipt (mktemp: unpredictable name, never follows a link), sets RC_TMP
  [ ! -L "$SRV/etc" ] || die "$SRV/etc is a symbolic link: refusing to write the receipt"
  [ ! -L "$RECEIPT" ] || die "$RECEIPT is a symbolic link: refusing to read or write it"
  RC_TMP="$(umask 077; mktemp "$RECEIPT.XXXXXX")" || { RC_TMP=""; die "could not make a temporary file next to $RECEIPT"; }
  if [ "$RC_TRAPPED" = 0 ]; then   # first write only: the temp file never outlives the run; marked done only once the three traps are in place (else it is tried again)
    { rc_trap EXIT - && rc_trap INT 130 && rc_trap TERM 143; } || die "could not install the clean-up traps for the receipt's temporary file"
    RC_TRAPPED=1
  fi
}
rc_commit() {   # rc_commit: mode 600 and move RC_TMP over the receipt
  chmod 600 "$RC_TMP" || die "could not set mode 600 on $RECEIPT"
  mv -f "$RC_TMP" "$RECEIPT" || die "could not write $RECEIPT"
  RC_TMP=""
}
# One meaning of "a line about a name" in status, count and set: its first two fields are KIND and NAME (any spacing, any further fields). `created` counts only
# from the exact line; `pre-existing` counts from ANY line about the name that has that field (the safe side: a lost pre-existing record is the data-loss risk).
rc_status() {   # rc_status KIND NAME: prints pre-existing when ANY line about the name has the field pre-existing (even a malformed or padded one), else created when a line is exactly `KIND NAME created`, else nothing
  awk -v k="$1" -v n="$2" '$1 == k && $2 == n { for (i = 3; i <= NF; i++) if ($i == "pre-existing") p = 1; if ($0 == k " " n " created") c = 1 } END { if (p) print "pre-existing"; else if (c) print "created" }' "$RECEIPT"
}
rc_nlines() { awk -v k="$1" -v n="$2" '$1 == k && $2 == n { c++ } END { print c + 0 }' "$RECEIPT"; }   # how many lines are about the name
rc_check_file() {   # refuse a symlink or a non-regular file; an existing receipt must be for this cluster port (strict pgport line)
  local v
  [ ! -L "$SRV/etc" ] || die "$SRV/etc is a symbolic link: refusing to read or write the receipt"
  [ ! -L "$RECEIPT" ] || die "$RECEIPT is a symbolic link: refusing to read or write it"
  [ ! -e "$RECEIPT" ] || [ -f "$RECEIPT" ] || die "$RECEIPT is not a regular file"
  [ -e "$RECEIPT" ] || return 0
  v="$(rc_port_of "$(cat "$RECEIPT")")" || die "$RECEIPT must hold exactly one line 'pgport NUMBER' (none, several or a malformed one found): refusing (move it aside if it is not yours)"
  [ "$v" = "$PORT" ] || die "$RECEIPT was made for the cluster on port $v, this run uses port $PORT: refusing (the uninstaller would drop on the wrong cluster)"
}
rc_set() {   # rc_set KIND NAME created|pre-existing: replaces any earlier line of that name
  local st; rc_check_file
  st="$(rc_status "$1" "$2" 2>/dev/null)"; [ "$3" != created ] || [ "$st" != pre-existing ] || set -- "$1" "$2" pre-existing   # a name that is (even by a malformed line) pre-existing never becomes created
  rc_newtmp
  awk -v k="$1" -v n="$2" '!($1 == k && $2 == n)' "$RECEIPT" > "$RC_TMP" && echo "$1 $2 $3" >> "$RC_TMP" || die "could not write $RECEIPT"
  rc_commit
}
rc_ensure() {   # after the first successful lookup: create the receipt (with its port) or upgrade a first-build one
  rc_check_file
  if [ ! -e "$RECEIPT" ]; then
    rc_newtmp
    { echo "# finndaemon install receipt: what this install created in PostgreSQL versus found already there (deploy/uninstall_macos.sh drops only 'created')" && echo "$RC_MARK" && echo "pgport $PORT"; } > "$RC_TMP" || die "could not write $RECEIPT"
    rc_commit
  elif ! grep -q "$RC_MARK_RE" "$RECEIPT"; then
    echo "macos_pg: $RECEIPT is from an earlier build: its unproven 'created' lines are kept as 'pre-existing' (never dropped)" >&2
    rc_newtmp
    { echo "$RC_MARK" && awk '($1 == "role" || $1 == "database") && $NF == "created" { $NF = "pre-existing" } { print }' "$RECEIPT"; } > "$RC_TMP" || die "could not write $RECEIPT"
    rc_commit
  fi
}
receipt_before() {   # receipt_before role:NAME|database:NAME ...: look each up NOW (call it right before the script that may create it, after everything else is prepared)
  local t k n
  RC_PEND=()
  if [ "$DRY" -eq 1 ]; then for t in "$@"; do echo "(dry run) would look up ${t%%:*} ${t#*:} before the DBA script and record created or pre-existing after it in $RECEIPT"; done; return 0; fi
  [ -d "$SRV/etc" ] || die "$SRV/etc is missing: cannot write $RECEIPT"
  rc_check_file
  for t in "$@"; do
    k="${t%%:*}"; n="${t#*:}"
    if pg_has "$k" "$n"; then RC_PEND+=("$k:$n:present"); else RC_PEND+=("$k:$n:absent"); fi
  done
  rc_ensure   # only after a lookup worked: a cluster that cannot be asked leaves no receipt behind
}
receipt_after() {   # look the same names up again and record: absent before and present now = created (never over a pre-existing record); present before = pre-existing; absent now = nothing (a stale record becomes pre-existing)
  local e k n pre cur
  [ "$DRY" -eq 0 ] || return 0
  IN_AFTER=1
  rc_check_file
  for e in ${RC_PEND[@]+"${RC_PEND[@]}"}; do
    pre="${e##*:}"; e="${e%:*}"; k="${e%%:*}"; n="${e#*:}"
    cur="$(rc_status "$k" "$n")" || die "could not read $RECEIPT: the receipt state of $k $n is UNKNOWN"
    case "$cur" in ''|created|pre-existing) ;; *) die "unexpected receipt state '$cur' for $k $n" ;; esac
    [ -z "$cur" ] || [ "$(rc_nlines "$k" "$n")" = 1 ] || rc_set "$k" "$n" "$cur"   # both a created and a pre-existing line (or a repeated one): one line is left, pre-existing wins
    if pg_has "$k" "$n"; then
      if [ "$pre" = present ]; then [ -n "$cur" ] || rc_set "$k" "$n" pre-existing
      else [ -n "$cur" ] || rc_set "$k" "$n" created; fi
    elif [ -n "$cur" ]; then
      if [ "$cur" != pre-existing ]; then
        echo "macos_pg: $k $n is recorded '$cur' but is not in the cluster now: recorded pre-existing (a later live one of that name is never dropped)" >&2
        rc_set "$k" "$n" pre-existing
      fi
    fi
  done
  IN_AFTER=0; RC_PEND=()
}
after_die() { AFTER_ORIG="$*"; receipt_after; die "$@"; }   # the script failed: still record what it did make (proven), then stop; a failure while recording keeps this message
ask_pw() {   # ask_pw ROLE DB: the password once more (hidden), proven by connecting; sets PW
  local tries=0 pw=""
  if [ "$GEN" = 1 ]; then   # --generate-passwords: a random password, set as a SCRAM verifier through psql's stdin, then proven by connecting like a typed one
    pw="$(python3 "$DEPLOY/pwgen.py" gen)" && [ -n "$pw" ] || { echo "could not generate a password for role $1" >&2; PW=""; return 1; }
    printf '%s' "$pw" | python3 "$DEPLOY/pwgen.py" alter "$1" | "${PSQLA[@]}" -f - >/dev/null || { echo "could not set the generated password of role $1" >&2; PW=""; return 1; }
    if PGPASSWORD="$pw" "$PSQL" -X -At -h localhost -p "$PORT" -U "$1" -d "$2" -c 'select 1' >/dev/null 2>&1; then PW="$pw"; return 0; fi
    echo "the generated password does not connect as role $1" >&2; PW=""; return 1
  fi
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
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "$proj: psql will ask for a password for the new role '$n' (hidden, typed twice)"; }
  receipt_before "role:$n" "database:$n"   # the lookup is the last thing before the psql that may create (R2)
  run "${PSQLA[@]}" -v "role=$n" -v "dbname=$n" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the DBA script failed for $n"
  receipt_after
  receipt_before "database:${n}_test"   # looked up now, right before the script that makes it (not before the password prompts above)
  run "${PSQLA[@]}" -v "role=$n" -v "dbname=${n}_test" -f "$script" || after_die "the DBA script failed for ${n}_test"
  receipt_after
  if [ "$have" = 0 ]; then
    if [ "$DRY" -eq 1 ]; then echo "(dry run) then the password is asked once more and written to $sec/pg.dsn and pg-test.dsn (mode 600)"; return 0; fi
    ask_pw "$n" "$n" || die "could not confirm the password for $n; re-run: it asks again"
    mkdsn "$n" --out "$sec/pg.dsn:$n" --out "$sec/pg-test.dsn:${n}_test"; echo "$proj: DSN files written (mode 600, not shown) in $sec"
  else echo "$proj: $sec/pg.dsn already exists (kept); grants re-asserted"; fi
}
hub_roles() {   # the Registrar's five roles in database registrar_hub; db.env, release.env, test.env (written together, only when all five passwords were confirmed)
  local db=registrar_hub sec="$SRV/etc/secrets/registrar-hub" script="$LIB/Registrar/scripts/create_pg_role.sql" have=0 pw=() r role var tvar file tmp
  [ -f "$sec/db.env" ] && [ -f "$sec/release.env" ] && [ -f "$sec/test.env" ] && have=1
  [ -f "$script" ] || [ "$DRY" -eq 1 ] || die "$script not found: the Registrar checkout must exist first"
  # the seven roles scripts/create_pg_role.sql makes in plain mode (its `rolelist`; tests/test_uninstall_macos.sh compares them with the script)
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "Registrar-Hub: psql will ask for the passwords of FIVE roles (hidden, each typed twice)"; }
  receipt_before role:registrar_owner role:registrar_app role:registrar_ro role:predictor_app role:registrar_release role:registrar_filer role:registrar_tracker "database:$db"
  run "${PSQLA[@]}" -v "dbname=$db" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the DBA script failed for $db"
  receipt_after
  receipt_before "database:${db}_test"
  run "${PSQLA[@]}" -v "dbname=${db}_test" -f "$script" || after_die "the DBA script failed for ${db}_test"
  receipt_after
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
  [ "$have" = 0 ] && { [ "$GEN" = 1 ] || pw=(-v set_password=1); } && { [ "$GEN" = 1 ] && echo "generated passwords (random, never shown or typed)" || echo "personal Registrar: psql will ask for the passwords of FIVE roles ${pre}_* (hidden, each typed twice), in database $db of the existing cluster on port $PORT"; }
  receipt_before "role:${pre}_owner" "role:${pre}_app" "role:${pre}_ro" "role:${pre}_release" "role:${pre}_predictor" "database:$db"
  run "${PSQLA[@]}" -v "dbname=$db" -v "role_prefix=$pre" ${pw[@]+"${pw[@]}"} -f "$script" || after_die "the DBA script failed for $db"
  receipt_after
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
  ask_pw desk_run "$db" || die "could not confirm the password for desk_run"; mkdsn desk_run --out "$sec/pg_run.dsn:$db"
  ask_pw desk_intake "$db" || die "could not confirm the password for desk_intake"; mkdsn desk_intake --env-out "$isec/pg_intake.dsn:DESK_PG_DSN_INTAKE:$db"
  if [ "$GEN" = 1 ]; then note_own="desk_owner has NO password (--generate-passwords): set one yourself when you need it"; else note_own="its password was set in this run"; fi
  echo "Desk: pg_run.dsn and pg_intake.dsn written (mode 600, not shown); pg_owner.dsn is NOT written: make it yourself where you run the Desk's DDL ($note_own; desk_owner is yours)"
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
