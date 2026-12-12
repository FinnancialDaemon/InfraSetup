#!/usr/bin/env bash
# Smoke test of a macOS mode C install, for the OWNER to run after `finndaemon start`. Read-only: it only sends requests WITHOUT any token, so
# everything it expects is a refusal; it creates, changes and deletes nothing, and never reads a token or a connection string.
#   deploy/smoke_macos.sh --prefix /opt/FinnDaemon [--ws-prefix ~/FinnDaemon]
# Per installed daemon:
#   health      GET /v1/health answers 200 with status ready (public)
#   no-token    GET <a documented read route> without a token answers 401 (Desk intake: POST /v1/submissions without a token answers 401)
#   no-write    PUT, PATCH and DELETE on that route never answer 2xx; for the read-only APIs (Registrar-Hub, Predictor) POST does not either
#   loopback    the listener is bound to 127.0.0.1 (or ::1) only: never * or 0.0.0.0
# A service that is not installed is SKIP; one that is installed but down is FAIL. Exit 1 on any FAIL. Ports as bin/finndaemon (EVENTS_PORT ...).
# Bash 3.2 compatible.
set -u
SRV=""; WS="$HOME/FinnDaemon"
while [ $# -gt 0 ]; do
  case "$1" in --prefix) SRV="${2:-}"; shift ;; --ws-prefix) WS="${2:-}"; shift ;; -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;; *) echo "smoke_macos: unknown argument: $1" >&2; exit 2 ;; esac
  shift
done
[ -n "$SRV" ] && [ -d "$SRV" ] || { echo "smoke_macos: --prefix PREFIX (the Server prefix, e.g. /opt/FinnDaemon) is needed" >&2; exit 2; }
EVENTS_PORT="${EVENTS_PORT:-8704}"; DATA_PORT="${DATA_PORT:-8703}"; NEWS_PORT="${NEWS_PORT:-8701}"; SCREENER_PORT="${SCREENER_PORT:-8705}"
HUB_PORT="${HUB_PORT:-8707}"; DESK_PORT="${DESK_PORT:-8706}"; PREDICTOR_PORT="${PREDICTOR_PORT:-8708}"; LOCAL_HUB_PORT="${LOCAL_HUB_PORT:-8714}"
P=0; F=0; S=0
row() { printf '%-5s %-26s %s\n' "$1" "$2" "$3"; case "$1" in PASS) P=$((P + 1)) ;; FAIL) F=$((F + 1)) ;; SKIP) S=$((S + 1)) ;; esac; }
code() {   # code METHOD URL: the HTTP status, no token, no body secrets
  curl -s -o /dev/null -m 5 -w '%{http_code}' -X "$1" ${3:+-H 'Content-Type: application/json' --data "$3"} "$2" 2>/dev/null
}
installed() {   # installed EXE HOME
  [ -x "$1" ] && [ -d "$2" ]
}
probe() {   # probe NAME PORT EXE HOME ROUTE METHOD READONLY
  local n="$1" p="$2" exe="$3" home="$4" route="$5" m="$6" ro="$7" c w bad="" bind u="http://127.0.0.1:$2"
  if ! installed "$exe" "$home"; then row SKIP "$n" "not installed"; return; fi
  if [ "$(curl -s -m 5 "$u/v1/health" 2>/dev/null | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin); w=d.get("status","")
    if (sys.argv[1] == "registrar-hub" and w == "analysis_not_advice" and d.get("healthy") is True) or (sys.argv[1] == "desk" and w == "ok"): w = "ready"
    print(w)
except Exception: print("")' "$n")" = ready ]; then row PASS "$n health" "ready on $p"
  elif [ "$n" = screener ] && curl -s -m 5 "$u/v1/health" 2>/dev/null | grep -Eq '"status": *"no_active_profile"'; then row WARN "$n health" "up on $p, no active profile yet (no ideas until one is activated)"
  else row FAIL "$n health" "not ready on port $p (bin/finndaemon start $n; bin/finndaemon logs $n)"; return; fi
  c="$(code "$m" "$u$route" '{}')"
  if [ "$c" = 401 ]; then row PASS "$n no-token" "$m $route -> 401"; else row FAIL "$n no-token" "$m $route answered ${c:-none}, expected 401"; fi
  for w in PUT PATCH DELETE; do c="$(code "$w" "$u$route" '{}')"; case "$c" in 2*) bad="$bad $w:$c" ;; esac; done
  if [ "$ro" = 1 ]; then c="$(code POST "$u$route" '{}')"; case "$c" in 2*) bad="$bad POST:$c" ;; esac; fi
  if [ -z "$bad" ]; then row PASS "$n no-write" "no write method answered 2xx without a token"; else row FAIL "$n no-write" "answered 2xx without a token:$bad"; fi
  if command -v lsof >/dev/null 2>&1; then
    bind="$(lsof -nP -iTCP:"$p" -sTCP:LISTEN 2>/dev/null | awk 'NR > 1 { print $9 }' | sort -u | tr '\n' ' ')"
    case "$bind" in
      "") row FAIL "$n loopback" "no listener found on $p" ;;
      *"*:"*|*0.0.0.0*) row FAIL "$n loopback" "bound beyond loopback: $bind" ;;
      *) badb=""; for b in $bind; do case "$b" in 127.0.0.1:*|"[::1]:"*|localhost:*) ;; *) badb="$badb $b" ;; esac; done
         if [ -z "$badb" ]; then row PASS "$n loopback" "$bind"; else row FAIL "$n loopback" "not loopback only:$badb"; fi ;;
    esac
  else row FAIL "$n loopback" "lsof not found: cannot check"; fi
}
L="$SRV/lib"; H="$SRV/var"
echo "smoke test (token-less requests only)"; printf '%-5s %-26s %s\n' result item detail
probe events "$EVENTS_PORT" "$L/EventHub/.venv/bin/eventhub" "$H/eventhub" /v1/events GET 0
probe events-local "$LOCAL_HUB_PORT" "$L/EventHub/.venv/bin/eventhub" "$WS/var/eventhub-local" /v1/events GET 0
probe data "$DATA_PORT" "$L/DataFeeder/.venv/bin/datafeeder" "$H/datafeeder" /v1/symbols GET 0
probe news "$NEWS_PORT" "$L/NewsFeeder/.venv/bin/newsfeeder" "$H/newsfeeder" /v1/counts GET 0
probe screener "$SCREENER_PORT" "$L/Screener/.venv/bin/screener" "$H/screener" /v1/ideas GET 0
probe registrar-hub "$HUB_PORT" "$L/Registrar/.venv/bin/registrar" "$H/registrar-hub" /v1/theses GET 1
probe predictor "$PREDICTOR_PORT" "$L/Predictor/.venv/bin/predictor" "$H/predictor" /v1/scores GET 1
probe desk "$DESK_PORT" "$L/Desk/.venv/bin/desk" "$H/desk" /v1/submissions POST 0
echo "result: $P PASS, $F FAIL, $S SKIP"
[ "$F" -eq 0 ]
