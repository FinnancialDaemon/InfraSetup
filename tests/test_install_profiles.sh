#!/usr/bin/env bash
# Offline tests for the INSTALL profiles of setup.sh: --profile server | workstation | full (design.md 4.3, 4.11, 5.1).
# (Not the saved-settings "profiles/" folder: that is deploy/profile.py, tested by tests/test_profile.sh.)
# Everything is stubbed: throwaway git repos whose scripts only log their arguments, a stub sudo, a temporary HOME. No network, no root,
# no real data. Run:  bash tests/test_install_profiles.sh   (and /bin/bash tests/test_install_profiles.sh)
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SETUP="$ROOT/setup.sh"
# the sandbox must NOT live under /home (e.g. a TMPDIR inside the user's home): the server path refuses a
# feeders-dir under /home because the systemd units run with ProtectHome=yes, so pin the sandbox to /tmp
T="$(mktemp -d /tmp/ipt.XXXXXX)"; T="$(cd "$T" && pwd -P)"
trap 'rm -rf "${T:?}"' EXIT
export LOG="$T/log" CALLS="$T/calls"
pass=0; fail=0
VER="$(head -n 1 "$ROOT/share/VERSION")"   # v2.1: the Server part of mode C is /opt/FinnDaemon-<version> (here under the test root); the Workstation part is $HOME/FinnDaemon
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

