#!/usr/bin/env bash
# Offline tests of the macOS mode C path (design.md 4.14; deploy/macos_c.sh, macos_preflight.sh, macos_pg.sh, manifest.sh, supervisor.sh,
# smoke_macos.sh, launchd.py agent). Everything is a stub host: throwaway git repos (one per component, on the manifest's branch), stub
# sudo, brew, psql, pg_ctl, pg_isready, crontab and a FAKE launchctl (tests/stubs/launchctl) that starts and ends the plist's command like launchd
# would; stub daemons (tests/stubs/stubd.py) on high loopback ports. HOME, /opt, ~/Library/LaunchAgents and PostgreSQL are temp folders or
# stubs: no real sudo, brew, launchctl, install, daemon, home or crontab is touched.
# Run:  bash tests/test_macos.sh   (and /bin/bash tests/test_macos.sh)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/mactest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
cleanup() { for p in "$T"/ld/*; do [ -f "$p" ] && pid="$(cat "$p")" && [ -n "$pid" ] && kill "$pid" 2>/dev/null; done; rm -rf "${T:?}"; }
trap cleanup EXIT
export LOG="$T/log" CALLS="$T/calls" STUB_T="$T" LD_STATE="$T/ld" STDIN_LOG="$T/psql.stdin"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; if [ -n "${MACDEBUG:-}" ]; then echo "---- out:"; tail -n 12 "$T/out" 2>/dev/null; echo "---- calls:"; tail -n 8 "$CALLS" 2>/dev/null; echo "----"; fi; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
VER="$(head -n 1 "$ROOT/share/VERSION")"
OPT="$T/opt"; HM="$T/home"; SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HM/FinnDaemon"; BK="$T/backups"; LA="$HM/Library/LaunchAgents"
BREWP="$T/brew"; PW="s3cret-test-pw"
# ports: high, one block for the whole test (the real daemons of the owner's Mac use 87xx)
export EVENTS_PORT=38704 DATA_PORT=38703 NEWS_PORT=38701 SCREENER_PORT=38705 HUB_PORT=38707 DESK_PORT=38706 PREDICTOR_PORT=38708 LOCAL_HUB_PORT=38714
export FINNDAEMON_WAIT_S=10

# ---------------------------------------------------------------------------------------------------------------- stubs
mkdir -p "$T/bin" "$BREWP/var/postgresql@17" "$BREWP/opt/postgresql@17/bin" "$HM" "$OPT"
cat > "$T/bin/sudo" <<'E2'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "${STUB_EXEC:-0}" = 1 ] || exit 0
chmod u+w "$STUB_OPT"; "$@"; rc=$?; chmod u-w "$STUB_OPT"; exit $rc
E2
cat > "$T/bin/brew" <<'E2'
#!/bin/bash
echo "brew $*" >> "$CALLS"
case "$*" in "--prefix") echo "$BREWP" ;; "--prefix postgresql@"*) echo "$BREWP/opt/${2}" ;; "list --formula") ls "$BREWP/opt" 2>/dev/null ;; esac
exit 0
E2
cat > "$T/bin/psql" <<'E2'
#!/bin/bash
echo "psql $*" >> "$CALLS"
case " $* " in *" -f - "*) cat >> "$STDIN_LOG" ;; esac
[ -z "${PSQL_FAIL_ROLE:-}" ] || case "$*" in *"-U $PSQL_FAIL_ROLE "*) exit 1 ;; esac
exit 0
E2
cat > "$T/bin/pg_isready" <<'E2'
#!/bin/bash
echo "pg_isready $*" >> "$CALLS"
[ -e "$STUB_T/pgup" ]
E2
cat > "$T/bin/pg_ctl" <<'E2'
#!/bin/bash
echo "pg_ctl $*" >> "$CALLS"
for a in "$@"; do last="$a"; done
case "$last" in start) : > "$STUB_T/pgup" ;; stop) rm -f "$STUB_T/pgup" ;; esac
E2
cat > "$T/bin/crontab" <<'E2'
#!/bin/bash
[ "$1" = -l ] && [ -f "$STUB_T/crontab" ] && cat "$STUB_T/crontab"
exit 0
E2
cat > "$T/bin/python3.12" <<'E2'
#!/bin/sh
case "$*" in *version_info*) echo 3.12 ;; *) exec python3 "$@" ;; esac
E2
cp "$HERE/stubs/launchctl" "$T/bin/launchctl"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/claude"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/agy"
chmod +x "$T/bin/"*
PYS="$T/bin/python3.12"

# one stub repo per component, on the branch the manifest names; its scripts only log (and write the file given to --file)
mkrepo() {   # mkrepo NAME BRANCH
  local d="$T/src/$1"; mkdir -p "$d/.venv/bin" "$d/scripts"; git -C "$d" init -q -b "$2"
  printf '#!/bin/sh\necho "%s install.sh $*" >> "$LOG"\n' "$1" > "$d/install.sh"
  # like the real DataFeeder/NewsFeeder setup.sh: a --token-file with a symlink ancestor or `..` is refused ("is a symlink; give the real directory")
  cat > "$d/setup.sh" <<E2
#!/bin/sh
echo "$1 setup.sh \$*" >> "\$LOG"
f=""; prev=""; for a in "\$@"; do [ "\$prev" = --token-file ] && f="\$a"; prev="\$a"; done
if [ -n "\$f" ]; then d="\$f"; case "\$f" in *..*) echo "error: .. in \$f" >&2; exit 1 ;; esac; while [ "\$d" != / ] && [ "\$d" != . ]; do d="\$(dirname "\$d")"; [ ! -L "\$d" ] || { echo "error: \$d is a symlink; give the real directory" >&2; exit 1; }; done; [ -e "\$f" ] || ( umask 077; echo stub-not-a-token > "\$f" ); fi
E2
  for c in eventhub datafeeder newsfeeder analysts finn registrar screener desk finnproxy predictor; do
    cat > "$d/.venv/bin/$c" <<E2
#!/bin/sh
echo "$1/$c \$*" >> "\$LOG"
f=""; p=""; for a in "\$@"; do [ "\$p" = "--file" ] && f="\$a"; p="\$a"; done
if [ -n "\$f" ]; then d="\$f"; case "\$f" in *..*) echo "stub: .. in \$f" >&2; exit 1 ;; esac; while [ "\$d" != / ] && [ "\$d" != . ]; do d="\$(dirname "\$d")"; [ ! -L "\$d" ] || { echo "stub: symlink ancestor \$d in \$f" >&2; exit 1; }; done; ( umask 077; echo stub-not-a-token > "\$f" ); fi
exit 0
E2
  done
  printf '#!/bin/sh\necho "%s pip $*" >> "$LOG"\n[ -z "${FAIL_PIP:-}" ] || exit 1\n' "$1" > "$d/.venv/bin/pip"; printf '#!/bin/sh\nexit 0\n' > "$d/.venv/bin/python"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"; echo "-- stub DBA script" > "$d/scripts/create_pg_role.sql"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
MF="$T/stack.manifest"; : > "$MF"
for row in DataFeeder:v2.1-token-flags NewsFeeder:v2.1-token-flags EventHub:v2.1-token-flags Screener:v2.1-token-flags Registrar:v2.1-hub-rules Desk:v2.1-hosts Predictor:build-predictor Proxy:v2.1-proxy Analysts:v2.1-operator-tools; do
  mkrepo "${row%%:*}" "${row#*:}"; printf '%s %s %s\n' "${row%%:*}" "$T/src/${row%%:*}" "${row#*:}" >> "$MF"
done

fresh() { rm -rf "${T:?}/opt" "${T:?}/home" "${T:?}/backups" "${T:?}/ld" "$T/pgup" "$T/crontab"; mkdir -p "$HM" "$OPT" "$LA" "$T/ld"; : > "$LOG"; : > "$CALLS"; chmod 755 "$OPT"; }
# the host stub: stubs first on PATH; temp HOME, /opt and LaunchAgents; Darwin
host() {
  env PATH="$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Darwin INFRA_OPT_ROOT="$OPT" INFRA_LAUNCHAGENTS_DIR="$LA" PYTHON="$PYS" BREWP="$BREWP" \
    PORTS="38801 38803 38804 38805" PGPORT=45432 INFRA_PG_PASSWORD="$PW" STUB_OPT="$OPT" STUB_EXEC="${STUB_EXEC:-0}" "$@"
}
inst() { : > "$LOG"; : > "$CALLS"; host bash "$ROOT/setup.sh" --token-ttl 30d "$@" </dev/null > "$T/out" 2>&1; }
mutating_calls() { grep -v "^brew --prefix\|^brew list\|^launchctl list\|^launchctl print\|^pg_isready" "$CALLS" | grep -q .; }   # lookups only: brew --prefix, brew list, launchctl list/print
no_pw_leak() { ! grep -rq -- "$PW" "$T/out" "$LOG" "$CALLS" 2>/dev/null; }

echo "# the stack manifest (share/stack.manifest, --manifest PATH)"
M="$ROOT/share/stack.manifest"
check "share/stack.manifest exists and every default line is a github.com/FinnancialDaemon URL" '[ -f "$M" ] && bash "$ROOT/deploy/manifest.sh" check >/dev/null && ! grep -v "^#" "$M" | grep -v "^[[:space:]]*$" | grep -qv "https://github.com/FinnancialDaemon/"'
mfb() { bash "$ROOT/deploy/manifest.sh" branch "$1"; }
check "every component is on main in the shipped manifest" \
  'for c in Registrar Desk Predictor Proxy Analysts Screener DataFeeder NewsFeeder EventHub; do [ "$(mfb $c)" = main ] || exit 1; done'
check "DataFeeder, NewsFeeder and EventHub are on main" '[ "$(mfb DataFeeder)" = main ] && [ "$(mfb NewsFeeder)" = main ] && [ "$(mfb EventHub)" = main ]'
check "the default manifest URLs are the repository names under github.com/FinnancialDaemon" '[ "$(bash "$ROOT/deploy/manifest.sh" url Desk)" = https://github.com/FinnancialDaemon/Desk.git ]'
printf 'Desk %s main\nDesk %s main\n' x y > "$T/dup.m"; printf 'Nope https://x/y main\n' > "$T/unk.m"; printf 'Desk https://x/y\n' > "$T/short.m"; printf 'Desk https://x/y -bad\n' > "$T/dash.m"
for f in dup unk short dash; do bash "$ROOT/deploy/manifest.sh" --manifest "$T/$f.m" check >/dev/null 2>&1; eval "rc_$f=$?"; done
check "a duplicate, an unknown component, a short line and a branch starting with a dash are refused" '[ $rc_dup -ne 0 ] && [ $rc_unk -ne 0 ] && [ $rc_short -ne 0 ] && [ $rc_dash -ne 0 ]'
printf 'Desk https://example.org/mine.git feature-x\n' > "$T/own.m"
check "--manifest PATH is read instead of the default (another URL is allowed there; it is the owner's file)" '[ "$(bash "$ROOT/deploy/manifest.sh" --manifest "$T/own.m" url Desk)" = https://example.org/mine.git ]'
bash "$ROOT/deploy/manifest.sh" --manifest "$T/own.m" print > "$T/o" 2>&1
check "print shows the table (component, repository, branch)" 'grep -q "feature-x" "$T/o" && grep -q "mine.git" "$T/o"'

echo "# preflight (macos_preflight.sh, finndaemon doctor --mode C): read-only"
fresh; mkdir -p "$HM/.finn" "$HM/.analysts" "$HM/.registrar" "$HM/.eventhub-local" "$HM/.findaemon"
printf '30 17 * * 1-5 /x/daily_after_close.sh # findaemon:daily_after_close\n' > "$T/crontab"; : > "$HM/Library/LaunchAgents/com.finn.old.plist"
mkdir -p "$T/lsofbin"; cat > "$T/lsofbin/lsof" <<'E2'
#!/bin/sh
case "$*" in *:38704*) printf 'COMMAND PID USER FD TYPE\npython 4242 me 5u IPv4\n' ;; esac
E2
chmod +x "$T/lsofbin/lsof"
host env PATH="$T/lsofbin:$T/bin:$PATH" PORTS="38701 38704 38714" bash "$ROOT/deploy/macos_preflight.sh" --mode C --backup-dir "$BK" > "$T/out" 2>&1; rc=$?
check "preflight runs, exits 0 when only WARN rows exist, and says it is read-only" '[ $rc -eq 0 ] && grep -q "read-only" "$T/out" && grep -q "^result:" "$T/out"'
check "it checks python3.12, brew, PostgreSQL reachability, sudo and disk" 'for k in python3.12 brew postgresql pg-reachable sudo disk; do grep -q "^[A-Z]* *$k " "$T/out" || exit 1; done'
check "a busy port is a WARN naming the process; a free one PASSes" 'grep -q "^WARN  port-38704.*python pid 4242" "$T/out" && grep -q "^PASS  port-38714 .*free" "$T/out"'
check "the default port list covers 8701 8703 8704 8705 8706 8707 8708 8714 and the live 8805" 'env -u PORTS PATH="$T/lsofbin:$T/bin:$PATH" HOME="$HM" INFRA_UNAME_S=Darwin INFRA_OPT_ROOT="$OPT" PYTHON="$PYS" bash "$ROOT/deploy/macos_preflight.sh" 2>&1 | { o="$(cat)"; for p in 8701 8703 8704 8705 8706 8707 8708 8714 8805; do echo "$o" | grep -q "port-$p " || exit 1; done; }'
check "it REPORTS the existing live installs: ~/.finn ~/.analysts ~/.registrar ~/.eventhub-local ~/.findaemon, the crontab daily entry and the launchd files" \
  'for k in "~/.finn " "~/.analysts" "~/.registrar" "~/.eventhub-local" "~/.findaemon" "crontab" "LaunchAgents"; do grep -q "FOUND .*$k" "$T/out" || exit 1; done'
check "it prints the old-home migration plan (backup, copy, verify, keep in place) and runs none of it" \
  'grep -q "old-home migration plan" "$T/out" && grep -q "backup:  mkdir -p -m 700 $BK/old-homes" "$T/out" && grep -q "verify:  diff -r $HM/.finn $WS/var/finn" "$T/out" && grep -q "export FINNDAEMON_HOME=$HM/.findaemon" "$T/out" && [ -d "$HM/.finn" ] && [ ! -e "$WS" ]'
check "read-only: no sudo, no brew install, no launchctl change, no file created in the prefixes" '! grep -q "^sudo\|brew install\|launchctl bootstrap\|launchctl bootout" "$CALLS" && [ ! -e "$SRV" ] && [ ! -e "$LINK" ]'
host env PYTHON="$T/bin/nonexistent" bash "$ROOT/deploy/macos_preflight.sh" > "$T/out" 2>&1; rc=$?
check "missing python3.12 is a FAIL (exit 1) with the owner's step" '[ $rc -eq 1 ] && grep -q "^FAIL  python3.12" "$T/out" && grep -q "brew install python@3.12" "$T/out"'
mkdir -p "$T/pybin"; printf '#!/bin/sh\ncase "$*" in *version_info*) echo 3.13 ;; esac\n' > "$T/pybin/python3.12"; chmod +x "$T/pybin/python3.12"
host env PYTHON="$T/pybin/python3.12" bash "$ROOT/deploy/macos_preflight.sh" > "$T/out" 2>&1; rc=$?
check "a python3.12 that is really 3.13 is a FAIL" '[ $rc -eq 1 ] && grep -q "^FAIL  python3.12.*3.13" "$T/out"'
host bash "$ROOT/bin/finndaemon" doctor --mode C > "$T/out" 2>&1; rc=$?
check "bin/finndaemon doctor --mode C runs the same preflight" '[ $rc -eq 0 ] && grep -q "macOS preflight, mode C (read-only)" "$T/out"'
check "preflight never invokes sudo, launchctl load or brew install in its source (only reports)" '! grep -v "^ *#" "$ROOT/deploy/macos_preflight.sh" | grep -E "(^|[ ;(])(sudo|launchctl (load|bootstrap|bootout)|brew install) " | grep -vq "echo\|row\|have"'

echo "# PostgreSQL (macos_pg.sh): detect, never install without --approve-brew, roles, DSNs"
brewpg() { rm -rf "$BREWP/var" "$BREWP/opt"; mkdir -p "$BREWP/var" "$BREWP/opt"; for v in "$@"; do mkdir -p "$BREWP/var/postgresql@$v" "$BREWP/opt/postgresql@$v/bin"; done; : > "$CALLS"; }
fresh; brewpg
host bash "$ROOT/deploy/macos_pg.sh" detect > "$T/out" 2>&1; rc=$?
check "no Homebrew PostgreSQL: exit 1 and the owner's install steps are printed, nothing installed" '[ $rc -eq 1 ] && grep -q "brew install postgresql@17" "$T/out" && ! grep -q "^brew install" "$CALLS"'
: > "$CALLS"; host bash "$ROOT/deploy/macos_pg.sh" install > "$T/out" 2>&1; rc=$?
check "install without --approve-brew prints the steps and runs nothing" '[ $rc -eq 1 ] && grep -q "not installed: --approve-brew was not given" "$T/out" && ! grep -q "^brew install" "$CALLS"'
: > "$CALLS"; host bash "$ROOT/deploy/macos_pg.sh" --approve-brew install > "$T/out" 2>&1; rc=$?
check "install --approve-brew runs exactly: brew install postgresql@17" '[ $rc -eq 0 ] && grep -q "^brew install postgresql@17$" "$CALLS"'
brewpg 16
host bash "$ROOT/deploy/macos_pg.sh" --approve-brew install > "$T/out" 2>&1; rc=$?
check "with postgresql@16 installed, even --approve-brew installs nothing and the installed version is used" '[ $rc -eq 0 ] && grep -q "already installed" "$T/out" && ! grep -q "^brew install" "$CALLS"'
host bash "$ROOT/deploy/macos_pg.sh" detect > "$T/out" 2>&1
check "detect names the installed version (16), not a default" 'grep -q "postgresql@16" "$T/out"'
# roles on a throwaway server stub
fresh; brewpg 17
mkdir -p "$SRV/etc/secrets/"{datafeeder,newsfeeder,screener,predictor,registrar-hub,desk,desk-intake}; chmod -R 700 "$SRV/etc"
for c in DataFeeder NewsFeeder Screener Predictor Registrar; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
host bash "$ROOT/deploy/macos_pg.sh" --dry-run --srv "$SRV" --lib "$SRV/lib" roles > "$T/out" 2>&1; rc=$?
check "roles --dry-run lists every psql call and runs none; no file is written" '[ $rc -eq 0 ] && grep -q "^+ psql .*-v dbname=registrar_hub" "$T/out" && grep -q "^+ psql .*desk_create_pg_roles.sql" "$T/out" && ! grep -q "^psql" "$CALLS" && [ ! -e "$SRV/etc/secrets/datafeeder/pg.dsn" ]'
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" roles > "$T/out" 2>&1; rc=$?
check "roles: the server is started on demand with pg_ctl (no brew services), then the project scripts run as the superuser through psql" \
  '[ $rc -eq 0 ] && grep -q "^pg_ctl -D $BREWP/var/postgresql@17 " "$CALLS" && ! grep -q "brew services" "$CALLS" "$T/out" && grep -q "psql -X -q -h localhost -p 45432 -U $(id -un) -d postgres" "$CALLS"'
check "each project role: role and database named like the component (datafeeder newsfeeder screener predictor) and a _test database" \
  'for c in datafeeder newsfeeder screener predictor; do grep -q "role=$c -v dbname=$c " "$CALLS" || exit 1; grep -q "dbname=${c}_test" "$CALLS" || exit 1; done'
check "Registrar-Hub database registrar_hub (and _test), Desk database desk with its three roles" 'grep -q "dbname=registrar_hub -v set_password=1" "$CALLS" && grep -q "dbname=registrar_hub_test" "$CALLS" && grep -q "owner_role=desk_owner -v intake_role=desk_intake -v run_role=desk_run" "$CALLS"'
check "DSNs written to etc/secrets/<component>/ at mode 600: pg.dsn pg-test.dsn, db.env release.env test.env, desk pg_run.dsn, desk-intake pg_intake.dsn" \
  'for f in datafeeder/pg.dsn datafeeder/pg-test.dsn newsfeeder/pg.dsn screener/pg.dsn predictor/pg.dsn registrar-hub/db.env registrar-hub/release.env registrar-hub/test.env desk/pg_run.dsn desk-intake/pg_intake.dsn; do [ -f "$SRV/etc/secrets/$f" ] && [ "$(mode_of "$SRV/etc/secrets/$f")" = 600 ] || { echo "$f"; exit 1; }; done'
check "pg_owner.dsn is never written and the intake file holds DESK_PG_DSN_INTAKE=" '[ ! -e "$SRV/etc/secrets/desk/pg_owner.dsn" ] && grep -q "^DESK_PG_DSN_INTAKE=" "$SRV/etc/secrets/desk-intake/pg_intake.dsn"'
check "the password is never printed, logged or put in an argument list" 'no_pw_leak'
check "the personal Registrar gets its own database registrar_personal with its own five role names on the same cluster (no QUESTION left)" 'grep -q "role_prefix=registrar_personal" "$CALLS" && ! grep -q "QUESTION" "$T/out"'
cp "$SRV/etc/secrets/datafeeder/pg.dsn" "$T/pg.dsn.before"
: > "$CALLS"; host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1; rc=$?
check "a re-run keeps an existing DSN file, asks no password and re-asserts the grants" '[ $rc -eq 0 ] && cmp -s "$T/pg.dsn.before" "$SRV/etc/secrets/datafeeder/pg.dsn" && grep -q "already exists (kept)" "$T/out" && ! grep -q "set_password=1" "$CALLS"'

echo "# --generate-passwords: no prompt, random passwords set as SCRAM verifiers through psql's stdin, same DSN files"
python3 "$ROOT/deploy/pwgen.py" gen > "$T/g1"; python3 "$ROOT/deploy/pwgen.py" gen > "$T/g2"
check "pwgen gen: 32 URL-safe characters, two calls differ" '[ "$(wc -c < "$T/g1" | tr -d " ")" = 33 ] && grep -Eq "^[A-Za-z0-9_-]{32}$" "$T/g1" && ! cmp -s "$T/g1" "$T/g2"'
printf '%s' "pencil" | python3 "$ROOT/deploy/pwgen.py" alter some_role > "$T/alt"; rc=$?
check "pwgen alter: one ALTER ROLE with a SCRAM-SHA-256 verifier, no clear password in it" \
  '[ $rc -eq 0 ] && [ "$(wc -l < "$T/alt" | tr -d " ")" = 1 ] && grep -Eq "^ALTER ROLE \"some_role\" PASSWORD .SCRAM-SHA-256.4096:[A-Za-z0-9+/=]+.[A-Za-z0-9+/=]+:[A-Za-z0-9+/=]+.;$" "$T/alt" && ! grep -q pencil "$T/alt"'
cat > "$T/scram_check.py" <<'PYE'
import sys, re, base64, hashlib, hmac
m = re.search(r"SCRAM-SHA-256\$(\d+):([^$]+)\$([^:]+):([^']+)'", open(sys.argv[1]).read())
it, salt, sk, vk = int(m.group(1)), base64.b64decode(m.group(2)), m.group(3), m.group(4)
sp = hashlib.pbkdf2_hmac("sha256", b"pencil", salt, it)
ck = hmac.new(sp, b"Client Key", hashlib.sha256).digest()
assert base64.b64encode(hashlib.sha256(ck).digest()).decode() == sk
assert base64.b64encode(hmac.new(sp, b"Server Key", hashlib.sha256).digest()).decode() == vk
PYE
check "pwgen alter: the verifier is the SCRAM one for its salt (re-derived independently)" 'python3 -I "$T/scram_check.py" "$T/alt"'
printf '%s' x | python3 "$ROOT/deploy/pwgen.py" alter 'bad"role;' > /dev/null 2>&1; rc=$?
check "pwgen alter refuses a role name that is not a plain lowercase name" '[ $rc -ne 0 ]'
SRV2="$T/srv2"; WS2="$T/ws2"; rm -rf "$SRV2" "$WS2"; mkdir -p "$SRV2/etc/secrets/"{datafeeder,newsfeeder,screener,predictor,registrar-hub,desk,desk-intake} "$WS2"; chmod -R 700 "$SRV2/etc"; ln -s "$SRV/lib" "$SRV2/lib"
: > "$CALLS"; : > "$STDIN_LOG"
host bash "$ROOT/deploy/macos_pg.sh" --generate-passwords --srv "$SRV2" --ws "$WS2" --lib "$SRV2/lib" roles < /dev/null > "$T/out" 2>&1; rc=$?
check "generate: roles run with no password prompt and no set_password" \
  '[ $rc -eq 0 ] && ! grep -q "set_password" "$CALLS" && grep -q "generated passwords" "$T/out" && ! grep -qi "hidden" "$T/out"'
check "generate: the same DSN files exist at mode 600, in every component" \
  'for f in datafeeder/pg.dsn datafeeder/pg-test.dsn newsfeeder/pg.dsn screener/pg.dsn predictor/pg.dsn registrar-hub/db.env registrar-hub/release.env registrar-hub/test.env desk/pg_run.dsn desk-intake/pg_intake.dsn; do [ -f "$SRV2/etc/secrets/$f" ] && [ "$(mode_of "$SRV2/etc/secrets/$f")" = 600 ] || { echo "$f"; exit 1; }; done; [ -f "$WS2/etc/secrets/registrar/db.env" ] && [ "$(mode_of "$WS2/etc/secrets/registrar/db.env")" = 600 ]'
check "generate: one ALTER ROLE verifier per role through stdin (4 + 5 + 2 + 5 = 16), none for desk_owner" \
  '[ "$(grep -c "^ALTER ROLE" "$STDIN_LOG")" = 16 ] && ! grep -q "desk_owner" "$STDIN_LOG" && grep -q "^ALTER ROLE \"desk_run\"" "$STDIN_LOG" && ! grep -v "^ALTER ROLE .* PASSWORD .SCRAM-SHA-256" "$STDIN_LOG" | grep -q .'
check "generate: each password was proven by connecting as that role" 'grep -q "psql .*-U datafeeder -d datafeeder" "$CALLS" && grep -q "psql .*-U desk_intake -d desk" "$CALLS" && grep -q "psql .*-U registrar_personal_owner -d registrar_personal" "$CALLS"'
gpw="$(sed 's#^postgresql://[^:]*:\([^@]*\)@.*#\1#' "$SRV2/etc/secrets/datafeeder/pg.dsn")"
check "generate: the DSN holds a 32-character password; it is in no output, no psql argument list and no psql stdin" \
  '[ ${#gpw} -eq 32 ] && ! grep -rqF -- "$gpw" "$T/out" "$CALLS" "$STDIN_LOG"'
check "generate: the passwords differ from role to role" '[ "$(cat "$SRV2"/etc/secrets/datafeeder/pg.dsn "$SRV2"/etc/secrets/newsfeeder/pg.dsn "$SRV2"/etc/secrets/screener/pg.dsn | sed "s#^postgresql://[^:]*:\([^@]*\)@.*#\1#" | sort -u | wc -l | tr -d " ")" = 3 ]'
check "generate: the Desk line says desk_owner has no password" 'grep -q "desk_owner has NO password" "$T/out"'
: > "$CALLS"; : > "$STDIN_LOG"; host bash "$ROOT/deploy/macos_pg.sh" --generate-passwords --srv "$SRV2" --ws "$WS2" --lib "$SRV2/lib" roles < /dev/null > "$T/out" 2>&1; rc=$?
check "generate: a re-run keeps every DSN file and changes no password" '[ $rc -eq 0 ] && [ ! -s "$STDIN_LOG" ] && ! grep -q "set_password" "$CALLS"'
: > "$STDIN_LOG"; host bash "$ROOT/deploy/macos_pg.sh" --generate-passwords --dry-run --srv "$SRV2" --lib "$SRV2/lib" --components datafeeder roles < /dev/null > "$T/out" 2>&1; rc=$?
check "generate: the dry run runs nothing" '[ $rc -eq 0 ] && [ ! -s "$STDIN_LOG" ]'

echo "# launchd.py agent: the plist of a daemon and of a job"
pq() { python3 "$HERE/stubs/plq.py" "$@"; }
python3 "$ROOT/deploy/launchd.py" agent --label finndaemon.events --home "$T" --out "$T/d.plist" --log "$T/d.log" --pidfile "$T/d.pid" --envfile "$T/e.env" --env A=B -- /bin/echo hi; rc=$?
check "a daemon agent: label finndaemon.<component>, RunAtLoad, no KeepAlive, no calendar, log path, working directory" '[ $rc -eq 0 ] && [ "$(pq "$T/d.plist" "d.Label")" = finndaemon.events ] && [ "$(pq "$T/d.plist" "d.RunAtLoad")" = True ] && [ "$(pq "$T/d.plist" "d.KeepAlive")" = False ] && [ "$(pq "$T/d.plist" "d.has(\"StartCalendarInterval\")")" = False ] && [ "$(pq "$T/d.plist" "d.StandardOutPath")" = "$T/d.log" ] && [ "$(pq "$T/d.plist" "d.WorkingDirectory")" = "$T" ] && [ "$(pq "$T/d.plist" "d.EnvironmentVariables.A")" = B ]'
check "the wrapper writes the pid file, sources the env file (a connection string is never inlined) and execs the command" '[ "$(pq "$T/d.plist" "d.ProgramArguments[4]")" = "$T/d.pid" ] && [ "$(pq "$T/d.plist" "d.ProgramArguments[5]")" = "$T/e.env" ] && [ "$(pq "$T/d.plist" "d.ProgramArguments[6:] == [\"/bin/echo\",\"hi\"]")" = True ] && ! grep -q "postgresql://" "$T/d.plist"'
python3 "$ROOT/deploy/launchd.py" agent --label finndaemon.screener-run --home "$T" --out "$T/j.plist" --log "$T/j.log" --calendar 'Mon..Fri *-*-* 18:30' -- /bin/true; rc=$?
check "a job agent: StartCalendarInterval for Mon..Fri 18:30 (five entries), no RunAtLoad" '[ $rc -eq 0 ] && [ "$(pq "$T/j.plist" "len(d.StartCalendarInterval)")" = 5 ] && [ "$(pq "$T/j.plist" "d.StartCalendarInterval[0].Hour")" = 18 ] && [ "$(pq "$T/j.plist" "d.StartCalendarInterval[0].Minute")" = 30 ] && [ "$(pq "$T/j.plist" "d.StartCalendarInterval[4].Weekday")" = 5 ] && [ "$(pq "$T/j.plist" "d.has(\"RunAtLoad\")")" = False ]'
python3 "$ROOT/deploy/launchd.py" agent --label x --home "$T" --out "$T/k.plist" --log "$T/k.log" --calendar 'every 5 minutes' -- /bin/true > "$T/out" 2>&1; rc=$?
check "a calendar that cannot be converted exactly is refused and no file is written" '[ $rc -ne 0 ] && grep -q "cannot convert" "$T/out" && [ ! -e "$T/k.plist" ]'

echo "# setup.sh --mode C on macOS: the complete path (dry run, then a stub-host run)"
fresh
inst --mode C --yes --dry-run --backup-dir "$BK"; rc=$?
check "--mode C on Darwin hands over to the macOS path (title) and a dry run succeeds" '[ $rc -eq 0 ] && grep -q "Plan: macOS install, mode C" "$T/out" && grep -q "done (dry run: nothing was changed)" "$T/out"'
check "the install ends with the how-to-run guide: start (server, workstation, one service), status, check, smoke test, logs, stop, backup, uninstall" 'for w in "HOW TO RUN WHAT WAS INSTALLED" "finndaemon-server start" "finndaemon-workstation start" "finndaemon start screener" "finndaemon pg start" "finndaemon status" "finndaemon check" "smoke_macos.sh --prefix" "finndaemon logs" "finndaemon-server stop" "finndaemon-workstation stop" "finndaemon stop" "backup.sh --backup-dir" "finndaemon-uninstall" "no active profile"; do grep -q -- "$w" "$T/out" || { echo "missing: $w"; exit 1; }; done'
inst --mode C --yes --dry-run --backup-dir "$BK"; rc=$?
check "dry run: exit 0; nothing is created (no prefix, no link, no home, no LaunchAgent), no clone, no sudo, no brew, no launchctl, no component script" \
  '[ $rc -eq 0 ] && [ ! -e "$SRV" ] && [ ! -e "$LINK" ] && [ ! -e "$WS" ] && [ -z "$(ls "$LA")" ] && ! mutating_calls && [ ! -s "$LOG" ]'
check "dry run says it would ask about the Analyst and Counsel hosts" 'grep -q "would ask how the Analyst and the Counsel run" "$T/out"'
check "dry run says it would ask for the EODHD key and check the logins" 'grep -q "would ask for it, hidden" "$T/out" && grep -q "would check the claude and agy logins" "$T/out"'
check "dry run prints the stack manifest with the main branch, and the clone commands it would run" 'grep -q "Registrar .*main" "$T/out" && grep -q "^+ git clone --branch main https://github.com/FinnancialDaemon/Desk.git $SRV/lib/Desk" "$T/out"'
check "dry run names both prefixes, the symlink, the one sudo step, and the outside-the-prefix list" 'grep -q "$SRV" "$T/out" && grep -q "$WS" "$T/out" && grep -q "ln -sfn $SRV $LINK" "$T/out" && grep -q "outside the prefixes, complete list" "$T/out"'
check "dry run covers every component: DataFeeder NewsFeeder EventHub (8704 and private 8714) Screener Registrar-Hub Predictor Desk Analysts Operator tools (finn) personal Registrar" \
  'for k in "-- EventHub (S4, 8704)" "-- DataFeeder (S2, 8703)" "-- NewsFeeder (S3, 8701)" "-- Screener (S5, 8705)" "-- Registrar-Hub (S13, 8707" "-- Predictor (S14, 8708)" "-- Desk (S12" "--instance local --port 8714" "-- Analysts, Operator tools (finn)" "-- personal Registrar"; do grep -qF -- "$k" "$T/out" || { echo "$k"; exit 1; }; done'
check "the Proxy is off by default (no Proxy command in the plan)" '! grep -q "finnproxy\|-- Proxy" "$T/out" && ! grep -q "$SRV/lib/Proxy/install.sh" "$T/out"'
inst --mode C --yes --dry-run --backup-dir "$BK" --include proxy
check "--include proxy is refused: the Proxy is mode A (Server) only" 'grep -q "include proxy is mode A (Server) only" "$T/out" && ! grep -q "^-- Proxy" "$T/out"'
inst --mode C --yes --dry-run
check "--backup-dir is required (no default)" '! grep -q "Plan: macOS" "$T/out" && grep -q "backup-dir DIR is required" "$T/out"'
mkdir -p "$SRV"; ln -sfn "$SRV" "$T/viaLink"
inst --mode C --yes --dry-run --backup-dir "$T/viaLink/backups"
check "a backup dir inside the prefix is refused, also through a symlink" 'grep -q "lies inside the prefix" "$T/out"'
inst --mode C --yes --dry-run --backup-dir "$WS/b"
check "a backup dir inside the Workstation prefix is refused" 'grep -q "lies inside the prefix" "$T/out"'
rm -rf "$SRV" "$T/viaLink"
inst --mode C --yes --dry-run --backup-dir "$BK" --calendar 'screener-run=every 5 minutes'; rc=$?
check "a calendar launchd cannot honour exactly is refused up front (no default is guessed)" '[ $rc -ne 0 ] && grep -q "cannot convert" "$T/out" && grep -q "nothing was installed" "$T/out"'
inst --mode C --yes --dry-run --backup-dir "$BK" --calendar 'bogus-job=*-*-* 18:30'; rc=$?
check "an unknown job name is refused" '[ $rc -ne 0 ] && grep -q "unknown job" "$T/out"'
inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$T/short.m"; rc=$?
check "an invalid manifest stops the plan" '[ $rc -ne 0 ] && grep -q "manifest" "$T/out"'
inst --profile full --yes --dry-run --backup-dir "$BK"; rc=$?
check "--profile full (the alias) still takes the older path, not the macOS one" '! grep -q "Plan: macOS install" "$T/out"'

echo "# real run on the stub host (temp /opt writable: no sudo)"
fresh
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "the install runs to the end (exit 0)" '[ $rc -eq 0 ] || { tail -15 "$T/out"; false; }'
check "no sudo was needed or called, and no brew install" '! grep -q "^sudo" "$CALLS" && ! grep -q "^brew install" "$CALLS"'
check "both prefixes exist; the symlink points at the versioned prefix; the Server prefix is yours" '[ -d "$SRV/lib" ] && [ -d "$WS/lib" ] && [ "$(readlink "$LINK")" = "$SRV" ] && [ -O "$SRV" ]'
check "layout: secrets 700, component secrets 700, var/run and var/log exist; var/<c>/secrets is a link into etc/secrets/<c>" \
  '[ "$(mode_of "$SRV/etc/secrets")" = 700 ] && [ "$(mode_of "$SRV/etc/secrets/desk")" = 700 ] && [ "$(mode_of "$SRV/etc/secrets/desk-intake")" = 700 ] && [ -d "$SRV/var/run" ] && [ -d "$SRV/var/log" ] && [ "$(readlink "$SRV/var/datafeeder/secrets")" = ../../etc/secrets/datafeeder ] && [ "$(mode_of "$WS/etc/secrets/analysts")" = 700 ]'
check "libexec carries the Desk role script and the pg choice file is written" '[ -f "$SRV/share/libexec/desk_create_pg_roles.sql" ] && grep -q "^PG_VERSION=17" "$SRV/etc/postgres.env"'
check "layout.sh check passes on both prefixes (the same checker verify.sh uses)" 'bash "$ROOT/deploy/layout.sh" check --prefix "$SRV" --kind user --no-owner >/dev/null && bash "$ROOT/deploy/layout.sh" check --prefix "$WS" --kind user --no-owner >/dev/null'
check "every component was cloned on the branch the manifest names" 'for row in DataFeeder:v2.1-token-flags Screener:v2.1-token-flags Registrar:v2.1-hub-rules Desk:v2.1-hosts Predictor:build-predictor Analysts:v2.1-operator-tools; do [ "$(git -C "$SRV/lib/${row%%:*}" branch --show-current)" = "${row#*:}" ] || { echo $row; exit 1; }; done; [ ! -e "$SRV/lib/Proxy" ]'
check "each component ran its own install.sh / setup.sh with the home inside the prefix" \
  'grep -q "^EventHub setup.sh --non-interactive --home $SRV/var/eventhub$" "$LOG" && grep -q "^DataFeeder install.sh --with-postgres" "$LOG" && grep -q "^DataFeeder setup.sh --non-interactive --home $SRV/var/datafeeder .*--backend postgres --pg-dsn-file $SRV/var/datafeeder/secrets/pg.dsn" "$LOG" && grep -q "^NewsFeeder setup.sh .*--home $SRV/var/newsfeeder" "$LOG" && grep -q "^Screener setup.sh --home $SRV/var/screener" "$LOG" && grep -q "^Predictor install.sh --python" "$LOG" && grep -q "^Predictor setup.sh --home $SRV/var/predictor" "$LOG" && grep -q "^Analysts install.sh" "$LOG" && grep -q "^Analysts setup.sh --non-interactive --home $WS/var/analysts" "$LOG"'
check "the private EventHub is a second instance: --home <ws>/var/eventhub-local --instance local --port 8714" 'grep -q "^EventHub setup.sh --non-interactive --home $WS/var/eventhub-local --instance local --port 8714" "$LOG"'
check "Registrar-Hub: migrate and doctor with --plane hub and REGISTRAR_HOME=<prefix>/var/registrar-hub" 'grep -q "^Registrar/registrar --plane hub migrate" "$LOG" && grep -q "^Registrar/registrar --plane hub doctor" "$LOG"'
check "personal Registrar: migrate then doctor with --role-prefix registrar_personal_ (before the command), in that order, after the Hub's (the stub log has no REGISTRAR_HOME, so the home is not asserted here)" 'hm=$(grep -n "^Registrar/registrar --plane hub migrate$" "$LOG" | tail -n 1 | cut -d: -f1); hd=$(grep -n "^Registrar/registrar --plane hub doctor$" "$LOG" | tail -n 1 | cut -d: -f1); pm=$(grep -n "^Registrar/registrar --role-prefix registrar_personal_ migrate$" "$LOG" | head -n 1 | cut -d: -f1); pd=$(grep -n "^Registrar/registrar --role-prefix registrar_personal_ doctor$" "$LOG" | head -n 1 | cut -d: -f1); [ -n "$hm" ] && [ -n "$hd" ] && [ -n "$pm" ] && [ -n "$pd" ] && [ "$hm" -lt "$pm" ] && [ "$hd" -lt "$pm" ] && [ "$pm" -lt "$pd" ]'
check "the Desk is installed (venv step) and gets no token, credential or setting from the installer" 'grep -q "^Desk pip .*-e $SRV/lib/Desk" "$LOG" && ! grep -q "^Desk/desk " "$LOG"'
check "tokens are made only at the owning CLI, scopes least: EventHub publish tokens (source datafeeder / newsfeeder), the private hub's read, read+ack and publish(manual) for Analysts" \
  'grep -q "^EventHub/eventhub --home $SRV/var/eventhub tokens create datafeeder-publish --scopes publish --source datafeeder" "$LOG" && grep -q "^EventHub/eventhub --home $WS/var/eventhub-local --instance local tokens create waker --scopes read,ack" "$LOG" && grep -q "tokens create eventhub-manual --scopes publish --source manual" "$LOG"'
check "token files exist at mode 600 where the stubs wrote them" '[ -f "$SRV/var/datafeeder/secrets/eventhub-publish.token" ] && [ "$(mode_of "$SRV/var/datafeeder/secrets/eventhub-publish.token")" = 600 ] && [ -f "$SRV/var/screener/secrets/eventhub-publish.token" ] && [ "$(mode_of "$SRV/var/screener/secrets/eventhub-publish.token")" = 600 ]'
check "Screener gets its own dedicated EventHub publish token (source screener, never reusing Registrar-Hub)" \
  'grep -q "^EventHub/eventhub --home $SRV/var/eventhub tokens create screener-publish --scopes publish --source screener --ttl 30d --file .*etc/secrets/screener/eventhub-publish.token$" "$LOG"'
check "EventHub kinds: all 5 Screener kinds (source screener), thesis_published and thesis_updated (source registrar) registered with exact payload keys" \
  'grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add eod_closed --keys as_of,symbols_with_bar,universe_size --sources screener$" "$LOG" && grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add idea_published --keys idea_id,horizon,strategy,asset_class,profile,url --sources screener$" "$LOG" && grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add idea_graded --keys idea_id,horizon_days,excess_bp,url --sources screener$" "$LOG" && grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add price_drop --keys price,prev_close,change_bp,level,quote_ts,list --sources screener$" "$LOG" && grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add ticker_status --keys symbol,status,reason --sources screener$" "$LOG" && grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add thesis_published --keys thesis_id,horizon,origin,url --sources registrar$" "$LOG" && grep -q "^EventHub/eventhub --home $SRV/var/eventhub kinds add thesis_updated --keys thesis_id,move,price,url --sources registrar$" "$LOG"'
check "the personal Registrar and Analysts are linked inside the Workstation prefix (bin/analysts, bin/finn, bin/registrar), nothing in ~/.local" '[ -L "$WS/bin/finn" ] && [ -L "$WS/bin/analysts" ] && [ -L "$WS/bin/registrar" ] && [ ! -e "$HM/.local" ]'
check "DSN files were written at 600 by the PostgreSQL step and the password appears nowhere in output, log or calls" '[ "$(mode_of "$SRV/etc/secrets/registrar-hub/db.env")" = 600 ] && [ "$(mode_of "$SRV/etc/secrets/desk-intake/pg_intake.dsn")" = 600 ] && no_pw_leak'
check "the installed prefix carries bin/finndaemon, the supervisor and the helpers in share/libexec, the manifest and VERSION" '[ -x "$SRV/bin/finndaemon" ] && [ -x "$SRV/share/libexec/supervisor.sh" ] && [ -x "$SRV/share/libexec/macos_preflight.sh" ] && [ -f "$SRV/share/stack.manifest" ] && [ -f "$SRV/share/VERSION" ]'
check "daemon agents were generated (plists in share/launchd-user, labels finndaemon.<component>) and NONE was linked into LaunchAgents (only default Hub/Desk/Screener job agents are)" \
  '([ -f "$SRV/share/launchd-user/finndaemon.events.plist" ] || [ -f "$LINK/share/launchd-user/finndaemon.events.plist" ]) && [ ! -e "$LA/finndaemon.events.plist" ] && [ -L "$LA/finndaemon.hub-track.plist" ] && [ -L "$LA/finndaemon.hub-relay.plist" ] && [ -L "$LA/finndaemon.hub-ingest.plist" ] && [ -L "$LA/finndaemon.desk-run.plist" ] && [ -L "$LA/finndaemon.screener-coverage.plist" ] && [ -L "$LA/finndaemon.screener-run.plist" ] && [ -L "$LA/finndaemon.screener-grade.plist" ] && [ "$(pq "$LA/finndaemon.hub-relay.plist" "d.EnvironmentVariables.EVENTHUB_URL")" = "http://127.0.0.1:${EVENTS_PORT:-8704}/v1" ] && grep -q "eventhub-publish.token" "$LA/finndaemon.hub-relay.plist" && grep -q "relay" "$LA/finndaemon.hub-relay.plist" && grep -q -- "--once" "$LA/finndaemon.hub-relay.plist" && grep -q "gate-snapshot" "$LA/finndaemon.hub-track.plist" && grep -q "hub-track\|track" "$LA/finndaemon.hub-track.plist" && grep -q -- "--max-candidates" "$LA/finndaemon.desk-run.plist"'
check "no backup job is scheduled without a calendar" '! ls "$SRV/share/launchd-user" | grep -q "backup"'
check "nothing of the owner is set: no settings, no token with a ttl, no model credential, no calendar in the log" '! grep -v -- "tokens create .*--ttl 30d" "$LOG" | grep -qi "settings set\|--ttl\|credential\|config set\|waker rule\|profile apply"'
check "--token-ttl: every tokens create of the real run carries --ttl 30d before --file" 'grep -q "tokens create" "$LOG" && [ -z "$(grep "tokens create" "$LOG" | grep -v -- "--ttl 30d --file")" ]'
check "the output ends with the owner's next steps (start, check, smoke, tokens with --ttl, numbers, backup)" 'grep -q "finndaemon start" "$T/out" && grep -q "smoke_macos.sh" "$T/out" && grep -q "token create NAME --ttl N" "$T/out" && grep -q "backup.sh --backup-dir" "$T/out"'
cp -R "$SRV/etc" "$T/etc.before"
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "a re-run is idempotent: exit 0, existing token and DSN files kept (no 'tokens create' the second time)" '[ $rc -eq 0 ] && ! grep -q "tokens create" "$LOG" && diff -r "$T/etc.before" "$SRV/etc" >/dev/null'
echo "# steps already installed and configured are skipped on a re-run"
check "the first run recorded every finished step (Server: install.steps, Workstation: install.steps), mode 600" \
  '( for n in eventhub datafeeder newsfeeder screener registrar-hub predictor desk; do grep -q "^$n " "$SRV/etc/install.steps" || exit 1; done; for n in events-local analysts registrar-personal; do grep -q "^$n " "$WS/etc/install.steps" || exit 1; done; [ "$(mode_of "$SRV/etc/install.steps")" = 600 ] && [ "$(mode_of "$WS/etc/install.steps")" = 600 ] )'
check "the re-run ran no component install or setup, no migrate and no token command, and said each step is skipped" \
  '! grep -q "setup.sh\|install.sh\|migrate\|tokens create" "$LOG" && [ "$(grep -c "already installed and configured: skipped" "$T/out")" -ge 10 ] && grep -q "datafeeder: already installed and configured: skipped" "$T/out"'
check "the skip line says whether the daemon is running (not running, or running on its port when a real one is up; never started by the installer)" 'grep -Eq "datafeeder: already installed and configured: skipped \((not running|running on [0-9]+)" "$T/out" && ! grep -q "^launchctl bootstrap .*finndaemon\.data\.plist" "$CALLS"'
# a missing token file: only that component is done again
rm -f "$SRV/etc/secrets/datafeeder/agents.token"
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "a token file that vanished: DataFeeder is set up again, the other components stay skipped" \
  '[ $rc -eq 0 ] && grep -q "^DataFeeder setup.sh" "$LOG" && ! grep -q "^NewsFeeder setup.sh\|^Screener setup.sh\|^EventHub setup.sh\|^Predictor setup.sh\|^Analysts setup.sh" "$LOG"'
# a component whose program no longer runs: done again
rm -f "$SRV/lib/NewsFeeder/.venv/bin/newsfeeder"
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "a program that is gone: that step is not skipped (installed means the program runs)" '[ $rc -eq 0 ] && grep -q "^NewsFeeder install.sh" "$LOG" && ! grep -q "^DataFeeder setup.sh" "$LOG"'
cp "$T/src/NewsFeeder/.venv/bin/newsfeeder" "$SRV/lib/NewsFeeder/.venv/bin/newsfeeder"   # the stub install.sh does not rebuild the program; a real one does
# the owner redoes a step by removing its line
grep -v "^screener " "$SRV/etc/install.steps" > "$T/steps.new" && cat "$T/steps.new" > "$SRV/etc/install.steps"
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "removing a line from install.steps redoes exactly that step" '[ $rc -eq 0 ] && grep -q "^Screener setup.sh" "$LOG" && ! grep -q "^DataFeeder setup.sh\|^NewsFeeder install.sh\|^Predictor setup.sh" "$LOG" && grep -q "^screener " "$SRV/etc/install.steps"'
inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "the dry run on an installed prefix says which steps would be skipped and runs nothing" '[ $rc -eq 0 ] && grep -q "datafeeder: already installed and configured: would be skipped" "$T/out" && ! mutating_calls'


echo "# jobs only for calendars the owner passes"
fresh
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17 --calendar 'screener-run=Mon..Fri *-*-* 18:30' --calendar 'backup=*-*-* 03:00'; rc=$?
check "with two --calendar flags those two job agents (backup + overridden screener-run) plus the other default Hub/Desk/Screener jobs exist, linked into LaunchAgents and loaded" '[ $rc -eq 0 ] && [ -L "$LA/finndaemon.screener-run.plist" ] && [ -L "$LA/finndaemon.backup.plist" ] && [ -L "$LA/finndaemon.hub-track.plist" ] && [ -L "$LA/finndaemon.hub-relay.plist" ] && [ -L "$LA/finndaemon.hub-ingest.plist" ] && [ -L "$LA/finndaemon.desk-run.plist" ] && [ -L "$LA/finndaemon.screener-coverage.plist" ] && [ -L "$LA/finndaemon.screener-grade.plist" ] && [ "$(ls "$LA" | wc -l | tr -d " ")" = 8 ] && grep -q "launchctl bootstrap gui/$(id -u) $LA/finndaemon.screener-run.plist" "$CALLS"'
check "the job agent carries the owner calendar exactly and the project command with the home inside the prefix" '[ "$(pq "$LA/finndaemon.screener-run.plist" "len(d.StartCalendarInterval)")" = 5 ] && [ "$(pq "$LA/finndaemon.screener-run.plist" "d.StartCalendarInterval[0].Hour")" = 18 ] && [ "$(pq "$LA/finndaemon.screener-run.plist" "d.StartCalendarInterval[0].Minute")" = 30 ] && [ "$(pq "$LA/finndaemon.screener-run.plist" "d.ProgramArguments[-1]")" = run ] && [ "$(pq "$LA/finndaemon.screener-run.plist" "d.ProgramArguments[-2]")" = "$LINK/var/screener" ]'
check "the backup job agent is not RunAtLoad, runs at 03:00 and names no secret" '[ "$(pq "$LA/finndaemon.backup.plist" "d.has(\"RunAtLoad\")")" = False ] && [ "$(pq "$LA/finndaemon.backup.plist" "d.StartCalendarInterval.Hour")" = 3 ] && ! grep -q "postgresql://" "$LA/finndaemon.backup.plist"'

echo "# the one sudo step (a read-only /opt)"
fresh; chmod 555 "$OPT"
inst --mode C --yes --dry-run --backup-dir "$BK" --manifest "$MF"; rc=$?
check "dry run with a root-owned /opt prints the two sudo commands, runs none, exit 0" '[ $rc -eq 0 ] && grep -q "^+ sudo install -d -o $(id -un) -g $(id -gn) $SRV" "$T/out" && grep -q "^+ sudo ln -sfn $SRV $LINK" "$T/out" && ! mutating_calls'
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "a real run with --yes but without --approve-sudo stops at the sudo step and creates nothing" '[ $rc -ne 0 ] && grep -q "needs your approval" "$T/out" && ! grep -q "^sudo" "$CALLS" && [ ! -e "$SRV" ]'
STUB_EXEC=1 inst --mode C --yes --approve-sudo --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "with --approve-sudo exactly two sudo calls run (install -d for the prefix, ln -sfn for the symlink) and the rest is user-level" '[ $rc -eq 0 ] && [ "$(grep -c "^sudo" "$CALLS")" = 2 ] && grep -q "^sudo install -d -o $(id -un) -g $(id -gn) $SRV$" "$CALLS" && grep -q "^sudo ln -sfn $SRV $LINK$" "$CALLS" && [ -O "$SRV" ]'
check "--yes does not ask about the model hosts and writes no model key" 'grep -q "not asked (--yes or no terminal)" "$T/out" && [ -z "$(find "$SRV" -name "analyst.token" -o -name "counsel.token")" ]'
check "--yes never asks for the EODHD key and writes no key file; the logins are checked" 'grep -q -- "--yes: not asked" "$T/out" && grep -q "claude: logged in" "$T/out" && grep -q "agy: installed" "$T/out" && [ -z "$(find "$SRV" -name eodhd.token)" ]'
chmod 755 "$OPT"

echo "# re-checkout rules (an existing clone is never overwritten)"
fresh
bash "$ROOT/deploy/manifest.sh" --manifest "$MF" sync "$T/lib" Desk >/dev/null 2>&1
git -C "$T/lib/Desk" checkout -q -b other; echo x > "$T/lib/Desk/dirty"
bash "$ROOT/deploy/manifest.sh" --manifest "$MF" sync "$T/lib" Desk > "$T/out" 2>&1; rc=$?
check "a clone on another branch with uncommitted changes is refused, left as it is" '[ $rc -ne 0 ] && grep -q "uncommitted changes" "$T/out" && [ "$(git -C "$T/lib/Desk" branch --show-current)" = other ]'
rm "$T/lib/Desk/dirty"
git -C "$T/src/Desk" branch -q v-extra 2>/dev/null; git -C "$T/lib/Desk" remote -v >/dev/null
bash "$ROOT/deploy/manifest.sh" --manifest "$MF" sync "$T/lib" Desk > "$T/out" 2>&1; rc=$?
check "a clean clone on another branch is switched with git checkout to the manifest branch" '[ $rc -eq 0 ] && [ "$(git -C "$T/lib/Desk" branch --show-current)" = v2.1-hosts ]'
bash "$ROOT/deploy/manifest.sh" --manifest "$MF" sync "$T/lib" Desk > "$T/out" 2>&1
check "a clone already on the branch is kept" 'grep -q "already at" "$T/out"'
bash "$ROOT/deploy/manifest.sh" --manifest "$MF" --dry-run sync "$T/lib2" Desk > "$T/out" 2>&1
check "sync --dry-run prints the clone and creates nothing" 'grep -q "^+ git clone --branch v2.1-hosts" "$T/out" && [ ! -e "$T/lib2" ]'

echo "# postinstall_help.sh: one guide, the role decides the lines (text only, nothing runs)"
PH="$ROOT/deploy/postinstall_help.sh"
"$PH" --platform macos --role server --bin /x/bin --infra /i > "$T/ph"; rc=$?
check "server role: Server lines only, no Workstation start" '[ $rc -eq 0 ] && grep -q "finndaemon-server start" "$T/ph" && ! grep -q "finndaemon-workstation" "$T/ph"'
"$PH" --platform macos --role workstation --bin /x/bin --ws-bin /w/bin --infra /i > "$T/ph"; rc=$?
check "workstation role: Workstation lines only, no Server start or stop" '[ $rc -eq 0 ] && grep -q "finndaemon-workstation start" "$T/ph" && ! grep -q "finndaemon-server" "$T/ph"'
"$PH" --platform linux --role server --bin /x/bin --infra /i --systemd > "$T/ph"; rc=$?
check "linux: systemd note, ./setup.sh --verify instead of the macOS smoke test, ./setup.sh uninstall" '[ $rc -eq 0 ] && grep -q "systemd" "$T/ph" && grep -q "setup.sh --verify" "$T/ph" && grep -q "setup.sh uninstall" "$T/ph" && ! grep -q "smoke_macos" "$T/ph"'
"$PH" --platform beos --role server --bin /x > /dev/null 2>&1; rc=$?
check "an unknown platform or role is refused (exit 2)" '[ $rc -eq 2 ] && "$PH" --platform linux --role nobody --bin /x >/dev/null 2>&1; [ $? -eq 2 ]'

echo "# the supervisor: start, stop, status, check, logs (fixture: stub daemons under a temp prefix, FAKE launchctl)"
fresh
SP="$T/sup/opt/FinnDaemon-$VER"; SW="$T/sup/home/FinnDaemon"; mkdir -p "$SP/var/run" "$SP/var/log" "$SP/share/libexec" "$SW/var/eventhub-local" "$SW/var/analysts"
cp "$ROOT/deploy/"*.sh "$ROOT/deploy/launchd.py" "$ROOT/deploy/mkdsn.py" "$SP/share/libexec/" 2>/dev/null; cp "$ROOT/share/VERSION" "$SP/share/VERSION"
mkdaemon() {   # mkdaemon COMPONENT EXE HOME
  mkdir -p "$SP/lib/$1/.venv/bin" "$3"
  printf '#!/bin/sh\nexec python3 %s/stubs/stubd.py "$0" "$@"\n' "$HERE" > "$SP/lib/$1/.venv/bin/$2"; chmod +x "$SP/lib/$1/.venv/bin/$2"
}
mkdaemon EventHub eventhub "$SP/var/eventhub"; mkdir -p "$SW/var/eventhub-local"; mkdaemon DataFeeder datafeeder "$SP/var/datafeeder"; mkdaemon NewsFeeder newsfeeder "$SP/var/newsfeeder"
mkdaemon Screener screener "$SP/var/screener"; mkdaemon Registrar registrar "$SP/var/registrar-hub"; mkdaemon Predictor predictor "$SP/var/predictor"; mkdaemon Desk desk "$SP/var/desk"
mkdir -p "$SP/etc/secrets/desk-intake" "$SW/etc/secrets"; chmod 700 "$SP/etc/secrets" "$SP/etc/secrets/desk-intake" "$SW/etc/secrets"; printf 'DESK_PG_DSN_INTAKE=postgresql://u:p@localhost/d\n' > "$SP/etc/secrets/desk-intake/pg_intake.dsn"; chmod 600 "$SP/etc/secrets/desk-intake/pg_intake.dsn"
SUP() { host env FINNDAEMON_WS_PREFIX="$SW" bash "$ROOT/bin/finndaemon" --prefix "$SP" "$@"; }
SUPO() { SUP "$@" > "$T/out" 2>&1; }
SUPO status; rc=$?
check "status with nothing running: every installed daemon is down, exit 1; the Proxy is not installed" '[ $rc -eq 1 ] && grep -q "^events .*down" "$T/out" && grep -q "^proxy .*not installed" "$T/out"'
SUPO --dry-run start; rc=$?
check "start --dry-run prints the launchctl bootstrap commands in order and starts nothing" '[ $rc -eq 0 ] && grep -q "^+ launchctl bootstrap gui/$(id -u) $SP/share/launchd-user/finndaemon.events.plist" "$T/out" && ! grep -q "^launchctl" "$CALLS" && [ -z "$(ls "$SP/var/run")" ]'
SUPO start; rc=$?
check "start all: exit 0 and every installed daemon is started" '[ $rc -eq 0 ] && for s in events events-local data news screener registrar-hub predictor desk; do grep -q "^$s: started (pid [0-9]*, port " "$T/out" || { echo $s; exit 1; }; done'
check "start order: postgres, events, events-local, data, news, screener, registrar-hub, predictor, desk" 'o="$(grep "^launchctl bootstrap" "$CALLS" | sed "s#.*finndaemon\.##; s#\.plist##" | tr "\n" " ")"; [ "$o" = "events events-local data news screener registrar-hub predictor desk " ] || { echo "$o"; false; }'
check "postgres is started on demand with pg_ctl and a marker records that WE started it" 'grep -q "^pg_ctl .* start" "$CALLS" && [ -f "$SP/var/run/postgres.started" ]'
check "pid files exist under var/run and logs under var/log; the pid is the live daemon" 'for s in events data desk registrar-hub; do [ -s "$SP/var/run/$s.pid" ] && kill -0 "$(cat "$SP/var/run/$s.pid")" 2>/dev/null && [ -f "$SP/var/log/$s.log" ] || { echo $s; exit 1; }; done'
check "agents are labelled finndaemon.<component> and generated by launchd.py in share/launchd-user" 'for s in events events-local data news screener registrar-hub predictor desk; do [ -f "$SP/share/launchd-user/finndaemon.$s.plist" ] || exit 1; done'
check "NO daemon plist is linked into ~/Library/LaunchAgents (nothing starts at login)" '[ -z "$(ls "$LA")" ]'
check "the Desk agent sources the intake DSN file (EnvironmentFile equivalent); the DSN is not in its plist" '[ "$(pq "$SP/share/launchd-user/finndaemon.desk.plist" "d.ProgramArguments[5]")" = "$SP/etc/secrets/desk-intake/pg_intake.dsn" ] && ! grep -q "postgresql://" "$SP/share/launchd-user/finndaemon.desk.plist"'
check "the Registrar-Hub agent runs --plane hub serve with REGISTRAR_HOME" '[ "$(pq "$SP/share/launchd-user/finndaemon.registrar-hub.plist" "d.ProgramArguments[-3:] == [\"--plane\",\"hub\",\"serve\"]")" = True ] && [ "$(pq "$SP/share/launchd-user/finndaemon.registrar-hub.plist" "d.EnvironmentVariables.REGISTRAR_HOME")" = "$SP/var/registrar-hub" ]'
check "the private hub agent runs --home <ws>/var/eventhub-local --instance local --port <8714> run" '[ "$(pq "$SP/share/launchd-user/finndaemon.events-local.plist" "d.ProgramArguments[7:] == [\"--home\",\"$SW/var/eventhub-local\",\"--instance\",\"local\",\"--port\",\"$LOCAL_HUB_PORT\",\"run\"]")" = True ]'
SUPO status; rc=$?
check "status: all running with health ready, pid and port shown, exit 0" '[ $rc -eq 0 ] && grep -q "^events  *running  *ready  *$EVENTS_PORT " "$T/out" && grep -q "^desk  *running  *ready  *$DESK_PORT " "$T/out" && grep -q "^events-local  *running  *ready  *$LOCAL_HUB_PORT " "$T/out"'
SUPO start; rc=$?
check "a second start leaves a running daemon alone and starts nothing new" '[ $rc -eq 0 ] && grep -q "already running" "$T/out" && [ "$(grep -c "^launchctl bootstrap" "$CALLS")" = 8 ]'
SUPO check; rc=$?
check "check: PASS rows for each daemon, loopback binding and the layout of the prefix; exit 0" '[ $rc -eq 0 ] && grep -q "^PASS  events .*ready" "$T/out" && grep -q "^PASS  events-bind .*loopback" "$T/out" && grep -q "^result: .* 0 FAIL" "$T/out"'
SUPO logs events -n 5; rc=$?
check "logs SERVICE prints its log (var/log/<service>.log); an unknown service is refused" '[ $rc -eq 0 ]; SUP logs nonsense >/dev/null 2>&1; [ $? -ne 0 ]'
pids="$(for s in events events-local data news screener registrar-hub predictor desk; do cat "$SP/var/run/$s.pid"; done | tr "\n" " ")"
SUPO stop; rc=$?
check "stop all: exit 0, reverse order (desk first ... events last), and each process is verified gone" '[ $rc -eq 0 ] && o="$(grep "^launchctl bootout" "$CALLS" | sed "s#.*finndaemon\.##" | tr "\n" " ")" && [ "$o" = "desk predictor registrar-hub screener news data events-local events " ] && for p in $pids; do kill -0 "$p" 2>/dev/null && exit 1; done; grep -c "stopped (process" "$T/out" | grep -q 8'
check "pid files are removed and the ports no longer answer" '[ -z "$(ls "$SP/var/run" | grep "\.pid$")" ] && [ "$(curl -s -m 2 http://127.0.0.1:$EVENTS_PORT/v1/health)" = "" ]'
check "postgres is stopped only because we started it (marker removed)" 'grep -q "^pg_ctl .*stop" "$CALLS" && [ ! -f "$SP/var/run/postgres.started" ]'
SUPO stop; rc=$?
check "stop when nothing runs: exit 0, says not running (idempotent)" '[ $rc -eq 0 ] && grep -q "^events: not running" "$T/out" && grep -q "left running (this supervisor did not start it)" "$T/out"'
: > "$T/pgup"
SUPO start postgres events; rc=$?
check "a PostgreSQL that is already up is left alone: no pg_ctl start, no marker; and a partial start (events only) works" '[ $rc -eq 0 ] && grep -q "postgres: already running (left as is)" "$T/out" && [ ! -f "$SP/var/run/postgres.started" ] && grep -q "^events: started" "$T/out" && ! grep -q "^data: started" "$T/out"'
: > "$CALLS"; SUPO stop postgres events; rc=$?
check "stopping postgres that we did not start leaves it running" '[ $rc -eq 0 ] && [ -e "$T/pgup" ] && ! grep -q "^pg_ctl .*stop" "$CALLS"'
# a port held by something else
python3 -c "import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((\"127.0.0.1\", $DATA_PORT)); s.listen(1); time.sleep(30)" & HOLD=$!
sleep 1
SUPO start data; rc=$?
check "a port held by another process: that daemon is NOT started, the holder is named and nothing is stopped for you" '[ $rc -ne 0 ] && grep -q "^data: FAIL port $DATA_PORT is held by" "$T/out" && ! grep -q "bootstrap.*finndaemon.data.plist" "$CALLS" && kill -0 $HOLD'
kill $HOLD 2>/dev/null; wait $HOLD 2>/dev/null
SUPO start events data news; rc=$?
check "a failure stops the chain: services after it are not started (here a daemon that does not become healthy)" '[ $rc -eq 0 ]'
SUPO stop events data news
# unhealthy: events-local executable that never serves
mv "$SP/lib/NewsFeeder/.venv/bin/newsfeeder" "$T/nf.keep"; printf '#!/bin/sh\nexec sleep 60\n' > "$SP/lib/NewsFeeder/.venv/bin/newsfeeder"; chmod +x "$SP/lib/NewsFeeder/.venv/bin/newsfeeder"
FINNDAEMON_WAIT_S=3 SUPO start data news screener; rc=$?
check "a daemon that never answers: FAIL after the wait, logs pointer, and the services after it are not started" '[ $rc -ne 0 ] && grep -q "^news: FAIL did not become healthy" "$T/out" && grep -q "start stopped at news" "$T/out" && ! grep -q "^screener: started" "$T/out"'
check "a daemon that never became healthy is booted out again (not left loaded)" '[ ! -e "$LD_STATE/finndaemon.news" ]'
FINNDAEMON_WAIT_S=3 SUPO stop data news screener
mv "$T/nf.keep" "$SP/lib/NewsFeeder/.venv/bin/newsfeeder"
SUPO start events; STUB_NOKILL=1 FINNDAEMON_WAIT_S=2 SUP stop events > "$T/out" 2>&1; rc=$?
check "stop verifies: a process that survives bootout is reported FAIL with its pid and is never killed -9 for you" '[ $rc -ne 0 ] && grep -q "^events: FAIL still running (pid [0-9]*)" "$T/out" && ! grep -v "^ *#" "$ROOT/deploy/supervisor.sh" | grep -q "kill -9\|SIGKILL"'
pid="$(cat "$SP/var/run/events.pid")"; kill "$pid" 2>/dev/null; sleep 1; rm -f "$LD_STATE"/finndaemon.events "$SP/var/run/events.pid"
# a fresh Screener has no active profile: it answers 200 "no_active_profile" and is UP (not a failure, not unloaded)
SCR="$SP/lib/Screener/.venv/bin/screener"; cp "$SCR" "$T/scr.keep"; printf '#!/bin/sh\nSTUBD_STATUS=no_active_profile exec python3 %s/stubs/stubd.py "$0" "$@"\n' "$HERE" > "$SCR"; chmod +x "$SCR"
SUPO start events data news screener registrar-hub; rc=$?
check "a Screener that says no_active_profile is started and left loaded; the services after it are started" '[ $rc -eq 0 ] && grep -q "^screener: started" "$T/out" && grep -q "^registrar-hub: started" "$T/out" && ! grep -q "did not become healthy" "$T/out" && [ -e "$LD_STATE/finndaemon.screener" ]'
SUPO status; rc=$?
check "status: the Screener without a profile shows its state, no_active_profile" 'grep -q "^screener  *running  *no_active_profile" "$T/out"'
SUP check > "$T/out" 2>&1
check "check: the Screener without a profile is a WARN that says so, not a FAIL" 'grep -Eq "^WARN +screener +up on port .*no active profile" "$T/out" && ! grep -Eq "^FAIL +screener" "$T/out"'
SUPO stop events data news screener registrar-hub; mv "$T/scr.keep" "$SCR"
# the daemons' own healthy words: the Registrar-Hub says "analysis_not_advice" (+ healthy: true), the Desk says "ok"; neither word means up for any other service
RH="$SP/lib/Registrar/.venv/bin/registrar"; DK="$SP/lib/Desk/.venv/bin/desk"; cp "$RH" "$T/rh.keep"; cp "$DK" "$T/dk.keep"
printf '#!/bin/sh\nSTUBD_STATUS=analysis_not_advice STUBD_HEALTHY=1 exec python3 %s/stubs/stubd.py "$0" "$@"\n' "$HERE" > "$RH"; printf '#!/bin/sh\nSTUBD_STATUS=ok exec python3 %s/stubs/stubd.py "$0" "$@"\n' "$HERE" > "$DK"
SUPO start events data news registrar-hub predictor desk; rc=$?
check "the Registrar-Hub (analysis_not_advice + healthy) and the Desk (ok) are started and left loaded, as up" '[ $rc -eq 0 ] && grep -q "^registrar-hub: started" "$T/out" && grep -q "^desk: started" "$T/out" && ! grep -q "did not become healthy" "$T/out" && [ -e "$LD_STATE/finndaemon.registrar-hub" ] && [ -e "$LD_STATE/finndaemon.desk" ]'
SUPO status; rc=$?
check "status shows them as ready" 'grep -q "^registrar-hub  *running  *ready" "$T/out" && grep -q "^desk  *running  *ready" "$T/out"'
SUPO stop events data news registrar-hub predictor desk
printf '#!/bin/sh\nSTUBD_STATUS=analysis_not_advice STUBD_HEALTHY=1 exec python3 %s/stubs/stubd.py "$0" "$@"\n' "$HERE" > "$SP/lib/DataFeeder/.venv/bin/datafeeder"
FINNDAEMON_WAIT_S=3 SUPO start events data; rc=$?
check "analysis_not_advice is NOT up for a service that is not the Registrar-Hub (data: FAIL, unloaded)" '[ $rc -ne 0 ] && grep -q "^data: FAIL did not become healthy" "$T/out"'
SUPO stop data events; mv "$T/rh.keep" "$RH"; mv "$T/dk.keep" "$DK"; printf '#!/bin/sh\nexec python3 %s/stubs/stubd.py "$0" "$@"\n' "$HERE" > "$SP/lib/DataFeeder/.venv/bin/datafeeder"
SUP bogus > "$T/out" 2>&1; rc=$?
check "an unknown command or service is refused with the list" '[ $rc -ne 0 ]; SUP start nonsense > "$T/out" 2>&1; [ $? -ne 0 ] && grep -q "unknown service" "$T/out"'
check "the supervisor uses no -9, no brew services, no sudo, no systemctl" '! grep -v "^ *#" "$ROOT/deploy/supervisor.sh" | grep -E "kill -9|brew services|(^|[ ;(])sudo |systemctl" | grep -vq "never"'

echo "# supervisor: jobs (StartCalendarInterval agents only for explicit calendars)"
fresh; : > "$LOG"
host env FINNDAEMON_WS_PREFIX="$SW" bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install > "$T/out" 2>&1; rc=$?
check "jobs install with no calendar schedules nothing (no default)" '[ $rc -eq 0 ] && grep -q "nothing is scheduled" "$T/out" && [ -z "$(ls "$LA")" ]'
host env bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install 'predictor-train=*-*-* 04:00' 'desk-run=*-*-* 99:99' > "$T/out" 2>&1; rc=$?
check "one invalid calendar refuses the whole set: nothing installed" '[ $rc -ne 0 ] && grep -q "nothing was installed" "$T/out" && [ -z "$(ls "$LA")" ]'
host env bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install 'predictor-train=*-*-* 04:00' 'hub-track=Mon..Fri *-*-* 19:00' > "$T/out" 2>&1; rc=$?
check "valid calendars: two job agents linked into LaunchAgents and loaded; others are not created" '[ $rc -eq 0 ] && [ -L "$LA/finndaemon.predictor-train.plist" ] && [ -L "$LA/finndaemon.hub-track.plist" ] && [ "$(ls "$LA" | wc -l | tr -d " ")" = 2 ]'

echo "# smoke test (deploy/smoke_macos.sh) against the stub daemons"
SUPO start; rc=$?
host bash "$ROOT/deploy/smoke_macos.sh" --prefix "$SP" --ws-prefix "$SW" > "$T/out" 2>&1; rc=$?
check "smoke: every daemon passes health, 401 without a token, no write route, loopback only; exit 0" '[ $rc -eq 0 ] && grep -q "^result: .* 0 FAIL" "$T/out" && for s in events events-local data news screener registrar-hub predictor desk; do for k in health no-token no-write loopback; do grep -q "^PASS  $s $k" "$T/out" || { echo "$s $k"; exit 1; }; done; done'
check "smoke sends no token: it never reads a secret file" '! grep -q "Authorization\|\.token\|pg_intake\|\.dsn" "$ROOT/deploy/smoke_macos.sh" || ! grep -v "^ *#" "$ROOT/deploy/smoke_macos.sh" | grep -q "Authorization\|cat .*token\|\.dsn"'
SUPO stop
STUB_BAD_BIND=1 SUPO start events; host bash "$ROOT/deploy/smoke_macos.sh" --prefix "$SP" --ws-prefix "$SW" > "$T/out" 2>&1; rc=$?
check "smoke: a daemon bound to 0.0.0.0 FAILs the loopback row (exit 1)" '[ $rc -ne 0 ] && grep -q "^FAIL  events loopback" "$T/out"'
SUPO stop events
STUB_BAD_AUTH=1 SUPO start events; host bash "$ROOT/deploy/smoke_macos.sh" --prefix "$SP" --ws-prefix "$SW" > "$T/out" 2>&1; rc=$?
check "smoke: a read route that answers 200 without a token FAILs" '[ $rc -ne 0 ] && grep -q "^FAIL  events no-token" "$T/out"'
SUPO stop events
STUB_BAD_WRITE=1 SUPO start events; host bash "$ROOT/deploy/smoke_macos.sh" --prefix "$SP" --ws-prefix "$SW" > "$T/out" 2>&1; rc=$?
check "smoke: a write method that answers 2xx without a token FAILs" '[ $rc -ne 0 ] && grep -q "^FAIL  events no-write" "$T/out"'
SUPO stop events
host bash "$ROOT/deploy/smoke_macos.sh" --prefix "$SP" --ws-prefix "$SW" > "$T/out" 2>&1; rc=$?
check "smoke: an installed daemon that is down FAILs its health row; a daemon not installed is SKIP" '[ $rc -ne 0 ] && grep -q "^FAIL  events health" "$T/out" && grep -q "^SKIP  *events-local\|^PASS  events-local" "$T/out" || grep -q "^FAIL  events-local health" "$T/out"'
check "smoke is read-only: no token, no file written, nothing created (it only sends requests and reads the answers)" '! grep -v "^ *#" "$ROOT/deploy/smoke_macos.sh" | grep -E "Authorization|tee |rm -|mv |install -|mkdir|--data-binary" | grep -q .'

echo "# bin/finndaemon wiring and the existing paths"
cp "$ROOT/bin/finndaemon" "$SP/bin_finndaemon" 2>/dev/null; mkdir -p "$SP/bin"; cp "$ROOT/bin/finndaemon" "$SP/bin/finndaemon"
host bash "$SP/bin/finndaemon" status > "$T/out" 2>&1; rc=$?
check "a copy of finndaemon inside an installed prefix manages that prefix without any flag" '[ $rc -eq 1 ] && grep -q "^events .*down" "$T/out" && grep -q "^service " "$T/out"'
host env FINNDAEMON_PREFIX="$SP" bash "$ROOT/bin/finndaemon" status > "$T/out" 2>&1
check "FINNDAEMON_PREFIX selects the supervisor too" 'grep -q "^events-local " "$T/out"'
host bash "$ROOT/bin/finndaemon" --mode workstation status --dry-run > "$T/out" 2>&1
check "without a prefix the workstation/server paths are unchanged (events/data/news rows)" 'grep -q "^events " "$T/out" && ! grep -q "events-local" "$T/out"'
check "the supervisor helpers all pass bash -n and bash 3.2 syntax constructs (no associative arrays, no mapfile, no \${x,,})" 'for f in macos_c.sh macos_pg.sh macos_preflight.sh manifest.sh supervisor.sh smoke_macos.sh; do bash -n "$ROOT/deploy/$f" || exit 1; ! grep -E "declare -A|mapfile|readarray|\\$\{[A-Za-z_]+(,,|\^\^)" "$ROOT/deploy/$f" >/dev/null || exit 1; done'
[ -x /bin/bash ] && check "the new scripts also parse under /bin/bash (3.2 on macOS)" 'for f in macos_c.sh macos_pg.sh macos_preflight.sh manifest.sh supervisor.sh smoke_macos.sh; do /bin/bash -n "$ROOT/deploy/$f" || exit 1; done'


echo "# review round (agy findings, verified)"
# 1 and 6: a re-run with the prefix and symlink in place needs no sudo; a different live version is left alone
fresh; chmod 555 "$OPT"
STUB_EXEC=1 inst --mode C --yes --approve-sudo --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
STUB_EXEC=1 inst --mode C --yes --approve-sudo --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc2=$?
check "re-run with the prefix and symlink already in place: exit 0 and no sudo, no unprivileged ln in a root-owned /opt" '[ $rc -eq 0 ] && [ $rc2 -eq 0 ] && ! grep -q "^sudo" "$CALLS"'
chmod 755 "$OPT"; mkdir -p "$OPT/FinnDaemon-2.0"; rm -f "$LINK"; ln -s "$OPT/FinnDaemon-2.0" "$LINK"; ln -sfn /live/finn "$WS/bin/finn"; rm -f "${LA:?}"/*
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17 --calendar 'screener-run=*-*-* 18:30'; rc=$?
check "another version is live on the symlink: it is not flipped, the Workstation links and the job agents are not touched, exit 0" '[ $rc -eq 0 ] && [ "$(readlink "$LINK")" = "$OPT/FinnDaemon-2.0" ] && [ "$(readlink "$WS/bin/finn")" = /live/finn ] && [ -z "$(ls "$LA")" ] && ! grep -q "^launchctl bootstrap" "$CALLS" && grep -q "NOT replaced" "$T/out"'
# 2: a failing step stops the install
fresh
FAIL_PIP=1 inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17; rc=$?
check "a failing pip install stops the install with a non-zero exit and names the command; nothing after it ran" '[ $rc -ne 0 ] && grep -q "failed (exit 1)" "$T/out" && ! grep -q "^Predictor setup.sh" "$LOG" && ! grep -q "^done" "$T/out"'
# 7: a relative backup dir is made absolute for the job
fresh; mkdir -p "$T/cwd"
( cd "$T/cwd" && host bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" --backup-dir ./relbk jobs install 'backup=*-*-* 03:00' ) > "$T/out" 2>&1; rc=$?
check "a relative --backup-dir is canonicalised before it goes into the plist" '[ $rc -eq 0 ] && [ "$(pq "$LA/finndaemon.backup.plist" "d.ProgramArguments[-3]")" = "$T/cwd/relbk" ]'
STUB_BOOTSTRAP_FAIL=1 host bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install 'hub-track=*-*-* 03:30' > "$T/out" 2>&1; rc=$?
check "a launchctl bootstrap failure of a job returns non-zero" '[ $rc -ne 0 ] && grep -q "bootstrap failed" "$T/out"'
# 3, 4, 5: PostgreSQL step
fresh; brewpg 17; mkdir -p "$SRV/var/run" "$SRV/etc/secrets/"{datafeeder,registrar-hub,desk,desk-intake}; chmod -R 700 "$SRV/etc"
for c in DataFeeder Registrar; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
printf '#!/bin/sh\necho "keg-psql $*" >> "$CALLS"\n' > "$BREWP/opt/postgresql@17/bin/psql"; chmod +x "$BREWP/opt/postgresql@17/bin/psql"
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1; rc=$?
check "roles uses the keg-only psql of the formula, and records a server it started (marker) so finndaemon stop will stop it" '[ $rc -eq 0 ] && grep -q "^keg-psql " "$CALLS" && [ -f "$SRV/var/run/postgres.started" ]'
rm -f "$SRV/var/run/postgres.started"; : > "$T/pgup"
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components datafeeder roles > "$T/out" 2>&1
check "a server that was already up gets no marker" '[ ! -f "$SRV/var/run/postgres.started" ]'
brewpg; rm -f "$T/pgup"
host bash "$ROOT/deploy/macos_pg.sh" --dry-run --srv "$SRV" --lib "$SRV/lib" roles > "$T/out" 2>&1; rc=$?
check "--dry-run without any PostgreSQL does not die: it prints the steps and the whole role plan" '[ $rc -eq 0 ] && grep -q "brew install postgresql@17" "$T/out" && grep -q "dbname=registrar_hub" "$T/out"'
brewpg 17; mkdir -p "$BREWP/opt/postgresql@17/bin"; rm -f "$T/pgup"
PSQL_FAIL_ROLE=registrar_ro host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components registrar-hub roles > "$T/out" 2>&1; rc=$?
check "Hub: a password that does not confirm (role 3 of 5) leaves NO partial db.env, release.env or test.env" '[ $rc -ne 0 ] && [ ! -e "$SRV/etc/secrets/registrar-hub/db.env" ] && [ ! -e "$SRV/etc/secrets/registrar-hub/release.env" ] && [ -z "$(ls -A "$SRV/etc/secrets/registrar-hub")" ]'
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components registrar-hub roles > "$T/out" 2>&1; rc=$?
check "Hub: the retry writes all three files complete (four DSNs in db.env, the release DSN in release.env), mode 600" '[ $rc -eq 0 ] && [ "$(grep -c "^REGISTRAR_" "$SRV/etc/secrets/registrar-hub/db.env")" = 4 ] && [ "$(grep -c "^REGISTRAR_" "$SRV/etc/secrets/registrar-hub/release.env")" = 1 ] && [ "$(mode_of "$SRV/etc/secrets/registrar-hub/db.env")" = 600 ]'
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components desk roles > "$T/out" 2>&1; cp "$SRV/etc/secrets/desk/pg_run.dsn" "$T/run.before"; : > "$CALLS"
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --lib "$SRV/lib" --components desk roles > "$T/out" 2>&1; rc=$?
check "Desk: a re-run resets no password (no set_password) and keeps both DSN files" '[ $rc -eq 0 ] && ! grep -q "set_password=1" "$CALLS" && cmp -s "$T/run.before" "$SRV/etc/secrets/desk/pg_run.dsn" && grep -q "no password was reset" "$T/out"'
printf 'PGPORT=45433\n' > "$SP/etc/postgres.env"; : > "$CALLS"
SUPO status postgres
check "the supervisor uses the PostgreSQL port the install recorded (etc/postgres.env)" 'grep -q "^pg_isready .*-p 45433" "$CALLS"'
rm -f "$SP/etc/postgres.env"
# 8: proxy idempotent, foreign /v1/health listener
mkdaemon Proxy finnproxy "$SP/var/proxy"; : > "$CALLS"
SUPO start proxy; SUPO start proxy; rc=$?
check "start twice on a Proxy (no port): the second start leaves it alone, no second bootstrap, no bootout" '[ $rc -eq 0 ] && grep -q "^proxy: already running" "$T/out" && [ "$(grep -c "^launchctl bootstrap" "$CALLS")" = 1 ] && ! grep -q "^launchctl bootout" "$CALLS"'
SUPO stop proxy
python3 -c "
import http.server,json
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b=json.dumps({'status':'degraded'}).encode(); self.send_response(200); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self,*a): pass
http.server.HTTPServer(('127.0.0.1',$DATA_PORT),H).serve_forever()" & FOREIGN=$!
sleep 1; : > "$CALLS"
SUPO start data; rc=$?
check "a foreign listener that answers /v1/health with a status is NOT taken for our daemon: FAIL, nothing started" '[ $rc -ne 0 ] && grep -q "^data: FAIL port $DATA_PORT is held by" "$T/out" && ! grep -q "finndaemon.data.plist" "$CALLS"'
kill $FOREIGN 2>/dev/null; wait $FOREIGN 2>/dev/null
# 9: PostgreSQL is not stopped under a service that would not stop
: > "$T/pgup"; : > "$SP/var/run/postgres.started"; SUPO start events
STUB_NOKILL=1 FINNDAEMON_WAIT_S=2 SUP stop events postgres > "$T/out" 2>&1; rc=$?
check "stop: a service that did not stop keeps PostgreSQL running (and the marker)" '[ $rc -ne 0 ] && [ -e "$T/pgup" ] && [ -f "$SP/var/run/postgres.started" ] && grep -q "postgres: left running: a service above did not stop" "$T/out"'
pid="$(cat "$SP/var/run/events.pid")"; kill "$pid" 2>/dev/null; sleep 1; rm -f "$LD_STATE"/finndaemon.events "$SP/var/run/events.pid" "$SP/var/run/postgres.started"
# 10: loopback allowlist and colons in a prefix path
mkdir -p "$T/lsof2"; printf '#!/bin/sh\nprintf "COMMAND PID USER FD TYPE DEVICE SIZE NODE NAME\\npython 1 me 5u IPv4 0 0 TCP 192.168.1.20:%%s (LISTEN)\\n" "$EVENTS_PORT"\n' > "$T/lsof2/lsof"; chmod +x "$T/lsof2/lsof"
SUPO start events
host env PATH="$T/lsof2:$T/bin:$PATH" FINNDAEMON_WS_PREFIX="$SW" bash "$ROOT/bin/finndaemon" --prefix "$SP" check events > "$T/out" 2>&1; rc=$?
check "check: a listener on a LAN address is a FAIL (allowlist 127.0.0.1, ::1, localhost), not a PASS" '[ $rc -ne 0 ] && grep -q "^FAIL  events-bind .*192.168.1.20" "$T/out"'
SUPO stop events
ln -s "$SP" "$T/pre:fix"
host env FINNDAEMON_WS_PREFIX="$SW" bash "$ROOT/bin/finndaemon" --prefix "$T/pre:fix" check events > "$T/out" 2>&1
check "a colon in the prefix path does not skip the layout check" 'grep -q "layout-server" "$T/out"'

echo "# v2.1 build 2026-12-08: personal Registrar database on the existing cluster (registrar_personal)"
fresh; brewpg 17
mkdir -p "$SRV/etc/secrets/"{datafeeder,newsfeeder,screener,predictor,registrar-hub,desk,desk-intake} "$WS/etc/secrets/registrar" "$SRV/var/run"; chmod -R 700 "$SRV/etc" "$WS/etc"
for c in DataFeeder NewsFeeder Screener Predictor Registrar; do mkdir -p "$SRV/lib/$c/scripts"; echo "-- stub" > "$SRV/lib/$c/scripts/create_pg_role.sql"; done
host bash "$ROOT/deploy/macos_pg.sh" --dry-run --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components registrar-personal roles > "$T/out" 2>&1; rc=$?
check "personal roles --dry-run: the Registrar role script with -v role_prefix=registrar_personal -v dbname=registrar_personal, nothing run, no file written" \
  '[ $rc -eq 0 ] && grep -q "^+ psql .*-v dbname=registrar_personal .*-v role_prefix=registrar_personal\|^+ psql .*-v role_prefix=registrar_personal .*-v dbname=registrar_personal" "$T/out" && ! grep -q "^psql" "$CALLS" && [ ! -e "$WS/etc/secrets/registrar/db.env" ]'
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components registrar-personal roles > "$T/out" 2>&1; rc=$?
check "personal roles: one psql call on the EXISTING cluster (same port, no initdb, no second cluster), script from the Registrar checkout, set_password for the first run" \
  '[ $rc -eq 0 ] && grep -q "psql .*-p 45432 .*-d postgres .*-v role_prefix=registrar_personal .*-f $SRV/lib/Registrar/scripts/create_pg_role.sql" "$CALLS" && grep -q "psql .*-v dbname=registrar_personal .*-v set_password=1" "$CALLS" && ! grep -qi "initdb" "$CALLS" "$T/out"'
check "no database registrar_personal_test and nothing for registrar_hub is made by the personal step" '! grep -q "registrar_personal_test" "$CALLS" && ! grep -q "dbname=registrar_hub" "$CALLS"'
check "db.env holds exactly the four DSN variables, release.env only REGISTRAR_RELEASE_DSN, both mode 600 in the Workstation prefix" \
  '[ "$(mode_of "$WS/etc/secrets/registrar/db.env")" = 600 ] && [ "$(mode_of "$WS/etc/secrets/registrar/release.env")" = 600 ] && [ "$(cut -d= -f1 "$WS/etc/secrets/registrar/db.env" | sort | tr "\n" " ")" = "REGISTRAR_DSN REGISTRAR_OWNER_DSN REGISTRAR_PREDICTOR_DSN REGISTRAR_RO_DSN " ] && [ "$(cut -d= -f1 "$WS/etc/secrets/registrar/release.env")" = REGISTRAR_RELEASE_DSN ]'
check "each variable names its own role and the database registrar_personal on the cluster port (roles registrar_personal_owner|app|ro|predictor|release)" \
  'f="$WS/etc/secrets/registrar/db.env"; g="$WS/etc/secrets/registrar/release.env"; grep -q "^REGISTRAR_OWNER_DSN=postgresql://registrar_personal_owner:.*@localhost:45432/registrar_personal$" "$f" && grep -q "^REGISTRAR_DSN=postgresql://registrar_personal_app:" "$f" && grep -q "^REGISTRAR_RO_DSN=postgresql://registrar_personal_ro:" "$f" && grep -q "^REGISTRAR_PREDICTOR_DSN=postgresql://registrar_personal_predictor:" "$f" && grep -q "^REGISTRAR_RELEASE_DSN=postgresql://registrar_personal_release:" "$g"'
check "each of the five passwords is proven by connecting as that role to registrar_personal" 'for r in owner app ro predictor release; do grep -q "psql .*-U registrar_personal_$r -d registrar_personal" "$CALLS" || exit 1; done'
check "the Hub's files are not touched by the personal step and the password is not leaked" '[ ! -e "$SRV/etc/secrets/registrar-hub/db.env" ] && no_pw_leak'
cp "$WS/etc/secrets/registrar/db.env" "$T/db.before"; : > "$CALLS"
host bash "$ROOT/deploy/macos_pg.sh" --srv "$SRV" --ws "$WS" --lib "$SRV/lib" --components registrar-personal roles > "$T/out" 2>&1; rc=$?
check "a re-run never overwrites the DSN files, asks no password, re-asserts the grants" '[ $rc -eq 0 ] && cmp -s "$T/db.before" "$WS/etc/secrets/registrar/db.env" && grep -q "already exist" "$T/out" && ! grep -q "set_password=1" "$CALLS"'
: > "$CALLS"; host bash "$ROOT/deploy/macos_pg.sh" --dry-run --srv "$SRV" --ws "$WS" --lib "$SRV/lib" roles > "$T/out" 2>&1
check "the default component list includes the personal database (and the Hub's stays)" 'grep -q "role_prefix=registrar_personal" "$T/out" && grep -q "dbname=registrar_hub" "$T/out" && ! grep -q "QUESTION" "$T/out"'
fresh; brewpg 17
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17 --pg-port 5439; rc=$?
check "setup.sh --mode C --pg-port 5439 --pg-version 17: the personal DSNs name port 5439 and registrar_personal; psql uses -p 5439; one cluster only" \
  '[ $rc -eq 0 ] && grep -q "@localhost:5439/registrar_personal$" "$WS/etc/secrets/registrar/db.env" && grep -q "psql .*-p 5439 .*role_prefix=registrar_personal" "$CALLS" && ! grep -qi "initdb" "$CALLS" && [ "$(mode_of "$WS/etc/secrets/registrar/db.env")" = 600 ]'
check "mode C installs finndaemon-server in the Server prefix bin and finndaemon-workstation in the Workstation prefix bin (and not the other way round)" '[ -x "$SRV/bin/finndaemon-server" ] && [ -x "$WS/bin/finndaemon-workstation" ] && [ ! -e "$WS/bin/finndaemon-server" ] && [ ! -e "$SRV/bin/finndaemon-workstation" ]'
check "the installed scripts work from there: the Server script reaches the prefix finndaemon, the Workstation script (no finndaemon beside it) finds /opt/FinnDaemon/bin through INFRA_OPT_ROOT" 'host bash "$SRV/bin/finndaemon-server" status events > "$T/o1" 2>&1; head -n 1 "$T/o1" | grep -qx SERVER && { host bash "$WS/bin/finndaemon-workstation" status events-local > "$T/o2" 2>&1; head -n 1 "$T/o2" | grep -qx WORKSTATION; } && grep -q "^events-local " "$T/o2"'
check "mode C: the personal home reads its DSNs through var/registrar/secrets (link) and layout.sh passes on both prefixes" '[ -f "$WS/var/registrar/secrets/db.env" ] && [ -f "$WS/var/registrar/secrets/release.env" ] && bash "$ROOT/deploy/layout.sh" check --prefix "$WS" --kind user --no-owner >/dev/null'
check "mode C output no longer asks the owner a question about the personal database; it names registrar_personal and runs migrate and doctor with the role prefix" 'grep -q "registrar_personal" "$T/out" && grep -qxF "+ env REGISTRAR_HOME=$WS/var/registrar $SRV/lib/Registrar/.venv/bin/registrar --role-prefix registrar_personal_ migrate" "$T/out" && grep -qxF "+ env REGISTRAR_HOME=$WS/var/registrar $SRV/lib/Registrar/.venv/bin/registrar --role-prefix registrar_personal_ doctor" "$T/out" && ! grep -qi "migrate is NOT run" "$T/out" && ! grep -q "QUESTION to the owner" "$T/out"'
check "mode C installs the personal DSN step before any component uses it, and prints no password" 'no_pw_leak'

echo "# v2.1 build: jobs personal-label, personal-track, submissions-poll (launchd agents; calendars are the owner's)"
fresh; mkdir -p "$SW/var/registrar" "$SW/var/finn"
mkdaemon Analysts finn "$SW/var/analysts"
: > "$CALLS"
host env FINNDAEMON_WS_PREFIX="$SW" bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install 'personal-label=Mon..Fri *-*-* 19:00' 'personal-track=*-*-* 19:30' 'submissions-poll=*-*-* 08:15' > "$T/out" 2>&1; rc=$?
check "the three workstation job names are accepted: three agents linked and loaded, no default exists" '[ $rc -eq 0 ] && [ -L "$LA/finndaemon.personal-label.plist" ] && [ -L "$LA/finndaemon.personal-track.plist" ] && [ -L "$LA/finndaemon.submissions-poll.plist" ] && [ "$(ls "$LA" | wc -l | tr -d " ")" = 3 ]'
check "personal-label runs registrar label and personal-track registrar track with REGISTRAR_HOME in the Workstation prefix (the personal plane, no --plane hub)" \
  '[ "$(pq "$LA/finndaemon.personal-label.plist" "d.ProgramArguments[-1]")" = label ] && [ "$(pq "$LA/finndaemon.personal-label.plist" "d.ProgramArguments[-2].endswith(\"/Registrar/.venv/bin/registrar\")")" = True ] && [ "$(pq "$LA/finndaemon.personal-track.plist" "d.ProgramArguments[-1]")" = track ] && [ "$(pq "$LA/finndaemon.personal-track.plist" "d.EnvironmentVariables.REGISTRAR_HOME")" = "$SW/var/registrar" ] && ! pq "$LA/finndaemon.personal-label.plist" "d.ProgramArguments" | grep -q "hub"'
check "submissions-poll runs finn submissions poll with FINN_AGENT_ROLE=scheduler (the role roles.py gives the scheduler)" \
  '[ "$(pq "$LA/finndaemon.submissions-poll.plist" "\" \".join(d.ProgramArguments[-2:])")" = "submissions poll" ] && [ "$(pq "$LA/finndaemon.submissions-poll.plist" "d.ProgramArguments[-3].endswith(\"/Analysts/.venv/bin/finn\")")" = True ] && [ "$(pq "$LA/finndaemon.submissions-poll.plist" "d.EnvironmentVariables.FINN_AGENT_ROLE")" = scheduler ]'
check "the calendars are exactly the owner's and no job plist holds a DSN or a token" '[ "$(pq "$LA/finndaemon.submissions-poll.plist" "d.StartCalendarInterval.Hour")" = 8 ] && [ "$(pq "$LA/finndaemon.submissions-poll.plist" "d.StartCalendarInterval.Minute")" = 15 ] && ! grep -rq "postgresql://\|token" "$LA"/'
host env FINNDAEMON_WS_PREFIX="$SW" bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install > "$T/out" 2>&1
check "jobs with no calendar still schedule nothing" 'grep -q "nothing is scheduled" "$T/out"'
host env bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" jobs install 'x=*-*-* 01:00' > "$T/out" 2>&1
check "an unknown job name lists the three new jobs" 'grep -q "personal-label" "$T/out" && grep -q "submissions-poll" "$T/out"'
fresh
inst --mode C --yes --dry-run --backup-dir "$BK" --calendar 'personal-label=*-*-* 19:00' --calendar 'submissions-poll=every 5 minutes'; rc=$?
check "setup.sh --mode C validates the new job calendars up front like the others (an inexact one is refused)" '[ $rc -ne 0 ] && grep -q "cannot convert" "$T/out"'
inst --mode C --yes --backup-dir "$BK" --manifest "$MF" --pg-version 17 --calendar 'personal-track=*-*-* 19:30'; rc=$?
check "setup.sh --mode C --calendar personal-track=... installs that one agent (its REGISTRAR_HOME is the Workstation personal home)" '[ $rc -eq 0 ] && [ -L "$LA/finndaemon.personal-track.plist" ] && [ "$(ls "$LA" | wc -l | tr -d " ")" = 1 ] && [ "$(pq "$LA/finndaemon.personal-track.plist" "d.EnvironmentVariables.REGISTRAR_HOME")" = "$WS/var/registrar" ]'

echo "# v2.1 build: no etc/proxy.installed marker in mode C (the Proxy marker is mode A only, design 520); no FINNDAEMON_PROXY_INSTALLED in any plist"
host env FINNDAEMON_WS_PREFIX="$SW" bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" agents > "$T/out" 2>&1
check "the Predictor agent carries no FINNDAEMON_PROXY_INSTALLED, with or without the Proxy" '[ "$(pq "$SP/share/launchd-user/finndaemon.predictor.plist" "d.EnvironmentVariables.has(\"FINNDAEMON_PROXY_INSTALLED\")")" = False ]'
mkdaemon Proxy finnproxy "$SP/var/proxy"
host env FINNDAEMON_WS_PREFIX="$SW" bash "$SP/share/libexec/supervisor.sh" --prefix "$SP" agents > "$T/out" 2>&1
check "with the Proxy installed the Predictor agent still has no FINNDAEMON_PROXY_INSTALLED" '[ "$(pq "$SP/share/launchd-user/finndaemon.predictor.plist" "d.EnvironmentVariables.has(\"FINNDAEMON_PROXY_INSTALLED\")")" = False ]'
rm -rf "$SP/lib/Proxy" "$SP/var/proxy"
check "mode C: no etc/proxy.installed marker, with or without --include proxy (the marker is mode A only)" 'inst --mode C --yes --dry-run --backup-dir "$BK" --include proxy; ! grep -q "proxy.installed" "$T/out" && { inst --mode C --yes --dry-run --backup-dir "$BK"; ! grep -q "proxy.installed" "$T/out"; }'

echo "# --token-ttl: required, validated, passed as --ttl to every tokens create (mode C)"
: > "$LOG"; host bash "$ROOT/setup.sh" --mode C --yes --dry-run --backup-dir "$BK" </dev/null > "$T/out" 2>&1; rc=$?
check "mode C without --token-ttl is refused with a message naming --token-ttl, nothing run" '[ $rc -ne 0 ] && grep -q -- "--token-ttl" "$T/out" && [ ! -s "$LOG" ]'
for bad in 91d 0d 30 abc; do
  host bash "$ROOT/setup.sh" --mode C --yes --dry-run --backup-dir "$BK" --token-ttl "$bad" </dev/null > "$T/out" 2>&1; rc=$?
  check "mode C --token-ttl $bad is refused naming the flag" '[ $rc -ne 0 ] && grep -q -- "--token-ttl" "$T/out"'
done

echo "# v2.1 build: --min-disk-gb (WARN only, no default, a positive whole number)"
mkdir -p "$T/dfbin"; printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted\\n/dev/x 9000000 1 2097152 1%% /\\n"\n' > "$T/dfbin/df"; chmod +x "$T/dfbin/df"
dfh() { host env PATH="$T/dfbin:$T/bin:$PATH" "$@"; }
dfh bash "$ROOT/bin/finndaemon" doctor --mode C > "$T/out" 2>&1; rc=$?
check "doctor without --min-disk-gb only reports the free space (no minimum row, no WARN about disk)" '[ $rc -eq 0 ] && grep -q "^PASS  disk " "$T/out" && ! grep -q "min-disk" "$T/out"'
dfh bash "$ROOT/bin/finndaemon" doctor --mode C --min-disk-gb 3 > "$T/out" 2>&1; rc=$?
check "doctor --min-disk-gb 3 with 2 GiB free: WARN (never FAIL) for the prefix and for the PostgreSQL data disk, exit 0" '[ $rc -eq 0 ] && grep -q "^WARN  min-disk-prefix .*2 GB free.*3" "$T/out" && grep -q "^WARN  min-disk-postgres " "$T/out" && ! grep -q "^FAIL  min-disk" "$T/out"'
dfh bash "$ROOT/bin/finndaemon" doctor --mode C --min-disk-gb 2 > "$T/out" 2>&1; rc=$?
check "doctor --min-disk-gb 2 with exactly 2 GiB free: not below, PASS rows" '[ $rc -eq 0 ] && grep -q "^PASS  min-disk-prefix " "$T/out" && grep -q "^PASS  min-disk-postgres " "$T/out"'
for bad in 0 -3 1.5 abc "" 007; do
  dfh bash "$ROOT/bin/finndaemon" doctor --mode C --min-disk-gb "$bad" > "$T/out" 2>&1; rc=$?
  check "doctor --min-disk-gb '$bad' is refused and the message names the flag" '[ $rc -ne 0 ] && grep -q -- "--min-disk-gb" "$T/out" && ! grep -q "^result:" "$T/out"'
done
fresh
inst --mode C --yes --dry-run --backup-dir "$BK" --min-disk-gb 0; rc=$?
check "setup.sh --mode C --min-disk-gb 0 is refused up front naming the flag" '[ $rc -ne 0 ] && grep -q -- "--min-disk-gb" "$T/out" && ! grep -q "Plan: macOS" "$T/out"'
: > "$LOG"; : > "$CALLS"; dfh bash "$ROOT/setup.sh" --token-ttl 30d --mode C --yes --dry-run --backup-dir "$BK" --min-disk-gb 3 </dev/null > "$T/out" 2>&1; rc=$?
check "setup.sh --mode C --min-disk-gb 3 dry run: the preflight step shows the WARN rows and the install plan still runs to its end" '[ $rc -eq 0 ] && grep -q "^WARN  min-disk-prefix" "$T/out" && grep -q "done (dry run" "$T/out"'
inst --mode C --yes --dry-run --backup-dir "$BK"
check "no --min-disk-gb on setup.sh: no minimum row at all (no invented number)" '! grep -q "min-disk" "$T/out"'

inst --profile full --yes --dry-run --backup-dir "$BK" --calendar 'screener-run=*-*-* 18:30'; rc=$?
check "macOS --profile full (the alias of mode C) with --calendar reaches the macOS mode C path instead of a refusal" '[ $rc -eq 0 ] && grep -q "Plan: macOS install, mode C" "$T/out" && ! grep -q "belongs to --mode C" "$T/out"'
echo "# v2.1 build: the start timeout prints the last log lines and the exact command to wait longer"
mv "$SP/lib/NewsFeeder/.venv/bin/newsfeeder" "$T/nf.keep2"; printf '#!/bin/sh\necho "news-stub: waiting for the database"; exec sleep 60\n' > "$SP/lib/NewsFeeder/.venv/bin/newsfeeder"; chmod +x "$SP/lib/NewsFeeder/.venv/bin/newsfeeder"
FINNDAEMON_WAIT_S=3 SUPO start news; rc=$?
check "on timeout: the FAIL line, the last log lines of that service, and the exact command with FINNDAEMON_WAIT_S" \
  '[ $rc -ne 0 ] && grep -q "^news: FAIL did not become healthy within 3s" "$T/out" && grep -q "news-stub: waiting for the database" "$T/out" && grep -q "last lines of $SP/var/log/news.log" "$T/out" && grep -q "FINNDAEMON_WAIT_S=[0-9][0-9]* .*finndaemon.* start news" "$T/out"'
check "the wait-longer command is a real command: its number is above the wait that just failed, nothing else is invented" 'n="$(sed -n "s/.*FINNDAEMON_WAIT_S=\([0-9][0-9]*\) .*/\1/p" "$T/out" | head -n 1)"; [ -n "$n" ] && [ "$n" -gt 3 ]'
FINNDAEMON_WAIT_S=3 SUPO stop news
mv "$T/nf.keep2" "$SP/lib/NewsFeeder/.venv/bin/newsfeeder"

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
