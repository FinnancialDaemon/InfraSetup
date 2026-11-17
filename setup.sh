#!/usr/bin/env bash
# InfraSetup: one guided installer for the whole FinnancialDaemon system.
#   DataFeeder (prices) + NewsFeeder (news) + EventHub (events, push) + Analysts (theses, waker) + agentic_trading (engine, agents)
#   (the Registrar is not built yet: see the placeholder in the code)
#
# It detects the machine, asks what you want (SQLite or PostgreSQL/TimescaleDB, where things go, the Bearer token
# name), prepares the environment, clones what is missing, runs each project's own install.sh and setup.sh, creates the
# Bearer tokens for the feeders, EventHub (a publish token per feeder, a consumer token for trading) and trading, and finishes with `bin/trading doctor`.
#
# On Ubuntu 22.04/24.04 `--profile server` (or --server) is the server path: apt prerequisites, PostgreSQL + TimescaleDB, least-privilege
# roles from the projects' DBA scripts, a service account, systemd units, backups, verify. Every sudo step is shown first and runs
# only on your approval. The functions for it are in deploy/ubuntu.sh.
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
  --feeders-dir DIR     DataFeeder, NewsFeeder and EventHub checkouts   (default: ~/FinnancialDaemon)
  --trading-dir DIR     agentic_trading checkout                  (default: ~/agentic_trading)
  --findaemon-home DIR  feeders' data homes: DIR/datafeeder, DIR/newsfeeder,
                        DIR/eventhub   (default: ~/.findaemon)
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
  --token-name NAME     name of the Bearer token for the agents, created on both feeders (default: agents)
  --contact EMAIL       e-mail sent in the feeders' User-Agent
  --start               start the feeder and EventHub daemons at the end
  --register-mcp        register the feeders' and EventHub's MCP servers with Claude Code (EventHub's read-only mcp token is created first) (needs `claude` on PATH)
  --skip PART           datafeeder, newsfeeder, eventhub, analysts or trading (repeatable)
Ubuntu server (22.04/24.04; see docs/deploy_ubuntu.md)
  --profile server      the bundle: --server, PostgreSQL + TimescaleDB installed here, all five projects, systemd units (started),
                        backups and a final verify. Still needs --backup-dir; every sudo step is shown and approved
  --server              the server path alone: service account, data under /var/lib/findaemon, code under /opt/findaemon, roles by
                        the DBA scripts (with --postgres install), no Claude Code step
  --systemd             install and enable the systemd units (asks; default off); started only with --start
  --service-user NAME   the non-login account the services run as   (default: findaemon)
  --approve-sudo        let --yes run the sudo steps (you read them with --dry-run first); without it --yes refuses them
  --allow-deadsnakes    Ubuntu 22.04: allow the deadsnakes PPA for Python 3.12 (otherwise asked, or refused with --yes)
  --backup-dir DIR      where nightly backups go (required for backups, no default); --backup-calendar EXPR (default: *-*-* 03:15:00)
  --offbox-cmd CMD      run after each local backup, e.g. an rclone or scp command (no default; stored in /etc/findaemon/offbox.cmd)
  --scan-calendar EXPR  systemd OnCalendar for `analysts waker scan` (no default; empty = no scan timer)
  --token-check-days N  daily check that no token expires within N days (no default; empty = no check)
  --register-opencode   run deploy/opencode/gen_opencode_config.sh (OpenCode config; server path). It needs your endpoint, key file and
                        operator model: --oc endpoint-url URL --oc key-file FILE --oc model-operator NAME (asked when missing; no defaults).
                        Other generator options pass through the same way: --oc model-coder X, --oc analyst-prompt FILE, ... (see its --help)
  --verify              only run deploy/verify.sh (services, health, roles, Postgres + Timescale test suites on <db>_test)
  uninstall | --remove-systemd   stop and disable the units and remove their files; data, users and backups are never touched
Mode
  --yes                 ask nothing: use the options above and the defaults (SQLite, no clones skipped)
  --dry-run             print every step, change nothing
  -h, --help            this text

Repository URLs can be overridden with DATAFEEDER_URL, NEWSFEEDER_URL, EVENTHUB_URL, ANALYSTS_URL and TRADING_URL.
EventHub is SQLite only (no PostgreSQL step); it listens on 8704 (8804 for an instance named live).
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
SKIP_DF=0; SKIP_NF=0; SKIP_EH=0; SKIP_TR=0; SKIP_AN=0
YES=0; DRY=0
PROFILE=""; SERVER=0; SYSTEMD=0; MODE=install; SVC_USER="findaemon"; APPROVE_SUDO=0; ALLOW_DEADSNAKES=0
OC_ARGS=()
BACKUP_DIR=""; BACKUP_CAL="*-*-* 03:15:00"; OFFBOX_CMD=""; SCAN_CAL=""; TOKEN_DAYS=""; REGOC=0
FEEDERS_SET=0; HOME_SET=0; TRHOME_SET=0; VERIFY_END=0; HAVE_SYSTEMD=0; PY_FOUND=1
VERIFY_ARGS_SKIP=""
DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/deploy"
URL_AN="${ANALYSTS_URL:-https://github.com/FinnancialDaemon/Analysts.git}"
# Registrar: NOT BUILT. When it exists it becomes a sixth project here (URL_RG, clone, install.sh, setup.sh, a read token).
# Nothing is cloned or created for it today.
URL_DF="${DATAFEEDER_URL:-https://github.com/FinnancialDaemon/DataFeeder.git}"
URL_NF="${NEWSFEEDER_URL:-https://github.com/FinnancialDaemon/NewsFeeder.git}"
URL_EH="${EVENTHUB_URL:-https://github.com/FinnancialDaemon/EventHub.git}"
URL_TR="${TRADING_URL:-https://github.com/bsdero/agentic_trading.git}"

uname_s() { printf '%s' "${INFRA_UNAME_S:-$(uname -s)}"; }   # INFRA_UNAME_S: for the tests only
die()  { echo "error: $*" >&2; exit 1; }
need() { [ $# -ge 2 ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --feeders-dir) need "$@"; FEEDERS_DIR="$2"; FEEDERS_SET=1; shift ;;
    --trading-dir) need "$@"; TRADING_DIR="$2"; shift ;;
    --findaemon-home) need "$@"; FD_HOME="$2"; HOME_SET=1; shift ;;
    --trading-home) need "$@"; TRADING_HOME_DIR="$2"; TRHOME_SET=1; shift ;;
    --profile) need "$@"; [ "$2" = server ] || die "--profile takes: server"; PROFILE=server; shift ;;
    --server) SERVER=1 ;;
    --systemd) SYSTEMD=1 ;;
    --service-user) need "$@"; SVC_USER="$2"; shift ;;
    --approve-sudo) APPROVE_SUDO=1 ;;
    --allow-deadsnakes) ALLOW_DEADSNAKES=1 ;;
    --backup-dir) need "$@"; BACKUP_DIR="$2"; shift ;;
    --backup-calendar) need "$@"; BACKUP_CAL="$2"; shift ;;
    --offbox-cmd) need "$@"; OFFBOX_CMD="$2"; shift ;;
    --scan-calendar) need "$@"; SCAN_CAL="$2"; shift ;;
    --token-check-days) need "$@"; TOKEN_DAYS="$2"; shift ;;
    --register-opencode) REGOC=1 ;;
    --oc) [ $# -ge 3 ] || die "--oc takes FLAG VALUE (e.g. --oc endpoint-url https://host/v1)"
      case "$2" in endpoint-url|key-file|provider-id|model-operator|model-coder|model-reviewer|model-tester|model-researcher|model-analyst|analyst-prompt|model-counsel|counsel-prompt|provider2-id|endpoint2-url|key2-file|instance|out-dir) ;;
        *) die "--oc: unknown generator option '$2'" ;; esac
      OC_ARGS+=("--$2" "$3"); REGOC=1; shift 2 ;;
    --verify) MODE=verify ;;
    uninstall|--remove-systemd) MODE=remove ;;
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
      case "$2" in datafeeder) SKIP_DF=1 ;; newsfeeder) SKIP_NF=1 ;; eventhub) SKIP_EH=1 ;; trading) SKIP_TR=1 ;; analysts) SKIP_AN=1 ;;
        *) die "--skip takes datafeeder, newsfeeder, eventhub, analysts or trading" ;; esac; shift ;;
    --yes|--non-interactive) YES=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# the server profile is a bundle the person chose by name; each piece is still shown in the plan and asked about before sudo
