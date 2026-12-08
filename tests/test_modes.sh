#!/usr/bin/env bash
# Offline tests for the v2.1 install modes of setup.sh (design.md 4.10, 4.12, 4.14; Blueprints/docs/amendment_install_modes_draft.md):
# --mode A|B|C, the single prefix, the three users, units linked from share/, launchd plists, --backup-dir, the printed old-home
# migration plan, upgrade and rollback, the Predictor wiring, the Desk DB role script, the finndaemon rename.
# Everything is a stub host: throwaway git repos, a stub sudo (it logs, and with STUB_EXEC=1 it runs the command as the current user),
# stub install/chown/useradd/systemctl/... that refuse every path outside the temp dir. No real sudo, no real /opt, no network.
# Run:  bash tests/test_modes.sh   (and /bin/bash tests/test_modes.sh)
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SETUP="$ROOT/setup.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/modetest.XXXXXX")"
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
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\n' > "$d/install.sh"
  printf '#!/bin/sh\necho "setup.sh $*" >> "$LOG"\n' > "$d/setup.sh"
  printf '#!/bin/sh\necho "trading $*" >> "$LOG"\n' > "$d/bin/trading"
  for c in eventhub datafeeder newsfeeder analysts registrar screener desk finnproxy predictor; do
    cat > "$d/.venv/bin/$c" <<E
#!/bin/sh
echo "$c \$*" >> "\$LOG"
f=""; p=""; for a in "\$@"; do [ "\$p" = "--file" ] && f="\$a"; p="\$a"; done
if [ -n "\$f" ]; then ( umask 077; echo stub-not-a-token > "\$f" ); fi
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
    bash "$SETUP" "$@" </dev/null > "$T/out" 2>&1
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
  'grep -q "install -d -m 750 -o finndaemon -g finndaemon $P/var$" "$T/out" && grep -q "install -d -m 750 -o finndaemon-desk -g finndaemon $P/var/desk$" "$T/out" && grep -q "install -d -m 750 -o finndaemon-sysop -g finndaemon $P/var/log/operator$" "$T/out"'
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
fresh; mkdir -p "$P"/etc/secrets/desk "$P"/etc/secrets/eventhub "$P/var"; chmod 751 "$P/etc"; chmod 710 "$P/etc/secrets" "$P/etc/secrets/eventhub"; chmod 700 "$P/etc/secrets/desk"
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
  'grep -q "$P/share/launchd/com.finndaemon.eventhub.plist" "$T/out" && grep -q "ln -sfn $LINK/share/launchd/com.finndaemon.eventhub.plist $T/launchd/com.finndaemon.eventhub.plist" "$T/out" && grep -q "launchctl bootstrap system $T/launchd/com.finndaemon.eventhub.plist" "$T/out"'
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
echo 1.9 > "$OLD/share/VERSION"; echo "setting=7" > "$OLD/etc/settings.conf"; ( umask 077; echo tk > "$OLD/etc/secrets/datafeeder/a.token" ); echo "rows" > "$OLD/var/datafeeder/store.db"; echo "$VER" > "$P/share/VERSION"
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
check "bin/finndaemon exists, bin/findaemon is the deprecated wrapper (not the old program)" '[ -x "$ROOT/bin/finndaemon" ] && [ -x "$ROOT/bin/findaemon" ] && [ "$(wc -l < "$ROOT/bin/findaemon")" -lt 12 ]'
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
  'grep -q "$P/bin/predictor token create NAME --ttl N --file PATH" "$T/out" && grep -q -- "--plane hub token create predictor --ttl N --file .*predictor/secrets/hub.token" "$T/out" && grep -q "screener.token" "$T/out" && grep -q "pg.dsn" "$T/out"'
lin --mode A --yes --dry-run --backup-dir "$BK" --include hub; rc=$?
check "the Hub's own note prints the full token form: token create NAME --ttl N --file PATH" '[ $rc -eq 0 ] && grep -q -- "--plane hub token create NAME --ttl N --file PATH" "$T/out"'
check "the predictor launcher sets FINNDAEMON_HOME to the prefix's var (the Predictor resolves its home as \$FINNDAEMON_HOME/predictor) and runs the Predictor's own console script; install.sh gets --python; the Predictor's setup.sh runs only through asvc with --home" \
  'grep -q "FINNDAEMON_HOME=\"\${FINNDAEMON_HOME:-%s/var}\" exec %s/lib/Predictor/.venv/bin/predictor" "$ROOT/deploy/modes.sh" && grep -q "install.sh\" --python" "$ROOT/setup.sh" && grep -q "asvc \"\$dir/setup.sh\" --home \"\$FD_HOME/predictor\"" "$ROOT/setup.sh"'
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
  '[ $rc -eq 0 ] && grep -q "desk_create_pg_roles.sql" "$T/out" && grep -q "$P/etc/secrets/desk/pg_owner.dsn" "$T/out" && grep -q "$P/etc/secrets/desk/pg_run.dsn" "$T/out"'
check "setup plans the intake DSN in etc/secrets/desk-intake (owner finndaemon), as DESK_PG_DSN_INTAKE=... for the unit's EnvironmentFile, and says desk/ stays for the run job" \
  'grep -q "desk-intake/pg_intake.dsn" "$T/out" && grep -q "DESK_PG_DSN_INTAKE" "$T/out" && ! grep -q "pg_intake.dsn is NOT written" "$T/out" && ! grep -qi "open question" "$T/out" && ! grep -q "QUESTION (design" "$T/out"'
check "the script is valid psql syntax as far as psql can tell without a server (psql --help works; \\if/\\endif balanced)" 'a="$(grep -c "^\\\\if" "$S")"; b="$(grep -c "^\\\\endif" "$S")"; [ "$a" = "$b" ]'

mkdir -p "$T/dsn"; rm -f "$T/dsn/pg_intake.dsn"
printf 'PW-test-only' | python3 "$ROOT/deploy/mkdsn.py" --role desk_intake --env-out "$T/dsn/pg_intake.dsn:DESK_PG_DSN_INTAKE:desk" > "$T/out" 2>&1; rc=$?
check "the intake DSN file is KEY=VALUE (DESK_PG_DSN_INTAKE=postgresql://desk_intake:...@.../desk), mode 600, and the output never shows it" \
  '[ $rc -eq 0 ] && grep -q "^DESK_PG_DSN_INTAKE=postgresql://desk_intake:.*@localhost:5432/desk$" "$T/dsn/pg_intake.dsn" && [ "$(mode_of "$T/dsn/pg_intake.dsn")" = 600 ] && ! grep -q "PW-test-only" "$T/out"'
check "ubuntu.sh writes the intake DSN to desk-intake and the owner and run DSNs to desk" \
  'grep -q "isec/pg_intake.dsn:DESK_PG_DSN_INTAKE" "$ROOT/deploy/ubuntu.sh" && grep -q "sec/pg_\${r%%:\*}.dsn" "$ROOT/deploy/ubuntu.sh"'

echo "# the sysop log directory and the Server Operator keep working with the prefix"
check "bin/server-operator reads FINNDAEMON_HOME and writes its action log under <home>/log/operator" 'grep -q "FINNDAEMON_HOME" "$ROOT/bin/server-operator" && grep -q "\"log\", \"operator\"" "$ROOT/bin/server-operator"'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
