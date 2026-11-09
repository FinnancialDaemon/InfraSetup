#!/usr/bin/env bash
# InfraSetup: one guided installer for the whole FinnancialDaemon system.
#   DataFeeder (prices) + NewsFeeder (news) + agentic_trading (engine, agents)
#
# It detects the machine, asks what you want (SQLite or PostgreSQL/TimescaleDB, where things go, the Bearer token
# name), prepares the environment, clones what is missing, runs each project's own install.sh and setup.sh, creates the
# Bearer tokens for both feeders and for the trading system, and finishes with `bin/trading doctor`.
#
# Safe to re-run: it clones only what is missing, never overwrites a token file, and every project script it calls is
# itself idempotent. Never prints a token, a password or a connection string. Nothing is enabled for you: providers,
# news sources and symbols stay empty unless you type them. Bash 3.2 compatible (macOS).
#
#   ./setup.sh [--yes] [--dry-run] [options]        (./setup.sh --help)
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./setup.sh [options]

With no options the script is a wizard: it asks, then shows a summary and waits for your OK.

Where things go
  --feeders-dir DIR     DataFeeder and NewsFeeder checkouts       (default: ~/FinnancialDaemon)
  --trading-dir DIR     agentic_trading checkout                  (default: ~/agentic_trading)
  --findaemon-home DIR  feeders' data homes: DIR/datafeeder, DIR/newsfeeder   (default: ~/.findaemon)
  --trading-home DIR    trading system's home                     (default: ~/.trading)
  --instance NAME       trading instance, paper or live           (default: paper)
Storage
  --postgres no|existing|install   no = SQLite (default); existing = a server you already have; install = this
                        script installs one (Homebrew on macOS, apt on Debian/Ubuntu/WSL2, asks before sudo)
  --pg-host H --pg-port N --pg-user U   server and role (existing: your values; install: findaemon on localhost)
                        the password is read from the environment variable INFRA_PG_PASSWORD or asked (hidden)
  --pg-db-datafeeder NAME  --pg-db-newsfeeder NAME   database names (default: datafeeder, newsfeeder)
  --timescaledb         DataFeeder: CREATE EXTENSION timescaledb (the server must already have it)
Tokens and extras
  --token-name NAME     name of the Bearer token for the agents, created on BOTH feeders (default: agents)
  --contact EMAIL       e-mail sent in the feeders' User-Agent
  --start               start both feeder daemons at the end
  --register-mcp        register both feeders' MCP servers with Claude Code (needs `claude` on PATH)
  --skip PART           datafeeder, newsfeeder or trading (repeatable)
Mode
  --yes                 ask nothing: use the options above and the defaults (SQLite, no clones skipped)
  --dry-run             print every step, change nothing
  -h, --help            this text

Repository URLs can be overridden with DATAFEEDER_URL, NEWSFEEDER_URL and TRADING_URL.
USAGE
}

# ---------------------------------------------------------------------------------------------------------------
# defaults and options
FEEDERS_DIR="${INFRA_FEEDERS_DIR:-$HOME/FinnancialDaemon}"
TRADING_DIR="${INFRA_TRADING_DIR:-$HOME/agentic_trading}"
FD_HOME="${FINDAEMON_HOME:-$HOME/.findaemon}"
TRADING_HOME_DIR="${TRADING_HOME:-$HOME/.trading}"
INSTANCE="paper"
PG_MODE=""            # empty = ask; no | existing | install
PG_HOST=""; PG_PORT=""; PG_USER=""; PG_DB_DF="datafeeder"; PG_DB_NF="newsfeeder"; TSDB=""
TOKEN_NAME="agents"; CONTACT=""; START=""; REGMCP=""
SKIP_DF=0; SKIP_NF=0; SKIP_TR=0
YES=0; DRY=0
URL_DF="${DATAFEEDER_URL:-https://github.com/FinnancialDaemon/DataFeeder.git}"
URL_NF="${NEWSFEEDER_URL:-https://github.com/FinnancialDaemon/NewsFeeder.git}"
URL_TR="${TRADING_URL:-https://github.com/bsdero/agentic_trading.git}"