if [ "$PROFILE" = server ]; then
  SERVER=1; SYSTEMD=1; VERIFY_END=1; START=1; TSDB=1; REGMCP=0
  [ -z "$PG_MODE" ] && PG_MODE=install
  [ "$PG_MODE" = install ] || die "--profile server installs PostgreSQL here: drop --postgres $PG_MODE"
fi
if [ "$PG_MODE" = install ]; then   # on Linux the installed server comes with the service account and the DBA-script roles
  [ "$(uname_s)" = Linux ] && SERVER=1
fi
if [ "$SYSTEMD" = 1 ] && [ "$SERVER" = 0 ]; then die "--systemd belongs to the server path: add --server (or --profile server)"; fi
if [ "$SERVER" = 1 ]; then
  [ "$FEEDERS_SET" = 1 ] || FEEDERS_DIR="/opt/findaemon"
  [ "$HOME_SET" = 1 ] || FD_HOME="/var/lib/findaemon"
  [ "$TRHOME_SET" = 1 ] || TRADING_HOME_DIR="$FD_HOME/trading"
  [ "$TRADING_DIR" = "$HOME/agentic_trading" ] && TRADING_DIR="$FEEDERS_DIR/agentic_trading"
  REGMCP=0   # no Claude Code on the server: no `claude mcp add`, no --register-mcp-run (OpenCode: --register-opencode)
fi
printf '%s' "$SVC_USER" | grep -qE '^[a-z_][a-z0-9_-]{0,31}$' || die "--service-user: a plain lowercase account name"
for v in "$BACKUP_CAL" "$SCAN_CAL"; do
  [ -z "$v" ] || printf '%s' "$v" | grep -qE '^[-A-Za-z0-9 :*,./~]*$' || die "calendar expressions: letters, digits, space and : * , . / ~ - only"
