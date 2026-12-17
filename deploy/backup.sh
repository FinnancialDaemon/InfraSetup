#!/usr/bin/env bash
# FinnancialDaemon backup: every SQLite database (online, with the sqlite3 backup API) and a pg_dump of each feeder's
# and of the Screener's PostgreSQL database, into a new time-stamped folder under a directory YOU choose, with a SHA-256 manifest.
# The Registrar (if installed) goes FIRST, because its `registrar` schema is the permanent, append-only record and cannot be
# rebuilt: one pg_dump of its whole database (schemas registrar and predictor) as registrar_owner, from secrets/db.env, plus a copy
# of its filings archive (<home>/registrar/filings/*.json, the bundles the evidence references point to). If that dump fails the
# backup stops at once and keeps the .partial snapshot.
#
#   deploy/backup.sh --backup-dir DIR [--home DIR] [--offbox-cmd CMD | env FINNDAEMON_OFFBOX_CMD_FILE=FILE] [--dry-run]
#   (default off-box file: <prefix>/etc/secrets/backup/offbox.cmd, mode 600, yours; --offbox-cmd shows the command in the process list)
#
# Rules: it NEVER deletes or overwrites anything (retention is yours: it only prints a prune suggestion); folders are mode 700,
# files 600; no default backup directory; a failure exits non-zero and says so on stderr (journald when run by systemd);
# a snapshot is built as <stamp>.partial and renamed to <stamp> only when complete, so a half backup is never mistaken for a
# good one. The PostgreSQL password and DSN are never printed and never put in an argument list (deploy/pgrun.py).
# Exit: 0 ok, 1 failed, 2 usage, 3 local backup ok but the off-box step failed.
# Bash 3.2 compatible.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# compat (D43): the pre-2.1 variable names are read for one release; FINNDAEMON_* wins when both are set
for _v in HOME CODE_DIR USER BACKUP_DIR BACKUP_ROOT OFFBOX_CMD_FILE; do eval "[ -n \"\${FINNDAEMON_$_v:-}\" ] || [ -z \"\${FINDAEMON_$_v:-}\" ] || export FINNDAEMON_$_v=\"\$FINDAEMON_$_v\""; done   # compat
BACKUP_DIR=""; HOME_DIR="${FINNDAEMON_HOME:-/opt/FinnDaemon/var}"; OFFBOX_CMD=""; DRY=0
PY="${PYTHON:-python3}"
OFFBOX_FILE="${FINNDAEMON_OFFBOX_CMD_FILE:-}"

usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "backup: error: $*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --backup-dir) [ $# -ge 2 ] || die "--backup-dir needs a value"; BACKUP_DIR="$2"; shift ;;
    --home) [ $# -ge 2 ] || die "--home needs a value"; HOME_DIR="$2"; shift ;;
    --offbox-cmd) [ $# -ge 2 ] || die "--offbox-cmd needs a value"; OFFBOX_CMD="$2"; echo "backup: WARNING: --offbox-cmd shows the command in the process list while this runs; safer: put it in <prefix>/etc/secrets/backup/offbox.cmd (mode 600), the default file" >&2; shift ;;
    --dry-run) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "backup: unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$BACKUP_DIR" ] || { echo "backup: --backup-dir is required (there is no default)" >&2; exit 2; }
[ -d "$HOME_DIR" ] || die "data home not found: $HOME_DIR"
# default file: <prefix>/etc/secrets/backup/offbox.cmd (the data home is <prefix>/var); FINNDAEMON_OFFBOX_CMD_FILE overrides it. The installer never creates it.
[ -n "$OFFBOX_FILE" ] || OFFBOX_FILE="$(cd "$HOME_DIR/.." && pwd)/etc/secrets/backup/offbox.cmd"
if [ -z "$OFFBOX_CMD" ] && [ -n "$OFFBOX_FILE" ] && [ -f "$OFFBOX_FILE" ]; then OFFBOX_CMD="$(cat "$OFFBOX_FILE")"; fi

sha256_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
SNAP="$BACKUP_DIR/$STAMP"; PART="$SNAP.partial"
if [ -e "$SNAP" ] || [ -e "$PART" ]; then die "$SNAP already exists; nothing was overwritten (wait a second and retry)"; fi

