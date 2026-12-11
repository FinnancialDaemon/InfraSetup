#!/usr/bin/env bash
# Offline tests of the macOS mode C uninstaller (deploy/uninstall_macos.sh, bin/finndaemon-uninstall) and of the install receipt written by
# deploy/macos_pg.sh. Everything is a throwaway tree under a temp folder with stubs for sudo, brew, psql, pg_dump, pg_ctl, pg_isready, tar (to fail on
# demand), lsof and a FAKE launchctl; the finndaemon of the fake prefix is a stub. The real installer, the real uninstaller on a real prefix, /opt,
# ~/Library, launchctl, PostgreSQL and the ports 87xx are never touched. Optional: UNINSTALL_DEPLOY=DIR runs another copy of deploy/ (to prove a test can fail).
# Run:  bash tests/test_uninstall_macos.sh   (and /bin/bash tests/test_uninstall_macos.sh)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
UD="${UNINSTALL_DEPLOY:-$ROOT/deploy}"
T="$(mktemp -d "${TMPDIR:-/tmp}/unintest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
SLEEPERS="$T/sleepers"
cleanup() { [ -f "$SLEEPERS" ] && while read -r p; do kill "$p" 2>/dev/null; done < "$SLEEPERS"; chmod -R u+w "$T" 2>/dev/null; rm -rf "${T:?}"; }
trap cleanup EXIT
export CALLS="$T/calls" LD_STATE="$T/ld" LD_PRINT="$T/ldp" STUB_T="$T" PGDB="$T/pgdb" PGROLE="$T/pgrole" STOPLOG="$T/stoplog" LSOFMAP="$T/lsofmap"
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; if [ -n "${UNDEBUG:-}" ]; then echo "---- out:"; tail -n 25 "$T/out" 2>/dev/null; echo "---- calls:"; tail -n 8 "$CALLS" 2>/dev/null; echo "----"; fi; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
VER="$(head -n 1 "$ROOT/share/VERSION")"
RCM='# receipt-format 2: created = proven absent before the DBA script and present after it; anything else is pre-existing'   # the marker text of the earlier build: receipts it wrote must still be accepted (the marker is recognised by its `# receipt-format 2:` prefix)
OPT="$T/opt"; HM="$T/home"; SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HM/FinnDaemon"; BK="$T/backups"; LA="$HM/Library/LaunchAgents"; BREWP="$T/brewp"
export EVENTS_PORT=38704 DATA_PORT=38703 NEWS_PORT=38701 SCREENER_PORT=38705 HUB_PORT=38707 DESK_PORT=38706 PREDICTOR_PORT=38708 LOCAL_HUB_PORT=38714
export FINNDAEMON_WAIT_S=5 PGPORT=45432

# ---------------------------------------------------------------------------------------------------------------- stubs
mkdir -p "$T/bin" "$BREWP/var/postgresql@17" "$BREWP/opt/postgresql@17/bin"
cat > "$T/bin/sudo" <<'E2'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "${STUB_EXEC:-0}" = 1 ] || exit 0
chmod u+w "$STUB_OPT"; "$@"; rc=$?; chmod u-w "$STUB_OPT"; exit $rc
E2
cat > "$T/bin/brew" <<'E2'
#!/bin/bash
echo "brew $*" >> "$CALLS"
case "$*" in "--prefix") echo "$BREWP" ;; esac
exit 0
E2
cat > "$T/bin/psql" <<'E2'
#!/bin/bash
echo "psql $*" >> "$CALLS"
a="$*"
nm() { echo "$a" | sed "s/.*$1 *['\"]\([a-z0-9_]*\)['\"].*/\1/"; }
case "$a" in
  *"pg_database where datname = '"*) n="$(nm "datname =")"; grep -qx "$n" "$PGDB" 2>/dev/null && echo 1 ;;
  *"pg_roles where rolname = '"*) n="$(nm "rolname =")"; grep -qx "$n" "$PGROLE" 2>/dev/null && echo 1 ;;
  *'DROP DATABASE IF EXISTS "'*) n="$(nm "EXISTS")"; grep -vx "$n" "$PGDB" > "$PGDB.n"; mv "$PGDB.n" "$PGDB" ;;
  *'DROP ROLE IF EXISTS "'*) n="$(nm "EXISTS")"; grep -vx "$n" "$PGROLE" > "$PGROLE.n"; mv "$PGROLE.n" "$PGROLE" ;;
esac
[ -z "${PSQL_SELECT_OUT:-}" ] || case "$a" in *"select 1 from"*) echo "$PSQL_SELECT_OUT"; exit 0 ;; esac
case "$a" in *"DROP "*) : > "$STUB_T/dropped" ;; esac
[ -z "${PSQL_FAIL_AFTER_DROP:-}" ] || [ ! -e "$STUB_T/dropped" ] || case "$a" in *"select 1 from"*) exit 1 ;; esac
[ -z "${PSQL_SELECT_FAIL_AFTER_SCRIPT:-}" ] || [ ! -e "$STUB_T/scriptran" ] || case "$a" in *"pg_catalog.pg_"*) exit 1 ;; esac
# a DBA script run (-f FILE -v dbname=.. [-v role=..|role_prefix=..|owner_role=..]): the stub makes what the real script would make (PSQL_SCRIPT=nothing: it makes nothing;
# PSQL_SCRIPT=fail: it makes the database and then fails, like a script that dies half way)
case "$a" in *" -f "*)
  : > "$STUB_T/scriptran"
  v() { echo "$a" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1; }
  [ "${PSQL_SCRIPT:-}" != nothing ] || exit 0
  db="$(v dbname)"; rp="$(v role_prefix)"; r1="$(v role)"; ow="$(v owner_role)"
  if [ -n "$db" ]; then grep -qx "$db" "$PGDB" 2>/dev/null || echo "$db" >> "$PGDB"; fi
  roles=""
  if [ -n "$ow" ]; then roles="$ow $(v intake_role) $(v run_role)"
  elif [ -n "$rp" ]; then roles="${rp}_owner ${rp}_app ${rp}_ro ${rp}_release ${rp}_predictor"
  elif [ -n "$r1" ]; then roles="$r1"
  else roles="registrar_owner registrar_app registrar_ro predictor_app registrar_release registrar_filer registrar_tracker"; fi
  for r in $roles; do grep -qx "$r" "$PGROLE" 2>/dev/null || echo "$r" >> "$PGROLE"; done
  [ "${PSQL_SCRIPT:-}" != fail ] || exit 1
  ;; esac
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
#!/bin/bash
[ -e "$STUB_T/pgup" ]
E2
cat > "$T/bin/pg_ctl" <<'E2'
#!/bin/bash
echo "pg_ctl $*" >> "$CALLS"
for a in "$@"; do last="$a"; done
case "$last" in start) : > "$STUB_T/pgup" ;; stop) rm -f "$STUB_T/pgup" ;; esac
E2
cat > "$T/bin/tar" <<'E2'
#!/bin/bash
echo "tar $*" >> "$CALLS"
[ "${STUB_TAR_FAIL:-0}" = 1 ] && exit 1
exec /usr/bin/tar "$@"
E2
cat > "$T/bin/lsof" <<'E2'
#!/bin/sh
# lsof -nP -iTCP:PORT -sTCP:LISTEN: the map file holds "PORT COMMAND PID"
for a in "$@"; do case "$a" in -iTCP:*) port="${a#-iTCP:}" ;; esac; done
[ -f "$LSOFMAP" ] && while read -r p c pid; do [ "$p" = "$port" ] && { echo "COMMAND PID USER"; echo "$c $pid me"; }; done < "$LSOFMAP"
exit 0
E2
cp "$ROOT/tests/stubs/launchctl" "$T/bin/launchctl"
ln -s "$T/bin/pg_dump" "$BREWP/opt/postgresql@17/bin/pg_dump"   # Homebrew's keg-only dir: not on PATH
cat > "$T/bin/date" <<'E2'
#!/bin/sh
[ -n "${STUB_DATE:-}" ] && case "$*" in *%Y%m%dT%H%M%SZ*) echo "$STUB_DATE"; exit 0 ;; esac
exec /bin/date "$@"
E2
chmod +x "$T/bin/"*

# a stub `finndaemon` of the fake prefix: records the call and what existed at that moment, then stops the services it is given (its pid files)
STUBFD='#!/bin/bash
echo "finndaemon $*" >> "$CALLS"
echo "backup_snapshots=$(ls -d "$BK"/uninstall-*[0-9]Z 2>/dev/null | wc -l | tr -d " ") prefix_etc=$([ -d "$SRVP/etc" ] && echo yes || echo no)" >> "$STOPLOG"
[ "${STUB_STOP_FAIL:-0}" != 1 ] || exit 1
shift 4; [ "$1" = stop ] || exit 2; shift
for s in "$@"; do f="$SRVP/var/run/$s.pid"; [ -f "$f" ] && { kill "$(head -n 1 "$f")" 2>/dev/null; rm -f "$f"; }; done'
export BK SRVP="$SRV" BREWP

sleeper() {   # sleeper NAME: a process of the fake install (pid file in the Server prefix); the pid is also in $SLEEPERS
  # a daemon of the fake install: its command line names the Server prefix (the uninstaller confirms a pid file by that, never by the number alone)
  local pid; pid="$(python3 -c 'import subprocess,sys; print(subprocess.Popen(["python3","-c","import time; time.sleep(300)",sys.argv[1]+"/lib/daemon"],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True).pid)' "$SRV")"; echo "$pid" >> "$SLEEPERS"
  [ -z "${1:-}" ] || echo "$pid" > "$SRV/var/run/$1.pid"; echo "$pid"
}
alive() { kill -0 "$1" 2>/dev/null; }
mkprefix() {   # mkprefix DIR: what the installer's layout step makes (bin lib share etc var, secrets 700, files 600)
  local p="$1"
  install -d -m 750 "$p" "$p/bin" "$p/lib" "$p/share" "$p/share/libexec" "$p/etc" "$p/var" "$p/var/run" "$p/var/log"
  install -d -m 700 "$p/etc/secrets"; echo "$VER" > "$p/share/VERSION"
}
mkcomp() {   # mkcomp PREFIX COMP DBFILE
  install -d -m 700 "$1/etc/secrets/$2"; ( umask 077; echo stub-not-a-token > "$1/etc/secrets/$2/agents.token" )
  install -d -m 750 "$1/var/$2"; ln -sfn "../../etc/secrets/$2" "$1/var/$2/secrets"
  [ -z "${3:-}" ] || python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("create table t(x)"); c.execute("insert into t values (1)"); c.commit()' "$1/var/$2/$3"
}
fresh() {   # the whole fake install, with decoys the uninstaller must leave alone
  chmod -R u+w "$T/opt" 2>/dev/null
  if [ -f "$SLEEPERS" ]; then while read -r p; do kill "$p" 2>/dev/null; done < "$SLEEPERS"; : > "$SLEEPERS"; fi
  rm -rf "${T:?}/opt" "${T:?}/home" "${T:?}/backups" "${T:?}/ld" "${T:?}/ldp" "$T/dropped"; : > "$CALLS"; : > "$STOPLOG"; rm -f "$LSOFMAP"
  mkdir -p "$HM" "$OPT" "$LA" "$T/ld"
  mkprefix "$SRV"; mkprefix "$WS"; mkdir -p "$SRV/share/launchd-user" "$WS/var/analysts"
  mkcomp "$SRV" datafeeder market.db; mkcomp "$SRV" eventhub; mkcomp "$WS" analysts analysts.db
  printf '%s\n' "$STUBFD" > "$SRV/bin/finndaemon"; chmod 755 "$SRV/bin/finndaemon"
  printf '%s\n' "$STUBFD" > "$WS/bin/not-ours-either"; chmod 755 "$WS/bin/not-ours-either"
  ln -s "$SRV" "$LINK"
  echo "<plist/>" > "$SRV/share/launchd-user/finndaemon.screener-run.plist"; ln -s "$SRV/share/launchd-user/finndaemon.screener-run.plist" "$LA/finndaemon.screener-run.plist"
  # decoys: the owner's live things
  mkdir -p "$HM/.findaemon/data" "$HM/.finn" "$HM/.analysts" "$HM/.registrar" "$HM/.eventhub-local" "$HM/.trading" "$HM/Library/Postgres" "$OPT/FinnDaemon-2.0/share"
  echo live > "$HM/.findaemon/data/market.db"; echo "<plist/>" > "$LA/com.finn.old.plist"; echo "<plist/>" > "$LA/finndaemon.hand-made.plist"
  echo "<plist/>" > "$T/foreign.plist"; ln -s "$T/foreign.plist" "$LA/finndaemon.foreign.plist"
  : > "$PGDB"; : > "$PGROLE"
  ( umask 077; printf '# receipt\n%s\npgport 45432\ndatabase fd_created created\ndatabase fd_created_test created\ndatabase datafeeder pre-existing\nrole fd_created created\nrole datafeeder pre-existing\nrole findaemon pre-existing\n' "$RCM" > "$SRV/etc/install.receipt" )
  printf '%s\n' fd_created fd_created_test datafeeder > "$PGDB"; printf '%s\n' fd_created datafeeder findaemon > "$PGROLE"
}
tree() { ( cd "$T" && find opt home -not -path '*/var/run/*' 2>/dev/null | sort; ls -l "$LINK" ) | shasum -a 256 | cut -d' ' -f1; }
host() {
  env PATH="$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Darwin INFRA_OPT_ROOT="$OPT" INFRA_LAUNCHAGENTS_DIR="$LA" INFRA_UID=501 \
    STUB_OPT="$OPT" STUB_EXEC="${STUB_EXEC:-0}" "$@"
}
UNSEQ=0
unin() {   # every run gets its own snapshot name (the folder is named by the second: two runs into one backup dir in one second would now be refused); a test may set STUB_DATE
  UNSEQ=$((UNSEQ + 1))
  STUB_DATE="${STUB_DATE:-$(printf '20300101T%02d%02d%02dZ' $((UNSEQ / 3600)) $((UNSEQ / 60 % 60)) $((UNSEQ % 60)))}" host bash "$UD/uninstall_macos.sh" "$@" </dev/null > "$T/out" 2>&1
}
printlabel() { mkdir -p "$LD_PRINT"; printf '%s\n' "$2" > "$LD_PRINT/$1"; touch "$T/ld/$1"; }
mutating_calls() { grep -v "^launchctl print\|^brew --prefix\|^psql .*select 1" "$CALLS" | grep -q .; }

