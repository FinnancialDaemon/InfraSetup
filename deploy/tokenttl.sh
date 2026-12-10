#!/usr/bin/env bash
# The lifetime of every token the installer creates (--token-ttl D). REQUIRED when a selected component creates tokens: NO default.
#   tokenttl.sh validate D    exit 0 when D is a whole number of days written Nd (30d, 7d), from 1d to 90d (the services' own maximum), else a message
#                             naming the flag and exit 2. It is passed as `--ttl D` to every `tokens create` the installer runs. Bash 3.2 compatible.
set -u
die() { echo "--token-ttl: $*" >&2; exit 2; }
cmd="${1:-}"; [ $# -eq 0 ] || shift
case "$cmd" in
  validate)
    v="${1:-}"
    case "$v" in [1-9]*d|[1-9]d) ;; *) die "takes a number of days written Nd, 1d to 90d (e.g. 30d); got '$v'. There is no default" ;; esac
    n="${v%d}"
    case "$n" in ''|*[!0-9]*) die "takes a number of days written Nd, 1d to 90d (e.g. 30d); got '$v'. There is no default" ;; esac
    [ "$n" -le 90 ] || die "the services accept at most 90d; got '$v'" ;;
  *) echo "usage: tokenttl.sh validate D" >&2; exit 2 ;;
esac
