#!/usr/bin/env bash
# Offline tests of the Linux mode C uninstaller (deploy/uninstall_linux.sh,
# bin/finndaemon-uninstall) and of the install receipt written by
# deploy/linux_pg.sh. Everything is a throwaway tree under a temp folder with
# stubs for sudo, systemctl, psql, pg_dump, lsof, tar and a FAKE finndaemon; the
mkdir -p "$SRV/bin" "$WS/bin"
# a stub `finndaemon` of the fake prefix: records the call and what existed at that moment, then stops the services it is given (its pid files)
# /opt, ~/.config/systemd/user, the real systemctl, PostgreSQL and ports 87xx
# are never touched. D67: this suite runs only on Linux/WSL (never on macOS).
# Run:  bash tests/test_uninstall_linux.sh   (and /bin/bash tests/test_uninstall_linux.sh)
set -u
umask 022
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
UD="${UNINSTALL_DEPLOY:-$ROOT/deploy}"
T="$(mktemp -d "${TMPDIR:-/tmp}/unlintest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
SLEEPERS="$T/sleepers"
cleanup() { [ -f "$SLEEPERS" ] && while read -r p; do kill "$p" 2>/dev/null; done < "$SLEEPERS"; chmod -R u+w "$T" 2>/dev/null; rm -rf "${T:?}"; }
trap cleanup EXIT
export CALLS="$T/calls" SD_STATE="$T/sd" PGDB="$T/pgdb" PGROLE="$T/pgrole" LSOFMAP="$T/lsofmap" STUB_T="$T"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; if [ -n "${UNDEBUG:-}" ]; then echo "---- out:"; tail -n 25 "$T/out" 2>/dev/null; echo "---- calls:"; tail -n 8 "$CALLS" 2>/dev/null; echo "----"; fi; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
RCM='# receipt-format 2: created = proven absent before the DBA script and present after it; anything else is pre-existing'
VER="$(head -n 1 "$ROOT/share/VERSION" 2>/dev/null)"
OPT="$T/opt"; HM="$T/home"; SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HM/FinnDaemon"; BK="$T/backups"
SDU="$HM/.config/systemd/user"
export EVENTS_PORT=38704 DATA_PORT=38703 NEWS_PORT=38701 SCREENER_PORT=38705 HUB_PORT=38707 DESK_PORT=38706 PREDICTOR_PORT=38708 LOCAL_HUB_PORT=38714
export FINNDAEMON_WAIT_S=5 PGPORT=45432

# ---------------------------------------------------------------- stubs
mkdir -p "$T/bin" "$HM" "$OPT" "$SDU" "$T/src"

# sudo: logs; STUB_EXEC=1 runs the command (stripping sudo flags)
cat > "$T/bin/sudo" <<'E2'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "${STUB_EXEC:-0}" = 1 ] || exit 0
while [ $# -gt 0 ]; do case "$1" in -u) shift 2 ;; -H|-n|-E) shift ;; *) break ;; esac; done
[ $# -gt 0 ] || exit 0
# simulate root: the test tree is ours, make it writable so rm/rmdir succeed
chmod -R u+w "$STUB_T" 2>/dev/null
exec "$@"
E2

# systemctl stub for systemd --user tests
cat > "$T/bin/systemctl" <<'E2'
#!/bin/bash
echo "systemctl $*" >> "$CALLS"
A=("$@")
CMD="${A[0]:-}"
if [ "$CMD" = "--user" ]; then
  CMD="${A[1]:-}"
  shift 2 || shift "$#"
  A=("${A[@]:1}")
fi
case "$CMD" in
  show-environment) exit 0 ;;
  is-active)
    unit="${A[0]:-}"
    [ -e "$SD_STATE/active-$unit" ] && echo "active" && exit 0 || exit 3 ;;
  show)
    prop=""; unit=""
    i=0
    while [ $i -lt ${#A[@]} ]; do
      case "${A[$i]}" in
        -p) prop="${A[$((i+1))]}"; i=$((i+2)) ;;
        --value) i=$((i+1)) ;;
        *) if [ -z "$unit" ]; then unit="${A[$i]}"; fi; i=$((i+1)) ;;
      esac
    done
    case "$prop" in
      ExecMainStartTimestamp)
        [ -e "$SD_STATE/active-$unit" ] && cat "$SD_STATE/active-$unit" 2>/dev/null || echo "" ;;
      ExecMainPID)
        [ -e "$SD_STATE/pid-$unit" ] && cat "$SD_STATE/pid-$unit" 2>/dev/null || echo 0 ;;
      *) echo "" ;;
    esac ;;
  stop)
    unit="${A[0]:-}"
    rm -f "$SD_STATE/active-$unit" 2>/dev/null
    exit 0 ;;
  link|cat|enable|daemon-reload) exit 0 ;;
  *) exit 0 ;;
esac
E2