echo "# arguments and refusals (nothing may happen)"
fresh; before="$(tree)"
unin; rc=$?
check "no --backup-dir: refused (exit 2), nothing changed" '[ $rc -eq 2 ] && grep -q -- "--backup-dir DIR is required" "$T/out" && [ "$(tree)" = "$before" ]'
unin --backup-dir ""; rc=$?
check "an empty --backup-dir value is refused" '[ $rc -eq 2 ] && grep -q "non-empty" "$T/out"'
for pair in "$SRV/backup" "$WS/sub/dir" "$LINK/backup" "$(echo "$SRV/Backup" | tr a-z A-Z)" "$SRV" "$WS"; do
  unin --backup-dir "$pair" --yes; rc=$?
  check "--backup-dir inside a prefix or the link is refused, executes nothing: $(echo "$pair" | sed "s#$T#T#")" '[ $rc -eq 2 ] && grep -q "lies inside" "$T/out" && [ "$(tree)" = "$before" ] && ! mutating_calls'
done
mkdir -p "$T/elsewhere"; ln -s "$SRV/etc" "$T/elsewhere/sneaky"
unin --backup-dir "$T/elsewhere/sneaky/x" --yes; rc=$?
check "a --backup-dir that reaches a prefix through a symlink is refused" '[ $rc -eq 2 ] && grep -q "lies inside" "$T/out" && [ "$(tree)" = "$before" ]'
unin --backup-dir "$BK" --prefix ""; rc=$?
check "an empty --prefix value is refused (empty-variable guard)" '[ $rc -eq 2 ] && grep -q "non-empty" "$T/out"'
unin --backup-dir "$BK" --workstation-home ""; rc=$?
check "an empty --workstation-home value is refused" '[ $rc -eq 2 ] && grep -q "non-empty" "$T/out"'
env PATH="$T/bin:$PATH" HOME="" INFRA_UNAME_S=Darwin INFRA_OPT_ROOT="$OPT" bash "$UD/uninstall_macos.sh" --backup-dir "$BK" --yes > "$T/out" 2>&1; rc=$?
check "an empty HOME is refused before anything" '[ $rc -eq 2 ] && grep -q "HOME is empty" "$T/out" && [ "$(tree)" = "$before" ]'
for bad in / "$HM" "$OPT" "$HM/.findaemon" "$HM/Library/Postgres" "$OPT/FinnDaemon-2.0" "$T"; do
  unin --backup-dir "$BK" --yes --prefix "$bad"; rc=$?
  check "--prefix '$(echo "$bad" | sed "s#$T#T#")' is refused: not a prefix of ours" '[ $rc -eq 2 ] && grep -q "refusing the Server prefix" "$T/out" && [ "$(tree)" = "$before" ] && ! mutating_calls'
done
mkdir -p "$HM/.findaemon/FinnDaemon-9.9/share" "$HM/.findaemon/FinnDaemon-9.9/etc" "$HM/.findaemon/FinnDaemon-9.9/var"; echo 9.9 > "$HM/.findaemon/FinnDaemon-9.9/share/VERSION"
unin --backup-dir "$BK" --yes --prefix "$HM/.findaemon/FinnDaemon-9.9"; rc=$?
check "a prefix inside the live home ~/.findaemon is refused even when it looks like one" '[ $rc -eq 2 ] && grep -q "live home" "$T/out" && [ -d "$HM/.findaemon/FinnDaemon-9.9/etc" ]'
rm -rf "$HM/.findaemon/FinnDaemon-9.9"
unin --backup-dir "$BK" --yes --workstation-home "$HM/.finn"; rc=$?
check "--workstation-home on a live home (~/.finn) is refused" '[ $rc -eq 2 ] && grep -q "refusing the Workstation prefix" "$T/out" && [ -d "$HM/.finn" ]'
chmod 755 "$SRV/etc/secrets"; unin --backup-dir "$BK" --yes; rc=$?
check "a prefix whose layout.sh check fails (secrets 755) is refused, nothing runs" '[ $rc -eq 2 ] && grep -q "layout.sh check reports problems" "$T/out" && ! mutating_calls'
chmod 700 "$SRV/etc/secrets"
mv "$SRV/share/VERSION" "$T/VERSION.keep"; unin --backup-dir "$BK" --yes; rc=$?
check "a folder without share/VERSION (no marker) is refused" '[ $rc -eq 2 ] && grep -q "share/VERSION" "$T/out" && ! mutating_calls'
mv "$T/VERSION.keep" "$SRV/share/VERSION"
echo 9.9 > "$SRV/share/VERSION"; unin --backup-dir "$BK" --yes; rc=$?
check "a share/VERSION that does not match the folder name is refused" '[ $rc -eq 2 ] && grep -q "does not match" "$T/out" && ! mutating_calls'
echo "$VER" > "$SRV/share/VERSION"
unin --backup-dir "$BK" --yes --drop-databases --receipt "$T/no-such-receipt"; rc=$?
check "--drop-databases with no receipt is refused up front (nothing is dropped by name without one)" '[ $rc -eq 2 ] && grep -q "needs the receipt" "$T/out" && [ "$(tree)" = "$before" ] && ! mutating_calls'
mkdir -p "$SRV/share/libexec/x"; cp "$UD/uninstall_macos.sh" "$SRV/share/libexec/x/u.sh"; cp "$UD/layout.sh" "$SRV/share/libexec/x/layout.sh"
host bash "$SRV/share/libexec/x/u.sh" --backup-dir "$BK" --yes > "$T/out" 2>&1; rc=$?
check "the uninstaller refuses to run from inside a prefix (it would delete itself)" '[ $rc -eq 2 ] && grep -q "run it from your InfraSetup clone" "$T/out" && [ -d "$SRV/etc" ]'
rm -rf "$SRV/share/libexec/x"
env PATH="$T/bin:$PATH" HOME="$HM" INFRA_UNAME_S=Linux bash "$UD/uninstall_macos.sh" --backup-dir "$BK" > "$T/out" 2>&1; rc=$?
check "on Linux it refuses (macOS only)" '[ $rc -eq 2 ] && grep -q "macOS only" "$T/out"'
bash "$ROOT/bin/finndaemon-uninstall" --help > "$T/out" 2>&1; rc=$?
check "bin/finndaemon-uninstall --help prints the usage (--backup-dir REQUIRED, dry run by default)" '[ $rc -eq 0 ] && grep -q "DRY RUN BY DEFAULT" "$T/out" && grep -q -- "--backup-dir DIR    REQUIRED" "$T/out" && grep -q -- "--drop-databases" "$T/out"'
ln -s "$ROOT/bin/finndaemon-uninstall" "$T/entry-link"; bash "$T/entry-link" --help > "$T/out" 2>&1
check "the entry follows a symlink to the clone" 'grep -q "DRY RUN BY DEFAULT" "$T/out"'

echo "# dry run (the default): every step is a + line, nothing runs"
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
unin --backup-dir "$BK"; rc=$?
check "dry run exits 0 and says so" '[ $rc -eq 0 ] && grep -q "DRY RUN" "$T/out" && grep -q "dry run: nothing was changed" "$T/out"'
check "dry run: the tree is byte-for-byte the same (nothing created, stopped or removed), no backup dir" '[ "$(tree)" = "$before" ] && [ ! -e "$BK" ] && alive "$pid1" && [ -L "$LINK" ] && [ -L "$LA/finndaemon.screener-run.plist" ]'
check "dry run: no sudo, no launchctl change (a read-only print is allowed), no psql, no pg_dump, no tar, no stub finndaemon call" '! grep -q "^sudo\|^launchctl [^p]\|^psql\|^pg_dump\|^tar\|^finndaemon" "$CALLS"'
check "dry run prints the steps: backup (tar, backup.sh), stop, find -exec rm -rf on both prefixes, rm of the link, the root lines" \
  'grep -q "^+ tar -czf" "$T/out" && grep -q "backup.sh --backup-dir" "$T/out" && grep -q "^+ $SRV/bin/finndaemon --prefix $SRV --ws-prefix $WS stop data" "$T/out" && grep -q "^+ find $SRV -mindepth 1 -maxdepth 1 -exec rm -rf" "$T/out" && grep -q "^+ find $WS -mindepth 1" "$T/out" && grep -q "^+ rm -- $LA/finndaemon.screener-run.plist" "$T/out" && grep -q "sudo rm -- $LINK" "$T/out"'
check "dry run: PostgreSQL is not dropped and the Homebrew commands are only printed" 'grep -q "nothing was dropped (default)" "$T/out" && grep -q "brew uninstall postgresql@17" "$T/out" && ! grep -q "^+ psql" "$T/out"'
check "preflight shows what exists: process of ours, the link, the job link, the receipt counts" 'grep -q "process:           data pid $pid1 (ours" "$T/out" && grep -q "symlink:            $LINK -> $SRV (ours)" "$T/out" && grep -q "LaunchAgents link:  .*finndaemon.screener-run.plist (ours" "$T/out" && grep -q "receipt: .*3 created, 3 pre-existing" "$T/out"'
check "foreign LaunchAgents (hand-made, foreign link, com.finn.old) are listed as NOT ours" 'grep -q "finndaemon.hand-made.plist (NOT ours" "$T/out" && grep -q "finndaemon.foreign.plist (NOT ours" "$T/out"'
unin --backup-dir "$BK" --drop-databases; rc=$?
check "dry run with --drop-databases prints the drops of created names only and runs none" '[ $rc -eq 0 ] && grep -q "DROP DATABASE IF EXISTS \"fd_created\"" "$T/out" && ! grep -q "DROP DATABASE IF EXISTS \"datafeeder\"" "$T/out" && ! grep -q "^psql.*DROP" "$CALLS" && [ "$(tree)" = "$before" ]'

