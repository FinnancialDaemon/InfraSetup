#!/usr/bin/env bash
# modelmenu.sh: SOURCED by deploy/deskhosts.sh (the Desk's hosts, macOS mode C) and deploy/askmodels.sh (the Analysts' launchers, Linux/WSL).
# A numbered model menu for one agent program: what `agy models` / `opencode models` print, share/desk-models.claude for claude (no command lists
# them), nothing for any other program (the model id is typed). The last entry is always "other: type a model id"; nothing is preselected; Enter skips.
# The caller defines say, ask (sets REPLY) and skip (uses ROLE) before sourcing. Bash 3.2 compatible.
CATALOG="${DESKHOSTS_CLAUDE_MODELS:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../share/desk-models.claude}"
listcmd() {   # listcmd PROGRAM ARGS...: its stdout, at most 25 seconds, no input; nothing (and no error) when it fails
  python3 -I -c 'import subprocess,sys
try:
    r = subprocess.run(sys.argv[1:], stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=25)
    sys.stdout.write(r.stdout if r.returncode == 0 else "")
except Exception:
    pass' "$@"
}
models_for() {   # models_for PROGRAM: lines `id|vendor|label` (vendor empty when the list does not say)
  case "$1" in
    claude) [ -r "$CATALOG" ] && grep -v '^[[:space:]]*#' "$CATALOG" | grep '|' ;;
    agy) listcmd agy models | awk -F'\t' 'NF >= 2 && $1 != "" { v = ""; if ($1 ~ /^claude-/) v = "anthropic"; else if ($1 ~ /^gemini-/) v = "google"; print $1 "|" v "|" $2 }' ;;
    opencode) listcmd opencode models | awk '/^[A-Za-z0-9._-]+\/[^ \t]+$/ { print $1 "||" }' ;;
  esac
}
pick_model() {   # pick_model PROGRAM PEER PEER_VENDOR: sets MODEL and VENDOR (VENDOR empty = ask); returns 1 when the role is skipped
  local prog="$1" peer="$2" peerv="${3:-}" list n i=0 id v lab mark ids=() vens=()
  MODEL=""; VENDOR=""
  list="$(models_for "$prog")"
  if [ -n "$list" ]; then
    say "models of $prog (nothing is preselected; Enter skips this role):"
    while IFS='|' read -r id v lab; do
      [ -n "$id" ] || continue; i=$((i + 1)); ids[$i]="$id"; vens[$i]="$v"; mark=""
      [ -z "$v" ] || [ -z "$peerv" ] || [ "$v" != "$peerv" ] || mark="  (not allowed: same vendor as the $peer)"
      say "$i) $id${lab:+  $lab}${v:+  [$v]}$mark"
    done <<EOF_LIST
$list
EOF_LIST
    say "$((i + 1))) other: type a model id"
    ask "$ROLE: which model (number)?"; n="$REPLY"
    if [ "$n" = "$((i + 1))" ]; then ask "$ROLE: model id:"; MODEL="$REPLY"
    elif [ -n "$n" ] && [ "$n" -ge 1 ] 2>/dev/null && [ "$n" -le "$i" ] 2>/dev/null; then MODEL="${ids[$n]}"; VENDOR="${vens[$n]}"
    fi
  else
    say "no model list from $prog (its list command is missing, failed or is empty): type the model id"
    ask "$ROLE: model id:"; MODEL="$REPLY"
  fi
  [ -n "$MODEL" ] || { skip "no model chosen"; return 1; }
  return 0
}