# psql: logs; answer receipt lookups; create/drop objects
cat > "$T/bin/psql" <<'E2'
#!/bin/bash
echo "psql $*" >> "$CALLS"
a="$*"
nm() { echo "$a" | sed "s/.*$1 *['\"]\([a-z0-9_]*\)['\"].*/\1/"; }
case "$a" in
  *"pg_database where datname = '"*) n="$(nm "datname =")"; grep -qx "$n" "$PGDB" 2>/dev/null && echo 1 ;;
  *"pg_roles where rolname = '"*) n="$(nm "rolname =")"; grep -qx "$n" "$PGROLE" 2>/dev/null && echo 1 ;;
  *DROP\ DATABASE*)
    se='s/.*DROP DATABASE.*EXISTS[^a-z0-9_]*\([a-z0-9_]*\).*/\1/'
    n="$(printf '%s' "$a" | sed "$se")"
    [ -n "$n" ] && grep -vx "$n" "$PGDB" > "$PGDB.n" 2>/dev/null
    mv "$PGDB.n" "$PGDB"
    ;;
  *DROP\ ROLE*)
    se='s/.*DROP ROLE.*EXISTS[^a-z0-9_]*\([a-z0-9_]*\).*/\1/'
    n="$(printf '%s' "$a" | sed "$se")"
    [ -n "$n" ] && grep -vx "$n" "$PGROLE" > "$PGROLE.n" 2>/dev/null
    mv "$PGROLE.n" "$PGROLE"
    ;;
esac
[ -z "${PSQL_SELECT_OUT:-}" ] || case "$a" in *"select 1 from"*) echo "$PSQL_SELECT_OUT"; exit 0 ;; esac
case "$a" in *"DROP "*) : > "$STUB_T/dropped" ;; esac
[ -z "${PSQL_FAIL_AFTER_DROP:-}" ] || [ ! -e "$STUB_T/dropped" ] || case "$a" in *"select 1 from pg_catalog"*) exit 1 ;; esac
case "$a" in *"select 1 from"*) exit 0 ;; esac
[ -z "${PSQL_FAIL:-}" ] || exit 1
exit 0
E2

cat > "$T/bin/pg_dump" <<'E2'
#!/bin/bash
echo "pg_dump $*" >> "$CALLS"
[ -z "${PGDUMP_FAIL:-}" ] || exit 1
f=""; p=""; for a in "$@"; do [ "$p" = "--file" ] && f="$a"; p="$a"; done
[ -z "$f" ] || echo "stub dump of $a" > "$f"
E2
cat > "$T/bin/pg_isready" <<'E2'
#!/bin/sh
echo "pg_isready $*" >> "$CALLS"
[ -e "$STUB_T/pgup" ]
E2
cat > "$T/bin/lsof" <<'E2'
#!/bin/sh
echo "lsof $*" >> "$CALLS"
p=""
for a in "$@"; do case "$a" in -iTCP:*) p="${a#-iTCP:}";; esac; done
if [ -n "$p" ] && [ -f "$LSOFMAP" ]; then
  while read -r port who pid; do
    if [ "$port" = "$p" ]; then
      printf 'COMMAND PID USER FD TYPE\n%s %s me 5u IPv4\n' "$who" "$pid"
    fi
  done < "$LSOFMAP"
fi
exit 0
E2
cat > "$T/bin/tar" <<'E2'
#!/bin/bash
echo "tar $*" >> "$CALLS"
[ "${STUB_TAR_FAIL:-0}" = 1 ] && exit 1
exec /usr/bin/tar "$@"
E2
cat > "$T/bin/date" <<'E2'
#!/bin/sh
[ -n "${STUB_DATE:-}" ] && case "$*" in *%Y%m%dT%H%M%SZ*) echo "$STUB_DATE"; exit 0 ;; esac
exec /bin/date "$@"
E2
printf '#!/bin/sh\nexit 0\n' > "$T/bin/claude"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/agy"
printf '#!/bin/sh\necho 3.12\n' > "$T/bin/python3.12"
chmod +x "$T/bin/"*

# a stub `finndaemon` of the fake prefix: records the call and what existed at that moment, then stops the services it is given (its pid files)
STUBFD='#!/bin/bash
echo "finndaemon $*" >> "$CALLS"
: > "$STOPLOG"
[ "${STUB_STOP_FAIL:-0}" != 1 ] || exit 1
SRVP=""; while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) SRVP="$2"; shift 2 ;;
    --ws-prefix) shift 2 ;;
    stop) shift; break ;;
    *) shift ;;
  esac
done
bs="$(ls -d "$BK"/uninstall-*[0-9]Z 2>/dev/null | wc -l | tr -d " ")"
pe="no"; [ -d "$SRVP/etc" ] && pe=yes
echo "backup_snapshots=$bs prefix_etc=$pe" >> "$STOPLOG"
for s in "$@"; do f="$SRVP/var/run/$s.pid"; [ -f "$f" ] && { kill "$(head -n 1 "$f")" 2>/dev/null; rm -f "$f"; }; done'
export BK SRVP="$SRV" STOPLOG="$T/stoplog"

