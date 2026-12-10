#!/usr/bin/env bash
# Layout and permission check of a prefix (design.md 4.10). Read-only. Used by verify.sh and by the tests.
#   layout.sh check --prefix DIR --kind server|user [--no-owner]
#     server (mode A): etc 751, etc/secrets 710, etc/secrets/<component> 710 (desk 700, sysop 700, backup 700, desk-intake 710), every folder below them the same
#       mode as its component, files 600 and owned like their folder, no symlink inside etc/secrets; var 751; bin lib share sealed (root-owned, not group/world writable)
#     user (modes B and C Workstation part, and the user-owned Server part of C): etc/secrets and every folder in it 700, files 600
#   Required folders that are missing are a FAIL. --no-owner skips the owner/group comparison (the tests cannot be root).
# Bash 3.2 compatible.
set -u
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
owner_of() { stat -c '%U:%G' "$1" 2>/dev/null || stat -f '%Su:%Sg' "$1"; }
FAILED=0
bad() { echo "FAIL  $*"; FAILED=1; }
need_dir() { [ -d "$1" ] || bad "$1 is missing"; }
want_mode() { local m; [ -e "$1" ] || return 0; m="$(mode_of "$1")"; [ "$m" = "$2" ] || bad "$1 is mode $m, expected $2"; }
want_owner() {   # want_owner PATH OWNER:GROUP; root:root also accepts root:wheel (macOS)
  [ "$NOOWN" = 1 ] && return 0; [ -e "$1" ] || return 0; local o; o="$(owner_of "$1")"
  [ "$o" = "$2" ] && return 0
  [ "$2" = root:root ] && [ "$o" = root:wheel ] && return 0
  bad "$1 is owned by $o, expected $2"
}
secret_dir_check() {   # secret_dir_check DIR MODE OWNER:GROUP: the folder, everything below it
  local d="$1" m="$2" o="$3" x
  want_mode "$d" "$m"; want_owner "$d" "$o"
  while IFS= read -r x; do
    if [ -L "$x" ]; then bad "$x is a symlink inside etc/secrets"
    elif [ -d "$x" ]; then want_mode "$x" "$m"; want_owner "$x" "$o"
    else want_mode "$x" 600; want_owner "$x" "$o"; fi
  done < <(find "$d" -mindepth 1 2>/dev/null)
}
layout_check() {
  local p="$1" kind="$2" d c m o
  [ -d "$p" ] || { bad "$p is not a directory"; return; }
  for d in etc etc/secrets var; do need_dir "$p/$d"; done
  if [ "$kind" = server ]; then
    for d in bin lib share; do need_dir "$p/$d"; done
    want_mode "$p/etc" 751; want_owner "$p/etc" root:finndaemon
    want_mode "$p/etc/secrets" 710; want_owner "$p/etc/secrets" root:finndaemon
    want_mode "$p/var" 751; want_owner "$p/var" finndaemon:finndaemon
    for d in "$p"/etc/secrets/*/; do
      [ -d "$d" ] || continue; d="${d%/}"; c="$(basename "$d")"
      case "$c" in
        desk) m=700; o=finndaemon-desk:finndaemon-desk ;;
        sysop) m=700; o=finndaemon-sysop:finndaemon-sysop ;;
        backup) m=700; o=finndaemon:finndaemon ;;   # the owner's offbox.cmd (600); the installer makes the folder, never the file
        *) m=710; o=finndaemon:finndaemon ;;
      esac
      secret_dir_check "$d" "$m" "$o"
    done
    for d in bin lib share; do
      want_owner "$p/$d" root:root
      while IFS= read -r c; do bad "$c is group or world writable inside the sealed $d"; done < <(find "$p/$d" -perm -g+w -o -perm -o+w 2>/dev/null | grep -v -e '^$' | while IFS= read -r f; do [ -L "$f" ] || echo "$f"; done)
      if [ "$NOOWN" = 0 ]; then while IFS= read -r c; do bad "$c is not owned by root inside the sealed $d"; done < <(find "$p/$d" ! -user root 2>/dev/null); fi
    done
    want_owner "$p/var/desk" finndaemon-desk:finndaemon
    want_owner "$p/var/log/operator" finndaemon-sysop:finndaemon
  else
    want_mode "$p/etc/secrets" 700
    for d in "$p"/etc/secrets/*/; do [ -d "$d" ] || continue; secret_dir_check "${d%/}" 700 "$(owner_of "${d%/}")"; done
  fi
}
cmd="${1:-}"; shift || true
PFX=""; KIND=""; NOOWN=0
while [ $# -gt 0 ]; do case "$1" in --prefix) PFX="$2"; shift ;; --kind) KIND="$2"; shift ;; --no-owner) NOOWN=1 ;; *) echo "unknown option $1" >&2; exit 2 ;; esac; shift; done
[ "$cmd" = check ] && [ -n "$PFX" ] && { [ "$KIND" = server ] || [ "$KIND" = user ]; } || { echo "usage: layout.sh check --prefix DIR --kind server|user [--no-owner]" >&2; exit 2; }
layout_check "$PFX" "$KIND"
[ "$FAILED" = 0 ] && echo "PASS  layout of $PFX ($KIND)"
exit "$FAILED"
