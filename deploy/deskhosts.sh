#!/usr/bin/env bash
# deskhosts.sh DESK_BIN DESK_HOME SECRETS_DIR WORKDIR_BASE: ask how the Desk's Analyst and Counsel run, and store the answers with `desk settings set`.
#   A  api    one HTTPS endpoint per role; its key is typed hidden and written to SECRETS_DIR/<role>.token (mode 600)
#   B  agent  an agent program found on this machine (claude, agy, opencode, hermes), run with YOUR command line. After the program you pick, a
#             numbered MODEL menu: what `agy models` / `opencode models` print, or share/desk-models.claude for claude (no command lists them), always
#             ending with "other: type a model id". The vendor comes from the list when it knows it. Nothing in a menu is preselected.
# Nothing is defaulted except the empty working directory: Enter on any question skips that role and nothing of it becomes active. A role that is
# already configured is kept. The Analyst and the Counsel must have different vendors. Run it again at any time with the same four arguments.
set -u
[ $# -eq 4 ] || { echo "usage: deskhosts.sh DESK_BIN DESK_HOME SECRETS_DIR WORKDIR_BASE" >&2; exit 2; }
DESK="$1"; HOMEDIR="$2"; SECRETS="$3"; WORKBASE="$4"
SUPPORTED="claude agy opencode hermes"; UNSUPPORTED="codex muse"
. "$(cd "$(dirname "$0")" && pwd)/modelmenu.sh"
say() { printf '   %s\n' "$*"; }
ask() { printf '%s ' "$1" >&2; REPLY=""; IFS= read -r REPLY || true; [ -t 0 ] || printf '\n' >&2; }
askkey() { printf '%s ' "$1" >&2; REPLY=""; if [ -t 0 ]; then IFS= read -rs REPLY || true; else IFS= read -r REPLY || true; fi; printf '\n' >&2; }
stored() {   # stored NAME: the value in the Desk's settings.json, empty when unset
  python3 -I -c 'import json,sys
try: print(json.load(open(sys.argv[1])).get(sys.argv[2], ""))
except OSError: pass' "$HOMEDIR/settings.json" "$1"
}
put() { "$DESK" --home "$HOMEDIR" settings set -- "$1" "$2" >/dev/null; }   # --: an answer such as --help is a value to refuse, never an option
skip() { say "$ROLE skipped${1:+: $1}; nothing of it is active"; }

found=""; other=""
for p in $SUPPORTED; do if command -v "$p" >/dev/null 2>&1; then found="$found $p"; fi; done
for p in $UNSUPPORTED; do if command -v "$p" >/dev/null 2>&1; then other="$other $p"; fi; done

configure() {   # configure ROLE OTHER_ROLE
  ROLE="$1"; local peer="$2" kind host vendor model endpoint limit command="" workdir="" keyfile="" key="" n i p
  if [ -n "$(stored "${ROLE}_host")" ]; then say "$ROLE is already configured (host $(stored "${ROLE}_host"), vendor $(stored "${ROLE}_vendor")): kept"; return 0; fi
  ask "$ROLE: a) API with your key  b) an agent program on this machine  Enter) skip:"
  case "$REPLY" in a|A) kind=api ;; b|B) kind=agent ;; *) skip; return 0 ;; esac
  if [ "$kind" = agent ]; then
    [ -z "$other" ] || say "found but not supported by the Desk yet:$other"
    [ -n "$found" ] || { skip "no supported agent program found ($SUPPORTED)"; return 0; }
    i=0; for p in $found; do i=$((i + 1)); say "$i) $p"; done
    ask "$ROLE: which program (number)?"; n="$REPLY"; i=0; host=""
    for p in $found; do i=$((i + 1)); [ "$n" != "$i" ] || host="$p"; done
    [ -n "$host" ] || { skip "no program chosen"; return 0; }
  else host=api; fi
  if [ "$kind" = agent ]; then
    pick_model "$host" "$peer" "$([ -z "$(stored "${peer}_host")" ] || stored "${peer}_vendor")" || return 0
    model="$MODEL"; vendor="$VENDOR"
    if [ -n "$vendor" ]; then say "vendor: $vendor (from the model list)"
    else ask "$ROLE: vendor of the model (your short id, e.g. anthropic, google, openai):"; vendor="$REPLY"; fi
    [ -n "$vendor" ] || { skip; return 0; }
  else
    ask "$ROLE: vendor of the model (your short id, e.g. anthropic, google, openai):"; vendor="$REPLY"
    [ -n "$vendor" ] || { skip; return 0; }
  fi
  if [ -n "$(stored "${peer}_host")" ] && [ "$vendor" = "$(stored "${peer}_vendor")" ]; then skip "the Analyst and the Counsel must use different vendors ($peer already uses $vendor)"; return 0; fi
  if [ "$kind" = api ]; then ask "$ROLE: model id:"; model="$REPLY"; [ -n "$model" ] || { skip; return 0; }; fi
  if [ "$kind" = agent ]; then
    say "The Desk runs your command exactly as typed, so it must name the model, read the prompt on stdin, give the model no write tool,"
    say "and print one JSON object with the reply and the token usage."
    [ "$host" != claude ] || say "example, NOT verified with the Desk: claude -p --output-format json --model $model"
    [ "$host" != agy ] || say "example, NOT verified with the Desk: agy -p --output-format json --model $model"
    ask "$ROLE: command line:"; command="$REPLY"; [ -n "$command" ] || { skip; return 0; }
    case "$command" in *"$model"*) ;; *) say "WARNING: the command does not name the model $model" ;; esac
    ask "$ROLE: the vendor's https address, for the network allow-list:"; endpoint="$REPLY"
  else ask "$ROLE: the https address of the chat endpoint:"; endpoint="$REPLY"; fi
  [ -n "$endpoint" ] || { skip; return 0; }
  ask "$ROLE: time limit of one call, in seconds:"; limit="$REPLY"; [ -n "$limit" ] || { skip; return 0; }
  if [ "$kind" = agent ]; then
    ask "$ROLE: working directory (Enter = $WORKBASE/$ROLE, created empty):"; workdir="${REPLY:-$WORKBASE/$ROLE}"
    ( umask 077; mkdir -p "$workdir" ) || { skip "cannot create $workdir"; return 0; }
  else
    keyfile="$SECRETS/$ROLE.token"
    if [ -e "$keyfile" ] || [ -L "$keyfile" ]; then say "key file $keyfile already exists (kept)"
    else
      askkey "$ROLE: API key (hidden):"; key="$REPLY"
      case "$key" in ''|*[![:graph:]]*) skip "no key, or it has spaces or control characters"; return 0 ;; esac
    fi
  fi
  # the host setting goes last: a role is active only when everything before it was accepted
  if ! { put "${ROLE}_vendor" "$vendor" && put "host.$ROLE.model" "$model" && put "host.$ROLE.endpoint" "$endpoint" && put "host.$ROLE.time_limit_seconds" "$limit"; }; then
    skip "the Desk refused a value (above)"; return 0; fi
  if [ "$kind" = agent ]; then
    { put "host.$ROLE.command" "$command" && put "host.$ROLE.workdir" "$workdir"; } || { skip "the Desk refused a value (above)"; return 0; }
  else
    if [ -n "$key" ]; then ( umask 077; mkdir -p "$SECRETS" && set -C && printf '%s\n' "$key" > "$keyfile" ) || { skip "could not write $keyfile"; return 0; }; key=""; fi
    put "host.$ROLE.credential_file" "$keyfile" || { skip "the Desk refused the key file path (above)"; return 0; }
  fi
  put "${ROLE}_host" "$host" || { skip "the Desk refused the host (above)"; return 0; }
  say "$ROLE: $host, vendor $vendor, model $model"
}

configure analyst counsel
configure counsel analyst
say "still yours: the other Desk numbers (desk --home $HOMEDIR settings check). No model was called (only the model lists were read)."
say "to be asked again: $0 $DESK $HOMEDIR $SECRETS $WORKBASE"
exit 0