mk() {  # a stub repo; eventhub/datafeeder/newsfeeder `tokens create ... --file F` write F (mode 600) like the real CLIs
  local d="$T/src/$1"; mkdir -p "$d/bin" "$d/.venv/bin" "$d/scripts"; git -C "$d" init -q
  printf '#!/bin/sh\necho "install.sh $*" >> "$LOG"\n' > "$d/install.sh"
  printf '#!/bin/sh\necho "setup.sh $*" >> "$LOG"\n' > "$d/setup.sh"
  printf '#!/bin/sh\necho "trading $*" >> "$LOG"\n' > "$d/bin/trading"
  for c in eventhub datafeeder newsfeeder analysts registrar; do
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
for n in DataFeeder NewsFeeder EventHub Analysts Registrar agentic_trading; do mk "$n"; done
mkdir -p "$T/bin"
printf '#!/bin/sh\necho "sudo $*" >> "$CALLS"\nexit 0\n' > "$T/bin/sudo"
for c in apt-get systemctl useradd add-apt-repository gpg; do printf '#!/bin/sh\necho "%s $*" >> "$CALLS"\n' "$c" > "$T/bin/$c"; done
for c in dpkg dpkg-query; do printf '#!/bin/sh\nexit 1\n' > "$T/bin/$c"; done
printf '#!/bin/sh\nexec python3 "$@"\n' > "$T/bin/python3.12"
chmod +x "$T/bin/"*
printf 'ID=ubuntu\nVERSION_ID="24.04"\nVERSION_CODENAME=noble\n' > "$T/os-release"

run() {  # run ARGS... (user-level, macOS-like): fresh HOME unless HOME_KEEP=1; stdin closed
  [ "${HOME_KEEP:-0}" = 1 ] || { rm -rf "${T:?}/home"; mkdir -p "$T/home"; }
  : > "$LOG"; : > "$CALLS"
  env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$T/bin:$PATH" HOME="$T/home" INFRA_PG_PASSWORD="${INFRA_PG_PASSWORD:-}" INFRA_OPT_ROOT="$T/opt" INFRA_UNAME_S="${UNAME_T:-Darwin}" LOG="$LOG" CALLS="$CALLS" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" --token-ttl 30d "$@" --backup-dir "$T/backups" </dev/null > "$T/out" 2>&1   # v2.1: --backup-dir is required in every mode (outside the prefix)
}
srv() {  # srv ARGS...: the server path with stubs (Linux, systemd forced); every sudo is a logging stub
  : > "$LOG"; : > "$CALLS"
  env -u TRADING_HOME -u FINNDAEMON_HOME PATH="$T/bin:$PATH" HOME="$T/home" TMPDIR="$T" INFRA_UNAME_S=Linux INFRA_OS_RELEASE="$T/os-release" \
    INFRA_FORCE_SYSTEMD=1 INFRA_UNIT_DIR="$T/root/etc/systemd/system" LOG="$LOG" CALLS="$CALLS" \
    DATAFEEDER_URL="$T/src/DataFeeder" NEWSFEEDER_URL="$T/src/NewsFeeder" EVENTHUB_URL="$T/src/EventHub" ANALYSTS_URL="$T/src/Analysts" REGISTRAR_URL="$T/src/Registrar" TRADING_URL="$T/src/agentic_trading" \
    bash "$SETUP" --token-ttl 30d "$@" </dev/null > "$T/out" 2>&1
}
SF="--finndaemon-home $T/root/opt/FinnDaemon/var --feeders-dir $T/root/opt/FinnDaemon/lib"
mkdir -p "$T/home"
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

echo "# argument handling"
run --profile nonsense --yes --dry-run; rc=$?
check "an unknown profile is refused and the message lists the four names" '[ $rc -ne 0 ] && grep -q "server, workstation, full or wsl" "$T/out"'
run --profile workstation --server --yes --dry-run; rc=$?
check "workstation with --server is refused" '[ $rc -ne 0 ]'
run --profile workstation --yes --dry-run --include registrar; rc=$?
check "--include is only for the server profile" '[ $rc -ne 0 ] && grep -q -- "--include" "$T/out"'
run --profile workstation --yes --dry-run --skip eventhub; rc=$?
check "workstation cannot skip the private hub" '[ $rc -ne 0 ] && grep -q "private" "$T/out"'
run --profile full --yes --dry-run --skip datafeeder; rc=$?
check "full cannot skip a Server component" '[ $rc -ne 0 ]'
UNAME_T=Linux run --profile workstation --yes --dry-run --postgres install; rc=$?
check "workstation with --postgres install on Linux is refused (no hidden sudo path), saying what to do" '[ $rc -ne 0 ] && grep -q "existing" "$T/out"'
run --help; rc=$?
check "--help documents the three profiles and the difference from profiles/" '[ $rc -eq 0 ] && grep -q -- "--profile workstation" "$T/out" && grep -q -- "--profile full" "$T/out" && grep -qi "saved settings" "$T/out"'

echo "# server profile: the Server components that exist, nothing of the Workstation"
srv --profile server --yes --dry-run $SF --backup-dir /srv/finndaemon-backup; rc=$?
check "server dry run succeeds and executes nothing" '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ]'
check "server: DataFeeder, NewsFeeder and EventHub are cloned" 'for p in DataFeeder NewsFeeder EventHub; do grep -q "git clone .*/$p" "$T/out" || exit 1; done'
check "server: no Analysts, Registrar or agentic_trading step (they are Workstation components)" '! grep -q "git clone .*Analysts\|git clone .*Registrar\|git clone .*agentic_trading" "$T/out" && ! grep -q "Registrar/scripts\|registrar/secrets" "$T/out"'
check "server: PostgreSQL, systemd, backups and the final verify are in the plan" 'grep -q "apt-get install -y postgresql-16" "$T/out" && grep -q "finndaemon-backup.timer" "$T/out" && grep -q "verify.sh --home" "$T/out" && grep -q -- "--skip registrar" "$T/out"'
check "server: it does not touch the private hub (no port 8714, no instance local)" '! grep -q "8714\|--instance local" "$T/out"'
check "server: the plan names the not-yet-built components as NOT BUILT (Server Operator) and Proxy, Desk, Registrar-Hub as opt-in and Screener as opt-in" \
  'grep -q "install profile: server" "$T/out" && grep -q "Screener.*NOT installed by default" "$T/out" && grep -q "Proxy.*NOT installed by default" "$T/out" && grep -q "S11.*NOT BUILT" "$T/out"'
check "server: the plan tells what each missing piece blocks" 'grep -q "Remote mode" "$T/out" && grep -qi "onboarding" "$T/out"'
srv --profile server --yes --dry-run $SF --backup-dir /srv/b --include analysts --include registrar --include trading; rc=$?
check "server --include re-adds the old bundle parts the person names, and says it is outside design.md 4.3" \
  '[ $rc -eq 0 ] && for p in Analysts Registrar agentic_trading; do grep -q "git clone .*/$p" "$T/out" || exit 1; done; grep -qi "not part of the Server profile" "$T/out"'
srv --profile server --yes --dry-run $SF --backup-dir /srv/b --include screener --screener-run-calendar 'Mon..Fri *-*-* 22:00:00'; rc=$?
check "server --include screener: clone, role script, install, setup, unit and timers are in the plan; D73 defaults for grade/drop/fetch, no secret" \
  '[ $rc -eq 0 ] && [ ! -s "$CALLS" ] && [ ! -s "$LOG" ] && grep -q "git clone .*/Screener" "$T/out" && grep -q "Screener/scripts/create_pg_role.sql" "$T/out" && grep -q "install.sh --with-tests" "$T/out" && grep -q "finndaemon-screener.service" "$T/out" && grep -q "finndaemon-screener-run.timer" "$T/out" && grep -q "finndaemon-screener-grade.timer" "$T/out" && grep -q "finndaemon-screener-drop.timer" "$T/out" && grep -q "finndaemon-screener-fetch.timer" "$T/out" && grep -q "screener/secrets" "$T/out"'
srv --profile server --yes --dry-run $SF --backup-dir /srv/b --include screener --screener-grade-calendar none --screener-fetch-calendar none; rc=$?
check "D73: --screener-grade-calendar none / --screener-fetch-calendar none install no such timer" \
  '[ $rc -eq 0 ] && grep -q "finndaemon-screener-run.timer" "$T/out" && ! grep -q "finndaemon-screener-grade.timer\|finndaemon-screener-fetch.timer" "$T/out" && grep -q "no Screener grade timer" "$T/out"'
check "server --include screener: verify is not told to skip the Screener" '! grep -q -- "--skip screener" "$T/out"'
srv --profile server --yes --dry-run $SF --backup-dir /srv/b; rc=$?
check "server default: Screener is not cloned or installed, verify skips it" '[ $rc -eq 0 ] && ! grep -q "git clone .*/Screener\|finndaemon-screener" "$T/out" && grep -q -- "--skip screener" "$T/out"'
srv --profile server --yes --dry-run $SF --backup-dir /srv/b --screener-run-calendar 'daily'; rc=$?
check "a Screener calendar without --include screener is refused (nothing is scheduled by accident)" '[ $rc -ne 0 ] && grep -q "include screener" "$T/out"'
run --profile workstation --yes --dry-run --include screener; rc=$?
check "--include screener is for the server profile only" '[ $rc -ne 0 ]'
srv --profile server --yes --dry-run $SF --backup-dir /srv/b --scan-calendar '*-*-* 21:30:00'; rc=$?
check "server: --scan-calendar needs the Analysts (a Workstation component): refused without --include analysts" '[ $rc -ne 0 ] && grep -q "scan-calendar" "$T/out"'
srv --profile server --yes --dry-run $SF; rc=$?
check "server: still needs --backup-dir (no default)" '[ $rc -ne 0 ] && grep -q "backup-dir" "$T/out"'

echo "# workstation profile"
INFRA_PG_PASSWORD=x run --profile workstation --yes --dry-run --postgres existing --pg-host localhost --pg-port 5432 --pg-user me --pg-admin-user me; rc=$?
check "workstation dry run succeeds, executes nothing, clones nothing" '[ $rc -eq 0 ] && [ ! -s "$LOG" ] && [ ! -s "$CALLS" ] && [ ! -e "$T/home/FinnancialDaemon" ]'
check "workstation: the plan says install profile: workstation and lists the stages" 'grep -q "install profile: workstation" "$T/out" && grep -q "Stage 1" "$T/out" && grep -q "Stage 4" "$T/out"'
check "workstation: no DataFeeder, NewsFeeder or agentic_trading checkout (they live on the Server)" '! grep -q "git clone .*DataFeeder\|git clone .*NewsFeeder\|git clone .*agentic_trading" "$T/out" && grep -q "DataFeeder .*skipped" "$T/out"'
check "workstation: Analysts, Registrar and EventHub are cloned, Operator and launchers are in the plan" 'for p in Analysts Registrar EventHub; do grep -q "git clone .*/$p" "$T/out" || exit 1; done; grep -q "Operator" "$T/out" && grep -q "launchers" "$T/out"'
check "workstation: the private hub is instance local on port 8714, its own home, never 8704 or 8804" \
  'grep -q "instance local" "$T/out" && grep -q "8714" "$T/out" && grep -q "setup.sh --non-interactive --home .*eventhub-local --instance local --port 8714" "$T/out" && ! grep -E "port 8704|port 8804|--port 880" "$T/out" | grep -q "^+"'
check "workstation: the private hub tokens are listed by path (never a value): read, waker read+ack, manual publish" \
  'grep -q "eventhub-local" "$T/out" && grep -q "waker.token" "$T/out" && grep -q "eventhub-manual.token" "$T/out" && ! grep -qE "[a-z]{2}_[0-9a-f]{16}_" "$T/out"'
check "workstation: the Server token files are PRINTED as commands for the Server owner, not run" \
  'grep -q "not run" "$T/out" && grep -q "tokens create analysts" "$T/out" && grep -q "datafeeder.token" "$T/out" && ! grep "^+ " "$T/out" | grep -q "datafeeder.*tokens create"'
check "workstation: it says containers are NOT BUILT and that a native install is a development convenience (design.md 5.1)" 'grep -q "finn-workstation.*NOT BUILT" "$T/out" && grep -q "compose.workstation.yml" "$T/out" && grep -qi "development convenience" "$T/out"'
check "workstation: it says the Registrar publishing to the private hub is NOT BUILT and what Remote mode needs" 'grep -q "Registrar.*private hub.*NOT BUILT" "$T/out" && grep -q "Proxy" "$T/out"'
check "workstation: the verification stage is listed (what would be checked)" 'grep -q "Verification" "$T/out" && grep -q "private hub token files" "$T/out" && grep -q "8704" "$T/out"'
run --profile workstation --yes --dry-run; rc=$?
check "workstation without PostgreSQL: the Registrar is skipped with the reason, the rest is planned" '[ $rc -eq 0 ] && grep -q "Registrar *skipped" "$T/out" && grep -q "git clone .*/Analysts" "$T/out"'

run --profile workstation --yes --contact me@example.com; rc=$?
check "workstation stubbed run succeeds" '[ $rc -eq 0 ]'
check "workstation run: the private hub's own setup.sh ran with instance local and port 8714 (and no --start)" \
  'grep -q "^setup.sh --non-interactive --home $T/home/FinnDaemon/var/eventhub-local --instance local --port 8714$" "$LOG"'
check "workstation run: Analysts private tokens came from the LOCAL hub instance (read, read+ack, publish manual)" \
  'grep -q "^eventhub --home $T/home/FinnDaemon/var/eventhub-local --instance local tokens create analysts --scopes read --ttl 30d --file $T/home/FinnDaemon/etc/secrets/analysts/eventhub.token" "$LOG" && grep -q "tokens create waker --scopes read,ack --ttl 30d --file $T/home/FinnDaemon/etc/secrets/analysts/waker.token" "$LOG" && grep -q "tokens create eventhub-manual --scopes publish --source manual --ttl 30d --file $T/home/FinnDaemon/etc/secrets/analysts/eventhub-manual.token" "$LOG"'
check "workstation run: no feeder was set up and no feeder or Server-hub token was created" '! grep -q "^datafeeder \|^newsfeeder " "$LOG" && ! grep -q "DataFeeder/setup.sh\|NewsFeeder/setup.sh" "$LOG" && ! grep -q "eventhub --home $T/opt/FinnDaemon-$VER/var" "$LOG"'
check "workstation run: the private hub got no consumer token for trading" '! grep -q "tokens create trading" "$LOG"'
check "workstation run: nothing started without --start" '! grep -q -- "--start" "$LOG"'
check "workstation run: the verification stage ran and passed on the token files (mode 600)" 'grep -q "Verification" "$T/out" && grep -q "PASS.*private hub token files" "$T/out" && ! grep -qE "^[[:space:]]*FAIL[[:space:]:]" "$T/out"'
check "workstation run: no secret-looking text in the output" '! grep -q "stub-not-a-token" "$T/out"'
run --profile workstation --yes --start; rc=$?
check "workstation --start: the private hub is started by its own setup.sh on its instance" '[ $rc -eq 0 ] && grep -q "^setup.sh --non-interactive --home $T/home/FinnDaemon/var/eventhub-local --instance local --port 8714 --start$" "$LOG"'
HOME_KEEP=1 run --profile workstation --yes; rc=$?
check "workstation re-run is idempotent: existing token files are kept, no second creation" '[ $rc -eq 0 ] && ! grep -q "tokens create" "$LOG" && grep -q "already exists" "$T/out"'
chmod 644 "$T/home/FinnDaemon/var/analysts/secrets/waker.token"
HOME_KEEP=1 run --profile workstation --yes --verify; rc=$?
check "--verify on the workstation profile FAILS on a token file that is not mode 600, and changes nothing" '[ $rc -ne 0 ] && grep -q "FAIL.*private hub token files" "$T/out" && [ "$(mode_of "$T/home/FinnDaemon/var/analysts/secrets/waker.token")" = 644 ]'
chmod 600 "$T/home/FinnDaemon/var/analysts/secrets/waker.token"
HOME_KEEP=1 run --profile workstation --yes --verify; rc=$?
check "--verify on the workstation profile passes when the files are right" '[ $rc -eq 0 ] && grep -q "PASS.*private hub token files" "$T/out"'
HOME_KEEP=1 run --profile workstation --yes --verify --dry-run; rc=$?
check "--verify --dry-run lists the checks and runs none" '[ $rc -eq 0 ] && grep -q "would check" "$T/out"'

echo "# full profile (one machine, Mode L, loopback)"
run --profile full --yes --dry-run; rc=$?
check "full dry run succeeds and executes nothing" '[ $rc -eq 0 ] && [ ! -s "$LOG" ] && [ ! -s "$CALLS" ]'
check "full: Server and Workstation components are all planned (Registrar only needs PostgreSQL), no agentic_trading" \
  'for p in DataFeeder NewsFeeder EventHub Analysts; do grep -q "git clone .*/$p" "$T/out" || exit 1; done; ! grep -q "git clone .*agentic_trading" "$T/out"'
check "full: two EventHub instances, the public one on 8704 and the private one on 8714, said so" 'grep -q "8704" "$T/out" && grep -q "8714" "$T/out" && grep -q "instance local" "$T/out" && grep -q "Mode L" "$T/out"'
check "full: no Proxy and no systemd (loopback only), said so" 'grep -q "Proxy.*NOT BUILT" "$T/out" && grep -qi "no Proxy" "$T/out"'
run --profile full --yes --approve-sudo; rc=$?   # v2.1: mode C asks for sudo once (the Server prefix); --yes alone never approves it
check "full stubbed run succeeds" '[ $rc -eq 0 ]'
check "full run: the public hub (default home) and the private hub (local, 8714) are both set up" \
  'grep -q "^setup.sh --non-interactive --home $T/opt/FinnDaemon-$VER/var/eventhub" "$LOG" && grep -q "^setup.sh --non-interactive --home $T/home/FinnDaemon/var/eventhub-local --instance local --port 8714" "$LOG"'
check "full run: the feeders' publish tokens come from the PUBLIC hub, the Analysts' hub tokens from the LOCAL one" \
  'grep -q "tokens create datafeeder-publish --scopes publish --source datafeeder" "$LOG" && grep -q "instance local tokens create waker --scopes read,ack" "$LOG" && ! grep -q "eventhub --home $T/opt/FinnDaemon-$VER/var/eventhub.* tokens create waker" "$LOG"'
check "full run: the Analysts get their DataFeeder and NewsFeeder read tokens from the real feeders (loopback)" 'grep -q "tokens create analysts .*--file $T/home/FinnDaemon/etc/secrets/analysts/datafeeder.token" "$LOG" && grep -q "tokens create analysts .*--file $T/home/FinnDaemon/etc/secrets/analysts/newsfeeder.token" "$LOG"'
check "full run: the verification stage passed" 'grep -q "PASS.*private hub token files" "$T/out" && ! grep -qE "^[[:space:]]*FAIL[[:space:]:]" "$T/out"'
check "full run: no private token file is shared with the public hub's secrets folder" '[ ! -e "$T/opt/FinnDaemon-$VER/var/eventhub/secrets/waker.token" ]'

echo "# the two meanings of profile are documented and kept apart"
check "README separates install profiles from the saved-settings profiles/ folder" 'grep -qi "install profile" "$ROOT/README.md" && grep -q "saved settings" "$ROOT/README.md" && grep -q -- "--profile workstation" "$ROOT/README.md"'
check "profiles/README.md says it is not --profile" 'grep -qi "not.*--profile\|--profile.*not" "$ROOT/profiles/README.md"'
check "CLAUDE.md lists this test" 'grep -q "test_install_profiles.sh" "$ROOT/CLAUDE.md"'
check "the setup never applies a saved-settings profile (profile apply is not called by setup.sh)" '! grep -q "profile.py\|profile apply" "$SETUP"'
check "bash -n on setup.sh and deploy/installprofile.sh" 'bash -n "$SETUP" && bash -n "$ROOT/deploy/installprofile.sh"'

echo; echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