die()  { echo "error: $*" >&2; exit 1; }
need() { [ $# -ge 2 ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --feeders-dir) need "$@"; FEEDERS_DIR="$2"; shift ;;
    --trading-dir) need "$@"; TRADING_DIR="$2"; shift ;;
    --findaemon-home) need "$@"; FD_HOME="$2"; shift ;;
    --trading-home) need "$@"; TRADING_HOME_DIR="$2"; shift ;;
    --instance) need "$@"; INSTANCE="$2"; shift ;;
    --postgres) need "$@"; PG_MODE="$2"; shift ;;
    --pg-host) need "$@"; PG_HOST="$2"; shift ;;
    --pg-port) need "$@"; PG_PORT="$2"; shift ;;
    --pg-user) need "$@"; PG_USER="$2"; shift ;;
    --pg-db-datafeeder) need "$@"; PG_DB_DF="$2"; shift ;;
    --pg-db-newsfeeder) need "$@"; PG_DB_NF="$2"; shift ;;
    --timescaledb) TSDB=1 ;;
    --token-name) need "$@"; TOKEN_NAME="$2"; shift ;;
    --contact) need "$@"; CONTACT="$2"; shift ;;
    --start) START=1 ;;
    --register-mcp) REGMCP=1 ;;
    --skip) need "$@"
      case "$2" in datafeeder) SKIP_DF=1 ;; newsfeeder) SKIP_NF=1 ;; trading) SKIP_TR=1 ;;
        *) die "--skip takes datafeeder, newsfeeder or trading" ;; esac; shift ;;
    --yes|--non-interactive) YES=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# ---------------------------------------------------------------------------------------------------------------
# small helpers
say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
note() { printf '   %s\n' "$*"; }
lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
expand() { case "$1" in "~"*) printf '%s' "$HOME${1#\~}" ;; *) printf '%s' "$1" ;; esac; }

run() {  # print the command; run it unless --dry-run
  echo "+ $*"
  if [ "$DRY" -eq 0 ]; then "$@"; fi
}

ask() {  # ask "prompt" "default"  -> REPLY (the default when empty, or when --yes)
  local p="$1" d="${2:-}"
  REPLY="$d"
  if [ "$YES" -eq 1 ]; then return 0; fi
  if [ -n "$d" ]; then printf '%s [%s] ' "$p" "$d" >&2; else printf '%s ' "$p" >&2; fi
  local a=""; read -r a || true
  if [ -n "$a" ]; then REPLY="$a"; fi
}
ask_secret() {  # hidden input; REPLY is empty with --yes
  REPLY=""
  if [ "$YES" -eq 1 ]; then return 0; fi
  printf '%s ' "$1" >&2
  if [ -t 0 ]; then read -rs REPLY || true; else read -r REPLY || true; fi
  printf '\n' >&2
}
yesno() {  # yesno "prompt" y|n -> 0 for yes
  local def="${2:-n}" a
  if [ "$YES" -eq 1 ]; then [ "$def" = y ]; return; fi
  printf '%s [%s] ' "$1" "$([ "$def" = y ] && echo Y/n || echo y/N)" >&2
  a=""; read -r a || true
  a="$(lower "${a:-$def}")"
  case "$a" in y|yes) return 0 ;; *) return 1 ;; esac
}
menu() {  # menu "prompt" "opt1" "opt2" ... -> REPLY = the number chosen (default 1)
  local p="$1"; shift
  local i=1 o
  if [ "$YES" -eq 1 ]; then REPLY=1; return 0; fi
  echo "$p" >&2
  for o in "$@"; do echo "  $i) $o" >&2; i=$((i + 1)); done
  printf 'choice [1]: ' >&2
  REPLY=""; read -r REPLY || true
  REPLY="${REPLY:-1}"
  case "$REPLY" in ''|*[!0-9]*) REPLY=1 ;; esac
  if [ "$REPLY" -lt 1 ] || [ "$REPLY" -ge "$i" ]; then REPLY=1; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/infrasetup.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

FEEDERS_DIR="$(expand "$FEEDERS_DIR")"; TRADING_DIR="$(expand "$TRADING_DIR")"
FD_HOME="$(expand "$FD_HOME")"; TRADING_HOME_DIR="$(expand "$TRADING_HOME_DIR")"

