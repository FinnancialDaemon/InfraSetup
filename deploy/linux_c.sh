#!/usr/bin/env bash
# linux_c.sh: Linux install, mode C (design.md 4.14; D54/D55/D58). This machine
# is the Server AND the Workstation. Reached as `./setup.sh --mode C` on Linux
# (setup.sh hands over here). Mirrors deploy/macos_c.sh.
#   Server part       /opt/FinnDaemon-<version> (symlink /opt/FinnDaemon): one
#                     sudo step to create it and give it to you, then user-owned
#   Workstation part  $HOME/FinnDaemon
#   Services          user-level systemd units (systemctl --user link) when
#                     systemd is active, otherwise the pidfile supervisor
#                     (share/libexec/supervisor.sh): on demand, never at login
# Options
#   --backup-dir DIR      required, no default; refused inside either prefix
#   --dry-run             print the whole plan and run nothing
#   --yes                 do not ask "proceed?"; NEVER approves sudo
#   --approve-sudo        approve the sudo steps (prefix creation, apt install)
#   --manifest PATH       the stack manifest (default share/stack.manifest)
#   --generate-passwords  opt-in: random passwords for database roles
#   --pg-version N --pg-port N   system PostgreSQL major / port (default: installed, 5432)
#   --postgres no|existing|install  (default: install when none found)
#   --pg-host H --pg-user U --pg-admin-user U  (existing: your values)
#   --calendar NAME=EXPR  a job schedule, repeatable (systemd --user timers)
#   --min-disk-gb N       WARN when fewer than N GB free; no default
#   --token-ttl D         REQUIRED: lifetime of every token (Nd, 1d to 90d)
# Environment (tests): INFRA_UNAME_S, INFRA_OPT_ROOT, INFRA_FORCE_SYSTEMD,
#   PYTHON, PGPORT, INFRA_PG_PASSWORD, INFRA_PG_ETC. Bash 3.2 compatible.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
install_fingerprint() { printf '%s\n' "$@" | grep -vxE -e '--dry-run' -e '--yes' -e '--approve-sudo' -e '--approve-brew' | cksum | tr -d '\n' | tr ' ' '-'; }
FP="$(install_fingerprint "$@" 2>/dev/null)" || FP=""
DRY=0; YES=0; SUDO_OK=0; BK=""; MF=""; PGV=""; PGP=""; GENPW=0; CALS=()
MINGB=""; MD_ARGS=(); TTL=""; PG_MODE=""; PG_HOST=""; PG_USER=""; PG_ADMIN=""
die() { echo "setup (linux mode C): $*" >&2; exit 1; }
step() { echo; echo "== $*"; }
note() { echo "   $*"; }
run() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }
runok() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) [ "${2:-}" = C ] || die "this path is --mode C"; shift ;;
    --dry-run) DRY=1 ;; --yes) YES=1 ;; --approve-sudo) SUDO_OK=1 ;;
    --generate-passwords) GENPW=1 ;;
    --backup-dir) BK="${2:-}"; shift ;; --manifest) MF="${2:-}"; shift ;;
    --pg-version) PGV="${2:-}"; shift ;; --pg-port) PGP="${2:-}"; shift ;;
    --calendar) CALS+=("${2:-}"); shift ;;
    --postgres) PG_MODE="${2:-}"; shift ;;
    --pg-host) PG_HOST="${2:-}"; shift ;; --pg-user) PG_USER="${2:-}"; shift ;;
    --pg-admin-user) PG_ADMIN="${2:-}"; shift ;;
    --min-disk-gb) MINGB="${2:-}"; "$HERE/mindisk.sh" validate "$MINGB" 2>/dev/null || exit 2; [ $# -lt 2 ] || shift; MD_ARGS=(--min-disk-gb "$MINGB") ;;
    --token-ttl) TTL="${2:-}"; "$HERE/tokenttl.sh" validate "$TTL" || exit 1; [ $# -lt 2 ] || shift ;;
    -h|--help) sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done