# test host: stubs first on PATH, temp HOME, /opt, Linux; env -u to clear inherited FINNDAEMON_HOME
host() {
  env PATH="$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Linux INFRA_OPT_ROOT="$OPT" \
    INFRA_SYSTEMD_USER_DIR="$SDU" INFRA_UID=1000 \
    STUB_OPT="$OPT" STUB_EXEC="${STUB_EXEC:-0}" "$@"
}
UNSEQ=0
unin() {   # every run gets its own snapshot name; a test may set STUB_DATE
  UNSEQ=$((UNSEQ + 1))
  STUB_DATE="${STUB_DATE:-$(printf '20300101T%02d%02d%02dZ' $((UNSEQ / 3600)) $((UNSEQ / 60 % 60)) $((UNSEQ % 60)))}" host bash "$UD/uninstall_linux.sh" "$@" </dev/null >"$T/out" 2>&1
}
tree() { ( cd "$T" && find opt home -not -path '*/var/run/*' 2>/dev/null | sort; ls -l "$LINK" 2>/dev/null; ls -l "$SDU"/finndaemon.* "$SDU"/finndaemon-* 2>/dev/null ) | shasum -a 256 | cut -d' ' -f1; }
mutating_calls() { grep -v "^systemctl --user is-active\|^systemctl --user show\|^psql .*select 1\|^lsof " "$CALLS" | grep -q .; }
sleeper() {   # sleeper NAME: a process of the fake install (pid file in the Server prefix); the pid is also in $SLEEPERS
  local pid; pid="$(python3 -c 'import subprocess,sys; print(subprocess.Popen(["python3","-c","import time; time.sleep(300)",sys.argv[1]+"/lib/daemon"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True).pid)' "$SRV")"; echo "$pid" >> "$SLEEPERS"; echo "$pid" > "$SRV/var/run/$1.pid" 2>/dev/null || true; echo "$pid"
}
alive() { kill -0 "$1" 2>/dev/null; }

# create a fake prefix matching what the installer makes (layout.sh check must pass)
mkprefix() {   # mkprefix DIR
  local p="$1"
  install -d -m 750 "$p" "$p/bin" "$p/lib" "$p/share" "$p/share/libexec" "$p/share/systemd-user" "$p/etc" "$p/var" "$p/var/run" "$p/var/log"
  install -d -m 700 "$p/etc/secrets"; echo "$VER" > "$p/share/VERSION"
}
mkcomp() {   # mkcomp PREFIX COMP
  install -d -m 700 "$1/etc/secrets/$2"; ( umask 077; echo stub-key > "$1/etc/secrets/$2/agents.token" )
  install -d -m 750 "$1/var/$2"; ln -sfn "../../etc/secrets/$2" "$1/var/$2/secrets"
}

# services that get a systemd user unit + pid file in the fake install
SERVICES="events data news screener registrar-hub predictor desk proxy"
# map service names to systemd unit names (hyphen-based)
unit_of() { echo "finndaemon-$(echo "$1" | tr '_' '-')"; }

fresh() {   # the whole fake install, with decoys the uninstaller must leave alone
  chmod -R u+w "$T/opt" 2>/dev/null
  if [ -f "$SLEEPERS" ]; then while read -r p; do kill "$p" 2>/dev/null; done < "$SLEEPERS"; : > "$SLEEPERS"; fi
  rm -rf "${T:?}/opt" "${T:?}/home" "${T:?}/backups" "${T:?}/sd" "${T:?}/dropped" "$T/crontab" "$T/pg_objects" "$T/stdin_log"
  mkdir -p "$HM" "$OPT" "$SDU" "$T/sd"
  mkprefix "$SRV"; mkprefix "$WS"; install -d -m 750 "$WS/var/analysts"; install -d -m 700 "$WS/etc/secrets/registrar"
  for c in datafeeder eventhub newsfeeder registrar-hub desk predictor screener proxy; do mkcomp "$SRV" "$c"; done
  mkcomp "$WS" analysts
  printf '%s\n' "$STUBFD" > "$SRV/bin/finndaemon"; chmod 755 "$SRV/bin/finndaemon"
  printf '%s\n' "$STUBFD" > "$WS/bin/not-ours-either"; chmod 755 "$WS/bin/not-ours-either"
  ln -s "$SRV" "$LINK"
  # systemd user units: plain files in share/systemd-user, linked into SDU
  for s in $SERVICES; do
    u="$(unit_of "$s")"
    printf '[Unit]\nDescription=Finndaemon %s\n[Service]\nExecStart=%s/var/lib/daemon\n' "$s" "$SRV" > "$SRV/share/systemd-user/$u.service"
    ln -s "$SRV/share/systemd-user/$u.service" "$SDU/$u.service"
  done
  # a timer too (for jobs)
  printf '[Unit]\nDescription=Finndaemon backup job\n' > "$SRV/share/systemd-user/finndaemon-backup.timer"
  ln -s "$SRV/share/systemd-user/finndaemon-backup.timer" "$SDU/finndaemon-backup.timer"
  # decoys: the owner's live things
  mkdir -p "$HM/.findaemon/data" "$HM/.finn" "$HM/.analysts" "$HM/.registrar" "$HM/.eventhub-local" "$HM/.trading" "$OPT/FinnDaemon-2.0/share"
  touch "$HM/.findaemon/data/market.db" "$HM/.finn/x" "$HM/.analysts/x" "$HM/.registrar/x" "$HM/.eventhub-local/x" "$HM/.trading/x"
  ls -la "$HM/.findaemon/data" > /dev/null 2>&1
  # a decoy unit in SDU that is NOT ours (points to another version)
  printf '[Unit]\nDescription=Foreign\n' > "$T/foreign.service"
  ln -s "$T/foreign.service" "$SDU/finndaemon-foreign.service"
  : > "$PGDB"; : > "$PGROLE"
  ( umask 077; printf '# receipt\n%s\npgport 45432\ndatabase fd_created created\ndatabase fd_created_test created\ndatabase datafeeder pre-existing\nrole fd_created created\nrole datafeeder pre-existing\nrole findaemon pre-existing\n' "$RCM" > "$SRV/etc/install.receipt" )
  printf '%s\n' fd_created fd_created_test datafeeder > "$PGDB"; printf '%s\n' fd_created datafeeder findaemon > "$PGROLE"
}