# ---------------------------------------------------------------------------------------------------------------
# 1. detect the environment
detect() {
  step "1. This machine"
  case "$(uname -s)" in
    Darwin) OS=macos ;;
    Linux) if grep -qi microsoft /proc/version 2>/dev/null; then OS=wsl2; else OS=linux; fi ;;
    *) die "unsupported system $(uname -s); use macOS, Linux or WSL2" ;;
  esac
  note "system: $OS ($(uname -m))"

  PY=""
  if command -v python3.12 >/dev/null 2>&1; then PY="$(command -v python3.12)"; fi
  if [ -z "$PY" ] && command -v python3 >/dev/null 2>&1 \
     && python3 -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 12) else 1)' 2>/dev/null; then
    PY="$(command -v python3)"
  fi
  if [ -z "$PY" ]; then
    case "$OS" in
      macos) hint="brew install python@3.12" ;;
      *) hint="sudo apt install python3.12 python3.12-venv" ;;
    esac
    die "Python 3.12 was not found. Install it yourself ($hint) and run this again."
  fi
  note "python 3.12: $PY"

  if [ -n "${TRADING_HOME:-}" ]; then
    note "WARNING: TRADING_HOME is set in this shell ($TRADING_HOME) and will be used as the trading home."
    note "         If that is an old scratch folder, run 'unset TRADING_HOME' or pass --trading-home."
  fi
  command -v git >/dev/null 2>&1 || die "git was not found; install it first"
  note "git: found"
  HAVE_CLAUDE=0; command -v claude >/dev/null 2>&1 && HAVE_CLAUDE=1
  note "claude (for MCP registration): $([ "$HAVE_CLAUDE" -eq 1 ] && echo found || echo 'not found')"
  HAVE_BREW=0; command -v brew >/dev/null 2>&1 && HAVE_BREW=1
  HAVE_APT=0; command -v apt-get >/dev/null 2>&1 && HAVE_APT=1
  note "package managers: brew=$HAVE_BREW apt=$HAVE_APT (used only if you ask for a PostgreSQL install)"

  PG_SEEN=""
  if command -v psql >/dev/null 2>&1; then PG_SEEN="client"; fi
  if command -v pg_isready >/dev/null 2>&1 && pg_isready -q -h localhost -p 5432 2>/dev/null; then PG_SEEN="server"; fi
  case "$PG_SEEN" in
    server) note "PostgreSQL: a server answers on localhost:5432" ;;
    client) note "PostgreSQL: client tools found, no server answering on localhost:5432" ;;
    *) note "PostgreSQL: not found" ;;
  esac
}