[ -n "$TTL" ] || die "--token-ttl D is required (e.g. --token-ttl 30d; 1d to 90d, no default)"
[ -n "$BK" ] || die "--backup-dir DIR is required (no default)"
OPT="${INFRA_OPT_ROOT:-/opt}"; VER="$(head -n 1 "$ROOT/share/VERSION" 2>/dev/null)"
printf '%s' "$VER" | grep -qE '^[0-9]+\.[0-9]+(\.[0-9]+)?$' || die "share/VERSION must hold one release number (got '$VER')"
SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HOME/FinnDaemon"
HV="$SRV/var"; WV="$WS/var"
UN="${INFRA_UNAME_S:-$(uname -s)}"; [ "$UN" = Linux ] || die "mode C on Linux only (this is $UN)"
PY="${PYTHON:-python3.12}"
[ -n "$MF" ] || MF="$ROOT/share/stack.manifest"
[ -f "$MF" ] || die "--manifest $MF: file not found"
# validate backup dir (same as macos_c.sh)
phys() { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]).casefold())' "$1" 2>/dev/null || echo "$1"; }
BK="$(python3 -c 'import os,sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$BK" 2>/dev/null || echo "$BK")"
bkp="$(phys "$BK")"
for pfx in "$SRV" "$WS" "$LINK"; do
  pp="$(phys "$pfx")"; case "$bkp/" in "$pp"/*) die "--backup-dir $BK lies inside the prefix $pfx" ;; esac
done
for c in ${CALS[@]+"${CALS[@]}"}; do case "$c" in *=*) ;; *) die "--calendar takes NAME=EXPR (got '$c')" ;; esac; done
case "$PG_MODE" in ""|no|existing|install) ;; *) die "--postgres takes no|existing|install (got '$PG_MODE')" ;; esac
ME="$(id -un)"; GRP="$(id -gn)"
SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HOME/FinnDaemon"
HV="$SRV/var"; WV="$WS/var"
# systemd user manager detection: systemctl --user show-environment succeeds (or INFRA_FORCE_SYSTEMD)
HAVE_SYSTEMD=0
if [ "${INFRA_FORCE_SYSTEMD:-0}" = 1 ] || systemctl --user show-environment >/dev/null 2>&1; then HAVE_SYSTEMD=1; fi
SRVCOMPS="eventhub datafeeder newsfeeder screener registrar-hub predictor desk desk-intake"
WSCOMPS="analysts registrar eventhub-local"

step "Plan: Linux install, mode C, version $VER"
note "Server part:        $SRV   (symlink $LINK; you own it after one sudo step)"
note "Workstation part:   $WS"
note "prefix: $SRV   (/opt/FinnDaemon-<version>; the symlink $LINK points at the active one)"
note "prefix: $WS   (the Workstation part, unversioned, owned by you)"
note "layout: bin/ lib/ share/ etc/ (etc/secrets/<component>/) var/ in every prefix"
note "outside the prefixes, complete list: PostgreSQL (system default), the $LINK symlink, the links that register user units, --backup-dir"
note "services:           user-level systemd units (systemctl --user link) or the pidfile supervisor (share/libexec/supervisor.sh); jobs only for --calendar"
note "mode C: one user owns both prefixes and runs everything, no dedicated users: the separation of the Desk and the Server Operator is not enforced here (as on this Mac today). A Server database and a Workstation database never share a PostgreSQL role (R2)"
if [ "$HAVE_SYSTEMD" = 0 ]; then note "systemd: not available (WSL2 default): the pidfile supervisor (share/libexec/supervisor.sh) is installed and started on demand by finndaemon"; fi

# Step 1: Preflight (read-only)
step "1. Preflight (read-only)"
if [ "$DRY" -eq 1 ]; then
  echo "+ linux_preflight.sh --mode C --backup-dir $BK ${MD_ARGS[*]:-}"
else
  "$HERE/linux_preflight.sh" --mode C --backup-dir "$BK" ${MD_ARGS[@]+"${MD_ARGS[@]}"}
  pf=$?
  if [ "$pf" -ne 0 ]; then die "the preflight has FAIL rows (above): fix them, nothing was installed"; fi
fi

# Step 2: Stack manifest
step "2. Stack manifest (component, repository, branch)"
"$HERE/manifest.sh" ${MF:+--manifest "$MF"} print || die "the manifest is invalid (above)"

# Ask to proceed (dry run or --yes skips)
if [ "$DRY" -eq 0 ] && [ "$YES" -eq 0 ]; then
  printf 'Proceed with the install as described above (sudo only with --approve-sudo)? [y/N] ' >&2
  read -r r </dev/tty || true; case "$r" in y|Y|yes) ;; *) die "stopped by you" ;; esac
fi

# Step 3: Server prefix (the one step that may need sudo)
step "3. Server prefix ($SRV): the one step that needs sudo"
cur=""
if [ -L "$LINK" ]; then cur="$(readlink "$LINK")"; fi
DEFER=0
{ [ -n "$cur" ] && [ "$cur" != "$SRV" ]; } && DEFER=1
# On Linux /opt is root-owned: the Server prefix always needs sudo. In a dry
# run we print the sudo command so the owner sees the plan.
dir_sudo=1; [ -d "$SRV" ] && [ -O "$SRV" ] && dir_sudo=0
link_needed=0; [ "$DEFER" = 0 ] && [ "$cur" != "$SRV" ] && link_needed=1
link_sudo=1; [ "$DEFER" = 1 ] && link_sudo=0
if [ "$dir_sudo" = 1 ] || [ "$link_sudo" = 1 ]; then
  note "owner step approved with --approve-sudo (after you read this): only the commands marked sudo below need it"
else
  note "no sudo needed (the prefix and its symlink are already in place)"
fi
if { [ "$dir_sudo" = 1 ] || [ "$link_sudo" = 1 ]; } && [ "$SUDO_OK" = 0 ]; then
  [ "$dir_sudo" = 0 ] || echo "+ sudo install -d -o $ME -g $GRP $SRV"
  [ "$link_sudo" = 0 ] || echo "+ sudo ln -sfn $SRV $LINK"
  [ "$DRY" = 1 ] || die "the sudo step needs your approval: read the commands above, then re-run with --approve-sudo (--yes never approves sudo)"
else
  if [ "$dir_sudo" = 1 ]; then run sudo install -d -o "$ME" -g "$GRP" "$SRV"
  else run install -d -o "$ME" -g "$GRP" "$SRV"; fi
  if [ "$link_needed" = 1 ]; then
    if [ "$link_sudo" = 1 ]; then run sudo ln -sfn "$SRV" "$LINK"
    else run ln -sfn "$SRV" "$LINK"; fi
  elif [ "$DEFER" = 1 ]; then note "$LINK points at $cur (another version): not flipped, and nothing of that live install is touched"; fi
fi

RT="$SRV"; if [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$SRV" ]; then RT="$LINK"; fi

# Step 4: Layout (user-owned, no sudo): bin lib share etc var in both prefixes
step "4. Layout (user-owned: no sudo here)"
mkpart() {
  local pfx="$1"; shift
  run install -d -m 750 "$pfx" "$pfx/bin" "$pfx/lib" "$pfx/share" "$pfx/share/libexec" "$pfx/share/systemd-user" "$pfx/etc" "$pfx/var" "$pfx/var/run" "$pfx/var/log"
  run install -d -m 700 "$pfx/etc/secrets"
  local c
  for c in "$@"; do
    run install -d -m 700 "$pfx/etc/secrets/$c"
    run install -d -m 750 "$pfx/var/$c"
    if [ "$DRY" -eq 1 ]; then echo "+ ln -sfn ../../etc/secrets/$c $pfx/var/$c/secrets"
    elif [ -d "$pfx/var/$c/secrets" ] && [ ! -L "$pfx/var/$c/secrets" ]; then note "$pfx/var/$c/secrets is a real folder (kept)"
    else ln -sfn "../../etc/secrets/$c" "$pfx/var/$c/secrets"; fi
  done
}
mkpart "$SRV" $SRVCOMPS
mkpart "$WS" $WSCOMPS
run install -d -m 700 "$SRV/etc/secrets/backup"
run install -m 644 "$ROOT/share/VERSION" "$SRV/share/VERSION"
run install -m 644 "$ROOT/share/VERSION" "$WS/share/VERSION"
for f in desk_create_pg_roles.sql mindisk.sh linux_preflight.sh linux_pg.sh manifest.sh supervisor.sh pgdemand.sh layout.sh mkdsn.py pgrun.py verify.sh tokencheck.sh sqlite_backup.py profile.py wslcheck.sh; do
  [ -f "$HERE/$f" ] || continue; run install -m 755 "$HERE/$f" "$SRV/share/libexec/$f"
  run install -m 755 "$HERE/$f" "$WS/share/libexec/$f"
done
# linux_supervisor.sh becomes share/libexec/supervisor.sh so bin/finndaemon works
if [ -f "$HERE/linux_supervisor.sh" ]; then
  run install -m 755 "$HERE/linux_supervisor.sh" "$SRV/share/libexec/supervisor.sh"
  run install -m 755 "$HERE/linux_supervisor.sh" "$WS/share/libexec/supervisor.sh"
fi
run install -m 644 "$ROOT/share/stack.manifest" "$SRV/share/stack.manifest"
for f in finndaemon findaemon finndaemon-server; do run install -m 755 "$ROOT/bin/$f" "$SRV/bin/$f"; done
for f in finndaemon findaemon; do run install -m 755 "$ROOT/bin/$f" "$WS/bin/$f"; done
run install -m 755 "$ROOT/bin/finndaemon-workstation" "$WS/bin/finndaemon-workstation"
note "the finndaemon command of this install: $LINK/bin/finndaemon"
note "finndaemon-server: $LINK/bin/finndaemon-server (Server: PostgreSQL, EventHub, DataFeeder, NewsFeeder, Screener, Registrar-Hub, Predictor, Desk)"
note "finndaemon-workstation: $WS/bin/finndaemon-workstation (Workstation: private EventHub, personal Registrar, waker)"

# Step 5: PostgreSQL
step "5. PostgreSQL (system apt; never installed without --approve-sudo)"
PGA=()
[ -n "$PGV" ] && PGA+=(--pg-version "$PGV")
[ -n "$PGP" ] && PGA+=(--port "$PGP")
[ "$GENPW" -eq 0 ] || PGA+=(--generate-passwords)
[ "$DRY" -eq 0 ] || PGA+=(--dry-run)
case "$PG_MODE" in
  no) note "PostgreSQL: off (SQLite); the database-dependent components (Screener, Registrar-Hub, Predictor, Desk, personal Registrar) are skipped" ;;
  *) "$HERE/linux_pg.sh" ${PGA[@]+"${PGA[@]}"} detect; pgrc=$?
     if [ "$pgrc" -ne 0 ]; then
       if [ "$SUDO_OK" = 1 ]; then "$HERE/linux_pg.sh" ${PGA[@]+"${PGA[@]}"} --approve-sudo install || die "PostgreSQL could not be installed"
       elif [ "$DRY" -eq 1 ]; then note "(dry run) with --approve-sudo: apt-get install postgresql-${PGV:-17}"
       else die "no system PostgreSQL: do the steps above yourself, or re-run with --approve-sudo"; fi
     fi ;;
esac
if [ "$DRY" -eq 0 ] && [ "$PG_MODE" != no ] && { [ -n "$PGP" ] || [ -n "$PGV" ]; }; then
  ( umask 077; { [ -z "$PGP" ] || echo "PGPORT=$PGP"; [ -z "$PGV" ] || echo "PG_VERSION=$PGV"; } > "$SRV/etc/postgres.env" )
fi

# Step 6: Checkouts (one code checkout under $SRV/lib, from the manifest)
step "6. Checkouts (one code checkout under $SRV/lib, from the manifest)"
SYNC=(DataFeeder NewsFeeder EventHub Screener Registrar Desk Predictor Analysts)
"$HERE/manifest.sh" ${MF:+--manifest "$MF"} $([ "$DRY" -eq 0 ] || echo --dry-run) sync "$SRV/lib" "${SYNC[@]}" || die "a checkout failed (above): nothing after it was run"

# Step 7: Databases and roles
STEPS="$SRV/etc/install.steps"; WSTEPS="$WS/etc/install.steps"
if [ "$PG_MODE" != no ]; then
  step "7. Databases and roles (the projects' own scripts/create_pg_role.sql; passwords typed at psql's hidden prompt, never printed)"
  run install -d -m 700 "$WS/etc/secrets/registrar"
  run install -d -m 750 "$WV/registrar"
  [ "$DRY" -eq 1 ] || ln -sfn "../../etc/secrets/registrar" "$WS/var/registrar/secrets" 2>/dev/null || true
  PGA2=()
  [ -n "$PGV" ] && PGA2+=(--pg-version "$PGV")
  [ -n "$PGP" ] && PGA2+=(--port "$PGP")
  [ "$GENPW" -eq 0 ] || PGA2+=(--generate-passwords)
  [ "$DRY" -eq 0 ] || PGA2+=(--dry-run)
  [ "$SUDO_OK" = 1 ] && PGA2+=(--approve-sudo)
  echo "+ $HERE/linux_pg.sh ${PGA2[*]:-} --srv $SRV --ws $WS --lib $SRV/lib roles"
  "$HERE/linux_pg.sh" ${PGA2[@]+"${PGA2[@]}"} --srv "$SRV" --ws "$WS" --lib "$SRV/lib" roles || die "the PostgreSQL step failed (above)"
else
  note "step 7 skipped (PostgreSQL is off: no roles or DSNs)"
fi

# Step 8: Components (one checkout under $SRV/lib, component setup with tokens)
step "8. Components"
L="$SRV/lib"
must() { [ "$DRY" -eq 1 ] || [ -e "$1" ] || die "$1 is missing"; }
phys_file() { local r; r="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1" 2>/dev/null)" && [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }; r="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" && printf '%s/%s\n' "$r" "$(basename "$1")" || printf '%s\n' "$1"; }
mk_token() {
  local cli="$1" home="$2" name="$3" file="$4" scopes="${5:-}" source="${6:-}" inst="${7:-}"
  if [ -e "$file" ]; then note "token file $file already exists (kept)"; return 0; fi
  file="$(phys_file "$file")"
  must "$cli"
  echo "+ env FINNDAEMON_HOME=$HV $cli --home $home ${inst:+--instance $inst }tokens create $name ${scopes:+--scopes $scopes }${source:+--source $source }--ttl $TTL --file $file"
  [ "$DRY" -eq 1 ] && return 0
  ( umask 077; mkdir -p "$(dirname "$file")" 2>/dev/null; env FINNDAEMON_HOME="$HV" "$cli" --home "$home" ${inst:+--instance "$inst"} tokens create "$name" ${scopes:+--scopes "$scopes"} ${source:+--source "$source"} --ttl "$TTL" --file "$file" ) || note "token create failed (above): create it yourself"
  [ -f "$file" ] && chmod 600 "$file" 2>/dev/null || true
}
ensure_kind() {   # ensure_kind CLI HOME NAME KEYS SOURCES [WATCH_FLAG]
  local cli="$1" home="$2" name="$3" keys="$4" sources="$5" wf="${6:-no}"
  local add_wf=() set_wf=(--no-watch-filtered)
  if [ "$wf" = yes ]; then add_wf=(--watch-filtered); set_wf=(--watch-filtered); fi
  must "$cli"
  if [ "$DRY" -eq 1 ]; then
    echo "+ $cli --home $home kinds add $name --keys $keys --sources $sources${add_wf:+ ${add_wf[*]}}   (or kinds set if present)"
    return 0
  fi
  if "$cli" --home "$home" kinds list 2>/dev/null | awk '{print $1}' | grep -qxF "$name"; then
    runok "$cli" --home "$home" kinds set "$name" --keys "$keys" --sources "$sources" "${set_wf[@]}" || note "could not update event kind $name (above)"
  else
    runok "$cli" --home "$home" kinds add "$name" --keys "$keys" --sources "$sources" ${add_wf[@]+"${add_wf[@]}"} || note "could not register event kind $name (above)"
  fi
}
already() {
  local sf="$1" n="$2" cli="$3" port="${4:-}" f up="not running"; shift 4
  [ -n "$FP" ] && grep -qxF "$n $FP" "$sf" 2>/dev/null || return 1
  [ -x "$cli" ] && "$cli" --help >/dev/null 2>&1 || return 1
  for f in "$@"; do [ -e "$f" ] || return 1; done
  if [ -n "$port" ]; then
    if python3 -I -c 'import socket,sys; s=socket.socket(); s.settimeout(0.5); sys.exit(0 if s.connect_ex(("127.0.0.1",int(sys.argv[1])))==0 else 1)' "$port" 2>/dev/null; then up="running on $port"; fi
  fi
  note "$n: already installed and configured: $([ "$DRY" -eq 1 ] && echo 'would be skipped' || echo skipped) ($up)"
  return 0
}
mark() { [ "$DRY" -eq 1 ] || [ -z "$FP" ] && return 0; grep -qxF "$2 $FP" "$1" 2>/dev/null && return 0; ( umask 077; echo "$2 $FP" >> "$1" ) 2>/dev/null || true; }
seed_lists() {
  local dl_dir="$HERE/default_lists"
  local df_cli="$L/DataFeeder/.venv/bin/datafeeder" nf_cli="$L/NewsFeeder/.venv/bin/newsfeeder"
  local df_home="$HV/datafeeder" nf_home="$HV/newsfeeder"
  local name f out rc line syms=()
  if [ ! -d "$dl_dir" ]; then
    note "default_lists dir not found at $dl_dir: skipping list seeding"
    return 0
  fi
  for name in universe watchlist priority benchmarks; do
    f="$dl_dir/$name.txt"
    [ -f "$f" ] || continue
    syms=()
    while IFS= read -r line || [ -n "$line" ]; do
      line="${line%%#*}"
      line="${line#"${line%%[![:space:]]*}"}"
      line="${line%"${line##*[![:space:]]}"}"
      [ -n "$line" ] && syms+=("$line")
    done < "$f"
    if [ "${#syms[@]}" -eq 0 ]; then
      note "default_lists/$name.txt has no symbols: skipping"
      continue
    fi
    if [ "$DRY" -eq 1 ]; then
      echo "+ (if missing/empty) $df_cli --home $df_home lists create $name && $df_cli --home $df_home lists add $name ${syms[*]}"
      echo "+ (if missing/empty) $nf_cli --home $nf_home lists import $name $f"
      continue
    fi
    if [ -x "$df_cli" ]; then
      out="$("$df_cli" --home "$df_home" lists show "$name" 2>&1)"; rc=$?
      if [ "$rc" -eq 0 ]; then
        if printf '%s\n' "$out" | grep -qE '^  [^[:space:](].*[[:space:]]+since '; then
          note "DataFeeder list $name: already has members (kept)"
        else
          runok "$df_cli" --home "$df_home" lists add "$name" ${syms[@]+"${syms[@]}"} || note "could not seed DataFeeder list $name (above)"
        fi
      elif [ "$rc" -eq 2 ]; then
        runok "$df_cli" --home "$df_home" lists create "$name" && runok "$df_cli" --home "$df_home" lists add "$name" ${syms[@]+"${syms[@]}"} || note "could not create/seed DataFeeder list $name (above)"
      else
        note "DataFeeder list $name: skipped (lists show exited $rc)"
      fi
    else
      note "DataFeeder CLI not found at $df_cli: skipping list $name"
    fi
    if [ -x "$nf_cli" ]; then
      out="$("$nf_cli" --home "$nf_home" lists show "$name" 2>&1)"; rc=$?
      if [ "$rc" -eq 0 ]; then
        if printf '%s\n' "$out" | grep -qE '^  [^[:space:](].*[[:space:]]+since '; then
          note "NewsFeeder list $name: already has members (kept)"
        else
          runok "$nf_cli" --home "$nf_home" lists import "$name" "$f" || note "could not seed NewsFeeder list $name (above)"
        fi
      elif [ "$rc" -eq 2 ]; then
        runok "$nf_cli" --home "$nf_home" lists import "$name" "$f" || note "could not create/seed NewsFeeder list $name (above)"
      else
        note "NewsFeeder list $name: skipped (lists show exited $rc)"
      fi
    else
      note "NewsFeeder CLI not found at $nf_cli: skipping list $name"
    fi
  done
}
seed_hub_settings() {
  local rg_cli="$L/Registrar/.venv/bin/registrar" rg_home="$HV/registrar-hub"
  local kv k v out rc
  local defaults=(
    "calendar_symbol=SPY"
    "max_filing_lag_sessions=1"
    "min_sample_size=30"
    "confidence_level=0.95"
    "bootstrap_seed=42"
    "bootstrap_resamples=10000"
    "gate_min_closed_filled=50"
    "gate_min_span_days=90"
    "gate_min_mean_excess_pct=0.50"
  )
  if [ "$DRY" -eq 1 ]; then
    for kv in "${defaults[@]}"; do
      k="${kv%%=*}"; v="${kv#*=}"
      echo "+ (if UNSET) env REGISTRAR_HOME=$rg_home $rg_cli --plane hub settings set $k $v"
    done
    return 0
  fi
  if [ ! -x "$rg_cli" ]; then
    note "Registrar CLI not found at $rg_cli: skipping Hub settings seed"
    return 0
  fi
  out="$(env REGISTRAR_HOME="$rg_home" "$rg_cli" --plane hub settings show 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    note "warning: registrar --plane hub settings show failed (exit $rc); skipping Hub settings seed"
    return 0
  fi
  for kv in "${defaults[@]}"; do
    k="${kv%%=*}"; v="${kv#*=}"
    if printf '%s\n' "$out" | grep -qxF "$k = UNSET"; then
      runok env REGISTRAR_HOME="$rg_home" "$rg_cli" --plane hub settings set "$k" "$v" || note "could not set Hub setting $k (above)"
    else
      note "Hub setting $k: already set (kept)"
    fi
  done
}
seed_predictor_settings() {
  local pr_cli="$L/Predictor/.venv/bin/predictor" pr_home="$HV/predictor"
  local kv k v k_re out rc
  local defaults=(
    "min_sample_size=50"
    "evaluation.train_months=6"
    "evaluation.test_months=2"
    "evaluation.step_months=1"
    "holdout.start=2027-01-01"
    "holdout.end=2027-03-31"
    "http.timeout_s=15"
    "hub.url=http://127.0.0.1:${HUB_PORT:-8707}"
    "hub.token_file=$pr_home/secrets/hub.token"
    "screener.url=http://127.0.0.1:${SCREENER_PORT:-8705}"
    "screener.token_file=$pr_home/secrets/screener.token"
  )
  if [ "$DRY" -eq 1 ]; then
    for kv in "${defaults[@]}"; do
      k="${kv%%=*}"; v="${kv#*=}"
      echo "+ (if unset) $pr_cli --home $pr_home config set $k $v"
    done
    return 0
  fi
  if [ ! -x "$pr_cli" ]; then
    note "Predictor CLI not found at $pr_cli: skipping Predictor settings seed"
    return 0
  fi
  out="$("$pr_cli" --home "$pr_home" config show 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    note "warning: predictor config show failed (exit $rc); skipping Predictor settings seed"
    return 0
  fi
  for kv in "${defaults[@]}"; do
    k="${kv%%=*}"; v="${kv#*=}"
    k_re="${k//./\\.}"
    if printf '%s\n' "$out" | grep -qE "^${k_re}[[:space:]]+unset$"; then
      runok "$pr_cli" --home "$pr_home" config set "$k" "$v" || note "could not set Predictor setting $k (above)"
    else
      note "Predictor setting $k: already set (kept)"
    fi
  done
}

if [ "$PG_MODE" != no ]; then
echo "-- EventHub (S4, 8704)"
if already "$STEPS" eventhub "$L/EventHub/.venv/bin/eventhub" 8704; then :; else
  must "$L/EventHub/install.sh"; run "$L/EventHub/install.sh"
  run "$L/EventHub/setup.sh" --non-interactive --home "$HV/eventhub"
  mark "$STEPS" eventhub; fi
echo "-- DataFeeder (S2, 8703)"
if already "$STEPS" datafeeder "$L/DataFeeder/.venv/bin/datafeeder" 8703 "$HV/datafeeder/secrets/agents.token" "$HV/datafeeder/secrets/eventhub-publish.token"; then :; else
  must "$L/DataFeeder/install.sh"; run "$L/DataFeeder/install.sh" --with-postgres
  run "$L/DataFeeder/setup.sh" --non-interactive --home "$HV/datafeeder" --token-name agents --token-file "$(phys_file "$HV/datafeeder/secrets/agents.token")" --backend postgres --pg-dsn-file "$HV/datafeeder/secrets/pg.dsn"
  mk_token "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" datafeeder-publish "$HV/datafeeder/secrets/eventhub-publish.token" publish datafeeder
  mark "$STEPS" datafeeder; fi
echo "-- NewsFeeder (S3, 8701)"
if already "$STEPS" newsfeeder "$L/NewsFeeder/.venv/bin/newsfeeder" 8701 "$HV/newsfeeder/secrets/agents.token" "$HV/newsfeeder/secrets/eventhub-publish.token"; then :; else
  must "$L/NewsFeeder/install.sh"; run "$L/NewsFeeder/install.sh" --with-postgres
  run "$L/NewsFeeder/setup.sh" --non-interactive --home "$HV/newsfeeder" --token-name agents --token-file "$(phys_file "$HV/newsfeeder/secrets/agents.token")" --backend postgres --pg-dsn-file "$HV/newsfeeder/secrets/pg.dsn"
  mk_token "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" newsfeeder-publish "$HV/newsfeeder/secrets/eventhub-publish.token" publish newsfeeder
  mark "$STEPS" newsfeeder; fi
echo "-- Default ticker lists (seed if missing/empty)"
seed_lists
echo "-- EODHD API key (optional; prices and news counts)"
if [ "$DRY" -eq 1 ]; then note "would ask for it, hidden (Enter skips), for: $HV/datafeeder and $HV/newsfeeder"
elif [ "$YES" -eq 1 ]; then note "--yes: not asked; put the key in <home>/secrets/eodhd.token yourself (one line, mode 600) for: $HV/datafeeder and $HV/newsfeeder"
elif [ ! -t 0 ] && [ -z "${INFRA_PIPED_KEY:-}" ]; then note "no terminal: not asked (put the key in <home>/secrets/eodhd.token yourself, mode 600)"   # piped lines are never taken as a key
else "$HERE/eodhdkey.sh" "$HV/datafeeder" "$HV/newsfeeder" || note "the EODHD key was not stored (above); the install goes on"; fi
if [ "$DRY" -eq 1 ]; then
  note "eodhd-refresh: if NewsFeeder supports it and $HV/newsfeeder/secrets/eodhd.token exists, runs: newsfeeder --home $HV/newsfeeder eodhd-refresh set --list universe --limit 20 --business-interval 3600 --off-interval 21600"
elif [ -s "$HV/newsfeeder/secrets/eodhd.token" ] && [ -x "$L/NewsFeeder/.venv/bin/newsfeeder" ] && "$L/NewsFeeder/.venv/bin/newsfeeder" --home "$HV/newsfeeder" eodhd-refresh --help >/dev/null 2>&1; then
  runok "$L/NewsFeeder/.venv/bin/newsfeeder" --home "$HV/newsfeeder" eodhd-refresh set --list universe --limit 20 --business-interval 3600 --off-interval 21600 || note "could not configure NewsFeeder eodhd-refresh (above)"
fi
echo "-- Screener (S5, 8705)"
if already "$STEPS" screener "$L/Screener/.venv/bin/screener" 8705 "$HV/screener/secrets/datafeeder.token" "$HV/screener/secrets/newsfeeder.token" "$HV/screener/secrets/eventhub-publish.token"; then :; else
  must "$L/Screener/install.sh"; run "$L/Screener/install.sh" --with-tests
  run "$L/Screener/setup.sh" --home "$HV/screener"
  mk_token "$L/DataFeeder/.venv/bin/datafeeder" "$HV/datafeeder" screener "$HV/screener/secrets/datafeeder.token" ""
  mk_token "$L/NewsFeeder/.venv/bin/newsfeeder" "$HV/newsfeeder" screener "$HV/screener/secrets/newsfeeder.token" ""
  mk_token "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" screener-publish "$HV/screener/secrets/eventhub-publish.token" publish screener
  mark "$STEPS" screener; fi
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" eod_closed "as_of,symbols_with_bar,universe_size" screener no
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" idea_published "idea_id,horizon,strategy,asset_class,profile,url" screener no
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" idea_graded "idea_id,horizon_days,excess_bp,url" screener no
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" price_drop "price,prev_close,change_bp,level,quote_ts,list" screener no
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" ticker_status "symbol,status,reason" screener no
echo "-- Registrar-Hub (S13, 8707; Registrar checkout, plane hub)"
if already "$STEPS" registrar-hub "$L/Registrar/.venv/bin/registrar" 8707 "$HV/registrar-hub/secrets/datafeeder.token" "$HV/registrar-hub/secrets/eventhub-publish.token"; then :; else
  must "$L/Registrar/pyproject.toml"
  if [ "$DRY" -eq 1 ] || [ -x "$L/Registrar/install.sh" ]; then run "$L/Registrar/install.sh" --python "$(command -v "$PY" || echo "$PY")"; else echo "+ (Registrar needs a venv)"; fi
  run env REGISTRAR_HOME="$HV/registrar-hub" "$L/Registrar/.venv/bin/registrar" --plane hub migrate
  runok env REGISTRAR_HOME="$HV/registrar-hub" "$L/Registrar/.venv/bin/registrar" --plane hub doctor || note "registrar --plane hub doctor reported problems (expected until the owner's numbers are set)"
  seed_hub_settings
  mk_token "$L/DataFeeder/.venv/bin/datafeeder" "$HV/datafeeder" registrar-hub "$HV/registrar-hub/secrets/datafeeder.token" ""
  mk_token "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" registrar-hub-publish "$HV/registrar-hub/secrets/eventhub-publish.token" publish registrar
  mark "$STEPS" registrar-hub; fi
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" thesis_published "thesis_id,horizon,origin,url" registrar no
ensure_kind "$L/EventHub/.venv/bin/eventhub" "$HV/eventhub" thesis_updated "thesis_id,move,price,url" registrar no
echo "-- Predictor (S14, 8708)"
if already "$STEPS" predictor "$L/Predictor/.venv/bin/predictor" 8708; then :; else
  must "$L/Predictor/pyproject.toml"
  if [ "$DRY" -eq 1 ] || [ -x "$L/Predictor/install.sh" ]; then run "$L/Predictor/install.sh" --python "$(command -v "$PY" || echo "$PY")"; else echo "+ (Predictor needs a venv)"; fi
  run env FINNDAEMON_HOME="$HV" "$L/Predictor/setup.sh" --home "$HV/predictor"
  if [ -e "$HV/predictor/secrets/hub.token" ]; then
    note "token file $HV/predictor/secrets/hub.token already exists (kept)"
  else
    hub_tok="$(phys_file "$HV/predictor/secrets/hub.token")"
    if [ "$DRY" -eq 1 ]; then
      echo "+ env REGISTRAR_HOME=$HV/registrar-hub $L/Registrar/.venv/bin/registrar --plane hub token create predictor --ttl $TTL --file $hub_tok"
    else
      must "$L/Registrar/.venv/bin/registrar"
      ( umask 077; mkdir -p "$(dirname "$hub_tok")" 2>/dev/null; env REGISTRAR_HOME="$HV/registrar-hub" "$L/Registrar/.venv/bin/registrar" --plane hub token create predictor --ttl "$TTL" --file "$hub_tok" ) || note "registrar hub token create failed (above): create it yourself"
      [ -f "$hub_tok" ] && chmod 600 "$hub_tok" 2>/dev/null || true
    fi
  fi
  seed_predictor_settings
  mark "$STEPS" predictor; fi
echo "-- Desk (S12, intake 8706)"
if already "$STEPS" desk "$L/Desk/.venv/bin/desk" 8706; then :; else
  must "$L/Desk/pyproject.toml"
  if [ "$DRY" -eq 1 ] || [ -x "$L/Desk/install.sh" ]; then run "$L/Desk/install.sh"; else echo "+ (Desk needs a venv)"; fi
  run "$L/Desk/setup.sh" --home "$HV/desk"
  mark "$STEPS" desk; fi
echo "-- private EventHub (W6, instance local, 127.0.0.1:8714)"
if already "$WSTEPS" events-local "$L/EventHub/.venv/bin/eventhub" 8714; then :; else
  run "$L/EventHub/setup.sh" --non-interactive --home "$WV/eventhub-local" --instance local --port 8714
  mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" analysts "$WV/analysts/secrets/eventhub.token" read "" local
  mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" waker "$WV/analysts/secrets/waker.token" read,ack "" local
  mark "$WSTEPS" events-local; fi
echo "-- Analysts (finn)"
if already "$WSTEPS" analysts "$L/Analysts/.venv/bin/finn" "" "$WV/analysts/secrets/datafeeder.token" "$WV/analysts/secrets/newsfeeder.token" "$WV/analysts/secrets/eventhub.token" "$WV/analysts/secrets/waker.token" "$WV/analysts/secrets/eventhub-manual.token"; then :; else
  must "$L/Analysts/install.sh"; run "$L/Analysts/install.sh"
  run "$L/Analysts/setup.sh" --non-interactive --home "$WV/analysts"
  mk_token "$L/DataFeeder/.venv/bin/datafeeder" "$HV/datafeeder" analysts "$WV/analysts/secrets/datafeeder.token" ""
  mk_token "$L/NewsFeeder/.venv/bin/newsfeeder" "$HV/newsfeeder" analysts "$WV/analysts/secrets/newsfeeder.token" ""
  mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" eventhub-manual "$WV/analysts/secrets/eventhub-manual.token" publish manual local
  mark "$WSTEPS" analysts; fi
echo "-- Analyst and Counsel hosts (optional)"
DH=("$L/Desk/.venv/bin/desk" "$HV/desk" "$SRV/etc/secrets/desk" "$HV/desk/hosts")
if [ "$DRY" -eq 1 ]; then note "would ask how the Analyst and the Counsel run (API or agent): $HERE/deskhosts.sh ${DH[*]}"
elif [ "$YES" -eq 1 ] || { [ ! -t 0 ] && [ -z "${INFRA_PIPED_KEY:-}" ]; }; then note "not asked (--yes or no terminal); later: $HERE/deskhosts.sh ${DH[*]}"
else "$HERE/deskhosts.sh" "${DH[@]}" || note "the Analyst and Counsel hosts were not configured (above); the install goes on"; fi
echo "-- personal Registrar (W7): code from $L/Registrar, home in $WV/registrar"
run install -d -m 750 "$WV/registrar"
if [ "$DEFER" = 1 ]; then :; elif [ "$DRY" -eq 1 ]; then echo "+ ln -sfn $L/Registrar/.venv/bin/registrar $WS/bin/registrar"
else run ln -sfn "$L/Registrar/.venv/bin/registrar" "$WS/bin/registrar"; fi
RGP="$L/Registrar/.venv/bin/registrar"
if already "$WSTEPS" registrar-personal "$RGP" "" "$WV/registrar"; then :; else
  run env REGISTRAR_HOME="$WV/registrar" "$RGP" --role-prefix registrar_personal_ migrate
  runok env REGISTRAR_HOME="$WV/registrar" "$RGP" --role-prefix registrar_personal_ doctor || note "personal Registrar doctor reported problems (read them above)"
  mark "$WSTEPS" registrar-personal; fi
note "personal Registrar database: registrar_personal, roles registrar_personal_owner|app|ro|release|predictor; DSNs written to $WV/registrar/secrets/db.env and release.env (mode 600); migrated with registrar --role-prefix registrar_personal_ migrate, then doctor"
else
  # PG_MODE = no: SQLite mode, skip Server components
  echo "-- Analysts (finn) only (PostgreSQL is off)"
  must "$L/Analysts/install.sh" 2>/dev/null || true
  [ "$DRY" -eq 1 ] || run install -d -m 750 "$WS/var/analysts" "$WS/var/registrar" "$WS/var/eventhub-local"
  [ "$DRY" -eq 1 ] || run install -d -m 700 "$WS/etc/secrets/analysts" "$WS/etc/secrets/registrar"
  [ "$DRY" -eq 1 ] || ln -sfn "../../etc/secrets/analysts" "$WS/var/analysts/secrets" 2>/dev/null || true
  [ "$DRY" -eq 1 ] || ln -sfn "../../etc/secrets/registrar" "$WS/var/registrar/secrets" 2>/dev/null || true
  [ "$DRY" -eq 1 ] || ln -sfn "../../etc/secrets/eventhub-local" "$WS/var/eventhub-local/secrets" 2>/dev/null || true
  run "$L/Analysts/setup.sh" --non-interactive --home "$WV/analysts" 2>/dev/null || note "Analysts setup skipped (not checked out yet)"
  mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" analysts "$WV/analysts/secrets/eventhub.token" read "" local 2>/dev/null || true
  mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" waker "$WV/analysts/secrets/waker.token" read,ack "" local 2>/dev/null || true
  echo "-- personal Registrar home (database is registrar_personal, made by step 7)"
  run install -d -m 750 "$WV/registrar"
  if [ "$DRY" -eq 1 ]; then echo "+ ln -sfn $L/Registrar/.venv/bin/registrar $WS/bin/registrar"
  else run ln -sfn "$L/Registrar/.venv/bin/registrar" "$WS/bin/registrar" 2>/dev/null || true; fi
  echo "-- private EventHub (W6, instance local, 127.0.0.1:8714)"
  run "$L/EventHub/setup.sh" --non-interactive --home "$WV/eventhub-local" --instance local --port 8714 2>/dev/null || note "EventHub setup skipped"
  mark "$WSTEPS" events-local
fi

# Step 9: Service management
step "9. Service management"
if [ "$HAVE_SYSTEMD" = 1 ]; then
  # Render systemd user units from deploy/systemd/ templates
  note "systemd user manager detected: user-level units in $SRV/share/systemd-user/"
  ULIST="eventhub datafeeder newsfeeder screener registrar-hub predictor desk waker"
  RENDERED=""
  for u in $ULIST; do
    f="finndaemon-$u.service"
    [ -f "$HERE/systemd/$f" ] || continue
    RENDERED="$RENDERED $f"
    echo "+ render $f -> $LINK/share/systemd-user/$f (user unit: no User/Group/Protect)"
    if [ "$DRY" -ne 1 ]; then
      mkdir -p "$SRV/share/systemd-user"
      sed -e "s#@CODE_DIR@#$LINK/lib#g" \
          -e "s#@FINNDAEMON_HOME@#$LINK/var#g" \
          -e "s#@SECRETS_DIR@#$SRV/etc/secrets#g" \
          -e "s#@USER@#$ME#g" -e "s#@DESK_USER@#$ME#g" \
          -e "s#@DESK_RUN_CALENDAR@#${DK_RUN_CAL:-*-*-* 03:00:00}#g" \
          -e "/^User=/d" -e "/^Group=/d" \
          -e "/^Protect[A-Za-z]*=/d" -e "/^ReadWritePaths=/d" \
          -e "/^Private[A-Za-z]*=/d" -e "/^Restrict[A-Za-z]*=/d" \
          -e "/^SystemCall/d" -e "/^Capability/d" -e "/^NoNewPrivileges=/d" \
          -e "/^IPAddress/d" -e "/^LockPersonality=/d" -e "/^UMask=/d" \
          -e "s#^WantedBy=finndaemon.target#WantedBy=default.target#" \
          -e "/^PartOf=finndaemon.target/d" \
          "$HERE/systemd/$f" > "$SRV/share/systemd-user/$f"
    fi
  done
  if [ "$PG_MODE" != no ]; then
    render_user_unit() {   # render_user_unit TEMPLATE_FILE OUT_FILE [EXTRA_SED...]
      local src="$1" dst="$2"; shift 2
      sed -e "s#@CODE_DIR@#$LINK/lib#g" \
          -e "s#@FINNDAEMON_HOME@#$LINK/var#g" \
          -e "s#@SECRETS_DIR@#$SRV/etc/secrets#g" \
          -e "s#@USER@#$ME#g" -e "s#@DESK_USER@#$ME#g" \
          -e "s#@HUB_INGEST_CALENDAR@#${HUB_INGEST_CAL:-Mon..Fri *-*-* *:0/15}#g" \
          -e "s#@DESK_RUN_CALENDAR@#${DESK_RUN_CAL:-${DK_RUN_CAL:-Mon..Fri *-*-* *:0/15}}#g" \
          -e "s#@SCREENER_RUN_CALENDAR@#${SCREENER_RUN_CAL:-Mon..Fri *-*-* 18:30:00}#g" \
          -e "s#@SCREENER_GRADE_CALENDAR@#${SCREENER_GRADE_CAL:-Mon..Fri *-*-* 18:40:00}#g" \
          -e "s#@PREDICTOR_SCORE_CALENDAR@#${PREDICTOR_SCORE_CAL:-Mon..Fri *-*-* 17:30:00}#g" \
          -e "s#@PREDICTOR_TRAIN_CALENDAR@#${PREDICTOR_TRAIN_CAL:-Sat *-*-* 09:00:00}#g" \
          -e "/^User=/d" -e "/^Group=/d" \
          -e "/^Protect[A-Za-z]*=/d" -e "/^ReadWritePaths=/d" \
          -e "/^Private[A-Za-z]*=/d" -e "/^Restrict[A-Za-z]*=/d" \
          -e "/^SystemCall/d" -e "/^Capability/d" -e "/^NoNewPrivileges=/d" \
          -e "/^IPAddress/d" -e "/^LockPersonality=/d" -e "/^UMask=/d" \
          -e "s#^WantedBy=finndaemon.target#WantedBy=default.target#" \
          -e "/^PartOf=finndaemon.target/d" \
          "$@" "$src" > "$dst"
    }
    echo "+ render finndaemon-registrar-hub-relay.{service,timer} -> $LINK/share/systemd-user/ (default: ${HUB_RELAY_CAL:-*:0/5})"
    echo "+ render finndaemon-registrar-hub-track.{service,timer} -> $LINK/share/systemd-user/ (default: ${HUB_TRACK_CAL:-Mon..Fri *-*-* 18:45:00}; runs track then gate-snapshot)"
    echo "+ render finndaemon-registrar-hub-ingest.{service,timer} -> $LINK/share/systemd-user/ (default: ${HUB_INGEST_CAL:-Mon..Fri *-*-* *:0/15})"
    echo "+ render finndaemon-desk-run.{service,timer} -> $LINK/share/systemd-user/ (default: ${DESK_RUN_CAL:-${DK_RUN_CAL:-Mon..Fri *-*-* *:0/15}}; --max-candidates 5)"
    echo "+ render finndaemon-screener-coverage.{service,timer} -> $LINK/share/systemd-user/ (default: ${SCREENER_COVERAGE_CAL:-Mon..Fri *-*-* 18:15:00})"
    echo "+ render finndaemon-screener-run.{service,timer} -> $LINK/share/systemd-user/ (default: ${SCREENER_RUN_CAL:-Mon..Fri *-*-* 18:30:00})"
    echo "+ render finndaemon-screener-grade.{service,timer} -> $LINK/share/systemd-user/ (default: ${SCREENER_GRADE_CAL:-Mon..Fri *-*-* 18:40:00})"
    echo "+ render finndaemon-predictor-score.{service,timer} -> $LINK/share/systemd-user/ (default: ${PREDICTOR_SCORE_CAL:-Mon..Fri *-*-* 17:30:00})"
    echo "+ render finndaemon-predictor-train.{service,timer} -> $LINK/share/systemd-user/ (default: ${PREDICTOR_TRAIN_CAL:-Sat *-*-* 09:00:00})"
    RENDERED="$RENDERED finndaemon-registrar-hub-relay.service finndaemon-registrar-hub-relay.timer finndaemon-registrar-hub-track.service finndaemon-registrar-hub-track.timer finndaemon-registrar-hub-ingest.service finndaemon-registrar-hub-ingest.timer finndaemon-desk-run.service finndaemon-desk-run.timer finndaemon-screener-coverage.service finndaemon-screener-coverage.timer finndaemon-screener-run.service finndaemon-screener-run.timer finndaemon-screener-grade.service finndaemon-screener-grade.timer finndaemon-predictor-score.service finndaemon-predictor-score.timer finndaemon-predictor-train.service finndaemon-predictor-train.timer"
    if [ "$DRY" -ne 1 ]; then
      mkdir -p "$SRV/share/systemd-user"
      cat > "$SRV/share/systemd-user/finndaemon-registrar-hub-relay.service" <<EOF
[Unit]
Description=FinnancialDaemon Registrar-Hub job: relay outbox to EventHub
After=network-online.target postgresql.service finndaemon-eventhub.service

[Service]
Type=oneshot
Environment=FINNDAEMON_HOME=$LINK/var
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=REGISTRAR_HOME=$LINK/var/registrar-hub
Environment=EVENTHUB_URL=http://127.0.0.1:8704/v1
Environment=EVENTHUB_TOKEN_FILE=$LINK/var/registrar-hub/secrets/eventhub-publish.token
ExecStart=$LINK/lib/Registrar/.venv/bin/registrar --plane hub relay --once
EOF
      cat > "$SRV/share/systemd-user/finndaemon-registrar-hub-relay.timer" <<EOF
[Unit]
Description=FinnancialDaemon Registrar-Hub relay schedule (default: every 5 minutes)

[Timer]
OnCalendar=${HUB_RELAY_CAL:-*:0/5}
Persistent=false

[Install]
WantedBy=timers.target
EOF
      cat > "$SRV/share/systemd-user/finndaemon-registrar-hub-track.service" <<EOF
[Unit]
Description=FinnancialDaemon Registrar-Hub job: shadow tracking and gate snapshot
After=network-online.target postgresql.service

[Service]
Type=oneshot
Environment=FINNDAEMON_HOME=$LINK/var
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=REGISTRAR_HOME=$LINK/var/registrar-hub
ExecStart=$LINK/lib/Registrar/.venv/bin/registrar --plane hub track
ExecStart=$LINK/lib/Registrar/.venv/bin/registrar --plane hub gate-snapshot
EOF
      cat > "$SRV/share/systemd-user/finndaemon-registrar-hub-track.timer" <<EOF
[Unit]
Description=FinnancialDaemon Registrar-Hub track and gate-snapshot schedule (default: weekday after close)

[Timer]
OnCalendar=${HUB_TRACK_CAL:-Mon..Fri *-*-* 18:45:00}
Persistent=false

[Install]
WantedBy=timers.target
EOF
      render_user_unit "$HERE/systemd/finndaemon-registrar-hub-ingest.service" "$SRV/share/systemd-user/finndaemon-registrar-hub-ingest.service"
      render_user_unit "$HERE/systemd/finndaemon-registrar-hub-ingest.timer" "$SRV/share/systemd-user/finndaemon-registrar-hub-ingest.timer"
      render_user_unit "$HERE/systemd/finndaemon-desk-run.service" "$SRV/share/systemd-user/finndaemon-desk-run.service" -e "s#/desk run\$#/desk run --max-candidates 5#"
      render_user_unit "$HERE/systemd/finndaemon-desk-run.timer" "$SRV/share/systemd-user/finndaemon-desk-run.timer"
      cat > "$SRV/share/systemd-user/finndaemon-screener-coverage.service" <<EOF
[Unit]
Description=FinnancialDaemon Screener job: coverage
After=network-online.target postgresql.service finndaemon-datafeeder.service finndaemon-eventhub.service

[Service]
Type=oneshot
Environment=FINNDAEMON_HOME=$LINK/var
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStart=$LINK/lib/Screener/.venv/bin/screener --home $LINK/var/screener coverage
SuccessExitStatus=3
EOF
      cat > "$SRV/share/systemd-user/finndaemon-screener-coverage.timer" <<EOF
[Unit]
Description=FinnancialDaemon Screener coverage schedule (default: weekday after close)

[Timer]
OnCalendar=${SCREENER_COVERAGE_CAL:-Mon..Fri *-*-* 18:15:00}
Persistent=false

[Install]
WantedBy=timers.target
EOF
      render_user_unit "$HERE/systemd/finndaemon-screener-run.service" "$SRV/share/systemd-user/finndaemon-screener-run.service"
      render_user_unit "$HERE/systemd/finndaemon-screener-run.timer" "$SRV/share/systemd-user/finndaemon-screener-run.timer"
      render_user_unit "$HERE/systemd/finndaemon-screener-grade.service" "$SRV/share/systemd-user/finndaemon-screener-grade.service"
      render_user_unit "$HERE/systemd/finndaemon-screener-grade.timer" "$SRV/share/systemd-user/finndaemon-screener-grade.timer"
      render_user_unit "$HERE/systemd/finndaemon-predictor-score.service" "$SRV/share/systemd-user/finndaemon-predictor-score.service"
      render_user_unit "$HERE/systemd/finndaemon-predictor-score.timer" "$SRV/share/systemd-user/finndaemon-predictor-score.timer"
      render_user_unit "$HERE/systemd/finndaemon-predictor-train.service" "$SRV/share/systemd-user/finndaemon-predictor-train.service"
      render_user_unit "$HERE/systemd/finndaemon-predictor-train.timer" "$SRV/share/systemd-user/finndaemon-predictor-train.timer"
    fi
  fi
  run install -d -m 755 "$SRV/share/systemd-user"
  if [ "$DRY" = 1 ]; then
    for f in $RENDERED; do run systemctl --user link "$LINK/share/systemd-user/$f"; done
  else
    for f in "$SRV/share/systemd-user/"*.service "$SRV/share/systemd-user/"*.timer; do
      [ -e "$f" ] || continue
      b="$(basename "$f")"
      run systemctl --user link "$LINK/share/systemd-user/$b"
    done
  fi
  run systemctl --user daemon-reload
  if [ "$PG_MODE" != no ]; then
    run systemctl --user enable --now finndaemon-registrar-hub-relay.timer finndaemon-registrar-hub-track.timer finndaemon-registrar-hub-ingest.timer finndaemon-desk-run.timer finndaemon-screener-coverage.timer finndaemon-screener-run.timer finndaemon-screener-grade.timer finndaemon-predictor-score.timer finndaemon-predictor-train.timer
  fi
  note "linked, not enabled or started: nothing runs until you start it"
  note "to survive logout, run yourself: loginctl enable-linger $ME (NOT VERIFIED; WSL2 needs systemd enabled)"
  if [ "$PG_MODE" = no ]; then note "no job timers: PostgreSQL is off and the Registrar jobs need it"; fi
elif [ -n "${CALS[*]}" ]; then
  note "systemd not available (WSL2 default): jobs need systemd --user timers; the pidfile supervisor is installed at share/libexec/supervisor.sh"
fi
if [ "$HAVE_SYSTEMD" = 0 ] && [ "$PG_MODE" != no ]; then
  note "default Hub cron lines (without systemd, add to crontab -e with flock -n):"
  note "  */5 * * * * flock -n /tmp/finn-hub-relay.lock env REGISTRAR_HOME=$LINK/var/registrar-hub EVENTHUB_URL=http://127.0.0.1:8704/v1 EVENTHUB_TOKEN_FILE=$LINK/var/registrar-hub/secrets/eventhub-publish.token $LINK/lib/Registrar/.venv/bin/registrar --plane hub relay --once"
  note "  45 18 * * 1-5 flock -n /tmp/finn-hub-track.lock env REGISTRAR_HOME=$LINK/var/registrar-hub sh -c '$LINK/lib/Registrar/.venv/bin/registrar --plane hub track && $LINK/lib/Registrar/.venv/bin/registrar --plane hub gate-snapshot'"
  note "  */15 * * * 1-5 flock -n /tmp/finn-hub-ingest.lock env REGISTRAR_HOME=$LINK/var/registrar-hub $LINK/lib/Registrar/.venv/bin/registrar --plane hub ingest --desk $LINK/var/desk"
  note "  */15 * * * 1-5 flock -n /tmp/finn-desk-run.lock env FINNDAEMON_HOME=$LINK/var DESK_STARTED_BY=scheduler $LINK/lib/Desk/.venv/bin/desk --home $LINK/var/desk run --max-candidates 5"
  note "  15 18 * * 1-5 flock -n /tmp/finn-screener-coverage.lock env FINNDAEMON_HOME=$LINK/var $LINK/lib/Screener/.venv/bin/screener --home $LINK/var/screener coverage"
  note "  30 18 * * 1-5 flock -n /tmp/finn-screener-run.lock env FINNDAEMON_HOME=$LINK/var $LINK/lib/Screener/.venv/bin/screener --home $LINK/var/screener run"
  note "  40 18 * * 1-5 flock -n /tmp/finn-screener-grade.lock env FINNDAEMON_HOME=$LINK/var $LINK/lib/Screener/.venv/bin/screener --home $LINK/var/screener grade"
  note "  30 17 * * 1-5 flock -n /tmp/finn-predictor-score.lock env FINNDAEMON_HOME=$LINK/var $LINK/lib/Predictor/.venv/bin/predictor --home $LINK/var/predictor score"
  note "  0 9 * * 6 flock -n /tmp/finn-predictor-train.lock env FINNDAEMON_HOME=$LINK/var $LINK/lib/Predictor/.venv/bin/predictor --home $LINK/var/predictor train"