echo "# a real run: backup first, then stop, then remove"
fresh; pid1="$(sleeper data)"; pid2="$(sleeper events)"; : > "$CALLS"
install -d -m 700 "$SRV/etc/secrets/desk"; for k in analyst counsel feeder; do ( umask 077; echo stub-key > "$SRV/etc/secrets/desk/$k.token" ); done
unin --backup-dir "$BK" --yes; rc=$?
check "a real run without --approve-sudo (/opt is writable here) finishes, exit 0" '[ $rc -eq 0 ] && grep -q "everything requested is gone and verified" "$T/out"'
check "BACKUP BEFORE STOP: when the stub finndaemon ran, the verified snapshot already existed and the prefix was still whole" 'grep -q "backup_snapshots=1 prefix_etc=yes" "$STOPLOG"'
check "the order in the call log: tar, then the stop" 'a="$(grep -n "^tar -czf" "$CALLS" | head -n 1 | cut -d: -f1)"; b="$(grep -n "^finndaemon " "$CALLS" | head -n 1 | cut -d: -f1)"; [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]'
check "stop goes through finndaemon stop with exactly the services whose pid file is alive (data, events), never kill by name or port" 'grep -qx "finndaemon --prefix $SRV --ws-prefix $WS stop data events" "$CALLS" && ! alive "$pid1" && ! alive "$pid2"'
snap="$(ls -d "$BK"/uninstall-*Z 2>/dev/null | head -n 1)"
check "snapshot: backup dir 700, snapshot dir 700, every file 600, no .partial left" '[ -d "$snap" ] && [ "$(mode_of "$BK")" = 700 ] && [ "$(mode_of "$snap")" = 700 ] && [ -z "$(find "$snap" -type f -not -perm 600)" ] && [ -z "$(ls -d "$BK"/*.partial 2>/dev/null)" ]'
check "snapshot holds both etc+var archives, the sqlite copies (backup.sh), the receipt copy, the removal list and a verified manifest" '[ -s "$snap/server-etc-var.tar.gz" ] && [ -s "$snap/workstation-etc-var.tar.gz" ] && ls "$snap"/server-data/*/sqlite/datafeeder__market.db >/dev/null 2>&1 && ls "$snap"/workstation-data/*/sqlite/analysts__analysts.db >/dev/null 2>&1 && [ -s "$snap/install.receipt" ] && [ -s "$snap/removal-list.txt" ] && ( cd "$snap" && shasum -a 256 -c MANIFEST.sha256 >/dev/null 2>&1 )'
check "the archive lists, keeps etc/secrets at mode 700 and the secret file at 600 (extracted into a scratch folder)" 'mkdir -p "$T/x" && tar -xzpf "$snap/server-etc-var.tar.gz" -C "$T/x" && [ "$(mode_of "$T/x/FinnDaemon-$VER/etc/secrets")" = 700 ] && [ "$(mode_of "$T/x/FinnDaemon-$VER/etc/secrets/datafeeder/agents.token")" = 600 ] && tar -tzf "$snap/server-etc-var.tar.gz" | grep -q "etc/secrets/datafeeder/agents.token"'
check "the Desk's model keys are not in the backup archive (the credential is in no backup); the folder's other files are" '! tar -tzf "$snap/server-etc-var.tar.gz" | grep -qE "etc/secrets/desk/(analyst|counsel)\.token" && tar -tzf "$snap/server-etc-var.tar.gz" | grep -q "etc/secrets/desk/feeder.token"'
check "the removal list names both prefixes, the link and the job link" 'grep -q "directory $SRV" "$snap/removal-list.txt" && grep -q "directory $WS" "$snap/removal-list.txt" && grep -q "symlink $LINK" "$snap/removal-list.txt" && grep -q "finndaemon.screener-run.plist" "$snap/removal-list.txt"'
check "removed: both prefixes (folders too), the symlink, the job link" '[ ! -e "$SRV" ] && [ ! -e "$WS" ] && [ ! -L "$LINK" ] && [ ! -L "$LA/finndaemon.screener-run.plist" ]'
check "kept: the owner live homes, foreign LaunchAgents, another version prefix, the Homebrew PostgreSQL folder, /opt itself, the home" '[ -f "$HM/.findaemon/data/market.db" ] && [ -d "$HM/.finn" ] && [ -d "$HM/.analysts" ] && [ -d "$HM/.registrar" ] && [ -d "$HM/.eventhub-local" ] && [ -d "$HM/.trading" ] && [ -f "$LA/com.finn.old.plist" ] && [ -f "$LA/finndaemon.hand-made.plist" ] && [ -L "$LA/finndaemon.foreign.plist" ] && [ -f "$T/foreign.plist" ] && [ -d "$OPT/FinnDaemon-2.0/share" ] && [ -d "$HM/Library/Postgres" ] && [ -d "$OPT" ] && [ -d "$HM" ]'
check "PostgreSQL untouched by default: no DROP, and the databases and roles are all still there" '! grep -q "DROP" "$CALLS" && [ "$(wc -l < "$PGDB" | tr -d " ")" = 3 ] && [ "$(wc -l < "$PGROLE" | tr -d " ")" = 3 ]'
check "the receipt-created database was dumped (not the pre-existing datafeeder)" 'ls "$snap"/postgres/fd_created.dump >/dev/null 2>&1 && [ ! -e "$snap/postgres/datafeeder.dump" ] && grep -q "^pg_dump .* fd_created\$" "$CALLS" && ! grep -q "^pg_dump .* datafeeder\$" "$CALLS"'
check "no sudo was run" '! grep -q "^sudo" "$CALLS"'
: > "$CALLS"; before="$(tree)"
unin --backup-dir "$BK" --yes; rc=$?
check "IDEMPOTENT: a second run says already gone, exits 0 and does nothing (no backup, no call)" '[ $rc -eq 0 ] && grep -q "already gone" "$T/out" && [ "$(ls -d "$BK"/uninstall-*Z | wc -l | tr -d " ")" = 1 ] && ! mutating_calls && [ "$(tree)" = "$before" ]'

echo "# backup failure aborts the whole run"
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
STUB_TAR_FAIL=1 unin --backup-dir "$BK" --yes; rc=$?
check "tar fails: exit 1, BACKUP FAILED, nothing stopped (process alive, stub finndaemon never called), nothing removed" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && alive "$pid1" && ! grep -q "^finndaemon" "$CALLS" && [ "$(tree)" = "$before" ] && [ -L "$LINK" ] && [ -L "$LA/finndaemon.screener-run.plist" ]'
check "the partial backup is kept and named, no final snapshot exists" 'ls -d "$BK"/uninstall-*.partial >/dev/null 2>&1 && [ -z "$(ls -d "$BK"/uninstall-*Z 2>/dev/null)" ]'
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
PGDUMP_FAIL=1 PGDB="$PGDB" unin --backup-dir "$BK" --yes; rc=$?
check "pg_dump of a receipt-created database fails: the whole run aborts before stopping" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && alive "$pid1" && ! grep -q "^finndaemon" "$CALLS" && [ "$(tree)" = "$before" ]'
fresh; pid1="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
PSQL_FAIL=1 unin --backup-dir "$BK" --yes; rc=$?
check "PostgreSQL cannot be asked (down): the backup aborts, nothing is stopped or removed" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && alive "$pid1" && [ "$(tree)" = "$before" ]'
fresh; pid1="$(sleeper data)"; : > "$CALLS"
mkdir -p "$T/roparent"; chmod 555 "$T/roparent"; before="$(tree)"
unin --backup-dir "$T/roparent/inner" --yes; rc=$?
check "a backup dir that cannot be created aborts: exit 1, nothing stopped" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && alive "$pid1" && [ "$(tree)" = "$before" ]'
chmod 755 "$T/roparent"

echo "# stop: only what is ours; a port held by another pid is left"
fresh; mine="$(sleeper data)"; other="$(sleeper)"; echo "$DATA_PORT NotOurs $other" > "$LSOFMAP"; echo "$EVENTS_PORT python $mine" >> "$LSOFMAP"
unin --backup-dir "$BK" --yes; rc=$?
check "a listener whose pid is not in our pid files is reported NOT OURS, left running, and does not fail the run" '[ $rc -eq 0 ] && grep -q "port $DATA_PORT: held by NotOurs pid $other: NOT OURS, left alone" "$T/out" && alive "$other"'
check "our own pid on a port is reported as ours, and was stopped" 'grep -q "port $EVENTS_PORT: held by python pid $mine (ours)" "$T/out" && ! alive "$mine"'
check "the stub finndaemon was asked to stop only the service of our pid file, never the foreign one's" 'grep -qx "finndaemon --prefix $SRV --ws-prefix $WS stop data" "$CALLS" && ! grep -q "kill" "$CALLS"'
fresh; mine="$(sleeper data)"; : > "$CALLS"; before="$(tree)"
STUB_STOP_FAIL=1 unin --backup-dir "$BK" --yes; rc=$?
check "our process still running after the stop: exit 1, STOP FAILED, nothing removed, not killed by us" '[ $rc -eq 1 ] && grep -q "STOP FAILED" "$T/out" && alive "$mine" && [ -d "$SRV/etc" ] && [ -d "$WS/etc" ] && [ -L "$LINK" ]'
fresh; : > "$CALLS"; touch "$T/ld/finndaemon.data"
unin --backup-dir "$BK" --yes; rc=$?
check "a daemon label loaded with no pid of ours and no mention of our prefix is NOT OURS: no bootout of it" '[ $rc -eq 0 ] && grep -q "finndaemon.data: loaded, but not by a pid of ours" "$T/out" && [ -f "$T/ld/finndaemon.data" ] && ! grep -q "^launchctl bootout gui/501/finndaemon.data" "$CALLS"'
fresh; printlabel finndaemon.screener-run "program = $SRV/bin/finndaemon-screener-run"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "job label: launchctl bootout gui/<uid>/finndaemon.screener-run, verified gone, then the link removed" '[ $rc -eq 0 ] && grep -q "^launchctl bootout gui/501/finndaemon.screener-run" "$CALLS" && [ ! -e "$T/ld/finndaemon.screener-run" ] && [ ! -L "$LA/finndaemon.screener-run.plist" ]'
fresh; printlabel finndaemon.screener-run "program = $SRV/bin/finndaemon-screener-run"; : > "$CALLS"
STUB_NOKILL=1 unin --backup-dir "$BK" --yes; rc=$?
check "never kills by name or port: no kill/pkill/killall command exists in the script" '! grep -v "^ *#" "$UD/uninstall_macos.sh" | grep -E "(^|[ ;(|&])(pkill|killall|kill( -[0-9A-Za-z]+)? )" | grep -vq "kill -0"'