# ---------------------------------------------------------------------------------------------------------------
# 2. the wizard
wizard() {
  step "2. Questions"
  [ "$YES" -eq 1 ] && note "--yes: using the options given and the defaults"

  if [ -z "$PG_MODE" ]; then
    if [ "$YES" -eq 0 ]; then
      say "" >&2
      say "Storage. SQLite needs nothing and is right for one user. PostgreSQL (optionally with TimescaleDB for the" >&2
      say "prices) is for several users or larger data." >&2
      if yesno "Use PostgreSQL?" n; then
        menu "Do you already have a PostgreSQL server?" \
          "Yes, I have one (I will give you its address and login)" \
          "No, install one on this machine"
        if [ "$REPLY" = 1 ]; then PG_MODE=existing; else PG_MODE=install; fi
      else
        PG_MODE=no
      fi
    else
      PG_MODE=no
    fi
  fi
  case "$PG_MODE" in no|existing|install) ;; *) die "--postgres must be no, existing or install" ;; esac

  if [ "$PG_MODE" = install ]; then
    case "$OS" in
      macos) [ "$HAVE_BREW" -eq 1 ] || die "installing PostgreSQL on macOS needs Homebrew (https://brew.sh); install it or choose 'existing'" ;;
      *) [ "$HAVE_APT" -eq 1 ] || die "automatic PostgreSQL install supports apt (Debian/Ubuntu/WSL2) and Homebrew; install it yourself and choose 'existing'" ;;
    esac
    PG_HOST="localhost"; PG_PORT="5432"; PG_USER="${PG_USER:-findaemon}"
  fi

  if [ "$PG_MODE" = existing ]; then
    [ -n "$PG_HOST" ] || { ask "PostgreSQL host:" "localhost"; PG_HOST="$REPLY"; }
    [ -n "$PG_PORT" ] || { ask "PostgreSQL port:" "5432"; PG_PORT="$REPLY"; }
    [ -n "$PG_USER" ] || { ask "PostgreSQL user (it should be allowed to create databases):" "findaemon"; PG_USER="$REPLY"; }
    PG_PASS="${INFRA_PG_PASSWORD:-}"
    if [ -z "$PG_PASS" ]; then ask_secret "Password for $PG_USER (hidden):"; PG_PASS="$REPLY"; fi
    [ -n "$PG_PASS" ] || die "a password is needed (INFRA_PG_PASSWORD or the prompt)"
    if [ "$YES" -eq 0 ]; then
      ask "Database name for DataFeeder:" "$PG_DB_DF"; PG_DB_DF="$REPLY"
      ask "Database name for NewsFeeder:" "$PG_DB_NF"; PG_DB_NF="$REPLY"
    fi
  fi
  if [ "$PG_MODE" != no ] && [ -z "$TSDB" ]; then
    if yesno "Enable TimescaleDB for the prices? (the server must already have the extension; not installed by this script)" n; then TSDB=1; else TSDB=0; fi
  fi
  [ "$PG_MODE" = no ] && TSDB=0

  if [ "$YES" -eq 0 ]; then
    say "" >&2
    say "Locations. Press Enter to accept each default." >&2
    ask "Folder for DataFeeder and NewsFeeder:" "$FEEDERS_DIR"; FEEDERS_DIR="$(expand "$REPLY")"
    ask "Folder for agentic_trading:" "$TRADING_DIR"; TRADING_DIR="$(expand "$REPLY")"
    ask "Folder for the feeders' data:" "$FD_HOME"; FD_HOME="$(expand "$REPLY")"
    ask "Trading system home:" "$TRADING_HOME_DIR"; TRADING_HOME_DIR="$(expand "$REPLY")"

    say "" >&2
    say "Bearer tokens. One name is used on BOTH feeders (each feeder makes its own secret under that name, because" >&2
    say "they do not accept each other's tokens). The trading system gets its own price token as well." >&2
    ask "Token name for the agents:" "$TOKEN_NAME"; TOKEN_NAME="$REPLY"
    if [ -z "$CONTACT" ]; then
      ask "Your e-mail for the feeders' User-Agent (SEC asks for one; empty = skip):" ""; CONTACT="$REPLY"
    fi
    say "" >&2
    say "What to collect. Nothing is chosen for you; leave these empty to decide later with the feeders' own commands." >&2
    if yesno "Enter providers, sources, domains and symbols now?" n; then
      ask "DataFeeder: domains to reach (host names, space separated):" ""; DF_DOMAINS="$REPLY"
      ask "DataFeeder: providers as NAME:SECONDS[:BACKFILL_DAYS]:" ""; DF_PROVIDERS="$REPLY"
      ask "DataFeeder: symbols to collect:" ""; DF_SYMS="$REPLY"
      ask "NewsFeeder: domains to reach:" ""; NF_DOMAINS="$REPLY"
      ask "NewsFeeder: sources as NAME:SECONDS:" ""; NF_SOURCES="$REPLY"
      ask "NewsFeeder: symbols to watch (SYMBOL or SYMBOL:Company):" ""; NF_WATCH="$REPLY"
    fi
    say "" >&2
    if [ -z "$START" ]; then if yesno "Start both feeder daemons at the end?" n; then START=1; else START=0; fi; fi
    if [ -z "$REGMCP" ]; then
      if [ "$HAVE_CLAUDE" -eq 1 ]; then
        if yesno "Register both feeders' MCP servers with Claude Code?" n; then REGMCP=1; else REGMCP=0; fi
      else REGMCP=0; fi
    fi
  fi
  START="${START:-0}"; REGMCP="${REGMCP:-0}"

  case "$TOKEN_NAME" in [a-z]*) ;; *) die "token name must start with a lowercase letter" ;; esac
  if printf '%s' "$TOKEN_NAME" | grep -qE '[^a-z0-9_-]'; then die "token name: lowercase letters, digits, - and _ only"; fi
  case "$INSTANCE" in paper|live) ;; *) die "--instance must be paper or live" ;; esac
  if [ "$PG_MODE" != no ]; then
    local v
    for v in "$PG_USER" "$PG_DB_DF" "$PG_DB_NF"; do
      printf '%s' "$v" | grep -qE '^[a-z_][a-z0-9_]{0,62}$' || die "PostgreSQL role and database names: lowercase letters, digits and _ only (got '$v')"
    done
    printf '%s' "$PG_PORT" | grep -qE '^[0-9]+$' || die "PostgreSQL port must be a number"
  fi
}

