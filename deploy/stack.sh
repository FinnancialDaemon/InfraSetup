# shellcheck shell=bash
# The whole-stack steps of setup.sh on a workstation or WSL (sourced, not run): the Analysts launchers and their configuration, the
# ~/.local/bin links, the Operator workspace, ONE optional cron line, the WSL report, and the printed (never executed) politics commands.
# Bash 3.2 compatible. Uses setup.sh's helpers (run, say, note, step, yesno, die) and variables.
#
# Mechanism vs politics: this file installs and records PATHS and BINARIES. It never sets a model, a budget, a timeout, a wake limit, a
# rule, a launcher, a Lens, an identity, a candidate_* setting, a radar number or a cron time. Those stay empty or printed as commands
# until the person decides (explicit flags are the only way a value arrives here).

CRON_TAG="findaemon:daily_after_close"
POLITICS_KEYS="S7_ANALYST_MODEL S7_COUNSEL_MODEL S7_ANALYST_BUDGET_USD S7_TIMEOUT_S"

an_src()  { printf '%s/Analysts' "$FEEDERS_DIR"; }
an_bin()  { printf '%s/Analysts/.venv/bin/analysts' "$FEEDERS_DIR"; }
rg_bin_path() { printf '%s/Registrar/.venv/bin/registrar' "$FEEDERS_DIR"; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

# --- /mnt refusal (WSL: a Windows drive is mounted 0777; the 600 token checks fail) -----------------------------------------------------
refuse_mnt() {
  [ "$OS" = wsl2 ] || return 0
  local v
  for v in "$FEEDERS_DIR" "$TRADING_DIR" "$FD_HOME" "$TRADING_HOME_DIR" "${AN_HOME:-}" "${RG_HOME:-}" "${OPERATOR_DIR:-}"; do
    case "$v" in /mnt/*) die "$v is under /mnt/ (a Windows drive, mounted 0777: the 600 token checks fail and it is slow). Use a folder under your Linux home, e.g. \$HOME/FinnancialDaemon" ;; esac
  done
}

# --- cron spec ----------------------------------------------------------------------------------------------------------------------------
valid_cron_spec() {
  printf '%s' "$1" | grep -qE '^@(hourly|daily|midnight|weekly|monthly|yearly|annually)$' && return 0
  printf '%s' "$1" | grep -qE '^([0-9*/,A-Za-z-]+ +){4}[0-9*/,A-Za-z-]+$'
}

