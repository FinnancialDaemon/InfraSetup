#!/usr/bin/env bash
# Linux install, mode C (design.md 4.14; D54/D55/D58): this machine is the
# Server AND the Workstation. Reached as `./setup.sh --mode C` on Linux
# (setup.sh hands over here). Minimal stub for Phase A: dispatch, preflight and
# the PostgreSQL step (linux_preflight.sh, linux_pg.sh). The full component
# install, supervisor and tokens come later.
#   Server part       /opt/FinnDaemon-<version> (symlink /opt/FinnDaemon): one
#                     sudo step to create it and give it to you, then user-owned
#   Workstation part  $HOME/FinnDaemon
#   Services          the finndaemon supervisor (deploy/supervisor.sh): user-level
#                     systemd units when systemd is active, a pidfile fallback otherwise
# Options
#   --backup-dir DIR      required, no default; refused inside either prefix
#   --dry-run             print the plan and run nothing
#   --yes                 do not ask "proceed?"
#   --approve-sudo        approve the apt/sudo steps (PostgreSQL install, the /opt
#                         creation sudo)
#   --token-ttl D         REQUIRED: the lifetime of every token this install creates
#   --generate-passwords  random passwords for the database roles (SCRAM verifiers)
#   --pg-version N --pg-port N     the system PostgreSQL major / port (default: installed, 5432)
#   --manifest PATH       the stack manifest (default share/stack.manifest)
#   --calendar NAME=EXPR  a job's schedule, repeatable (systemd user timers)
#   --min-disk-gb N       WARN when fewer than N GB free; no default
# Environment (tests): INFRA_UNAME_S, INFRA_OPT_ROOT, PYTHON, INFRA_PG_ETC.
# Bash 3.2 compatible.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(cd "$HERE/.." && pwd)"
install_fingerprint() { printf '%s\n' "$@" | grep -vxE -e '--dry-run' -e '--yes' -e '--approve-sudo' -e '--approve-brew' | cksum | tr -d '\n' | tr ' ' '-'; }
FP="$(install_fingerprint "$@" 2>/dev/null)" || FP=""
DRY=0; YES=0; SUDO_OK=0; BREW_OK=0; BK=""; MF=""; PGV=""; PGP=""; GENPW=0; CALS=(); MINGB=""; MD_ARGS=(); TTL=""
die() { echo "setup (linux mode C): $*" >&2; exit 1; }
note() { echo "   $*"; }
run() { echo "+ $*"; [ "$DRY" -eq 1 ] && return 0; "$@"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --mode) [ "${2:-}" = C ] || die "this path is --mode C"; shift ;;
    --dry-run) DRY=1 ;; --yes) YES=1 ;; --approve-sudo) SUDO_OK=1 ;; --approve-brew) BREW_OK=1 ;;
    --generate-passwords) GENPW=1 ;;
    --backup-dir) BK="${2:-}"; shift ;; --manifest) MF="${2:-}"; shift ;;
    --pg-version) PGV="${2:-}"; shift ;; --pg-port) PGP="${2:-}"; shift ;;
    --calendar) CALS+=("${2:-}"); shift ;;
    --min-disk-gb) MINGB="${2:-}"; "$HERE/mindisk.sh" validate "$MINGB" || exit 1; MD_ARGS=(--min-disk-gb "$MINGB"); [ $# -lt 2 ] || shift ;;
    --token-ttl) TTL="${2:-}"; "$HERE/tokenttl.sh" validate "$TTL" || exit 1; [ $# -lt 2 ] || shift ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (this path accepts: --mode C --dry-run --yes --approve-sudo --backup-dir --token-ttl --generate-passwords --pg-version --pg-port --manifest --calendar --min-disk-gb)" ;;
  esac
  shift
done
[ -n "$TTL" ] || die "--token-ttl D is required (e.g. --token-ttl 30d; 1d to 90d, no default)"
[ -n "$BK" ] || die "--backup-dir DIR is required (no default)"
OPT="${INFRA_OPT_ROOT:-/opt}"; VER="$(head -n 1 "$ROOT/share/VERSION" 2>/dev/null)"
printf '%s' "$VER" | grep -qE '^[0-9]+\.[0-9]+(\.[0-9]+)?$' || die "share/VERSION must hold one release number (got '$VER')"
SRV="$OPT/FinnDaemon-$VER"; LINK="$OPT/FinnDaemon"; WS="$HOME/FinnDaemon"
UN="${INFRA_UNAME_S:-$(uname -s)}"; [ "$UN" = Linux ] || die "mode C on Linux only (this is $UN)"
PY="${PYTHON:-python3.12}"
[ -n "$MF" ] || MF="$ROOT/share/stack.manifest"
[ -f "$MF" ] || die "--manifest $MF: file not found"
MF_ARGS=(); [ -z "$MF" ] || MF_ARGS=(--manifest "$MF")
python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$BK" 2>/dev/null | read -r BK_R; BK="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$BK")"
bkp="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]).casefold())' "$BK" 2>/dev/null || echo "$BK")"
for pfx in "$SRV" "$WS" "$LINK"; do
  pp="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]).casefold())' "$pfx" 2>/dev/null || echo "$pfx")"
  case "$bkp/" in "$pp"/*) die "--backup-dir $BK lies inside the prefix $pfx" ;; esac
done
for c in ${CALS[@]+"${CALS[@]}"}; do
  case "$c" in *=*) ;; *) die "--calendar takes NAME=EXPR (got '$c')" ;; esac
done

echo "== Plan: Linux install, mode C, version $VER"
echo "   Server part:        $SRV   (symlink $LINK; you own it after one sudo step)"
echo "   Workstation part:   $WS"
echo "   services:           user-level systemd units or pidfile supervisor; jobs only for --calendar"
echo "   backup dir:         $BK"
echo "   PostgreSQL:         system PostgreSQL via apt (on demand: finndaemon pg start)"
echo "   outside the prefixes: PostgreSQL, the $LINK symlink, --backup-dir"

echo "== 1. Preflight (read-only)"
if [ "$DRY" -eq 1 ]; then
  echo "+ linux_preflight.sh --mode C --backup-dir $BK ${MD_ARGS[*]:-}"
else
  "$HERE/linux_preflight.sh" --mode C --backup-dir "$BK" ${MD_ARGS[@]+"${MD_ARGS[@]}"}
  pf=$?
  if [ "$pf" -ne 0 ]; then die "the preflight has FAIL rows (above): fix them, nothing was installed"; fi
fi

echo "== 2. PostgreSQL (system apt; never installed without --approve-sudo)"
PGA=(); [ -z "$PGV" ] || PGA+=(--pg-version "$PGV"); [ -z "$PGP" ] || PGA+=(--port "$PGP")
[ "$GENPW" -eq 0 ] || PGA+=(--generate-passwords)
[ "$DRY" -eq 0 ] || PGA+=(--dry-run)
"$HERE/linux_pg.sh" ${PGA[@]+"${PGA[@]}"} detect; pgrc=$?
if [ "$pgrc" -ne 0 ]; then
  if [ "$SUDO_OK" = 1 ]; then "$HERE/linux_pg.sh" ${PGA[@]+"${PGA[@]}"} --approve-sudo install || die "PostgreSQL could not be installed"
  elif [ "$DRY" -eq 1 ]; then note "(dry run) with --approve-sudo the install step would run: apt-get install postgresql-${PGV:-17}"
  else die "no system PostgreSQL: do the steps above yourself, or re-run with --approve-sudo"; fi
fi
if [ "$DRY" -eq 0 ]; then
  ( umask 077; { [ -n "$PGP" ] || echo "PGPORT=5432"; [ -n "$PGV" ] || true; } > "$SRV/etc/postgres.env") 2>/dev/null || true
fi

echo "== done$([ "$DRY" -eq 1 ] && echo ' (dry run: nothing was changed)')"
