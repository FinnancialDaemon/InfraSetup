#!/usr/bin/env bash
# Uninstaller of the macOS mode C install (design.md 4.14): backup first, then stop only what belongs to the install, then remove only what the installer
# created. DRY RUN BY DEFAULT: it prints every step as a `+ ...` line and runs nothing. Reached as bin/finndaemon-uninstall (run it from your InfraSetup
# clone, never from inside a prefix: it deletes the prefixes).
#
#   finndaemon-uninstall --backup-dir DIR [--prefix SRV] [--workstation-home WS] [--execute | --yes] [--approve-sudo] [--drop-databases [--receipt FILE]]
#
#   --backup-dir DIR    REQUIRED, no default; refused inside either prefix or the /opt/FinnDaemon link (symlinks and case resolved, same rule as setup)
#   --prefix SRV        the Server prefix /opt/FinnDaemon-<version>; default: where the /opt/FinnDaemon symlink points
#   --workstation-home  the Workstation prefix; default $HOME/FinnDaemon (kept when /opt/FinnDaemon points at ANOTHER version, or another Server version is installed beside this one, unless you name it here)
#   --execute           really do it, after asking "Proceed? [y/N]"       --yes   really do it, without asking
#   --approve-sudo      run the two root steps (rmdir of the emptied /opt/FinnDaemon-<version>, rm of the /opt/FinnDaemon symlink) when /opt is not
#                       writable by you; without it the exact `sudo ...` lines are only printed. sudo is never run otherwise.
#   --drop-databases    also drop the PostgreSQL databases and roles the install RECORDED AS CREATED in <prefix>/etc/install.receipt; a pre-existing one
#                       is never dropped; no receipt = refused; a receipt without the `# receipt-format 2:` marker line or without exactly one `pgport NUMBER` line, a symlinked one, or a PGPORT in the environment that differs from its port = refused (nothing is dropped; the reason and the by-hand route are printed); skipped (exit 1) while another Server version is live beside this one (it shares the cluster). --receipt FILE reads the copy kept in the backup (use it after the prefix is gone).
#
# Order: 1 preflight (what exists)  2 BACKUP (any failure aborts the whole run before anything is stopped)  3 stop only what is ours (finndaemon stop for
# every pid file of ours that is alive, bootout of the finndaemon.* job labels this install linked; never by port or name; a port 8701 8703 8704 8705
# 8706 8707 8708 8714 held by a pid that is not in our pid files is reported NOT OURS and left)  4 remove both prefixes, the LaunchAgents links we made,
# the symlink  5 PostgreSQL: nothing is dropped unless --drop-databases. Homebrew and the Homebrew PostgreSQL itself are never touched (manual commands are printed).
# Idempotent: what is already gone is reported as gone. Exit 0 only when everything requested is gone and verified; otherwise 1 and the list of what is not.
# Environment (tests): INFRA_OPT_ROOT, INFRA_LAUNCHAGENTS_DIR, INFRA_UNAME_S, INFRA_UID, EVENTS_PORT DATA_PORT NEWS_PORT SCREENER_PORT HUB_PORT DESK_PORT
#   PREDICTOR_PORT LOCAL_HUB_PORT, PGPORT, FINNDAEMON_WAIT_S. Bash 3.2 compatible. Never prints a password, a token or a connection string.
set -u
HERE="$(cd "$(dirname "$0")" && pwd -P)" || exit 1; ROOT="$(cd "$HERE/.." && pwd -P)" || exit 1
EXEC=0; YES=0; SUDO_OK=0; DROPDB=0; BK=""; SRV_ARG=""; WS_ARG=""; RCPT_ARG=""
die() { echo "uninstall (macOS mode C): $*" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    --backup-dir) [ -n "${2:-}" ] || die "--backup-dir needs a non-empty value"; BK="$2"; shift ;;
    --prefix) [ -n "${2:-}" ] || die "--prefix needs a non-empty value"; SRV_ARG="$2"; shift ;;
    --workstation-home) [ -n "${2:-}" ] || die "--workstation-home needs a non-empty value"; WS_ARG="$2"; shift ;;
    --receipt) [ -n "${2:-}" ] || die "--receipt needs a non-empty value"; RCPT_ARG="$2"
      case "$RCPT_ARG" in *.UNTRUSTED) die "--receipt $RCPT_ARG: a file named *.UNTRUSTED is a copy this uninstaller made of a receipt it did not trust; it is never accepted" ;; esac; shift ;;
    --execute) EXEC=1 ;; --yes) EXEC=1; YES=1 ;; --approve-sudo) SUDO_OK=1 ;; --drop-databases) DROPDB=1 ;;
    -h|--help) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done