# --- launchers ---------------------------------------------------------------------------------------------------------------------------
shq() {   # a value for a KEY=VALUE shell line: raw when plain, else %q-quoted
  case "$1" in *[!A-Za-z0-9_./:@%+=,-]*) printf '%q' "$1" ;; *) printf '%s' "$1" ;; esac
}
render_launchers_env() {   # render_launchers_env EXAMPLE OUT : paths and binaries filled; the politics keys only from the explicit flags
  local ex="$1" out="$2" line k v seen=" " rgi=0 lp
  [ -x "$(rg_bin_path)" ] && rgi=1
  : > "$out"
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      [A-Z_][A-Z0-9_]*=*)
        k="${line%%=*}"
        if lenv_value "$k" "$rgi"; then v="$LV"; printf '%s=%s\n' "$k" "$(shq "$v")" >> "$out"; seen="$seen$k "
        else printf '%s\n' "$line" >> "$out"; seen="$seen$k "; fi ;;
      *) printf '%s\n' "$line" >> "$out" ;;
    esac
  done < "$ex"
  for k in ANALYSTS_HOME ANALYSTS_BIN REGISTRAR_BIN REGISTRAR_HOME REGISTRAR_SRC BUNDLES_DIR DATAFEEDER_URL S7_MCP_CONFIG S7_CLAUDE_BIN S7_AGY_BIN PGHOST PGPORT $POLITICS_KEYS; do
    case "$seen" in *" $k "*) continue ;; esac
    lenv_value "$k" "$rgi" && printf '%s=%s\n' "$k" "$(shq "$LV")" >> "$out"
  done
  chmod 600 "$out"
  lp=""; return 0
}
lenv_value() {   # lenv_value KEY REGISTRAR_INSTALLED: sets LV and returns 0 for a key this installer fills (or forces empty)
  case "$1" in
    ANALYSTS_HOME) LV="$AN_HOME" ;;
    ANALYSTS_BIN) LV=""; [ -x "$(an_bin)" ] && LV="$(an_bin)" ;;
    REGISTRAR_BIN) LV=""; [ "$2" = 1 ] && LV="$(rg_bin_path)" ;;
    REGISTRAR_HOME) LV=""; [ "$2" = 1 ] && LV="$RG_HOME" ;;
    REGISTRAR_SRC) LV=""; [ "$2" = 1 ] && LV="$FEEDERS_DIR/Registrar" ;;
    BUNDLES_DIR) LV=""; [ "$2" = 1 ] && LV="$RG_HOME/bundles" ;;
    DATAFEEDER_URL) LV="http://127.0.0.1:$DF_PORT" ;;
    PGHOST) [ "${PG_USERCLUSTER:-0}" = 1 ] || return 1; LV="$PG_SOCK_DIR" ;;   # only a cluster you own: its socket folder and port (else unset: localhost:5432)
    PGPORT) [ "${PG_USERCLUSTER:-0}" = 1 ] || return 1; LV="$PG_PORT" ;;
    S7_MCP_CONFIG) LV="$AN_HOME/claude-mcp.json" ;;
    S7_CLAUDE_BIN) LV="$(command -v claude 2>/dev/null || true)" ;;
    S7_AGY_BIN) LV="$(command -v agy 2>/dev/null || true)" ;;
    S7_ANALYST_MODEL) LV="$OPT_ANALYST_MODEL" ;;
    S7_COUNSEL_MODEL) LV="$OPT_COUNSEL_MODEL" ;;
    S7_ANALYST_BUDGET_USD) LV="$OPT_ANALYST_BUDGET" ;;
    S7_TIMEOUT_S) LV="$OPT_TIMEOUT_S" ;;
    *) return 1 ;;
  esac
  return 0
}
install_one_launcher() {   # install_one_launcher SRC DEST
  local src="$1" dest="$2" mode=644
  case "$src" in *.sh|*.py) mode=755 ;; esac
  if [ ! -e "$dest" ]; then run cp "$src" "$dest"; [ "$DRY" -eq 1 ] || chmod "$mode" "$dest"; return 0; fi
  if cmp -s "$src" "$dest"; then note "$(basename "$dest"): already current"; return 0; fi
  say "   $(basename "$dest") differs from the shipped version (diff, yours first):"
  diff -u "$dest" "$src" | sed 1,2d || true
  if [ "$REPLACE_LAUNCHERS" = 1 ] || { [ "$YES" -eq 0 ] && yesno "Replace $dest with the shipped version?" n; }; then
    run cp "$src" "$dest"; [ "$DRY" -eq 1 ] || chmod "$mode" "$dest"
  else note "$(basename "$dest"): kept as it is (--replace-launchers replaces it; --yes is not consent)"; fi
}
politics_flags_given() {   # names (never values) of the politics flags passed this run, e.g. "--analyst-model (S7_ANALYST_MODEL) ..."
  local out=""
  [ -z "$OPT_ANALYST_MODEL" ] || out="$out --analyst-model (S7_ANALYST_MODEL)"
  [ -z "$OPT_COUNSEL_MODEL" ] || out="$out --counsel-model (S7_COUNSEL_MODEL)"
  [ -z "$OPT_ANALYST_BUDGET" ] || out="$out --analyst-budget-usd (S7_ANALYST_BUDGET_USD)"
  [ -z "$OPT_TIMEOUT_S" ] || out="$out --timeout-s (S7_TIMEOUT_S)"
  printf '%s' "${out# }"
}
keep_existing_env() {   # keep_existing_env ENV EXAMPLE: the file exists: never overwritten; say which politics flags this run could not apply, and what a fresh render would differ in
  local env="$1" ex="$2" given
  render_launchers_env "$ex" "$WORK/launchers.env.new"
  given="$(politics_flags_given)"
  if [ "$DRY" -eq 1 ]; then note "launchers.env exists, kept (a re-run never overwrites it)"; else note "launchers.env exists: kept as it is (never overwritten)"; fi
  [ -z "$given" ] || note "politics flags passed this run were IGNORED, because launchers.env already exists and is yours: $given. Edit $env yourself, or move it aside and run again"
  note "what a fresh render would differ in:"
  diff -u "$env" "$WORK/launchers.env.new" | sed 1,2d || true
}
report_politics_keys() {   # which politics keys are unset in the file (names only, never a value)
  local f="$1" k v unset=""
  [ -f "$f" ] || return 0
  for k in S7_ANALYST_MODEL S7_COUNSEL_MODEL S7_TIMEOUT_S; do
    v="$(sed -n "s/^$k=//p" "$f" | tail -n 1 | tr -d "\"' ")"
    [ -n "$v" ] || unset="$unset $k"
  done
  if [ -n "$unset" ]; then note "politics keys UNSET in $f (yours to decide, the launcher refuses to run without them):$unset"
  else note "politics keys set in $f (values not shown)"; fi
  v="$(sed -n 's/^S7_ANALYST_BUDGET_USD=//p' "$f" | tail -n 1 | tr -d "\"' ")"
  if [ -n "$v" ]; then note "S7_ANALYST_BUDGET_USD set (value not shown) in $f"
  else note "S7_ANALYST_BUDGET_USD empty in $f (unlimited: no cap on a wake)"; fi
}
install_launchers() {
  step "Analysts launchers -> $AN_HOME/bin (config: $AN_HOME/config/launchers.env)"
  local src; src="$(an_src)/deploy/launchers"
  if [ "$DRY" -eq 1 ] && [ ! -d "$src" ]; then
    note "(dry run) $(an_src) is cloned first; then:"
    echo "+ mkdir -p $AN_HOME/bin $AN_HOME/config"
    echo "+ cp $src/* $AN_HOME/bin/   (except launchers.env.example, which goes to $AN_HOME/config/ as a reference copy; a script that differs is shown as a diff and kept unless you consent; --replace-launchers)"
    echo "+ render $AN_HOME/config/launchers.env from launchers.env.example: paths and binaries filled, politics keys left EMPTY (never overwritten if it exists)"
    return 0
  fi
  if [ ! -d "$src" ]; then note "Analysts has no deploy/launchers in this checkout (an older version): launchers not installed; update Analysts and re-run"; return 0; fi
  run mkdir -p "$AN_HOME/bin" "$AN_HOME/config"
  local f
  for f in "$src"/*; do
    [ -f "$f" ] || continue
    case "$(basename "$f")" in launchers.env.example) continue ;; esac   # not a launcher: a reference copy goes under config/ below
    install_one_launcher "$f" "$AN_HOME/bin/$(basename "$f")"
  done
  local ex="$src/launchers.env.example" env="$AN_HOME/config/launchers.env"
  if [ ! -f "$ex" ]; then note "launchers.env.example is missing from the shipped launchers: launchers.env not written"; return 0; fi
  install_one_launcher "$ex" "$AN_HOME/config/launchers.env.example"
  note "launchers.env.example in $AN_HOME/config/ is a reference copy of the shipped keys (nothing reads it)"
  if [ "$DRY" -eq 1 ]; then
    if [ -e "$env" ]; then keep_existing_env "$env" "$ex"; else echo "+ render $env"; fi
    return 0
  fi
  if [ -x "$(rg_bin_path)" ]; then run mkdir -p "$RG_HOME/bundles"; fi
  if [ -e "$env" ]; then
    keep_existing_env "$env" "$ex"
  else
    render_launchers_env "$ex" "$WORK/launchers.env.new"
    ( umask 077; cp "$WORK/launchers.env.new" "$env" ); chmod 600 "$env"
    note "launchers.env written (mode 600; paths and binaries only)"
  fi
  report_politics_keys "$env"
}

# --- PATH links ----------------------------------------------------------------------------------------------------------------------------
link_bin() {   # link_bin NAME TARGET
  local name="$1" target="$2" dest="$HOME/.local/bin/$1"
  if [ "$DRY" -eq 0 ] && [ ! -x "$target" ]; then note "$name: $target not found, no link"; return 0; fi
  if [ -L "$dest" ] && [ "$(readlink "$dest")" = "$target" ]; then note "$dest: already linked"; return 0; fi
  if [ -e "$dest" ] || [ -L "$dest" ]; then note "$dest exists and is not our link: not replaced (remove it yourself if you want ours: ln -s $target $dest)"; return 0; fi
  run mkdir -p "$HOME/.local/bin"
  run ln -s "$target" "$dest"
}
login_path() { if [ -n "${INFRA_LOGIN_PATH+x}" ]; then printf '%s' "$INFRA_LOGIN_PATH"; else env -i HOME="$HOME" PATH=/usr/bin:/bin bash -lc 'printf %s "$PATH"' 2>/dev/null; fi; }
install_links() {
  step "PATH links in ~/.local/bin"
  link_bin analysts "$(an_bin)"
  if [ -x "$(rg_bin_path)" ] || { [ "$DRY" -eq 1 ] && [ "$SKIP_RG" -eq 0 ]; }; then link_bin registrar "$(rg_bin_path)"; fi
  local lp; lp="$(login_path)"
  case ":$lp:" in
    *":$HOME/.local/bin:"*) note "~/.local/bin is on the PATH of a login shell" ;;
    *) note "~/.local/bin is NOT on the PATH of a login shell. Add this line to your ~/.profile yourself (this installer edits no shell file):"
       say "     export PATH=\"\$HOME/.local/bin:\$PATH\""
       note "(Ubuntu's default ~/.profile already adds it at the next login once the folder exists.)" ;;
  esac
  note "cron has a minimal PATH and does not read your profile: the installed scripts extend PATH themselves"
}

# --- Operator workspace --------------------------------------------------------------------------------------------------------------------
install_operator() {
  step "Operator workspace and Claude MCP config"
  local dest="${OPERATOR_DIR:-$FEEDERS_DIR/Operator}" d; d="$(an_src)/deploy"
  if [ "$AN_HOME" != "$HOME/.analysts" ]; then
    note "WARN: the canonical Operator settings (.claude/settings.json) allow Read(~/.analysts/lens.md), which assumes the default Analysts home; yours is $AN_HOME, so the Operator would not be allowed to read ITS lens.md. Edit that line in the workspace's settings.json (and in agents/operator-settings.json of your Analysts checkout) yourself"
  fi
  if [ "$DRY" -eq 1 ] && [ ! -d "$d" ]; then
    note "(dry run) $(an_src) is cloned first; then:"
    echo "+ $d/render_operator.sh $dest $(an_bin) $AN_HOME"
    echo "+ $d/render_claude_mcp.sh $(an_bin) $AN_HOME $AN_HOME/claude-mcp.json"
    return 0
  fi
  if [ ! -x "$d/render_operator.sh" ]; then note "Analysts has no deploy/render_operator.sh in this checkout: Operator not rendered"; return 0; fi
  if [ "$DRY" -eq 1 ]; then   # a dry run asks the renderer to CHECK (it writes nothing, not even the folder), when this version knows how
    if grep -q -e '--check' "$d/render_operator.sh" 2>/dev/null; then
      echo "+ $d/render_operator.sh $dest $(an_bin) $AN_HOME --check   (writes nothing)"
      "$d/render_operator.sh" "$dest" "$(an_bin)" "$AN_HOME" --check || note "(dry run) render_operator.sh would refuse: a file in $dest differs from the rendered one (the diff is above); --operator-force would overwrite it"
    else
      echo "+ $d/render_operator.sh $dest $(an_bin) $AN_HOME   (this Analysts version has no --check: not run in a dry run)"
    fi
    echo "+ $d/render_claude_mcp.sh $(an_bin) $AN_HOME $AN_HOME/claude-mcp.json   (only when that file does not exist)"
    return 0
  fi
  local fo=(); [ "$OPERATOR_FORCE" = 1 ] && fo=(--force)
  run "$d/render_operator.sh" "$dest" "$(an_bin)" "$AN_HOME" ${fo[@]+"${fo[@]}"} || note "render_operator.sh refused (a file in $dest differs: read its diff above; --operator-force overwrites)"
  if [ -x "$d/render_claude_mcp.sh" ]; then
    if [ -e "$AN_HOME/claude-mcp.json" ]; then note "$AN_HOME/claude-mcp.json already exists (kept)"
    else run "$d/render_claude_mcp.sh" "$(an_bin)" "$AN_HOME" "$AN_HOME/claude-mcp.json"; fi
  fi
}

# --- cron: one tagged line --------------------------------------------------------------------------------------------------------------
cron_available() { command -v crontab >/dev/null 2>&1; }
cron_read() {   # cron_read FILE: the current table into FILE (empty when there is none). Any failure of `crontab -l` other than "no crontab for" is fatal:
  local f="$1" err rc=0   # a failed read must never be taken for an empty table, or the rewrite would erase the person's jobs
  err="$(crontab -l 2>&1 >"$f")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    case "$err" in *"no crontab for"*) : > "$f" ;; *) die "crontab -l failed: ${err:-no message}. The table was not read and was not changed" ;; esac
  fi
}
cron_filtered() {   # cron_filtered IN OUT: every line that does not carry the tag, byte for byte (blank lines and spacing included)
  grep -vF -- "$CRON_TAG" "$1" > "$2" || [ $? -eq 1 ]   # grep exits 1 when nothing is left: not an error here
}
cron_untagged_full() {   # cron_untagged_full FILE: the lines (as they stand, comment kept) that run <analysts home>/bin/daily_after_close.sh WITHOUT the tag (made by hand).
  local l code   # Whole-line comments and trailing comments are ignored when matching on the script path.
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in *"$CRON_TAG"*) continue ;; esac
    code="$(printf '%s\n' "$l" | sed -e 's/^[[:space:]]*#.*//' -e 's/[[:space:]]#.*//')"
    case "$code" in *"$AN_HOME/bin/daily_after_close.sh"*) printf '%s\n' "$l" ;; esac
  done < "$1"
  return 0
}
cron_remove() {
  step "Remove the daily cron line (tag $CRON_TAG)"
  cron_available || { note "crontab not found: nothing to remove"; return 0; }
  local cur="$WORK/cron.cur" new="$WORK/cron.new"
  cron_read "$cur"
  local un; un="$(cron_untagged_full "$cur")"
  if ! grep -qF -- "$CRON_TAG" "$cur"; then
    note "no line tagged $CRON_TAG: nothing to remove"
    [ -z "$un" ] || note "an untagged entry for daily_after_close.sh exists and was left alone (made by hand): $un"
    return 0
  fi
  [ -z "$un" ] || note "an untagged entry for daily_after_close.sh exists and is left alone (made by hand): $un"
  if [ "$DRY" -eq 1 ]; then echo "+ crontab: remove the line tagged $CRON_TAG (all other lines kept byte for byte)"; return 0; fi
  cron_filtered "$cur" "$new"
  crontab - < "$new" || die "crontab refused the new table; nothing was changed"
  note "the tagged line was removed; every other line kept"
}
cron_ensure_running() {
  [ "$(uname_s)" = Darwin ] && return 0
  pgrep -x cron >/dev/null 2>&1 && return 0
  local cmd="sudo service cron start"
  [ -d "${INFRA_SYSTEMD_RUNTIME:-/run/systemd/system}" ] && cmd="sudo systemctl start cron"
  note "cron is not running (nothing runs the line until it does). Start it with:  $cmd   (no enable at boot is implied)"
  if [ "$DRY" -eq 1 ]; then return 0; fi
  if [ "$APPROVE_SUDO" -eq 1 ] || { [ "$YES" -eq 0 ] && yesno "Run '$cmd' now?" n; }; then
    echo "+ $cmd"; $cmd || note "could not start cron: run it yourself"
  fi
}
wsl_cron_caveat() {
  [ "$OS" = wsl2 ] || return 0
  note "WSL: the virtual machine stops when idle and cron stops with it, so a cron line runs only while WSL is alive."
  note "     Alternative: a Windows Task Scheduler task that runs  wsl.exe -d Ubuntu -- $AN_HOME/bin/daily_after_close.sh  (it starts the VM)"
}
cron_path_ok() {   # the script path goes into a cron line: cron reads % as a newline and a space or quote would split it
  case "$1" in
    *[[:space:]]*) die "the Analysts home '$1' contains a space, tab or newline: a cron line cannot carry it safely. Use a home without them (--analysts-home DIR), or schedule the job yourself" ;;
    *%*) die "the Analysts home '$1' contains a % : cron treats % as a newline in a command. Use a home without it (--analysts-home DIR), or schedule the job yourself" ;;
    *\'*) die "the Analysts home '$1' contains a single quote: it cannot be quoted safely in a cron line. Use another home (--analysts-home DIR)" ;;
  esac
}
install_cron() {
  step "Daily job (cron)"
  local script="$AN_HOME/bin/daily_after_close.sh" line
  if [ -z "$DAILY_CRON" ]; then
    note "no cron line installed: you pick the time. Add one with:  ./setup.sh --daily-cron \"MIN HOUR DOM MON DOW\"   (your crontab time spec; no default exists)"
    note "or by hand:  crontab -e   with the line:  <your time spec> '$script'  # $CRON_TAG"
    note "remove it later with:  ./setup.sh --remove-daily-cron"
    wsl_cron_caveat
    return 0
  fi
  cron_path_ok "$script"
  cron_available || { note "crontab was not found: install cron (WSL/Ubuntu: sudo apt install cron), then re-run"; return 0; }
  line="$DAILY_CRON '$script'  # $CRON_TAG"
  local cur="$WORK/cron.cur" new="$WORK/cron.new" un
  cron_read "$cur"
  un="$(cron_untagged_full "$cur")"
  if [ -n "$un" ]; then
    if [ "$ADOPT_CRON" != 1 ]; then
      note "cron: an UNTAGGED entry for daily_after_close.sh already exists in your crontab (made by hand):"
      note "      $un"
      note "      A second line would run the job twice, so nothing was changed. Your choices:"
      note "        keep it:     do nothing (drop --daily-cron; bin/finndaemon check recognises it)"
      note "        replace it:  ./setup.sh --daily-cron \"$DAILY_CRON\" --adopt-daily-cron   (the untagged line is REPLACED by the tagged one with this spec; a diff is shown first)"
      die "stopped: untagged daily_after_close.sh entry exists (see above)"
    fi
    note "cron: --adopt-daily-cron: the untagged entry is replaced by the tagged line (your consent is the flag). Diff:"
    printf '%s\n' "$un" | sed 's/^/- /'; echo "+ $line"
    [ "$DRY" -eq 1 ] && { echo "+ crontab: (dry run) the untagged line would be replaced as shown; every other line kept byte for byte"; wsl_cron_caveat; return 0; }
    grep -vxF -- "$un" "$cur" | grep -vF -- "$CRON_TAG" > "$new" || [ $? -eq 1 ]
    if [ -s "$new" ] && [ -n "$(tail -c 1 "$new")" ]; then printf '\n' >> "$new"; fi
    printf '%s\n' "$line" >> "$new"
    crontab - < "$new" || die "crontab refused the new table; nothing was changed"
    note "cron: replaced the untagged entry by one tagged line at \"$DAILY_CRON\""
    cron_ensure_running; wsl_cron_caveat; return 0
  fi
  if [ "$DRY" -eq 1 ]; then echo "+ crontab: set the line   $line   (every other line kept byte for byte; an older tagged line is replaced)"; wsl_cron_caveat; return 0; fi
  [ -x "$script" ] || note "$script does not exist yet (older Analysts without deploy/launchers): the line is still installed; it will fail until the script exists"
  if grep -qxF -- "$line" "$cur" && [ "$(grep -cF -- "$CRON_TAG" "$cur")" -eq 1 ]; then note "cron: the line is already there (no change)"
  else
    cron_filtered "$cur" "$new"
    if [ -s "$new" ] && [ -n "$(tail -c 1 "$new")" ]; then printf '\n' >> "$new"; fi   # a last line without its newline gets one before ours
    printf '%s\n' "$line" >> "$new"
    crontab - < "$new" || die "crontab refused the new table; nothing was changed"
    note "cron: installed one line for daily_after_close.sh at \"$DAILY_CRON\""
  fi
  cron_ensure_running
  wsl_cron_caveat
}

