#!/usr/bin/env bash
# Install profiles of setup.sh: --profile server | workstation | full  (design.md 4.2, 4.3, 4.11, 5.1, 12).
# Sourced by setup.sh. NOT the saved-settings "profiles/" folder (deploy/profile.py): that holds a person's settings, this chooses WHICH
# components an install covers. Nothing here chooses a value for the person; it only prints, plans and checks.
#
# Functions: ip_homes, ip_plan, ip_check_list, ip_verify, setup_private_hub.
# Uses setup.sh's globals (PROFILE, SKIP_*, AN_HOME, RG_HOME, FD_HOME, LH_HOME, DRY, ...) and its helpers (step, note, say, run, clone_if_missing, must_have).

LH_PORT=8714        # the Workstation's private hub (design.md W6); the Server's hub is 8704 (8804 for `live`)
LH_INSTANCE=local

ip_homes() {   # the homes a Workstation profile needs, resolved like the wizard does (also used by --verify, which exits before the wizard)
  AN_HOME="$(expand "${AN_HOME_OPT:-$HOME/.analysts}")"
  RG_HOME="$(expand "${RG_HOME_OPT:-$HOME/.registrar}")"
  LH_HOME="$(expand "${LH_HOME_OPT:-$HOME/.eventhub-local}")"
}

ip_rg_checked() { [ "$SKIP_RG" -eq 0 ] && { [ "$MODE" != verify ] || [ -d "$RG_HOME/secrets" ]; }; }   # --verify: only when a Registrar was set up here

ip_check_list() {   # the verification stage, as text: used by the plan and by --verify --dry-run
  echo "private hub token files: eventhub.token, waker.token and eventhub-manual.token exist in $AN_HOME/secrets, mode 600"
  echo "private hub is not the Server hub: its home ($LH_HOME) is not under $FD_HOME, and the port is $LH_PORT (8704 and 8804 are refused for it)"
  echo "private hub health: 127.0.0.1:$LH_PORT answers /v1/health (a stopped hub is a WARN, not a failure)"
  echo "Analysts home exists and the analysts program runs"
  ip_rg_checked && echo "Registrar: $RG_HOME/secrets/db.env exists, mode 600"
  if [ "$PROFILE" = full ]; then echo "Server tokens for the Analysts: datafeeder.token and newsfeeder.token exist, mode 600"
  else echo "Server tokens for the Analysts: datafeeder.token and newsfeeder.token (placed by the Server's owner; missing is a WARN)"; fi
  [ "$SKIP_OP" -ne 0 ] || echo "Operator workspace rendered (missing is a WARN)"
}