echo "# arguments and refusals (nothing may happen)"
fresh; before="$(tree)"
unin; rc=$?
check "no --backup-dir: refused (exit 2), nothing changed" '[ $rc -eq 2 ] && grep -q -- "--backup-dir DIR is required" "$T/out" && [ "$(tree)" = "$before" ]'
unin --backup-dir ""; rc=$?
check "an empty --backup-dir value is refused" '[ $rc -eq 2 ] && grep -q "non-empty" "$T/out"'
for pair in "$SRV/backup" "$WS/sub/dir" "$LINK/backup"; do
  unin --backup-dir "$pair" --yes; rc=$?
  check "--backup-dir inside a prefix or the link is refused, executes nothing: $(echo "$pair" | sed "s#$T#T#")" '[ $rc -eq 2 ] && grep -q "lies inside" "$T/out" && [ "$(tree)" = "$before" ] && ! mutating_calls'
done

echo "# bin/finndaemon-uninstall dispatch (Linux uname-gate)"
# helper: run the wrapper through the stub host (INFRA_UNAME_S=Linux by default)
unind() {
  UNSEQ=$((UNSEQ + 1))
  STUB_DATE="${STUB_DATE:-$(printf '20300101T%02d%02d%02dZ' $((UNSEQ / 3600)) $((UNSEQ / 60 % 60)) $((UNSEQ % 60)))}" host bash "$ROOT/bin/finndaemon-uninstall" "$@" </dev/null >"$T/out" 2>&1
}

# Test 1: wrapper under INFRA_UNAME_S=Linux dispatches to deploy/uninstall_linux.sh
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
unind --backup-dir "$BK"; rc=$?
check "wrapper (INFRA_UNAME_S=Linux) dispatches to deploy/uninstall_linux.sh: exit 0, dry-run output appears" '[ $rc -eq 0 ] && grep -q "DRY RUN" "$T/out" && grep -q "dry run: nothing was changed" "$T/out"'
check "dispatch dry run: tree unchanged, process alive, backup dir not created, nothing mutated" '[ "$(tree)" = "$before" ] && alive "$pid1" && [ ! -e "$BK" ] && ! mutating_calls'

# Test 2: the wrapper follows a symlinked entry point
ln -s "$ROOT/bin/finndaemon-uninstall" "$T/entry-link"
bash "$T/entry-link" --help > "$T/out" 2>&1; rc=$?
check "the entry follows a symlink to the clone (--help prints usage with DRY RUN BY DEFAULT)" '[ $rc -eq 0 ] && grep -q "DRY RUN BY DEFAULT" "$T/out"'

# Test 3: unsupported OS exits 2 with the message and runs nothing
: > "$CALLS"
env INFRA_UNAME_S=SunOS bash "$ROOT/bin/finndaemon-uninstall" --backup-dir "$BK" > "$T/out" 2>&1; rc=$?
check "INFRA_UNAME_S=SunOS: exit 2, 'unsupported OS' message names SunOS, nothing runs" '[ $rc -eq 2 ] && grep -q "unsupported OS" "$T/out" && grep -q "SunOS" "$T/out" && ! grep -q . "$CALLS"'

# Test 4: --help through the wrapper mentions the Linux script's flags
bash "$ROOT/bin/finndaemon-uninstall" --help > "$T/out" 2>&1; rc=$?
check "wrapper --help (Linux) mentions --backup-dir, --drop-databases, --receipt (proves the Linux script was exec'd, not the macOS one)" \
  '[ $rc -eq 0 ] && grep -q "DRY RUN BY DEFAULT" "$T/out" && grep -q -- "--backup-dir" "$T/out" && grep -q -- "--drop-databases" "$T/out" && grep -q -- "--receipt" "$T/out"'

echo "# dry run (the default): every step is a + line, nothing runs"
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
unin --backup-dir "$BK"; rc=$?
check "dry run exits 0 and says so" '[ $rc -eq 0 ] && grep -q "DRY RUN" "$T/out" && grep -q "dry run: nothing was changed" "$T/out"'
check "dry run: the tree is byte-for-byte the same (nothing created, stopped or removed)" '[ "$(tree)" = "$before" ] && [ ! -e "$BK" ] && alive "$pid1" && [ -L "$LINK" ]'
check "dry run: no sudo, no systemctl stop, no psql, no pg_dump, no tar, no stub finndaemon call" \
  '! grep -q "^sudo" "$CALLS" && ! grep -q "^systemctl --user stop" "$CALLS" && ! grep -q "^psql" "$CALLS" && ! grep -q "^pg_dump" "$CALLS" && ! grep -q "^tar " "$CALLS" && ! grep -q "^finndaemon" "$CALLS"'
check "dry run prints the steps: backup (tar, backup.sh), stop, find -exec rm -rf, rm of link, root lines" \
  'grep -q "^+ tar -czf" "$T/out" && grep -q "backup.sh --backup-dir" "$T/out" && grep -q "^+ $SRV/bin/finndaemon --prefix" "$T/out" && grep -q "^+ systemctl --user stop" "$T/out" && grep -q "^+ find $SRV -mindepth 1" "$T/out" && grep -q "^+ find $WS -mindepth 1" "$T/out" && grep -q "sudo rm -- $LINK" "$T/out"'