# --- the Screener jobs: cron lines on hosts without systemd (D73, 2026-12-20) --------------------------------------------------------------
# Defaults are the owner-approved values recorded in DECISIONS.md 73; the SC_CRON_*
# environment variables override them. On systemd hosts the same jobs are the
# finndaemon-screener-*.timer units rendered by ubuntu.sh (SC_*_CAL defaults there).
install_screener_cron() {
  step "Screener jobs (cron lines tagged finndaemon:screener-*)"
  local fh="${FINNDAEMON_HOME:-$FD_HOME}" code="${FINNDAEMON_CODE_DIR:-$HOME/FinnancialDaemon}" inst="${FEEDER_INSTANCE:-$INSTANCE:-paper}"
  local sc="$code/Screener/.venv/bin/screener" fetch="$DEPLOY_DIR/ticker_fetch.sh"
  if [ ! -x "$sc" ]; then note "no Screener checkout at $code/Screener: no screener cron lines"; return 0; fi
  cron_available || { note "crontab was not found: no screener cron lines (install cron, or use the systemd timers)"; return 0; }
  cron_path_ok "$fh/screener"
  local cur="$WORK/cron.cur" new="$WORK/cron.new" line
  local -A job=(
    [run]="${SC_CRON_RUN:-0 18 * * 1-5}|'$sc' --home '$fh/screener' --instance $inst run"
    [grade]="${SC_CRON_GRADE:-30 18 * * 1-5}|'$sc' --home '$fh/screener' --instance $inst grade"
    [drop]="${SC_CRON_DROP:-*/30 9-17 * * 1-5}|'$sc' --home '$fh/screener' --instance $inst drop"
    [fetch]="${SC_CRON_FETCH:-0 * * * *}|'$fetch' --home '$fh' --code-dir '$code' --instance $inst"
  )
  cron_read "$cur"
  : > "$new"
  local j
  for j in run grade drop fetch; do
    line="${job[$j]%%|*} ${job[$j]#*|}  # finndaemon:screener-$j"
    if grep -qxF -- "$line" "$cur"; then
      note "screener-$j: line already there (no change)"
    else
      if [ -s "$new" ] && [ -n "$(tail -c 1 "$new")" ]; then printf '\n' >> "$new"; fi
      printf '%s\n' "$line" >> "$new"
      note "screener-$j: $line"
    fi
  done
  if [ -s "$new" ]; then
    if [ "$DRY" -eq 1 ]; then echo "+ crontab: (dry run) the lines above would be appended; every other line kept byte for byte"
    else
      grep -vF -- "findaemon:screener-" "$cur" > "$WORK/cron.keep" || [ $? -eq 1 ]
      cat "$WORK/cron.keep" "$new" > "$WORK/cron.all"
      [ -s "$WORK/cron.all" ] && [ -n "$(tail -c 1 "$WORK/cron.all")" ] && printf '\n' >> "$WORK/cron.all"
      crontab - < "$WORK/cron.all" || die "crontab refused the new table; nothing was changed"
      note "cron: screener lines installed (tag finndaemon:screener-*; removed by re-running setup or by hand)"
    fi
  fi
  cron_ensure_running
  wsl_cron_caveat
}

