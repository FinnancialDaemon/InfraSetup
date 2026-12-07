#!/usr/bin/env bash
# Token expiry check. Tokens last 30 days by default (90 at most) and a stale one silently stops the waker, an MCP tool or a feeder
# sink. This lists every token (each service's own `tokens list`) that expires within N days or is already expired, and exits 1
# when there is one, so a timer shows it as a failed unit in journald. Never prints a secret (`tokens list` shows ids and dates only).
#
#   deploy/tokencheck.sh --within-days N [--home DIR] [--code-dir DIR]     (N is yours: no default)
set -u
# compat (D43): the pre-2.1 variable names are read for one release; FINNDAEMON_* wins when both are set
for _v in HOME CODE_DIR USER BACKUP_DIR BACKUP_ROOT OFFBOX_CMD_FILE; do eval "[ -n \"\${FINNDAEMON_$_v:-}\" ] || [ -z \"\${FINDAEMON_$_v:-}\" ] || export FINNDAEMON_$_v=\"\$FINDAEMON_$_v\""; done   # compat
WITHIN=""; HOME_DIR="${FINNDAEMON_HOME:-/opt/FinnDaemon/var}"; CODE="/opt/FinnDaemon/lib"; PY="${PYTHON:-python3}"
while [ $# -gt 0 ]; do
  case "$1" in
    --within-days) WITHIN="${2:-}"; shift ;;
    --home) HOME_DIR="$2"; shift ;;
    --code-dir) CODE="$2"; shift ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "tokencheck: unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done
case "$WITHIN" in ''|*[!0-9]*) echo "tokencheck: --within-days N is required (a whole number; there is no default)" >&2; exit 2 ;; esac
bad=0; seen=0
for e in DataFeeder:datafeeder:datafeeder NewsFeeder:newsfeeder:newsfeeder EventHub:eventhub:eventhub Analysts:analysts:analysts; do
  dir="${e%%:*}"; rest="${e#*:}"; bin="${rest%%:*}"; sub="${rest##*:}"
  exe="$CODE/$dir/.venv/bin/$bin"
  [ -x "$exe" ] || continue
  [ -d "$HOME_DIR/$sub" ] || continue
  # the Analysts CLI has no tokens of its own: its tokens belong to the three services
  [ "$bin" = analysts ] && continue
  seen=$((seen + 1))
  out="$("$exe" --home "$HOME_DIR/$sub" tokens list 2>&1)" || { echo "tokencheck: ERROR: cannot list $bin tokens" >&2; bad=1; continue; }
  while IFS= read -r line; do
    case "$line" in *expires=*) ;; *) continue ;; esac
    r="$(printf '%s\n' "$line" | "$PY" -c '
import sys, re, datetime
w = int(sys.argv[1]); l = sys.stdin.read()
m = re.search(r"expires=(\d{4}-\d{2}-\d{2})", l)
f = l.split()
name, status = f[0], (f[2] if len(f) > 2 else "")
if status.startswith("revoked") or not m:
    sys.exit(0)
d = (datetime.date.fromisoformat(m.group(1)) - datetime.datetime.now(datetime.timezone.utc).date()).days
if d <= w:
    print("%s expires %s (%s)" % (name, m.group(1), "EXPIRED" if d < 0 else "in %d days" % d))
' "$WITHIN")"
    if [ -n "$r" ]; then echo "tokencheck: $bin token $r"; bad=1; fi
  done <<EOT
$out
EOT
done
[ "$seen" -gt 0 ] || { echo "tokencheck: ERROR: no service found under $CODE / $HOME_DIR" >&2; exit 1; }
if [ "$bad" -eq 0 ]; then echo "tokencheck: ok, no token expires within $WITHIN days"; exit 0; fi
echo "tokencheck: rotate them (docs/deploy_ubuntu.md, 'Token rotation')" >&2
exit 1