summary() {
  step "3. Plan"
  note "DataFeeder    $([ $SKIP_DF -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/DataFeeder   data: $FD_HOME/datafeeder")"
  note "NewsFeeder    $([ $SKIP_NF -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/NewsFeeder   data: $FD_HOME/newsfeeder")"
  note "agentic_trading  $([ $SKIP_TR -eq 1 ] && echo skipped || echo "$TRADING_DIR   home: $TRADING_HOME_DIR   instance: $INSTANCE")"
  case "$PG_MODE" in
    no) note "storage: SQLite" ;;
    existing) note "storage: PostgreSQL server $PG_HOST:$PG_PORT as $PG_USER (databases $PG_DB_DF, $PG_DB_NF)$([ "$TSDB" = 1 ] && echo ' + TimescaleDB')" ;;
    install) note "storage: PostgreSQL installed here, role $PG_USER on localhost (databases $PG_DB_DF, $PG_DB_NF)$([ "$TSDB" = 1 ] && echo ' + TimescaleDB')" ;;
  esac
  note "Bearer token '$TOKEN_NAME' on both feeders (files under <data home>/secrets/, mode 600, never shown)"
  note "trading price token 'trading': $TRADING_HOME_DIR/secrets/datafeeder.token"
  note "start daemons: $([ "$START" = 1 ] && echo yes || echo no)   register MCP: $([ "$REGMCP" = 1 ] && echo yes || echo no)"
  [ "$DRY" -eq 1 ] && note "dry run: nothing will change"
  if [ "$YES" -eq 0 ]; then yesno "Go ahead?" y || die "cancelled; nothing was changed"; fi
}

# ---------------------------------------------------------------------------------------------------------------
# 4. PostgreSQL: install (if asked) and write the connection strings to private temp files
dsn_file() {  # dsn_file FILE DBNAME  (password comes from PG_PASS in the environment of the python call only)
  ( umask 077; : > "$1" )
  INFRA_U="$PG_USER" INFRA_P="$PG_PASS" INFRA_H="$PG_HOST" INFRA_N="$PG_PORT" INFRA_D="$2" "$PY" -c '
import os, urllib.parse as u
q = lambda k: u.quote(os.environ[k], safe="")
print("postgresql://%s:%s@%s:%s/%s" % (q("INFRA_U"), q("INFRA_P"), os.environ["INFRA_H"], os.environ["INFRA_N"], q("INFRA_D")))
' > "$1"
  chmod 600 "$1"
}