check "dry run: PostgreSQL is not dropped and the system commands are only printed" 'grep -q "nothing was dropped (default)" "$T/out" && ! grep -q "^+ psql" "$T/out"'
check "preflight shows what exists: process of ours, the link, the unit symlink, the receipt counts" 'grep -q "process:.*data pid $pid1 (ours" "$T/out" && grep -q "symlink.*$LINK -> $SRV (ours)" "$T/out" && grep -q "systemd unit.*finndaemon-data.service (ours" "$T/out" && grep -q "receipt:.*3 created, 3 pre-existing" "$T/out"'
check "foreign unit (finndaemon-foreign.service) is listed as NOT ours" 'grep -q "finndaemon-foreign.*NOT ours" "$T/out"'

echo "# dry run with --drop-databases prints the drops of created names only"
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
unin --backup-dir "$BK" --drop-databases; rc=$?
check "dry run with --drop-databases prints the drops of created names only and runs none" '[ $rc -eq 0 ] && grep -q "DROP DATABASE IF EXISTS \"fd_created\"" "$T/out" && ! grep -q "DROP DATABASE IF EXISTS \"datafeeder\"" "$T/out" && ! grep -q "DROP ROLE IF EXISTS \"findaemon\"" "$T/out" && ! grep -q "^psql.*DROP" "$CALLS" && [ "$(tree)" = "$before" ]'

echo "# a real run: backup first, then stop, then remove"
fresh; pid1="$(sleeper data)"; pid2="$(sleeper events)"; : > "$CALLS"
install -d -m 700 "$SRV/etc/secrets/desk"; for k in analyst counsel feeder; do ( umask 077; echo stub-key > "$SRV/etc/secrets/desk/$k.token" ); done
# mark units as active in the systemctl stub
for s in $SERVICES; do u="$(unit_of "$s")"; echo "2030-01-01 00:00:00 UTC" > "$T/sd/active-$u.service"; done
unin --backup-dir "$BK" --yes; rc=$?
check "a real run without --approve-sudo (/opt is writable here) finishes, exit 0" '[ $rc -eq 0 ] && grep -q "everything requested is gone and verified" "$T/out"'
check "BACKUP BEFORE STOP: when the stub finndaemon ran, the verified snapshot already existed and the prefix was still whole" 'grep -q "backup_snapshots=1 prefix_etc=yes" "$STOPLOG"'
check "the order in the call log: tar, then the stop" 'a="$(grep -n "^tar -czf" "$CALLS" | head -n 1 | cut -d: -f1)"; b="$(grep -n "^finndaemon" "$CALLS" | head -n 1 | cut -d: -f1)"; [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]'
check "stop goes through finndaemon stop with exactly the services whose pid file is alive" 'grep -qx "finndaemon --prefix $SRV --ws-prefix $WS stop data events" "$CALLS" && ! alive "$pid1" && ! alive "$pid2"'
snap="$(ls -d "$BK"/uninstall-*Z 2>/dev/null | head -n 1)"
check "snapshot: backup dir 700, snapshot dir 700, every file 600, no .partial left" '[ -d "$snap" ] && [ "$(mode_of "$BK")" = 700 ] && [ "$(mode_of "$snap")" = 700 ] && [ -z "$(find "$snap" -type f -not -perm 600)" ] && [ -z "$(ls -d "$BK"/*.partial 2>/dev/null)" ]'
check "snapshot holds both etc+var archives, the sqlite copies (backup.sh), the receipt copy, the removal list and a verified manifest" '[ -s "$snap/server-etc-var.tar.gz" ] && [ -s "$snap/workstation-etc-var.tar.gz" ] && [ -s "$snap/install.receipt" ] && [ -s "$snap/removal-list.txt" ] && ( cd "$snap" && shasum -a 256 -c MANIFEST.sha256 >/dev/null 2>&1 )'
check "the archive lists, keeps etc/secrets at mode 700 and the secret file at 600" 'mkdir -p "$T/x" && tar -xzpf "$snap/server-etc-var.tar.gz" -C "$T/x" && [ "$(mode_of "$T/x/FinnDaemon-$VER/etc/secrets")" = 700 ] && [ "$(mode_of "$T/x/FinnDaemon-$VER/etc/secrets/datafeeder/agents.token")" = 600 ] && tar -tzf "$snap/server-etc-var.tar.gz" | grep -q "etc/secrets/datafeeder/agents.token"'
check "the removal list names both prefixes, the link and the unit symlinks" 'grep -q "directory $SRV" "$snap/removal-list.txt" && grep -q "directory $WS" "$snap/removal-list.txt" && grep -q "symlink $LINK" "$snap/removal-list.txt" && grep -q "finndaemon-data.service" "$snap/removal-list.txt"'
check "removed: both prefixes (folders too), the symlink, the unit symlinks" '[ ! -e "$SRV" ] && [ ! -e "$WS" ] && [ ! -L "$LINK" ] && [ ! -L "$SDU/finndaemon-data.service" ]'
check "kept: the owner live homes, foreign unit, another version prefix, /opt itself, the home" '[ -f "$HM/.findaemon/data/market.db" ] && [ -d "$HM/.finn" ] && [ -d "$HM/.analysts" ] && [ -d "$OPT/FinnDaemon-2.0/share" ] && [ -d "$OPT" ] && [ -d "$HM" ] && [ -L "$SDU/finndaemon-foreign.service" ]'
check "PostgreSQL untouched by default: no DROP, and the databases and roles are all still there" '! grep -q "DROP" "$CALLS" && grep -qx fd_created "$PGDB" && grep -qx datafeeder "$PGDB" && grep -qx findaemon "$PGROLE"'
check "no sudo was run" '! grep -q "^sudo" "$CALLS"'