# what to back up: SQLite files (never inside secrets/) and the feeders' Postgres DSN files
DBS=()
# the find status must not be lost: a partial listing must never be backed
# up as if complete (pipefail makes the pipeline fail when find fails)
_FLIST="$(find "$HOME_DIR" -maxdepth 5 -type f \( -name events.db -o -name market.db -o -name news.db -o -name analysts.db -o -name '*-auth.db' \) \
  -not -path '*/secrets/*' 2>/dev/null | sort)" \
  || die "find failed under $HOME_DIR: refusing a partial database list"
while IFS= read -r _f; do
  [ -n "$_f" ] && DBS+=("$_f")
done <<EOF
$_FLIST
EOF
DSNS=()
for p in datafeeder newsfeeder screener; do   # screener: its own least-privilege role, from <home>/screener/secrets/pg.dsn (no secret is copied)
  [ -f "$HOME_DIR/$p/secrets/pg.dsn" ] && DSNS+=("$HOME_DIR/$p/secrets/pg.dsn")
done
RGVAR=REGISTRAR_OWNER_DSN
# Registrar-Hub (S13, append-only shared record, its own database registrar_hub): dumped as registrar_owner like the Registrar, FIRST
HBENV="$HOME_DIR/registrar-hub/secrets/db.env"
if [ -f "$HBENV" ] && ! grep -q "^$RGVAR=" "$HBENV"; then die "$HBENV has no $RGVAR (the Registrar-Hub dump runs as registrar_owner)"; fi
[ -f "$HBENV" ] || HBENV=""
RGENV="$HOME_DIR/registrar/secrets/db.env"
if [ -f "$RGENV" ] && ! grep -q "^$RGVAR=" "$RGENV"; then die "$RGENV has no $RGVAR (the Registrar dump runs as registrar_owner)"; fi
[ -f "$RGENV" ] || RGENV=""
RGFILES="$HOME_DIR/registrar/filings"
# Desk (S12): its database `desk`, dumped with its owner DSN (secrets/pg_owner.dsn, mode 600). The Desk's LLM credential, outbox and receipts are never copied.
DKDSN=""; [ -f "$HOME_DIR/desk/secrets/pg_owner.dsn" ] && DKDSN="$HOME_DIR/desk/secrets/pg_owner.dsn" && DSNS+=("$DKDSN")
[ "${#DBS[@]}${#DSNS[@]}$RGENV$HBENV" != "00" ] || die "no database found under $HOME_DIR"

echo "backup: snapshot $SNAP"
if [ "$DRY" -eq 1 ]; then
  echo "backup: dry run, nothing is written. It would copy:"
  [ -n "$RGENV" ] && echo "  pg_dump $("$PY" "$HERE/pgrun.py" --var "$RGVAR" --print-dbname "$RGENV")   (Registrar, FIRST; whole database, registrar_owner; connection from $RGENV, not shown)"
  [ -n "$HBENV" ] && echo "  pg_dump $("$PY" "$HERE/pgrun.py" --var "$RGVAR" --print-dbname "$HBENV")   (Registrar-Hub, FIRST; whole database, registrar_owner; connection from $HBENV, not shown)"
  [ -n "$RGENV" ] && [ -d "$RGFILES" ] && echo "  files   $RGFILES   (Registrar filings archive)"
  if [ "${#DBS[@]}" -gt 0 ]; then for f in "${DBS[@]}"; do echo "  sqlite  $f"; done; fi
  if [ "${#DSNS[@]}" -gt 0 ]; then for d in "${DSNS[@]}"; do echo "  pg_dump $("$PY" "$HERE/pgrun.py" --print-dbname "$d")   (connection from $d, not shown)"; done; fi
  [ -n "$OFFBOX_CMD" ] && echo "  then the off-box command (not shown)"
  exit 0
fi

command -v "$PY" >/dev/null 2>&1 || die "$PY not found"
( umask 077; mkdir -p "$BACKUP_DIR"; mkdir "$PART" )
chmod 700 "$BACKUP_DIR" 2>/dev/null || true   # only tightens our own directory; fails harmlessly on one we do not own
chmod 700 "$PART"
mkdir -m 700 "$PART/sqlite"

m=0
if [ -n "$HBENV" ]; then
  command -v pg_dump >/dev/null 2>&1 || die "pg_dump not found but the Registrar-Hub is installed (apt install postgresql-client-16)"
  mkdir -m 700 "$PART/postgres"
  name="$("$PY" "$HERE/pgrun.py" --var "$RGVAR" --print-dbname "$HBENV")"
  "$PY" "$HERE/pgrun.py" --pg-env --var "$RGVAR" "$HBENV" -- pg_dump --format=custom --no-password --file "$PART/postgres/$name.dump" \
    || die "pg_dump failed for the Registrar-Hub database $name (the partial snapshot $PART was kept)"
  chmod 600 "$PART/postgres/$name.dump"
  echo "backup: postgres ok  $name  (Registrar-Hub, priority)"
  m=$((m + 1))