echo "# removal is limited to what the installer created; the root steps need --approve-sudo"
fresh; chmod 555 "$OPT"; mine="$(sleeper data)"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "/opt not writable and no --approve-sudo: exit 1, the exact sudo lines are printed, sudo is never run" '[ $rc -eq 1 ] && grep -q "ROOT STEP (not run, no --approve-sudo): sudo rm -- $LINK" "$T/out" && grep -q "ROOT STEP (not run, no --approve-sudo): sudo rmdir -- $SRV" "$T/out" && ! grep -q "^sudo" "$CALLS"'
check "the symlink is still there, the prefix contents are gone (user-owned), the Workstation is gone, the process is stopped" '[ -L "$LINK" ] && [ -d "$SRV" ] && [ -z "$(ls -A "$SRV")" ] && [ ! -e "$WS" ] && ! alive "$mine"'
: > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "a second run without --approve-sudo is stable: the emptied folder is recognised (no refusal), still exit 1 with the same two lines, no sudo" '[ $rc -eq 1 ] && grep -q "emptied by an earlier run" "$T/out" && grep -q "ROOT STEP (not run, no --approve-sudo): sudo rm -- $LINK" "$T/out" && ! grep -q "^sudo" "$CALLS" && [ -L "$LINK" ]'
: > "$CALLS"
STUB_EXEC=1 unin --backup-dir "$BK" --yes --approve-sudo; rc=$?
check "with --approve-sudo exactly two sudo commands run: sudo rm <link>, then sudo rmdir <prefix>; exit 0" '[ $rc -eq 0 ] && [ "$(grep -c "^sudo" "$CALLS")" = 2 ] && [ "$(grep "^sudo" "$CALLS" | sed -n 1p)" = "sudo rm -- $LINK" ] && [ "$(grep "^sudo" "$CALLS" | sed -n 2p)" = "sudo rmdir -- $SRV" ] && [ ! -e "$SRV" ] && [ ! -L "$LINK" ]'
chmod 755 "$OPT"
fresh; rm "$LINK"; ln -s "$OPT/FinnDaemon-2.0" "$LINK"; : > "$CALLS"
unin --backup-dir "$BK" --yes --prefix "$SRV"; rc=$?
check "/opt/FinnDaemon pointing at ANOTHER version: our link logic leaves it, and the shared Workstation prefix is kept" '[ $rc -eq 0 ] && [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$OPT/FinnDaemon-2.0" ] && [ -d "$WS/etc" ] && grep -q "KEPT" "$T/out" && [ ! -e "$SRV" ]'
fresh; echo 9.8 > "$WS/share/VERSION"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "a Workstation prefix with another version marker is not removed" '[ -d "$WS/etc" ] && grep -q "belongs to another version" "$T/out" && [ ! -e "$SRV" ]'
fresh; ln -s "$HM/.findaemon" "$SRV/var/datafeeder/live-home-link"; ln -s "$HM/.finn" "$WS/var/analysts/live-home-link"
unin --backup-dir "$BK" --yes; rc=$?
check "a symlink inside a prefix pointing at a live home is removed as a link; the live home and its files survive (rm -rf never follows)" '[ $rc -eq 0 ] && [ -f "$HM/.findaemon/data/market.db" ] && [ -d "$HM/.finn" ] && [ ! -e "$SRV" ]'
check "source guards: the removal function refuses an empty variable, root, a relative path, a non-prefix, a symlink, a folder without share/VERSION" \
  'for k in "empty or root path refused" "refusing relative path" "it is not one of the two prefixes" "not a real directory" "no share/VERSION"; do grep -qF "$k" "$UD/uninstall_macos.sh" || exit 1; done; grep -q "^set -u" "$UD/uninstall_macos.sh"'

echo "# --drop-databases: only the names the receipt records as created"
fresh; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "drops exactly fd_created, fd_created_test (databases) and fd_created (role)" '[ $rc -eq 0 ] && grep -q "DROP DATABASE IF EXISTS \"fd_created\"" "$CALLS" && grep -q "DROP DATABASE IF EXISTS \"fd_created_test\"" "$CALLS" && grep -q "DROP ROLE IF EXISTS \"fd_created\"" "$CALLS" && [ "$(grep -c "DROP" "$CALLS")" = 3 ]'
check "the pre-existing datafeeder database and role and the findaemon role are NEVER dropped (still in the cluster)" '! grep -q "DROP.*\"datafeeder\"" "$CALLS" && ! grep -q "DROP.*\"findaemon\"" "$CALLS" && grep -qx datafeeder "$PGDB" && grep -qx datafeeder "$PGROLE" && grep -qx findaemon "$PGROLE" && ! grep -qx fd_created "$PGDB" && ! grep -qx fd_created "$PGROLE"'
check "databases are dropped before roles, and the output says pre-existing ones are kept" 'a="$(grep -n "DROP DATABASE" "$CALLS" | tail -n 1 | cut -d: -f1)"; b="$(grep -n "DROP ROLE" "$CALLS" | head -n 1 | cut -d: -f1)"; [ "$a" -lt "$b" ] && grep -q "datafeeder: pre-existing: kept" "$T/out"'
: > "$CALLS"; snap="$(ls -d "$BK"/uninstall-*Z | head -n 1)"
rm -rf "$OPT/FinnDaemon-2.0"   # the decoy of another version: while it exists the drop is refused (tested below)
unin --backup-dir "$BK" --yes --drop-databases --receipt "$snap/install.receipt"; rc=$?
check "second run, prefixes gone, receipt from the backup: idempotent (nothing left to drop), exit 0, still no pre-existing name touched" '[ $rc -eq 0 ] && ! grep -q "DROP.*\"datafeeder\"" "$CALLS" && grep -qx datafeeder "$PGDB"'
fresh; printf '%s\npgport 45432\ndatabase datafeeder created\ndatabase datafeeder pre-existing\nrole datafeeder created\nrole datafeeder pre-existing\n' "$RCM" > "$SRV/etc/install.receipt"; chmod 600 "$SRV/etc/install.receipt"; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "a name that is BOTH created and pre-existing in the receipt is never dropped (pre-existing wins)" '[ $rc -eq 0 ] && ! grep -q "DROP" "$CALLS" && grep -qx datafeeder "$PGDB"'
fresh; printf '%s\npgport 45432\ndatabase postgres created\nrole %s created\nrole bad-name created\ndatabase Evil;x created\n' "$RCM" "$(id -un)" > "$SRV/etc/install.receipt"; chmod 600 "$SRV/etc/install.receipt"; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "a tampered receipt cannot drop postgres, the administrator, or a name with odd characters" '! grep -q "DROP" "$CALLS"'
fresh; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "without --drop-databases the receipt is only reported: no DROP, and the run prints what was created versus pre-existing" '! grep -q "DROP" "$CALLS" && grep -q "databases \[fd_created fd_created_test" "$T/out" && grep -q "pre-existing and never to be dropped: databases \[datafeeder" "$T/out"'
fresh; PSQL_FAIL=1 unin --backup-dir "$BK" --yes --drop-databases >/dev/null 2>&1; rc=$?
check "a drop that cannot run (PostgreSQL down) is a failure, never a silent success" '[ $rc -eq 1 ]'