echo "# idempotent: a second run says already gone, exits 0 and does nothing"
before="$(tree)"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "IDEMPOTENT: a second run says already gone, exits 0 and does nothing" '[ $rc -eq 0 ] && grep -q "already gone" "$T/out" && [ "$(ls -d "$BK"/uninstall-*Z 2>/dev/null | wc -l | tr -d " ")" = 1 ] && ! mutating_calls && [ "$(tree)" = "$before" ]'

echo "# backup failure aborts the whole run"
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
STUB_TAR_FAIL=1 unin --backup-dir "$BK" --yes; rc=$?
check "tar fails: exit 1, BACKUP FAILED, nothing stopped (process alive, stub finndaemon never called), nothing removed" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && alive "$pid1" && ! grep -q "^finndaemon" "$CALLS" && [ "$(tree)" = "$before" ] && [ -L "$LINK" ]'
check "the partial backup is kept and named, no final snapshot exists" 'ls -d "$BK"/uninstall-*.partial >/dev/null 2>&1 && [ -z "$(ls -d "$BK"/uninstall-*Z 2>/dev/null)" ]'

echo "# stop: only what is ours; a port held by another pid is left"
fresh; mine="$(sleeper data)"; : > "$CALLS"; echo "$DATA_PORT NotOurs 99999" > "$LSOFMAP"
unin --backup-dir "$BK" --yes; rc=$?
check "a listener whose pid is not in our pid files is reported NOT OURS, left running, and does not fail the run" '[ $rc -eq 0 ] && grep -q "port $DATA_PORT: held by NotOurs pid 99999: NOT OURS, left alone" "$T/out"'
check "a port held by nothing of ours is reported as such" 'grep -q "port.*NOT OURS" "$T/out"'
check "stub finndaemon stop called with our pid file's service" \
  'grep -qx "finndaemon --prefix $SRV --ws-prefix $WS stop data" "$CALLS"'

echo "# stop failure: our process still running"
fresh; mine="$(sleeper data)"; : > "$CALLS"; before="$(tree)"
STUB_STOP_FAIL=1 unin --backup-dir "$BK" --yes; rc=$?
check "our process still running after the stop: exit 1, STOP FAILED, nothing removed, not killed by us" '[ $rc -eq 1 ] && grep -q "STOP FAILED" "$T/out" && alive "$mine" && [ -d "$SRV/etc" ] && [ -d "$WS/etc" ] && [ -L "$LINK" ]'

echo "# never kills by name or port"
fresh; mine="$(sleeper data)"; : > "$CALLS"
unin --backup-dir "$BK" --yes --prefix "$SRV" 2>/dev/null
check "never kills by name or port: no kill/pkill/killall command exists in the script" '! grep -v "^ *#" "$UD/uninstall_linux.sh" | grep -E "(^|[ ;(|&])(pkill|killall|kill( -[0-9A-Za-z]+)? )" | grep -vq "kill -0"'
check "kill -0 is the only kill used (for liveness checks)" '! grep -v "^ *#" "$UD/uninstall_linux.sh" | grep -E "(^|[ ;(|&])kill( -[0-9A-Za-z]+)? " | grep -vq "kill -0"'

echo "# removal is limited to what the installer created; the root steps need --approve-sudo"
fresh; chmod 555 "$OPT"; mine="$(sleeper data)"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "/opt not writable and no --approve-sudo: exit 1, the exact sudo lines are printed, sudo is never run" '[ $rc -eq 1 ] && grep -q "ROOT STEP.*sudo rm -- $LINK" "$T/out" && grep -q "ROOT STEP.*sudo rmdir -- $SRV" "$T/out" && ! grep -q "^sudo" "$CALLS"'
check "the symlink is still there, the prefix contents are gone (user-owned), the Workstation is gone, the process is stopped" '[ -L "$LINK" ] && [ -d "$SRV" ] && [ -z "$(ls -A "$SRV")" ] && [ ! -e "$WS" ] && ! alive "$mine"'
: > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "a second run without --approve-sudo is stable: the emptied folder is recognised, still exit 1 with the same two lines, no sudo" '[ $rc -eq 1 ] && grep -q "emptied by an earlier run" "$T/out" && grep -q "ROOT STEP.*sudo rm -- $LINK" "$T/out" && ! grep -q "^sudo" "$CALLS" && [ -L "$LINK" ]'
: > "$CALLS"
STUB_EXEC=1 unin --backup-dir "$BK" --yes --approve-sudo; rc=$?
check "with --approve-sudo exactly two sudo commands run: sudo rm <link>, then sudo rmdir <prefix>; exit 0" '[ $rc -eq 0 ] && [ "$(grep -c "^sudo" "$CALLS")" = 2 ] && [ "$(grep "^sudo" "$CALLS" | sed -n 1p)" = "sudo rm -- $LINK" ] && [ "$(grep "^sudo" "$CALLS" | sed -n 2p)" = "sudo rmdir -- $SRV" ] && [ ! -e "$SRV" ] && [ ! -L "$LINK" ]'
chmod 755 "$OPT"

