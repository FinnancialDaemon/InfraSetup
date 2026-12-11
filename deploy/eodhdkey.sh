#!/usr/bin/env bash
# eodhdkey.sh HOME [HOME...] (DataFeeder and/or NewsFeeder): ask once for the EODHD API key (hidden; Enter skips) and write <home>/secrets/eodhd.token, mode 600,
# in each home given (DataFeeder reads it for prices, NewsFeeder for mention counts). An existing file is never replaced. The key is never printed or
# put in an argument. No provider is enabled: that stays the person's step.
set -u
export LC_ALL=C
usage() { echo "usage: eodhdkey.sh HOME [HOME...]   (the DataFeeder and/or NewsFeeder home)" >&2; exit 2; }
[ $# -ge 1 ] || usage
for h in "$@"; do [ -n "$h" ] || usage; done
say() { printf '   %s\n' "$*"; }
missing=0
for h in "$@"; do
  f="$h/secrets/eodhd.token"
  if [ -e "$f" ] || [ -L "$f" ]; then say "EODHD key file $f already exists (kept)"; else missing=1; fi
done
[ "$missing" = 1 ] || exit 0
while :; do
  printf 'EODHD API key (hidden; Enter to skip): ' >&2
  k=""
  if [ -t 0 ]; then IFS= read -rs k || true; else IFS= read -r k || true; fi
  printf '\n' >&2
  if [ -z "$k" ]; then say "EODHD key skipped; later put it in <home>/secrets/eodhd.token (one line, mode 600) for: $*"; exit 0; fi
  case "$k" in *[![:graph:]]*) say "not stored: a key has no spaces or control characters" ;; *) break ;; esac
done
umask 077
rc=0
for h in "$@"; do
  f="$h/secrets/eodhd.token"
  if [ -e "$f" ] || [ -L "$f" ]; then continue; fi
  if mkdir -p "$h/secrets" && ( set -C; printf '%s\n' "$k" > "$f" ); then say "EODHD key stored in $f (mode 600)"
  else say "could not write $f" >&2; rc=1; fi
done
if [ "$rc" = 0 ]; then for h in "$@"; do case "$h" in */datafeeder) say "to fetch prices with it (your step): datafeeder --home $h domains allow eodhd.com, then datafeeder --home $h providers enable eodhd --interval SECONDS" ;; esac; done; fi
exit "$rc"