echo "# review round 2: each finding is a test that fails on the build before it (UNINSTALL_DEPLOY=<old deploy> proves it)"
# U1 bootout candidates
fresh; rm -rf "$OPT/FinnDaemon-2.0" "$LINK"; rm -rf "$SRV"; printlabel finndaemon.data "program = /opt/FinnDaemon-2.0/bin/finndaemon-data"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "U1: with no Server prefix (empty SRV) a loaded job of ANOTHER version is not booted out (the old pattern '-e /' matched everything)" '[ $rc -eq 0 ] && [ -e "$T/ld/finndaemon.data" ] && ! grep -q "^launchctl bootout" "$CALLS" && grep -q "NOT OURS" "$T/out"'
fresh; rm "$LINK"; ln -s "$OPT/FinnDaemon-2.0" "$LINK"; printlabel finndaemon.data "program = $LINK/bin/finndaemon-data"; : > "$CALLS"
unin --backup-dir "$BK" --yes --prefix "$SRV"; rc=$?
check "U1: a foreign /opt link (LINKOURS=0) is not a pattern: a job that names it (another version's) is left" '[ $rc -eq 0 ] && [ -e "$T/ld/finndaemon.data" ] && ! grep -q "^launchctl bootout gui/501/finndaemon.data" "$CALLS"'
fresh; printlabel finndaemon.data "program = $SRV/bin/finndaemon-data"; printlabel finndaemon.news "program = $LINK/bin/finndaemon-news"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "U1: a job whose definition names our prefix, or our own link, is booted out" '[ $rc -eq 0 ] && [ ! -e "$T/ld/finndaemon.data" ] && [ ! -e "$T/ld/finndaemon.news" ] && grep -q "^launchctl bootout gui/501/finndaemon.data" "$CALLS"'
fresh; printlabel finndaemon.data "program = $SRV/bin/finndaemon-data"; printlabel finndaemon.news "program = /opt/FinnDaemon-2.0/x"; : > "$CALLS"
unin --backup-dir "$BK"; rc=$?
check "U1: the DRY RUN previews the bootout of our job (and says nothing about the foreign one), and boots nothing out" '[ $rc -eq 0 ] && grep -q "^+ launchctl bootout gui/501/finndaemon.data" "$T/out" && ! grep -q "^+ launchctl bootout gui/501/finndaemon.news" "$T/out" && ! grep -q "^launchctl bootout" "$CALLS" && [ -e "$T/ld/finndaemon.data" ]'
# U2/U3 a HOME with a space
SAVE_HM="$HM"; SAVE_WS="$WS"; SAVE_LA="$LA"
HM="$T/my home"; WS="$HM/FinnDaemon"; LA="$HM/Library/LaunchAgents"
fresh; rm -f "$WS/var/analysts/analysts.db"   # (deploy/backup.sh, a separate script, does not handle spaces in the paths it finds: out of this test)
mkdir -p "$HM/.findaemon/FinnDaemon-9.9/share" "$HM/.findaemon/FinnDaemon-9.9/etc" "$HM/.findaemon/FinnDaemon-9.9/var"; echo 9.9 > "$HM/.findaemon/FinnDaemon-9.9/share/VERSION"
unin --backup-dir "$BK" --yes --prefix "$HM/.findaemon/FinnDaemon-9.9"; rc=$?
check "U3: with a space in HOME the live-home guard still works (a prefix inside ~/.findaemon is refused)" '[ $rc -eq 2 ] && grep -q "live home" "$T/out" && [ -d "$HM/.findaemon/FinnDaemon-9.9/etc" ]'
rm -rf "$HM/.findaemon/FinnDaemon-9.9"
mine="$(sleeper data)"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "U2: with a space in HOME a real run works: our job link removed (not split into words), Workstation prefix removed, live homes kept" '[ $rc -eq 0 ] && [ ! -L "$LA/finndaemon.screener-run.plist" ] && [ ! -e "$WS" ] && [ ! -e "$SRV" ] && [ -f "$HM/.findaemon/data/market.db" ] && [ -f "$LA/finndaemon.hand-made.plist" ] && ! alive "$mine"'
chmod -R u+w "$HM" 2>/dev/null; rm -rf "$HM"; HM="$SAVE_HM"; WS="$SAVE_WS"; LA="$SAVE_LA"
# U4 drop with the prefix already gone: dump first
fresh; rm -rf "$OPT/FinnDaemon-2.0"
unin --backup-dir "$BK" --yes >/dev/null 2>&1; snap="$(ls -d "$BK"/uninstall-*Z | head -n 1)"; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases --receipt "$snap/install.receipt"; rc=$?
snap2="$(ls -d "$BK"/uninstall-*Z | tail -n 1)"
check "U4: --drop-databases --receipt with the Server prefix already gone dumps the receipt-created databases BEFORE dropping them" 'a="$(grep -n "^pg_dump .* fd_created\$" "$CALLS" | head -n 1 | cut -d: -f1)"; b="$(grep -n "DROP DATABASE" "$CALLS" | head -n 1 | cut -d: -f1)"; [ $rc -eq 0 ] && [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && [ -s "$snap2/postgres/fd_created.dump" ]'
# U5 workstation shared by another Server version with no link
fresh; rm "$LINK"; echo 2.0 > "$OPT/FinnDaemon-2.0/share/VERSION"
unin --backup-dir "$BK" --yes --prefix "$SRV"; rc=$?
check "U5: another live Server version beside this one and no symlink: the Workstation prefix is KEPT (and said so)" '[ $rc -eq 0 ] && [ -d "$WS/etc" ] && [ ! -e "$SRV" ] && grep -q "KEPT: another Server version" "$T/out"'
fresh; rm "$LINK"; echo 2.0 > "$OPT/FinnDaemon-2.0/share/VERSION"
unin --backup-dir "$BK" --yes --prefix "$SRV" --workstation-home "$WS"; rc=$?
check "U5: naming it with --workstation-home removes it anyway" '[ $rc -eq 0 ] && [ ! -e "$WS" ] && [ ! -e "$SRV" ]'
# U6 pid reuse and postgres.pid
fresh; foreign="$(sh -c 'sleep 300 >/dev/null 2>&1 & echo $!')"; echo "$foreign" >> "$SLEEPERS"; echo "$foreign" > "$SRV/var/run/data.pid"
pgp="$(sleeper)"; echo "$pgp" > "$SRV/var/run/postgres.pid"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "U6: a live pid in a pid file that is not a process of this install (reused number) is not touched; postgres.pid is never read as ours" '[ $rc -eq 0 ] && alive "$foreign" && alive "$pgp" && grep -q "does not belong to this install" "$T/out" && ! grep -q "^finndaemon .* stop" "$CALLS"'
# U7 symlinked or emptied prefixes
fresh; mkdir -p "$T/precious-empty"; ln -s "$T/precious-empty" "$OPT/FinnDaemon-7.7"; rm "$LINK"
unin --backup-dir "$BK" --yes --prefix "$OPT/FinnDaemon-7.7/"; rc=$?
check "U7: a symlinked --prefix (even with a trailing slash) is refused; the folder it points at survives" '[ $rc -eq 2 ] && grep -q "is a symlink" "$T/out" && [ -d "$T/precious-empty" ] && [ -L "$OPT/FinnDaemon-7.7" ]'
fresh; mkdir -p "$HM/.findaemon/FinnDaemon-9.9"
unin --backup-dir "$BK" --yes --prefix "$HM/.findaemon/FinnDaemon-9.9"; rc=$?
check "U7: an EMPTY leftover folder gets the same path guards (inside a live home: refused)" '[ $rc -eq 2 ] && grep -q "live home" "$T/out" && [ -d "$HM/.findaemon/FinnDaemon-9.9" ]'
fresh; mkdir -p "$OPT/FinnDaemon-8.8/share"; echo x > "$OPT/FinnDaemon-8.8/share/f"; chmod 000 "$OPT/FinnDaemon-8.8"
unin --backup-dir "$BK" --yes --prefix "$OPT/FinnDaemon-8.8"; rc=$?
chmod 755 "$OPT/FinnDaemon-8.8"
check "U7: an unreadable folder is not taken for an empty one (refused, not removed)" '[ $rc -eq 2 ] && grep -q "refusing the Server prefix" "$T/out" && [ -f "$OPT/FinnDaemon-8.8/share/f" ]'
# U8 the keg-only PostgreSQL bin on PATH for backup.sh
fresh; printf '#!/bin/sh\necho "BKPATH $(command -v pg_dump)" >> "$CALLS"\nexit 0\n' > "$SRV/share/libexec/backup.sh"; chmod 755 "$SRV/share/libexec/backup.sh"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "U8: backup.sh runs with Homebrew's keg-only postgresql@N/bin first on PATH (so its pg_dump is found)" '[ $rc -eq 0 ] && grep -qx "BKPATH $BREWP/opt/postgresql@17/bin/pg_dump" "$CALLS"'
# U9 shared cluster
fresh; echo 2.0 > "$OPT/FinnDaemon-2.0/share/VERSION"; : > "$CALLS"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "U9: --drop-databases while another Server version is live drops nothing, says why, exits 1 (the removal itself still happened)" '[ $rc -eq 1 ] && ! grep -q "DROP" "$CALLS" && grep -q "drop-databases skipped" "$T/out" && grep -qx fd_created "$PGDB" && [ ! -e "$SRV" ]'
# U10/U11 backup folder rules
fresh; mkdir -p "$BK/uninstall-20260101T000000Z"; mine="$(sleeper data)"; before="$(tree)"; : > "$CALLS"
STUB_DATE=20260101T000000Z unin --backup-dir "$BK" --yes; rc=$?
check "U10: a snapshot folder that already exists is never nested into or overwritten: BACKUP FAILED, nothing stopped or removed" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && grep -q "already exists" "$T/out" && alive "$mine" && [ -z "$(ls -A "$BK/uninstall-20260101T000000Z")" ] && [ -d "$SRV/etc" ]'
fresh; mkdir -p "$T/prebk"; chmod 755 "$T/prebk"
unin --backup-dir "$T/prebk" --yes; rc=$?
check "U11: an existing --backup-dir (yours) keeps its mode; the snapshot inside is 700" '[ $rc -eq 0 ] && [ "$(mode_of "$T/prebk")" = 755 ] && [ "$(mode_of "$(ls -d "$T/prebk"/uninstall-*Z | head -n 1)")" = 700 ]'
rm -rf "$T/prebk"
# U12 --workstation-home forwarded
fresh; mv "$WS" "$HM/FinnDaemon-alt"; mine="$(sleeper data)"; : > "$CALLS"
unin --backup-dir "$BK" --yes --workstation-home "$HM/FinnDaemon-alt"; rc=$?
check "U12: --workstation-home reaches finndaemon stop as --ws-prefix" '[ $rc -eq 0 ] && grep -qx "finndaemon --prefix $SRV --ws-prefix $HM/FinnDaemon-alt stop data" "$CALLS"'
# U13 verification of a drop
fresh; : > "$CALLS"
PSQL_FAIL_AFTER_DROP=1 unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "U13: a database that cannot be asked after the drop is NOT reported as dropped (verified); exit 1" '[ $rc -eq 1 ] && ! grep -q "dropped (verified)" "$T/out" && grep -q "could not verify the drop" "$T/out"'
# U14 ~
fresh
unin --backup-dir "~root/bk"; rc=$?
check "U14: ~user is refused, not turned into \$HOMEuser" '[ $rc -eq 2 ] && grep -q "not expanded" "$T/out"'
unin --backup-dir "~/bkt"; rc=$?
check "U14: ~/path expands to HOME/path" '[ $rc -eq 0 ] && grep -q "backup dir:        $HM/bkt" "$T/out"'
# U15 no terminal for the prompt
if ( : </dev/tty ) 2>/dev/null; then echo "skip - U15 needs a run without a controlling terminal (it would read your terminal)"
else
  fresh; unin --backup-dir "$BK" --execute; rc=$?
  check "U15: --execute without --yes and without a terminal stops cleanly (not 'unbound variable'), nothing changed" '[ $rc -eq 2 ] && grep -q "stopped by you" "$T/out" && ! grep -q "unbound" "$T/out" && [ -d "$SRV/etc" ]'
  fresh; rm -rf "$WS" "$LA/finndaemon.screener-run.plist" "$LINK"; find "$SRV" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
  unin --backup-dir "$BK" --execute; rc=$?
  check "U15: the same with only an emptied Server folder left (the prompt variable was unset there)" '[ $rc -eq 2 ] && grep -q "stopped by you" "$T/out" && ! grep -q "unbound" "$T/out" && [ -d "$SRV" ]'
fi
# U16
fresh; chmod 555 "$HM"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
chmod 755 "$HM"
check "U16: a Workstation folder whose parent you cannot write is reported as such, never queued as a sudo line that is then refused" '[ $rc -eq 1 ] && ! grep -q "sudo rmdir.*FinnDaemon\$" "$T/out" | grep -q "$WS" && ! grep -q "unexpected sudo line" "$T/out" && grep -q "could not remove the empty folder $WS" "$T/out"'
fresh; mkprefix "$SRV/FinnDaemon-ws"
unin --backup-dir "$BK" --yes --workstation-home "$SRV/FinnDaemon-ws"; rc=$?
check "U16: a --workstation-home inside the Server prefix is refused (overlap)" '[ $rc -eq 2 ] && grep -q "overlap" "$T/out" && [ -d "$SRV/etc" ]'