echo "# /opt/FinnDaemon pointing at ANOTHER version: our link logic leaves it"
fresh; rm "$LINK"; ln -s "$OPT/FinnDaemon-2.0" "$LINK"; : > "$CALLS"
unin --backup-dir "$BK" --yes --prefix "$SRV"; rc=$?
check "/opt/FinnDaemon pointing at ANOTHER version: our link logic leaves it, and the shared Workstation prefix is kept" '[ $rc -eq 0 ] && [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$OPT/FinnDaemon-2.0" ] && [ -d "$WS/etc" ] && grep -q "KEPT" "$T/out" && [ ! -e "$SRV" ]'

echo "# --workstation-home forwarded to finndaemon stop as --ws-prefix"
fresh; mv "$WS" "$HM/FinnDaemon-alt"; mine="$(sleeper data)"; : > "$CALLS"
unin --backup-dir "$BK" --yes --workstation-home "$HM/FinnDaemon-alt"; rc=$?
check "--workstation-home reaches finndaemon stop as --ws-prefix" '[ $rc -eq 0 ] && grep -qx "finndaemon --prefix $SRV --ws-prefix $HM/FinnDaemon-alt stop data" "$CALLS"'

echo "# --drop-databases while another Server version is live"
fresh; mkdir -p "$OPT/FinnDaemon-9.8/share"; echo 9.8 > "$OPT/FinnDaemon-9.8/share/VERSION"; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "--drop-databases while another Server version is live drops nothing, says why, exits 1 (the removal itself still happened)" '[ $rc -eq 1 ] && ! grep -q "DROP" "$CALLS" && grep -q "drop-databases skipped" "$T/out" && ! grep -q "DROP" "$T/out"'

echo "# --drop-databases: only the names the receipt records as created"
fresh; : > "$CALLS"
: > "$T/dropped"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "drops exactly fd_created, fd_created_test (databases) and fd_created (role)" '[ $rc -eq 0 ] && grep -q "DROP DATABASE IF EXISTS \"fd_created\"" "$CALLS" && grep -q "DROP DATABASE IF EXISTS \"fd_created_test\"" "$CALLS" && grep -q "DROP ROLE IF EXISTS \"fd_created\"" "$CALLS" && [ "$(grep -c "DROP" "$CALLS")" = 3 ]'
check "the pre-existing datafeeder database and role and the findaemon role are NEVER dropped (still in the cluster)" '! grep -q "DROP.*\"datafeeder\"" "$CALLS" && ! grep -q "DROP.*\"findaemon\"" "$CALLS" && grep -qx datafeeder "$PGDB" && grep -qx datafeeder "$PGROLE" && grep -qx findaemon "$PGROLE" && ! grep -qx fd_created "$PGDB" && ! grep -qx fd_created "$PGROLE"'

echo "# a name that is BOTH created and pre-existing in the receipt is never dropped"
fresh; printf '%s\npgport 45432\ndatabase datafeeder created\ndatabase datafeeder pre-existing\nrole datafeeder created\nrole datafeeder pre-existing\n' "$RCM" > "$SRV/etc/install.receipt"; chmod 600 "$SRV/etc/install.receipt"; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "a name that is BOTH created and pre-existing in the receipt is never dropped (pre-existing wins)" '[ $rc -eq 0 ] && ! grep -q "DROP" "$CALLS" && grep -qx datafeeder "$PGDB"'

echo "# a tampered receipt cannot drop postgres, the administrator, or a name with odd characters"
fresh
rcpt="$T/tampered.receipt"
printf '%s\npgport 45432\ndatabase postgres created\n' "$RCM" > "$rcpt"
printf 'role %s created\n' "$(id -un)" >> "$rcpt"
printf 'role bad-name created\ndatabase Evil;x created\n' >> "$rcpt"
cp "$rcpt" "$SRV/etc/install.receipt"
chmod 600 "$SRV/etc/install.receipt"
: > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
tname="a tampered receipt cannot drop postgres, the administrator"
tname="$tname, or a name with odd characters"
check "$tname" '! grep -q "DROP" "$CALLS"'
check "tampered receipt: postgres refused as system/administrator name" \
  'grep -q "refusing to drop.*postgres.*system or administrator" "$T/out"'
check "tampered receipt: bad-name and Evil;x never reach a DROP" \
  '! grep -q "bad-name.*DROP\|Evil.*DROP" "$CALLS"'

echo "# without --drop-databases the receipt is only reported"
fresh; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "without --drop-databases the receipt is only reported: no DROP" '[ $rc -eq 0 ] && ! grep -q "DROP" "$CALLS" && grep -q "nothing was dropped (default)" "$T/out"'

echo "# receipt trust: symlink, missing marker, wrong port, *.UNTRUSTED"
fresh; : > "$CALLS"

# symlinked receipt
ln -sf "$T/elsewhere-receipt" "$SRV/etc/install.receipt"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "a symlinked receipt with --drop-databases is refused (NOT trusted)" '[ $rc -eq 2 ] && grep -q "symbolic link" "$T/out" && ! grep -q "DROP" "$CALLS"'
rm -f "$SRV/etc/install.receipt"; ln -sf "$T/elsewhere-receipt" "$SRV/etc/install.receipt"
unin --backup-dir "$BK" --yes; rc=$?
check "a symlinked receipt without --drop-databases is reported NOT TRUSTED but the run succeeds" '[ $rc -eq 0 ] && grep -q "NOT TRUSTED.*symbolic link" "$T/out"'