ip_plan() {   # printed inside the plan of --dry-run and of a real run
  note ""
  note "install profile: $PROFILE   (an install profile says WHICH components; it is not the saved-settings 'profiles/' folder)"
  case "$PROFILE" in
  server)
    note "  Components that exist and are installed: PostgreSQL (S1), DataFeeder (S2, 8703), NewsFeeder (S3, 8701), EventHub (S4, 8704), finndaemon (S8) and the systemd units, backup (S9)"
    case " $INCLUDES " in *" screener "*) note "  Screener (S5, 8705)  installed (--include screener): unit finndaemon-screener, database $PG_DB_SC, backup; its profile, settings and job calendars stay yours" ;;
    *) note "  Screener (S5, 8705)  NOT installed by default (opt-in until its repository has a remote): add --include screener (--screener-run-calendar|grade|drop for timers)" ;; esac
    case " $INCLUDES " in *" hub "*) note "  Registrar-Hub (S13, 8707)  installed (--include hub): unit finndaemon-registrar-hub and relay, database $PG_DB_HB, backup; its numbers, tokens and job calendars stay yours" ;;
    *) note "  Registrar-Hub (S13, 8707)  NOT installed by default (opt-in: built, never run live): add --include hub (--hub-ingest-calendar|--hub-track-calendar for timers)" ;; esac
    case " $INCLUDES " in *" desk "*) note "  Desk (S12, 8706)     installed (--include desk): intake unit, run job as $DESK_USER; its database and roles are NOT BUILT (owner step); settings, profile, budget and credential stay yours" ;;
    *) note "  Desk (S12, 8706)     NOT installed by default (opt-in: built, never run live): add --include desk (--desk-run-calendar for the run timer)" ;; esac
    case " $INCLUDES " in *" proxy "*) note "  Proxy (S6)           installed (--include proxy): unit with your networks, enabled only when proxy.toml exists; certificate and limits stay yours" ;;
    *) note "  Proxy (S6)           NOT installed by default (opt-in: built, never run live): add --include proxy --proxy-allow-networks 'CIDR ...'; without it the Server stays on loopback (no Remote mode)" ;; esac
    case " $INCLUDES " in *" operator "*) note "  S11 Server Operator   installed (--include operator): user $SYSOP_USER, generated sudoers whitelist, launcher, policy, prompt; INACTIVE until you supply operator.toml, a credential file and a budget" ;; esac
    note "  S11 Server Operator: opt-in (--include operator; its sysop-exec is a proposal and NOT BUILT); runbook S10 NOT BUILT: the Server is operated by hand; the user onboarding script is also not built, so a second user's tokens are made by hand"
    case " $INCLUDES " in *" analysts "*|*" registrar "*|*" trading "*)
      note "  --include: ${INCLUDES# } installed on the Server although they are not part of the Server profile (design.md 4.3, C1: Workstation components do not belong here)" ;;
    *) note "  Workstation components (Analysts, Registrar, trading) are not installed here: use --profile workstation on the person's own machine" ;; esac
    note "  Stage 1 apt prerequisites, PostgreSQL + TimescaleDB   Stage 2 service account, checkouts, roles, feeders, EventHub   Stage 3 systemd units, backups, timers   Stage 4 Verification (deploy/verify.sh)"
    ;;
  workstation|full)
    if [ "$PROFILE" = workstation ]; then
      note "  Components installed: Analysts (W4, W5 waker), Registrar (W7, W8), a PRIVATE EventHub (W6: instance $LH_INSTANCE, 127.0.0.1:$LH_PORT, home $LH_HOME), the Operator workspace (W1)"
      note "  The Server (DataFeeder, NewsFeeder, public EventHub 8704) is NOT installed here. Its token files for the Analysts are PRINTED for the Server's owner (printed, not run):"
      note "    datafeeder --home <Server home>/datafeeder tokens create analysts --ttl N --file <FILE>   then place it at $AN_HOME/secrets/datafeeder.token (mode 600)"
      note "    newsfeeder --home <Server home>/newsfeeder tokens create analysts --ttl N --file <FILE>   then place it at $AN_HOME/secrets/newsfeeder.token (mode 600)"
      note "    datafeeder --home <Server home>/datafeeder tokens create registrar --ttl N --file <FILE>  then place it at $RG_HOME/secrets/datafeeder.token (mode 600)"
      note "  Proxy (S6) and Remote mode: NOT BUILT; a Server on ANOTHER machine cannot be reached; clients accept loopback URLs only (E3), so this profile works against a Server on this machine"
    else
      note "  Mode L (design.md 4.11): Server and Workstation on this one machine over loopback, no Proxy, no systemd, no sudo (user-level homes)"
      note "  Server part: DataFeeder (8703), NewsFeeder (8701), public EventHub (8704); Workstation part: Analysts, Registrar, PRIVATE EventHub (instance $LH_INSTANCE, 127.0.0.1:$LH_PORT, home $LH_HOME), Operator workspace"
      note "  Two EventHub instances, two homes, two token sets: the Analysts' hub tokens come from the private hub, the feeders' publish tokens from the public one"
      note "  Proxy (S6) and S11: NOT BUILT, nothing installed for them (no Proxy: loopback only). Screener (S5): not installed by this profile; install it by hand (Screener/install.sh, Screener/setup.sh) or with --profile server --include screener"
    fi
    note "  Containers finn-workstation and finn-pg (compose.workstation.yml, design.md 5.1 and 5.6): NOT BUILT; this is a native install, a development convenience and not the supported delivery of the Workstation"
    note "  Registrar publishing to the private hub (W7, IF-W19): NOT BUILT; the hub starts with no kinds registered, kinds and consumers are yours to register"
    note "  Stage 1 prerequisites and checkouts   Stage 2 components (hubs, Analysts, Registrar, launchers, Operator)   Stage 3 tokens (never printed)   Stage 4 Verification:"
    ip_check_list | sed 's/^/      would check: /' | while IFS= read -r l; do note "$l"; done
    note "  Verify any time, changing nothing:  ./setup.sh --profile $PROFILE --verify   (add --dry-run to only list the checks)"
    ;;
  esac
}

ip_chk() {   # ip_chk PASS|WARN|FAIL TEXT
  say "   $1  $2"
  [ "$1" != FAIL ] || IP_FAILED=1
}
ip_mode600() {   # ip_mode600 FILE -> 0 when it exists and is mode 600
  [ -f "$1" ] && [ "$(mode_of "$1")" = 600 ]
}

