#!/usr/bin/env bash
# Layout and permission check of a prefix (design.md 4.10). Read-only. Used by verify.sh and by the tests.
#   layout.sh check --prefix DIR --kind server|user [--no-owner]
#     server (mode A): etc 751, etc/secrets 710, etc/secrets/<component> 710 (desk 700, sysop 700, desk-intake 710 finndaemon), files under etc/secrets 600
#     user (modes B and C Workstation part, and the user-owned Server part of C): etc/secrets and every component folder 700, files 600
#   --no-owner skips the owner/group comparison (the tests cannot be root).
# Bash 3.2 compatible.
set -u
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
owner_of() { stat -c '%U:%G' "$1" 2>/dev/null || stat -f '%Su:%Sg' "$1"; }
FAILED=0
bad() { echo "FAIL  $*"; FAILED=1; }
want_mode() { local m; [ -e "$1" ] || return 0; m="$(mode_of "$1")"; [ "$m" = "$2" ] || bad "$1 is mode $m, expected $2"; }
want_owner() { [ "$NOOWN" = 1 ] && return 0; [ -e "$1" ] || return 0; local o; o="$(owner_of "$1")"; [ "$o" = "$2" ] || bad "$1 is owned by $o, expected $2"; }
layout_check() {
  local p="$1" kind="$2" d f c
  [ -d "$p" ] || { bad "$p is not a directory"; return; }
  if [ "$kind" = server ]; then
    want_mode "$p/etc" 751; want_owner "$p/etc" root:finndaemon
    want_mode "$p/etc/secrets" 710; want_owner "$p/etc/secrets" root:finndaemon
    for d in "$p"/etc/secrets/*/; do
      [ -d "$d" ] || continue; d="${d%/}"; c="$(basename "$d")"
      if [ "$c" = desk ]; then want_mode "$d" 700; want_owner "$d" finndaemon-desk:finndaemon-desk
      elif [ "$c" = sysop ]; then want_mode "$d" 700; want_owner "$d" finndaemon-sysop:finndaemon-sysop   # the Server Operator's own folder (approved 2026-12-07)
      elif [ "$c" = desk-intake ]; then want_mode "$d" 710; want_owner "$d" finndaemon:finndaemon   # the Desk intake's folder (approved 2026-12-07)
      else want_mode "$d" 710; want_owner "$d" finndaemon:finndaemon; fi
    done
    for d in bin lib share; do want_owner "$p/$d" root:root; done
    want_owner "$p/var" finndaemon:finndaemon
    want_owner "$p/var/desk" finndaemon-desk:finndaemon
    want_owner "$p/var/log/operator" finndaemon-sysop:finndaemon
  else
    want_mode "$p/etc/secrets" 700
    for d in "$p"/etc/secrets/*/; do [ -d "$d" ] || continue; want_mode "${d%/}" 700; done
  fi
  if [ -d "$p/etc/secrets" ]; then
    while IFS= read -r f; do want_mode "$f" 600; done < <(find "$p/etc/secrets" -type f 2>/dev/null)
  fi
}
cmd="${1:-}"; shift || true
PFX=""; KIND=""; NOOWN=0
while [ $# -gt 0 ]; do case "$1" in --prefix) PFX="$2"; shift ;; --kind) KIND="$2"; shift ;; --no-owner) NOOWN=1 ;; *) echo "unknown option $1" >&2; exit 2 ;; esac; shift; done
[ "$cmd" = check ] && [ -n "$PFX" ] && { [ "$KIND" = server ] || [ "$KIND" = user ]; } || { echo "usage: layout.sh check --prefix DIR --kind server|user [--no-owner]" >&2; exit 2; }
layout_check "$PFX" "$KIND"
[ "$FAILED" = 0 ] && echo "PASS  layout of $PFX ($KIND)"
exit "$FAILED"