fresh
# missing format marker (first build receipt)
printf '# old\npgport 45432\ndatabase fd_created created\nrole fd_created created\n' > "$SRV/etc/install.receipt"; chmod 600 "$SRV/etc/install.receipt"
unin --backup-dir "$BK" --yes; rc=$?
check "a receipt without the format-2 marker is NOT TRUSTED" '[ $rc -eq 0 ] && grep -q "NOT TRUSTED.*receipt-format 2" "$T/out"'

fresh
# wrong PGPORT
printf '# receipt\n%s\npgport 45432\ndatabase fd_created created\ndatabase fd_created_test created\nrole fd_created created\n' "$RCM" > "$SRV/etc/install.receipt"; chmod 600 "$SRV/etc/install.receipt"
PGPORT=45433 unin --backup-dir "$BK" --yes; rc=$?
check "a PGPORT differing from the receipt port is NOT TRUSTED" \
  '[ $rc -eq 0 ] && grep -q "PGPORT=45433 is set" "$T/out"'

# --receipt with *.UNTRUSTED is refused
unin --backup-dir "$BK" --yes --drop-databases --receipt "$SRV/etc/install.receipt.UNTRUSTED"; rc=$?
check "--receipt with a *.UNTRUSTED file is refused" '[ $rc -eq 2 ] && grep -q "UNTRUSTED.*never accepted" "$T/out"'

# --receipt with a trusted receipt from backup (after prefix is gone)
fresh; rm -rf "$OPT/FinnDaemon-2.0"; : > "$CALLS"
: > "$T/dropped"
unin --backup-dir "$BK" --yes >/dev/null 2>&1; snap="$(ls -d "$BK"/uninstall-*Z | head -n 1)"
rm -rf "$SRV"
unin --backup-dir "$BK" --yes --drop-databases --receipt "$snap/install.receipt"; rc=$?
check "--receipt from backup after prefix is gone: dumps before dropping, exit 0" '[ $rc -eq 0 ] && [ ! -e "$SRV" ] && grep -q "^pg_dump" "$CALLS" && grep -q "DROP DATABASE" "$CALLS"'

echo "# U13: verification of a drop"
fresh; : > "$CALLS"; rm -f "$T/dropped"
PSQL_FAIL_AFTER_DROP=1 unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "U13: a database that cannot be asked after the drop is NOT reported as dropped (verified); exit 1" '[ $rc -eq 1 ] && ! grep -q "dropped (verified)" "$T/out" && grep -q "could not verify the drop" "$T/out"'

echo "# U14: ~user backup dir is refused"
fresh
unin --backup-dir "~root/bk"; rc=$?
check "U14: ~user is refused, not turned into \$HOMEuser" '[ $rc -eq 2 ] && grep -q "not expanded" "$T/out"'
unin --backup-dir "~/bkt"; rc=$?
check "U14: ~/path expands to HOME/path" '[ $rc -eq 0 ] && grep -q "backup dir:.*$HM/bkt" "$T/out"'

echo "# U15: no terminal for the prompt"
if ( : </dev/tty ) 2>/dev/null; then echo "skip - U15 needs a run without a controlling terminal"
else
  fresh; unin --backup-dir "$BK" --execute; rc=$?
  check "U15: --execute without --yes and without a terminal stops cleanly (not 'unbound variable'), nothing changed" '[ $rc -eq 2 ] && grep -q "stopped by you" "$T/out" && ! grep -q "unbound" "$T/out" && [ -d "$SRV/etc" ]'
  fresh; rm -rf "$WS" "${OURLA:-}" "$LINK"; find "$SRV" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null; : > "$SLEEPERS"
  unin --backup-dir "$BK" --execute; rc=$?
  check "U15: the same with only an emptied Server folder left (the prompt variable was unset there)" '[ $rc -eq 2 ] && grep -q "stopped by you" "$T/out" && ! grep -q "unbound" "$T/out" && [ -d "$SRV" ]'
fi

echo "# U16: a Workstation folder whose parent you cannot write"
fresh; chmod 555 "$HM"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
chmod 755 "$HM"
check "U16: a Workstation folder whose parent you cannot write is reported as such, never queued as a sudo line" '[ $rc -eq 1 ] && ! grep -q "sudo rmdir" "$T/out" && grep -q "could not remove the empty folder $WS" "$T/out"'

echo "# source guards: the removal function refuses an empty variable, root, a relative path, a non-prefix, a symlink, a folder without share/VERSION"
check "source guards: the removal function refuses an empty variable, root, a relative path, a non-prefix, a symlink, a folder without share/VERSION" \
  'for k in "empty or root path refused" "refusing relative path" "it is not one of the two prefixes" "not a real directory" "no share/VERSION"; do grep -qF "$k" "$UD/uninstall_linux.sh" || exit 1; done; grep -q "^set -u" "$UD/uninstall_linux.sh"'

echo "# the install receipt: format 2 marker and pgport line"
fresh
R="$SRV/etc/install.receipt"
check "the receipt file has the format-2 marker and a pgport line" 'grep -q "^# receipt-format 2:" "$R" && grep -q "^pgport 45432$" "$R"'

echo "# summary"
echo "PASS=$pass FAIL=$fail"
[ "$fail" -eq 0 ]
