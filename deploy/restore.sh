#!/usr/bin/env bash
# Restore ONE SQLite database from a backup snapshot made by deploy/backup.sh. Nothing is deleted: the database being
# replaced is moved aside to <name>.pre-restore-<UTC stamp> (and its -wal/-shm files with it), so a wrong restore can be undone.
#
#   deploy/restore.sh --snapshot DIR --home DIR --db REL [--yes]
#     --snapshot DIR   a snapshot folder (…/20261110T031500Z) with MANIFEST.sha256
#     --home DIR       the data home (FINNDAEMON_HOME, e.g. /opt/FinnDaemon/var)
#     --db REL         path of the database relative to the home, e.g. eventhub/instances/default/events.db
#   The service that owns the database must be STOPPED first (systemctl stop finndaemon-eventhub): the script refuses when
#   a process still holds the file open (fuser/lsof, when available) and asks before it does anything unless --yes.
#   Run it as the service user (sudo -u finndaemon ...) so the restored file is owned by it. PostgreSQL: see docs/deploy_ubuntu.md.
set -euo pipefail
# compat (D43): the pre-2.1 variable names are read for one release; FINNDAEMON_* wins when both are set
for _v in HOME CODE_DIR USER BACKUP_DIR BACKUP_ROOT OFFBOX_CMD_FILE; do eval "[ -n \"\${FINNDAEMON_$_v:-}\" ] || [ -z \"\${FINDAEMON_$_v:-}\" ] || export FINNDAEMON_$_v=\"\$FINDAEMON_$_v\""; done   # compat
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SNAP=""; HOME_DIR=""; REL=""; YES=0; PY="${PYTHON:-python3}"
die() { echo "restore: error: $*" >&2; exit 1; }
while [ $# -gt 0 ]; do
  case "$1" in
    --snapshot) [ $# -ge 2 ] || die "--snapshot needs a value"; SNAP="$2"; shift ;;
    --home) [ $# -ge 2 ] || die "--home needs a value"; HOME_DIR="$2"; shift ;;
    --db) [ $# -ge 2 ] || die "--db needs a value"; REL="$2"; shift ;;
    --yes) YES=1 ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "restore: unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
[ -n "$SNAP" ] && [ -n "$HOME_DIR" ] && [ -n "$REL" ] || { echo "restore: --snapshot, --home and --db are required" >&2; exit 2; }
case "$REL" in /*|*..*) die "--db must be a relative path inside the home" ;; esac
[ -f "$SNAP/MANIFEST.sha256" ] || die "$SNAP has no MANIFEST.sha256 (is it a complete snapshot, not a .partial one?)"
FLAT="$(printf '%s' "$REL" | sed 's#/#__#g')"
SRC="$SNAP/sqlite/$FLAT"
[ -f "$SRC" ] || die "the snapshot has no copy of $REL (looked for sqlite/$FLAT)"
DEST="$HOME_DIR/$REL"

# 1. the manifest must still match
if command -v sha256sum >/dev/null 2>&1; then ( cd "$SNAP" && sha256sum -c MANIFEST.sha256 >/dev/null ) || die "manifest check FAILED: the snapshot is damaged"
else ( cd "$SNAP" && shasum -a 256 -c MANIFEST.sha256 >/dev/null ) || die "manifest check FAILED: the snapshot is damaged"; fi
echo "restore: manifest ok"
"$PY" "$HERE/sqlite_backup.py" --check "$SRC" || die "the snapshot copy fails SQLite's integrity check"
echo "restore: snapshot copy passes integrity_check"

# 2. the database must not be in use
if [ -e "$DEST" ]; then
  if command -v fuser >/dev/null 2>&1 && [ -n "$(fuser "$DEST" 2>/dev/null | tr -d ' \n')" ]; then die "$DEST is open by a running process: stop its service first"; fi
  if command -v lsof >/dev/null 2>&1 && lsof "$DEST" >/dev/null 2>&1; then die "$DEST is open by a running process: stop its service first"; fi
fi
echo "restore: will replace $DEST with the copy from $SNAP$( [ -e "$DEST" ] && echo ' (the current file is kept as .pre-restore-<stamp>)')"
if [ "$YES" -eq 0 ]; then
  printf 'restore: go ahead? [y/N] ' >&2; a=""; read -r a || true
  case "$a" in y|Y|yes) ;; *) die "cancelled; nothing was changed" ;; esac
fi

# 3. move aside, never delete; then copy in with the backup API (clean file, no stale WAL)
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
mkdir -p "$(dirname "$DEST")"
for ext in "" "-wal" "-shm"; do
  [ -e "$DEST$ext" ] && mv "$DEST$ext" "$DEST$ext.pre-restore-$STAMP"
done
"$PY" "$HERE/sqlite_backup.py" "$SRC" "$DEST" || die "copy failed; the previous file is at $DEST.pre-restore-$STAMP"
echo "restore: done. Start the service again, then check:  curl -s http://127.0.0.1:PORT/v1/health"