ip_verify() {   # the verification stage of workstation and full; changes nothing; sets VERIFY_FAILED
  step "Verification ($PROFILE profile)"
  if [ "$DRY" -eq 1 ]; then
    ip_check_list | while IFS= read -r l; do note "would check: $l"; done
    return 0
  fi
  IP_FAILED=0
  local sec="$AN_HOME/secrets" f bad="" miss="" fd_home_abs
  for f in eventhub waker eventhub-manual; do
    if [ ! -e "$sec/$f.token" ]; then miss="$miss $f.token"; elif ! ip_mode600 "$sec/$f.token"; then bad="$bad $f.token"; fi
  done
  if [ -n "$miss" ]; then ip_chk FAIL "private hub token files missing in $sec:$miss"
  elif [ -n "$bad" ]; then ip_chk FAIL "private hub token files not mode 600 in $sec:$bad (chmod 600 them; nothing was changed)"
  else ip_chk PASS "private hub token files present, mode 600 (eventhub, waker, eventhub-manual)"; fi
  fd_home_abs="$FD_HOME"
  case "$LH_HOME/" in "$fd_home_abs"/*) ip_chk FAIL "private hub home $LH_HOME is inside the Server's data home $fd_home_abs" ;;
    *) ip_chk PASS "private hub is separate from the Server hub (home $LH_HOME, port $LH_PORT; 8704 and 8804 are refused for it)" ;; esac
  if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 3 "http://127.0.0.1:$LH_PORT/v1/health" >/dev/null 2>&1; then
    ip_chk PASS "private hub answers on 127.0.0.1:$LH_PORT"
  else
    ip_chk WARN "private hub does not answer on 127.0.0.1:$LH_PORT (not started: re-run with --start, or: $FEEDERS_DIR/EventHub/.venv/bin/eventhub --home $LH_HOME --instance $LH_INSTANCE --port $LH_PORT start)"
  fi
  if [ -d "$AN_HOME" ] && { [ ! -x "$FEEDERS_DIR/Analysts/.venv/bin/analysts" ] || "$FEEDERS_DIR/Analysts/.venv/bin/analysts" --help >/dev/null 2>&1; }; then ip_chk PASS "Analysts home exists and the program runs ($AN_HOME)"
  else ip_chk FAIL "Analysts home $AN_HOME missing or the analysts program does not run"; fi
  if ip_rg_checked; then
    if ip_mode600 "$RG_HOME/secrets/db.env"; then ip_chk PASS "Registrar secrets/db.env present, mode 600"; else ip_chk FAIL "Registrar $RG_HOME/secrets/db.env missing or not mode 600"; fi
  fi
  miss=""
  for f in datafeeder newsfeeder; do ip_mode600 "$sec/$f.token" || miss="$miss $f.token"; done
  if [ -z "$miss" ]; then ip_chk PASS "Server tokens for the Analysts present, mode 600"
  elif [ "$PROFILE" = full ]; then ip_chk FAIL "Server tokens missing or not mode 600 in $sec:$miss"
  else ip_chk WARN "Server tokens not in place yet in $sec:$miss (the Server's owner creates them; commands are in the plan)"; fi
  if [ "$SKIP_OP" -eq 0 ]; then
    if [ -d "${OPERATOR_DIR:-$FEEDERS_DIR/Operator}" ]; then ip_chk PASS "Operator workspace present (${OPERATOR_DIR:-$FEEDERS_DIR/Operator})"
    else ip_chk WARN "Operator workspace not found at ${OPERATOR_DIR:-$FEEDERS_DIR/Operator}"; fi
  fi
  if [ "$IP_FAILED" -ne 0 ]; then VERIFY_FAILED=1; say "   verification: at least one check failed: read them above; nothing was changed or rolled back"; fi
  return 0
}

setup_private_hub() {   # the Workstation's own EventHub instance: private events never go to the Server's hub (WR3, D10)
  local dir="$FEEDERS_DIR/EventHub"
  step "Private EventHub (instance $LH_INSTANCE, 127.0.0.1:$LH_PORT, home $LH_HOME)"
  clone_if_missing EventHub "$URL_EH" "$dir"
  must_have "$dir/install.sh"
  if [ "$PROFILE" = full ]; then note "EventHub code installed by the Server step above (one checkout, two instances)"; else run "$dir/install.sh"; fi
  must_have "$dir/.venv/bin/eventhub"
  local args=(--non-interactive --home "$LH_HOME" --instance "$LH_INSTANCE" --port "$LH_PORT")
  [ "$START" = 1 ] && args+=(--start)
  must_have "$dir/setup.sh"
  run "$dir/setup.sh" "${args[@]}"
  note "its tokens (Analysts' read, waker read+ack, manual publish) are made in the Analysts step, from this instance only"
  [ "$START" = 1 ] || note "not started (no --start): $dir/.venv/bin/eventhub --home $LH_HOME --instance $LH_INSTANCE --port $LH_PORT start"
}