echo "# the install receipt written by macos_pg.sh (created versus pre-existing; never rewritten)"
fresh; rm -rf "$SRV" "$LINK"; mkprefix "$SRV"; : > "$PGDB"; : > "$PGROLE"; rm -f "$T/pgup"
printf '%s\n' datafeeder > "$PGDB"; printf '%s\n' datafeeder findaemon > "$PGROLE"   # the owner's live database and roles
for c in DataFeeder NewsFeeder Screener Predictor Registrar; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
mkdir -p "$SRV/etc/secrets/"{datafeeder,newsfeeder,registrar-hub,desk,desk-intake} "$WS/etc/secrets/registrar"; : > "$CALLS"
PGENV=(env PATH="$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Darwin INFRA_PG_PASSWORD="pw-for-test-only" PGPORT=45432 BREWP="$BREWP" STUB_T="$T")
"${PGENV[@]}" bash "$UD/macos_pg.sh" --dry-run --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components "datafeeder newsfeeder" roles > "$T/out" 2>&1; rc=$?
check "roles --dry-run writes no receipt and runs no lookup" '[ $rc -eq 0 ] && [ ! -e "$SRV/etc/install.receipt" ] && ! grep -q "^psql" "$CALLS" && grep -q "would look up database datafeeder" "$T/out"'
"${PGENV[@]}" bash "$UD/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components "datafeeder newsfeeder registrar-hub desk registrar-personal" roles > "$T/out" 2>&1; rc=$?
R="$SRV/etc/install.receipt"
check "roles succeed and write <prefix>/etc/install.receipt at mode 600 with the cluster port" '[ $rc -eq 0 ] && [ -f "$R" ] && [ "$(mode_of "$R")" = 600 ] && grep -q "^pgport 45432\$" "$R"'
check "a database and role that were already in the cluster are recorded pre-existing" 'grep -qx "database datafeeder pre-existing" "$R" && grep -qx "role datafeeder pre-existing" "$R"'
check "what was not there is recorded created: datafeeder_test, newsfeeder, registrar_hub, desk, personal roles" 'grep -qx "database datafeeder_test created" "$R" && grep -qx "database newsfeeder created" "$R" && grep -qx "role newsfeeder created" "$R" && grep -qx "database registrar_hub created" "$R" && grep -qx "role registrar_owner created" "$R" && grep -qx "role predictor_app created" "$R" && grep -qx "database desk created" "$R" && grep -qx "role desk_run created" "$R" && grep -qx "database registrar_personal created" "$R" && grep -qx "role registrar_personal_owner created" "$R"'
check "the lookup happens BEFORE the DBA script of that component (the role could not exist yet otherwise)" 'a="$(grep -n "rolname = .datafeeder." "$CALLS" | head -n 1 | cut -d: -f1)"; b="$(grep -n "role=datafeeder -v dbname=datafeeder " "$CALLS" | head -n 1 | cut -d: -f1)"; [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]'
check "the receipt holds no password and no connection string" '! grep -qi "pw-for-test-only\|postgresql://\|password" "$R"'
# the cluster now holds what the first run created: a second run must keep the first record
printf '%s\n' datafeeder datafeeder_test newsfeeder registrar_hub desk >> "$PGDB"; printf '%s\n' newsfeeder registrar_owner >> "$PGROLE"; cp "$R" "$T/receipt.before"
"${PGENV[@]}" bash "$UD/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components "datafeeder newsfeeder registrar-hub" roles > "$T/out" 2>&1; rc=$?
check "a re-run never rewrites a record: created stays created although the objects now exist (it would otherwise look pre-existing)" '[ $rc -eq 0 ] && cmp -s "$R" "$T/receipt.before" && grep -qx "database newsfeeder created" "$R"'
fresh; rm -f "$SRV/etc/install.receipt"; mkdir -p "$SRV/lib/DataFeeder/scripts"; echo "-- stub" > "$SRV/lib/DataFeeder/scripts/create_pg_role.sql"
PSQL_FAIL=1 "${PGENV[@]}" bash "$UD/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1; rc=$?
check "a cluster that cannot be asked stops the install before the DBA script runs (no guess is recorded)" '[ $rc -ne 0 ] && grep -q "could not ask PostgreSQL" "$T/out" && ! grep -q "create_pg_role.sql" "$CALLS" && ! grep -q "^\(role\|database\) " "$SRV/etc/install.receipt" 2>/dev/null'

echo "# receipt review round 2 (P1-P8)"
pgrun() {   # pgrun COMPONENTS [ENV=VALUE ...]: macos_pg.sh roles against the stub cluster
  local c="$1"; shift
  "${PGENV[@]}" "$@" bash "$UD/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components "$c" roles > "$T/out" 2>&1
}
pgfresh() {   # an empty cluster and a fresh Server prefix with stub DBA scripts
  fresh; rm -rf "$SRV" "$LINK"; mkprefix "$SRV"; : > "$PGDB"; : > "$PGROLE"; rm -f "$T/pgup" "$T/scriptran"
  for c in DataFeeder NewsFeeder Screener Predictor Registrar; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
  mkdir -p "$SRV/etc/secrets/"{datafeeder,newsfeeder,registrar-hub,desk,desk-intake} "$WS/etc/secrets/registrar"; : > "$CALLS"; R="$SRV/etc/install.receipt"
}
pgfresh; pgrun datafeeder PSQL_SCRIPT=nothing; rc=$?
check "P1: a DBA script that made nothing records NOTHING as created (the old build wrote created before the script ran)" '[ $rc -eq 0 ] && ! grep -q " created\$" "$R"'
printf '%s\n' datafeeder datafeeder_test >> "$PGDB"; echo datafeeder >> "$PGROLE"   # later the owner has a live database of that name
pgrun datafeeder; rc=$?
check "P1: a live database of that name that appeared later is recorded pre-existing, never created (so --drop-databases cannot drop it)" '[ $rc -eq 0 ] && grep -qx "database datafeeder pre-existing" "$R" && ! grep -q "datafeeder created" "$R"'
pgfresh; pgrun datafeeder PSQL_SCRIPT=fail; rc=$?
check "P1: a script that fails after making the database: that proven creation is recorded, the run stops before the _test database" '[ $rc -ne 0 ] && grep -qx "database datafeeder created" "$R" && ! grep -q "datafeeder_test" "$R"'
pgfresh; pgrun datafeeder; rc=$?
check "P1: absent before and present after = created (database, test database and role)" '[ $rc -eq 0 ] && grep -qx "database datafeeder created" "$R" && grep -qx "database datafeeder_test created" "$R" && grep -qx "role datafeeder created" "$R"'
check "P4: the _test database is looked up right before ITS script (after the first script and the password prompt), not before" 'a="$(grep -n -- "-f .*create_pg_role.sql" "$CALLS" | head -n 1 | cut -d: -f1)"; b="$(grep -n "datname = .datafeeder_test." "$CALLS" | head -n 1 | cut -d: -f1)"; [ -n "$a" ] && [ -n "$b" ] && [ "$b" -gt "$a" ]'
mkdir -p "$T/legacy"; ( umask 077; printf '# old\npgport 45432\ndatabase ghost created\ndatabase datafeeder created\nrole datafeeder created\n' > "$T/legacy/r" )
pgfresh; printf '%s\n' datafeeder > "$PGDB"; echo datafeeder > "$PGROLE"; cp "$T/legacy/r" "$R"; chmod 600 "$R"
pgrun datafeeder; rc=$?
check "P1: a receipt of the first build (unproven 'created' lines, no format marker) is upgraded: those lines become pre-existing" '[ $rc -eq 0 ] && grep -q "receipt-format 2" "$R" && grep -qx "database ghost pre-existing" "$R" && grep -qx "database datafeeder pre-existing" "$R" && ! grep -q "datafeeder created" "$R" && [ "$(mode_of "$R")" = 600 ]'
check "P1: ... and what this run proves absent-before and present-after is created (the _test database)" 'grep -qx "database datafeeder_test created" "$R"'
pgfresh; pgrun datafeeder; PGPORT=45433; export PGPORT; cp "$R" "$T/receipt.keep"; : > "$CALLS"
"${PGENV[@]}" PGPORT=45433 bash "$UD/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components datafeeder --port 45433 roles > "$T/out" 2>&1; rc=$?
PGPORT=45432; export PGPORT
check "P2: a re-run with a different --port than the receipt records stops before any lookup or script, receipt unchanged" '[ $rc -ne 0 ] && grep -q "port 45432" "$T/out" && cmp -s "$R" "$T/receipt.keep" && ! grep -q "^psql" "$CALLS"'
pgfresh; PSQL_FAIL=1 pgrun datafeeder PSQL_FAIL=1; rc=$?
check "P2: the receipt file is not even created when the first lookup fails" '[ $rc -ne 0 ] && [ ! -e "$R" ]'
for g in 2 t "1 1"; do
  pgfresh; pgrun datafeeder PSQL_SELECT_OUT="$g"; rc=$?
  check "P3: an answer that is neither '1' nor empty ('$g') stops the install (fail closed), nothing recorded, no script" '[ $rc -ne 0 ] && grep -q "unexpected answer" "$T/out" && ! grep -q -- "-f .*create_pg_role.sql" "$CALLS" && ! grep -q "^\(role\|database\) " "$R" 2>/dev/null'
done
pgfresh; ln -s "$T/elsewhere-receipt" "$R"; pgrun datafeeder; rc=$?
check "P8: a receipt that is a symlink is refused, the target is never written" '[ $rc -ne 0 ] && grep -q "symbolic link" "$T/out" && [ ! -e "$T/elsewhere-receipt" ]'
rm -f "$SRV/lib/Registrar/scripts/create_pg_role.sql"; pgfresh; rm -f "$SRV/lib/Registrar/scripts/create_pg_role.sql"; pgrun registrar-hub; rc=$?
check "P1: hub_roles with no Registrar script: refused with a clear message, no psql call" '[ $rc -ne 0 ] && grep -q "create_pg_role.sql not found" "$T/out" && ! grep -q "^psql" "$CALLS"'
# P5: the role lists in macos_pg.sh are the ones the Registrar script really creates
RGSQL="$ROOT/../Registrar/scripts/create_pg_role.sql"
if [ -f "$RGSQL" ]; then
  plain="$(sed -n 's/^  \\set rolelist \(registrar_owner[a-z_,]*\)$/\1/p' "$RGSQL" | head -n 1 | tr ',' '\n' | sort | tr '\n' ' ')"
  mine="$(grep -o 'receipt_before role:registrar_owner[^"]*' "$ROOT/deploy/macos_pg.sh" | head -n 1 | tr ' ' '\n' | sed -n 's/^role://p' | sort | tr '\n' ' ')"
  check "P5: the Hub role list in macos_pg.sh equals the seven roles of Registrar/scripts/create_pg_role.sql (plain mode)" '[ -n "$plain" ] && [ "$plain" = "$mine" ]'
  check "P5: the personal list is its five prefixed roles (owner app ro release predictor), as the script's prefixed mode makes them" 'grep -q "r_pred :role_prefix _predictor" "$RGSQL" && grep -q "role:\${pre}_owner\" \"role:\${pre}_app\" \"role:\${pre}_ro\" \"role:\${pre}_release\" \"role:\${pre}_predictor\"" "$ROOT/deploy/macos_pg.sh"'
else echo "skip - P5 needs ../Registrar/scripts/create_pg_role.sql next to InfraSetup"; fi

echo "# review round 3 (agy re-review of d69bcf9): N1-N7 uninstaller, R1-R10 receipt; each fails on the build before it"
RCM2="$RCM"
mkrc() {   # mkrc BODY...: a receipt in the fake Server prefix from printf-style lines (mode 600), cluster stub holds fd_created
  : > "$CALLS"; ( umask 077; printf '%s\n' "$@" > "$SRV/etc/install.receipt" )
}
dropped() { grep -q "DROP" "$CALLS"; }
dumped() { grep -q "^pg_dump " "$CALLS"; }
# N1 a receipt without the format-2 marker
fresh; mkrc "# receipt" "pgport 45432" "database fd_created created" "role fd_created created" "database datafeeder pre-existing"; before="$(tree)"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "N1: --drop-databases with a receipt WITHOUT the format-2 marker is refused up front (exit 2), nothing dropped, dumped, stopped or removed, with the reason and the by-hand route" '[ $rc -eq 2 ] && grep -q "receipt-format 2" "$T/out" && grep -q "Drop by hand" "$T/out" && ! dropped && ! dumped && [ "$(tree)" = "$before" ] && grep -qx fd_created "$PGDB"'
fresh; mkrc "# receipt" "pgport 45432" "database fd_created created" "role fd_created created" "database datafeeder pre-existing"
unin --backup-dir "$BK" --yes; rc=$?
check "N1: without --drop-databases a format-1 receipt is reported NOT TRUSTED, nothing is dumped from it, nothing is claimed created" '[ $rc -eq 0 ] && ! dumped && ! dropped && grep -q "NOT TRUSTED" "$T/out" && grep -q "databases \[\] roles \[\]" "$T/out"'
# N2 port
for bad in "" "pgport" "pgport abc" "pgport 45432 extra" "pgport  45432" " pgport 45432" "pgport 45432
pgport 45432" "pgport 45432
pgport 5432"; do
  fresh; mkrc "$RCM2" "$bad" "database fd_created created" "role fd_created created"; before="$(tree)"
  unin --backup-dir "$BK" --yes --drop-databases; rc=$?
  check "N2: a receipt whose pgport is missing or malformed or repeated is refused (no fallback to 5432): '$(echo "$bad" | tr '\n' '|')'" '[ $rc -eq 2 ] && grep -q "pgport" "$T/out" && ! dropped && ! dumped && [ "$(tree)" = "$before" ]'