fi

# Step 9b: Calendar timers (systemd --user; only the calendars you give)
if [ "${#CALS[@]}" -gt 0 ]; then
  step "9b. Workstation job timers (systemd --user; only the calendars you gave)"
  if [ "$HAVE_SYSTEMD" != 1 ]; then
    note "no systemd: calendar timers are not installed (use systemd or run the jobs yourself)"
  else
    for c in ${CALS[@]+"${CALS[@]}"}; do
      n="${c%%=*}"; e="${c#*=}"
      _t="${TMPDIR:-/tmp}/_finndaemon_render"; _t="${_t:-/tmp}"
      case "$n" in
        personal-label|personal-track)
          [ "$PG_MODE" = no ] && { note "$n skipped: needs PostgreSQL"; continue; }
          echo "+ render finndaemon-$n.service -> $WS/share/systemd-user/finndaemon-$n.service (timer)"
          [ "$DRY" -eq 1 ] || mkdir -p "$_t" "$WS/share/systemd-user"
          printf '[Unit]\nDescription=FinnancialDaemon Workstation job %s\n\n[Service]\nType=oneshot\nEnvironment=PYTHONDONTWRITEBYTECODE=1\nEnvironment=REGISTRAR_HOME=%s\nExecStart=%s/Registrar/.venv/bin/registrar %s\n' "$n" "$WS/var/registrar" "$LINK/lib" "${n#personal-}" > "$_t/finndaemon-$n.service"
          printf '[Unit]\nDescription=FinnancialDaemon Workstation job %s schedule (set by you)\n\n[Timer]\nOnCalendar=%s\nPersistent=false\n\n[Install]\nWantedBy=timers.target\n' "$n" "$e" > "$_t/finndaemon-$n.timer"
          run install -m 644 "$_t/finndaemon-$n.service" "$WS/share/systemd-user/finndaemon-$n.service"
          run install -m 644 "$_t/finndaemon-$n.timer" "$WS/share/systemd-user/finndaemon-$n.timer"
          run systemctl --user link "$WS/share/systemd-user/finndaemon-$n.service"
          run systemctl --user link "$WS/share/systemd-user/finndaemon-$n.timer"
          run systemctl --user daemon-reload
          run systemctl --user enable --now "finndaemon-$n.timer"
          ;;
        submissions-poll)
          echo "+ render finndaemon-$n.service -> $WS/share/systemd-user/finndaemon-$n.service (timer)"
          [ "$DRY" -eq 1 ] || mkdir -p "$_t" "$WS/share/systemd-user"
          printf '[Unit]\nDescription=FinnancialDaemon Workstation job %s\n\n[Service]\nType=oneshot\nEnvironment=PYTHONDONTWRITEBYTECODE=1\nEnvironment=FINN_AGENT_ROLE=scheduler\nExecStart=%s/Analysts/.venv/bin/finn submissions poll\n' "$n" "$LINK/lib" > "$_t/finndaemon-$n.service"
          printf '[Unit]\nDescription=FinnancialDaemon Workstation job %s schedule (set by you)\n\n[Timer]\nOnCalendar=%s\nPersistent=false\n\n[Install]\nWantedBy=timers.target\n' "$n" "$e" > "$_t/finndaemon-$n.timer"
          run install -m 644 "$_t/finndaemon-$n.service" "$WS/share/systemd-user/finndaemon-$n.service"
          run install -m 644 "$_t/finndaemon-$n.timer" "$WS/share/systemd-user/finndaemon-$n.timer"
          run systemctl --user link "$WS/share/systemd-user/finndaemon-$n.service"
          run systemctl --user link "$WS/share/systemd-user/finndaemon-$n.timer"
          run systemctl --user daemon-reload
          run systemctl --user enable --now "finndaemon-$n.timer"
          ;;
        *) note "$n: unknown job (calendars: personal-label, personal-track, submissions-poll)"; continue ;;
      esac
    done
  fi
fi

# Step 10: Postinstall help
step "10. What is yours to do next (nothing below was done or defaulted)"
"$HERE/postinstall_help.sh" --platform linux --role full --bin "$SRV/bin" --ws-bin "$WS/bin" --backup-dir "$BK" --infra "$ROOT"
echo
echo "   - tokens (each with --ttl N, your N, a file you name):"
echo "      registrar --plane hub token create NAME --ttl N --file PATH   predictor token create NAME --ttl N --file PATH   finn user add NAME --ttl N"
echo "   - settings that stay your numbers: see docs/deploy_ubuntu.md (Screener profile, Hub numbers, Predictor config, Desk host settings, budget caps, watch lists)"
echo "   - back up before any change:   see docs/deploy_ubuntu.md (Backups)"
echo "   - old homes:       see the migration plan printed by the preflight (never run for you)"
echo
echo "done$([ "$DRY" -eq 1 ] && echo ' (dry run: nothing was changed)')"