done
case "$TOKEN_DAYS" in ''|*[!0-9]*) [ -z "$TOKEN_DAYS" ] || die "--token-check-days takes a number" ;; esac
case "$BACKUP_DIR" in ''|/*) ;; *) die "--backup-dir must be an absolute path" ;; esac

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

# shellcheck source=deploy/ubuntu.sh
. "$DEPLOY_DIR/ubuntu.sh"

# the two modes that are not an install
if [ "$MODE" = remove ]; then
  server_remove
  exit 0
fi
if [ "$MODE" = verify ]; then
  va=(--home "$FD_HOME" --code-dir "$FEEDERS_DIR" --user "$SVC_USER")
  [ $SKIP_DF -eq 1 ] && va+=(--skip datafeeder); [ $SKIP_NF -eq 1 ] && va+=(--skip newsfeeder)
  [ $SKIP_EH -eq 1 ] && va+=(--skip eventhub); [ $SKIP_AN -eq 1 ] && va+=(--skip analysts)
  echo "+ $DEPLOY_DIR/verify.sh ${va[*]}"
  [ "$DRY" -eq 1 ] && exit 0
  exec "$DEPLOY_DIR/verify.sh" "${va[@]}"
fi

# ---------------------------------------------------------------------------------------------------------------
# 1. detect the environment
detect() {
  step "1. This machine"
  case "$(uname_s)" in
    Darwin) OS=macos ;;
    Linux) if grep -qi microsoft /proc/version 2>/dev/null; then OS=wsl2; else OS=linux; fi ;;
    *) die "unsupported system $(uname_s); use macOS, Linux or WSL2" ;;
  esac
  note "system: $OS ($(uname -m))"
  if [ "$SERVER" = 1 ]; then
    case "$OS" in linux|wsl2) ;; *) die "the server path is for Ubuntu Linux" ;; esac
    detect_ubuntu
  fi

  PY=""
  if command -v python3.12 >/dev/null 2>&1; then PY="$(command -v python3.12)"; fi
  if [ -z "$PY" ] && command -v python3 >/dev/null 2>&1 \
     && python3 -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 12) else 1)' 2>/dev/null; then
    PY="$(command -v python3)"
  fi
  if [ -z "$PY" ] && [ "$SERVER" = 1 ]; then
    PY_FOUND=0; PY=python3.12
    note "python 3.12: not found; the apt step below installs it"
  elif [ -z "$PY" ]; then
    case "$OS" in
      macos) hint="brew install python@3.12" ;;
      *) hint="sudo apt install python3.12 python3.12-venv" ;;
    esac
    die "Python 3.12 was not found. Install it yourself ($hint) and run this again."
  fi
  [ "$PY_FOUND" = 1 ] && note "python 3.12: $PY"

  if [ -n "${TRADING_HOME:-}" ]; then
    note "WARNING: TRADING_HOME is set in this shell ($TRADING_HOME) and will be used as the trading home."
    note "         If that is an old scratch folder, run 'unset TRADING_HOME' or pass --trading-home."
  fi
  if command -v git >/dev/null 2>&1; then note "git: found"
  elif [ "$SERVER" = 1 ]; then note "git: not found; the apt step below installs it"
  else die "git was not found; install it first"; fi
  HAVE_CLAUDE=0
  if [ "$SERVER" = 1 ]; then
    note "MCP: this server path never uses Claude Code (use --register-opencode for OpenCode)"
  else
    command -v claude >/dev/null 2>&1 && HAVE_CLAUDE=1
    note "claude (for MCP registration): $([ "$HAVE_CLAUDE" -eq 1 ] && echo found || echo 'not found')"
  fi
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

  if [ "$SERVER" = 0 ] && [ "$OS" = linux ] && [ -r /etc/os-release ] && grep -q '^ID=ubuntu' /etc/os-release; then
    say "" >&2
    say "This is Ubuntu. For a server (PostgreSQL + TimescaleDB, service account, systemd, backups) run: ./setup.sh --profile server --dry-run  (docs/deploy_ubuntu.md)" >&2
  fi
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
  [ "$SERVER" = 1 ] && [ "$PG_MODE" = existing ] && die "the server path makes its roles with the DBA scripts on a PostgreSQL it installs: use --postgres install (or no); for an existing server run without --server"

  if [ "$PG_MODE" = install ]; then
    case "$OS" in
      linux|wsl2) [ "$SERVER" = 1 ] || die "internal: installing PostgreSQL on Linux goes through the server path" ;;
      macos) [ "$HAVE_BREW" -eq 1 ] || die "installing PostgreSQL on macOS needs Homebrew (https://brew.sh); install it or choose 'existing'" ;;
    esac
    PG_HOST="localhost"; PG_PORT="5432"
    if [ "$SERVER" = 1 ]; then PG_USER=""; else PG_USER="${PG_USER:-findaemon}"; fi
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
    if [ "$SERVER" = 1 ]; then
      if yesno "Install and enable TimescaleDB for the prices (timescaledb apt repository, shown and approved before use)?" n; then TSDB=1; else TSDB=0; fi
    elif yesno "Enable TimescaleDB for the prices? (the server must already have the extension; not installed by this script)" n; then TSDB=1; else TSDB=0; fi
  fi
  [ "$PG_MODE" = no ] && TSDB=0

  if [ "$SERVER" = 1 ] && [ "$YES" -eq 0 ]; then
    say "" >&2
    say "Server. Services run as the account '$SVC_USER'; code goes under $FEEDERS_DIR, data under $FD_HOME." >&2
    if [ "$SYSTEMD" = 0 ] && [ "$HAVE_SYSTEMD" = 1 ]; then if yesno "Install systemd units (enabled, started only if you ask)?" n; then SYSTEMD=1; fi; fi
    if [ -z "$BACKUP_DIR" ]; then ask "Backup directory (absolute path, empty = no backups; there is no default):" ""; BACKUP_DIR="$REPLY"; fi
    if [ -n "$BACKUP_DIR" ] && [ -z "$OFFBOX_CMD" ]; then ask "Off-box copy command run after each backup (empty = none; e.g. an rclone or scp command):" ""; OFFBOX_CMD="$REPLY"; fi
    if [ -z "$SCAN_CAL" ] && [ $SKIP_AN -eq 0 ]; then ask "When should the Analysts daily scan be requested? systemd OnCalendar text (empty = no scan timer):" ""; SCAN_CAL="$REPLY"; fi
    if [ -z "$TOKEN_DAYS" ]; then ask "Warn when a token expires within how many days? (empty = no token check):" ""; TOKEN_DAYS="$REPLY"; fi
    if [ "$REGOC" = 0 ]; then if yesno "Write the OpenCode config (deploy/opencode/gen_opencode_config.sh)?" n; then REGOC=1; fi; fi
  fi
  if [ "$YES" -eq 0 ]; then
    say "" >&2
    say "Locations. Press Enter to accept each default." >&2
    ask "Folder for DataFeeder, NewsFeeder, EventHub and Analysts:" "$FEEDERS_DIR"; FEEDERS_DIR="$(expand "$REPLY")"
    ask "Folder for agentic_trading:" "$TRADING_DIR"; TRADING_DIR="$(expand "$REPLY")"
    ask "Folder for the data of the feeders and EventHub:" "$FD_HOME"; FD_HOME="$(expand "$REPLY")"
    ask "Trading system home:" "$TRADING_HOME_DIR"; TRADING_HOME_DIR="$(expand "$REPLY")"

    say "" >&2
    say "Bearer tokens (Analysts gets its own read tokens). One name is used on both feeders (each makes its own secret under that name, because they do not" >&2
    say "accept each other's tokens). EventHub gets a publish token per feeder, and trading gets its own price token and" >&2
    say "event token." >&2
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
      ask "NewsFeeder: shipped example sources as LIST:SECONDS, LIST = names, numbers or 'all' (see: newsfeeder sources examples), one interval each:" ""; NF_PICK="$REPLY"
      if [ -n "$NF_PICK" ] && yesno "NewsFeeder: also allow the hosts those example sources fetch from?" n; then NF_ALLOW_SRC=1; fi
      ask "NewsFeeder: symbols to watch (SYMBOL or SYMBOL:Company):" ""; NF_WATCH="$REPLY"
      ask "EventHub: symbols to watch:" ""; EH_WATCH="$REPLY"
    fi
    say "" >&2
    if [ -z "$START" ]; then if yesno "Start the feeder and EventHub daemons at the end?" n; then START=1; else START=0; fi; fi
    if [ -z "$REGMCP" ]; then
      if [ "$SERVER" = 1 ]; then REGMCP=0
      elif [ "$HAVE_CLAUDE" -eq 1 ]; then
        if yesno "Register the feeders' and EventHub's MCP servers with Claude Code?" n; then REGMCP=1; else REGMCP=0; fi
      else REGMCP=0; fi
    fi
  fi
  START="${START:-0}"; REGMCP="${REGMCP:-0}"
  if [ "$REGOC" = 1 ]; then oc_require; fi
  [ "$SERVER" = 1 ] && REGMCP=0
  if [ "$SERVER" = 1 ]; then
    [ "$SYSTEMD" = 0 ] || [ "$HAVE_SYSTEMD" = 1 ] || [ "$DRY" = 1 ] || die "systemd is not running on this machine, so --systemd cannot be used"
    if [ -n "$BACKUP_DIR" ]; then case "$BACKUP_DIR" in /home/*|/root/*) [ "$SYSTEMD" = 0 ] || die "the backup unit runs with ProtectHome=yes: choose a --backup-dir outside /home (e.g. /srv/findaemon-backup or a mounted disk)" ;; esac; fi
    [ -z "$OFFBOX_CMD" ] || [ -n "$BACKUP_DIR" ] || die "--offbox-cmd needs --backup-dir"
    [ "$SYSTEMD" = 1 ] || [ -z "$BACKUP_DIR$SCAN_CAL$TOKEN_DAYS" ] || note "backup/scan/token-check timers need the systemd units: they are not installed without --systemd"
    if [ "$PROFILE" = server ] && [ -z "$BACKUP_DIR" ]; then die "--profile server includes backups: give --backup-dir DIR (there is no default location)"; fi
  fi

  case "$TOKEN_NAME" in [a-z]*) ;; *) die "token name must start with a lowercase letter" ;; esac
  if printf '%s' "$TOKEN_NAME" | grep -qE '[^a-z0-9_-]'; then die "token name: lowercase letters, digits, - and _ only"; fi
  case "$INSTANCE" in paper|live) ;; *) die "--instance must be paper or live" ;; esac
  if [ "$PG_MODE" != no ]; then
    local v
    for v in "${PG_USER:-findaemon}" "$PG_DB_DF" "$PG_DB_NF"; do
      printf '%s' "$v" | grep -qE '^[a-z_][a-z0-9_]{0,62}$' || die "PostgreSQL role and database names: lowercase letters, digits and _ only (got '$v')"
    done
    printf '%s' "$PG_PORT" | grep -qE '^[0-9]+$' || die "PostgreSQL port must be a number"
  fi
}

summary() {
  step "3. Plan"
  [ "$SERVER" = 1 ] && note "SERVER path: Ubuntu $UB_VERSION; services run as '$SVC_USER'; every sudo/apt step is listed and asked before it runs (--dry-run lists them without running)"
  note "DataFeeder    $([ $SKIP_DF -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/DataFeeder   data: $FD_HOME/datafeeder")"
  note "NewsFeeder    $([ $SKIP_NF -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/NewsFeeder   data: $FD_HOME/newsfeeder")"
  note "EventHub      $([ $SKIP_EH -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/EventHub   data: $FD_HOME/eventhub   port 8704 (SQLite only)")"
  note "Analysts      $([ $SKIP_AN -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/Analysts   data: $FD_HOME/analysts   waker (needs rules, limits and a launcher from you before it wakes anything)")"
  note "Registrar     not built: nothing is cloned for it"
  note "agentic_trading  $([ $SKIP_TR -eq 1 ] && echo skipped || echo "$TRADING_DIR   home: $TRADING_HOME_DIR   instance: $INSTANCE")"
  case "$PG_MODE" in
    no) note "storage: SQLite" ;;
    existing) note "storage: PostgreSQL server $PG_HOST:$PG_PORT as $PG_USER (databases $PG_DB_DF, $PG_DB_NF)$([ "$TSDB" = 1 ] && echo ' + TimescaleDB')" ;;
    install) [ "$SERVER" = 1 ] && note "storage: PostgreSQL installed here (PGDG), one least-privilege role per feeder (named like its database: $PG_DB_DF, $PG_DB_NF) on localhost$([ "$TSDB" = 1 ] && echo ' + TimescaleDB'); test databases ${PG_DB_DF}_test, ${PG_DB_NF}_test" || note "storage: PostgreSQL installed here, role $PG_USER on localhost (databases $PG_DB_DF, $PG_DB_NF)$([ "$TSDB" = 1 ] && echo ' + TimescaleDB')" ;;
  esac
  note "Bearer token '$TOKEN_NAME' on both feeders (files under <data home>/secrets/, mode 600, never shown)"
  [ $SKIP_EH -eq 0 ] && note "EventHub tokens: a publish token per feeder (eventhub-publish.token in the feeder's secrets), read+ack for trading ($FD_HOME/eventhub/secrets/eventhub.token)"
  [ $SKIP_AN -eq 0 ] && note "Analysts tokens (own files in $FD_HOME/analysts/secrets/): datafeeder.token and newsfeeder.token (service defaults: read), eventhub.token (read only), waker.token (read,ack; used only by the waker)"
  note "trading price token 'trading': $TRADING_HOME_DIR/secrets/datafeeder.token"
  note "start daemons: $([ "$START" = 1 ] && echo yes || echo no)   register MCP: $([ "$REGMCP" = 1 ] && echo yes || echo no)"
  if [ "$SERVER" = 1 ]; then
    note "systemd units: $([ "$SYSTEMD" = 1 ] && echo "yes (enabled; $([ "$START" = 1 ] && echo started || echo 'not started'))" || echo no)"
    note "backups: $([ -n "$BACKUP_DIR" ] && echo "$BACKUP_DIR at $BACKUP_CAL$([ -n "$OFFBOX_CMD" ] && echo ' + an off-box command (not shown)')" || echo 'none (no --backup-dir)')"
    note "scan timer: $([ -n "$SCAN_CAL" ] && echo "$SCAN_CAL" || echo none)   token check: $([ -n "$TOKEN_DAYS" ] && echo "daily, window $TOKEN_DAYS days" || echo none)"
    note "OpenCode MCP registration: $([ "$REGOC" = 1 ] && echo yes || echo no)   Claude Code: never used on this path"
    [ "$VERIFY_END" = 1 ] && note "verify at the end: yes (services, health, roles, Postgres + Timescale test suites on <db>_test)"
  fi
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
  if [ "$SERVER" = 1 ] && [ "$PG_MODE" = install ]; then server_postgres; return 0; fi   # roles come after the checkouts (server_roles)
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

preclone() {  # server path: every checkout first, because the DBA scripts live in the feeders' repositories
  step "Checkouts (as $(id -un), read-only for the service account)"
  [ $SKIP_DF -eq 0 ] && clone_if_missing DataFeeder "$URL_DF" "$FEEDERS_DIR/DataFeeder"
  [ $SKIP_NF -eq 0 ] && clone_if_missing NewsFeeder "$URL_NF" "$FEEDERS_DIR/NewsFeeder"
  [ $SKIP_EH -eq 0 ] && clone_if_missing EventHub "$URL_EH" "$FEEDERS_DIR/EventHub"
  [ $SKIP_AN -eq 0 ] && clone_if_missing Analysts "$URL_AN" "$FEEDERS_DIR/Analysts"
  [ $SKIP_TR -eq 0 ] && clone_if_missing agentic_trading "$URL_TR" "$TRADING_DIR"
  return 0
}

setup_feeder() {  # setup_feeder NAME DIR HOMEDIR DSNFILE KIND(data|news)
  local name="$1" dir="$2" home="$3" dsn="$4" kind="$5"
  step "$name"
  clone_if_missing "$name" "$([ "$kind" = data ] && echo "$URL_DF" || echo "$URL_NF")" "$dir"
  must_have "$dir/install.sh"
  local inst=(); [ "$PG_MODE" != no ] && inst+=(--with-postgres)
  [ "$SERVER" = 1 ] && inst+=(--with-tests)   # verify runs the Postgres test suites
  must_have "$dir/install.sh"
  run "$dir/install.sh" ${inst[@]+"${inst[@]}"}

  local args=(--non-interactive --home "$home" --token-name "$TOKEN_NAME" --token-file "$home/secrets/$TOKEN_NAME.token")
  if [ "$PG_MODE" != no ]; then
    if [ "$SERVER" = 1 ]; then
      # the role is not CREATEDB and the database already exists (DBA script): no --pg-create-database, no --pg-timescaledb
      # (the extension was created by the superuser; DataFeeder detects it and makes the hypertables)
      args+=(--backend postgres --pg-dsn-file "$home/secrets/pg.dsn")
    else
      args+=(--backend postgres --pg-dsn-file "$dsn" --pg-create-database)
      [ "$kind" = data ] && [ "$TSDB" = 1 ] && args+=(--pg-timescaledb)
    fi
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
    for d in ${NF_PICK:-}; do args+=(--enable-sources "$d"); done    # e.g. sec_press,fed_monetary:900 (needs NewsFeeder with --enable-sources)
    [ -n "${NF_PICK:-}" ] && [ "${NF_ALLOW_SRC:-0}" = 1 ] && args+=(--allow-source-domains)
    for d in ${NF_WATCH:-}; do args+=(--watch "$d"); done
  fi
  [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && args+=(--start)    # with systemd the units start them
  [ "$REGMCP" = 1 ] && args+=(--register-mcp-run)
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" "${args[@]}"
  # the feeder's own read-only MCP token (OpenCode's `datafeeder mcp` / `newsfeeder mcp` read <home>/secrets/mcp.token)
  if [ "$REGOC" = 1 ]; then mk_token "$dir/.venv/bin/$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')" "$home" mcp "$home/secrets/mcp.token" ""; fi
}

setup_eventhub() {
  local dir="$FEEDERS_DIR/EventHub" home="$FD_HOME/eventhub"
  step "EventHub"
  clone_if_missing EventHub "$URL_EH" "$dir"
  must_have "$dir/install.sh"
  run "$dir/install.sh"

  # SQLite only: no backend, database or contact flags. Port and instance stay the program's own defaults.
  # Its setup.sh makes the consumer token (read,ack) for trading, named trading, at <home>/secrets/eventhub.token. There is
  # no shared-name token here: agents read through MCP, they hold no EventHub token of their own.
  # With --register-mcp it also gets --register-mcp-run (its MCP server reads <home>/secrets/mcp.token, scope read). That token
  # is created below, BEFORE its setup.sh runs; it is never the trading token (read,ack), which agents must not hold.
  # the hub's other tokens, created only at its own CLI; an existing file is never replaced
  local eh="$dir/.venv/bin/eventhub"
  must_have "$eh"
  EH_BIN="$eh"
  if [ "$REGMCP" = 1 ] || [ "$REGOC" = 1 ]; then mk_token "$eh" "$home" mcp "$home/secrets/mcp.token" read; fi
  local args=(--non-interactive --home "$home")
  local d
  [ $SKIP_TR -eq 0 ] && args+=(--token-name trading --token-file "$home/secrets/eventhub.token")
  for d in ${EH_WATCH:-}; do args+=(--watch "$d"); done
  [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && args+=(--start)
  [ "$REGMCP" = 1 ] && args+=(--register-mcp-run)
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" "${args[@]}"

  if [ $SKIP_DF -eq 0 ]; then mk_token "$eh" "$home" datafeeder-publish "$FD_HOME/datafeeder/secrets/eventhub-publish.token" publish datafeeder; fi
  if [ $SKIP_NF -eq 0 ]; then mk_token "$eh" "$home" newsfeeder-publish "$FD_HOME/newsfeeder/secrets/eventhub-publish.token" publish newsfeeder; fi
  return 0
}

# mk_token CLI HOME NAME FILE SCOPES [SOURCE]: create a token at the OWNING service's CLI; an existing file is never replaced;
# the secret goes to the file only (mode 600 by the CLI), never to the screen
mk_token() {
  local cli="$1" home="$2" name="$3" file="$4" scopes="$5" source="${6:-}"
  if [ -e "$file" ] || { [ "$SERVER" = 1 ] && svc_test -e "$file"; }; then note "token file $file already exists (kept; rotate it with 'tokens rotate', docs/deploy_ubuntu.md)"; return 0; fi
  asvc mkdir -p -m 700 "$(dirname "$file")"
  # an empty SCOPES keeps the service's own default: DataFeeder "read", NewsFeeder "read:untrusted" (the only scope its routes accept)
  local sc=(); [ -n "$scopes" ] && sc=(--scopes "$scopes")
  if [ -n "$source" ]; then
    asvc "$cli" --home "$home" tokens create "$name" ${sc[@]+"${sc[@]}"} --source "$source" --file "$file"
  else
    asvc "$cli" --home "$home" tokens create "$name" ${sc[@]+"${sc[@]}"} --file "$file"
  fi
}

setup_analysts() {
  local dir="$FEEDERS_DIR/Analysts" home="$FD_HOME/analysts"
  step "Analysts"
  clone_if_missing Analysts "$URL_AN" "$dir"
  must_have "$dir/install.sh"
  # headless server: no MCP extra unless MCP registration was chosen (OpenCode needs `analysts mcp`)
  local inst=(); if [ "$SERVER" = 1 ] && [ "$REGOC" = 0 ] && [ "$REGMCP" = 0 ]; then inst+=(--no-mcp); fi
  run "$dir/install.sh" ${inst[@]+"${inst[@]}"}
  local args=(--non-interactive --home "$home")
  [ "$REGMCP" = 1 ] && args+=(--register-mcp-run)
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" "${args[@]}"

  # Tokens, created at the owning service's CLI, least scopes. Two EventHub tokens on purpose: agents never hold ack.
  #   datafeeder.token / newsfeeder.token  scope read     (analysts mcp)
  #   eventhub.token                       scope read     (analysts mcp, read only)
  #   waker.token                          scopes read,ack (the waker only)
  local sec="$home/secrets"
  if [ $SKIP_DF -eq 0 ]; then
    must_have "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder"
    mk_token "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" "$FD_HOME/datafeeder" analysts "$sec/datafeeder.token" ""
  else note "Analysts: no DataFeeder token (DataFeeder skipped)"; fi
  if [ $SKIP_NF -eq 0 ]; then
    must_have "$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder"
    mk_token "$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder" "$FD_HOME/newsfeeder" analysts "$sec/newsfeeder.token" ""
  else note "Analysts: no NewsFeeder token (NewsFeeder skipped)"; fi
  if [ $SKIP_EH -eq 0 ]; then
    mk_token "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" "$FD_HOME/eventhub" analysts "$sec/eventhub.token" read
    mk_token "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" "$FD_HOME/eventhub" waker "$sec/waker.token" read,ack
  else note "Analysts: no EventHub tokens (EventHub skipped): the waker cannot run without them"; fi
  [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && [ $SKIP_EH -eq 0 ] && asvc "$dir/.venv/bin/analysts" --home "$home" --instance default waker start --token-file "$sec/waker.token"
  note "the waker wakes nothing until YOU set limits, a rule and a launcher: analysts waker status (see docs/deploy_ubuntu.md)"
  return 0
}

setup_trading() {
  step "agentic_trading"
  clone_if_missing agentic_trading "$URL_TR" "$TRADING_DIR"
  must_have "$TRADING_DIR/install.sh"
  run "$TRADING_DIR/install.sh" --yes

  # trading finds the feeders and their data homes through these variables
  export DATAFEEDER_BIN="$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder"
  export NEWSFEEDER_BIN="$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder"
  export EVENTHUB_BIN="$FEEDERS_DIR/EventHub/.venv/bin/eventhub"
  export FINDAEMON_HOME="$FD_HOME"
  export TRADING_HOME="$TRADING_HOME_DIR"
  local tr=("$TRADING_DIR/bin/trading")
  if [ "$SERVER" = 1 ]; then   # the data homes belong to the service account: trading's setup runs as it, with the variables passed explicitly
    tr=(env DATAFEEDER_BIN="$DATAFEEDER_BIN" NEWSFEEDER_BIN="$NEWSFEEDER_BIN" EVENTHUB_BIN="$EVENTHUB_BIN" FINDAEMON_HOME="$FD_HOME" TRADING_HOME="$TRADING_HOME_DIR" "$TRADING_DIR/bin/trading")
  fi
  asvc "${tr[@]}" init --instance "$INSTANCE"

  local tok="$TRADING_HOME_DIR/secrets/datafeeder.token"
  if [ "$SKIP_DF" -eq 1 ]; then
    note "price token skipped (DataFeeder skipped)"
  elif [ -e "$tok" ] || { [ "$SERVER" = 1 ] && svc_test -e "$tok"; }; then
    note "price token: $tok already exists (kept; use 'tokens rotate' to renew)"
  else
    asvc mkdir -p "$TRADING_HOME_DIR/secrets"
    asvc "${tr[@]}" data tokens create trading --file "$tok"
  fi
  asvc "${tr[@]}" doctor || note "doctor reported problems: read them above (a fresh install usually lacks data until the feeders collect)"
}

oc_has() { local a; for a in ${OC_ARGS[@]+"${OC_ARGS[@]}"}; do [ "$a" = "--$1" ] && return 0; done; return 1; }
oc_require() {   # the three values the generator requires: from --oc, else asked; never defaulted
  local k prompt
  for k in endpoint-url key-file model-operator; do
    oc_has "$k" && continue
    case "$k" in
      endpoint-url) prompt="OpenCode: your model endpoint URL (OpenAI-compatible, e.g. https://host/v1):" ;;
      key-file) prompt="OpenCode: path of the file holding the API key (mode 600; only the path is used):" ;;
      model-operator) prompt="OpenCode: model name for the operator (as named at your endpoint):" ;;
    esac
    if [ "$YES" -eq 0 ]; then ask "$prompt" ""; [ -n "$REPLY" ] || die "the generator needs --$k"; OC_ARGS+=("--$k" "$REPLY")
    elif [ "$DRY" -eq 1 ]; then OC_ARGS+=("--$k" "<you must supply: --oc $k>"); note "--register-opencode needs --oc $k (shown as a placeholder in this dry run)"
    else die "--register-opencode needs --oc $k (there is no default; --yes does not guess it)"; fi
  done
}

opencode_register() {
  step "OpenCode MCP registration"
  local gen="${INFRA_OPENCODE_GEN:-$DEPLOY_DIR/opencode/gen_opencode_config.sh}"
  # Written by another part of the project (deploy/opencode/). Called with the homes and checkouts it needs to find the MCP commands
  # and token files. It must create no token and print no secret.
  if [ "$DRY" -eq 0 ] && [ ! -x "$gen" ]; then die "$gen not found or not executable: deploy/opencode/ is not installed in this checkout"; fi
  # The layout flags mirror deploy/ubuntu.sh. The generator writes under the data home (service-user owned), so it runs as the service
  # user: the InfraSetup checkout must be readable by that account (e.g. not under a 750 home directory).
  local args=(${OC_ARGS[@]+"${OC_ARGS[@]}"} --code-dir "$FEEDERS_DIR" --data-home "$FD_HOME")
  asvc "$gen" "${args[@]}"
  note "the analyst launcher line (the person sets it): analysts waker launcher set -- $FD_HOME/opencode/run-analyst.sh   (only when an analyst model and prompt were given)"
}

verify_end() {
  step "Verify"
  local va=(--home "$FD_HOME" --code-dir "$FEEDERS_DIR" --user "$SVC_USER") x
  [ $SKIP_DF -eq 1 ] && va+=(--skip datafeeder); [ $SKIP_NF -eq 1 ] && va+=(--skip newsfeeder)
  [ $SKIP_EH -eq 1 ] && va+=(--skip eventhub); [ $SKIP_AN -eq 1 ] && va+=(--skip analysts)
  [ "$DRY" -eq 0 ] && [ "$START" = 1 ] && sleep 5
  run "$LIBDIR/verify.sh" "${va[@]}" || { say "   verify reported failures: read them above; docs/deploy_ubuntu.md, Troubleshooting"; VERIFY_FAILED=1; }
}

finish() {
  step "Done"
  say "   Bearer tokens (never printed):"
  [ $SKIP_DF -eq 0 ] && say "     DataFeeder  $TOKEN_NAME   $FD_HOME/datafeeder/secrets/$TOKEN_NAME.token"
  [ $SKIP_NF -eq 0 ] && say "     NewsFeeder  $TOKEN_NAME   $FD_HOME/newsfeeder/secrets/$TOKEN_NAME.token"
  [ $SKIP_EH -eq 0 ] && [ $SKIP_DF -eq 0 ] && say "     EventHub publish (DataFeeder)  $FD_HOME/datafeeder/secrets/eventhub-publish.token"
  [ $SKIP_EH -eq 0 ] && [ $SKIP_NF -eq 0 ] && say "     EventHub publish (NewsFeeder)  $FD_HOME/newsfeeder/secrets/eventhub-publish.token"
  [ $SKIP_EH -eq 0 ] && [ $SKIP_TR -eq 0 ] && say "     EventHub trading (read, ack)   $FD_HOME/eventhub/secrets/eventhub.token"
  [ $SKIP_AN -eq 0 ] && say "     Analysts    $FD_HOME/analysts/secrets/{datafeeder,newsfeeder,eventhub,waker}.token   (waker: read,ack; the others read only)"
  [ $SKIP_TR -eq 0 ] && say "     trading     trading   $TRADING_HOME_DIR/secrets/datafeeder.token   (reads prices)"
  say "   Tokens expire (30 days by default, 90 at most): rotation is in docs/deploy_ubuntu.md (Token rotation)."
  say "   Use one as:  curl -H \"Authorization: Bearer \$(cat FILE)\" http://127.0.0.1:8703/v1/health   (8701 for news, 8704 for events)"
  if [ "$SERVER" = 0 ] && { [ "$FD_HOME" != "$HOME/.findaemon" ] || [ "$TRADING_HOME_DIR" != "$HOME/.trading" ] || [ "$FEEDERS_DIR" != "$HOME/FinnancialDaemon" ]; }; then
    say ""
    say "   You chose non-default folders. Add these to your shell profile so trading finds them:"
    say "     export FINDAEMON_HOME=\"$FD_HOME\""
    say "     export TRADING_HOME=\"$TRADING_HOME_DIR\""
    say "     export DATAFEEDER_BIN=\"$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder\""
    say "     export NEWSFEEDER_BIN=\"$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder\""
    say "     export EVENTHUB_BIN=\"$FEEDERS_DIR/EventHub/.venv/bin/eventhub\""
  fi
  say ""
  say "   Next:"
  say "     - choose what to collect (nothing is enabled): datafeeder providers list / newsfeeder sources list"
  if [ "$SERVER" = 1 ]; then
    say "     - as the service account:  sudo -u $SVC_USER $FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder --home $FD_HOME/datafeeder providers list"
    say "     - the waker: set its five limits, a rule and a launcher (opencode run ...): $FEEDERS_DIR/Analysts/.venv/bin/analysts --home $FD_HOME/analysts waker status"
    say "     - checks:  ./setup.sh --verify    stop everything:  ./setup.sh uninstall    runbook: docs/deploy_ubuntu.md   smoke list: docs/linux_smoke.md"
  else
    say "     - start everything:  $TRADING_DIR/bin/trading start data ; $TRADING_DIR/bin/trading start feeds"
    say "     - the engine and the IBKR paper link are not part of this installer: see $TRADING_DIR/README.md"
  fi
  say "     - re-run ./setup.sh any time: it keeps what exists"
}

# ---------------------------------------------------------------------------------------------------------------
VERIFY_FAILED=0
detect
wizard
summary
if [ "$SERVER" = 1 ]; then
  server_prereqs
  if [ "$DRY" -eq 0 ] && [ "$PY_FOUND" = 0 ]; then PY="$(command -v python3.12 || true)"; [ -n "$PY" ] || die "Python 3.12 is still missing after the apt step"; fi
  [ "$PG_MODE" = install ] && pg_prepare
  server_account
  preclone
  [ "$PG_MODE" = install ] && server_roles
else
  pg_prepare
fi
[ $SKIP_DF -eq 0 ] && setup_feeder DataFeeder "$FEEDERS_DIR/DataFeeder" "$FD_HOME/datafeeder" "$WORK/df.dsn" data
[ $SKIP_NF -eq 0 ] && setup_feeder NewsFeeder "$FEEDERS_DIR/NewsFeeder" "$FD_HOME/newsfeeder" "$WORK/nf.dsn" news
[ $SKIP_EH -eq 0 ] && setup_eventhub
[ $SKIP_AN -eq 0 ] && setup_analysts
[ $SKIP_TR -eq 0 ] && setup_trading
[ "$SERVER" = 1 ] && [ "$REGOC" = 1 ] && opencode_register
[ "$SYSTEMD" = 1 ] && server_systemd
[ "$VERIFY_END" = 1 ] && verify_end
finish
[ "$VERIFY_FAILED" -eq 0 ]