[ -n "$BK" ] || die "--backup-dir DIR is required (no default; a folder outside both prefixes)"
UN="${INFRA_UNAME_S:-$(uname -s)}"; [ "$UN" = Darwin ] || die "mode C on macOS only (this is $UN)"
OPT="${INFRA_OPT_ROOT:-/opt}"; LINK="$OPT/FinnDaemon"; LA="${INFRA_LAUNCHAGENTS_DIR:-$HOME/Library/LaunchAgents}"; UIDN="${INFRA_UID:-$(id -u)}"; DOM="gui/$UIDN"
[ -n "${HOME:-}" ] || die "HOME is empty"
case "$HOME" in /?*) ;; *) die "HOME is not an absolute path" ;; esac
EVENTS_PORT="${EVENTS_PORT:-8704}"; DATA_PORT="${DATA_PORT:-8703}"; NEWS_PORT="${NEWS_PORT:-8701}"; SCREENER_PORT="${SCREENER_PORT:-8705}"
HUB_PORT="${HUB_PORT:-8707}"; DESK_PORT="${DESK_PORT:-8706}"; PREDICTOR_PORT="${PREDICTOR_PORT:-8708}"; LOCAL_HUB_PORT="${LOCAL_HUB_PORT:-8714}"
PORTS="$NEWS_PORT $DATA_PORT $EVENTS_PORT $SCREENER_PORT $DESK_PORT $HUB_PORT $PREDICTOR_PORT $LOCAL_HUB_PORT"
SERVICES="postgres events events-local data news screener registrar-hub predictor desk proxy"
FAILS=()        # what is not gone / not done; the exit status is 1 when it is not empty
fail() { FAILS+=("$*"); echo "FAIL  $*"; }
step() { echo; echo "== $*"; }
note() { echo "   $*"; }
have() { command -v "$1" >/dev/null 2>&1; }
run() { echo "+ $*"; [ "$EXEC" -eq 1 ] || return 0; "$@"; }
pyreal() { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1"; }
phys() { python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]).casefold())' "$1"; }
inside() { case "$1/" in "$2"/*) return 0 ;; esac; return 1; }   # inside PHYSPATH PHYSDIR (case-folded physical paths)
strip_slash() { local x="$1"; while [ "${#x}" -gt 1 ] && [ "${x%/}" != "$x" ]; do x="${x%/}"; done; printf '%s' "$x"; }
empty_dir() {   # empty_dir PATH: 0 only for a readable directory with nothing in it (an unreadable one is never "empty")
  local o; [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ] || return 1
  o="$(ls -A "$1" 2>/dev/null)" || return 1
  [ -z "$o" ]
}
nl_free() { case "$1" in *"
"*) return 1 ;; esac; return 0; }

# ---- 0. which prefixes ------------------------------------------------------------------------------------------------------------------------------
SRV=""; LINKTGT=""; NOTE_CANDS=()
if [ -L "$LINK" ]; then LINKTGT="$(readlink "$LINK")"; case "$LINKTGT" in /*) ;; *) LINKTGT="$OPT/$LINKTGT" ;; esac; fi
if [ -n "$SRV_ARG" ]; then SRV="$SRV_ARG"
elif [ -n "$LINKTGT" ]; then SRV="$LINKTGT"
else
  # no link and no --prefix: only an EMPTY leftover folder is picked up (an earlier run that could not rmdir it); a folder with content is never guessed
  cands=(); n=0
  for d in "$OPT"/FinnDaemon-[0-9]*; do
    [ -d "$d" ] && [ ! -L "$d" ] || continue
    if empty_dir "$d"; then cands+=("$d"); n=$((n + 1)); else NOTE_CANDS+=("$d"); fi
  done
  if [ "$n" -eq 1 ]; then SRV="${cands[0]}"; elif [ "$n" -gt 1 ]; then die "several empty $OPT/FinnDaemon-<version> folders and no $LINK symlink: say which with --prefix (${cands[*]} )"; fi
fi
WS="${WS_ARG:-$HOME/FinnDaemon}"
SRV="$(strip_slash "$SRV")"; WS="$(strip_slash "$WS")"   # a trailing slash must not hide a symlink from `[ -L ]`
nl_free "$SRV" && nl_free "$WS" && nl_free "$BK" || die "a path with a newline is refused"
dot_free() { case "/$1/" in */./*|*/../*) return 1 ;; esac; return 0; }   # a trailing /. or /.. would hide a symlink from `[ -L ]`
dot_free "$SRV" && dot_free "$WS" || die "a --prefix or --workstation-home with a '.' or '..' component is refused: give the plain absolute path (got: ${SRV:-none} / $WS)"
case "$BK" in /*) ;; "~") BK="$HOME" ;; "~/"*) BK="$HOME/${BK#\~/}" ;; "~"*) die "--backup-dir $BK: '~user' is not expanded here: give an absolute path" ;; esac
BK="$(pyreal "$BK")"
[ -n "$BK" ] || die "--backup-dir resolved to nothing"
PHBK="$(phys "$BK")"

# the live homes of the owner: never inside, never containing, a prefix
PROTECTED=(); for h in .findaemon .finn .analysts .registrar .eventhub-local .trading; do PROTECTED+=("$HOME/$h"); done

# a prefix is ours only when it looks like what the installer made; sets nothing, prints the reason and returns 1 otherwise
SELFP="$(phys "$HERE")"
guard_path() {   # guard_path PATH KIND(server|ws): the path checks alone (also used for an emptied leftover folder); prints the reason and returns 1
  local p="$1" kind="$2" pp b h hp
  [ -n "$p" ] || { echo "empty prefix path"; return 1; }
  case "$p" in /?*) ;; *) echo "$p is not an absolute path"; return 1 ;; esac
  pp="$(pyreal "$p")"; [ -n "$pp" ] || { echo "$p does not resolve"; return 1; }
  [ "$pp" != / ] && [ "$pp" != "$(pyreal "$HOME")" ] && [ "$pp" != "$(pyreal "$OPT")" ] || { echo "$p resolves to $pp, which is not a prefix"; return 1; }
  [ "$(echo "$pp" | awk -F/ '{print NF-1}')" -ge 2 ] || { echo "$pp is too close to the root to be a prefix"; return 1; }
  b="$(basename "$pp")"
  if [ "$kind" = server ]; then case "$b" in FinnDaemon-[0-9]*) ;; *) echo "$pp is not named FinnDaemon-<version>"; return 1 ;; esac
  else case "$b" in FinnDaemon*) ;; *) echo "$pp is not named FinnDaemon*"; return 1 ;; esac; fi
  for h in "${PROTECTED[@]}"; do
    hp="$(phys "$h")"
    if [ "$(phys "$pp")" = "$hp" ] || inside "$(phys "$pp")" "$hp" || inside "$hp" "$(phys "$pp")"; then echo "$pp overlaps the live home $h, which this tool never touches"; return 1; fi
  done
  if inside "$SELFP" "$(phys "$pp")"; then echo "this script lives inside $pp: run it from your InfraSetup clone"; return 1; fi
  return 0
}
guard_prefix() {   # guard_prefix PATH KIND(server|ws): guard_path, then what the installer made inside it
  local pp
  guard_path "$1" "$2" || return 1
  pp="$(pyreal "$1")"
  [ -f "$pp/share/VERSION" ] || { echo "$pp has no share/VERSION: not an install of ours"; return 1; }
  [ -d "$pp/etc" ] && [ -d "$pp/var" ] || { echo "$pp has no etc/ and var/: not an install of ours"; return 1; }
  "$HERE/layout.sh" check --prefix "$pp" --kind user --no-owner >/dev/null 2>&1 || { echo "layout.sh check reports problems in $pp (run: $HERE/layout.sh check --prefix $pp --kind user --no-owner)"; return 1; }
  return 0
}

SRV_PRESENT=0; SRV_EMPTY=0; WS_PRESENT=0; WS_KEEP_REASON=""; VER=""
# an emptied Server folder (an earlier run could not remove the folder itself: /opt is root-owned) is only waiting for its `sudo rmdir`
[ -z "$SRV" ] || [ ! -L "$SRV" ] || die "refusing the Server prefix: $SRV is a symlink: give the real folder (--prefix), never a link to it"
[ ! -L "$WS" ] || die "refusing the Workstation prefix: $WS is a symlink: give the real folder (--workstation-home), never a link to it"
if [ -n "$SRV" ] && empty_dir "$SRV"; then
  case "$(basename "$SRV")" in
    FinnDaemon-[0-9]*) r="$(guard_path "$SRV" server)" || die "refusing the Server prefix: $r"; SRV_EMPTY=1; SRV="$(pyreal "$SRV")" ;;
  esac
fi
if [ "$SRV_EMPTY" -eq 0 ] && [ -n "$SRV" ] && { [ -e "$SRV" ] || [ -L "$SRV" ]; }; then
  r="$(guard_prefix "$SRV" server)" || die "refusing the Server prefix: $r"
  SRV="$(pyreal "$SRV")"; SRV_PRESENT=1
  VER="$(head -n 1 "$SRV/share/VERSION")"
  [ "$(basename "$SRV")" = "FinnDaemon-$VER" ] || die "refusing $SRV: its share/VERSION says '$VER', the folder name does not match"
fi
OTHER_SRVS=()   # other live Server versions beside this one (they share the cluster and the Workstation prefix)
for d in "$OPT"/FinnDaemon-[0-9]*; do
  [ -d "$d" ] && [ ! -L "$d" ] || continue
  if [ -n "$SRV" ] && [ -e "$SRV" ] && [ "$(phys "$d")" = "$(phys "$SRV")" ]; then continue; fi
  if [ -f "$d/share/VERSION" ]; then OTHER_SRVS+=("$d"); fi
done
for d in ${NOTE_CANDS[@]+"${NOTE_CANDS[@]}"}; do OTHER_SRVS+=("$d"); done
# the /opt link may point at a live Server OUTSIDE $OPT/FinnDaemon-<version> (it is not scanned above): it counts too, unless it is the prefix being removed
if [ -n "$LINKTGT" ] && [ -d "$LINKTGT" ] && ! empty_dir "$LINKTGT" && ! { [ -n "$SRV" ] && [ -e "$SRV" ] && [ "$(phys "$LINKTGT")" = "$(phys "$SRV")" ]; }; then
  dup=0; for d in ${OTHER_SRVS[@]+"${OTHER_SRVS[@]}"}; do [ "$(phys "$d")" = "$(phys "$LINKTGT")" ] && dup=1; done
  [ "$dup" -eq 1 ] || OTHER_SRVS+=("$LINKTGT")
fi
if [ -e "$WS" ] || [ -L "$WS" ]; then
  r="$(guard_prefix "$WS" ws)" || die "refusing the Workstation prefix: $r"
  WS="$(pyreal "$WS")"; WS_PRESENT=1
  wv="$(head -n 1 "$WS/share/VERSION")"
  if [ "$SRV_PRESENT" -eq 1 ] && [ "$wv" != "$VER" ]; then WS_PRESENT=0; WS_KEEP_REASON="its share/VERSION is $wv, this install is $VER: it belongs to another version"; fi
  if [ "$WS_PRESENT" -eq 1 ] && [ -n "$LINKTGT" ] && [ "$SRV_PRESENT" -eq 1 ] && [ "$(phys "$LINKTGT")" != "$(phys "$SRV")" ]; then WS_PRESENT=0; WS_KEEP_REASON="$LINK points at another version ($LINKTGT), which shares it"; fi
  if [ "$SRV_PRESENT" -eq 0 ] && [ -n "$LINKTGT" ] && [ -e "$LINKTGT" ] && ! empty_dir "$LINKTGT"; then WS_PRESENT=0; WS_KEEP_REASON="the live Server prefix $LINKTGT shares it"; fi
  # another Server version installed beside this one (a real folder with share/VERSION, or a non-empty one nobody selected) shares the Workstation prefix:
  # kept, unless you named it with --workstation-home
  if [ "$WS_PRESENT" -eq 1 ] && [ -z "$WS_ARG" ] && [ "${#OTHER_SRVS[@]}" -gt 0 ]; then WS_PRESENT=0; WS_KEEP_REASON="another Server version (${OTHER_SRVS[0]}) is installed beside this one and shares it (name it with --workstation-home to remove it anyway)"; fi
fi
if [ "$WS_PRESENT" -eq 1 ] || [ "$WS_KEEP_REASON" != "" ]; then
  if [ "$SRV_PRESENT" -eq 1 ] || [ "$SRV_EMPTY" -eq 1 ]; then
    if [ "$(phys "$WS")" = "$(phys "$SRV")" ] || inside "$(phys "$WS")" "$(phys "$SRV")" || inside "$(phys "$SRV")" "$(phys "$WS")"; then die "the Workstation prefix $WS and the Server prefix $SRV overlap: refusing"; fi
  fi
fi
for pfx in "$SRV" "$WS" "$LINK"; do
  [ -n "$pfx" ] || continue
  if inside "$PHBK" "$(phys "$pfx")"; then die "--backup-dir $BK lies inside $pfx: a backup next to the data it protects is no backup"; fi
done
if [ "$SRV_PRESENT" -eq 1 ] || [ "$SRV_EMPTY" -eq 1 ]; then SRVP="$(phys "$SRV")"; else SRVP=""; fi

# receipt (what the install created in PostgreSQL)
RCPT="${RCPT_ARG:-}"; [ -n "$RCPT" ] || { [ "$SRV_PRESENT" -eq 1 ] && RCPT="$SRV/etc/install.receipt"; }
rc_port_of() {   # rc_port_of TEXT: the receipt's port; fails unless exactly ONE line starts with the word pgport and that line is exactly `pgport DIGITS` (macos_pg.sh has the same function)
  local n g
  n="$(printf '%s\n' "$1" | awk '$1 == "pgport"' | wc -l | tr -d ' ')"
  g="$(printf '%s\n' "$1" | grep -cxE 'pgport [0-9]+')"
  [ "$n" = 1 ] && [ "$g" = 1 ] || return 1
  printf '%s\n' "$1" | sed -n 's/^pgport \([0-9][0-9]*\)$/\1/p'
}
# RC_TRUST=1 only for a regular (not symlinked) receipt with the exact format-2 marker (`created` proven absent-before, present-after) and exactly one strict
# `pgport N` line. Anything else (a first-build receipt, a missing or malformed port, a symlink) is UNPROVEN: nothing from it is dumped or dropped.
RCPT_TEXT=""; RC_TRUST=0; RC_PORT=""; RC_WHY=""; RC_SEEN=0   # read once: the receipt lives inside the prefix that step 4 removes; RC_SEEN=1: something is there (even a link or an unreadable file)
if [ -n "$RCPT" ] && { [ -L "$RCPT" ] || [ -e "$RCPT" ]; }; then
  RC_SEEN=1
  # the checks that need no content come first; the text is read only for a regular, readable, unlinked receipt
  if [ -L "$RCPT" ]; then RC_WHY="$RCPT is a symbolic link"
  elif [ -z "$RCPT_ARG" ] && [ "$SRV_PRESENT" -eq 1 ] && [ -L "$SRV/etc" ]; then RC_WHY="$SRV/etc is a symbolic link"   # only the receipt found through the prefix; a --receipt FILE elsewhere is judged by itself
  elif [ ! -f "$RCPT" ]; then RC_WHY="it is not a regular file"
  elif [ ! -r "$RCPT" ]; then RC_WHY="it is not readable (check its permissions)"
  elif ! RCPT_TEXT="$(cat "$RCPT" 2>/dev/null)"; then RC_WHY="it could not be read"
  elif ! printf '%s\n' "$RCPT_TEXT" | grep -q '^# receipt-format 2:'; then RC_WHY="it has no '# receipt-format 2:' marker line (a receipt of the first build: its 'created' lines were written before the script ran and are unproven)"
  elif ! RC_PORT="$(rc_port_of "$RCPT_TEXT")"; then RC_WHY="it has no single strict 'pgport NUMBER' line (none, several or a malformed one), so the cluster it was made for is unknown"
  elif [ -n "${PGPORT:-}" ] && [ "$PGPORT" != "$RC_PORT" ]; then RC_WHY="PGPORT=$PGPORT is set in the environment but the receipt was made for the cluster on port $RC_PORT"
  else RC_TRUST=1; fi
fi
[ "$RC_TRUST" -eq 1 ] || { RCPT_TEXT=""; RC_PORT=""; }   # nothing of an untrusted receipt (names, port) can reach a later step
if [ "$DROPDB" -eq 1 ]; then
  [ "$RC_SEEN" -eq 1 ] || die "--drop-databases needs the receipt <prefix>/etc/install.receipt (or --receipt FILE from a backup): without a record of what THIS install created, nothing can be dropped safely by name (the owner's live databases datafeeder, newsfeeder... may carry the same names). Not found: ${RCPT:-no prefix}"
  [ "$RC_TRUST" -eq 1 ] || die "--drop-databases refused, nothing was dropped or touched: the receipt $RCPT cannot be trusted: $RC_WHY. Drop by hand only what you KNOW this install created, as your PostgreSQL superuser (dropdb NAME; DROP ROLE NAME), after checking the names against your own databases."
fi

# ---- 1. preflight -----------------------------------------------------------------------------------------------------------------------------------
echo "uninstall (macOS mode C): $([ "$EXEC" -eq 1 ] && echo EXECUTE || echo 'DRY RUN, nothing is run: every step is printed as a + line')"
step "1. Preflight (read-only): what exists"
[ "${#NOTE_CANDS[@]}" -eq 0 ] || note "found ${NOTE_CANDS[*]} but no $LINK symlink and no --prefix: not selected (say --prefix to choose one)"
note "Server prefix:       ${SRV:-none found} $([ "$SRV_PRESENT" -eq 1 ] && echo "(ours, version $VER)" || { [ "$SRV_EMPTY" -eq 1 ] && echo "(emptied by an earlier run: only the folder itself is left)" || echo "(not present: already gone)"; })"
note "Workstation prefix:  $WS $([ "$WS_PRESENT" -eq 1 ] && echo '(ours)' || { [ -n "$WS_KEEP_REASON" ] && echo "(KEPT: $WS_KEEP_REASON)" || echo '(not present: already gone)'; })"
LINKOURS=0
if [ -L "$LINK" ]; then
  if [ -n "$SRVP" ] && [ "$(phys "$LINK")" = "$SRVP" ]; then LINKOURS=1; note "symlink:            $LINK -> $LINKTGT (ours)"
  elif [ "$SRV_PRESENT" -eq 0 ] && [ "$SRV_EMPTY" -eq 0 ] && [ -n "$SRV_ARG" ] && [ ! -e "$LINKTGT" ] && [ "$(phys "$LINKTGT")" = "$(phys "$SRV_ARG")" ]; then LINKOURS=1; note "symlink:            $LINK -> $LINKTGT (ours, dangling)"
  else note "symlink:            $LINK -> $LINKTGT (NOT ours: another version; it stays)"; fi
elif [ -e "$LINK" ]; then note "symlink:            $LINK exists and is not a symlink: it stays"
else note "symlink:            $LINK (not present: already gone)"; fi
# the LaunchAgents we linked: finndaemon.*.plist, symlinks whose target is inside our share/launchd-user
OURLA=(); OTHERLA=()
for f in "$LA"/finndaemon.*.plist; do
  [ -L "$f" ] || { [ -e "$f" ] && OTHERLA+=("$f"); continue; }
  t="$(readlink "$f")"; case "$t" in /*) ;; *) t="$(dirname "$f")/$t" ;; esac
  if [ -n "$SRVP" ] && inside "$(phys "$t")" "$SRVP/share/launchd-user"; then OURLA+=("$f"); else OTHERLA+=("$f"); fi
done
for f in ${OURLA[@]+"${OURLA[@]}"}; do note "LaunchAgents link:  $f (ours: job of this install)"; done
for f in ${OTHERLA[@]+"${OTHERLA[@]}"}; do note "LaunchAgents:       $f (NOT ours: stays)"; done
[ $(( ${#OURLA[@]} + ${#OTHERLA[@]} )) -gt 0 ] || note "LaunchAgents:       no finndaemon.*.plist"
# our processes: the pid files of our prefix, and only a live pid that is really ours (its command line names our prefix, or its launchd job does):
# a stale pid file whose number was reused by another program must never be treated as ours
loaded() { launchctl print "$DOM/$1" >/dev/null 2>&1; }
pid_is_ours() {   # pid_is_ours PID SERVICE
  local a lo pats
  a="$(ps -p "$1" -o args= 2>/dev/null)"
  case "$a" in *"$SRV/"*) return 0 ;; esac
  pats=(-e "$SRV/"); if [ "$LINKOURS" -eq 1 ]; then pats+=(-e "$LINK/"); case "$a" in *"$LINK/"*) return 0 ;; esac; fi
  # the launchd fallback: the loaded job names our prefix AND the pid it reports is THIS pid (a stale pid file whose number was reused is not ours)
  if have launchctl; then
    lo="$(launchctl print "$DOM/finndaemon.$2" 2>/dev/null)" || return 1
    printf '%s\n' "$lo" | grep -qF "${pats[@]}" && printf '%s\n' "$lo" | grep -Eq "^[[:space:]]*pid = $1\$" && return 0
  fi
  return 1
}
OURPIDS=""; ALIVE_SVC=""
if [ "$SRV_PRESENT" -eq 1 ]; then
  for pf in "$SRV"/var/run/*.pid; do
    [ -f "$pf" ] || continue; s="$(basename "$pf" .pid)"; pid="$(head -n 1 "$pf" 2>/dev/null)"
    case " $SERVICES " in *" $s "*) ;; *) continue ;; esac
    [ "$s" != postgres ] || continue   # the PostgreSQL server is never stopped here (its postmaster.pid is not ours to read)
    case "$pid" in ''|*[!0-9]*) continue ;; esac
    if kill -0 "$pid" 2>/dev/null; then
      if pid_is_ours "$pid" "$s"; then OURPIDS="$OURPIDS $pid"; ALIVE_SVC="$ALIVE_SVC $s"; note "process:           $s pid $pid (ours: pid file $pf)"
      else note "process:           $s pid file $pf names pid $pid, but that process does not belong to this install (a reused pid): not touched"; fi
    else note "process:           $s pid file $pf names pid $pid: not running (stale)"; fi
  done
fi
[ -n "$OURPIDS" ] || note "processes:         none of ours running"
port_holder() { have lsof && lsof -nP -iTCP:"$1" -sTCP:LISTEN 2>/dev/null | awk 'NR == 2 { print $1 " " $2 }'; }
report_ports() {   # NOT OURS = a listener whose pid is not in our pid files; returns 1 when a pid of ours still holds a port
  local p h pid bad=0
  have lsof || { note "lsof is not available: ports $PORTS were not checked"; return 0; }
  for p in $PORTS; do
    h="$(port_holder "$p")"; [ -n "$h" ] || continue; pid="${h#* }"
    case " $OURPIDS " in *" $pid "*) note "port $p: held by ${h% *} pid $pid (ours)"; kill -0 "$pid" 2>/dev/null && bad=1 ;; *) note "port $p: held by ${h% *} pid $pid: NOT OURS, left alone" ;; esac
  done
  return $bad
}
report_ports
rc_count() { printf '%s\n' "$RCPT_TEXT" | grep -cE "^(role|database) [a-z][a-z0-9_]* $1\$"; }   # only the role and database lines, exact
if [ "$RC_TRUST" -eq 1 ]; then note "receipt:           $RCPT ($(rc_count created) created, $(rc_count pre-existing) pre-existing; format 2, pgport $RC_PORT)"
elif [ "$RC_SEEN" -eq 1 ]; then note "receipt:           $RCPT NOT TRUSTED ($RC_WHY): its entries are unproven, nothing from it is dumped or dropped"
else note "receipt:           none ($([ "$DROPDB" -eq 1 ] || echo 'PostgreSQL is not touched by default anyway'))"; fi
note "backup dir:        $BK"
if [ "$SRV_PRESENT" -eq 0 ] && [ "$SRV_EMPTY" -eq 0 ] && [ "$WS_PRESENT" -eq 0 ] && [ "$LINKOURS" -eq 0 ] && [ "${#OURLA[@]}" -eq 0 ] && [ "$DROPDB" -eq 0 ]; then
  echo; echo "nothing of this install is left: already gone. Nothing to do."; exit 0
fi
if [ "$EXEC" -eq 1 ] && [ "$YES" -eq 0 ]; then printf 'Proceed? Everything above that is ours will be backed up, stopped and REMOVED. [y/N] '; r=""; read -r r 2>/dev/null </dev/tty || r=""; case "$r" in y|Y|yes) ;; *) die "stopped by you: nothing was changed" ;; esac; fi

# ---- 2. backup (any failure aborts the run: nothing is stopped or removed) ------------------------------------------------------------------------------
backup_fail() { echo; echo "BACKUP FAILED: $*" >&2; echo "nothing was stopped or removed; a partial backup, if any, is kept at ${PART:-(none)}" >&2; exit 1; }
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"; BKS="$BK/uninstall-$STAMP"; PART="$BKS.partial"
ADMIN="$(id -un)"; PGPORTN="${RC_PORT:-${PGPORT:-5432}}"   # the receipt's strict port when it is trusted (a PGPORT that differs was refused above); never a guess for a receipt-driven action
pgtool() {   # the Homebrew keg-only postgresql@N tool when there is one, else PATH
  local bp t
  if have brew; then bp="$(brew --prefix 2>/dev/null)"; t="$(ls -d "$bp"/opt/postgresql@*/bin/"$1" 2>/dev/null | sort -V | tail -n 1)"; [ -z "$t" ] || { echo "$t"; return; }; fi
  command -v "$1" 2>/dev/null || echo "$1"
}
created_names() { [ "$RC_TRUST" -eq 1 ] || return 0; printf '%s\n' "$RCPT_TEXT" | sed -n "s/^$1 \\([a-z][a-z0-9_]*\\) created\$/\\1/p"; }
preex_names() { [ "$RC_TRUST" -eq 1 ] || return 0; printf '%s\n' "$RCPT_TEXT" | sed -n "s/^$1 \\([a-z][a-z0-9_]*\\) pre-existing\$/\\1/p"; }
PGPATHDIR=""; _pgd="$(pgtool pg_dump)"; case "$_pgd" in /*) PGPATHDIR="$(dirname "$_pgd")" ;; esac   # Homebrew's keg-only postgresql@N/bin is not on PATH: backup.sh needs it
psqla() { "$(pgtool psql)" -X -At -h localhost -p "$PGPORTN" -U "$ADMIN" -d postgres -v ON_ERROR_STOP=1 "$@"; }

step "2. Backup FIRST (secrets modes kept, folders 700, files 600); a failure aborts the whole run"
removal_list() {
  echo "# what finndaemon-uninstall removes ($STAMP)"
  [ "$SRV_PRESENT" -eq 0 ] || echo "directory $SRV"
  [ "$WS_PRESENT" -eq 0 ] || echo "directory $WS"
  [ "$LINKOURS" -eq 0 ] || echo "symlink $LINK"
  for f in ${OURLA[@]+"${OURLA[@]}"}; do echo "symlink $f"; done
  if [ "$DROPDB" -eq 1 ] && [ -n "$RCPT_TEXT" ]; then for n in $(created_names database); do echo "database $n (dropped, recorded as created)"; done; for n in $(created_names role); do echo "role $n (dropped, recorded as created)"; done; fi
}
bkfile() { ( umask 077; "$@" ); }
BK_NEW=0; [ -d "$BK" ] || BK_NEW=1   # only a folder created here is tightened to 700: an existing one (yours) keeps its mode
if [ "$EXEC" -eq 1 ]; then
  [ ! -e "$BKS" ] && [ ! -L "$BKS" ] || backup_fail "$BKS already exists: it is never overwritten or nested into (wait a second, or choose another --backup-dir)"
  ( umask 077; mkdir -p "$BK" && mkdir "$PART" ) || backup_fail "could not create $PART"
  [ "$BK_NEW" -eq 0 ] || chmod 700 "$BK" || backup_fail "could not set mode 700 on $BK"
  chmod 700 "$PART" || backup_fail "could not set mode 700 on $PART"
fi
echo "+ mkdir -p -m 700 $BK (an existing folder keeps its mode); mkdir -m 700 $PART"
tar_one() {   # tar_one PREFIX LABEL: etc/ and var/ (without var/run), modes as they are
  local p="$1" l="$2" par nm a="$PART/$2-etc-var.tar.gz"
  par="$(dirname "$p")"; nm="$(basename "$p")"
  # a model key is in no backup (design 4.6): after an uninstall the person types it again
  echo "+ tar -czf $a --exclude $nm/var/run --exclude $nm/etc/secrets/desk/{analyst,counsel}.token -C $par $nm/etc $nm/var"
  [ "$EXEC" -eq 1 ] || return 0
  ( umask 077; tar -czf "$a" --exclude "$nm/var/run" --exclude "$nm/etc/secrets/desk/analyst.token" --exclude "$nm/etc/secrets/desk/counsel.token" -C "$par" "$nm/etc" "$nm/var" ) || backup_fail "tar of $p failed"
  chmod 600 "$a" || backup_fail "could not set mode 600 on $a"
  ( umask 077; tar -tzf "$a" > "$PART/$l.list" 2>/dev/null ) || backup_fail "the archive $a does not list"
  [ -s "$PART/$l.list" ] && grep -q "^$nm/etc/" "$PART/$l.list" && grep -q "^$nm/var/" "$PART/$l.list" || backup_fail "the archive $a lists no etc/ or var/ entries"
  if [ -d "$p/etc/secrets" ] && ! tar -tvzf "$a" 2>/dev/null | grep "etc/secrets/\$" | grep -q '^drwx------'; then backup_fail "the archive $a does not keep etc/secrets at mode 700"; fi
  chmod 600 "$PART/$l.list" || backup_fail "could not set mode 600 on $PART/$l.list"; echo "   $l archive lists $(wc -l < "$PART/$l.list" | tr -d ' ') entries (verified)"
}
sqlite_pg() {   # sqlite files (online API) and the DSN-wired PostgreSQL databases, by the existing backup.sh; never the off-box command
  local p="$1" l="$2" bk="$HERE/backup.sh" out rc
  [ ! -x "$p/share/libexec/backup.sh" ] || bk="$p/share/libexec/backup.sh"
  echo "+ $bk --backup-dir $PART/$l-data --home $p/var   (FINNDAEMON_OFFBOX_CMD_FILE=/dev/null: no off-box step)"
  [ "$EXEC" -eq 1 ] || return 0
  out="$(FINNDAEMON_OFFBOX_CMD_FILE=/dev/null PATH="${PGPATHDIR:+$PGPATHDIR:}$PATH" "$bk" --backup-dir "$PART/$l-data" --home "$p/var" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    case "$out" in *"no database found under"*) echo "   $l: no database to back up (backup.sh found none)"; return 0 ;; esac
    echo "$out" | sed 's/^/   /'; backup_fail "backup.sh failed for $p (exit $rc)"
  fi
  echo "$out" | sed 's/^/   /'
}
[ "$SRV_PRESENT" -eq 0 ] || { tar_one "$SRV" server; sqlite_pg "$SRV" server; }
[ "$WS_PRESENT" -eq 0 ] || { tar_one "$WS" workstation; sqlite_pg "$WS" workstation; }
# PostgreSQL: a custom-format dump of each database the receipt says this install CREATED (as the superuser, like the installer; a pre-existing one is not ours to dump)
if [ "$RC_TRUST" -eq 1 ] && { [ "$SRV_PRESENT" -eq 1 ] || [ "$DROPDB" -eq 1 ]; }; then   # also when only the receipt copy is left: what is about to be dropped is dumped first
  for n in $(created_names database); do
    echo "+ pg_dump -h localhost -p $PGPORTN -U $ADMIN --no-password --format=custom --file $PART/postgres/$n.dump $n   (only when the database exists)"
    [ "$EXEC" -eq 1 ] || continue
    ex="$(psqla -c "select 1 from pg_catalog.pg_database where datname = '$n'")" || backup_fail "could not ask PostgreSQL (is it running? bin/finndaemon start postgres): no dump was made"
    case "$ex" in
      1) ;;
      '') echo "   database $n: not in the cluster (nothing to dump)"; continue ;;
      *) backup_fail "unexpected answer from PostgreSQL while asking whether database $n exists: no dump was made (nothing is guessed)" ;;
    esac
    ( umask 077; mkdir -p -m 700 "$PART/postgres" ) || backup_fail "could not create $PART/postgres"
    "$(pgtool pg_dump)" -h localhost -p "$PGPORTN" -U "$ADMIN" --no-password --format=custom --file "$PART/postgres/$n.dump" "$n" || backup_fail "pg_dump of $n failed"
    chmod 600 "$PART/postgres/$n.dump" || backup_fail "could not set mode 600 on the dump of $n"; echo "   postgres ok  $n"
  done
elif [ "$SRV_PRESENT" -eq 1 ]; then
  if [ -n "$RC_WHY" ]; then note "receipt $RCPT is not trusted ($RC_WHY): no database is dumped from it; databases are backed up only as far as backup.sh covers them"
  else note "no receipt in $RCPT (an install before receipts): databases are backed up only as far as backup.sh covers them"; fi
fi
if [ "$RC_SEEN" -eq 1 ]; then   # only a trusted receipt is saved as install.receipt (the name a later --drop-databases --receipt would trust); any other is kept under a name that says so
  if [ "$RC_TRUST" -eq 1 ]; then RCNAME=install.receipt
  elif [ -L "$RCPT" ]; then RCNAME=""; RC_WHY="$RCPT is a symbolic link to $(readlink "$RCPT"): not copied"   # the target is never read
  elif [ -z "$RCPT_ARG" ] && [ -L "$SRV/etc" ]; then RCNAME=""; RC_WHY="$SRV/etc is a symbolic link: not copied"
  elif [ -f "$RCPT" ] && [ -r "$RCPT" ]; then RCNAME=install.receipt.UNTRUSTED
  else RCNAME=""; fi
  if [ -z "$RCNAME" ]; then note "the receipt $RCPT ($RC_WHY) is not copied into the backup"
  else
    [ "$RC_TRUST" -eq 1 ] || note "the receipt is NOT TRUSTED ($RC_WHY): it is kept as $RCNAME for reading only (every line prefixed '# UNTRUSTED copy: ', so it can never validate); no --drop-databases can use it"
    if [ "$RC_TRUST" -eq 1 ]; then
      echo "+ cp $RCPT $PART/$RCNAME"; [ "$EXEC" -eq 0 ] || { ( umask 077; cp "$RCPT" "$PART/$RCNAME" ) || backup_fail "could not copy the receipt"; }
    else
      echo "+ defanged copy of $RCPT to $PART/$RCNAME"; [ "$EXEC" -eq 0 ] || { ( umask 077; sed 's/^/# UNTRUSTED copy: /' "$RCPT" > "$PART/$RCNAME" ) || backup_fail "could not copy the receipt"; }
    fi
  fi
fi
echo "+ write the list of what will be removed to $PART/removal-list.txt"
[ "$EXEC" -eq 0 ] || { ( umask 077; removal_list > "$PART/removal-list.txt" ) || backup_fail "could not write the removal list"; }
echo "+ sha256 manifest, then mv $PART $BKS"
if [ "$EXEC" -eq 1 ]; then
  ( cd "$PART" && umask 077 && : > MANIFEST.sha256 && find . -type f ! -name MANIFEST.sha256 | sed 's#^\./##' | sort | while IFS= read -r rel; do printf '%s  %s\n' "$(shasum -a 256 "$rel" | cut -d' ' -f1)" "$rel"; done >> MANIFEST.sha256 ) || backup_fail "could not write the manifest"
  [ -s "$PART/MANIFEST.sha256" ] || backup_fail "the manifest is empty (an empty manifest verifies nothing)"
  ( cd "$PART" && shasum -a 256 -c MANIFEST.sha256 >/dev/null 2>&1 ) || backup_fail "the manifest does not verify"
  [ ! -e "$BKS" ] && [ ! -L "$BKS" ] || backup_fail "$BKS appeared meanwhile: not overwritten"
  mv "$PART" "$BKS" || backup_fail "could not rename $PART"
  PART="$BKS"; chmod 700 "$BKS" || backup_fail "could not set mode 700 on $BKS"; echo "   backup complete and verified: $BKS"
fi

# ---- 3. stop only what is ours ------------------------------------------------------------------------------------------------------------------------
step "3. Stop only what belongs to this install (never by port or by name)"
SUPBIN="$SRV/bin/finndaemon"; [ -x "$SUPBIN" ] || SUPBIN="$ROOT/bin/finndaemon"
if [ -n "$ALIVE_SVC" ]; then
  ALIVE_SVC="${ALIVE_SVC# }"
  if [ "$EXEC" -eq 1 ]; then echo "+ $SUPBIN --prefix $SRV --ws-prefix $WS stop $ALIVE_SVC"; "$SUPBIN" --prefix "$SRV" --ws-prefix "$WS" stop $ALIVE_SVC || fail "finndaemon stop did not stop everything of ours (above)"
  else echo "+ $SUPBIN --prefix $SRV --ws-prefix $WS stop $ALIVE_SVC"; fi
else note "no process of ours is running (no live pid file)"; fi
note "PostgreSQL is left running as it is (this tool never stops the Homebrew server)"
# job labels linked by us: bootout, then verify
# the patterns are only OUR prefix (an empty one would be "/" and match every job) and the /opt link only when that link is ours
LABPAT=(); [ -z "$SRVP" ] || LABPAT+=(-e "$SRV/"); [ "$LINKOURS" -eq 0 ] || LABPAT+=(-e "$LINK/")

for f in ${OURLA[@]+"${OURLA[@]}"}; do
  lab="$(basename "$f" .plist)"
  if [ "$EXEC" -eq 1 ] && ! loaded "$lab"; then note "$lab: not loaded"; continue; fi
  # the link is ours, but a loaded job of that label is booted out only when its definition names our prefix (or our link), like the daemon labels below
  if loaded "$lab" && { [ "${#LABPAT[@]}" -eq 0 ] || ! launchctl print "$DOM/$lab" 2>/dev/null | grep -qF "${LABPAT[@]}"; }; then note "$lab: loaded, but its definition does not name our prefix: NOT OURS, left loaded (only the link is removed)"; continue; fi
  echo "+ launchctl bootout $DOM/$lab"
  if [ "$EXEC" -eq 1 ]; then launchctl bootout "$DOM/$lab" >/dev/null 2>&1; loaded "$lab" && fail "job $lab is still loaded after bootout"; fi
done
# a daemon label that is loaded but has no live pid of ours: ours only when its definition names our prefix; otherwise it is another install's and stays
# the patterns are only OUR prefix (an empty one would be "/" and match every job) and the /opt link only when that link is ours
for s in $SERVICES; do
  [ "$s" = postgres ] && continue; lab="finndaemon.$s"
  case " $ALIVE_SVC " in *" $s "*) continue ;; esac
  if loaded "$lab"; then
    if [ "${#LABPAT[@]}" -gt 0 ] && launchctl print "$DOM/$lab" 2>/dev/null | grep -qF "${LABPAT[@]}"; then
      echo "+ launchctl bootout $DOM/$lab   (its definition names our prefix)"
      if [ "$EXEC" -eq 1 ]; then launchctl bootout "$DOM/$lab" >/dev/null 2>&1; loaded "$lab" && fail "label $lab is still loaded after bootout"; fi
    else note "$lab: loaded, but not by a pid of ours and its definition does not name our prefix: NOT OURS, left alone"; fi
  fi
done
if [ "$EXEC" -eq 1 ]; then
  for pid in $OURPIDS; do kill -0 "$pid" 2>/dev/null && fail "process $pid (ours) is still running: stop it by hand, it is not killed for you"; done
  OURPIDS_BEFORE="$OURPIDS"; report_ports || fail "a port is still held by a process of ours"
  [ "${#FAILS[@]}" -eq 0 ] || { echo; echo "STOP FAILED: nothing was removed. Fix the lines above and run this again (it is idempotent)." >&2; for x in "${FAILS[@]}"; do echo "  - $x" >&2; done; exit 1; }
  echo "   verified: no process or label of ours is left"
fi

# ---- 4. remove -----------------------------------------------------------------------------------------------------------------------------------------
step "4. Remove what the installer created (and nothing else)"
OPT_W=0; [ -d "$OPT" ] && [ -w "$OPT" ] && OPT_W=1
for f in ${OURLA[@]+"${OURLA[@]}"}; do
  case "$f" in "$LA"/finndaemon.*.plist) ;; *) fail "refusing to remove $f: not a finndaemon link in $LA"; continue ;; esac
  [ -L "$f" ] || { fail "refusing $f: it is not a symlink"; continue; }
  run rm -- "$f" || fail "could not remove $f"
done
empty_prefix() {   # empty_prefix PATH: remove its contents (never the folder itself here), only for a guarded prefix of ours
  local d="$1"
  [ -n "$d" ] && [ "$d" != / ] || { fail "empty or root path refused"; return 1; }
  case "$d" in /?*) ;; *) fail "refusing relative path '$d'"; return 1 ;; esac
  [ "$d" = "$SRV" ] || [ "$d" = "$WS" ] || { fail "refusing $d: it is not one of the two prefixes"; return 1; }
  [ -d "$d" ] && [ ! -L "$d" ] || { fail "refusing $d: not a real directory"; return 1; }
  [ -f "$d/share/VERSION" ] || { fail "refusing $d: no share/VERSION (not ours)"; return 1; }
  echo "+ find $d -mindepth 1 -maxdepth 1 -exec rm -rf -- {} +"
  [ "$EXEC" -eq 1 ] || return 0
  find "$d" -mindepth 1 -maxdepth 1 -exec rm -rf -- {} + || { fail "could not empty $d"; return 1; }
}
SUDO_LINES=()
rmdir_prefix() {   # rmdir_prefix PATH: only the Server folder can need root (it lives in /opt); the Workstation folder is in your home
  local d="$1"
  if [ "$d" != "$SRV" ]; then
    [ "$EXEC" -eq 1 ] || { echo "+ rmdir -- $d"; return 0; }
    echo "+ rmdir -- $d"; rmdir -- "$d" || fail "could not remove the empty folder $d (is $(dirname "$d") writable by you? this is a step for you, not for sudo)"
    return 0
  fi
  [ "$EXEC" -eq 1 ] || { echo "+ rmdir -- $d   (or: sudo rmdir -- $d when $(dirname "$d") is not writable by you)"; return 0; }
  if [ -w "$(dirname "$d")" ]; then echo "+ rmdir -- $d"; rmdir -- "$d" || fail "could not remove the empty folder $d"
  else SUDO_LINES+=("sudo rmdir -- $d"); fi
}
if [ "$SRV_PRESENT" -eq 1 ]; then empty_prefix "$SRV" && rmdir_prefix "$SRV"; fi
if [ "$SRV_EMPTY" -eq 1 ]; then rmdir_prefix "$SRV"; fi
if [ "$WS_PRESENT" -eq 1 ]; then empty_prefix "$WS" && rmdir_prefix "$WS"; fi
[ -z "$WS_KEEP_REASON" ] || note "Workstation prefix $WS kept: $WS_KEEP_REASON"
if [ "$LINKOURS" -eq 1 ]; then
  if [ "$EXEC" -eq 0 ]; then echo "+ rm -- $LINK   (or: sudo rm -- $LINK when $OPT is not writable by you; the sudo form runs only with --approve-sudo)"
  elif [ "$OPT_W" -eq 1 ]; then echo "+ rm -- $LINK"; rm -- "$LINK" || fail "could not remove $LINK"
  else SUDO_LINES+=("sudo rm -- $LINK"); fi
fi
if [ "${#SUDO_LINES[@]}" -gt 0 ]; then
  # the link first, then the folder (the order the installer made them in, reversed)
  ORD=(); for x in "${SUDO_LINES[@]}"; do case "$x" in "sudo rm -- "*) ORD=("$x" ${ORD[@]+"${ORD[@]}"}) ;; *) ORD=(${ORD[@]+"${ORD[@]}"} "$x") ;; esac; done
  for x in "${ORD[@]}"; do
    if [ "$SUDO_OK" -eq 1 ]; then
      echo "+ $x"
      case "$x" in
        "sudo rm -- $LINK") [ -L "$LINK" ] && sudo rm -- "$LINK" || fail "$x failed" ;;
        "sudo rmdir -- $SRV") sudo rmdir -- "$SRV" || fail "$x failed" ;;
        *) fail "refusing an unexpected sudo line: $x" ;;
      esac
    else
      echo "ROOT STEP (not run, no --approve-sudo): $x"; fail "$x   (root-owned: read it, then run it yourself or re-run with --approve-sudo)"
    fi
  done
fi

# ---- 5. PostgreSQL -------------------------------------------------------------------------------------------------------------------------------------
step "5. PostgreSQL (Homebrew; this tool never changes the server itself)"
if [ "$DROPDB" -eq 1 ] && { [ "${#OTHER_SRVS[@]}" -gt 0 ] || [ -n "$WS_KEEP_REASON" ]; }; then
  # another Server version, or a Workstation prefix that stays, uses this cluster and may use these very names (registrar_personal belongs to the Workstation): nothing is dropped
  fail "--drop-databases skipped: ${OTHER_SRVS[0]:-the kept Workstation prefix $WS} is still in use and shares this cluster; remove it first, or drop by hand what you are sure is unused (created per receipt: databases [$(created_names database | tr '\n' ' ')] roles [$(created_names role | tr '\n' ' ')])"
elif [ "$DROPDB" -eq 1 ]; then
  pre_db="$(preex_names database)"; pre_role="$(preex_names role)"
  dbs="$(created_names database)"; roles="$(created_names role)"
  drop_one() {   # drop_one database|role NAME
    local k="$1" n="$2" pre sql ex
    case "$n" in ''|*[!a-z0-9_]*) fail "refusing to drop '$n': unexpected characters"; return ;; postgres|template0|template1|"$ADMIN") fail "refusing to drop '$n': a system or administrator name"; return ;; esac
    if [ "$k" = database ]; then pre=" $pre_db "; sql="DROP DATABASE IF EXISTS \"$n\""; else pre=" $pre_role "; sql="DROP ROLE IF EXISTS \"$n\""; fi
    case "$(echo "$pre" | tr '\n' ' ')" in *" $n "*) echo "   $k $n: pre-existing: NEVER dropped"; return ;; esac
    echo "+ psql -X -h localhost -p $PGPORTN -U $ADMIN -d postgres -c '$sql'"
    [ "$EXEC" -eq 1 ] || return 0
    psqla -c "$sql" >/dev/null || { fail "$sql failed (does another database or role still depend on it? is PostgreSQL running?)"; return; }
    if [ "$k" = database ]; then ex="$(psqla -c "select 1 from pg_catalog.pg_database where datname = '$n'")" || { fail "$k $n: could not verify the drop (PostgreSQL did not answer)"; return; }
    else ex="$(psqla -c "select 1 from pg_catalog.pg_roles where rolname = '$n'")" || { fail "$k $n: could not verify the drop (PostgreSQL did not answer)"; return; }; fi
    case "$ex" in 1) fail "$k $n is still there after the drop" ;; "") echo "   $k $n: dropped (verified)" ;; *) fail "$k $n: unexpected answer while verifying the drop" ;; esac
  }
  for n in $dbs; do drop_one database "$n"; done
  for n in $roles; do drop_one role "$n"; done
  for n in $pre_db; do echo "   database $n: pre-existing: kept"; done; for n in $pre_role; do echo "   role $n: pre-existing: kept"; done
else
  note "nothing was dropped (default). The install recorded as created: databases [$(created_names database | tr '\n' ' ')] roles [$(created_names role | tr '\n' ' ')];"
  note "pre-existing and never to be dropped: databases [$(preex_names database | tr '\n' ' ')] roles [$(preex_names role | tr '\n' ' ')]"
  if [ "$RC_TRUST" -eq 1 ]; then note "to drop what was created: re-run with --drop-databases (add --receipt $BKS/install.receipt once the prefix is gone)"
  else note "this receipt is not trusted, so --drop-databases cannot use it: drop by hand only what you know this install created"; fi
fi
echo "Homebrew packages and the PostgreSQL server are untouched. By hand, only if you want them gone (nothing here runs them):"
echo "   brew services list; brew uninstall postgresql@17 python@3.12   (the data folder \$(brew --prefix)/var/postgresql@17 stays until you delete it)"

# ---- 6. verify -------------------------------------------------------------------------------------------------------------------------------------------
step "6. Verify"
if [ "$EXEC" -eq 0 ]; then echo "dry run: nothing was changed. Re-run with --execute (asks first) or --yes to do it."; exit 0; fi
if [ "$SRV_PRESENT" -eq 1 ] || [ "$SRV_EMPTY" -eq 1 ]; then
  { [ -d "$SRV" ] && [ -n "$(ls -A "$SRV" 2>/dev/null)" ]; } && fail "$SRV is not empty"
  [ ! -e "$SRV" ] || [ "$SUDO_OK" -eq 0 ] || fail "$SRV is still there"
fi
[ "$WS_PRESENT" -eq 0 ] || [ ! -e "$WS" ] || fail "$WS is still there"
for f in ${OURLA[@]+"${OURLA[@]}"}; do [ ! -e "$f" ] && [ ! -L "$f" ] || fail "$f is still there"; done
[ "$LINKOURS" -eq 0 ] || [ "$SUDO_OK" -eq 0 ] || [ ! -L "$LINK" ] || fail "$LINK is still there"
if [ "${#FAILS[@]}" -eq 0 ]; then echo "everything requested is gone and verified. Backup: $BKS"; exit 0; fi
echo; echo "NOT DONE (${#FAILS[@]}):"; for x in "${FAILS[@]}"; do echo "  - $x"; done; echo "backup: $BKS"
exit 1