pg_prepare() {
  [ "$PG_MODE" = no ] && return 0
  step "4. PostgreSQL"
  if [ "$PG_MODE" = install ]; then
    PG_PASS="$("$PY" -c 'import secrets; print(secrets.token_urlsafe(24))')"
    local sql="SELECT format('%s ROLE %I LOGIN CREATEDB PASSWORD %L', CASE WHEN EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$PG_USER') THEN 'ALTER' ELSE 'CREATE' END, '$PG_USER', '$PG_PASS') \\gexec"
    case "$OS" in
      macos)
        note "Homebrew: brew install postgresql@16, then brew services start postgresql@16"
        run brew install postgresql@16
        run brew services start postgresql@16
        if [ "$DRY" -eq 0 ]; then
          PATH="$(brew --prefix postgresql@16)/bin:$PATH"; export PATH
          wait_pg
          echo "+ psql -d postgres   (role $PG_USER created or its password reset; SQL on stdin)"
          printf '%s\n' "$sql" | psql -q -d postgres -v ON_ERROR_STOP=1 >/dev/null
        fi ;;
      *)
        note "This needs administrator rights. It will run, in this order:"
        note "  sudo apt-get install -y postgresql postgresql-contrib"
        [ "$OS" = wsl2 ] && note "  sudo service postgresql start"
        note "  sudo -u postgres psql   (to create the role $PG_USER)"
        if [ "$YES" -eq 0 ] && ! yesno "Run these with sudo?" n; then
          die "not run. Install PostgreSQL yourself and re-run with --postgres existing"
        fi
        run sudo apt-get install -y postgresql postgresql-contrib
        [ "$OS" = wsl2 ] && run sudo service postgresql start
        if [ "$DRY" -eq 0 ]; then
          wait_pg
          echo "+ sudo -u postgres psql -d postgres   (role $PG_USER created or its password reset; SQL on stdin)"
          printf '%s\n' "$sql" | sudo -u postgres psql -q -d postgres -v ON_ERROR_STOP=1 >/dev/null
        fi ;;
    esac
  fi
  if [ "$DRY" -eq 0 ]; then
    dsn_file "$WORK/df.dsn" "$PG_DB_DF"
    dsn_file "$WORK/nf.dsn" "$PG_DB_NF"
  fi
  PG_PASS=""
  if [ "$TSDB" = 1 ]; then note "TimescaleDB: the extension is created only if the server provides it (it is not installed here)"; fi
}

wait_pg() {
  local i=0
  while [ $i -lt 30 ]; do
    if pg_isready -q -h localhost -p 5432 2>/dev/null; then return 0; fi
    sleep 1; i=$((i + 1))
  done
  die "PostgreSQL did not answer on localhost:5432 within 30 s"
}

# ---------------------------------------------------------------------------------------------------------------
# 5. clone, install and set up each project
clone_if_missing() {  # clone_if_missing NAME URL DIR
  if [ -d "$3/.git" ] || [ -f "$3/install.sh" ]; then note "$1: already at $3 (kept)"; return 0; fi
  [ -e "$3" ] && die "$3 exists but is not a $1 checkout; move it or choose another folder"
  run mkdir -p "$(dirname "$3")"
  run git clone "$2" "$3" || die "could not clone $2 (a private repository needs 'gh auth login' or an SSH key first)"
}

must_have() {  # must_have FILE  (not enforced in a dry run, where nothing was cloned)
  if [ "$DRY" -eq 0 ] && [ ! -e "$1" ]; then die "$1 is missing"; fi
}

setup_feeder() {  # setup_feeder NAME DIR HOMEDIR DSNFILE KIND(data|news)
  local name="$1" dir="$2" home="$3" dsn="$4" kind="$5"
  step "$name"
  clone_if_missing "$name" "$([ "$kind" = data ] && echo "$URL_DF" || echo "$URL_NF")" "$dir"
  must_have "$dir/install.sh"
  local inst=(); [ "$PG_MODE" != no ] && inst+=(--with-postgres)
  must_have "$dir/install.sh"
  run "$dir/install.sh" ${inst[@]+"${inst[@]}"}

  local args=(--non-interactive --home "$home" --token-name "$TOKEN_NAME" --token-file "$home/secrets/$TOKEN_NAME.token")
  if [ "$PG_MODE" != no ]; then
    args+=(--backend postgres --pg-dsn-file "$dsn" --pg-create-database)
    [ "$kind" = data ] && [ "$TSDB" = 1 ] && args+=(--pg-timescaledb)
  else
    args+=(--backend sqlite)
  fi
  [ -n "$CONTACT" ] && args+=(--contact "$CONTACT")
  local d
  if [ "$kind" = data ]; then
    for d in ${DF_DOMAINS:-}; do args+=(--allow-domain "$d"); done
    for d in ${DF_PROVIDERS:-}; do args+=(--enable-provider "$d"); done
    for d in ${DF_SYMS:-}; do args+=(--watch "$d"); done
  else
    for d in ${NF_DOMAINS:-}; do args+=(--allow-domain "$d"); done
    for d in ${NF_SOURCES:-}; do args+=(--enable-source "$d"); done
    for d in ${NF_WATCH:-}; do args+=(--watch "$d"); done
  fi
  [ "$START" = 1 ] && args+=(--start)
  [ "$REGMCP" = 1 ] && args+=(--register-mcp-run)
  must_have "$dir/setup.sh"
  run "$dir/setup.sh" "${args[@]}"
}

