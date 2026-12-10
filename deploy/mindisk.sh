#!/usr/bin/env bash
# The optional minimum of free disk space (--min-disk-gb N on `finndaemon doctor` and on setup.sh). There is NO default: unset means "report only".
#   mindisk.sh validate N                          exit 0 when N is a positive whole number of GB (1, 2, 40 ...), else a message naming the flag and exit 2
#   mindisk.sh rows N LABEL=PATH [LABEL=PATH ...]   one row per path: PASS when the free space where PATH is (or will be: the nearest existing parent) is at
#                                                  least N GB, WARN when it is below. Never FAIL: a low disk is the owner's call, not an error of this tool.
# GB means 1024^3 bytes (the figure `df` shows with -h). Read-only. Bash 3.2 compatible.
set -u
die() { echo "--min-disk-gb: $*" >&2; exit 2; }
valid() { case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac; return 0; }
cmd="${1:-}"; [ $# -eq 0 ] || shift
case "$cmd" in
  validate)
    valid "${1:-}" || die "takes a positive whole number of GB (got '${1:-}'); it has no default, leave the flag out to only report the free space" ;;
  rows)
    n="${1:-}"; shift 2>/dev/null
    valid "$n" || die "takes a positive whole number of GB (got '$n')"
    for spec in "$@"; do
      label="${spec%%=*}"; path="${spec#*=}"
      while [ ! -e "$path" ] && [ "$path" != / ] && [ -n "$path" ]; do path="$(dirname "$path")"; done
      fk="$(df -Pk "$path" 2>/dev/null | awk 'NR == 2 { print $4 }')"
      case "$fk" in ''|*[!0-9]*) printf '%-5s %-16s %s\n' WARN "min-disk-$label" "could not read the free space where $path is"; continue ;; esac
      free=$((fk / 1024 / 1024))
      if [ "$fk" -lt $((n * 1024 * 1024)) ]; then printf '%-5s %-16s %s\n' WARN "min-disk-$label" "$free GB free where $path is, below your minimum of $n GB (--min-disk-gb $n; a warning only)"
      else printf '%-5s %-16s %s\n' PASS "min-disk-$label" "$free GB free where $path is (your minimum: $n GB)"; fi
    done ;;
  *) die "usage: mindisk.sh validate N | rows N LABEL=PATH ..." ;;
esac
