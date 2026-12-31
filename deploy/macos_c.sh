#!/usr/bin/env bash
# macOS install, mode C (design.md 4.14): this Mac is the Server AND the Workstation. Reached as `./setup.sh --mode C` on macOS (setup.sh hands over here).
#   Server part       /opt/FinnDaemon-<version> (symlink /opt/FinnDaemon): one sudo step to create it and give it to you, then user-owned
#   Workstation part  $HOME/FinnDaemon
#   Services          the `finndaemon` supervisor (deploy/supervisor.sh): user-level launchd agents, started on demand, never at login
# Options
#   --backup-dir DIR      required, no default; refused inside either prefix (symlinks and case resolved)
#   --dry-run             print the whole plan and run nothing (no clone, no sudo, no brew, no launchctl)
#   --yes                 do not ask "proceed?"; NEVER approves sudo or brew
#   --approve-sudo        approve the one sudo step (creating /opt/FinnDaemon-<version> and the /opt/FinnDaemon symlink)
#   --approve-brew        approve `brew install postgresql@17` when no Homebrew PostgreSQL is installed (an installed one is always used)
#   --manifest PATH       the stack manifest (default share/stack.manifest): component -> repository -> branch
#   --generate-passwords  opt-in: the database roles get random passwords made here (never typed, shown or logged; desk_owner gets none); default: you type them
#   --pg-version N  --pg-port N     the Homebrew PostgreSQL major / port (default: the installed one, 5432)
#   --calendar NAME=EXPR  a job's schedule, repeatable: screener-run screener-grade screener-drop predictor-train predictor-score hub-ingest hub-track
#                         desk-run backup, and the Workstation's personal-label personal-track submissions-poll. Only the calendars you pass are
#                         scheduled (no defaults); EXPR: '*-*-* HH:MM' or 'Mon..Fri *-*-* HH:MM'.
#   --min-disk-gb N       WARN (never FAIL) when fewer than N GB are free on the prefix disk or the PostgreSQL data disk; no default, unset = report only
#   --token-ttl D         REQUIRED: the lifetime of every token created here, passed as --ttl D to each `tokens create` (Nd, 1d to 90d, e.g. 30d; no default)
#   (--predictor-train-calendar / --predictor-score-calendar are the Linux systemd spelling: on macOS use --calendar predictor-train=EXPR)
# Environment (tests): INFRA_OPT_ROOT (/opt), INFRA_LAUNCHAGENTS_DIR, INFRA_UNAME_S, PYTHON. Bash 3.2 compatible.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
# The fingerprint of the command line (without --dry-run, --yes and the approve flags): a step is recorded with it, so it is skipped only when the same command is run
# again. Another option can change what a step makes (a token for --register-opencode, a watch list, a manifest branch): then every step runs again, as it always did.
install_fingerprint() { printf '%s\n' "$@" | grep -vxE -e '--dry-run' -e '--yes' -e '--approve-sudo' -e '--approve-brew' | cksum | tr -d '\n' | tr ' ' '-'; }   # cksum is always there (python3 may not be installed yet)
FP="$(install_fingerprint "$@" 2>/dev/null)" || FP=""   # empty (a tool is missing): no step is ever skipped, the install is unaffected
DRY=0; YES=0; SUDO_OK=0; BREW_OK=0; BK=""; MF=""; PGV=""; PGP=""; GENPW=0; CALS=(); MINGB=""; MD_ARGS=(); TTL=""
die() { echo "setup (macOS mode C): $*" >&2; exit 1; }
step() { echo; echo "== $*"; }
note() { echo "   $*"; }
run() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@" || die "failed (exit $?): $*"; }   # a failed step stops the install: nothing after it runs on a broken base
runok() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }   # a step whose failure is only reported
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) [ "${2:-}" = C ] || die "this path is --mode C"; shift ;;
    --dry-run) DRY=1 ;; --yes) YES=1 ;; --approve-sudo) SUDO_OK=1 ;; --approve-brew) BREW_OK=1 ;; --generate-passwords) GENPW=1 ;;
    --backup-dir) BK="${2:-}"; shift ;; --manifest) MF="${2:-}"; shift ;;
    --pg-version) PGV="${2:-}"; shift ;; --pg-port) PGP="${2:-}"; shift ;;
    --include) [ "${2:-}" = proxy ] && die "--include proxy is mode A (Server) only"; die "--include is not an option of mode C (every component is always part of it)" ;;
    --calendar) CALS+=("${2:-}"); shift ;;
    --min-disk-gb) MINGB="${2:-}"; "$HERE/mindisk.sh" validate "$MINGB" || exit 1; MD_ARGS=(--min-disk-gb "$MINGB"); [ $# -lt 2 ] || shift ;;
    --token-ttl) TTL="${2:-}"; "$HERE/tokenttl.sh" validate "$TTL" || exit 1; [ $# -lt 2 ] || shift ;;
    --predictor-train-calendar|--predictor-score-calendar) die "$1 is the Linux systemd spelling (OnCalendar); on macOS use --calendar predictor-${1#--predictor-}=EXPR with the same job name (predictor-train or predictor-score)" ;;
    -h|--help) sed -n "2,20p" "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (this path accepts: --backup-dir --dry-run --yes --approve-sudo --approve-brew --manifest --pg-version --pg-port --generate-passwords --calendar --min-disk-gb --token-ttl; see --help)" ;;
  esac
  shift