# --- the waker: started only when the person has configured it ------------------------------------------------------------------------------
waker_is_configured() {   # waker_is_configured ANALYSTS_BIN HOME : true when a launcher and at least one rule exist (read-only status)
  local out pre=()
  [ "$SERVER" = 1 ] && pre=(sudo -u "$SVC_USER" -H)
  out="$("${pre[@]+"${pre[@]}"}" "$1" --home "$2" waker status 2>/dev/null)" || return 1
  printf '%s' "$out" | "$PY" -c 'import sys, json
d = json.load(sys.stdin)
sys.exit(0 if d.get("launcher_set") and d.get("rules", 0) > 0 else 1)' 2>/dev/null
}

# --- printed politics -----------------------------------------------------------------------------------------------------------------------
politics_print() {
  local a="$(an_bin) --home $AN_HOME" n
  step "Your decisions (printed, NOT run: no value is chosen for you)"
  say "   Until you set them nothing wakes and the launchers refuse to run. Replace every <...> with your own value."
  say "   1. wake limits (all of them; any unset = nothing wakes):"
  for n in debounce_seconds max_wakes_per_hour max_wakes_per_day wake_cost_cents max_daily_cost_usd max_counsel_rounds; do say "        $a settings set $n <your value>"; done
  say "   2. a rule (without one nothing wakes):"
  say "        $a waker rules add --topic <topic> --profile analyst --template <event_digest|user_idea|analysis_request>"
  say "   3. the launchers (the scripts installed above; the S7_* keys of launchers.env are yours too: $AN_HOME/config/launchers.env):"
  say "        $a waker launcher set -- $AN_HOME/bin/analyst_launcher.sh"
  say "        $a waker launcher set --profile counsel -- $AN_HOME/bin/counsel_launcher.sh"
  say "   4. identities (Counsel must be another vendor):"
  say "        $a waker identity set --profile analyst --vendor <vendor> --model <model>"
  say "        $a waker identity set --profile counsel --vendor <other vendor> --model <model>"
  say "   5. the Lens (a text file of yours):"
  say "        $a waker lens set <FILE>"
  say "   6. the idea candidates (settings; unset means nothing is queued):"
  say "        $a settings set candidate_signals '<your JSON list of rules>'"
  for n in candidate_review_ttl_hours vetted_idea_ttl_days max_candidates_per_day candidate_max_age_sessions; do say "        $a settings set $n <your value>"; done
  say "   7. the radar profile (every number is yours):"
  say "        $a radar profile set --file <your profile.json>      (a labelled EXAMPLE exists: radar profile seed-example; not a recommendation)"
  say "   8. then start the waker (bin/finndaemon refuses until a launcher and a rule exist):"
  say "        $INFRA_DIR/bin/finndaemon start waker"
}