done
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created" "role fd_created created"
PGPORT=45433 unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "N2: PGPORT set in the environment to another port than the receipt's is refused, nothing dropped" '[ $rc -eq 2 ] && grep -q "PGPORT=45433" "$T/out" && ! dropped && ! dumped'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created" "role fd_created created"
( unset PGPORT; unin --backup-dir "$BK" --yes --drop-databases ); rc=$?
check "N2: with no PGPORT the receipt's port is used for the dump and the drop (-p 45432), and the drop happens" '[ $rc -eq 0 ] && grep -q "^pg_dump -h localhost -p 45432 " "$CALLS" && grep -q "^psql .*-p 45432 .*DROP DATABASE" "$CALLS"'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; mv "$SRV/etc/install.receipt" "$T/real.receipt"; ln -s "$T/real.receipt" "$SRV/etc/install.receipt"; before="$(tree)"
unin --backup-dir "$BK" --yes --drop-databases; rc=$?
check "N2: a symlinked receipt is refused for --drop-databases" '[ $rc -eq 2 ] && grep -q "symbolic link" "$T/out" && ! dropped && ! dumped && [ "$(tree)" = "$before" ]'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; cp "$SRV/etc/install.receipt" "$T/real.receipt"; ln -sf "$T/real.receipt" "$T/link.receipt"
unin --backup-dir "$BK" --yes --drop-databases --receipt "$T/link.receipt"; rc=$?
check "N2: a --receipt that is a symlink is refused too" '[ $rc -eq 2 ] && grep -q "symbolic link" "$T/out" && ! dropped && ! dumped'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; mv "$SRV/etc/install.receipt" "$T/real.receipt"; ln -s "$T/real.receipt" "$SRV/etc/install.receipt"
unin --backup-dir "$BK" --yes; rc=$?
check "N2: a symlinked receipt without --drop-databases: nothing is dumped from it" '! dumped && ! dropped && grep -q "NOT TRUSTED" "$T/out"'
# N3 an unexpected answer to the existence question
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; mine="$(sleeper data)"; before="$(tree)"
PSQL_SELECT_OUT=2 unin --backup-dir "$BK" --yes; rc=$?
check "N3: an answer other than 1 or empty to 'does the database exist' aborts the backup (BACKUP FAILED), nothing is stopped or removed, no pg_dump is skipped silently" '[ $rc -eq 1 ] && grep -q "BACKUP FAILED" "$T/out" && grep -q "unexpected answer" "$T/out" && alive "$mine" && [ -d "$SRV/etc" ] && ! grep -q "not in the cluster (nothing to dump)" "$T/out"'
# N4 pid in the launchd fallback
fresh; foreign="$(sh -c 'sleep 300 >/dev/null 2>&1 & echo $!')"; echo "$foreign" >> "$SLEEPERS"; echo "$foreign" > "$SRV/var/run/data.pid"
printlabel finndaemon.data "$(printf 'program = %s/bin/finndaemon-data\n\tpid = 99999999' "$SRV")"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "N4: a stale pid file whose launchd job names our prefix but reports ANOTHER pid is not ours: the reused pid is left alone, no stop" '[ $rc -eq 0 ] && alive "$foreign" && grep -q "does not belong to this install" "$T/out" && ! grep -q "^finndaemon .* stop" "$CALLS"'
fresh; foreign="$(sh -c 'sleep 300 >/dev/null 2>&1 & echo $!')"; echo "$foreign" >> "$SLEEPERS"; echo "$foreign" > "$SRV/var/run/data.pid"
printlabel finndaemon.data "$(printf 'program = %s/bin/finndaemon-data\n\tpid = %s' "$SRV" "$foreign")"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "N4: the job names our prefix AND reports exactly this pid: ours, stopped" '[ $rc -eq 0 ] && grep -q "^finndaemon .* stop data" "$CALLS" && ! alive "$foreign"'
# N5 dot components
for suf in "/." "/.." "/./" "/x/.."; do
  fresh; before="$(tree)"
  unin --backup-dir "$BK" --yes --prefix "$SRV$suf"; rc=$?
  check "N5: --prefix '<prefix>$suf' (a . or .. component) is refused, nothing changes" '[ $rc -eq 2 ] && grep -q "component is refused" "$T/out" && [ "$(tree)" = "$before" ]'
done
fresh; before="$(tree)"
unin --backup-dir "$BK" --yes --workstation-home "$WS/."; rc=$?
check "N5: --workstation-home '<ws>/.' is refused" '[ $rc -eq 2 ] && grep -q "component is refused" "$T/out" && [ "$(tree)" = "$before" ]'
fresh; mkdir -p "$T/precious-empty"; ln -s "$T/precious-empty" "$OPT/FinnDaemon-7.7"; rm "$LINK"
unin --backup-dir "$BK" --yes --prefix "$OPT/FinnDaemon-7.7/."; rc=$?
check "N5: a symlinked prefix spelled with a trailing /. is refused; its target survives" '[ $rc -eq 2 ] && [ -d "$T/precious-empty" ] && [ -L "$OPT/FinnDaemon-7.7" ]'
# N6 the link points at a live Server outside /opt
fresh; rm -rf "$WS" "$OPT/FinnDaemon-2.0"; mkdir -p "$T/outside"; mkprefix "$T/outside/FinnDaemon-3.0"; rm "$LINK"; ln -s "$T/outside/FinnDaemon-3.0" "$LINK"; : > "$CALLS"
unin --backup-dir "$BK" --yes --prefix "$SRV" --drop-databases; rc=$?
check "N6: the /opt link points at a live Server outside /opt (no Workstation prefix): it counts as another Server, --drop-databases is skipped (exit 1)" '[ $rc -eq 1 ] && ! dropped && grep -q "drop-databases skipped" "$T/out" && grep -qx fd_created "$PGDB"'
rm -rf "$T/outside"
# N7 our job link, but the loaded job is not ours
fresh; printlabel finndaemon.screener-run "program = /opt/FinnDaemon-2.0/bin/x"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "N7: a loaded job behind OUR link whose definition names another prefix is left loaded (NOT OURS), no bootout; the link itself is removed" '[ $rc -eq 0 ] && [ -e "$T/ld/finndaemon.screener-run" ] && ! grep -q "^launchctl bootout" "$CALLS" && grep -q "NOT OURS" "$T/out" && [ ! -L "$LA/finndaemon.screener-run.plist" ]'

# ---- receipt
RCMARK="$(grep '^RC_MARK=' "$UD/macos_pg.sh" | head -n 1)"
# R1 a stale created line, once the object is proven absent, must not stay droppable
pgfresh; pgrun datafeeder; : > "$PGDB"; : > "$PGROLE"; pgrun datafeeder PSQL_SCRIPT=nothing; rc=$?
check "R1: a recorded created name that a later run proves ABSENT is rewritten pre-existing (never droppable), and a note says so" '[ $rc -eq 0 ] && grep -qx "database datafeeder pre-existing" "$R" && ! grep -q " created$" "$R" && grep -q "not in the cluster now" "$T/out"'
pgfresh; printf '%s\n' datafeeder > "$PGDB"; echo datafeeder > "$PGROLE"; pgrun datafeeder PSQL_SCRIPT=nothing
: > "$PGDB"; : > "$PGROLE"; pgrun datafeeder; rc=$?
check "R1: pre-existing is never overwritten with created (a later run that makes the database does not turn the record)" '[ $rc -eq 0 ] && grep -qx "database datafeeder pre-existing" "$R" && ! grep -qx "database datafeeder created" "$R" && grep -qx "database datafeeder_test created" "$R"'
# R2 the lookup is the last thing before the psql that creates
n_calls="$(grep -c '^  *receipt_before [^(]' "$UD/macos_pg.sh")"; n_ok="$(grep -A1 '^  *receipt_before [^(]' "$UD/macos_pg.sh" | grep -c '^  run "\${PSQLA\[@\]}"')"
check "R2: every receipt_before call is immediately followed by the psql run that may create (nothing, not even the password announcement, between the lookup and the script)" '[ "$n_calls" -ge 7 ] && [ "$n_calls" = "$n_ok" ]'
# R3 strict pgport, same function in both scripts
fn() { sed -n '/^rc_port_of() {/,/^}/p' "$1" | sed 's/ #.*//'; }
check "R3: macos_pg.sh and uninstall_macos.sh carry the identical strict rc_port_of function" '[ -n "$(fn "$UD/macos_pg.sh")" ] && [ "$(fn "$UD/macos_pg.sh")" = "$(fn "$UD/uninstall_macos.sh")" ]'
for bad in "pgport 45432 junk" "pgport  45432" " pgport 45432" "pgport 45432
pgport 45432" "pgport 4543x" "# only a comment"; do
  pgfresh; mkrc "$RCM2" "$bad"; cp "$R" "$T/receipt.keep"; : > "$CALLS"
  pgrun datafeeder; rc=$?
  check "R3: macos_pg.sh refuses a receipt whose pgport line is not exactly one 'pgport DIGITS': '$(echo "$bad" | tr '\n' '|')'" '[ $rc -ne 0 ] && grep -q "pgport" "$T/out" && cmp -s "$R" "$T/receipt.keep" && ! grep -q "^psql" "$CALLS"'
done
# R4 temp file and links
pgfresh; pgrun datafeeder; mv "$SRV/etc" "$T/etc.real"; ln -s "$T/etc.real" "$SRV/etc"; cp "$T/etc.real/install.receipt" "$T/receipt.keep"; : > "$CALLS"
pgrun datafeeder; rc=$?
check "R4: a symlinked etc/ is refused before any read or write of the receipt (no lookup, target unchanged)" '[ $rc -ne 0 ] && grep -q "symbolic link" "$T/out" && cmp -s "$T/etc.real/install.receipt" "$T/receipt.keep" && ! grep -q "^psql" "$CALLS"'
check "R4: the temp file is made by mktemp, never a predictable name" '! grep -q "RECEIPT.new" "$UD/macos_pg.sh" && grep -q "mktemp \"\$RECEIPT" "$UD/macos_pg.sh"'
# R10 a TERM during the write: the temp file is removed
mkdir -p "$T/mvbin"; printf '#!/bin/sh\nkill -TERM $PPID\nsleep 1\nexit 1\n' > "$T/mvbin/mv"; chmod +x "$T/mvbin/mv"
pgfresh; pgrun datafeeder PATH="$T/mvbin:$T/bin:$PATH"; rc=$?
check "R4/R10: a TERM while the receipt is being written ends the run and leaves no temp file behind" '[ $rc -ne 0 ] && [ -z "$(ls "$SRV/etc" | grep "^install.receipt")" ]'
# R5 the DBA failure is not swallowed
pgfresh; pgrun datafeeder PSQL_SCRIPT=fail PSQL_SELECT_FAIL_AFTER_SCRIPT=1; rc=$?
check "R5: when recording after a failed DBA script cannot ask the cluster, the original failure is still printed and the receipt state is called UNKNOWN (no false 'nothing was recorded')" '[ $rc -ne 0 ] && grep -q "the DBA script failed for datafeeder" "$T/out" && grep -q "UNKNOWN" "$T/out" && ! grep -q "nothing was recorded" "$T/out"'
# R6 exact matching
pgfresh; mkrc "$RCM2" "pgport 45432" "  database datafeeder_test created" "database datafeeder junk"; mv "$CALLS" "$T/c" 2>/dev/null; : > "$CALLS"
pgrun datafeeder; rc=$?
check "R6: a line with leading spaces or a third word other than created|pre-existing is not a record: the exact line is written and the loose ones are gone" '[ $rc -eq 0 ] && grep -qx "database datafeeder_test created" "$R" && ! grep -q "^ \|junk" "$R"'
# R7 the marker does not inflate the count
pgfresh; pgrun datafeeder; rc=$?
check "R7: the marker line does not end in ' pre-existing' or ' created' (the uninstaller counts only role and database lines)" '[ "$(grep -c " pre-existing\$" "$R")" = 0 ] && [ "$(grep -c " created\$" "$R")" = "$(grep -cE "^(role|database) [a-z0-9_]+ created\$" "$R")" ]'
# R9 qualified catalogs
check "R9: the lookups use pg_catalog.pg_roles and pg_catalog.pg_database" 'grep -q "pg_catalog.pg_roles where rolname" "$CALLS" && grep -q "pg_catalog.pg_database where datname" "$CALLS" && ! grep -q "from pg_roles\|from pg_database" "$CALLS"'
# R8 every write of the header is chained
check "R8: the receipt header is written with && between its echo commands (a write error is not masked)" '! grep -q "echo \"\$RC_MARK\"; " "$UD/macos_pg.sh" && ! grep -q "echo; echo" "$UD/macos_pg.sh"'

