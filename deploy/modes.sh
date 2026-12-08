# shellcheck shell=bash
# Install modes A / B / C of setup.sh (design.md 4.10, 4.12, 4.14; Blueprints/docs/amendment_install_modes_draft.md). Sourced after ubuntu.sh.
#   A server       /opt/FinnDaemon-<version>   three OS users, units kept in share/ and linked (systemctl link; launchd on macOS)
#   B workstation  $HOME/FinnDaemon            the user; user-level units
#   C full         A's components in /opt/FinnDaemon-<version> (one sudo, then user-owned) and B's in $HOME/FinnDaemon; no dedicated users
# Everything of ours lives inside the prefix. Outside it, only: PostgreSQL (system default), the links that register units and plists,
# the sudoers link, the /opt/FinnDaemon symlink, the journal and --backup-dir. Nothing here runs without the plan/approve machinery of
# ubuntu.sh (every sudo step is listed first; --yes never approves it). Bash 3.2 compatible.
#
# Variables set by setup.sh before this file is used: IMODE (A|B|C|""), INFRA_VERSION, SRV_PREFIX, SRV_LINK, WS_PREFIX, PFX (the prefix of the
# part that holds the code this run installs), UNIT_CODE, UNIT_HOME, UNIT_AN_HOME, MAC_A, ALIAS_NOTE, LAUNCHD_DIR, SECRETS_ROOT, SKIP_PR.