# --- WSL report ---------------------------------------------------------------------------------------------------------------------------------
wsl_report() {
  [ "$OS" = wsl2 ] || return 0
  step "WSL checks (read-only; every WARN carries its fix; /etc/wsl.conf is never edited by this installer)"
  local args=(--path "$FEEDERS_DIR" --path "$TRADING_DIR" --path "$FD_HOME" --path "$TRADING_HOME_DIR" --path "${AN_HOME:-$HOME}" --path "${RG_HOME:-$HOME}") f
  for f in "${AN_HOME:-/nonexistent}"/bin/*.sh; do if [ -f "$f" ]; then args[${#args[@]}]=--script; args[${#args[@]}]="$f"; fi; done
  [ -n "$DAILY_CRON" ] && args[${#args[@]}]=--cron-entry
  "$DEPLOY_DIR/wslcheck.sh" "${args[@]}" | sed 's/^/   /' || true
}

# --- the step, in order ---------------------------------------------------------------------------------------------------------------------
stack_install() {
  [ "$SKIP_AN" -eq 0 ] || return 0
  if [ "$SKIP_LA" -eq 0 ]; then install_launchers; fi
  install_links
  if [ "$SKIP_OP" -eq 0 ]; then install_operator; fi
  install_cron
  install_screener_cron
  politics_print
}