echo "# review round 4 (agy third review of e56f44c): A1-A4 uninstaller, B1-B4 receipt; each fails on the build before it"
# A1 a symlinked receipt is never saved into the backup as a regular install.receipt, and no --drop-databases hint points at one
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created" "database datafeeder pre-existing"; mv "$SRV/etc/install.receipt" "$T/real.receipt"; ln -s "$T/real.receipt" "$SRV/etc/install.receipt"
unin --backup-dir "$BK" --yes; rc=$?; snap="$(ls -d "$BK"/uninstall-*Z 2>/dev/null | head -n 1)"
check "A1: a symlinked receipt is NOT copied into the backup at all (C1: no install.receipt, no .UNTRUSTED), and no '--drop-databases --receipt <backup>/install.receipt' hint is printed" '[ $rc -eq 0 ] && [ -n "$snap" ] && [ ! -e "$snap/install.receipt" ] && [ ! -e "$snap/install.receipt.UNTRUSTED" ] && ! grep -q "add --receipt" "$T/out"'
fresh; mkrc "# receipt" "pgport 45432" "database fd_created created" "database secretname pre-existing"; unin --backup-dir "$BK" --yes; rc=$?
check "A2: an untrusted receipt (here without the marker) prints no names at all: not its pre-existing names, not its created ones" '[ $rc -eq 0 ] && grep -q "pre-existing and never to be dropped: databases \[\] roles \[\]" "$T/out" && ! grep -q "secretname" "$T/out"'
fresh; unin --backup-dir "$BK" --yes; rc=$?; snap="$(ls -d "$BK"/uninstall-*Z 2>/dev/null | head -n 1)"
check "A1: a trusted receipt is still saved as install.receipt and the hint is still printed" '[ $rc -eq 0 ] && [ -f "$snap/install.receipt" ] && [ ! -e "$snap/install.receipt.UNTRUSTED" ] && grep -q "add --receipt $snap/install.receipt" "$T/out"'
# A2 --receipt FILE outside a symlinked $SRV/etc is judged by itself
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; cp "$SRV/etc/install.receipt" "$T/good.receipt"; chmod 600 "$T/good.receipt"; rm -rf "$T/etc.a2"; mv "$SRV/etc" "$T/etc.a2"; ln -s "$T/etc.a2" "$SRV/etc"
unin --backup-dir "$BK" --drop-databases --receipt "$T/good.receipt"; rc=$?
check "A2: a regular --receipt FILE is trusted although \$SRV/etc is a symlink (that check is for the receipt found through the prefix only)" '[ $rc -eq 0 ] && ! grep -q "NOT TRUSTED" "$T/out" && grep -q "1 created" "$T/out"'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; rm -rf "$T/etc.a2"; mv "$SRV/etc" "$T/etc.a2"; ln -s "$T/etc.a2" "$SRV/etc"
unin --backup-dir "$BK" --drop-databases; rc=$?
check "A2: the receipt found through a symlinked \$SRV/etc is still refused" '[ $rc -eq 2 ] && grep -q "etc is a symbolic link" "$T/out"'
if [ "$(id -u)" != 0 ]; then
  fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; chmod 000 "$SRV/etc/install.receipt"
  unin --backup-dir "$BK" --drop-databases; rc=$?; chmod 600 "$SRV/etc/install.receipt"
  check "A2: an unreadable receipt is reported as unreadable (not as a missing marker) and refused" '[ $rc -eq 2 ] && grep -q "not readable" "$T/out" && ! grep -q "no .# receipt-format 2:. marker" "$T/out"'
fi
# A3 the port of an untrusted receipt is cleared (structural: the port cannot be observed without a trusted action)
check "A3: RC_PORT is cleared whenever the receipt is not trusted" 'grep -q "RC_TRUST\" -eq 1 \] || { RCPT_TEXT=\"\"; RC_PORT=\"\"; }" "$UD/uninstall_macos.sh"'
# A4 pid ownership through the launchd fallback names the /opt link too
fresh; foreign="$(sh -c 'sleep 300 >/dev/null 2>&1 & echo $!')"; echo "$foreign" >> "$SLEEPERS"; echo "$foreign" > "$SRV/var/run/data.pid"
printlabel finndaemon.data "$(printf 'program = %s/bin/finndaemon-data\n\tpid = %s' "$LINK" "$foreign")"; : > "$CALLS"
unin --backup-dir "$BK" --yes; rc=$?
check "A4: a job whose definition names our /opt link (ours) and reports this pid is ours (the fallback matched only the physical prefix)" '[ $rc -eq 0 ] && grep -q "^finndaemon .* stop data" "$CALLS" && ! alive "$foreign"'
# B1 traps of the receipt writer
TERMENV="$T/bashenv"
G='case "$0" in *macos_pg.sh) ;; *) return 0 ;; esac'   # BASH_ENV is read by every bash the script starts: only macos_pg.sh itself gets the traps
printf '%s\n' "$G" "trap 'echo OLD-TERM-RAN # a trailing comment' TERM" > "$TERMENV"
pgfresh; pgrun datafeeder BASH_ENV="$TERMENV" PATH="$T/mvbin:$T/bin:$PATH"; rc=$?
check "B1: an existing TERM trap ending in a comment still runs AND the run still ends with 143 (the old chain swallowed the exit); no temp file is left" '[ $rc -eq 143 ] && grep -q "OLD-TERM-RAN" "$T/out" && [ -z "$(ls "$SRV/etc" | grep "^install.receipt\.")" ]'
printf '%s\n' "$G" "trap 'echo \"OLD-EXIT-STATUS=\$?\"' EXIT" > "$TERMENV"
pgfresh; pgrun datafeeder BASH_ENV="$TERMENV" PSQL_SCRIPT=fail; rc=$?
check "B1: an existing EXIT trap still sees the exit status of the run (the clean-up no longer clobbers \$?)" '[ $rc -eq 1 ] && grep -q "OLD-EXIT-STATUS=1" "$T/out"'
printf '%s\n' "$G" "trap '' TERM" "trap 'trap -p TERM >&2' EXIT" > "$TERMENV"
pgfresh; pgrun datafeeder BASH_ENV="$TERMENV"; rc=$?
check "B1: an ignored TERM (trap '') stays ignored: no handler replaces it" '[ $rc -eq 0 ] && grep -qF "trap -- '"'"''"'"' SIGTERM" "$T/out"'
check "B1: the scratch file of the trap code is not a predictable \${TMPDIR:-/tmp} file" '! grep -q "rctrap" "$UD/macos_pg.sh"'
# B2 the same match semantics in rc_status and rc_set
pgfresh; mkrc "$RCM2" "pgport 45432" "database datafeeder pre-existing "; pgrun datafeeder; rc=$?
check "B2: a pre-existing line with a trailing space still counts as pre-existing: the database is never recorded created" '[ $rc -eq 0 ] && ! grep -qx "database datafeeder created" "$R" && grep -q "^database datafeeder pre-existing" "$R"'
pgfresh; mkrc "$RCM2" "pgport 45432" "database datafeeder created" "database datafeeder pre-existing"; pgrun datafeeder; rc=$?
check "B2: both a created and a pre-existing line for one name are repaired to the pre-existing line only" '[ $rc -eq 0 ] && [ "$(grep -c "^database datafeeder " "$R")" = 1 ] && grep -qx "database datafeeder pre-existing" "$R"'
# B3 receipt_after checks the file first
mkdir -p "$T/swapbin"; printf '#!/bin/bash\ncase "$*" in *" -f "*) if [ ! -L "$SWAPR" ]; then mv "$SWAPR" "$SWAPR.real"; ln -s "$SWAPR.real" "$SWAPR"; fi ;; esac\nexec "$STUB_T/bin/psql" "$@"\n' > "$T/swapbin/psql"; chmod +x "$T/swapbin/psql"
pgfresh; pgrun registrar-personal; : > "$CALLS"; pgrun registrar-personal SWAPR="$R" PATH="$T/swapbin:$T/bin:$PATH"; rc=$?
check "B3: a receipt that became a symlink during the DBA script is refused when recording (receipt_after calls the file check, even when nothing needs writing)" '[ $rc -ne 0 ] && grep -q "symbolic link" "$T/out"'
# B4 no redundant line for a record that is already pre-existing
pgfresh; pgrun datafeeder; : > "$PGDB"; : > "$PGROLE"; pgrun datafeeder PSQL_SCRIPT=nothing; pgrun datafeeder PSQL_SCRIPT=nothing; rc=$?
check "B4: a pre-existing record that is not in the cluster is not announced again as 'recorded pre-existing'" '[ $rc -eq 0 ] && ! grep -q "not in the cluster now" "$T/out"'

echo "# final round (C1-C3); each fails on the build before it"
# C1 an untrusted receipt is never copied through a link, a copy is defanged, a *.UNTRUSTED is never accepted
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created" "database datafeeder pre-existing"; mv "$SRV/etc/install.receipt" "$T/real.receipt"; ln -s "$T/real.receipt" "$SRV/etc/install.receipt"
unin --backup-dir "$BK" --yes; rc=$?; snap="$(ls -d "$BK"/uninstall-*Z 2>/dev/null | head -n 1)"
check "C1: a symlinked receipt is not copied (no .UNTRUSTED, no copy of its target); the note names the link target" '[ $rc -eq 0 ] && [ -n "$snap" ] && [ -z "$(ls "$snap" | grep "^install.receipt")" ] && grep -q "symbolic link to $T/real.receipt: not copied" "$T/out"'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; rm -rf "$T/etc.c1"; mv "$SRV/etc" "$T/etc.c1"; ln -s "$T/etc.c1" "$SRV/etc"
unin --backup-dir "$BK"; rc=$?
check "C1: a receipt under a symlinked \$SRV/etc is not copied either (dry run: no cp or copy line, the note says so)" '[ $rc -eq 0 ] && ! grep -q "^+ cp .*install.receipt\|defanged copy" "$T/out" && grep -q "etc is a symbolic link: not copied" "$T/out"'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; PGPORT=1 unin --backup-dir "$BK" --yes; rc=$?; snap="$(ls -d "$BK"/uninstall-*Z 2>/dev/null | head -n 1)"
U="$snap/install.receipt.UNTRUSTED"
check "C1: an untrusted regular receipt is copied defanged: no format-2 marker line, no pgport line, no created line, every line prefixed" '[ $rc -eq 0 ] && [ -f "$U" ] && ! grep -q "^# receipt-format 2:" "$U" && ! grep -q "^pgport" "$U" && ! grep -q "^database" "$U" && [ "$(grep -vc "^# UNTRUSTED copy: " "$U")" = 0 ] && grep -q "UNTRUSTED copy: pgport 45432" "$U"'
cp "$U" "$T/renamed.receipt"; fresh; unin --backup-dir "$BK" --drop-databases --receipt "$T/renamed.receipt"; rc=$?
check "C1: even a renamed defanged copy cannot validate for --drop-databases" '[ $rc -eq 2 ] && grep -q "cannot be trusted" "$T/out" && ! dropped'
fresh; mkrc "$RCM2" "pgport 45432" "database fd_created created"; cp "$SRV/etc/install.receipt" "$T/x.receipt.UNTRUSTED"; before="$(tree)"
unin --backup-dir "$BK" --drop-databases --receipt "$T/x.receipt.UNTRUSTED"; rc=$?
check "C1: a --receipt whose name ends in .UNTRUSTED is refused outright (exit 2), nothing touched" '[ $rc -eq 2 ] && grep -q "UNTRUSTED" "$T/out" && ! dropped && ! dumped && [ "$(tree)" = "$before" ]'
# C2/C3 trap chaining
printf '%s\n' "$G" "trap 'echo \"OLD-TERM-STATUS=\$?\"' TERM" > "$TERMENV"
pgfresh; pgrun datafeeder BASH_ENV="$TERMENV" PATH="$T/mvbin:$T/bin:$PATH"; rc=$?
check "C2: an existing TERM trap sees the status the interrupted command had (1), not the 0 our clean-up left, and the run still ends 143" '[ $rc -eq 143 ] && grep -q "OLD-TERM-STATUS=1" "$T/out"'
C3F="$T/c3.sh"; { echo 'RC_TMP="$1"; rc_cleanup() { :; }'; sed -n '/^rc_trap() {/,/^}/p' "$UD/macos_pg.sh"; echo "trap '' EXIT; rc_trap EXIT - || exit 9; trap -p EXIT"; } > "$C3F"
c3out="$(bash "$C3F" "$T/c3.tmp" 2>&1)"; c3rc=$?
check "C3: an empty EXIT trap is replaced (EXIT cannot be ignored), so our clean-up is installed" '[ $c3rc -eq 0 ] && printf "%s" "$c3out" | grep -q rc_cleanup'

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