modes_normpath() {   # lexical normalisation of an absolute path (no symlink is followed): /a/b/../c -> /a/c
  awk -v p="$1" 'BEGIN { n = split(p, a, "/"); m = 0
    for (i = 1; i <= n; i++) { if (a[i] == "" || a[i] == ".") continue; if (a[i] == "..") { if (m > 0) m--; continue }; s[++m] = a[i] }
    r = ""; for (i = 1; i <= m; i++) r = r "/" s[i]; print (r == "" ? "/" : r) }'
}
modes_inside() {   # modes_inside PATH PREFIX: 0 when PATH is PREFIX or below it (both normalised)
  local a b; a="$(modes_normpath "$1")"; b="$(modes_normpath "$2")"
  [ "$a" = "$b" ] && return 0
  case "$a/" in "$b"/*) return 0 ;; esac
  return 1
}
modes_check_backup_dir() {   # --backup-dir: required, no default, absolute, never inside a prefix of this install
  [ -n "$BACKUP_DIR" ] || die "--backup-dir DIR is required (there is no default location): choose a folder outside the prefix, for example on another disk"
  case "$BACKUP_DIR" in /*) ;; *) die "--backup-dir must be an absolute path" ;; esac
  local p
  for p in "$SRV_PREFIX" "$SRV_LINK" "$WS_PREFIX"; do
    case "$IMODE:$p" in A:"$WS_PREFIX"|B:"$SRV_PREFIX"|B:"$SRV_LINK") continue ;; esac
    if modes_inside "$BACKUP_DIR" "$p"; then die "--backup-dir $BACKUP_DIR is inside the prefix $p: a backup must survive the loss of the prefix; choose a folder outside it"; fi
  done
}

# ---------------------------------------------------------------------------------------------------------------
# components and their folders
modes_srv_comps() {   # the components whose state lives in the Server part (var/<c>, etc/secrets/<c>)
  local c
  for c in datafeeder newsfeeder eventhub screener registrar-hub proxy desk predictor analysts registrar; do
    case "$c" in
      datafeeder) [ "$SKIP_DF" -eq 0 ] || continue ;; newsfeeder) [ "$SKIP_NF" -eq 0 ] || continue ;; eventhub) [ "$SKIP_EH" -eq 0 ] || continue ;;
      screener) [ "$SKIP_SC" -eq 0 ] || continue ;; registrar-hub) [ "$SKIP_HB" -eq 0 ] || continue ;; proxy) [ "$SKIP_PX" -eq 0 ] || continue ;;
      desk) [ "$SKIP_DK" -eq 0 ] || continue ;; predictor) [ "$SKIP_PR" -eq 0 ] || continue ;;
      analysts) { [ "$IMODE" = A ] && [ "$SKIP_AN" -eq 0 ]; } || continue ;; registrar) { [ "$IMODE" = A ] && [ "$SKIP_RG" -eq 0 ]; } || continue ;;
    esac
    printf '%s\n' "$c"
  done
}
modes_sec_link_target() {   # modes_sec_link_target PREFIX HOME COMPONENT: relative when the home is PREFIX/var/<c> (survives an upgrade copy), else absolute
  if [ "$2" = "$1/var/$3" ]; then printf '../../etc/secrets/%s' "$3"; else printf '%s/etc/secrets/%s' "$1" "$3"; fi
}
modes_secret_mode_dir() { if [ "$IMODE" = A ]; then if [ "$1" = desk ]; then echo 700; else echo 710; fi; else echo 700; fi; }

modes_unit_vars() {   # what the unit files say: the /opt/FinnDaemon symlink, never a version (upgrade flips the link, the units stay)
  UNIT_CODE="$FEEDERS_DIR"; UNIT_HOME="$FD_HOME"; UNIT_AN_HOME="${AN_HOME:-$FD_HOME/analysts}"; UNIT_SECRETS="$PFX/etc/secrets"
  case "$IMODE" in A|C) UNIT_CODE="${FEEDERS_DIR/#$SRV_PREFIX/$SRV_LINK}"; UNIT_HOME="${FD_HOME/#$SRV_PREFIX/$SRV_LINK}"; UNIT_AN_HOME="${UNIT_AN_HOME/#$SRV_PREFIX/$SRV_LINK}"; UNIT_SECRETS="$SRV_LINK/etc/secrets" ;; esac
}

# ---------------------------------------------------------------------------------------------------------------
# summary lines of the plan
modes_summary() {
  [ -n "$IMODE" ] || return 0
  note ""
  note "install mode: $IMODE ($(case $IMODE in A) echo server;; B) echo workstation;; C) echo full;; esac))   version $INFRA_VERSION (share/VERSION)"
  [ -z "$ALIAS_NOTE" ] || note "$ALIAS_NOTE"
  case "$IMODE" in
    A|C) note "prefix: $SRV_PREFIX   (/opt/FinnDaemon-<version>; the symlink $SRV_LINK points at the active one; units and the sudoers file reference the symlink)" ;;
  esac
  case "$IMODE" in B|C) note "prefix: $WS_PREFIX   (the Workstation part, unversioned, owned by you)" ;; esac
  note "layout: bin/ lib/ share/ etc/ (etc/secrets/<component>/) var/ in every prefix; everything of ours is inside it"
  if [ "$IMODE" = B ]; then note "outside the prefix, complete list: PostgreSQL (system default), the links that register user units, --backup-dir ($BACKUP_DIR)"
  else note "outside the prefix, complete list: PostgreSQL (system default), the links that register units/plists, the sudoers link, the $SRV_LINK symlink, the journal, --backup-dir ($BACKUP_DIR)"; fi
  case "$IMODE" in
    A)
      note "OS users (one per trust boundary): $SVC_USER (all services and jobs), $DESK_USER (the Desk run job and its model credential), $SYSOP_USER (the Server Operator)"
      [ "$SKIP_DK" -eq 0 ] || note "  $DESK_USER: not created (add --include desk)"
      [ "$SKIP_S11" -eq 0 ] || note "  $SYSOP_USER: not created (add --include operator)"
      note "owner access: run this yourself, setup never does:  sudo usermod -aG $SVC_USER $(id -un)   (on macOS: sudo dseditgroup -o edit -a $(id -un) -t user $SVC_USER)"
      ;;
    C) note "mode C: one user owns both prefixes and runs everything, no dedicated users: the separation of the Desk and the Server Operator is not enforced here (as on this Mac today). A Server database and a Workstation database never share a PostgreSQL role (R2)" ;;
  esac
  [ "$IMODE" != B ] || note "mode B: no Server component and no server database are installed; the Server's token commands are printed for the Server's owner"
  modes_migration_plan
}

# ---------------------------------------------------------------------------------------------------------------
# old homes: a printed plan, never run (decision 9)
modes_migration_plan() {
  [ "$IMODE" = B ] || [ "$IMODE" = C ] || [ "$IMODE" = A ] || return 0
  local found=0 spec h name dest note_ bk="${BACKUP_DIR:-<--backup-dir>}"
  local lines=""
  for spec in ".analysts:analysts:$WS_PREFIX/var/analysts:ANALYSTS_HOME" ".registrar:registrar:$WS_PREFIX/var/registrar:REGISTRAR_HOME" \
              ".finn:finn:$WS_PREFIX/var/finn:FINN_HOME" ".eventhub-local:eventhub-local:$WS_PREFIX/var/eventhub-local:" ".findaemon:findaemon:$SRV_PREFIX/var:FINNDAEMON_HOME"; do
    h="${spec%%:*}"; spec="${spec#*:}"; name="${spec%%:*}"; spec="${spec#*:}"; dest="${spec%%:*}"; var="${spec#*:}"
    case "$h:$IMODE" in .findaemon:B) dest="" ;; .analysts:A|.registrar:A|.finn:A|.eventhub-local:A) continue ;; esac
    [ -d "$HOME/$h" ] || continue
    found=1
    lines="$lines
   $HOME/$h  ->  ${dest:-(a Server home: not used in mode B)}"
    lines="$lines
     backup:  mkdir -p -m 700 $bk/old-homes && cp -a $HOME/$h $bk/old-homes/$name"
    if [ -n "$dest" ]; then
      lines="$lines
     copy:    mkdir -p $dest && cp -a $HOME/$h/. $dest/
     verify:  diff -r $HOME/$h $dest"
    fi
    if [ -n "$var" ]; then lines="$lines
     or keep it in place:  export $var=$HOME/$h"
    elif [ "$h" = .eventhub-local ]; then lines="$lines
     or keep it in place:  --local-hub-home $HOME/$h"; fi
  done
  note ""
  if [ "$found" = 0 ]; then note "old homes (~/.analysts ~/.registrar ~/.finn ~/.eventhub-local ~/.findaemon): no old home found, nothing to migrate"; return 0; fi
  note "OLD HOMES found. This installer never moves, copies into, or deletes them. The commands below are printed for you to run, in this order, after reading them;"
  note "the old folder is left for you to delete. Until you copy, a live install keeps working where it is when you export the variables shown:$lines"
  note "   (the backup copies hold tokens and connection strings: keep $bk mode 700; FINDAEMON_HOME (legacy) is still read for one release as an alias of FINNDAEMON_HOME)"
}

# ---------------------------------------------------------------------------------------------------------------
# mode A: users, folders, files, seal (Linux and macOS)
modes_users_plan() {
  local u h g
  for u in "$SVC_USER:$FD_HOME:" "$DESK_USER:$FD_HOME/desk:$SVC_USER" "$SYSOP_USER:$(sysop_home):$SVC_USER"; do
    h="${u#*:}"; g="${h#*:}"; h="${h%%:*}"; u="${u%%:*}"
    [ "$u" = "$DESK_USER" ] && [ "$SKIP_DK" -ne 0 ] && continue
    [ "$u" = "$SYSOP_USER" ] && [ "$SKIP_S11" -ne 0 ] && continue
    id "$u" >/dev/null 2>&1 && continue
    if [ "$MAC_A" = 1 ]; then
      # NOT VERIFIED on a real Mac: sysadminctl flags and group semantics are from the manual page, nothing ran here
      [ "$u" != "$SVC_USER" ] || plan_add dseditgroup -o create "$SVC_USER"
      plan_add sysadminctl -addUser "$u" -shell /usr/bin/false -home /var/empty
      [ "$u" = "$SVC_USER" ] || plan_add dseditgroup -o edit -a "$u" -t user "$SVC_USER"
    else plan_add useradd --system --user-group --home-dir "$h" --no-create-home --shell /usr/sbin/nologin "$u"; fi
  done
}
desk_home() { printf '%s' "${DESK_HOME_DIR:-$FD_HOME/desk}"; }
sysop_home() { printf '%s' "${SYSOP_HOME_DIR:-$PFX/etc/secrets/sysop}"; }

server_account() {   # mode A: the prefix, its folders and modes, the users, the helper files
  step "C. Prefix, users and folders ($PFX)"
  plan_reset
  local me grp c sec
  me="$(id -un)"; grp="$(id -gn)"
  [ "$MAC_A" = 1 ] && note "macOS users: sysadminctl/dseditgroup are NOT VERIFIED on a real Mac (built from their manual pages, nothing ran)"
  modes_users_plan
  plan_add install -d -m 755 -o root -g "$ROOT_GRP" "$PFX"
  [ -d "$PFX/lib" ] && plan_add chown -R "$me:$grp" "$PFX/lib"   # unseal for this run; sealed again at the end
  plan_add install -d -m 755 -o root -g "$ROOT_GRP" "$PFX/bin"
  plan_add install -d -m 755 -o "$me" -g "$grp" "$FEEDERS_DIR"
  plan_add install -d -m 755 -o root -g "$ROOT_GRP" "$PFX/share"
  for c in libexec systemd sudoers launchd; do plan_add install -d -m 755 -o root -g "$ROOT_GRP" "$PFX/share/$c"; done
  plan_add install -d -m 751 -o root -g "$SVC_USER" "$PFX/etc"   # 751 (owner decision 2026-12-07): the desk and sysop users reach their own 700 folders without joining the service group
  plan_add install -d -m 710 -o root -g "$SVC_USER" "$PFX/etc/secrets"
  plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME"
  for c in run log; do plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/$c"; done
  for c in $(modes_srv_comps); do
    if [ "$c" = desk ]; then
      plan_add install -d -m 700 -o "$DESK_USER" -g "$DESK_USER" "$PFX/etc/secrets/desk"   # the run job's credential files only
      plan_add install -d -m 710 -o "$SVC_USER" -g "$SVC_USER" "$PFX/etc/secrets/desk-intake"   # the intake's own folder: pg_intake.dsn, read through DESK_PG_DSN_INTAKE
      plan_add install -d -m 750 -o "$DESK_USER" -g "$SVC_USER" "$FD_HOME/desk"
      plan_add install -d -m 750 -o "$DESK_USER" -g "$SVC_USER" "$FD_HOME/desk/outbox"
      plan_add install -d -m 755 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/desk/receipts"
      plan_add sudo -u "$DESK_USER" ln -sfn "$(modes_sec_link_target "$PFX" "$FD_HOME/desk" desk)" "$FD_HOME/desk/secrets"
    else
      plan_add install -d -m 710 -o "$SVC_USER" -g "$SVC_USER" "$PFX/etc/secrets/$c"
      plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/$c"
      plan_add sudo -u "$SVC_USER" ln -sfn "$(modes_sec_link_target "$PFX" "$FD_HOME/$c" "$c")" "$FD_HOME/$c/secrets"
    fi
  done
  if [ "$SKIP_S11" -eq 0 ]; then
    # Server Operator (S11) minimum: its own account, its folders, the launcher, the policy (with its recorded hash), the prompt and the generated
    # sudoers whitelist (a file in the prefix, linked into sudoers.d). No credential, budget or operator.toml is made.
    plan_add install -d -m 700 -o "$SYSOP_USER" -g "$SYSOP_USER" "$(sysop_home)"
    plan_add install -d -m 700 -o "$SYSOP_USER" -g "$SYSOP_USER" "$(sysop_home)/.config"
    plan_add install -d -m 700 -o "$SYSOP_USER" -g "$SYSOP_USER" "$(sysop_home)/.config/server-operator"
    plan_add install -d -m 750 -o "$SYSOP_USER" -g "$SVC_USER" "$FD_HOME/log/operator"
    plan_add install -d -m 750 -o "$SYSOP_USER" -g "$SVC_USER" "$FD_HOME/log/operator/reports"
    plan_add install -d -m 755 -o root -g "$ROOT_GRP" "$LIBDIR/operator"
    plan_fn "install -m 644 deploy/operator/policy.py, policy.toml (+ policy.toml.sha256) and agents/server-operator.md into $LIBDIR/operator; install -m 755 bin/server-operator into $PFX/bin" ud_s11_files
    plan_fn "generate the sudoers whitelist from policy.toml, check it with visudo -cf, install -m 440 it as $PFX/share/sudoers/finndaemon-sysop and link it: ln -sfn $SRV_LINK/share/sudoers/finndaemon-sysop $SUDOERS_DIR/finndaemon-sysop (sudo reads the file the link points at: NOT VERIFIED on a real host)" ud_s11_sudoers
  fi
  plan_fn "install -m 644 share/VERSION, install -m 755 bin/finndaemon, bin/findaemon (deprecated wrapper), the helper scripts and layout.sh into $PFX (bin and share/libexec)" ud_modes_install_files
  # the symlink: made when absent or already ours; an install beside an older one never flips it (./setup.sh upgrade does)
  local cur=""; [ -L "$SRV_LINK" ] && cur="$(readlink "$SRV_LINK")"
  if [ -z "$cur" ] || [ "$cur" = "$PFX" ]; then plan_add ln -sfn "$PFX" "$SRV_LINK"
  else note "$SRV_LINK points at $cur: it is NOT flipped by an install; copy the state and flip it with ./setup.sh upgrade --mode A (rollback flips it back)"; fi
  sudoize_plan
  plan_run "prefix, users and folders"
}
ud_modes_install_files() {   # the files of the repo that live in the prefix (run as root through the plan)
  local f
  sudo install -m 644 -o root -g "$ROOT_GRP" "$INFRA_DIR/share/VERSION" "$PFX/share/VERSION" || return 1
  for f in finndaemon findaemon server-operator; do sudo install -m 755 -o root -g "$ROOT_GRP" "$INFRA_DIR/bin/$f" "$PFX/bin/$f" || return 1; done
  for f in backup.sh restore.sh verify.sh tokencheck.sh sqlite_backup.py pgrun.py mkdsn.py layout.sh; do sudo install -m 755 -o root -g "$ROOT_GRP" "$DEPLOY_DIR/$f" "$LIBDIR/$f" || return 1; done
  if [ "$SKIP_PR" -eq 0 ]; then
    printf '#!/bin/sh\n# the Predictor resolves its home as $FINNDAEMON_HOME/predictor\nFINNDAEMON_HOME="${FINNDAEMON_HOME:-%s/var}" exec %s/lib/Predictor/.venv/bin/predictor "$@"\n' "$SRV_LINK" "$SRV_LINK" > "$WORK/predictor.launcher"
    sudo install -m 755 -o root -g "$ROOT_GRP" "$WORK/predictor.launcher" "$PFX/bin/predictor" || return 1
  fi
}
modes_seal() {   # the last step of a mode A install: bin lib share are root:$ROOT_GRP and read-only to the three users
  [ "$IMODE" = A ] || return 0
  plan_reset
  plan_add chown -R root:$ROOT_GRP "$PFX/bin" "$PFX/lib" "$PFX/share"
  plan_add chmod -R go-w "$PFX/bin" "$PFX/lib" "$PFX/share"
  sudoize_plan
  plan_run "seal: bin lib share read-only to the service users"
}

# ---------------------------------------------------------------------------------------------------------------
# modes B and C: user-level layout (no sudo), and mode C's single sudo step
modes_c_prefix() {   # the Server part of mode C: created once with sudo and given to the installing user; the symlink is made in the same step
  step "C0. Server prefix of mode C (the one step that needs sudo)"
  plan_reset
  local me grp; me="$(id -un)"; grp="$(id -gn)"
  plan_add install -d -o "$me" -g "$grp" "$SRV_PREFIX"
  local cur=""; [ -L "$SRV_LINK" ] && cur="$(readlink "$SRV_LINK")"
  if [ -z "$cur" ] || [ "$cur" = "$SRV_PREFIX" ]; then plan_add ln -sfn "$SRV_PREFIX" "$SRV_LINK"
  else note "$SRV_LINK points at $cur: not flipped by an install (./setup.sh upgrade --mode C does)"; fi
  sudoize_plan
  plan_run "Server prefix"
}
modes_user_part() {   # modes_user_part PREFIX COMPONENT:HOME...: folders with modes, secrets links, bin/share files; no sudo
  local pfx="$1" spec c h; shift
  run install -d -m 750 "$pfx" "$pfx/bin" "$pfx/lib" "$pfx/share" "$pfx/etc" "$pfx/var" "$pfx/var/run" "$pfx/var/log"
  run install -d -m 700 "$pfx/etc/secrets"
  for spec in "$@"; do
    c="${spec%%:*}"; h="${spec#*:}"
    run install -d -m 700 "$pfx/etc/secrets/$c"
    run install -d -m 750 "$h"
    if [ -d "$h/secrets" ] && [ ! -L "$h/secrets" ]; then note "$h/secrets is a real folder (kept, not linked into etc/secrets/$c)"
    else run ln -sfn "$(modes_sec_link_target "$pfx" "$h" "$c")" "$h/secrets"; fi
  done
  run install -m 644 "$INFRA_DIR/share/VERSION" "$pfx/share/VERSION"
  local f; for f in finndaemon findaemon; do run install -m 755 "$INFRA_DIR/bin/$f" "$pfx/bin/$f"; done
}
modes_user_layout() {   # B and C: after the summary, before any component
  [ "$IMODE" = B ] || [ "$IMODE" = C ] || return 0
  step "C. Layout of the prefix(es) (user-owned: no sudo here)"
  local specs="analysts:$AN_HOME eventhub-local:$LH_HOME"
  [ "$SKIP_RG" -eq 0 ] && specs="$specs registrar:$RG_HOME"
  [ "$SKIP_AN" -eq 0 ] || specs="eventhub-local:$LH_HOME"
  # shellcheck disable=SC2086
  modes_user_part "$WS_PREFIX" $specs
  if [ "$IMODE" = C ]; then
    local c ss=""
    for c in $(modes_srv_comps); do ss="$ss $c:$FD_HOME/$c"; done
    # shellcheck disable=SC2086
    modes_user_part "$SRV_PREFIX" $ss
  fi
}

# ---------------------------------------------------------------------------------------------------------------
# units: Linux user units (B, C), launchd plists (macOS A)
modes_user_units() {   # modes B and C on Linux and WSL2: systemctl --user units linked from the prefix; macOS has the finndaemon supervisor instead
  [ "$IMODE" = B ] || [ "$IMODE" = C ] || return 0
  step "E. User-level units (systemctl --user, kept in share/systemd-user)"
  case "$OS" in macos) note "macOS: no systemd; the finndaemon supervisor starts the services (bin/finndaemon start all), cron or launchd user agents run the jobs (yours to schedule)"; return 0 ;; esac
  local pfx="$WS_PREFIX" u f out files=""
  [ "$IMODE" = C ] && pfx="$SRV_PREFIX"
  mkdir -p "$WORK/units-user"
  for u in $([ "$IMODE" = C ] && echo "eventhub datafeeder newsfeeder") waker; do
    [ "$u" = waker ] && [ "$SKIP_AN" -ne 0 ] && continue
    [ "$u" = eventhub ] && [ "$SKIP_EH" -ne 0 ] && continue; [ "$u" = datafeeder ] && [ "$SKIP_DF" -ne 0 ] && continue; [ "$u" = newsfeeder ] && [ "$SKIP_NF" -ne 0 ] && continue
    f="finndaemon-$u.service"; out="$WORK/units-user/$f"
    render_unit "$DEPLOY_DIR/systemd/$f" "$out"
    # a user manager cannot drop to another user or apply the system sandbox: those lines are removed (NOT VERIFIED on a real host)
    sed -i.bak -e '/^User=/d' -e '/^Group=/d' -e '/^Protect[A-Za-z]*=/d' -e '/^ReadWritePaths=/d' -e '/^Private[A-Za-z]*=/d' -e '/^Restrict[A-Za-z]*=/d' \
      -e '/^SystemCallFilter=/d' -e '/^SystemCallErrorNumber=/d' -e '/^CapabilityBoundingSet=/d' -e '/^NoNewPrivileges=/d' -e '/^IPAddress/d' -e '/^LockPersonality=/d' -e '/^UMask=/d' \
      -e 's#^WantedBy=finndaemon.target#WantedBy=default.target#' -e '/^PartOf=finndaemon.target/d' "$out"; rm -f "$out.bak"
    files="$files $f"
  done
  [ -n "$files" ] || { note "no unit to link"; return 0; }
  run install -d -m 755 "$pfx/share/systemd-user"
  for f in $files; do run install -m 644 "$WORK/units-user/$f" "$pfx/share/systemd-user/$f"; done
  for f in $files; do run systemctl --user link "$pfx/share/systemd-user/$f"; done
  run systemctl --user daemon-reload
  note "linked, not enabled or started: nothing runs until you enable it (systemctl --user enable --now NAME). To survive logout run, yourself:  loginctl enable-linger $(id -un)   (WSL2: needs systemd enabled; NOT VERIFIED)"
}
modes_launchd_plists() {   # macOS mode A: one plist per wanted daemon (KeepAlive) and per job with an owner's calendar, in share/launchd, linked into LaunchDaemons
  step "E. launchd daemons (macOS mode A; kept in share/launchd and linked into $LAUNCHD_DIR; NOT VERIFIED on a real Mac)"
  plan_reset
  local u f lbl cal jobs="" j
  mkdir -p "$WORK/plists"
  for u in $UNITS_SVC; do
    unit_wanted "$u" || continue
    [ "$u" = waker ] && continue
    lbl="com.finndaemon.$u"; user="$SVC_USER"; [ "$u" = desk ] && user="$SVC_USER"
    render_unit "$DEPLOY_DIR/systemd/finndaemon-$u.service" "$WORK/plists/$u.service"
    python3 "$DEPLOY_DIR/launchd.py" render --unit "$WORK/plists/$u.service" --label "$lbl" --code-dir "$UNIT_CODE" --home "$UNIT_HOME" --secrets-dir "$UNIT_SECRETS" --user "$user" --out "$WORK/plists/$lbl.plist" || die "could not render the plist of $u"
    jobs="$jobs $lbl"
  done
  for j in "backup|$BACKUP_CAL" "screener-run|$SC_RUN_CAL" "screener-grade|$SC_GRADE_CAL" "screener-drop|$SC_DROP_CAL" "registrar-hub-ingest|$HB_ING_CAL" "registrar-hub-track|$HB_TRK_CAL" "desk-run|$DK_RUN_CAL"; do
    u="${j%%|*}"; cal="${j#*|}"; [ -n "$cal" ] || continue
    case "$u" in screener-*) [ "$SKIP_SC" -eq 0 ] || continue ;; registrar-hub-*) [ "$SKIP_HB" -eq 0 ] || continue ;; desk-run) [ "$SKIP_DK" -eq 0 ] || continue ;; backup) [ -n "$BACKUP_DIR" ] || continue ;; esac
    lbl="com.finndaemon.$u"; user="$SVC_USER"; [ "$u" = desk-run ] && user="$DESK_USER"
    render_unit "$DEPLOY_DIR/systemd/finndaemon-$u.service" "$WORK/plists/$u.service"; render_unit "$DEPLOY_DIR/systemd/finndaemon-$u.timer" "$WORK/plists/$u.timer"
    python3 "$DEPLOY_DIR/launchd.py" render --unit "$WORK/plists/$u.service" --timer "$WORK/plists/$u.timer" --calendar "$cal" --label "$lbl" --code-dir "$UNIT_CODE" --home "$UNIT_HOME" --secrets-dir "$UNIT_SECRETS" --user "$user" --out "$WORK/plists/$lbl.plist" || die "could not render the plist of job $u"
    jobs="$jobs $lbl"
  done
  for lbl in $jobs; do plan_add install -m 644 -o root -g wheel "$WORK/plists/$lbl.plist" "$PFX/share/launchd/$lbl.plist"; done
  for lbl in $jobs; do plan_add ln -sfn "$SRV_LINK/share/launchd/$lbl.plist" "$LAUNCHD_DIR/$lbl.plist"; done
  for lbl in $jobs; do plan_add launchctl bootstrap system "$LAUNCHD_DIR/$lbl.plist"; done
  sudoize_plan
  plan_run "launchd daemons"
  note "launchd and sysadminctl were never run on a real Mac by this installer: read the plan, test on a spare account first"
}

# ---------------------------------------------------------------------------------------------------------------
# upgrade and rollback
ud_modes_write_previous() { printf '%s\n' "$MODES_OLD_PFX" | sudo tee "$PFX/share/PREVIOUS" >/dev/null; }
modes_upgrade() {
  step "Upgrade ($IMODE)"
  local did=0
  if [ "$IMODE" = A ] || [ "$IMODE" = C ]; then
    local old=""; [ -L "$SRV_LINK" ] && old="$(readlink "$SRV_LINK")"
    [ -n "$old" ] || die "$SRV_LINK does not exist: nothing to upgrade (install first: ./setup.sh --mode $IMODE)"
    [ "$old" != "$SRV_PREFIX" ] || die "$SRV_PREFIX is already the active prefix: nothing to upgrade"
    [ -d "$SRV_PREFIX" ] || die "the new prefix $SRV_PREFIX is not installed: install it beside the old one first (./setup.sh --mode $IMODE; it does not flip the symlink), then run upgrade"
    MODES_OLD_PFX="$old"; PFX="$SRV_PREFIX"
    plan_reset
    plan_add systemctl stop finndaemon.target
    plan_add cp -a "$old/etc/." "$SRV_PREFIX/etc/"
    plan_add cp -a "$old/var/." "$SRV_PREFIX/var/"
    plan_fn "record the previous prefix in $SRV_PREFIX/share/PREVIOUS (for rollback)" ud_modes_write_previous
    plan_add ln -sfn "$SRV_PREFIX" "$SRV_LINK"
    plan_add systemctl daemon-reload
    plan_add systemctl start finndaemon.target
    sudoize_plan
    say "   state is copied (etc and var), the old prefix $old stays untouched; databases are shared, so each component's own additive schema step"
    say "   (for example its migrate command, which only adds) is run against the same PostgreSQL BEFORE the start; none is invented here: print yours with the runbook"
    say "   then verify:  $SRV_PREFIX/share/libexec/verify.sh --home $SRV_LINK/var --code-dir $SRV_LINK/lib   (rollback: ./setup.sh rollback --mode $IMODE; schema changes are additive, so a rollback does not undo them)"
    plan_run "upgrade of the Server part"
    did=1
  fi
  if [ "$IMODE" = B ] || [ "$IMODE" = C ]; then
    [ -d "$WS_PREFIX" ] || die "$WS_PREFIX does not exist: nothing to upgrade"
    [ -n "$BACKUP_DIR" ] || die "--backup-dir DIR is required for the upgrade of the Workstation part (the backup excludes etc/secrets)"
    modes_check_backup_dir
    local ts tar_; ts="$(date +%Y%m%d-%H%M%S)"; tar_="$BACKUP_DIR/FinnDaemon-ws-$ts.tar"
    say "   Workstation part: back up (without any secrets), then replace bin lib share in place; etc, var and secrets are kept"
    run mkdir -p -m 700 "$BACKUP_DIR"
    run tar -C "$WS_PREFIX" --exclude=secrets -cf "$tar_" .
    say "   then replace the code in place: re-run ./setup.sh --mode $IMODE (idempotent: it rewrites bin/ and share/, keeps etc/ var/ and secrets); update a checkout yourself: git -C $WS_PREFIX/lib/<Component> pull"
    did=1
  fi
  [ "$did" = 1 ]
}
modes_rollback() {
  step "Rollback ($IMODE)"
  [ "$IMODE" = A ] || [ "$IMODE" = C ] || die "rollback is for the Server part (modes A and C): mode B restores from its backup"
  local cur="" prev=""
  [ -L "$SRV_LINK" ] && cur="$(readlink "$SRV_LINK")"
  [ -n "$cur" ] || die "$SRV_LINK does not exist: nothing to roll back"
  [ -f "$cur/share/PREVIOUS" ] && prev="$(head -n 1 "$cur/share/PREVIOUS")"
  [ -n "$prev" ] || die "no previous prefix is recorded in $cur/share/PREVIOUS (an upgrade writes it): nothing was changed"
  [ -d "$prev" ] || die "the previous prefix $prev no longer exists: nothing was changed"
  plan_reset
  plan_add systemctl stop finndaemon.target
  plan_add ln -sfn "$prev" "$SRV_LINK"
  plan_add systemctl daemon-reload
  plan_add systemctl start finndaemon.target
  sudoize_plan
  say "   the symlink goes back to $prev; the databases are not touched: schema changes are additive, so a rollback does not undo them"
  plan_run "rollback"
}