fi
if [ -n "$RGENV" ]; then
  command -v pg_dump >/dev/null 2>&1 || die "pg_dump not found but the Registrar is installed (apt install postgresql-client-16)"
  [ -d "$PART/postgres" ] || mkdir -m 700 "$PART/postgres"
  name="$("$PY" "$HERE/pgrun.py" --var "$RGVAR" --print-dbname "$RGENV")"
  "$PY" "$HERE/pgrun.py" --pg-env --var "$RGVAR" "$RGENV" -- pg_dump --format=custom --no-password --file "$PART/postgres/$name.dump" \
    || die "pg_dump failed for the Registrar database $name (the partial snapshot $PART was kept)"
  chmod 600 "$PART/postgres/$name.dump"
  echo "backup: postgres ok  $name  (Registrar, priority)"
  m=$((m + 1))
  if [ -d "$RGFILES" ]; then
    mkdir -m 700 "$PART/files" "$PART/files/registrar-filings"
    for f in "$RGFILES"/*; do
      [ -f "$f" ] || continue
      cp "$f" "$PART/files/registrar-filings/$(basename "$f")" || die "copying the Registrar filings archive failed (the partial snapshot $PART was kept)"
      chmod 600 "$PART/files/registrar-filings/$(basename "$f")"
    done
    echo "backup: files ok  registrar filings archive"
  fi
fi
n=0
if [ "${#DBS[@]}" -gt 0 ]; then
  for f in "${DBS[@]}"; do
    rel="${f#"$HOME_DIR"/}"
    # a readable flat name: eventhub__instances__default__events.db
    flat="$(printf '%s' "$rel" | sed 's#/#__#g')"
    "$PY" "$HERE/sqlite_backup.py" "$f" "$PART/sqlite/$flat" || die "SQLite backup failed for $rel (the partial snapshot $PART was kept)"
    echo "backup: sqlite ok  $rel"
    n=$((n + 1))
  done
fi
if [ "${#DSNS[@]}" -gt 0 ]; then
  command -v pg_dump >/dev/null 2>&1 || die "pg_dump not found but a PostgreSQL backend is configured (apt install postgresql-client-16)"
  [ -d "$PART/postgres" ] || mkdir -m 700 "$PART/postgres"
  for d in "${DSNS[@]}"; do
    name="$("$PY" "$HERE/pgrun.py" --print-dbname "$d")"
    "$PY" "$HERE/pgrun.py" --pg-env "$d" -- pg_dump --format=custom --no-password --file "$PART/postgres/$name.dump" \
      || die "pg_dump failed for database $name (the partial snapshot $PART was kept)"
    chmod 600 "$PART/postgres/$name.dump"
    echo "backup: postgres ok  $name"
    m=$((m + 1))
  done
fi

# manifest: sha256sum-style lines, relative paths, so  cd SNAPSHOT && sha256sum -c MANIFEST.sha256  works
( cd "$PART" && : > MANIFEST.sha256 && chmod 600 MANIFEST.sha256
  find . -type f ! -name MANIFEST.sha256 | sed 's#^\./##' | sort | while IFS= read -r rel; do
    printf '%s  %s\n' "$(sha256_of "$rel")" "$rel" >> MANIFEST.sha256
  done )
mv "$PART" "$SNAP"
echo "backup: done: $n SQLite and $m PostgreSQL database(s) in $SNAP (manifest MANIFEST.sha256)"
echo "backup: nothing is ever deleted by this script. Retention is yours; to list snapshots older than 30 days, review:"
echo "  find '$BACKUP_DIR' -mindepth 1 -maxdepth 1 -type d -name '20*Z' -mtime +30 -print"

if [ -n "$OFFBOX_CMD" ]; then
  echo "backup: running the off-box command (not shown; it receives FINNDAEMON_BACKUP_DIR and FINNDAEMON_BACKUP_ROOT)"
  if FINNDAEMON_BACKUP_DIR="$SNAP" FINNDAEMON_BACKUP_ROOT="$BACKUP_DIR" sh -c "$OFFBOX_CMD"; then
    echo "backup: off-box ok"
  else
    echo "backup: ERROR: the off-box command failed; the local snapshot $SNAP is complete" >&2
    exit 3
  fi
else
  echo "backup: no off-box command set (local copy only)"
fi