done
[ -n "$TTL" ] || die "--token-ttl D is required (e.g. --token-ttl 30d; 1d to 90d, no default): every token this install creates gets it as --ttl"
[ -n "$BK" ] || die "--backup-dir DIR is required (no default; a folder outside both prefixes)"
OPT="${INFRA_OPT_ROOT:-/opt}"; VER="$(head -n 1 "$ROOT/share/VERSION" 2>/dev/null)"
printf '%s' "$VER" | grep -qE '^[0-9]+\.[0-9]+(\.[0-9]+)?$' || die "share/VERSION must hold one release number such as 2.1 (got '$VER')"
SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HOME/FinnDaemon"; HV="$SRV/var"; WV="$WS/var"
UN="${INFRA_UNAME_S:-$(uname -s)}"; [ "$UN" = Darwin ] || die "mode C on macOS only (this is $UN)"
PY="${PYTHON:-python3.12}"
LA="${INFRA_LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}"
MF_ARGS=(); [ -z "$MF" ] || MF_ARGS=(--manifest "$MF")
[ -z "$MF" ] || [ -f "$MF" ] || die "--manifest $MF: file not found"
phys() { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]).casefold())' "$1"; }
BK="$(python3 -c 'import os,sys; print(os.path.realpath(os.path.expanduser(sys.argv[1])))' "$BK")"   # absolute: a job runs with another working directory
bkp="$(phys "$BK")"
for pfx in "$SRV" "$WS" "$LINK"; do
  pp="$(phys "$pfx")"
  case "$bkp/" in "$pp"/*) die "--backup-dir $BK lies inside the prefix $pfx: a backup next to the data it protects is no backup" ;; esac
done
# jobs: validate the calendars now (converted exactly or refused; nothing is guessed)
for c in ${CALS[@]+"${CALS[@]}"}; do
  case "$c" in *=*) ;; *) die "--calendar takes NAME=EXPR (got '$c')" ;; esac
done
if [ "${#CALS[@]}" -gt 0 ]; then
  "$HERE/supervisor.sh" --prefix "$ROOT" --dry-run --backup-dir "$BK" jobs install "${CALS[@]}" >/dev/null 2>"${TMPDIR:-/tmp}/finn-cal.$$" || { cat "${TMPDIR:-/tmp}/finn-cal.$$" >&2; rm -f "${TMPDIR:-/tmp}/finn-cal.$$"; die "a --calendar was refused (above): nothing was installed"; }
  rm -f "${TMPDIR:-/tmp}/finn-cal.$$"
fi
ME="$(id -un)"; GRP="$(id -gn)"
SRVCOMPS="eventhub datafeeder newsfeeder screener registrar-hub predictor desk desk-intake"
WSCOMPS="analysts registrar eventhub-local"

step "Plan: macOS install, mode C, version $VER"
note "Server part:        $SRV   (symlink $LINK; you own it after one sudo step)"
note "Workstation part:   $WS"
note "services:           the finndaemon supervisor (user-level launchd agents, on demand); jobs only for the calendars you pass${CALS:+ (${#CALS[@]})}"
note "backup dir:         $BK"
note "outside the prefixes, complete list: PostgreSQL (Homebrew, the one existing cluster: the Hub, the Desk and the personal Registrar get their own databases and roles in it), the $LINK symlink, ~/Library/LaunchAgents links of scheduled jobs, --backup-dir"
note "this installer writes a model credential only when you type it at its hidden prompt; it never decides a token value, a setting number, a calendar or a profile"

step "1. Preflight (read-only)"
PGPORT="${PGP:-${PGPORT:-5432}}" "$HERE/macos_preflight.sh" --mode C --backup-dir "$BK" ${MD_ARGS[@]+"${MD_ARGS[@]}"}; pf=$?
if [ "$pf" -ne 0 ] && [ "$DRY" -eq 0 ]; then die "the preflight has FAIL rows (above): fix them, nothing was installed"; fi
[ "$pf" -eq 0 ] || note "(dry run) the preflight has FAIL rows: a real run stops here until they are fixed"

step "2. Stack manifest (component, repository, branch)"
"$HERE/manifest.sh" ${MF_ARGS[@]+"${MF_ARGS[@]}"} print || die "the manifest is invalid (above)"

if [ "$DRY" -eq 0 ] && [ "$YES" -eq 0 ]; then printf 'Proceed with the install as described above (the next step may use sudo, only with --approve-sudo)? [y/N] '; read -r r </dev/tty; case "$r" in y|Y|yes) ;; *) die "stopped by you" ;; esac; fi
step "3. Server prefix ($SRV): the one step that may need sudo"
cur=""; [ -L "$LINK" ] && cur="$(readlink "$LINK")"
DEFER=0; { [ -n "$cur" ] && [ "$cur" != "$SRV" ]; } && DEFER=1
opt_w=0; [ -d "$OPT" ] && [ -w "$OPT" ] && opt_w=1
dir_sudo=1; { [ -d "$SRV" ] && [ -O "$SRV" ]; } || [ "$opt_w" = 1 ] && dir_sudo=0
link_needed=0; [ "$DEFER" = 0 ] && [ "$cur" != "$SRV" ] && link_needed=1
link_sudo=0; [ "$link_needed" = 1 ] && [ "$opt_w" = 0 ] && link_sudo=1
if [ "$dir_sudo" = 1 ] || [ "$link_sudo" = 1 ]; then
  note "owner step approved with --approve-sudo (after you read this): only the commands marked sudo below need it"
else note "no sudo needed ($OPT is writable by you, or the prefix and its symlink are already in place)"; fi
if { [ "$dir_sudo" = 1 ] || [ "$link_sudo" = 1 ]; } && [ "$SUDO_OK" = 0 ]; then
  [ "$dir_sudo" = 0 ] || echo "+ sudo install -d -o $ME -g $GRP $SRV"
  [ "$link_sudo" = 0 ] || echo "+ sudo ln -sfn $SRV $LINK"
  [ "$DRY" -eq 1 ] || die "the sudo step needs your approval: read the commands above, then re-run with --approve-sudo (--yes never approves sudo)"
else
  if [ "$dir_sudo" = 1 ]; then run sudo install -d -o "$ME" -g "$GRP" "$SRV"; else run install -d -o "$ME" -g "$GRP" "$SRV"; fi
  if [ "$link_needed" = 1 ]; then if [ "$link_sudo" = 1 ]; then run sudo ln -sfn "$SRV" "$LINK"; else run ln -sfn "$SRV" "$LINK"; fi
  elif [ "$DEFER" = 1 ]; then note "$LINK points at $cur (another version): not flipped, and nothing of that live install is touched: its Workstation links and job agents are left as they are; ./setup.sh upgrade --mode C switches"; fi
fi
RT="$SRV"; [ -L "$LINK" ] && [ "$(readlink "$LINK")" = "$SRV" ] && RT="$LINK"   # runtime paths in plists name the symlink when it is ours

step "4. Layout (user-owned, no sudo): bin lib share etc var in both prefixes; secrets 700, files 600"
mkpart() {
  local pfx="$1"; shift
  run install -d -m 750 "$pfx" "$pfx/bin" "$pfx/lib" "$pfx/share" "$pfx/share/libexec" "$pfx/etc" "$pfx/var" "$pfx/var/run" "$pfx/var/log"
  run install -d -m 700 "$pfx/etc/secrets"
  local c
  for c in "$@"; do
    run install -d -m 700 "$pfx/etc/secrets/$c"
    case "$c" in desk-intake) continue ;; esac
    run install -d -m 750 "$pfx/var/$c"
    if [ "$DRY" -eq 1 ]; then echo "+ ln -sfn ../../etc/secrets/$c $pfx/var/$c/secrets"
    elif [ -d "$pfx/var/$c/secrets" ] && [ ! -L "$pfx/var/$c/secrets" ]; then note "$pfx/var/$c/secrets is a real folder (kept, not linked into etc/secrets/$c)"
    else ln -sfn "../../etc/secrets/$c" "$pfx/var/$c/secrets"; fi
  done
}
mkpart "$SRV" $SRVCOMPS
mkpart "$WS" $WSCOMPS
run install -m 644 "$ROOT/share/VERSION" "$SRV/share/VERSION"
[ "$DEFER" = 1 ] || run install -m 644 "$ROOT/share/VERSION" "$WS/share/VERSION"
for f in desk_create_pg_roles.sql mindisk.sh macos_preflight.sh macos_pg.sh manifest.sh supervisor.sh pgdemand.sh launchd.py layout.sh mkdsn.py pgrun.py backup.sh restore.sh verify.sh tokencheck.sh sqlite_backup.py profile.py wslcheck.sh; do
  [ -f "$HERE/$f" ] || continue; run install -m 755 "$HERE/$f" "$SRV/share/libexec/$f"
done
run install -m 644 "$ROOT/share/stack.manifest" "$SRV/share/stack.manifest"
for f in finndaemon findaemon finndaemon-server; do run install -m 755 "$ROOT/bin/$f" "$SRV/bin/$f"; done
[ "$DEFER" = 1 ] || run install -m 755 "$ROOT/bin/finndaemon-workstation" "$WS/bin/finndaemon-workstation"
note "the finndaemon command of this install: $LINK/bin/finndaemon  (add $LINK/bin and $WS/bin to your PATH yourself; nothing edits your shell files)"
note "two clearly named scripts over it: $LINK/bin/finndaemon-server (prints SERVER first: PostgreSQL, EventHub, DataFeeder, NewsFeeder, Screener, Registrar-Hub, Predictor, Desk) and $WS/bin/finndaemon-workstation (prints WORKSTATION first: private EventHub, personal database, Waker, Operator Tools); each: start|stop|status [SERVICE...], check, logs [SERVICE] [-n N]"

step "5. PostgreSQL (Homebrew; never installed without --approve-brew)"
PGA=(); [ -z "$PGV" ] || PGA+=(--pg-version "$PGV"); [ -z "$PGP" ] || PGA+=(--port "$PGP"); [ "$GENPW" -eq 0 ] || PGA+=(--generate-passwords); [ "$DRY" -eq 0 ] || PGA+=(--dry-run)
"$HERE/macos_pg.sh" ${PGA[@]+"${PGA[@]}"} detect; pgrc=$?
if [ "$pgrc" -ne 0 ]; then
  if [ "$BREW_OK" = 1 ]; then "$HERE/macos_pg.sh" ${PGA[@]+"${PGA[@]}"} --approve-brew install || die "PostgreSQL could not be installed"
  elif [ "$DRY" -eq 1 ]; then note "(dry run) with --approve-brew the install step would run: brew install postgresql@${PGV:-17}"
  else die "no Homebrew PostgreSQL: do the steps above yourself, or re-run with --approve-brew"; fi
fi

if [ "$DRY" -eq 0 ] && { [ -n "$PGV" ] || [ -n "$PGP" ]; }; then ( umask 077; { [ -z "$PGP" ] || echo "PGPORT=$PGP"; [ -z "$PGV" ] || echo "PG_VERSION=$PGV"; } > "$SRV/etc/postgres.env" ); fi   # the supervisor reads it
step "6. Checkouts (one code checkout under $SRV/lib, from the manifest)"
SYNC=(DataFeeder NewsFeeder EventHub Screener Registrar Desk Predictor Analysts)
"$HERE/manifest.sh" ${MF_ARGS[@]+"${MF_ARGS[@]}"} $([ "$DRY" -eq 0 ] || echo --dry-run) sync "$SRV/lib" "${SYNC[@]}" || die "a checkout failed (above): nothing after it was run"

step "7. Databases and roles (the projects' own scripts/create_pg_role.sql; passwords typed at psql's hidden prompt, never printed)"
"$HERE/macos_pg.sh" ${PGA[@]+"${PGA[@]}"} --srv "$SRV" --ws "$WS" --lib "$SRV/lib" roles || die "the PostgreSQL step failed (above)"

step "8. Components"
L="$SRV/lib"
must() { [ "$DRY" -eq 1 ] || [ -e "$1" ] || die "$1 is missing"; }
phys_file() { local r; r="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1" 2>/dev/null)" && [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }; r="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" && printf '%s/%s\n' "$r" "$(basename "$1")" || printf '%s\n' "$1"; }   # the services refuse a --file with a symlink in any ancestor (var/<c>/secrets is one; /var and /tmp are on macOS)
mk_token() {   # mk_token CLI HOME NAME FILE SCOPES [SOURCE [INSTANCE]]: at the owning service's CLI; an existing file is never replaced; the value goes to the file only
  local cli="$1" home="$2" name="$3" file="$4" scopes="$5" source="${6:-}" inst="${7:-}" a=()
  if [ -e "$file" ]; then note "token file $file already exists (kept)"; return 0; fi
  file="$(phys_file "$file")"
  [ -z "$inst" ] || a+=(--instance "$inst")
  [ -z "$scopes" ] || a+=(--scopes "$scopes"); [ -z "$source" ] || a+=(--source "$source")
  must "$cli"
  ( umask 077; [ "$DRY" -eq 1 ] || mkdir -p "$(dirname "$file")" 2>/dev/null; run "$cli" --home "$home" ${inst:+--instance "$inst"} tokens create "$name" ${scopes:+--scopes "$scopes"} ${source:+--source "$source"} --ttl "$TTL" --file "$file" ) || exit $?
  [ "$DRY" -eq 1 ] || { [ -f "$file" ] && chmod 600 "$file" 2>/dev/null || true; }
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
venv() {   # venv DIR EXTRA: a plain venv for a checkout that ships no install.sh
  must "$1/pyproject.toml"
  if [ "$DRY" -eq 0 ] && [ -x "$1/.venv/bin/python" ]; then note "$1/.venv already exists (kept)"; else run "$PY" -m venv "$1/.venv"; fi
  run "$1/.venv/bin/pip" install --quiet -e "$1$2"
}
STEPS="$SRV/etc/install.steps"; WSTEPS="$WS/etc/install.steps"; SKIP_HINT=0
# A step is SKIPPED on a re-run only when all three hold: it finished in an earlier run (a line `NAME FINGERPRINT` of install.steps, the fingerprint being that of this command line), its program still runs
# (`CLI --help` exits 0) and the token files it made are still there. Whether its daemon is running is only reported: this installer never starts one.
# To redo a step, remove its line from install.steps (or change an option). Nothing is skipped because a directory merely exists.
already() {   # already STATEFILE NAME CLI PORT [FILE...]: 0 (and says so) when the step can be skipped
  local sf="$1" n="$2" cli="$3" port="$4" f up="not running"; shift 4
  [ -n "$FP" ] && grep -qxF "$n $FP" "$sf" 2>/dev/null || return 1
  [ -x "$cli" ] && "$cli" --help >/dev/null 2>&1 || return 1
  for f in "$@"; do [ -e "$f" ] || return 1; done
  if [ -n "$port" ] && python3 -I -c 'import socket,sys
s = socket.socket(); s.settimeout(0.5)
sys.exit(0 if s.connect_ex(("127.0.0.1", int(sys.argv[1]))) == 0 else 1)' "$port" 2>/dev/null; then up="running on $port"; fi
  note "$n: already installed and configured: $([ "$DRY" -eq 1 ] && echo 'would be skipped' || echo skipped) ($up)"
  if [ "$SKIP_HINT" = 0 ]; then SKIP_HINT=1; note "(to redo a step, remove its line from $sf or $WSTEPS)"; fi
  return 0
}
mark() {   # mark STATEFILE NAME: this step finished (only reached when every command of it succeeded: a failed step stops the install)
  [ "$DRY" -eq 1 ] || [ -z "$FP" ] && return 0
  grep -qxF "$2 $FP" "$1" 2>/dev/null && return 0
  ( umask 077; echo "$2 $FP" >> "$1" ) || die "could not record the step $2 in $1"
}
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
echo "-- Registrar-Hub (S13, 8707; the Registrar checkout, plane hub)"
if already "$STEPS" registrar-hub "$L/Registrar/.venv/bin/registrar" 8707 "$HV/registrar-hub/secrets/datafeeder.token" "$HV/registrar-hub/secrets/eventhub-publish.token"; then :; else
venv "$L/Registrar" "[test]"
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
if [ "$DRY" -eq 1 ] || [ -x "$L/Predictor/install.sh" ]; then run "$L/Predictor/install.sh" --python "$(command -v "$PY" || echo "$PY")"; else venv "$L/Predictor" ""; fi
run env FINNDAEMON_HOME="$HV" "$L/Predictor/setup.sh" --home "$HV/predictor"
seed_predictor_settings
mark "$STEPS" predictor; fi
echo "-- Desk (S12, intake 8706; run job)"
if already "$STEPS" desk "$L/Desk/.venv/bin/desk" 8706; then :; else
venv "$L/Desk" "[test]"
mark "$STEPS" desk; fi
echo "-- Analyst and Counsel hosts (optional)"
DH=("$L/Desk/.venv/bin/desk" "$HV/desk" "$SRV/etc/secrets/desk" "$HV/desk/hosts")
if [ "$DRY" -eq 1 ]; then note "would ask how the Analyst and the Counsel run (API with your key, or an agent program)"
elif [ "$YES" -eq 1 ] || { [ ! -t 0 ] && [ -z "${INFRA_PIPED_KEY:-}" ]; }; then note "not asked (--yes or no terminal); later: $HERE/deskhosts.sh ${DH[*]}"
else "$HERE/deskhosts.sh" "${DH[@]}" || note "the Analyst and Counsel hosts were not configured (above); the install goes on"; fi
echo "-- Private EventHub (W6: instance local, 127.0.0.1:8714, own home)"
if already "$WSTEPS" events-local "$L/EventHub/.venv/bin/eventhub" 8714; then :; else
run "$L/EventHub/setup.sh" --non-interactive --home "$WV/eventhub-local" --instance local --port 8714
mark "$WSTEPS" events-local; fi
echo "-- Analysts, Operator tools (finn) and the Workstation"
if already "$WSTEPS" analysts "$L/Analysts/.venv/bin/analysts" "" "$WV/analysts/secrets/datafeeder.token" "$WV/analysts/secrets/newsfeeder.token" "$WV/analysts/secrets/eventhub.token" "$WV/analysts/secrets/waker.token" "$WV/analysts/secrets/eventhub-manual.token"; then :; else
must "$L/Analysts/install.sh"; run "$L/Analysts/install.sh"
run "$L/Analysts/setup.sh" --non-interactive --home "$WV/analysts"
mk_token "$L/DataFeeder/.venv/bin/datafeeder" "$HV/datafeeder" analysts "$WV/analysts/secrets/datafeeder.token" ""
mk_token "$L/NewsFeeder/.venv/bin/newsfeeder" "$HV/newsfeeder" analysts "$WV/analysts/secrets/newsfeeder.token" ""
mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" analysts "$WV/analysts/secrets/eventhub.token" read "" local
mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" waker "$WV/analysts/secrets/waker.token" read,ack "" local
mk_token "$L/EventHub/.venv/bin/eventhub" "$WV/eventhub-local" eventhub-manual "$WV/analysts/secrets/eventhub-manual.token" publish manual local
mark "$WSTEPS" analysts; fi
echo "-- Analyst and Counsel logins"
if [ "$DRY" -eq 1 ]; then note "would check the claude and agy logins (read-only)"; else "$HERE/logincheck.sh"; fi
run install -d -m 750 "$WS/bin"
if [ "$DEFER" = 1 ]; then note "another version is live on $LINK: the links in $WS/bin are NOT repointed (./setup.sh upgrade --mode C does)"; else
for t in analysts finn; do
  if [ "$DRY" -eq 1 ]; then echo "+ ln -sfn $L/Analysts/.venv/bin/$t $WS/bin/$t"; else ln -sfn "$L/Analysts/.venv/bin/$t" "$WS/bin/$t" || die "could not link $t"; fi
done; fi
echo "-- personal Registrar (W7): code and home; its database registrar_personal and roles came with step 7 (same cluster)"
run install -d -m 750 "$WV/registrar"
if [ "$DEFER" = 1 ]; then :; elif [ "$DRY" -eq 1 ]; then echo "+ ln -sfn $L/Registrar/.venv/bin/registrar $WS/bin/registrar"; else ln -sfn "$L/Registrar/.venv/bin/registrar" "$WS/bin/registrar" || die "could not link registrar"; fi
RGP="$L/Registrar/.venv/bin/registrar"
if already "$WSTEPS" registrar-personal "$RGP" "" "$WV/registrar"; then :; else
run env REGISTRAR_HOME="$WV/registrar" "$RGP" --role-prefix registrar_personal_ migrate
runok env REGISTRAR_HOME="$WV/registrar" "$RGP" --role-prefix registrar_personal_ doctor || note "personal Registrar doctor reported problems: read them above"
mark "$WSTEPS" registrar-personal; fi
note "personal Registrar database: registrar_personal, roles registrar_personal_owner|app|ro|release|predictor, DSNs in $WS/etc/secrets/registrar/db.env and release.env (read through $WV/registrar/secrets); migrated with registrar --role-prefix registrar_personal_ migrate (owner DSN from db.env), then doctor (not verified against a real PostgreSQL)"
note "Workstation Scheduler (W11): not built yet (design.md 5.2: to build); nothing to install"

step "9. Service management (user-level launchd agents; started on demand by the supervisor)"
SUP=("$HERE/supervisor.sh" --prefix "$RT" --ws-prefix "$WS"); [ "$DRY" -eq 0 ] || SUP+=(--dry-run)
if [ "$DRY" -eq 1 ] && [ ! -d "$SRV" ]; then echo "+ supervisor.sh agents   (writes finndaemon.<component>.plist for each installed daemon into $SRV/share/launchd-user)"; else "${SUP[@]}" agents || die "the agent plists could not be written (above)"; fi
ALL_CALS=(${CALS[@]+"${CALS[@]}"})
_has_hub_relay=0; _has_hub_track=0; _has_hub_ingest=0; _has_desk_run=0
_has_scr_cov=0; _has_scr_run=0; _has_scr_grade=0
for _c in ${ALL_CALS[@]+"${ALL_CALS[@]}"}; do
  case "${_c%%=*}" in
    hub-relay) _has_hub_relay=1 ;; hub-track) _has_hub_track=1 ;;
    hub-ingest) _has_hub_ingest=1 ;; desk-run) _has_desk_run=1 ;;
    screener-coverage) _has_scr_cov=1 ;; screener-run) _has_scr_run=1 ;; screener-grade) _has_scr_grade=1 ;;
  esac
done
[ "$_has_hub_track" -eq 1 ] || ALL_CALS+=("hub-track=${HUB_TRACK_CAL:-Mon..Fri *-*-* 18:45}")
[ "$_has_hub_relay" -eq 1 ] || ALL_CALS+=("hub-relay=${HUB_RELAY_CAL:-Mon..Fri *-*-* 18:50}")
[ "$_has_hub_ingest" -eq 1 ] || ALL_CALS+=("hub-ingest=${HUB_INGEST_CAL:-Mon..Fri *-*-* *:0/15}")
[ "$_has_desk_run" -eq 1 ] || ALL_CALS+=("desk-run=${DESK_RUN_CAL:-Mon..Fri *-*-* *:0/15}")
[ "$_has_scr_cov" -eq 1 ] || ALL_CALS+=("screener-coverage=${SCREENER_COVERAGE_CAL:-Mon..Fri *-*-* 18:15}")
[ "$_has_scr_run" -eq 1 ] || ALL_CALS+=("screener-run=${SCREENER_RUN_CAL:-Mon..Fri *-*-* 18:30}")
[ "$_has_scr_grade" -eq 1 ] || ALL_CALS+=("screener-grade=${SCREENER_GRADE_CAL:-Mon..Fri *-*-* 18:40}")
if [ "$DEFER" = 1 ]; then note "another version is live: its job agents in ~/Library/LaunchAgents are NOT replaced; install your calendars with ./setup.sh upgrade --mode C"
elif [ "$DRY" -eq 1 ] && [ ! -d "$SRV" ]; then echo "+ supervisor.sh jobs install ${ALL_CALS[*]}   (default Hub/Desk/Screener jobs included; each becomes a StartCalendarInterval agent linked into $LA)"
else "${SUP[@]}" --backup-dir "$BK" jobs install "${ALL_CALS[@]}" || die "the jobs were not installed (above)"; fi

step "10. What is yours to do next (nothing below was done or defaulted)"
"$HERE/postinstall_help.sh" --platform macos --role full --bin "$LINK/bin" --ws-bin "$WS/bin" --backup-dir "$BK" --infra "$ROOT"
echo
cat <<EOT
   - tokens (each with --ttl N, your N, a file you name):
        registrar --plane hub token create NAME --ttl N --file PATH     predictor token create NAME --ttl N --file PATH     finn user add NAME --ttl N
   - settings that stay your numbers: see docs/macos_setup.md section "Your numbers" (Screener profile and calendar, Hub numbers, Predictor config keys,
     Desk host settings and price/cost caps, EventHub kinds, watch lists, the Desk credential file)
   - back up:         $LINK/share/libexec/backup.sh --backup-dir $BK --home $LINK/var
   - old homes:       see the migration plan printed by the preflight above (never run for you)
EOT
echo; echo "done$([ "$DRY" -eq 1 ] && echo ' (dry run: nothing was changed)')."
