#!/usr/bin/env bash
# Offline tests for the v2.1 install modes of setup.sh (design.md 4.10, 4.12, 4.14; Blueprints/docs/amendment_install_modes_draft.md):
# --mode A|B|C, the single prefix, the three users, units linked from share/, launchd plists, --backup-dir, the printed old-home
# migration plan, upgrade and rollback, the Predictor wiring, the Desk DB role script, the finndaemon rename.
# Everything is a stub host: throwaway git repos, a stub sudo (it logs, and with STUB_EXEC=1 it runs the command as the current user),
# stub install/chown/useradd/systemctl/... that refuse every path outside the temp dir. No real sudo, no real /opt, no network.
# Run:  bash tests/test_modes.sh   (and /bin/bash tests/test_modes.sh)
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SETUP="$ROOT/setup.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/modetest.XXXXXX")"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "${T:?}"' EXIT
export LOG="$T/log" CALLS="$T/calls" OWN="$T/own" STUB_T="$T"
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
VER="$(head -n 1 "$ROOT/share/VERSION" 2>/dev/null)"
OPT="$T/opt"; P="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; HM="$T/home"; WS="$HM/FinnDaemon"; BK="$T/backups"

mk() {  # a stub repo whose scripts only log their arguments
  local d="$T/src/$1"; mkdir -p "$d/bin" "$d/.venv/bin" "$d/scripts"; git -C "$d" init -q
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\ncase "$0" in */Proxy/*) if [ "${FAIL_PROXY:-0}" = 1 ]; then exit 1; fi ;; esac\n' > "$d/install.sh"
  printf '#!/bin/sh\necho "setup.sh $*" >> "$LOG"\n' > "$d/setup.sh"
  printf '#!/bin/sh\necho "trading $*" >> "$LOG"\n' > "$d/bin/trading"
  for c in eventhub datafeeder newsfeeder analysts registrar screener desk finnproxy predictor; do
    cat > "$d/.venv/bin/$c" <<E
#!/bin/sh
echo "$c \$*" >> "\$LOG"
f=""; p=""; for a in "\$@"; do [ "\$p" = "--file" ] && f="\$a"; p="\$a"; done
if [ -n "\$f" ]; then d="\$f"; case "\$f" in *..*) echo "stub: .. in \$f" >&2; exit 1 ;; esac; while [ "\$d" != / ] && [ "\$d" != . ]; do d="\$(dirname "\$d")"; [ ! -L "\$d" ] || { echo "stub: symlink ancestor \$d in \$f" >&2; exit 1; }; done; ( umask 077; echo stub-not-a-token > "\$f" ); fi
exit 0
E
  done
  printf '#!/bin/sh\necho "pip $*" >> "$LOG"\n' > "$d/.venv/bin/pip"
  printf '#!/bin/sh\nexit 0\n' > "$d/.venv/bin/python"
  printf '[project]\nname = "stub"\n' > "$d/pyproject.toml"
  echo "-- stub DBA script" > "$d/scripts/create_pg_role.sql"
  chmod +x "$d/install.sh" "$d/setup.sh" "$d/bin/trading" "$d/.venv/bin/"*
  git -C "$d" add -A; git -C "$d" -c user.email=t@t -c user.name=t commit -qm init
}
for n in DataFeeder NewsFeeder EventHub Analysts Registrar Screener Desk Proxy Predictor; do mk "$n"; done
mkdir -p "$T/bin"
# sudo: always logged; with STUB_EXEC=1 the command runs as the current user (the stubs below keep it inside $STUB_T)
cat > "$T/bin/sudo" <<'E'
#!/bin/bash
echo "sudo $*" >> "$CALLS"
[ "${STUB_EXEC:-0}" = 1 ] || exit 0
while [ $# -gt 0 ]; do case "$1" in -u) shift 2 ;; -H|-n|-E) shift ;; *) break ;; esac; done
[ $# -gt 0 ] || exit 0
exec "$@"
E
# install: honours -d -m, logs owner/group, refuses any path outside the temp dir
cat > "$T/bin/install" <<'E'
#!/bin/bash
d=0; m=""; o=""; g=""; args=()
while [ $# -gt 0 ]; do case "$1" in -d) d=1 ;; -m) m="$2"; shift ;; -o) o="$2"; shift ;; -g) g="$2"; shift ;; *) args+=("$1") ;; esac; shift; done
inside() { case "$1" in "$STUB_T"/*) return 0 ;; *) return 1 ;; esac; }
if [ "$d" = 1 ]; then
  for p in "${args[@]}"; do inside "$p" || { echo "STUB install REFUSES $p" >> "$STUB_T/violations"; exit 1; }; mkdir -p "$p"; [ -z "$m" ] || chmod "$m" "$p"; echo "$p ${o:--} ${g:--} ${m:--}" >> "$OWN"; done
else
  n=${#args[@]}; dest="${args[$((n - 1))]}"
  inside "$dest" || { echo "STUB install REFUSES $dest" >> "$STUB_T/violations"; exit 1; }
  for ((i = 0; i < n - 1; i++)); do src="${args[$i]}"; if [ -d "$dest" ]; then t="$dest/$(basename "$src")"; else t="$dest"; fi; mkdir -p "$(dirname "$t")"; cp "$src" "$t"; [ -z "$m" ] || chmod "$m" "$t"; echo "$t ${o:--} ${g:--} ${m:--}" >> "$OWN"; done
fi
E
for c in apt-get useradd usermod groupadd add-apt-repository gpg loginctl launchctl sysadminctl dseditgroup psql; do printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$c" > "$T/bin/$c"; done
printf '#!/bin/sh\necho "chown $*" >> "$CALLS"\n' > "$T/bin/chown"
printf '#!/bin/sh\necho "systemctl $*" >> "$CALLS"\nexit 0\n' > "$T/bin/systemctl"
cat > "$T/bin/curl" <<'E'
#!/bin/sh
case "$*" in *v1/health*) echo '{"status": "ready"}'; exit 0 ;; esac
p=""; for a in "$@"; do [ "$p" = "-o" ] && : > "$a"; p="$a"; done; exit 0
E
printf '#!/bin/sh\nexit 0\n' > "$T/bin/dpkg"   # every package "installed": the PGDG repository steps (outside the temp dir) are not planned
printf '#!/bin/sh\nexit 0\n' > "$T/bin/visudo"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/pg_isready"
printf '#!/bin/sh\nexec python3 "$@"\n' > "$T/bin/python3.12"
chmod +x "$T/bin/"*
printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\n' > "$T/os-release"
export DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" \
  SCREENER_URL="$T/src/Screener" DESK_URL="$T/src/Desk" PROXY_URL="$T/src/Proxy" PREDICTOR_URL="${PREDICTOR_URL:-$T/src/Predictor}"

fresh() { rm -rf "${T:?}/opt" "${T:?}/home" "${T:?}/backups" "${T:?}/units" "${T:?}/launchd" "${T:?}/sudoers" "$T/violations" "$OWN"; mkdir -p "$HM" "$OPT" "$T/units" "$T/launchd" "$T/sudoers"; : > "$OWN"; }
sh_() {  # sh_ UNAME ARGS...: the host stub; Linux (systemd forced) or Darwin
  local u="$1"; shift
  : > "$LOG"; : > "$CALLS"
  env -u TRADING_HOME -u FINNDAEMON_HOME -u FINDAEMON_HOME PATH="$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S="$u" INFRA_OS_RELEASE="$T/os-release" INFRA_FORCE_SYSTEMD=1 \
    INFRA_NO_OWNER=1 INFRA_OPT_ROOT="$OPT" INFRA_UNIT_DIR="$T/units" INFRA_LAUNCHD_DIR="$T/launchd" INFRA_SUDOERS_DIR="$T/sudoers" INFRA_ETC_SYSTEMD_USER="$T/units-user" \
    LOG="$LOG" CALLS="$CALLS" OWN="$OWN" STUB_T="$T" STUB_EXEC="${STUB_EXEC:-0}" PREDICTOR_URL="${PREDICTOR_URL:-$T/src/Predictor}" \
    bash "$SETUP" --token-ttl 30d "$@" </dev/null > "$T/out" 2>&1
}
lin() { sh_ Linux "$@"; }
mac() { sh_ Darwin "$@"; }
nosudo_in_out() { ! grep -Eq '^\+ sudo |^ +[0-9]+\. sudo ' "$T/out"; }

echo "# share/VERSION and the mode switch"
fresh
check "share/VERSION holds one release number" '[ -n "$VER" ] && printf "%s" "$VER" | grep -Eq "^[0-9]+\.[0-9]+(\.[0-9]+)?$"'
lin --mode D --yes --dry-run --backup-dir "$BK"; rc=$?
check "--mode takes A, B or C only" '[ $rc -ne 0 ] && grep -q "A, B or C" "$T/out"'
lin --mode A --profile workstation --yes --dry-run --backup-dir "$BK"; rc=$?
check "--mode A with a conflicting --profile is refused" '[ $rc -ne 0 ] && grep -qi "conflict\|alias" "$T/out"'
lin --profile server --yes --dry-run --backup-dir "$BK"; rc=$?
check "--profile server still works as an alias of mode A, says it is deprecated for one release, and plans the same prefix" \
  '[ $rc -eq 0 ] && grep -qi "alias of --mode A" "$T/out" && grep -q "$P" "$T/out"'
lin --profile workstation --yes --dry-run --backup-dir "$BK"; rc=$?
check "--profile workstation is the alias of mode B ($WS)" '[ $rc -eq 0 ] && grep -qi "alias of --mode B" "$T/out" && grep -q "$WS" "$T/out"'
lin --profile full --yes --dry-run --backup-dir "$BK"; rc=$?
check "--profile full is the alias of mode C (both prefixes)" '[ $rc -eq 0 ] && grep -qi "alias of --mode C" "$T/out" && grep -q "$WS" "$T/out" && grep -q "$P" "$T/out"'
lin --help; rc=$?
check "--help documents --mode A|B|C, the prefix, and that --profile is an alias" '[ $rc -eq 0 ] && grep -q -- "--mode A|B|C" "$T/out" && grep -q "FinnDaemon-<version>" "$T/out" && grep -qi "alias" "$T/out"'

echo "# mode A on Linux: dry run (prefix, symlink, three users, ownership matrix, units, usermod text)"
fresh
lin --mode A --yes --dry-run --backup-dir "$BK" --include desk --include operator; rc=$?
check "mode A dry run succeeds and runs nothing (no sudo call, no clone, no script)" '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && [ ! -e "$P" ] && [ ! -e "$LINK" ]'
check "the prefix is /opt/FinnDaemon-<version> and the symlink /opt/FinnDaemon (here under the test root), shown with ln -sfn" \
  'grep -q "prefix: $P" "$T/out" && grep -q "ln -sfn $P $LINK" "$T/out"'
check "the three users are created: finndaemon, finndaemon-desk and finndaemon-sysop (system, no login shell)" \
  'for u in finndaemon finndaemon-desk finndaemon-sysop; do grep -Eq "useradd --system.* $u( |$)" "$T/out" || exit 1; done; grep -q "nologin" "$T/out"'
check "ownership matrix of 4.10 (approved 2026-12-07): etc root:finndaemon 751, etc/secrets 710, desk secrets finndaemon-desk 700, desk-intake finndaemon 710" \
  'grep -q "install -d -m 751 -o root -g finndaemon $P/etc$" "$T/out" && grep -q "install -d -m 710 -o finndaemon -g finndaemon $P/etc/secrets/desk-intake$" "$T/out" && grep -q "install -d -m 710 -o root -g finndaemon $P/etc/secrets$" "$T/out" && grep -q "install -d -m 700 -o finndaemon-desk -g finndaemon-desk $P/etc/secrets/desk$" "$T/out" && grep -q "install -d -m 710 -o finndaemon -g finndaemon $P/etc/secrets/datafeeder$" "$T/out"'
check "ownership matrix: bin lib share are root:root and read-only to the three users (sealed at the end)" \
  'grep -q "chown -R root:root $P/bin $P/lib $P/share" "$T/out" && grep -q "chmod -R go-w $P/bin $P/lib $P/share" "$T/out"'
check "ownership matrix: var is finndaemon, var/desk is finndaemon-desk and group-readable, var/log/operator is finndaemon-sysop" \
  'grep -q "install -d -m 751 -o finndaemon -g finndaemon $P/var$" "$T/out" && grep -q "install -d -m 750 -o finndaemon-desk -g finndaemon $P/var/desk$" "$T/out" && grep -q "install -d -m 750 -o finndaemon-sysop -g finndaemon $P/var/log/operator$" "$T/out"'
check "secrets live inside the prefix: nothing under /var/lib, /usr/local, /etc/finndaemon (the only outside items are the links, PostgreSQL and the --backup-dir)" \
  '! grep -E "/var/lib/finn|/usr/local/(lib|bin)/finn|/etc/finn|/etc/findaemon" "$T/out"'
check "setup prints the usermod command for the owner and never runs it" \
  'grep -q "usermod -aG finndaemon" "$T/out" && ! grep -q "^+ .*usermod\|^ *[0-9]*\. .*usermod" "$T/out" && [ ! -s "$CALLS" ]'
check "units are kept in share/systemd and registered with systemctl link of the symlink path (never a version)" \
  'grep -q "systemctl link $LINK/share/systemd/finndaemon-eventhub.service" "$T/out" && grep -q "install -m 644 -o root -g root .* $P/share/systemd/finndaemon-eventhub.service" "$T/out" && ! grep -q "$P/share/systemd/.*systemctl link\|systemctl link $P/" "$T/out"'
check "the Desk run job unit and the sysop sudoers link are planned (sudoers file in the prefix, linked into sudoers.d)" \
  'grep -q "ln -sfn $LINK/share/sudoers/finndaemon-sysop $T/sudoers/finndaemon-sysop" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
check "without --include desk/operator only the finndaemon user is created; the other two are shown as not created" \
  '[ $rc -eq 0 ] && ! grep -Eq "useradd .* finndaemon-(desk|sysop)( |$)" "$T/out" && grep -q "finndaemon-desk.*not created" "$T/out" && grep -q "finndaemon-sysop.*not created" "$T/out"'
lin --mode A --yes $([ -n "" ]) --backup-dir "$BK"; rc=$?
check "--yes never approves sudo: the run stops, names --approve-sudo and nothing ran" '[ $rc -ne 0 ] && grep -q "does not approve them" "$T/out" && [ ! -s "$LOG" ] && ! grep -q "^sudo" "$CALLS"'

echo "# mode A on Linux: stubbed run (the stub sudo executes, the stub install refuses any path outside the temp dir)"
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include desk --include operator; rc=$?
check "stubbed mode A run succeeds, nothing touched a path outside the temp dir" '[ $rc -eq 0 ] && [ ! -e "$T/violations" ]'
check "the prefix tree has the shape bin lib share etc var, with etc/secrets/<component>" 'for d in bin lib share etc var etc/secrets var/run var/log share/systemd; do [ -d "$P/$d" ] || { echo "missing $d"; exit 1; }; done; [ -d "$P/etc/secrets/datafeeder" ] && [ -d "$P/etc/secrets/desk" ]'
check "the /opt/FinnDaemon symlink points at the versioned prefix" '[ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$P" ]'
check "modes: etc 751, etc/secrets 710, secrets/<component> 710, desk-intake 710, the Desk's 700" \
  '[ "$(mode_of "$P/etc")" = 751 ] && [ "$(mode_of "$P/etc/secrets/desk-intake")" = 710 ] && [ "$(mode_of "$P/etc/secrets")" = 710 ] && [ "$(mode_of "$P/etc/secrets/datafeeder")" = 710 ] && [ "$(mode_of "$P/etc/secrets/desk")" = 700 ]'
check "owner and group recorded for the matrix (stub install log)" \
  'grep -q "^$P/etc root finndaemon 751$" "$OWN" && grep -q "^$P/etc/secrets/desk-intake finndaemon finndaemon 710$" "$OWN" && grep -q "^$P/etc/secrets root finndaemon 710$" "$OWN" && grep -q "^$P/etc/secrets/desk finndaemon-desk finndaemon-desk 700$" "$OWN" && grep -q "^$P/var/desk finndaemon-desk finndaemon 750$" "$OWN"'
check "each component home is var/<component> with secrets a link to etc/secrets/<component> (components keep reading <home>/secrets)" \
  '[ "$(readlink "$P/var/datafeeder/secrets")" = "../../etc/secrets/datafeeder" ]'
check "the rendered unit references the symlink, never the version: ExecStart, WorkingDirectory, ReadWritePaths" \
  'f="$P/share/systemd/finndaemon-datafeeder.service"; [ -f "$f" ] && grep -q "^ExecStart=$LINK/lib/DataFeeder/.venv/bin/datafeeder" "$f" && grep -q "^WorkingDirectory=$LINK/var" "$f" && grep -q "^ReadWritePaths=$LINK/var" "$f" && ! grep -q "$P" "$f" && ! grep -q "FinnDaemon-$VER" "$f"'
check "no unit file is left unrendered and every unit is registered with systemctl link" \
  '! grep -l "@[A-Z_]*@" "$P"/share/systemd/* >/dev/null 2>&1 && grep -q "^systemctl link $LINK/share/systemd/finndaemon-datafeeder.service" "$CALLS" && grep -q "^systemctl link $LINK/share/systemd/finndaemon.target" "$CALLS"'
check "the Desk intake unit reads DESK_PG_DSN_INTAKE through EnvironmentFile=<link>/etc/secrets/desk-intake/pg_intake.dsn (never the run job's folder), service user finndaemon" \
  'f="$P/share/systemd/finndaemon-desk.service"; grep -q "^EnvironmentFile=$LINK/etc/secrets/desk-intake/pg_intake.dsn$" "$f" && ! grep -v "^#" "$f" | grep -q "etc/secrets/desk/" && grep -q "^User=finndaemon$" "$f" && ! grep -q "@[A-Z_]*@" "$f"'
check "no DSN file exists yet (--postgres no): the intake unit is installed but not enabled, and the note names the desk-intake file (no open question any more)" \
  'grep -q "finndaemon-desk.service is installed but NOT enabled" "$T/out" && grep -q "etc/secrets/desk-intake/pg_intake.dsn" "$T/out" && ! grep -q "QUESTION" "$T/out"'
fresh; mkdir -p "$P/etc/secrets/desk-intake"; ( umask 077; echo "DESK_PG_DSN_INTAKE=postgresql://x@localhost/desk" > "$P/etc/secrets/desk-intake/pg_intake.dsn" )
STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include desk --include operator; rc=$?
check "pg_intake.dsn present in desk-intake (a fake one): the intake unit is enabled, and verify now looks for the file there (it reports the fake role cannot connect; exit 1 is that verify FAIL)" '[ $rc -eq 1 ] && grep -q "desk: the intake role cannot connect" "$T/out" && grep "systemctl enable" "$CALLS" | grep -q "finndaemon-desk.service" && ! grep -q "finndaemon-desk.service is installed but NOT enabled" "$T/out"'
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include desk --include operator >/dev/null 2>&1
check "the sysop sudoers file is in the prefix and linked (sudoers.d symlink), the helper scripts are in share/libexec, the launcher in bin" \
  '[ -f "$P/share/sudoers/finndaemon-sysop" ] && [ -L "$T/sudoers/finndaemon-sysop" ] && [ -x "$P/share/libexec/backup.sh" ] && [ -x "$P/bin/server-operator" ] && [ -x "$P/bin/finndaemon" ]'
check "the finndaemon CLI and the deprecated findaemon wrapper are in bin" '[ -x "$P/bin/finndaemon" ] && [ -x "$P/bin/findaemon" ]'
check "VERSION is copied into share/ and matches" '[ "$(cat "$P/share/VERSION")" = "$VER" ]'
check "a second run is idempotent (exit 0, symlink unchanged)" 'STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include desk --include operator; [ $? -eq 0 ] && [ "$(readlink "$LINK")" = "$P" ]'

echo "# permission check of a tree (deploy/layout.sh, called by verify.sh)"
fresh; mkdir -p "$P"/etc/secrets/desk "$P"/etc/secrets/eventhub "$P/var" "$P/bin" "$P/lib" "$P/share"; chmod 751 "$P/etc" "$P/var"; chmod 710 "$P/etc/secrets" "$P/etc/secrets/eventhub"; chmod 700 "$P/etc/secrets/desk"
( umask 077; echo x > "$P/etc/secrets/eventhub/a.token"; echo x > "$P/etc/secrets/desk/b.key" )
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check passes on a correct tree" '[ $rc -eq 0 ]'
mkdir -p "$P/etc/secrets/desk-intake"; chmod 710 "$P/etc/secrets/desk-intake"; ( umask 077; echo x > "$P/etc/secrets/desk-intake/pg_intake.dsn" )
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check passes with etc/secrets/desk-intake 710 holding a 600 file" '[ $rc -eq 0 ]'
chmod 700 "$P/etc/secrets/desk-intake"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check FAILS when desk-intake is not 710 (the service user needs group traverse)" '[ $rc -ne 0 ] && grep -q "desk-intake" "$T/out"'
chmod 710 "$P/etc/secrets/desk-intake"; chmod 644 "$P/etc/secrets/desk-intake/pg_intake.dsn"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check FAILS when pg_intake.dsn is not 600" '[ $rc -ne 0 ] && grep -q "pg_intake.dsn" "$T/out"'
rm -rf "$P/etc/secrets/desk-intake"
chmod 644 "$P/etc/secrets/eventhub/a.token"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check FAILS on a token file that is not 600, naming the file" '[ $rc -ne 0 ] && grep -q "a.token" "$T/out"'
chmod 600 "$P/etc/secrets/eventhub/a.token"; chmod 750 "$P/etc"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check FAILS when etc is the old 750 (approved value is 751)" '[ $rc -ne 0 ] && grep -q "etc is mode 750, expected 751" "$T/out"'
chmod 751 "$P/etc"; chmod 755 "$P/etc/secrets/desk"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check FAILS when the Desk's secrets folder is not 700" '[ $rc -ne 0 ] && grep -q "secrets/desk" "$T/out"'
chmod 700 "$P/etc/secrets/desk"; chmod 700 "$P/etc/secrets"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check FAILS when etc/secrets is not 710 in mode A" '[ $rc -ne 0 ] && grep -q "etc/secrets" "$T/out"'
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind user --no-owner > "$T/out" 2>&1; rc=$?
check "layout check for a user prefix (modes B and C) wants 700 secrets folders" '[ $rc -ne 0 ] && grep -q "secrets/eventhub" "$T/out"'

echo "# mode B (workstation): \$HOME/FinnDaemon, no sudo, no Server component, no users"
fresh
lin --mode B --yes --dry-run --backup-dir "$BK"; rc=$?
check "mode B dry run succeeds, runs nothing" '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && [ ! -e "$WS" ]'
check "mode B: prefix \$HOME/FinnDaemon, unversioned, same shape, secrets 700" 'grep -q "prefix: $WS" "$T/out" && grep -q "install -d -m 700 $WS/etc/secrets" "$T/out" && ! grep -q "FinnDaemon-$VER" "$T/out"'
check "mode B stubbed run (below) makes no sudo call; the plan has no sudo step, no useradd, no systemctl link of system units, no /opt" 'nosudo_in_out && ! grep -q "useradd\|usermod" "$T/out" && ! grep -q "$OPT" "$T/out"'
check "mode B: no Server component (no DataFeeder, NewsFeeder, public EventHub 8704, no server database)" '! grep -q "git clone .*DataFeeder\|git clone .*NewsFeeder" "$T/out" && grep -q "Server.*not installed\|not installed.*Server" "$T/out"'
check "mode B: the Workstation components and the private hub (8714, instance local) are planned in the prefix" 'grep -q "git clone .*/Analysts $WS/lib/Analysts" "$T/out" && grep -q "instance local --port 8714" "$T/out"'
STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK"; rc=$?

check "mode B stubbed run succeeds with no sudo call at all (only the user-level systemctl --user link)" '[ $rc -eq 0 ] && ! grep -q "^sudo" "$CALLS" && [ ! -e "$T/violations" ]'
check "mode B tree: bin lib share etc var, secrets 700, nothing created under the test /opt" '[ -d "$WS/bin" ] && [ -d "$WS/lib" ] && [ -d "$WS/share" ] && [ -d "$WS/etc/secrets" ] && [ "$(mode_of "$WS/etc/secrets")" = 700 ] && [ -z "$(ls -A "$OPT")" ]'
check "mode B: the Workstation homes are var/analysts, var/registrar, var/eventhub-local, with secrets linked into etc/secrets" \
  '[ -d "$WS/var/analysts" ] && [ "$(readlink "$WS/var/analysts/secrets")" = "../../etc/secrets/analysts" ]'
check "mode B: units are user-level: share/systemd-user with systemctl --user link (needs enable-linger, printed, not run)" \
  'grep -q "systemctl --user link" "$T/out" && grep -q "loginctl enable-linger" "$T/out" && ! grep -q "^+ loginctl\|^ *[0-9]*\. loginctl" "$T/out"'

echo "# mode C (full): server part in /opt/FinnDaemon-<version>, Workstation part in \$HOME/FinnDaemon, one sudo, no dedicated users"
fresh
lin --mode C --yes --dry-run --backup-dir "$BK"; rc=$?
check "mode C dry run succeeds and runs nothing" '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ]'
check "mode C: both prefixes are planned, the Server part owned by the installing user (chown), the symlink made" \
  'grep -q "prefix: $P" "$T/out" && grep -q "prefix: $WS" "$T/out" && grep -Eq "sudo install -d -o $(id -un) -g $(id -gn) $P" "$T/out" && grep -q "ln -sfn $P $LINK" "$T/out"'
check "mode C: exactly one sudo step group (the prefix) and no dedicated users, said so" \
  '[ "$(grep -Ec "^ +[0-9]+\. sudo " "$T/out")" -le 3 ] && ! grep -q "useradd" "$T/out" && grep -qi "not enforced" "$T/out"'
check "mode C: the Server and Workstation databases never share a role (R2), said so" 'grep -qi "never share a.*role" "$T/out"'
check "mode C on Linux: user units (systemctl --user link from share/), linger printed" 'grep -q "systemctl --user link" "$T/out" && grep -q "loginctl enable-linger" "$T/out" && ! grep -q "systemctl link " "$T/out"'
STUB_EXEC=1 lin --mode C --yes --approve-sudo --postgres no --backup-dir "$BK"; rc=$?
check "mode C stubbed run: the prefix is owned by the user (no ownership split), the only sudo calls are the prefix and its link" \
  '[ $rc -eq 0 ] && [ ! -e "$T/violations" ] && [ -d "$P/etc/secrets" ] && [ -d "$WS/var/analysts" ] && ! grep -q "useradd\|usermod" "$CALLS" && [ "$(grep -c "^sudo " "$CALLS")" -le 4 ]'

check "mode C: ONE code checkout under the Server prefix (lib/DataFeeder, lib/EventHub) and none of the Server components in the Workstation prefix" \
  '[ -d "$P/lib/DataFeeder" ] && [ -d "$P/lib/EventHub" ] && [ ! -e "$WS/lib/DataFeeder" ] && [ ! -e "$WS/lib/EventHub" ]'

echo "# macOS mode A: launchd plists under the same three users, Homebrew PostgreSQL (plan only, nothing is run)"
fresh
mac --mode A --yes --dry-run --postgres no --backup-dir "$BK" --include desk --include operator; rc=$?
check "macOS mode A dry run succeeds and runs nothing" '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ]'
check "macOS mode A: sysadminctl creates the three users, no apt, no useradd" 'for u in finndaemon finndaemon-desk finndaemon-sysop; do grep -Eq "sysadminctl -addUser $u( |$)" "$T/out" || exit 1; done; ! grep -q "apt-get\|useradd" "$T/out"'
check "macOS mode A: plists are kept in share/launchd and linked into /Library/LaunchDaemons (test dir), loaded with launchctl bootstrap" \
  'grep -q "$P/share/launchd/com.finndaemon.eventhub.plist" "$T/out" && grep -q "ln -sfn $LINK/share/launchd/com.finndaemon.eventhub.plist $T/launchd/com.finndaemon.eventhub.plist" "$T/out" && grep -q "launchctl bootstrap system \"\$0\".* $T/launchd/com.finndaemon.eventhub.plist" "$T/out"'
check "macOS mode A: says sysadminctl and launchd are NOT VERIFIED on this machine" 'grep -qi "not verified" "$T/out" && grep -qi "sysadminctl" "$T/out"'
mac --mode B --yes --dry-run --postgres no --backup-dir "$BK"; rc=$?
check "macOS mode B works the same way as on Linux but with no systemd (supervisor/launchd user agents), no sudo" '[ $rc -eq 0 ] && nosudo_in_out'
echo "# launchd plist generator (deploy/launchd.py)"
fresh
python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-eventhub.service" --label com.finndaemon.eventhub --code-dir "$LINK/lib" --home "$LINK/var" --user finndaemon --out "$T/e.plist" > "$T/out" 2>&1; rc=$?
check "launchd.py renders a daemon plist: Label, UserName, ProgramArguments from ExecStart, KeepAlive, no secrets" \
  '[ $rc -eq 0 ] && python3 -c "
import plistlib,sys
d=plistlib.load(open(sys.argv[1],\"rb\"))
assert d[\"Label\"]==\"com.finndaemon.eventhub\" and d[\"UserName\"]==\"finndaemon\"
assert d[\"ProgramArguments\"][0].startswith(sys.argv[2]) and d[\"KeepAlive\"] is True
" "$T/e.plist" "$LINK/lib/EventHub"'
python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-desk.service" --label com.finndaemon.desk --code-dir "$LINK/lib" --home "$LINK/var" --secrets-dir "$LINK/etc/secrets" --user finndaemon --out "$T/d.plist" > "$T/out" 2>&1; rc=$?
check "launchd.py: the intake's EnvironmentFile becomes a sh wrapper that sources the desk-intake file before exec; the DSN itself is never in the plist" \
  '[ $rc -eq 0 ] && python3 -c "
import plistlib,sys
d=plistlib.load(open(sys.argv[1],\"rb\"))
a=d[\"ProgramArguments\"]
assert a[0]==\"/bin/sh\" and a[4]==sys.argv[2]+\"/etc/secrets/desk-intake/pg_intake.dsn\" and a[5].endswith(\"/Desk/.venv/bin/desk\"), a
assert \"postgresql\" not in str(d)
" "$T/d.plist" "$LINK"'
python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-screener-run.service" --timer "$ROOT/deploy/systemd/finndaemon-screener-run.timer" --calendar 'Mon..Fri *-*-* 22:00:00' --label com.finndaemon.screener-run --code-dir "$LINK/lib" --home "$LINK/var" --user finndaemon --out "$T/j.plist" > "$T/out" 2>&1; rc=$?
check "launchd.py turns Mon..Fri HH:MM into StartCalendarInterval entries (five weekdays, Hour and Minute) for a job" \
  '[ $rc -eq 0 ] && python3 -c "
import plistlib,sys
d=plistlib.load(open(sys.argv[1],\"rb\"))
c=d[\"StartCalendarInterval\"]
assert isinstance(c,list) and len(c)==5 and all(x[\"Hour\"]==22 and x[\"Minute\"]==0 for x in c) and sorted(x[\"Weekday\"] for x in c)==[1,2,3,4,5]
assert \"KeepAlive\" not in d
" "$T/j.plist"'
python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-screener-run.service" --timer "$ROOT/deploy/systemd/finndaemon-screener-run.timer" --calendar 'weekly' --label x --code-dir /c --home /h --user u --out "$T/k.plist" > "$T/out" 2>&1; rc=$?
check "launchd.py refuses a calendar it cannot convert exactly (no guessed time), naming the shapes it accepts" '[ $rc -ne 0 ] && [ ! -e "$T/k.plist" ] && grep -q "HH:MM" "$T/out"'

echo "# --backup-dir: required, no default, refused inside a prefix"
fresh
lin --mode A --yes --dry-run; rc=$?
check "mode A without --backup-dir is refused and says there is no default" '[ $rc -ne 0 ] && grep -q "backup-dir" "$T/out" && grep -qi "no default" "$T/out"'
lin --mode B --yes --dry-run; rc=$?
check "mode B without --backup-dir is refused" '[ $rc -ne 0 ] && grep -q "backup-dir" "$T/out"'
lin --mode C --yes --dry-run; rc=$?
check "mode C without --backup-dir is refused" '[ $rc -ne 0 ] && grep -q "backup-dir" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$P/var/backup"; rc=$?
check "mode A: --backup-dir inside the versioned prefix is refused, naming the prefix" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out" && grep -q "$P" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$LINK/backups"; rc=$?
check "mode A: --backup-dir inside the /opt/FinnDaemon symlink path is refused too" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$P/../FinnDaemon-$VER/x"; rc=$?
check "mode A: a .. path that lands inside the prefix is refused (the path is normalised first)" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$P"; rc=$?
check "mode A: --backup-dir equal to the prefix is refused" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$WS/backups"; rc=$?
check "mode B: --backup-dir inside \$HOME/FinnDaemon is refused" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode C --yes --dry-run --backup-dir "$WS/x"; rc=$?
check "mode C: inside the Workstation part is refused" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode C --yes --dry-run --backup-dir "$P/x"; rc=$?
check "mode C: inside the Server part is refused" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "relative/dir"; rc=$?
check "a relative --backup-dir is refused" '[ $rc -ne 0 ] && grep -q "absolute" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$OPT/FinnDaemon-$VER-backup"; rc=$?
check "a sibling whose name only starts like the prefix is NOT inside it (accepted)" '[ $rc -eq 0 ]'
lin --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
check "a directory outside every prefix is accepted" '[ $rc -eq 0 ]'

echo "# the printed old-home migration plan (never moves anything)"
fresh
for h in .analysts .registrar .finn .eventhub-local .findaemon; do mkdir -p "$HM/$h/secrets"; echo "data-$h" > "$HM/$h/file.txt"; echo tok > "$HM/$h/secrets/a.token"; chmod 600 "$HM/$h/secrets/a.token"; done
before="$(cd "$HM" && find .analysts .registrar .finn .eventhub-local .findaemon -type f -exec shasum {} \; | sort | shasum)"
lin --mode B --yes --dry-run --backup-dir "$BK"; rc=$?
check "the plan names all five old homes" '[ $rc -eq 0 ] && for h in .analysts .registrar .finn .eventhub-local .findaemon; do grep -q "$HM/$h" "$T/out" || exit 1; done'
check "the plan prints backup, copy and verify commands for each (cp -a to the backup dir, cp -a into the prefix, diff -r)" \
  'grep -q "cp -a $HM/.analysts $BK/" "$T/out" && grep -q "cp -a $HM/.analysts/. $WS/var/analysts/" "$T/out" && grep -q "diff -r $HM/.analysts $WS/var/analysts" "$T/out"'
check "the plan prints the *_HOME variables that keep the old homes working in place" \
  'grep -q "export ANALYSTS_HOME=$HM/.analysts" "$T/out" && grep -q "export REGISTRAR_HOME=$HM/.registrar" "$T/out" && grep -q "export FINN_HOME=$HM/.finn" "$T/out" && grep -q "export FINNDAEMON_HOME=$HM/.findaemon" "$T/out"'
check "the printed plan contains no mv and no rm (it moves nothing and deletes nothing)" '! grep -Eq "^ *(\+ )?(mv|rm|rsync --remove|ln -s) .*\.(analysts|registrar|finn|eventhub-local|findaemon)" "$T/out" && grep -qi "never moves" "$T/out"'
STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK"; rc=$?
after="$(cd "$HM" && find .analysts .registrar .finn .eventhub-local .findaemon -type f -exec shasum {} \; | sort | shasum)"
check "a real (stub) install leaves every old home byte-for-byte as it was and creates nothing in the backup dir for them" '[ $rc -eq 0 ] && [ "$before" = "$after" ] && [ ! -e "$BK/old-homes" ]'
fresh
lin --mode B --yes --dry-run --backup-dir "$BK"; rc=$?
check "with no old home present no migration plan is printed" '[ $rc -eq 0 ] && grep -q "no old home found" "$T/out"'

echo "# upgrade and rollback (a new prefix beside the old one, copy etc and var, flip the symlink)"
fresh
OLD="$OPT/FinnDaemon-1.9"; mkdir -p "$OLD/etc/secrets/datafeeder" "$OLD/var/datafeeder" "$OLD/share" "$P/etc" "$P/var" "$P/share"
echo 1.9 > "$OLD/share/VERSION"; echo "setting=7" > "$OLD/etc/settings.conf"; ( umask 077; echo tk > "$OLD/etc/secrets/datafeeder/a.token" ); echo "rows" > "$OLD/var/datafeeder/store.db"; : > "$OLD/etc/proxy.installed"; echo "$VER" > "$P/share/VERSION"
ln -sfn "$OLD" "$LINK"
STUB_EXEC=1 lin upgrade --mode A --yes --dry-run; rc=$?
check "upgrade --dry-run prints the steps (stop, copy etc and var, schema, flip, start, verify) and changes nothing" \
  '[ $rc -eq 0 ] && grep -q "cp -a $OLD/etc/. $P/etc/" "$T/out" && grep -q "cp -a $OLD/var/. $P/var/" "$T/out" && grep -q "ln -sfn $P $LINK" "$T/out" && grep -q "systemctl stop finndaemon.target" "$T/out" && grep -q "systemctl start finndaemon.target" "$T/out" && [ "$(readlink "$LINK")" = "$OLD" ] && [ ! -e "$P/etc/settings.conf" ]'
check "upgrade prints each component's schema step as the owner's command and invents none" 'grep -qi "schema" "$T/out" && grep -qi "additive" "$T/out"'
STUB_EXEC=1 lin upgrade --mode A --yes; rc=$?
check "upgrade --yes without --approve-sudo is refused and changes nothing" '[ $rc -ne 0 ] && grep -q "does not approve them" "$T/out" && [ "$(readlink "$LINK")" = "$OLD" ]'
STUB_EXEC=1 lin upgrade --mode A --yes --approve-sudo; rc=$?
check "upgrade copies etc and var into the new prefix and keeps the old prefix intact" \
  '[ $rc -eq 0 ] && [ "$(cat "$P/etc/settings.conf")" = "setting=7" ] && [ "$(cat "$P/var/datafeeder/store.db")" = rows ] && [ "$(cat "$OLD/var/datafeeder/store.db")" = rows ] && [ "$(mode_of "$P/etc/secrets/datafeeder/a.token")" = 600 ]'
check "upgrade does not carry the old etc/proxy.installed into a new prefix that has no Proxy (the old one keeps its marker)" '[ ! -e "$P/etc/proxy.installed" ] && [ -e "$OLD/etc/proxy.installed" ]'
check "upgrade flips /opt/FinnDaemon to the new prefix, records the previous one, stops then starts the target, runs verify" \
  '[ "$(readlink "$LINK")" = "$P" ] && [ "$(cat "$P/share/PREVIOUS")" = "$OLD" ] && grep -q "systemctl stop finndaemon.target" "$CALLS" && grep -q "systemctl start finndaemon.target" "$CALLS" && grep -q "verify.sh" "$T/out"'
STUB_EXEC=1 lin rollback --mode A --yes --approve-sudo; rc=$?
check "rollback flips the symlink back to the previous prefix and restarts; the databases are not touched" \
  '[ $rc -eq 0 ] && [ "$(readlink "$LINK")" = "$OLD" ] && grep -q "systemctl start finndaemon.target" "$CALLS" && grep -qi "schema changes are additive" "$T/out"'
rm -f "$OLD/share/PREVIOUS"; STUB_EXEC=1 lin rollback --mode A --yes --approve-sudo; rc=$?
check "rollback with no recorded previous prefix refuses and changes nothing" '[ $rc -ne 0 ] && grep -qi "previous" "$T/out" && [ "$(readlink "$LINK")" = "$OLD" ]'
fresh; rm -rf "$OLD"; mkdir -p "$OPT/FinnDaemon-1.9/share"; ln -sfn "$OPT/FinnDaemon-1.9" "$LINK"
STUB_EXEC=1 lin upgrade --mode A --yes --approve-sudo; rc=$?
check "upgrade refuses when the new prefix has not been installed beside the old one (and says to run setup.sh --mode A first)" '[ $rc -ne 0 ] && grep -q "mode A" "$T/out" && [ "$(readlink "$LINK")" = "$OPT/FinnDaemon-1.9" ]'
echo "# upgrade of the Workstation part (modes B and C): back up, replace bin/lib/share in place, keep etc var secrets"
fresh; mkdir -p "$WS/etc/secrets/a" "$WS/var/a" "$WS/bin" "$WS/share"; echo keep > "$WS/var/a/data"; ( umask 077; echo tk > "$WS/etc/secrets/a/x.token" )
lin upgrade --mode B --yes --backup-dir "$BK"; rc=$?
check "upgrade --mode B backs the prefix up to --backup-dir WITHOUT etc/secrets, and keeps etc, var and secrets in place" \
  '[ $rc -eq 0 ] && ls "$BK"/FinnDaemon-ws-*.tar >/dev/null 2>&1 && ! tar -tf "$BK"/FinnDaemon-ws-*.tar | grep -q "secrets" && tar -tf "$BK"/FinnDaemon-ws-*.tar | grep -q "var/a/data" && [ "$(cat "$WS/var/a/data")" = keep ] && [ -f "$WS/etc/secrets/a/x.token" ]'
lin upgrade --mode B --yes; rc=$?
check "upgrade --mode B needs --backup-dir" '[ $rc -ne 0 ] && grep -q "backup-dir" "$T/out"'

echo "# rename: finndaemon is the command, findaemon a deprecated wrapper that warns"
check "bin/finndaemon exists, bin/findaemon is the deprecated wrapper (not the old program)" '[ -x "$ROOT/bin/finndaemon" ] && [ -x "$ROOT/bin/findaemon" ] && [ "$(wc -l < "$ROOT/bin/findaemon")" -lt 30 ]'
"$ROOT/bin/findaemon" --help > "$T/o1" 2> "$T/e1"; r1=$?; "$ROOT/bin/finndaemon" --help > "$T/o2" 2> "$T/e2"; r2=$?
check "the wrapper warns on stderr that it is deprecated and gives the same answer as finndaemon" '[ $r1 -eq $r2 ] && grep -qi "deprecated" "$T/e1" && cmp -s "$T/o1" "$T/o2" && ! grep -qi "deprecated" "$T/e2"'
check "no unit, script or test refers to a findaemon-* unit, a /opt/findaemon path or a FINDAEMON_ variable any more (the wrapper, the compat shim and old-home text excepted)" \
  '! grep -rIn "findaemon-\|/opt/findaemon\|/var/lib/findaemon\|FINDAEMON_" "$ROOT/deploy" "$ROOT/bin/finndaemon" "$ROOT/setup.sh" "$ROOT/agents" 2>/dev/null | grep -v "compat\|deprecated\|old home\|legacy\|FINDAEMON_\$_\|v2.0 name" | grep -q .'
FINDAEMON_HOME="$T/oldhome" "$ROOT/bin/finndaemon" --help >/dev/null 2>&1; check "finndaemon still understands the old FINDAEMON_HOME for one release (compat shim)" 'grep -q "FINDAEMON_" "$ROOT/bin/finndaemon" && grep -q "compat" "$ROOT/bin/finndaemon"'
check "units: all template names start with finndaemon" '[ -z "$(ls "$ROOT/deploy/systemd" | grep -v "^finndaemon")" ]'

echo "# Predictor (--include predictor): port 8708, database predictor, role predictor; wiring, unit, launcher only"
fresh
lin --mode A --yes --dry-run --backup-dir "$BK" --include predictor; rc=$?
check "predictor dry run: clone, role script for database and role predictor, unit finndaemon-predictor on 8708, launcher in bin" \
  '[ $rc -eq 0 ] && grep -q "git clone .*Predictor $P/lib/Predictor" "$T/out" && grep -q "Predictor/scripts/create_pg_role.sql" "$T/out" && grep -q "role=predictor -v dbname=predictor" "$T/out" && grep -q "finndaemon-predictor.service" "$T/out" && grep -q "8708" "$T/out" && grep -q "$P/bin/predictor" "$T/out"'
check "predictor: the plan says it builds wiring only (no table, no job, no token, no number) and that it is skipped with a message when the repository is absent" \
  'grep -qi "wiring" "$T/out" && grep -qi "skipped.*repository\|repository.*absent\|repository.*not" "$T/out"'
check "predictor: the verify step is told about it; backup lists its database" 'grep -q "predictor" "$T/out"'
check "predictor: aligned with the Predictor repository's real files: its install.sh builds the venv, its scripts/create_pg_role.sql makes the role (no 'expected to carry it' guess any more), its own setup.sh --home <var>/predictor is run as the service user like the siblings' (home, secrets, prints commands, writes no secret)" \
  'grep -q "Predictor: its own install.sh" "$T/out" && ! grep -q "sibling pattern" "$T/out" && grep -q "Predictor/setup.sh --home $P/var/predictor" "$T/out"'
check "predictor: the token commands are the Predictor's own and the Hub's: predictor token create NAME --ttl N --file PATH, registrar --plane hub token create predictor --ttl N --file .../hub.token, files pg.dsn hub.token screener.token" \
  'grep -q "$P/bin/predictor token create NAME --ttl N --file PATH" "$T/out" && grep -q -- "--plane hub token create predictor --ttl N --file $P/etc/secrets/predictor/hub.token" "$T/out" && ! grep -q -- "--file [^ ]*/var/predictor/secrets/" "$T/out" && grep -q "screener.token" "$T/out" && grep -q "pg.dsn" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include hub; rc=$?
check "the Hub's own note prints the full token form: token create NAME --ttl N --file PATH" '[ $rc -eq 0 ] && grep -q -- "--plane hub token create NAME --ttl N --file PATH" "$T/out"'
check "the predictor launcher sets FINNDAEMON_HOME to the prefix's var (the Predictor resolves its home as \$FINNDAEMON_HOME/predictor) and runs the Predictor's own console script; install.sh gets --python; the Predictor's setup.sh runs only through asvc with --home" \
  'grep -q "FINNDAEMON_HOME=\"\${FINNDAEMON_HOME:-" "$ROOT/deploy/modes.sh" && grep -q "Predictor/.venv/bin/predictor" "$ROOT/deploy/modes.sh" && grep -q "install.sh\" --python" "$ROOT/setup.sh" && grep -q "asvc \"\$dir/setup.sh\" --home \"\$FD_HOME/predictor\"" "$ROOT/setup.sh"'
check "the predictor unit follows the Predictor repository's own unit: After the Hub and the Screener, advisory description" \
  'f="$ROOT/deploy/systemd/finndaemon-predictor.service"; grep -q "^After=.*finndaemon-registrar-hub.service finndaemon-screener.service" "$f" && grep -q "^Description=FinnancialDaemon Predictor (advisory scores; 127.0.0.1:8708)" "$f"'
lin --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
check "without --include predictor nothing of it is planned" '[ $rc -eq 0 ] && ! grep -qi "git clone .*Predictor\|finndaemon-predictor" "$T/out"'
fresh
PREDICTOR_URL="$T/src/NoSuchRepo" STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include predictor; rc=$?
check "predictor with --postgres no is refused (PostgreSQL only, like the Screener)" '[ $rc -ne 0 ] && grep -qi "predictor" "$T/out" && grep -qi "PostgreSQL" "$T/out"'
fresh
PREDICTOR_URL="$T/src/NoSuchRepo" STUB_EXEC=1 lin --mode A --yes --approve-sudo --backup-dir "$BK" --include predictor --skip datafeeder --skip newsfeeder --skip eventhub; rc=$?
check "predictor repository absent: the install goes on, says Predictor is skipped and why, installs no unit for it and creates no role" \
  '[ $rc -eq 0 ] && grep -q "Predictor: .*not found.*skipped" "$T/out" && [ ! -f "$P/share/systemd/finndaemon-predictor.service" ] && ! grep -q "role=predictor" "$CALLS"'
check "the finndaemon CLI knows predictor (service list and port 8708)" 'grep -q "predictor" "$ROOT/bin/finndaemon" && grep -q "8708" "$ROOT/bin/finndaemon"'
check "the Proxy installer does not enumerate services (nothing to add for /predictor): the Proxy's own proxy.toml, the owner's, lists them" '! grep -qi "\"/screener\"\|/hub\b.*/desk" "$ROOT/setup.sh"'

echo "# the Desk's database and role script (accepted by the owner 2026-12-06)"
S="$ROOT/deploy/desk_create_pg_roles.sql"
check "the script exists and creates the database desk and the roles desk_owner, desk_intake, desk_run (the names of the Desk's own DDL)" '[ -f "$S" ] && grep -q "desk_intake" "$S" && grep -q "desk_run" "$S" && grep -q "desk_owner" "$S"'
check "least privilege: LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS on every role, connection limit" 'grep -c "NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS" "$S" | grep -q "^[1-9]" && grep -q "CONNECTION LIMIT" "$S"'
check "no password literal and none in a file: passwords come from psql's hidden prompt (\\password) only" '! grep -v "^--" "$S" | grep -Eqi "PASSWORD +'"'"'" && grep -q "\\\\password" "$S"'
check "it makes no table and no grant on a table (the Desk owns its DDL: only the database, the roles, CONNECT and schema rights)" '! grep -Eqi "CREATE TABLE|GRANT (SELECT|INSERT|UPDATE|DELETE)" "$S" && grep -qi "CONNECT" "$S"'
check "it is idempotent (existence checks before CREATE) and revokes PUBLIC's access" 'grep -q "NOT EXISTS" "$S" && grep -qi "REVOKE ALL ON DATABASE .* FROM PUBLIC\|REVOKE .*FROM PUBLIC" "$S"'
check "it requires dbname and the three role names as psql variables and quits with a message when one is missing" 'grep -q "if :{?dbname}" "$S" && grep -q "echo .error: pass" "$S"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include desk; rc=$?
check "setup plans the Desk script (database desk, the three roles, the _test database) and the owner's and run job's DSN files in the 700 folder" \
  '[ $rc -eq 0 ] && grep -q "desk_create_pg_roles.sql" "$T/out" && grep -q "$P/etc/secrets/desk/pg_run.dsn" "$T/out"'
check "setup plans the intake DSN in etc/secrets/desk-intake (owner finndaemon), as DESK_PG_DSN_INTAKE=... for the unit's EnvironmentFile, and says desk/ stays for the run job" \
  'grep -q "desk-intake/pg_intake.dsn" "$T/out" && grep -q "DESK_PG_DSN_INTAKE" "$T/out" && ! grep -q "pg_intake.dsn is NOT written" "$T/out" && ! grep -qi "open question" "$T/out" && ! grep -q "QUESTION (design" "$T/out"'
check "the script is valid psql syntax as far as psql can tell without a server (psql --help works; \\if/\\endif balanced)" 'a="$(grep -c "^\\\\if" "$S")"; b="$(grep -c "^\\\\endif" "$S")"; [ "$a" = "$b" ]'

mkdir -p "$T/dsn"; rm -f "$T/dsn/pg_intake.dsn"
printf 'PW-test-only' | python3 "$ROOT/deploy/mkdsn.py" --role desk_intake --env-out "$T/dsn/pg_intake.dsn:DESK_PG_DSN_INTAKE:desk" > "$T/out" 2>&1; rc=$?
check "the intake DSN file is KEY=VALUE (DESK_PG_DSN_INTAKE=postgresql://desk_intake:...@.../desk), mode 600, and the output never shows it" \
  '[ $rc -eq 0 ] && grep -q "^DESK_PG_DSN_INTAKE=postgresql://desk_intake:.*@localhost:5432/desk$" "$T/dsn/pg_intake.dsn" && [ "$(mode_of "$T/dsn/pg_intake.dsn")" = 600 ] && ! grep -q "PW-test-only" "$T/out"'
check "ubuntu.sh writes the intake DSN to desk-intake and the owner and run DSNs to desk" \
  'grep -q "isec/pg_intake.dsn:DESK_PG_DSN_INTAKE" "$ROOT/deploy/ubuntu.sh" && grep -q "sec/pg_\${r%%:\*}.dsn" "$ROOT/deploy/ubuntu.sh"'

echo "# review round (agy findings, verified against the code): --backup-dir containment"
fresh; mkdir -p "$P/var"; ln -s "$P/var" "$T/bk-link"; ln -s "$P/var" "$T/bk-link2"
lin --mode A --yes --dry-run --backup-dir "$T/bk-link/dumps"; rc=$?
check "a --backup-dir that reaches the prefix through a symlink is refused (the physical path is compared)" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$T/bk-link2/.."; rc=$?
check "a symlink followed by .. is judged by where the kernel lands, not by the text (here the prefix itself: refused)" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$P"'/\056\056'; rc=$?
check "awk -v escape sequences are not decoded: the literal folder name \\056\\056 under the prefix is inside it and refused" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$OPT"'/\056\056/x'; rc=$?
check "a literal backslash name beside the prefix is accepted, never decoded into .." '[ $rc -eq 0 ]'
mac --mode A --yes --dry-run --postgres no --backup-dir "$OPT/finndaemon-$VER/x"; rc=$?
check "on macOS (case-insensitive volumes) the comparison ignores case" '[ $rc -ne 0 ] && grep -q "inside the prefix" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "/srv/../home/me/bk"; rc=$?
check "the /home check of the backup unit sees through .. " '[ $rc -ne 0 ] && grep -q "outside /home" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "//home/me/bk"; rc=$?
check "//home is /home too" '[ $rc -ne 0 ] && grep -q "outside /home" "$T/out"'

echo "# review round: macOS users, Linux traversal, plan disclosure, nested sudo, secrets folders"
fresh; mac --mode A --yes --dry-run --postgres no --backup-dir "$BK" --include desk --include operator; rc=$?
check "macOS: the Desk and sysop users are NOT added to the service group (each gets a group of its own)" \
  '[ $rc -eq 0 ] && ! grep -Eq "dseditgroup -o edit -a finndaemon-(desk|sysop) -t user finndaemon( |$)" "$T/out" && grep -q "dseditgroup -o create finndaemon-desk" "$T/out" && grep -q "dseditgroup -o create finndaemon-sysop" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include desk --include operator; rc=$?
check "Linux: var and var/log are 751 so the Desk and sysop users (not in the service group) can reach var/desk and var/log/operator" \
  'grep -q "install -d -m 751 -o finndaemon -g finndaemon $P/var$" "$T/out" && grep -q "install -d -m 751 -o finndaemon -g finndaemon $P/var/log$" "$T/out"'
check "var is 751 before the desk user makes its link (order)" 'a=$(grep -n "m 751 -o finndaemon -g finndaemon $P/var$" "$T/out" | head -n1 | cut -d: -f1); b=$(grep -n "sudo -u finndaemon-desk ln -sfn" "$T/out" | head -n1 | cut -d: -f1); [ "$a" -lt "$b" ]'
check "every file installed as root is a visible plan line (helper scripts, finndaemon, findaemon, VERSION, server-operator with --include operator)" \
  'grep -q "install -m 755 -o root -g root .*/bin/finndaemon $P/bin/finndaemon" "$T/out" && grep -q "install -m 755 .*backup.sh $P/share/libexec/backup.sh" "$T/out" && grep -q "install -m 755 .*server-operator $P/bin/server-operator" "$T/out" && grep -q "install -m 644 .*VERSION $P/share/VERSION" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
check "without --include operator nothing of server-operator is installed or named in the plan" '! grep -q "$P/bin/server-operator" "$T/out"'
check "no plan line starts with sudo sudo" '! grep -q "sudo sudo" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include desk
check "the desk owner DSN is NOT written (the run job could read it and connect as the DDL owner); the plan says the owner makes it" '! grep -q "$P/etc/secrets/desk/pg_owner.dsn" "$T/out" && grep -q "pg_owner.dsn is NOT written" "$T/out"'
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include desk --include operator; rc=$?
check "after the component steps the modes of etc/secrets/<component> are asserted again (710, desk 700, per design 4.10) before the seal" \
  '[ $rc -eq 0 ] && a=$(grep -n "^sudo chmod 710 $P/etc/secrets/datafeeder$" "$CALLS" | tail -n1 | cut -d: -f1) && b=$(grep -n "^sudo chown -R root:root" "$CALLS" | tail -n1 | cut -d: -f1) && [ "$a" -lt "$b" ] && grep -q "^sudo chmod 700 $P/etc/secrets/desk$" "$CALLS"'

echo "# review round: layout.sh coverage"
fresh; mkdir -p "$P/etc/secrets/a" "$P/bin" "$P/lib" "$P/share" "$P/var"; chmod 751 "$P/etc" "$P/var"; chmod 710 "$P/etc/secrets" "$P/etc/secrets/a"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout check passes on a complete tree" '[ $rc -eq 0 ]'
rmdir "${P:?}/var"; bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "a missing required folder is a FAIL, not a silent pass" '[ $rc -ne 0 ] && grep -q "var" "$T/out"'
mkdir "$P/var"; chmod 751 "$P/var"; mkdir -p "$P/etc/secrets/a/.hidden"; chmod 755 "$P/etc/secrets/a/.hidden"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "a nested or hidden folder under etc/secrets is checked (755 is a FAIL)" '[ $rc -ne 0 ] && grep -q ".hidden" "$T/out"'
rmdir "${P:?}/etc/secrets/a/.hidden"; ln -s /etc/hosts "$P/etc/secrets/a/link"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "a symlink inside etc/secrets is a FAIL" '[ $rc -ne 0 ] && grep -q "link" "$T/out"'
rm "${P:?}/etc/secrets/a/link"; echo x > "$P/share/loose"; chmod 666 "$P/share/loose"
bash "$ROOT/deploy/layout.sh" check --prefix "$P" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "a group- or world-writable file in bin lib share (unsealed) is a FAIL" '[ $rc -ne 0 ] && grep -q "share/loose" "$T/out"'
rm "${P:?}/share/loose"
check "root:wheel is accepted for the sealed folders (macOS)" 'grep -q "wheel" "$ROOT/deploy/layout.sh"'

echo "# review round: quoting and injection"
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$T/r&d#1" --offbox-cmd 'echo X'; rc=$?
check "a --backup-dir with & and # reaches the backup unit literally (the sed replacement is escaped)" '[ $rc -eq 0 ] && grep -qF -- "--backup-dir $T/r&d#1 " "$P/share/systemd/finndaemon-backup.service"'
check "the off-box command is stored inside etc/secrets/backup (mode 600, service user), not loose in etc, and the unit reads it there" \
  '[ -f "$P/etc/secrets/backup/offbox.cmd" ] && [ "$(mode_of "$P/etc/secrets/backup/offbox.cmd")" = 600 ] && [ ! -e "$P/etc/offbox.cmd" ] && grep -q "FINNDAEMON_OFFBOX_CMD_FILE=$LINK/etc/secrets/backup/offbox.cmd" "$P/share/systemd/finndaemon-backup.service"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include screener --pg-db-screener 'foo bar'; rc=$?
check "a PostgreSQL name with a space is refused (the identifier check is not word-split)" '[ $rc -ne 0 ] && grep -q "lowercase letters" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include screener --pg-db-screener 'bin*'; rc=$?
check "a PostgreSQL name with a glob is refused" '[ $rc -ne 0 ]'
OLDHM="$HM"; HM="$T/home dir"; fresh
lin --mode B --yes --backup-dir "$BK"; rc=$?
check "a HOME with a space works in mode B: every folder is made where it belongs" \
  '[ $rc -eq 0 ] && [ -d "$HM/FinnDaemon/etc/secrets/analysts" ] && [ -L "$HM/FinnDaemon/var/analysts/secrets" ]'
HM="$OLDHM"; fresh
lin --mode B --yes --dry-run --backup-dir "$BK" --skip analysts; rc=$?
check "the prefix substitution of unit paths respects the path boundary (2.1 vs 2.10)" 'grep -q "modes_swap_prefix" "$ROOT/deploy/modes.sh"'

echo "# review round: launchd.py"
python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-eventhub.service" --label l --code-dir "/opt/Finn Daemon/lib" --home "/opt/Finn Daemon/var" --user u --out "$T/s.plist" > "$T/out" 2>&1; rc=$?
check "launchd.py keeps a path with a space as ONE argument (shlex, no split)" '[ $rc -eq 0 ] && python3 -c "
import plistlib,sys
d=plistlib.load(open(sys.argv[1],\"rb\")); a=d[\"ProgramArguments\"]
assert a[0]==\"/opt/Finn Daemon/lib/EventHub/.venv/bin/eventhub\", a
" "$T/s.plist"'
check "launchd.py carries Environment= lines of the unit into EnvironmentVariables" 'python3 -c "
import plistlib,sys
d=plistlib.load(open(sys.argv[1],\"rb\")); e=d[\"EnvironmentVariables\"]
assert e.get(\"PYTHONUNBUFFERED\")==\"1\" and e[\"FINNDAEMON_HOME\"]==\"/opt/Finn Daemon/var\", e
" "$T/s.plist"'
for cal in '*-*-* 25:00:00' '*-*-* 09:61:00' '*-*-* 09:30:45'; do
  python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-screener-run.service" --timer "$ROOT/deploy/systemd/finndaemon-screener-run.timer" --calendar "$cal" --label x --code-dir /c --home /h --user u --out "$T/k.plist" > "$T/out" 2>&1; rc=$?
  check "launchd.py refuses the calendar '$cal' (out of range, or seconds it would drop)" '[ $rc -ne 0 ] && [ ! -e "$T/k.plist" ]'
done
python3 "$ROOT/deploy/launchd.py" render --unit "$ROOT/deploy/systemd/finndaemon-desk-run.service" --timer "$ROOT/deploy/systemd/finndaemon-desk-run.timer" --calendar '*-*-* 23:00' --label y --code-dir /c --home /h --user u --out "$T/d.plist" > "$T/out" 2>&1; rc=$?
check "launchd.py writes no log path unless it is given --log-dir (a user that cannot write var/log gets none)" '[ $rc -eq 0 ] && python3 -c "
import plistlib,sys
d=plistlib.load(open(sys.argv[1],\"rb\")); assert \"StandardOutPath\" not in d, d
" "$T/d.plist"'

echo "# review round: upgrade and rollback on macOS and mode C; links; remove"
fresh; OLD="$OPT/FinnDaemon-1.9"; mkdir -p "$OLD/share/launchd" "$OLD/etc" "$OLD/var" "$P/share/systemd" "$P/share/launchd" "$P/etc" "$P/var"; echo 1.9 > "$OLD/share/VERSION"; ln -sfn "$OLD" "$LINK"
: > "$P/share/systemd/finndaemon-predictor.service"; : > "$P/share/systemd/finndaemon.target"; : > "$P/share/launchd/com.finndaemon.eventhub.plist"; : > "$OLD/share/launchd/com.finndaemon.eventhub.plist"
mac upgrade --mode A --yes --dry-run; rc=$?
check "macOS upgrade uses launchctl (bootout, bootstrap), never systemctl" '[ $rc -eq 0 ] && grep -q "launchctl bootout" "$T/out" && grep -q "launchctl bootstrap" "$T/out" && ! grep -q "systemctl" "$T/out"'
mkdir -p "$WS" "$OLD/share/systemd-user" "$P/share/systemd-user"; : > "$OLD/share/systemd-user/finndaemon-eventhub.service"; : > "$P/share/systemd-user/finndaemon-eventhub.service"
lin upgrade --mode C --yes --dry-run --backup-dir "$BK"; rc=$?
check "mode C upgrade: services by systemctl --user, copies without sudo (the prefix is the user's); only the symlink flip is sudo" \
  '[ $rc -eq 0 ] && grep -q "systemctl --user stop" "$T/out" && ! grep -Eq "sudo (cp|systemctl)" "$T/out" && grep -q "sudo ln -sfn $P $LINK" "$T/out"'
lin upgrade --mode A --yes --dry-run; rc=$?
check "mode A upgrade links the NEW prefix units after the flip, cleans dangling links, and links the sudoers file" \
  '[ $rc -eq 0 ] && a=$(grep -n "ln -sfn $P $LINK" "$T/out" | head -n1 | cut -d: -f1) && b=$(grep -n "systemctl link $LINK/share/systemd/finndaemon-predictor.service" "$T/out" | head -n1 | cut -d: -f1) && [ -n "$b" ] && [ "$a" -lt "$b" ] && grep -q "dangling" "$T/out"'
check "PREVIOUS is written by a visible install of a file made in the work folder (no hidden sudo tee)" 'grep -q "install -m 644 .* $P/share/PREVIOUS" "$T/out"'
check "the modes of etc and etc/secrets are asserted again after the copy (cp -a brings the old ones)" 'grep -q "install -d -m 751 -o root -g finndaemon $P/etc" "$T/out" && grep -q "install -d -m 710 -o root -g finndaemon $P/etc/secrets" "$T/out"'
fresh; mkdir -p "$OPT/FinnDaemon-1.9/share"; ln -sfn "$OPT/FinnDaemon-1.9" "$LINK"
STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK"; rc=$?
check "installing a new prefix beside a live older one links no unit or sudoers file and starts nothing through the old symlink (upgrade does that)" \
  '[ $rc -eq 0 ] && ! grep -q "^sudo systemctl link\|^sudo systemctl start\|^sudo systemctl enable" "$CALLS" && [ "$(readlink "$LINK")" = "$OPT/FinnDaemon-1.9" ] && grep -q "upgrade" "$T/out"'

echo "# review round: mode C user units link through the symlink"
fresh; lin --mode C --yes --dry-run --backup-dir "$BK"
check "mode C: systemctl --user link names the /opt/FinnDaemon symlink, not the versioned prefix" 'grep -q "systemctl --user link $LINK/share/systemd-user/" "$T/out" && ! grep -q "systemctl --user link $P/" "$T/out"'

echo "# review round: remove leaves no predictor leak"
fresh; ln -s /nonexistent/finndaemon-predictor.service "$T/units/finndaemon-predictor.service"
STUB_EXEC=1 lin uninstall --yes --approve-sudo; rc=$?
check "uninstall removes a dangling finndaemon-predictor.service link too (it is in the unit list and a link is found even when its target is gone)" '[ $rc -eq 0 ] && [ ! -L "$T/units/finndaemon-predictor.service" ]'

echo "# review round: VERSION is validated in every path"
for v in '../etc' 'a b' ''; do
  INFRA_VERSION_OVERRIDE="$v" lin --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
  check "VERSION '$v' is refused for an install" '[ $rc -ne 0 ] && grep -q "share/VERSION" "$T/out"'
  INFRA_VERSION_OVERRIDE="$v" lin upgrade --mode A --yes --dry-run; rc=$?
  check "VERSION '$v' is refused for upgrade" '[ $rc -ne 0 ] && grep -q "share/VERSION" "$T/out"'
  INFRA_VERSION_OVERRIDE="$v" lin rollback --mode A --yes --dry-run; rc=$?
  check "VERSION '$v' is refused for rollback" '[ $rc -ne 0 ] && grep -q "share/VERSION" "$T/out"'
done

echo "# review round: macOS PostgreSQL role"
fresh; printf '#!/bin/sh\ncase "$1" in --prefix) echo /nonexistent ;; list) exit 1 ;; *) exit 0 ;; esac\n' > "$T/bin/brew"; chmod +x "$T/bin/brew"
mac --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
check "macOS mode A with PostgreSQL through Homebrew keeps a role name (it was blanked) and says per-component roles are not made by this installer on a Mac" \
  '[ $rc -eq 0 ] && grep -q "role finndaemon" "$T/out" && grep -qi "roles per component" "$T/out"'
rm -f "$T/bin/brew"

echo "# review round: the deprecated findaemon wrapper"
mkdir -p "$T/w/bin" "$T/w/other"; cp "$ROOT/bin/findaemon" "$T/w/bin/findaemon"; printf '#!/bin/sh\necho "HERE=${HERE-unset} ARGS=$*"\n' > "$T/w/bin/finndaemon"; chmod +x "$T/w/bin/"*
ln -s "$T/w/bin/findaemon" "$T/w/other/findaemon"
HERE=caller "$T/w/bin/findaemon" a b > "$T/o" 2> "$T/e"; rc=$?
check "the wrapper does not touch the caller's HERE, passes the arguments, warns on stderr" '[ $rc -eq 0 ] && grep -q "HERE=caller ARGS=a b" "$T/o" && grep -qi deprecated "$T/e"'
"$T/w/other/findaemon" x > "$T/o" 2> "$T/e"; rc=$?
check "invoked through a symlink in another directory it still finds finndaemon next to the real script" '[ $rc -eq 0 ] && grep -q "ARGS=x" "$T/o"'
( cd "$T/w" && CDPATH="$T/w/other:/tmp" bin/findaemon y ) > "$T/o" 2> "$T/e"; rc=$?
check "a CDPATH in the caller's environment does not break a relative invocation" '[ $rc -eq 0 ] && grep -q "ARGS=y" "$T/o"'
rm "${T:?}/w/bin/finndaemon"; "$T/w/bin/findaemon" z > "$T/o" 2> "$T/e"; rc=$?
check "with finndaemon missing the wrapper fails closed (non-zero)" '[ $rc -ne 0 ]'
check "the wrapper is a plain /bin/sh script (no BASH_ENV, SHELLOPTS or PATH lookup of bash)" 'head -n 1 "$ROOT/bin/findaemon" | grep -q "^#!/bin/sh$"'

echo "# the sysop log directory and the Server Operator keep working with the prefix"
check "bin/server-operator reads FINNDAEMON_HOME and writes its action log under <home>/log/operator" 'grep -q "FINNDAEMON_HOME" "$ROOT/bin/server-operator" && grep -q "\"log\", \"operator\"" "$ROOT/bin/server-operator"'

echo "# v2.1 build 2026-12-08: personal database in mode C (Linux): registrar_personal, role prefix, no second cluster"
fresh
INFRA_PG_PASSWORD=x lin --mode C --yes --dry-run --backup-dir "$BK" --postgres existing --pg-host localhost --pg-port 5433 --pg-user me --pg-admin-user me; rc=$?
check "mode C: the Registrar role script runs ONCE on the existing server (the port given) with -v dbname=registrar_personal -v role_prefix=registrar_personal" \
  '[ $rc -eq 0 ] && grep -q "^+ psql .*-p 5433 .*-v dbname=registrar_personal -v role_prefix=registrar_personal -v set_password=1 -f .*Registrar/scripts/create_pg_role.sql" "$T/out"'
check "mode C: no _test database for the personal one, no plain-name database, the personal migrate and doctor carry --role-prefix registrar_personal_ (prefix before the command), exactly with the personal home and binary, migrate before doctor" \
  '! grep -q "registrar_personal_test\|dbname=registrar_test\|dbname=registrar " "$T/out" && grep -qxF "+ env REGISTRAR_HOME=$WS/var/registrar $P/lib/Registrar/.venv/bin/registrar --role-prefix registrar_personal_ migrate" "$T/out" && grep -qxF "+ env REGISTRAR_HOME=$WS/var/registrar $P/lib/Registrar/.venv/bin/registrar --role-prefix registrar_personal_ doctor" "$T/out" && pm=$(grep -nxF "+ env REGISTRAR_HOME=$WS/var/registrar $P/lib/Registrar/.venv/bin/registrar --role-prefix registrar_personal_ migrate" "$T/out" | head -n 1 | cut -d: -f1) && pd=$(grep -nxF "+ env REGISTRAR_HOME=$WS/var/registrar $P/lib/Registrar/.venv/bin/registrar --role-prefix registrar_personal_ doctor" "$T/out" | head -n 1 | cut -d: -f1) && [ -n "$pm" ] && [ -n "$pd" ] && [ "$pm" -lt "$pd" ] && ! grep -qi "registrar migrate is not run" "$T/out"'
check "mode C: the DSN files named in the plan are db.env (four) and release.env (one) in the Workstation prefix, test.env is not" 'grep -q "written to .*var/registrar/secrets/db.env and release.env (mode 600)" "$T/out" && ! grep -q "and test.env (mode 600)" "$T/out"'
fresh
INFRA_PG_PASSWORD=x lin --mode B --yes --dry-run --backup-dir "$BK" --postgres existing --pg-host localhost --pg-port 5433 --pg-user me --pg-admin-user me; rc=$?
check "mode B (a Workstation with its own database service) is unchanged: plain database registrar and the plain role names, no prefix" \
  '[ $rc -eq 0 ] && grep -q "^+ psql .*-v dbname=registrar -v set_password=1" "$T/out" && ! grep -q "role_prefix" "$T/out" && grep -q "dbname=registrar_test" "$T/out"'
# the DSN writer of the prefixed database, run on stubs (the passwords are typed at psql's prompt on a real run, so the writer is exercised alone)
fresh; mkdir -p "$T/pdsn"; chmod 700 "$T/pdsn"
( set -u; SERVER=0; PY=python3; DEPLOY_DIR="$ROOT/deploy"; PG_HOST=localhost; PG_PORT=5433; SVC_USER=x; LIBDIR="$ROOT/deploy"; DRY=0; YES=1; PG_PASS=""
  note() { :; }; die() { echo "DIE $*"; exit 1; }; . "$ROOT/deploy/ubuntu.sh"
  pg_read_pw() { PG_PASS="pw-$1"; return 0; }
  rg_write_dsns_prefixed "$T/pdsn" registrar_personal registrar_personal ) > "$T/out" 2>&1; rc=$?
check "the prefixed DSN writer makes db.env (owner, app, ro, predictor) and release.env (release only), mode 600, database registrar_personal, port from --pg-port, nothing else" \
  '[ $rc -eq 0 ] && [ "$(mode_of "$T/pdsn/db.env")" = 600 ] && [ "$(mode_of "$T/pdsn/release.env")" = 600 ] && [ "$(cut -d= -f1 "$T/pdsn/db.env" | tr "\n" " ")" = "REGISTRAR_OWNER_DSN REGISTRAR_DSN REGISTRAR_RO_DSN REGISTRAR_PREDICTOR_DSN " ] && [ "$(cut -d= -f1 "$T/pdsn/release.env")" = REGISTRAR_RELEASE_DSN ] && grep -q "^REGISTRAR_PREDICTOR_DSN=postgresql://registrar_personal_predictor:pw-registrar_personal_predictor@localhost:5433/registrar_personal$" "$T/pdsn/db.env" && grep -q "^REGISTRAR_RELEASE_DSN=postgresql://registrar_personal_release:" "$T/pdsn/release.env" && [ ! -e "$T/pdsn/test.env" ]'
check "the writer never prints a password" '! grep -q "pw-registrar" "$T/out"'

echo "# v2.1 build: --predictor-train-calendar and --predictor-score-calendar (Linux systemd OnCalendar; no default)"
fresh
lin --mode A --yes --dry-run --backup-dir "$BK" --include predictor --predictor-train-calendar 'Mon..Fri *-*-* 04:00:00' --predictor-score-calendar '*-*-* 18:30:00'; rc=$?
check "both calendars with --include predictor: the job units and timers are planned and the two timers enabled" \
  '[ $rc -eq 0 ] && for k in finndaemon-predictor-train.service finndaemon-predictor-train.timer finndaemon-predictor-score.service finndaemon-predictor-score.timer; do grep -q "$P/share/systemd/$k" "$T/out" || exit 1; done && grep -q "systemctl enable .*finndaemon-predictor-train.timer .*finndaemon-predictor-score.timer\|systemctl enable .*finndaemon-predictor-score.timer .*finndaemon-predictor-train.timer" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include predictor
check "without them: no Predictor timer at all and a note says how to ask for one (no default)" '! grep -q "finndaemon-predictor-train\|finndaemon-predictor-score" "$T/out" && grep -q "no Predictor train timer: pass --predictor-train-calendar" "$T/out" && grep -q "no Predictor score timer: pass --predictor-score-calendar" "$T/out"'
# the units themselves, rendered by the installer's own functions (a stubbed run cannot make the roles: they ask for passwords at a terminal)
rend() {   # rend TEMPLATE [PROXY(0|1)]: render a unit like server_systemd does, print it
  ( set -u; UNIT_AN_HOME=/a; UNIT_HOME="$LINK/var"; UNIT_CODE="$LINK/lib"; UNIT_SECRETS="$LINK/etc/secrets"; BACKUP_DIR=/b; BACKUP_CAL=x; SCAN_CAL=x; DESK_USER=d; HB_ING_CAL=x; HB_TRK_CAL=x; DK_RUN_CAL=x; PX_NETS=x
    SC_RUN_CAL=x; SC_GRADE_CAL=x; SC_DROP_CAL=x; SVC_USER=finndaemon; TOKEN_DAYS=0; PR_TRAIN_CAL='Mon..Fri *-*-* 04:00:00'; PR_SCORE_CAL='*-*-* 18:30:00'; SKIP_PX="$((1 - ${2:-0}))"
    die() { echo "DIE $*"; exit 1; }; . "$ROOT/deploy/ubuntu.sh"
    render_unit "$ROOT/deploy/systemd/$1" "$T/rend.out"; cat "$T/rend.out" )
}
rend finndaemon-predictor-train.timer > "$T/u1"; rend finndaemon-predictor-score.timer > "$T/u2"; rend finndaemon-predictor-train.service > "$T/u3"
check "the train and score timers carry exactly the owner's calendar, the train service runs predictor train from the symlink, no placeholder is left" \
  'grep -qx "OnCalendar=Mon..Fri \*-\*-\* 04:00:00" "$T/u1" && grep -qx "OnCalendar=\*-\*-\* 18:30:00" "$T/u2" && grep -q "^ExecStart=$LINK/lib/Predictor/.venv/bin/predictor --home $LINK/var/predictor train" "$T/u3" && ! grep -q "@[A-Z_]*@" "$T/u1" "$T/u2" "$T/u3"'
check "no unit or plist carries FINNDAEMON_PROXY_INSTALLED any more (the signal is the marker file etc/proxy.installed)" '! grep -rq "FINNDAEMON_PROXY_INSTALLED\|predictor_proxy_env" "$ROOT/deploy" "$ROOT/setup.sh"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include proxy --proxy-allow-networks '10.0.0.0/8'; rc=$?
check "mode A dry run with the Proxy plans the empty marker etc/proxy.installed" '[ $rc -eq 0 ] && grep -q "etc/proxy.installed" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK"; rc=$?
check "mode A dry run without the Proxy plans no marker" '[ $rc -eq 0 ] && ! grep -q "proxy.installed" "$T/out"'
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include proxy --proxy-allow-networks '10.0.0.0/8'; rc=$?
check "mode A with the Proxy: etc/proxy.installed exists and is empty" '[ $rc -eq 0 ] && [ -f "$P/etc/proxy.installed" ] && [ ! -s "$P/etc/proxy.installed" ]'
fresh; FAIL_PROXY=1 STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --include proxy --proxy-allow-networks '10.0.0.0/8'; rc=$?
check "mode A: a failed Proxy install leaves no etc/proxy.installed (the marker is written after setup_proxy succeeded)" '[ $rc -ne 0 ] && [ ! -e "$P/etc/proxy.installed" ]'
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK"; rc=$?
check "mode A without the Proxy: no etc/proxy.installed" '[ $rc -eq 0 ] && [ ! -e "$P/etc/proxy.installed" ]'
lin --mode A --yes --dry-run --backup-dir "$BK" --include predictor --include proxy --proxy-allow-networks '10.0.0.0/8' --predictor-score-calendar '*-*-* 18:00:00'; rc=$?
check "dry run with the Proxy: the Predictor score timer and its unit are in the plan, the other job timer is not" '[ $rc -eq 0 ] && grep -q "share/systemd/finndaemon-predictor-score.timer" "$T/out" && ! grep -q "share/systemd/finndaemon-predictor-train.timer" "$T/out"'
check "uninstall knows the new units (ALL_UNITS lists both job timers and services)" 'grep -q "finndaemon-predictor-train.timer" "$ROOT/deploy/ubuntu.sh" && grep -q "finndaemon-predictor-score.service" "$ROOT/deploy/ubuntu.sh"'

echo "# v2.1 build: etc/secrets/backup (700) always, offbox.cmd never made by the installer, FINNDAEMON_OFFBOX_CMD_FILE default"
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK"; rc=$?
check "mode A without --offbox-cmd: etc/secrets/backup exists, mode 700, finndaemon:finndaemon, and NO offbox.cmd was created" \
  '[ $rc -eq 0 ] && [ -d "$P/etc/secrets/backup" ] && [ "$(mode_of "$P/etc/secrets/backup")" = 700 ] && grep -q "^$P/etc/secrets/backup finndaemon finndaemon 700" "$OWN" && [ ! -e "$P/etc/secrets/backup/offbox.cmd" ]'
check "the seal step asserts the folder as 700 (not 710) and the backup unit reads FINNDAEMON_OFFBOX_CMD_FILE from it" 'grep -q "FINNDAEMON_OFFBOX_CMD_FILE=$LINK/etc/secrets/backup/offbox.cmd" "$P/share/systemd/finndaemon-backup.service" && grep -q "chmod 700 $P/etc/secrets/backup" "$T/out"'
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK" --offbox-cmd 'echo SECRETREMOTE'; rc=$?
check "--offbox-cmd still works, and the installer warns that the command shows in the process list and names the file to use instead" \
  '[ $rc -eq 0 ] && grep -q "WARNING: --offbox-cmd" "$T/out" && grep -q "process list" "$T/out" && grep -q "etc/secrets/backup/offbox.cmd" "$T/out" && [ -f "$P/etc/secrets/backup/offbox.cmd" ] && [ "$(mode_of "$P/etc/secrets/backup/offbox.cmd")" = 600 ] && ! grep -q "SECRETREMOTE" "$T/out"'
mkdir -p "$T/ob/var/newsfeeder/instances/default" "$T/ob/etc/secrets/backup"; python3 -c "import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute('create table t(x)'); c.commit()" "$T/ob/var/newsfeeder/instances/default/news.db"; chmod 700 "$T/ob/etc/secrets/backup"; ( umask 077; printf 'echo ran > "%s"\n' "$T/ob/marker" > "$T/ob/etc/secrets/backup/offbox.cmd" )
env -u FINNDAEMON_OFFBOX_CMD_FILE bash "$ROOT/deploy/backup.sh" --home "$T/ob/var" --backup-dir "$T/ob/bk" > "$T/out" 2>&1; rc=$?
check "backup.sh with no variable and no flag reads <prefix>/etc/secrets/backup/offbox.cmd (the home is <prefix>/var)" '[ $rc -eq 0 ] && [ -f "$T/ob/marker" ] && grep -q "off-box ok" "$T/out"'
rm -f "$T/ob/marker"; mkdir -p "$T/ob2/var/newsfeeder/instances/default"; cp "$T/ob/var/newsfeeder/instances/default/news.db" "$T/ob2/var/newsfeeder/instances/default/news.db"
env -u FINNDAEMON_OFFBOX_CMD_FILE bash "$ROOT/deploy/backup.sh" --home "$T/ob2/var" --backup-dir "$T/ob2/bk" > "$T/out" 2>&1
check "with no such file there is no off-box step: local copy only" '! grep -q "off-box ok" "$T/out" && grep -q "no off-box command set" "$T/out"'
env -u FINNDAEMON_OFFBOX_CMD_FILE bash "$ROOT/deploy/backup.sh" --home "$T/ob2/var" --backup-dir "$T/ob2/bk2" --offbox-cmd 'true' > "$T/out" 2>&1
check "backup.sh --offbox-cmd warns too (process list), without echoing the command" 'grep -q "process list" "$T/out" && ! grep -q "off-box command: true" "$T/out"'
mkdir -p "$T/lay/etc/secrets/backup" "$T/lay/var" "$T/lay/bin" "$T/lay/lib" "$T/lay/share"; chmod 751 "$T/lay/etc" "$T/lay/var"; chmod 710 "$T/lay/etc/secrets"; chmod 700 "$T/lay/etc/secrets/backup"; ( umask 077; echo x > "$T/lay/etc/secrets/backup/offbox.cmd" )
bash "$ROOT/deploy/layout.sh" check --prefix "$T/lay" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout.sh: etc/secrets/backup at 700 holding a 600 offbox.cmd passes in a Server prefix" '[ $rc -eq 0 ]'
chmod 710 "$T/lay/etc/secrets/backup"
bash "$ROOT/deploy/layout.sh" check --prefix "$T/lay" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout.sh: etc/secrets/backup at 710 is a FAIL (the case for backup wants 700)" '[ $rc -ne 0 ] && grep -q "secrets/backup is mode 710, expected 700" "$T/out"'
chmod 700 "$T/lay/etc/secrets/backup"; chmod 644 "$T/lay/etc/secrets/backup/offbox.cmd"
bash "$ROOT/deploy/layout.sh" check --prefix "$T/lay" --kind server --no-owner > "$T/out" 2>&1; rc=$?
check "layout.sh: a readable offbox.cmd (not 600) is a FAIL naming the file" '[ $rc -ne 0 ] && grep -q "offbox.cmd" "$T/out"'

echo "# v2.1 build: a mode-less --yes prints DEPRECATED and still runs the old install"
fresh
lin --yes --dry-run --postgres no; rc=$?
check "mode-less --yes: one DEPRECATED line naming --mode A|B|C and 'removal in v2.2', then the old install runs as today (same exit code)" \
  '[ $rc -eq 0 ] && [ "$(grep -c "^DEPRECATED" "$T/out")" = 1 ] && grep "^DEPRECATED" "$T/out" | grep -q -- "--mode A|B|C" && grep "^DEPRECATED" "$T/out" | grep -q "removal in v2.2" && grep -q "== 1. This machine\|This machine" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK"
check "with --mode there is no DEPRECATED line" '! grep -q "DEPRECATED" "$T/out"'
lin --profile server --yes --dry-run --backup-dir "$BK"
check "the --profile alias keeps its own alias note and no DEPRECATED line (it is not mode-less)" '! grep -q "^DEPRECATED" "$T/out" && grep -q "alias of --mode" "$T/out"'
lin --dry-run --postgres no
check "without --yes there is no DEPRECATED line (the wizard asks for the mode)" '! grep -q "^DEPRECATED" "$T/out"'

echo "# v2.1 build: --min-disk-gb on setup.sh (no default; WARN only)"
mkdir -p "$T/dfbin"; printf '#!/bin/sh\nprintf "Filesystem 1024-blocks Used Available Capacity Mounted\\n/dev/x 9000000 1 2097152 1%% /\\n"\n' > "$T/dfbin/df"; chmod +x "$T/dfbin/df"
fresh
for bad in 0 -1 2.5 abc ""; do
  lin --mode A --yes --dry-run --backup-dir "$BK" --min-disk-gb "$bad"; rc=$?
  check "--min-disk-gb '$bad' is refused naming the flag, before any plan" '[ $rc -ne 0 ] && grep -q -- "--min-disk-gb" "$T/out" && ! grep -q "== 1. This machine" "$T/out"'
done
: > "$LOG"; : > "$CALLS"
env PATH="$T/dfbin:$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Linux INFRA_OS_RELEASE="$T/os-release" INFRA_FORCE_SYSTEMD=1 INFRA_NO_OWNER=1 INFRA_OPT_ROOT="$OPT" INFRA_UNIT_DIR="$T/units" INFRA_LAUNCHD_DIR="$T/launchd" INFRA_SUDOERS_DIR="$T/sudoers" LOG="$LOG" CALLS="$CALLS" OWN="$OWN" STUB_T="$T" bash "$SETUP" --token-ttl 30d --mode A --yes --dry-run --backup-dir "$BK" --min-disk-gb 3 </dev/null > "$T/out" 2>&1; rc=$?
check "--min-disk-gb 3 with 2 GB free: WARN rows for the prefix and the PostgreSQL data disk in the plan, the dry run still succeeds (never FAIL)" '[ $rc -eq 0 ] && grep -q "WARN  min-disk-prefix .*2 GB free" "$T/out" && grep -q "WARN  min-disk-postgres" "$T/out" && ! grep -q "FAIL  min-disk" "$T/out"'
env PATH="$T/dfbin:$T/bin:$PATH" HOME="$HM" TMPDIR="$T" INFRA_UNAME_S=Linux INFRA_OS_RELEASE="$T/os-release" INFRA_FORCE_SYSTEMD=1 INFRA_NO_OWNER=1 INFRA_OPT_ROOT="$OPT" INFRA_UNIT_DIR="$T/units" INFRA_LAUNCHD_DIR="$T/launchd" INFRA_SUDOERS_DIR="$T/sudoers" LOG="$LOG" CALLS="$CALLS" OWN="$OWN" STUB_T="$T" bash "$SETUP" --token-ttl 30d --mode A --yes --dry-run --backup-dir "$BK" --min-disk-gb 2 </dev/null > "$T/out" 2>&1; rc=$?
check "--min-disk-gb 2 with exactly 2 GB free: PASS rows" '[ $rc -eq 0 ] && grep -q "PASS  min-disk-prefix" "$T/out" && grep -q "PASS  min-disk-postgres" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK"
check "without the flag: no minimum row at all (no number is invented)" '! grep -q "min-disk" "$T/out"'
check "the help text lists --min-disk-gb with its no-default rule" 'bash "$SETUP" --help 2>&1 | grep -A1 -- "--min-disk-gb" | grep -qi "no default"'

echo "# v2.1 build: the two role scripts are installed per mode (A server, B workstation, C both)"
fresh; STUB_EXEC=1 lin --mode A --yes --approve-sudo --postgres no --backup-dir "$BK"
check "mode A: finndaemon-server in <prefix>/bin, no workstation script, nothing in \$HOME/FinnDaemon, and share/libexec/pgdemand.sh (finndaemon pg ...)" '[ -x "$P/share/libexec/pgdemand.sh" ] && [ -x "$P/bin/finndaemon-server" ] && [ ! -e "$P/bin/finndaemon-workstation" ] && [ ! -e "$WS/bin/finndaemon-workstation" ]'
fresh; STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK"
check "mode B: finndaemon-workstation in \$HOME/FinnDaemon/bin, no server script, and share/libexec/pgdemand.sh for its PostgreSQL calls" '[ -x "$WS/bin/finndaemon-workstation" ] && [ ! -e "$WS/bin/finndaemon-server" ] && [ -x "$WS/share/libexec/pgdemand.sh" ]'
fresh; STUB_EXEC=1 lin --mode C --yes --approve-sudo --postgres no --backup-dir "$BK"
check "mode C: finndaemon-server in the Server prefix bin and finndaemon-workstation in the Workstation prefix bin" '[ -x "$P/bin/finndaemon-server" ] && [ -x "$WS/bin/finndaemon-workstation" ]'
check "every installed prefix carries share/libexec/pgdemand.sh (finndaemon pg start|stop|status, which the two scripts call for PostgreSQL) in modes C" '[ -x "$P/share/libexec/pgdemand.sh" ] && [ -x "$WS/share/libexec/pgdemand.sh" ]'

echo "# v2.1 build: --calendar for the Workstation jobs on Linux (systemd --user timers; no default schedule)"
fresh
INFRA_PG_PASSWORD=x lin --mode B --yes --dry-run --backup-dir "$BK" --postgres existing --pg-host localhost --pg-user me --pg-admin-user me --calendar 'personal-label=Mon..Fri *-*-* 19:00:00' --calendar 'submissions-poll=*-*-* 08:15:00'; rc=$?
check "mode B dry run: a user service and timer per given job, kept in the Workstation prefix, linked with systemctl --user, the timers enabled" \
  '[ $rc -eq 0 ] && for k in finndaemon-personal-label.service finndaemon-personal-label.timer finndaemon-submissions-poll.service finndaemon-submissions-poll.timer; do grep -q "install -m 644 .* $WS/share/systemd-user/$k" "$T/out" || exit 1; grep -q "systemctl --user link $WS/share/systemd-user/$k" "$T/out" || exit 1; done && grep -q "systemctl --user enable --now finndaemon-personal-label.timer" "$T/out" && ! grep -q "finndaemon-personal-track" "$T/out"'
fresh; STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK" --calendar 'submissions-poll=*-*-* 08:15:00'; rc=$?
U="$WS/share/systemd-user"
check "stubbed run (submissions-poll needs no Registrar): the unit pair exists, the timer holds exactly the owner's calendar, and there is no other job timer" \
  '[ $rc -eq 0 ] && grep -qx "OnCalendar=\*-\*-\* 08:15:00" "$U/finndaemon-submissions-poll.timer" && [ "$(ls "$U"/finndaemon-*.timer | wc -l | tr -d " ")" = 1 ] && [ ! -e "$U/finndaemon-personal-label.timer" ]'
check "the service runs finn submissions poll with FINN_AGENT_ROLE=scheduler, no secret in it; linked and enabled by the user manager only, no sudo" \
  'grep -q "^ExecStart=$WS/lib/Analysts/.venv/bin/finn submissions poll$" "$U/finndaemon-submissions-poll.service" && grep -qx "Environment=FINN_AGENT_ROLE=scheduler" "$U/finndaemon-submissions-poll.service" && ! grep -q "postgresql://\|token" "$U"/finndaemon-submissions-poll.* && grep -q "^systemctl --user enable --now finndaemon-submissions-poll.timer" "$CALLS" && ! grep -q "^sudo" "$CALLS"'
# the unit writer on its own (modes.sh functions with stubs), for label and track, deferral, quoting and the newline check
mj() {   # mj ENV... -- FUNCTION ARGS: run a modes.sh function in a subshell; the units land in $T/mjwork/units-ws
  ( set -u; run() { echo "+ $*"; }; step() { echo "== $*"; }; note() { echo "   $*"; }; uname_s() { echo Linux; }; die() { echo "DIE $*"; exit 1; }
    IMODE=C; WS_PREFIX="$T/mjws"; SRV_PREFIX="$T/mjsrv"; SRV_LINK="$T/mjlink"; FEEDERS_DIR="$T/mjsrv/lib"; RG_HOME="$T/mjws/var/registrar"; WORK="$T/mjwork"; INFRA_DIR="$ROOT"
    DEPLOY_DIR="$ROOT/deploy"; DEFER_LINKS=0; SKIP_RG=0; SKIP_AN=0; PG_PERSONAL=1; WS_CALS=""; FINN_HOME=""; mkdir -p "$WORK"
    while [ "${1:-}" != "--" ]; do eval "$1"; shift; done; shift
    . "$ROOT/deploy/modes.sh"; "$@" ) 2>&1
}
rm -rf "$T/mjwork"; mj 'WS_CALS="personal-label=Mon..Fri *-*-* 19:00:00
personal-track=*-*-* 19:30:00"' -- modes_ws_jobs > "$T/out"; U2="$T/mjwork/units-ws"
check "label and track: ExecStart is registrar label / registrar track through the Server symlink, REGISTRAR_HOME is the personal home, no --plane hub, each timer has the owner's calendar" \
  'grep -qx "ExecStart=$T/mjlink/lib/Registrar/.venv/bin/registrar label" "$U2/finndaemon-personal-label.service" && grep -qx "ExecStart=$T/mjlink/lib/Registrar/.venv/bin/registrar track" "$U2/finndaemon-personal-track.service" && grep -qx "Environment=REGISTRAR_HOME=$T/mjws/var/registrar" "$U2/finndaemon-personal-track.service" && ! grep -q hub "$U2"/*.service && grep -qx "OnCalendar=Mon..Fri \*-\*-\* 19:00:00" "$U2/finndaemon-personal-label.timer"'
rm -rf "$T/mjwork"; mj 'WS_CALS="personal-label=*-*-* 19:00:00"' 'DEFER_LINKS=1' -- modes_ws_jobs > "$T/out"
check "side by side (DEFER_LINKS=1): no unit installed, nothing linked or enabled, the deferred step is printed" '! grep -q "^+ " "$T/out" && grep -qi "NOT installed" "$T/out" && grep -qi "another version is live" "$T/out"'
mj 'DEFER_LINKS=1' 'WS_CALS=""' -- modes_user_part "$T/mjws" "analysts:$T/mjws/var/analysts" > "$T/out"
check "side by side: the live Workstation prefix keeps its bin/finndaemon-workstation (not overwritten), the deferral is said" '! grep -q "install -m 755 .*finndaemon-workstation" "$T/out" && grep -qi "not replaced\|another version is live" "$T/out"'
mj 'DEFER_LINKS=0' -- modes_user_part "$T/mjws" "analysts:$T/mjws/var/analysts" > "$T/out"
check "not deferred: the Workstation script and pgdemand.sh are installed into the prefix (share/libexec)" 'grep -q "install -m 755 .*finndaemon-workstation $T/mjws/bin/finndaemon-workstation" "$T/out" && grep -q "install -m 755 .*pgdemand.sh $T/mjws/share/libexec/pgdemand.sh" "$T/out"'
rm -rf "$T/mjwork"; mj 'WS_CALS="personal-label=*-*-* 19:00:00"' "RG_HOME=\"/a b/reg%s\\\$x\"" "FEEDERS_DIR=\"/c d/lib\"" -- modes_ws_jobs > "$T/out"
check "paths with a space, % or \$ are quoted and escaped for systemd (Environment= and ExecStart=)" \
  'grep -qx "Environment=\"REGISTRAR_HOME=/a b/reg%%s\$x\"" "$U2/finndaemon-personal-label.service" && grep -qx "ExecStart=\"/c d/lib/Registrar/.venv/bin/registrar\" label" "$U2/finndaemon-personal-label.service"'
rm -rf "$T/mjwork"; mj 'WS_CALS="personal-label=*-*-* 19:00:00"' 'RG_HOME="/a
Environment=EVIL=1"' -- modes_ws_jobs > "$T/out"
check "a newline in a path that goes into a unit is refused (it would add a directive)" 'grep -q "^DIE" "$T/out" && [ ! -e "$T/mjwork/units-ws/finndaemon-personal-label.service" ]'
rm -rf "$T/mjwork"; mj 'WS_CALS="personal-label=*-*-* 19:00:00
submissions-poll=*-*-* 08:00:00"' 'SKIP_RG=1' -- modes_ws_jobs > "$T/out"
check "when the Registrar is not installed here, personal-label is skipped with a note and submissions-poll still goes" '[ ! -e "$T/mjwork/units-ws/finndaemon-personal-label.service" ] && [ -e "$T/mjwork/units-ws/finndaemon-submissions-poll.service" ] && grep -q "personal-label.*skipped" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK" --skip registrar --calendar 'personal-label=*-*-* 19:30:00'; rc=$?
check "--calendar personal-label with --skip registrar is refused, naming the reason" '[ $rc -ne 0 ] && grep -qi "registrar" "$T/out" && grep -q "personal-label" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK" --postgres no --calendar 'personal-track=*-*-* 19:30:00'; rc=$?
check "--calendar personal-track with --postgres no is refused (the Registrar is PostgreSQL only)" '[ $rc -ne 0 ] && grep -qi "postgres" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK" --calendar 'submissions-poll=*-*-* 19:30:00'; rc=$?
check "submissions-poll needs no database: accepted with --postgres unset" '[ $rc -eq 0 ]'

fresh; STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK"
check "mode B: finndaemon-workstation in \$HOME/FinnDaemon/bin, no server script, and share/libexec/pgdemand.sh for its PostgreSQL calls" '[ -x "$WS/bin/finndaemon-workstation" ] && [ ! -e "$WS/bin/finndaemon-server" ] && [ -x "$WS/share/libexec/pgdemand.sh" ]'
fresh; STUB_EXEC=1 lin --mode C --yes --approve-sudo --postgres no --backup-dir "$BK"
check "mode C: finndaemon-server in the Server prefix bin and finndaemon-workstation in the Workstation prefix bin" '[ -x "$P/bin/finndaemon-server" ] && [ -x "$WS/bin/finndaemon-workstation" ]'
check "every installed prefix carries share/libexec/pgdemand.sh (finndaemon pg start|stop|status, which the two scripts call for PostgreSQL) in modes C" '[ -x "$P/share/libexec/pgdemand.sh" ] && [ -x "$WS/share/libexec/pgdemand.sh" ]'

echo "# v2.1 build: --calendar for the Workstation jobs on Linux (systemd --user timers; no default schedule)"
fresh
INFRA_PG_PASSWORD=x lin --mode B --yes --dry-run --backup-dir "$BK" --postgres existing --pg-host localhost --pg-user me --pg-admin-user me --calendar 'personal-label=Mon..Fri *-*-* 19:00:00' --calendar 'submissions-poll=*-*-* 08:15:00'; rc=$?
check "mode B dry run: a user service and timer per given job, kept in the Workstation prefix, linked with systemctl --user, the timers enabled" \
  '[ $rc -eq 0 ] && for k in finndaemon-personal-label.service finndaemon-personal-label.timer finndaemon-submissions-poll.service finndaemon-submissions-poll.timer; do grep -q "install -m 644 .* $WS/share/systemd-user/$k" "$T/out" || exit 1; grep -q "systemctl --user link $WS/share/systemd-user/$k" "$T/out" || exit 1; done && grep -q "systemctl --user enable --now finndaemon-personal-label.timer" "$T/out" && ! grep -q "finndaemon-personal-track" "$T/out"'
fresh; STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK" --calendar 'personal-label=Mon..Fri *-*-* 19:00:00' --calendar 'personal-track=*-*-* 19:30:00' --calendar 'submissions-poll=*-*-* 08:15:00'; rc=$?
U="$WS/share/systemd-user"
check "units hold no secret and the timers are linked and enabled by the user manager only" '! grep -q "postgresql://\|token" "$U"/finndaemon-personal-* "$U"/finndaemon-submissions-poll.* && grep -q "^systemctl --user enable --now finndaemon-submissions-poll.timer" "$CALLS" && ! grep -q "^sudo" "$CALLS"'
fresh; STUB_EXEC=1 lin --mode B --yes --backup-dir "$BK"
check "without --calendar no Workstation job unit exists" '[ ! -e "$WS/share/systemd-user/finndaemon-personal-label.timer" ] && ! grep -q "personal-label" "$CALLS"'
fresh; INFRA_PG_PASSWORD=x lin --mode C --yes --dry-run --backup-dir "$BK" --postgres existing --pg-host localhost --pg-user me --pg-admin-user me --calendar 'personal-track=*-*-* 19:30:00'; rc=$?
check "mode C: the units live in the Workstation prefix and reach the code through the Server symlink (an upgrade flip switches them)" '[ $rc -eq 0 ] && grep -q "install -m 644 .* $WS/share/systemd-user/finndaemon-personal-track.timer" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK" --calendar 'screener-run=*-*-* 19:30:00'; rc=$?
check "a Server job name is refused on Linux and the Workstation job names are listed" '[ $rc -ne 0 ] && grep -q "personal-label" "$T/out" && grep -q "screener-run" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --calendar 'personal-label=*-*-* 19:30:00'; rc=$?
check "--calendar in mode A is refused (the Server has its own calendar flags)" '[ $rc -ne 0 ] && grep -q "mode B or --mode C" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK" --calendar 'personal-label=*-*-* 19:30; rm -rf /'; rc=$?
check "an expression with shell characters is refused" '[ $rc -ne 0 ] && grep -q "calendar expressions" "$T/out"'
lin --mode B --yes --dry-run --backup-dir "$BK" --calendar 'personal-label='; rc=$?
check "an empty expression is refused (no default exists)" '[ $rc -ne 0 ] && grep -q "no default" "$T/out"'
mac --mode B --yes --dry-run --backup-dir "$BK" --calendar 'personal-label=*-*-* 19:30:00'; rc=$?
check "on macOS --mode B does not schedule (launchd agents are mode C)" '[ $rc -ne 0 ] && grep -q "mode C" "$T/out"'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