setup_trading() {
  step "agentic_trading"
  clone_if_missing agentic_trading "$URL_TR" "$TRADING_DIR"
  must_have "$TRADING_DIR/install.sh"
  run "$TRADING_DIR/install.sh" --yes

  # trading finds the feeders and their data homes through these variables
  export DATAFEEDER_BIN="$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder"
  export NEWSFEEDER_BIN="$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder"
  export FINDAEMON_HOME="$FD_HOME"
  export TRADING_HOME="$TRADING_HOME_DIR"
  run "$TRADING_DIR/bin/trading" init --instance "$INSTANCE"

  local tok="$TRADING_HOME_DIR/secrets/datafeeder.token"
  if [ "$SKIP_DF" -eq 1 ]; then
    note "price token skipped (DataFeeder skipped)"
  elif [ -e "$tok" ]; then
    note "price token: $tok already exists (kept; use 'tokens rotate' to renew)"
  else
    run mkdir -p "$TRADING_HOME_DIR/secrets"
    run "$TRADING_DIR/bin/trading" data tokens create trading --file "$tok"
  fi
  run "$TRADING_DIR/bin/trading" doctor || note "doctor reported problems: read them above (a fresh install usually lacks data until the feeders collect)"
}

finish() {
  step "Done"
  say "   Bearer tokens (never printed):"
  [ $SKIP_DF -eq 0 ] && say "     DataFeeder  $TOKEN_NAME   $FD_HOME/datafeeder/secrets/$TOKEN_NAME.token"
  [ $SKIP_NF -eq 0 ] && say "     NewsFeeder  $TOKEN_NAME   $FD_HOME/newsfeeder/secrets/$TOKEN_NAME.token"
  [ $SKIP_TR -eq 0 ] && say "     trading     trading   $TRADING_HOME_DIR/secrets/datafeeder.token   (reads prices)"
  say "   Use one as:  curl -H \"Authorization: Bearer \$(cat FILE)\" http://127.0.0.1:8703/v1/health   (8701 for news)"
  if [ "$FD_HOME" != "$HOME/.findaemon" ] || [ "$TRADING_HOME_DIR" != "$HOME/.trading" ] || [ "$FEEDERS_DIR" != "$HOME/FinnancialDaemon" ]; then
    say ""
    say "   You chose non-default folders. Add these to your shell profile so trading finds them:"
    say "     export FINDAEMON_HOME=\"$FD_HOME\""
    say "     export TRADING_HOME=\"$TRADING_HOME_DIR\""
    say "     export DATAFEEDER_BIN=\"$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder\""
    say "     export NEWSFEEDER_BIN=\"$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder\""
  fi
  say ""
  say "   Next:"
  say "     - choose what to collect (nothing is enabled): datafeeder providers list / newsfeeder sources list"
  say "     - start everything:  $TRADING_DIR/bin/trading start data ; $TRADING_DIR/bin/trading start feeds"
  say "     - the engine and the IBKR paper link are not part of this installer: see $TRADING_DIR/README.md"
  say "     - re-run ./setup.sh any time: it keeps what exists"
}

# ---------------------------------------------------------------------------------------------------------------
detect
wizard
summary
pg_prepare
[ $SKIP_DF -eq 0 ] && setup_feeder DataFeeder "$FEEDERS_DIR/DataFeeder" "$FD_HOME/datafeeder" "$WORK/df.dsn" data
[ $SKIP_NF -eq 0 ] && setup_feeder NewsFeeder "$FEEDERS_DIR/NewsFeeder" "$FD_HOME/newsfeeder" "$WORK/nf.dsn" news
[ $SKIP_TR -eq 0 ] && setup_trading
finish
