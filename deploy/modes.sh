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

modes_normpath() {   # lexical normalisation of an absolute path (no symlink is followed): /a/b/../c -> /a/c. The text goes through the environment: awk -v would decode backslash escapes
  MODES_P="$1" awk 'BEGIN { p = ENVIRON["MODES_P"]; n = split(p, a, "/"); m = 0
    for (i = 1; i <= n; i++) { if (a[i] == "" || a[i] == ".") continue; if (a[i] == "..") { if (m > 0) m--; continue }; s[++m] = a[i] }
    r = ""; for (i = 1; i <= m; i++) r = r "/" s[i]; print (r == "" ? "/" : r) }'
}
modes_physical() {   # the path as the kernel resolves it: symlinks followed, .. applied after them; a part that does not exist yet is appended as written
  local p="$1" rest="" b d
  while [ ! -e "$p" ] && [ "$p" != / ]; do
    b="$(basename -- "$p")"; d="$(dirname -- "$p")"
    case "$b" in ..|.) modes_normpath "$1"; return ;; esac   # a .. below a folder that does not exist: nothing there can be a symlink, the text decides
    rest="/$b$rest"; p="$d"
  done
  d="$(cd -P -- "$p" 2>/dev/null && pwd -P)" || d="$p"
  modes_normpath "$d$rest"
}
modes_fold() { case "$(uname_s)" in Darwin) printf '%s' "$1" | tr '[:upper:]' '[:lower:]' ;; *) printf '%s' "$1" ;; esac; }   # APFS and HFS+ volumes are case-insensitive by default
modes_inside() {   # modes_inside PATH PREFIX: 0 when PATH is PREFIX or below it
  local a b; a="$(modes_fold "$1")"; b="$(modes_fold "$2")"
  [ "$a" = "$b" ] && return 0
  case "$a/" in "$b"/*) return 0 ;; esac
  return 1
}
modes_under_home() {   # 0 when the path is under /home or /root, as written (after . and ..) or as the kernel resolves it (units run with ProtectHome=yes)
  local x
  for x in "$(modes_normpath "$1")" "$(modes_physical "$1")"; do case "$x" in /home|/home/*|/root|/root/*) return 0 ;; esac; done
  return 1
}
modes_check_backup_dir() {   # --backup-dir: required, no default, absolute, never inside a prefix of this install (lexically, or after symlinks)
  if [ -z "$BACKUP_DIR" ] && [ "$YES" = 0 ] && [ -t 0 ]; then printf 'Backup directory (absolute path outside every prefix; there is no default): ' >&2; read -r BACKUP_DIR || true; fi
  [ -n "$BACKUP_DIR" ] || die "--backup-dir DIR is required (there is no default location): choose a folder outside the prefix, for example on another disk"
  case "$BACKUP_DIR" in /*) ;; *) die "--backup-dir must be an absolute path" ;; esac
  [ ! -L "$BACKUP_DIR" ] || die "--backup-dir $BACKUP_DIR is a symlink: name the real folder (the install would change the owner of whatever it points at)"
  local p lex phys pl pp
  lex="$(modes_normpath "$BACKUP_DIR")"; phys="$(modes_physical "$BACKUP_DIR")"
  for p in "$SRV_PREFIX" "$SRV_LINK" "$WS_PREFIX"; do
    case "$IMODE:$p" in A:"$WS_PREFIX"|B:"$SRV_PREFIX"|B:"$SRV_LINK") continue ;; esac
    pl="$(modes_normpath "$p")"; pp="$(modes_physical "$p")"
    if modes_inside "$lex" "$pl" || modes_inside "$phys" "$pl" || modes_inside "$phys" "$pp" || modes_inside "$lex" "$pp"; then
      die "--backup-dir $BACKUP_DIR is inside the prefix $p: a backup must survive the loss of the prefix; choose a folder outside it"
    fi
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

modes_swap_prefix() {   # modes_swap_prefix PATH: the versioned prefix at the start of PATH (whole path components only) becomes the symlink
  case "$1" in "$SRV_PREFIX"|"$SRV_PREFIX"/*) printf '%s' "$SRV_LINK${1#"$SRV_PREFIX"}" ;; *) printf '%s' "$1" ;; esac
}
modes_unit_vars() {   # what the unit files say: the /opt/FinnDaemon symlink, never a version (upgrade flips the link, the units stay)
  UNIT_CODE="$FEEDERS_DIR"; UNIT_HOME="$FD_HOME"; UNIT_AN_HOME="${AN_HOME:-$FD_HOME/analysts}"; UNIT_SECRETS="$PFX/etc/secrets"
  case "$IMODE" in A|C) UNIT_CODE="$(modes_swap_prefix "$FEEDERS_DIR")"; UNIT_HOME="$(modes_swap_prefix "$FD_HOME")"; UNIT_AN_HOME="$(modes_swap_prefix "$UNIT_AN_HOME")"; UNIT_SECRETS="$SRV_LINK/etc/secrets" ;; esac
  DEFER_LINKS=0   # an install beside a live older prefix must not register units, the sudoers link or services through the old symlink: ./setup.sh upgrade does it
  if [ "$IMODE" = A ] || [ "$IMODE" = C ]; then
    local cur=""; [ -L "$SRV_LINK" ] && cur="$(readlink "$SRV_LINK")"
    if [ -n "$cur" ] && [ "$cur" != "$SRV_PREFIX" ]; then DEFER_LINKS=1; fi
  fi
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
  [ "$MAC_A" = 0 ] || [ "$PG_MODE" != install ] || note "PostgreSQL (Homebrew): role $PG_USER for the feeders; the roles per component are not made by this installer on a Mac (see the notes at the end)"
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
      # each user has a group of its own and joins no other: the desk and sysop users must not reach the service state (the trust boundaries stay apart)
      plan_add dseditgroup -o create "$u"
      plan_add sysadminctl -addUser "$u" -shell /usr/bin/false -home /var/empty
      plan_add dseditgroup -o edit -a "$u" -t user "$u"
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
  plan_add install -d -m 751 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME"   # 751: the desk and sysop users traverse var to their own folders (their folders stay 750/700)
  plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/run"
  plan_add install -d -m 751 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/log"
  plan_add install -d -m 700 -o "$SVC_USER" -g "$SVC_USER" "$PFX/etc/secrets/backup"   # always: offbox.cmd (600) is the owner's file, the installer never creates it without --offbox-cmd
  for c in $(modes_srv_comps); do
    if [ "$c" = desk ]; then
      plan_add install -d -m 700 -o "$DESK_USER" -g "$DESK_USER" "$PFX/etc/secrets/desk"   # the run job's credential files only
      plan_add install -d -m 710 -o "$SVC_USER" -g "$SVC_USER" "$PFX/etc/secrets/desk-intake"   # the intake's own folder: pg_intake.dsn, read through DESK_PG_DSN_INTAKE
      plan_add install -d -m 750 -o "$DESK_USER" -g "$SVC_USER" "$FD_HOME/desk"
      plan_add install -d -m 750 -o "$DESK_USER" -g "$SVC_USER" "$FD_HOME/desk/outbox"
      plan_add install -d -m 755 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/desk/receipts"
      if [ -d "$FD_HOME/desk/secrets" ] && [ ! -L "$FD_HOME/desk/secrets" ]; then note "$FD_HOME/desk/secrets is a real folder (kept, not linked into etc/secrets/desk): move its files by hand"
      else plan_add sudo -u "$DESK_USER" ln -sfn "$(modes_sec_link_target "$PFX" "$FD_HOME/desk" desk)" "$FD_HOME/desk/secrets"; fi
    else
      plan_add install -d -m 710 -o "$SVC_USER" -g "$SVC_USER" "$PFX/etc/secrets/$c"
      plan_add install -d -m 750 -o "$SVC_USER" -g "$SVC_USER" "$FD_HOME/$c"
      if [ -d "$FD_HOME/$c/secrets" ] && [ ! -L "$FD_HOME/$c/secrets" ]; then note "$FD_HOME/$c/secrets is a real folder (kept, not linked into etc/secrets/$c): move its files by hand"
      else plan_add sudo -u "$SVC_USER" ln -sfn "$(modes_sec_link_target "$PFX" "$FD_HOME/$c" "$c")" "$FD_HOME/$c/secrets"; fi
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
    local o="$DEPLOY_DIR/operator" h sf="$WORK/finndaemon-sysop.sudoers" pyx="${PY:-python3}"
    command -v "$pyx" >/dev/null 2>&1 || pyx=python3
    for c in policy.py policy.toml; do plan_add install -m 644 -o root -g "$ROOT_GRP" "$o/$c" "$LIBDIR/operator/$c"; done
    plan_add install -m 644 -o root -g "$ROOT_GRP" "$DEPLOY_DIR/../agents/server-operator.md" "$LIBDIR/operator/server-operator.md"
    h="$(shasum -a 256 "$o/policy.toml" | cut -d' ' -f1)"; printf '%s  policy.toml\n' "$h" > "$WORK/policy.toml.sha256"
    plan_add install -m 644 -o root -g "$ROOT_GRP" "$WORK/policy.toml.sha256" "$LIBDIR/operator/policy.toml.sha256"
    plan_add install -m 755 -o root -g "$ROOT_GRP" "$INFRA_DIR/bin/server-operator" "$PFX/bin/server-operator"
    # the sudoers whitelist is generated from policy.toml now (in the work folder), checked with visudo -cf, then installed as a file of the prefix and linked
    "$pyx" "$o/policy.py" sudoers --policy "$o/policy.toml" --user "$SYSOP_USER" > "$sf" 2>/dev/null || die "could not generate the sudoers whitelist from policy.toml"
    visudo -cf "$sf" >/dev/null 2>&1 || die "the generated sudoers file did not pass visudo -cf: nothing was installed"
    note "sudoers whitelist generated from policy.toml and checked with visudo -cf; installed as a file of the prefix (root, 440) and linked from sudoers.d (sudo reads the file the link points at: NOT VERIFIED on a real host)"
    plan_add install -m 440 -o root -g "$ROOT_GRP" "$sf" "$PFX/share/sudoers/finndaemon-sysop"
    [ "$DEFER_LINKS" = 1 ] || plan_add ln -sfn "$SRV_LINK/share/sudoers/finndaemon-sysop" "$SUDOERS_DIR/finndaemon-sysop"
  fi
  plan_add install -m 644 -o root -g "$ROOT_GRP" "$INFRA_DIR/share/VERSION" "$PFX/share/VERSION"
  for c in finndaemon findaemon finndaemon-server; do plan_add install -m 755 -o root -g "$ROOT_GRP" "$INFRA_DIR/bin/$c" "$PFX/bin/$c"; done   # mode A: the Server script
  for c in backup.sh restore.sh verify.sh tokencheck.sh sqlite_backup.py pgrun.py mkdsn.py layout.sh pgdemand.sh; do plan_add install -m 755 -o root -g "$ROOT_GRP" "$DEPLOY_DIR/$c" "$LIBDIR/$c"; done
  if [ "$SKIP_PR" -eq 0 ]; then
    { printf '#!/bin/sh\n# the Predictor resolves its home as $FINNDAEMON_HOME/predictor\nFINNDAEMON_HOME="${FINNDAEMON_HOME:-'; printf '%q' "$SRV_LINK/var"; printf '}" exec '; printf '%q' "$SRV_LINK/lib/Predictor/.venv/bin/predictor"; printf ' "$@"\n'; } > "$WORK/predictor.launcher"
    plan_add install -m 755 -o root -g "$ROOT_GRP" "$WORK/predictor.launcher" "$PFX/bin/predictor"
  fi
  # the symlink: made when absent or already ours; an install beside an older one never flips it (./setup.sh upgrade does)
  local cur=""; [ -L "$SRV_LINK" ] && cur="$(readlink "$SRV_LINK")"
  if [ -z "$cur" ] || [ "$cur" = "$PFX" ]; then plan_add ln -sfn "$PFX" "$SRV_LINK"
  else note "$SRV_LINK points at $cur: it is NOT flipped by an install; copy the state and flip it with ./setup.sh upgrade --mode A (rollback flips it back)"; fi
  sudoize_plan
  plan_run "prefix, users and folders"
}
modes_proxy_marker() {   # mode A: the empty marker etc/proxy.installed, written only AFTER setup_proxy succeeded (a failed Proxy install leaves none); the Predictor's doctor reads it
  [ "$IMODE" = A ] || return 0
  [ "$SKIP_PX" -eq 0 ] || return 0
  plan_reset
  plan_add install -m 644 -o root -g "$SVC_USER" /dev/null "$PFX/etc/proxy.installed"
  sudoize_plan
  plan_run "Proxy marker"
}
modes_seal() {   # the last step of a mode A install: bin lib share are root:$ROOT_GRP and read-only to the three users
  [ "$IMODE" = A ] || return 0
  plan_reset
  # the component set-ups may have created or re-made their folders: the modes of design 4.10 are asserted again before the seal
  local c
  for c in $(modes_srv_comps) desk-intake backup sysop; do
    [ -d "$PFX/etc/secrets/$c" ] || [ "$DRY" = 1 ] || continue
    case "$c" in desk-intake) [ "$SKIP_DK" -eq 0 ] || continue ;; sysop) [ "$SKIP_S11" -eq 0 ] || continue ;; esac
    case "$c" in desk|sysop|backup) plan_add chmod 700 "$PFX/etc/secrets/$c" ;; *) plan_add chmod 710 "$PFX/etc/secrets/$c" ;; esac
  done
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
  # B: the Workstation script; C: the Server script in the Server prefix and the Workstation script in the Workstation prefix.
  # share/libexec/pgdemand.sh is what `finndaemon pg start|stop|status` (and so the two scripts) call for PostgreSQL.
  if [ "$pfx" = "$WS_PREFIX" ] && [ "${DEFER_LINKS:-0}" = 1 ]; then
    note "another version is live on $SRV_LINK: $pfx/bin/finndaemon-workstation and share/libexec are NOT replaced (the live Workstation keeps working); ./setup.sh upgrade --mode C and a re-run bring them"
    return 0
  fi
  run install -d -m 755 "$pfx/share/libexec"
  run install -m 755 "$DEPLOY_DIR/pgdemand.sh" "$pfx/share/libexec/pgdemand.sh"
  if [ "$pfx" = "$WS_PREFIX" ]; then run install -m 755 "$INFRA_DIR/bin/finndaemon-workstation" "$pfx/bin/finndaemon-workstation"
  else run install -m 755 "$INFRA_DIR/bin/finndaemon-server" "$pfx/bin/finndaemon-server"; fi
}
modes_user_layout() {   # B and C: after the summary, before any component
  [ "$IMODE" = B ] || [ "$IMODE" = C ] || return 0
  step "C. Layout of the prefix(es) (user-owned: no sudo here)"
  local specs=() c
  [ "$SKIP_AN" -ne 0 ] || specs+=("analysts:$AN_HOME")
  specs+=("eventhub-local:$LH_HOME")
  [ "$SKIP_RG" -ne 0 ] || specs+=("registrar:$RG_HOME")
  modes_user_part "$WS_PREFIX" "${specs[@]}"
  if [ "$IMODE" = C ]; then
    specs=(); for c in $(modes_srv_comps); do specs+=("$c:$FD_HOME/$c"); done
    modes_user_part "$SRV_PREFIX" ${specs[@]+"${specs[@]}"}
    run install -d -m 700 "$SRV_PREFIX/etc/secrets/backup"   # the owner's offbox.cmd (600) goes here; never created by this installer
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
  if [ -z "$files" ]; then note "no unit to link"; modes_ws_jobs; return 0; fi
  local lpfx="$pfx"; [ "$IMODE" = C ] && lpfx="$SRV_LINK"   # the link names the symlink, so an upgrade that flips it switches the units
  run install -d -m 755 "$pfx/share/systemd-user"
  for f in $files; do run install -m 644 "$WORK/units-user/$f" "$pfx/share/systemd-user/$f"; done
  if [ "$DEFER_LINKS" = 1 ]; then note "$SRV_LINK points at an older prefix: the units are kept in $pfx/share/systemd-user and linked by ./setup.sh upgrade --mode C"
  else
    for f in $files; do run systemctl --user link "$lpfx/share/systemd-user/$f"; done
    run systemctl --user daemon-reload
  fi
  note "linked, not enabled or started: nothing runs until you enable it (systemctl --user enable --now NAME). To survive logout run, yourself:  loginctl enable-linger $(id -un)   (WSL2: needs systemd enabled; NOT VERIFIED)"
  modes_ws_jobs
}
modes_unit_arg() {   # modes_unit_arg VALUE exec|env: a path as one systemd word. A newline would add a directive: refused. Plain paths stay as they are; others are quoted and \ " % escaped ($ too in ExecStart)
  case "$1" in *"
"*) die "a value that goes into a unit file contains a newline: refused" ;; esac
  if printf '%s' "$1" | grep -qE '^[A-Za-z0-9_./:@+,=-]+$'; then printf '%s' "$1"
  elif [ "$2" = exec ]; then printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/%/%%/g' -e 's/\$/$$/g')"
  else printf '"%s"' "$(printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/%/%%/g')"; fi
}
modes_ws_jobs() {   # --calendar NAME=EXPR (Linux and WSL2, modes B and C): a user service and timer per Workstation job the owner gave a calendar for; no default exists
  [ -n "${WS_CALS:-}" ] || return 0
  local c n e cmd envs f files="" reg fin lib q
  step "E2. Workstation job timers (systemd --user, in $WS_PREFIX/share/systemd-user; only the calendars you gave)"
  if [ "${DEFER_LINKS:-0}" = 1 ]; then
    note "another version is live on $SRV_LINK: the Workstation job timers are NOT installed now (nothing is overwritten, linked or enabled in the live Workstation prefix); pass the same --calendar flags again after ./setup.sh upgrade --mode C"
    return 0
  fi
  for q in "$FEEDERS_DIR" "$RG_HOME" "${FINN_HOME:-}"; do case "$q" in *"
"*) die "a path that goes into a unit file contains a newline: refused (it would add a directive)" ;; esac; done
  lib="$FEEDERS_DIR"; [ "$IMODE" != C ] || lib="$(modes_swap_prefix "$FEEDERS_DIR")"   # mode C: through the symlink, so an upgrade flip switches the code
  reg="$(modes_unit_arg "$lib/Registrar/.venv/bin/registrar" exec)"; fin="$(modes_unit_arg "$lib/Analysts/.venv/bin/finn" exec)"
  mkdir -p "$WORK/units-ws"
  while IFS= read -r c; do
    [ -n "$c" ] || continue
    n="${c%%=*}"; e="${c#*=}"
    case "$n" in
      personal-label|personal-track)
        if [ "${SKIP_RG:-0}" = 1 ]; then note "$n skipped: the Registrar is not installed here (it needs PostgreSQL and its roles; see the notes above)"; continue; fi
        q="$(modes_unit_arg "REGISTRAR_HOME=$RG_HOME" env)"; envs="Environment=$q"; cmd="$reg ${n#personal-}" ;;
      submissions-poll)
        if [ "${SKIP_AN:-0}" = 1 ]; then note "$n skipped: the Analysts (finn) are not installed here"; continue; fi
        cmd="$fin submissions poll"; envs="Environment=FINN_AGENT_ROLE=scheduler"
        if [ -n "${FINN_HOME:-}" ]; then q="$(modes_unit_arg "FINN_HOME=$FINN_HOME" env)"; envs="$envs
Environment=$q"; fi ;;
    esac
    printf '[Unit]\nDescription=FinnancialDaemon Workstation job %s\n\n[Service]\nType=oneshot\n%s\nEnvironment=PYTHONDONTWRITEBYTECODE=1\nExecStart=%s\n' "$n" "$envs" "$cmd" > "$WORK/units-ws/finndaemon-$n.service"
    printf '[Unit]\nDescription=FinnancialDaemon Workstation job %s schedule (set by you)\n\n[Timer]\nOnCalendar=%s\nPersistent=false\n\n[Install]\nWantedBy=timers.target\n' "$n" "$e" > "$WORK/units-ws/finndaemon-$n.timer"
    files="$files finndaemon-$n.service finndaemon-$n.timer"
  done <<EOCAL
$WS_CALS
EOCAL
  [ -n "$files" ] || { note "no Workstation job timer was installed"; return 0; }
  run install -d -m 755 "$WS_PREFIX/share/systemd-user"
  for f in $files; do run install -m 644 "$WORK/units-ws/$f" "$WS_PREFIX/share/systemd-user/$f"; done
  for f in $files; do run systemctl --user link "$WS_PREFIX/share/systemd-user/$f"; done
  run systemctl --user daemon-reload
  for f in $files; do case "$f" in *.timer) run systemctl --user enable --now "$f" ;; esac; done
  note "each timer carries exactly the calendar you gave; the job runs the project's own command (registrar label, registrar track, finn submissions poll) and nothing else"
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
    python3 "$DEPLOY_DIR/launchd.py" render --unit "$WORK/plists/$u.service" --label "$lbl" --code-dir "$UNIT_CODE" --home "$UNIT_HOME" --secrets-dir "$UNIT_SECRETS" --log-dir "$UNIT_HOME/log" --user "$user" --out "$WORK/plists/$lbl.plist" || die "could not render the plist of $u"
    jobs="$jobs $lbl"
  done
  for j in "backup|$BACKUP_CAL" "screener-run|$SC_RUN_CAL" "screener-grade|$SC_GRADE_CAL" "screener-drop|$SC_DROP_CAL" "registrar-hub-ingest|$HB_ING_CAL" "registrar-hub-track|$HB_TRK_CAL" "desk-run|$DK_RUN_CAL"; do
    u="${j%%|*}"; cal="${j#*|}"; [ -n "$cal" ] || continue
    case "$u" in screener-*) [ "$SKIP_SC" -eq 0 ] || continue ;; registrar-hub-*) [ "$SKIP_HB" -eq 0 ] || continue ;; desk-run) [ "$SKIP_DK" -eq 0 ] || continue ;; backup) [ -n "$BACKUP_DIR" ] || continue ;; esac
    lbl="com.finndaemon.$u"; user="$SVC_USER"; LOGARG=(--log-dir "$UNIT_HOME/log"); [ "$u" = desk-run ] && { user="$DESK_USER"; LOGARG=(); }
    render_unit "$DEPLOY_DIR/systemd/finndaemon-$u.service" "$WORK/plists/$u.service"; render_unit "$DEPLOY_DIR/systemd/finndaemon-$u.timer" "$WORK/plists/$u.timer"
    python3 "$DEPLOY_DIR/launchd.py" render --unit "$WORK/plists/$u.service" --timer "$WORK/plists/$u.timer" --calendar "$cal" --label "$lbl" --code-dir "$UNIT_CODE" --home "$UNIT_HOME" --secrets-dir "$UNIT_SECRETS" ${LOGARG[@]+"${LOGARG[@]}"} --user "$user" --out "$WORK/plists/$lbl.plist" || die "could not render the plist of job $u"
    jobs="$jobs $lbl"
  done
  for lbl in $jobs; do plan_add install -m 644 -o root -g wheel "$WORK/plists/$lbl.plist" "$PFX/share/launchd/$lbl.plist"; done
  [ "$DEFER_LINKS" = 1 ] || for lbl in $jobs; do plan_add ln -sfn "$SRV_LINK/share/launchd/$lbl.plist" "$LAUNCHD_DIR/$lbl.plist"; done
  if [ "$DEFER_LINKS" = 1 ]; then note "$SRV_LINK points at an older prefix: the plists are kept in $PFX/share/launchd and linked and loaded by ./setup.sh upgrade --mode A"
  else
    for lbl in $jobs; do plan_add sh -c 'launchctl bootout system "$0" 2>/dev/null; launchctl bootstrap system "$0"' "$LAUNCHD_DIR/$lbl.plist"; done   # bootout first: a re-run must not fail on a loaded job
  fi
  sudoize_plan
  plan_run "launchd daemons"
  note "launchd and sysadminctl were never run on a real Mac by this installer: read the plan, test on a spare account first"
}

# ---------------------------------------------------------------------------------------------------------------
# upgrade and rollback
modes_svc() {   # modes_svc stop|start PREFIX: the services of the Server part, by the mechanism of this machine (sudo only where the mechanism needs it)
  local act="$1" pfx="$2" f b
  if [ "$MAC_A" = 1 ]; then
    for f in "$pfx"/share/launchd/*.plist; do [ -e "$f" ] || continue; b="$(basename "$f")"
      if [ "$act" = stop ]; then plan_add sh -c 'launchctl bootout system "$0" 2>/dev/null; true' "$LAUNCHD_DIR/$b"
      else plan_add sh -c 'launchctl bootout system "$0" 2>/dev/null; launchctl bootstrap system "$0"' "$LAUNCHD_DIR/$b"; fi
    done
  elif [ "$IMODE" = C ]; then
    case "$OS" in macos) note "mode C on macOS: stop and start the services with the finndaemon supervisor (bin/finndaemon $act all); nothing is automated here" ;;
      *) for f in "$pfx"/share/systemd-user/*.service; do [ -e "$f" ] || continue; plan_add command systemctl --user "$act" "$(basename "$f")"; done ;; esac
  else plan_add systemctl "$act" finndaemon.target; fi
}
modes_relink() {   # modes_relink PREFIX: after the flip, register the units (or plists, sudoers) of PREFIX and drop links whose target is gone
  local pfx="$1" f b
  if [ "$MAC_A" = 1 ]; then
    for f in "$pfx"/share/launchd/*.plist; do [ -e "$f" ] || continue; b="$(basename "$f")"; plan_add ln -sfn "$SRV_LINK/share/launchd/$b" "$LAUNCHD_DIR/$b"; done
  elif [ "$IMODE" = C ]; then
    case "$OS" in macos) ;; *) for f in "$pfx"/share/systemd-user/*.service; do [ -e "$f" ] || continue; plan_add command systemctl --user link "$SRV_LINK/share/systemd-user/$(basename "$f")"; done; plan_add command systemctl --user daemon-reload ;; esac
  else
    plan_add sh -c '# remove dangling finndaemon unit links (a unit the other version does not have)
for f in "$0"/finndaemon*; do if [ -L "$f" ] && [ ! -e "$f" ]; then rm -f "$f"; fi; done' "$UNIT_DIR"
    for f in "$pfx"/share/systemd/*; do [ -e "$f" ] || continue; plan_add systemctl link "$SRV_LINK/share/systemd/$(basename "$f")"; done
    [ ! -e "$pfx/share/sudoers/finndaemon-sysop" ] || plan_add ln -sfn "$SRV_LINK/share/sudoers/finndaemon-sysop" "$SUDOERS_DIR/finndaemon-sysop"
    plan_add systemctl daemon-reload
  fi
}
modes_upgrade() {
  step "Upgrade ($IMODE)"
  local did=0
  if [ "$IMODE" = A ] || [ "$IMODE" = C ]; then
    local old=""; [ -L "$SRV_LINK" ] && old="$(readlink "$SRV_LINK")"
    [ -n "$old" ] || die "$SRV_LINK does not exist: nothing to upgrade (install first: ./setup.sh --mode $IMODE)"
    [ "$old" != "$SRV_PREFIX" ] || die "$SRV_PREFIX is already the active prefix: nothing to upgrade"
    [ -d "$SRV_PREFIX" ] || die "the new prefix $SRV_PREFIX is not installed: install it beside the old one first (./setup.sh --mode $IMODE; it does not flip the symlink), then run upgrade"
    PFX="$SRV_PREFIX"; plan_reset
    printf '%s\n' "$old" > "$WORK/previous"
    local U=""; [ "$IMODE" = C ] && U=command   # mode C: the prefix is the user's, only the symlink flip needs sudo
    modes_svc stop "$old"
    plan_add $U cp -a "$old/etc/." "$SRV_PREFIX/etc/"
    plan_add $U rm -f "$SRV_PREFIX/etc/proxy.installed"   # cp -a carried the OLD marker: recomputed below from whether the new prefix includes the Proxy
    if [ "$SKIP_PX" -eq 0 ] || [ -d "$SRV_PREFIX/lib/Proxy" ]; then
      if [ "$IMODE" = A ]; then plan_add install -m 644 -o root -g "$SVC_USER" /dev/null "$SRV_PREFIX/etc/proxy.installed"; else plan_add command install -m 644 /dev/null "$SRV_PREFIX/etc/proxy.installed"; fi
    fi
    plan_add $U cp -a "$old/var/." "$SRV_PREFIX/var/"
    if [ "$IMODE" = A ]; then   # cp -a brings the old folders' modes: the ones of design 4.10 are asserted again
      plan_add install -d -m 751 -o root -g "$SVC_USER" "$SRV_PREFIX/etc"
      plan_add install -d -m 710 -o root -g "$SVC_USER" "$SRV_PREFIX/etc/secrets"
      plan_add install -m 644 -o root -g "$ROOT_GRP" "$WORK/previous" "$SRV_PREFIX/share/PREVIOUS"
    else plan_add command install -m 644 "$WORK/previous" "$SRV_PREFIX/share/PREVIOUS"; fi
    plan_add ln -sfn "$SRV_PREFIX" "$SRV_LINK"
    modes_relink "$SRV_PREFIX"
    modes_svc start "$SRV_PREFIX"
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
  case "$prev" in /*) ;; *) die "the recorded previous prefix $prev is not an absolute path: nothing was changed" ;; esac
  [ "$prev" != "$cur" ] || die "the previous prefix is the active one: nothing was changed"
  [ -d "$prev" ] || die "the previous prefix $prev no longer exists: nothing was changed"
  plan_reset
  modes_svc stop "$cur"
  plan_add ln -sfn "$prev" "$SRV_LINK"
  modes_relink "$prev"
  modes_svc start "$prev"
  sudoize_plan
  say "   the symlink goes back to $prev; the databases are not touched: schema changes are additive, so a rollback does not undo them"
  plan_run "rollback"
}
