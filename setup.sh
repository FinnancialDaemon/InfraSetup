#!/usr/bin/env bash
# InfraSetup: one guided installer for the whole FinnancialDaemon system.
#   DataFeeder (prices) + NewsFeeder (news) + EventHub (events, push) + Analysts (theses, waker) + Registrar (permanent record,
#   Predictor; PostgreSQL only, cron-driven CLI, no daemon) + agentic_trading (engine, agents)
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
# compat (D43): the old variable names are read for one release; FINNDAEMON_* wins when both are set
[ -n "${FINNDAEMON_HOME:-}" ] || [ -z "${FINDAEMON_HOME:-}" ] || export FINNDAEMON_HOME="$FINDAEMON_HOME"   # compat

usage() {
  cat <<'USAGE'
Usage: ./setup.sh [options]

With no options the script is a wizard: it asks, then shows a summary and waits for your OK.

Install mode (design.md 4.14; what one run installs and where)
  --mode A|B|C          A server: the Server components in /opt/FinnDaemon-<version> (symlink /opt/FinnDaemon), three OS users finndaemon,
                        finndaemon-desk and finndaemon-sysop, units kept in share/ and linked (systemd; launchd on macOS), root once.
                        B workstation: the Workstation components only, in $HOME/FinnDaemon, no sudo, user-level units.
                        C full: A's components in /opt/FinnDaemon-<version> (sudo once, then owned by you, no dedicated users) and B's in $HOME/FinnDaemon.
                        Every prefix has bin/ lib/ share/ etc/ (etc/secrets/<component>/) var/; everything of ours is inside it. Run with --dry-run first.
                        --profile server|workstation|full stays as an ALIAS of A|B|C for one release.
  --manifest PATH       macOS --mode C: the stack manifest (component -> repository -> branch), default share/stack.manifest; a dry run prints it
  --approve-brew        macOS --mode C: allow `brew install postgresql@17` when no Homebrew PostgreSQL is installed (an installed one is always used)
  --backup-dir DIR      REQUIRED (no default): where backups go; refused when it lies inside a prefix
  upgrade | rollback    (mode A/C) upgrade: install the new prefix beside the old first, then `./setup.sh upgrade --mode A` copies etc and var, flips the
                        symlink and restarts; rollback flips it back. Mode B/C Workstation part: backs up (without secrets) and keeps etc, var, secrets
  old homes (~/.analysts ~/.registrar ~/.finn ~/.eventhub-local ~/.findaemon) are NEVER moved: the plan prints backup, copy and verify commands for you
Where things go
  --feeders-dir DIR     DataFeeder, NewsFeeder and EventHub checkouts   (default: ~/FinnancialDaemon)
  --trading-dir DIR     agentic_trading checkout                  (default: ~/agentic_trading)
  --finndaemon-home DIR  feeders' data homes: DIR/datafeeder, DIR/newsfeeder,
                        DIR/eventhub   (default: ~/.findaemon)
  --trading-home DIR    trading system's home                     (default: ~/.trading)
  --instance NAME       trading instance, paper or live           (default: paper)
Storage
  --postgres no|existing|install   no = SQLite (default); existing = a server you already have; install = this
                        script installs one (Homebrew on macOS, apt on Debian/Ubuntu/WSL2, asks before sudo). Installed servers are
                        ON DEMAND: not started at boot or login (bin/finndaemon pg start|stop|status)
  --pg-host H --pg-port N --pg-user U   server and role (existing: your values; install: finndaemon on localhost)
                        the password is read from the environment variable INFRA_PG_PASSWORD or asked (hidden)
  --pg-db-datafeeder NAME  --pg-db-newsfeeder NAME  --pg-db-registrar NAME   database names (default: datafeeder, newsfeeder, registrar)
  --pg-admin-user NAME  PostgreSQL superuser that creates the Registrar's five roles (non-server path only; default: you; the
                        server path uses `sudo -u postgres`). psql asks for its password itself if it needs one
  --timescaledb         DataFeeder: CREATE EXTENSION timescaledb (the server must already have it)
History and the Registrar's real run (nothing is chosen for you; every value below is yours)
  --symbols LIST        your tickers (comma or space separated). Puts them in DataFeeder's watch list and gives them ~9 years of daily
                        history from the `cboe` adapter: `domains allow cdn-api.cboe.com`, `providers enable cboe --interval 86400
                        --backfill-days N` BEFORE the first `collect once` (the first run only backfills), then `collect backfill` for any
                        symbol whose history is shorter than the window (the daemon is stopped around it and restarted). The Yahoo
                        adapter serves futures only and is never enabled for stocks
  --suggested-tickers   adopt the starter ticker groups (below). EXAMPLE, NOT A RECOMMENDATION: chosen by size and liquidity, survivorship
                        bias applies. Each group becomes a DataFeeder list assigned to the `scan` level. The wizard offers them (accept all,
                        pick groups, edit, or skip: skipping adopts nothing). The Cboe adapter covers US-listed stocks and ETFs only (no
                        indexes, futures, OTC ADRs or non-US listings): a symbol it refuses is reported and skipped, the install goes on
  --tickers-file PATH   your own groups instead: one per line, `name: SYM SYM ...` (# comments). Same list/level steps
  --history-days N      the backfill window in days (default 3300 = about 9 years; Cboe returns from about 2017-11)
  --benchmark SYM       the benchmark the Registrar's Predictor needs (default SPY): watched and backfilled too, left out of universe.txt
  --registrar-seed-examples   store the shipped EXAMPLE politics of the Registrar, only where none exists yet (never overwritten):
                        config/universe.txt (the tickers DataFeeder holds minus the benchmark), config/predictor.json (copy of its
                        example), rules (config/rules.json, `registrar rules add --from`) and the example gate (`registrar gate set --from
                        examples/gate_example.json`), recorded before any outcome. They are examples, not recommendations
  --registrar-home DIR  the Registrar's home (default ~/.registrar, the real instance; the old <finndaemon home>/registrar only when you
                        pass it). Not on the server path. Its secrets/db.env, secrets/datafeeder.token, config/ and bundles/ live there
  --analysts-home DIR   the Analysts' home (default ~/.analysts, the real instance; the old <finndaemon home>/analysts only when you pass it).
                        An existing home's data and tokens are never overwritten. Not on the server path (there: <data home>/analysts)
  --first-run           after the start: `predictor replay` null_random and rule_v0 over 2018-01-01..2024-12-31 (the 2025 holdout stays
                        sealed), `predictor walkforward`, `predictor report`, written under <registrar home>/out. A research hint, not evidence
Tokens and extras
  --token-name NAME     name of the Bearer token for the agents, created on both feeders (default: agents)
  --contact EMAIL       e-mail sent in the feeders' User-Agent
  --start               start the feeder and EventHub daemons at the end (each project's own setup.sh --start)
  --operate             leave everything IN OPERATION: like --start, but the daemons are started once, at the end, by
                        `bin/finndaemon start all` (events, data, news, waker; the waker only if you configured it), then the
                        operational check runs. Needs agentic_trading (finndaemon starts through its wrapper); the engine stays off
  --no-check            skip the final operational check (`bin/finndaemon check`; it runs after --start/--operate/systemd)
  --feeder-instance NAME  the ONE instance of DataFeeder, NewsFeeder and EventHub for every setup call, token and daemon
                        (default: the --instance value, paper, because `bin/trading start data` serves that instance; on the server
                        path the units run "default"). The feeders' CLI defaults to a separate store "default": mixing them is a trap
  --register-mcp        register the feeders' and EventHub's MCP servers with Claude Code (EventHub's read-only mcp token is created first) (needs `claude` on PATH)
  --skip PART           datafeeder, newsfeeder, eventhub, analysts, registrar, trading, launchers or operator (repeatable)
Whole stack on a workstation or WSL: the Analysts launchers, links, Operator, one cron line (see README: Install everything)
  --skip launchers|operator   skip those steps (the PATH links are made with the launchers step; --skip analysts skips all of them)
  --analyst-model NAME --counsel-model NAME --analyst-budget-usd N --timeout-s N
                        YOUR politics for launchers.env. Without the flag the key stays EMPTY (no default exists; the launcher refuses to run)
                        At a terminal (not with --yes or --dry-run) a model flag you did not give is asked with a numbered menu: the claude catalog
                        (share/desk-models.claude) for the Analyst, `agy models` for the Counsel (a different vendor); Enter skips, nothing is preselected
  --replace-launchers   replace an installed launcher script that differs from the shipped one (otherwise the diff is shown and it is kept)
  --operator-dir DIR    where the Operator workspace is rendered   (default: <feeders dir>/Operator; --operator-force overwrites differing files)
  --daily-cron "SPEC"   install ONE cron line for <analysts home>/bin/daily_after_close.sh at YOUR time spec ("MIN HOUR DOM MON DOW" or @daily...),
                        tagged findaemon:daily_after_close; no default and nothing installed without it.  --remove-daily-cron removes only that line
                        An UNTAGGED line for that script already in your crontab (made by hand) stops --daily-cron (no duplicate);
  --adopt-daily-cron    with --daily-cron: REPLACE that untagged line by the tagged one with the new SPEC (diff shown; the flag is the consent)
  --postgres-boot       PostgreSQL ON DEMAND is the default (start it with bin/finndaemon pg start); this flag keeps the old behaviour: at boot
  --pg-version N        the PostgreSQL major version (default: what the OS archive ships, 16 on Ubuntu 24.04; 17 comes from PGDG when asked)
  --pg-user-cluster     wsl profile: PostgreSQL in a cluster YOU own (~/.pgdata, socket in ~/.pgsock; no sudo to run it). It listens on localhost, so
                        port 5432 must be free: when a system PostgreSQL already answers there the installer stops with a message; give the
                        cluster another port with --pg-port N (it goes into every DSN, the role creation, launchers.env and `finndaemon check`)
  --pg-sock-dir DIR     the socket folder of that cluster (default ~/.pgsock). The unix socket path DIR/.s.PGSQL.PORT must stay under 100 characters:
                        with a long home folder choose a short one, e.g. --pg-sock-dir /tmp/pg-me
Ubuntu WSL 24.04 (docs/wsl_ubuntu24.md) and the Ubuntu server (22.04/24.04; see docs/deploy_ubuntu.md)
  --profile wsl         a user-level install, NOT a server: no service account, homes under $HOME, apt prerequisites (python3.12, venv, git, curl,
                        cron, and with --postgres install postgresql-N) through the same plan/approve machinery. Chosen automatically (and said)
                        when WSL is detected and no profile is given; /etc/wsl.conf is never edited; folders under /mnt/ are refused
  --profile workstation the person's own machine: Analysts, Registrar, a PRIVATE EventHub (instance local, 127.0.0.1:8714, own home), Operator
                        workspace; no feeders. The Server token commands are printed for the Server's owner, never run. Containers are NOT built yet
                        (design.md 5.1): this is a native install. A verification stage runs at the end (and with --verify)
  --profile full        Server and Workstation on ONE machine over loopback (Mode L, no Proxy, no systemd, no sudo): the feeders and public
                        EventHub (8704) plus everything of --profile workstation (private hub 8714)
  --include predictor   Predictor (S14, port 8708, database and role predictor): wiring (its install.sh, scripts/create_pg_role.sql, pg.dsn), unit and launcher only; skipped with a message when its repository is absent
  --include PART        with --profile server only: also install screener (S5, 8705; a Server component, opt-in until its repository has a
                        remote), or analysts, registrar or trading (Workstation components, not part of the Server profile of design.md 4.3); repeatable
  --local-hub-home DIR  workstation/full: home of the private hub (default ~/.eventhub-local; must not be inside the Server's data home)
                        NOTE: "--profile" chooses an INSTALL profile (which components). The folder profiles/ holds saved settings of a person
                        (see profiles/README.md): a different thing, never applied by setup.sh
  --profile server      the Server components that exist (PostgreSQL, DataFeeder, NewsFeeder, EventHub, finndaemon units, backup; Screener, Proxy
                        and S11 are not built); the bundle: --server, PostgreSQL + TimescaleDB installed here, all six projects, systemd units (started),
                        backups and a final verify. Still needs --backup-dir; every sudo step is shown and approved
  --server              the server path alone: service account, data under /opt/FinnDaemon/var, code under /opt/FinnDaemon/lib, roles by
                        the DBA scripts (with --postgres install), no Claude Code step
  --systemd             install and enable the systemd units (asks; default off); started only with --start
  --service-user NAME   the non-login account the services run as   (default: finndaemon)
  --approve-sudo        let --yes run the sudo steps (you read them with --dry-run first); without it --yes refuses them
  --allow-deadsnakes    Ubuntu 22.04: allow the deadsnakes PPA for Python 3.12 (otherwise asked, or refused with --yes)
  --backup-dir DIR      where nightly backups go (required for backups, no default); --backup-calendar EXPR (default: *-*-* 03:15:00)
  --offbox-cmd CMD      run after each local backup, e.g. an rclone or scp command (no default). It is stored in <prefix>/etc/secrets/backup/offbox.cmd (mode 600);
                        WARNING: the command shows in the process list while this script runs. The folder etc/secrets/backup (700) is always made and the
                        installer NEVER creates offbox.cmd without this flag: you can write that file yourself, it is the default of FINNDAEMON_OFFBOX_CMD_FILE
  --scan-calendar EXPR  systemd OnCalendar for `analysts waker scan` (no default; empty = no scan timer)
  --screener-run-calendar EXPR | --screener-grade-calendar EXPR | --screener-drop-calendar EXPR | --screener-fetch-calendar EXPR
                        systemd OnCalendar of the Screener's run, grade, drop and ticker-fetch jobs. Defaults (D73, 2026-12-20):
                        run "Mon..Fri 17:30 America/New_York", grade "Mon..Fri 17:45 America/New_York",
                        drop "Mon..Fri *-*-* *:0/30 America/New_York", fetch "hourly". Pass an empty EXPR ("") to skip a timer.
                        On hosts without systemd the same four jobs are installed as cron lines (see deploy/stack.sh).
  --predictor-train-calendar EXPR | --predictor-score-calendar EXPR
                        systemd OnCalendar of the Predictor's train and score jobs (Linux, no defaults: no calendar, no timer; needs --include predictor;
                        on macOS use --calendar predictor-train=EXPR / predictor-score=EXPR in mode C)
  --min-disk-gb N       WARN (never FAIL) when fewer than N GB are free on the prefix disk or the PostgreSQL data disk (same flag on `finndaemon doctor`).
                        No default: without it the free space is only reported. N is a positive whole number
  --calendar NAME=EXPR  a Workstation job's schedule (repeatable; user-level timers: systemd --user on Linux and WSL2 in --mode B or C, launchd agents on
                        macOS mode C; no default schedule exists). Jobs: personal-label (registrar label), personal-track (registrar track),
                        submissions-poll (finn submissions poll). On macOS mode C it also takes the Server jobs: screener-run screener-grade screener-drop
                        predictor-train predictor-score hub-ingest hub-track desk-run backup (see docs/macos_setup.md)
  --pg-db-screener NAME database and role name of the Screener (default: screener)
  --include hub         Registrar-Hub (S13, 8707, database registrar_hub; the Registrar checkout in plane hub): unit finndaemon-registrar-hub, relay unit,
                        backup, finndaemon entries. Cannot be combined with --include registrar (same cluster-wide registrar_* roles)
  --hub-ingest-calendar EXPR | --hub-track-calendar EXPR   systemd OnCalendar of the Hub's ingest and track jobs (no defaults: no calendar, no timer; needs --include hub)
  --pg-db-hub NAME      database of the Registrar-Hub (default: registrar_hub)
  --include desk        Desk (S12, intake 8706 as the service user; run job as its own OS user --desk-user). Its database and roles are NOT BUILT (the Desk
                        repository has no DBA script or migrate command): the units are installed, the intake unit is enabled only when its DSN file exists
  --desk-run-calendar EXPR   systemd OnCalendar of `desk run` (never `--dry-run`; no default; needs --include desk)
  --desk-user NAME      the Desk run job's OS user (default: finndaemon-desk); no model credential is ever written by this script
  --include operator    Server Operator (S11) minimum: OS user finndaemon-sysop, the generated sudoers whitelist (validated by visudo, 0440), the launcher
                        `server-operator`, policy.toml and the prompt. INACTIVE until the owner writes operator.toml, supplies a credential file and a budget;
                        nothing of that is created or defaulted here. sysop-exec (a proposal in the design) is not built
  --include proxy       Proxy (S6, Remote mode): needs --proxy-allow-networks 'CIDR [CIDR...]' (the owner's private networks, no default); the unit is enabled
                        only when <home>/proxy/proxy.toml exists; no certificate or number is made here
  --generate-passwords  opt-in (macOS --mode C and Ubuntu/WSL): the installer makes a random password for each database role (never typed, shown, logged or put in an argument;
                        stored only in the mode-600 DSN files) instead of asking you for each at psql's hidden prompt. desk_owner (yours) gets none. Default: you type them
  --token-ttl D         REQUIRED when a selected component creates tokens (almost always): the lifetime of every token this installer creates, passed as
                        `--ttl D` to each `tokens create` (also in the dry run). D is whole days written Nd, 1d to 90d (e.g. 30d; the services enforce
                        90d). No default: the wizard asks with no preset value; --yes and --dry-run without it are refused. Rotate before it ends
  --token-check-days N  daily check that no token expires within N days (no default; empty = no check)
  --register-opencode   run deploy/opencode/gen_opencode_config.sh (OpenCode config; server path). It needs your endpoint, key file and
                        operator model: --oc endpoint-url URL --oc key-file FILE --oc model-operator NAME (asked when missing; no defaults).
                        Other generator options pass through the same way: --oc model-coder X, --oc analyst-prompt FILE, ... (see its --help)
  --verify              only run deploy/verify.sh (services, health, roles, Postgres + Timescale test suites on <db>_test)
  uninstall | --remove-systemd   stop and disable the units and remove their files; data, users and backups are never touched
Mode
  --yes                 ask nothing: use the options above and the defaults (SQLite, no clones skipped). Without --mode A|B|C this is the older mode-less
                        install and prints a DEPRECATED line (removal in v2.2): name the mode
  --dry-run             print every step, change nothing
  -h, --help            this text

Repository URLs can be overridden with DATAFEEDER_URL, NEWSFEEDER_URL, EVENTHUB_URL, ANALYSTS_URL, REGISTRAR_URL and TRADING_URL.
EventHub is SQLite only (no PostgreSQL step); it listens on 8704 (8804 for an instance named live).
The Registrar reads its DataFeeder token from <registrar home>/secrets/datafeeder.token by default: nothing to export.
The Registrar is PostgreSQL only: with --postgres no (the default) it is skipped. It has no daemon and no unit (its jobs are cron/timer
commands you schedule yourself: docs/deploy_ubuntu.md, Registrar). Its five roles ask for five passwords at psql's hidden prompt, so
it cannot be set up under --yes.
USAGE
}

# ---------------------------------------------------------------------------------------------------------------
# defaults and options
FEEDERS_DIR="${INFRA_FEEDERS_DIR:-$HOME/FinnancialDaemon}"
TRADING_DIR="${INFRA_TRADING_DIR:-$HOME/agentic_trading}"
FD_HOME="${FINNDAEMON_HOME:-$HOME/.findaemon}"
TRADING_HOME_DIR="${TRADING_HOME:-$HOME/.trading}"
INSTANCE="paper"
PG_MODE=""            # empty = ask; no | existing | install
PG_HOST=""; PG_PORT=""; PG_USER=""; PG_DB_DF="datafeeder"; PG_DB_NF="newsfeeder"; PG_DB_RG="registrar"; PG_DB_SC="screener"; PG_ADMIN=""; TSDB=""
TOKEN_NAME="agents"; CONTACT=""; START=""; REGMCP=""
FEEDER_INSTANCE=""; FI="default"; FI_FLAG=(); OPERATE=0; USE_FD=0; NO_CHECK=0; OP_FAILED=0
GROUP_UNIVERSE=""; RG_HOME_OPT=""; RG_HOME=""; DF_SYMBOLS=""; HIST_DAYS=3300; BENCH="SPY"; SEED_EX=0; FIRST_RUN=0
DF_PORT=8703; HIST_DOMAIN="cdn-api.cboe.com"; HIST_PROVIDER="cboe"; HIST_INTERVAL=86400
SKIP_DF=0; SKIP_NF=0; SKIP_EH=0; SKIP_TR=0; SKIP_AN=0; SKIP_RG=0; SKIP_SC=1   # the Screener is opt-in: --include screener
SC_RUN_CAL=""; SC_GRADE_CAL=""; SC_DROP_CAL=""; SC_FETCH_CAL=""; SC_CAL_GIVEN=""
PR_TRAIN_CAL=""; PR_SCORE_CAL=""; WS_CALS=""; MIN_DISK_GB=""; HAVE_MD=0; PG_PERSONAL=0; TOKEN_TTL=""
SKIP_S11=1; SYSOP_USER="finndaemon-sysop"   # the Server Operator (S11) is opt-in: --include operator (inactive until the owner supplies a credential and a budget)
SKIP_HB=1; SKIP_DK=1; SKIP_PX=1   # Registrar-Hub, Desk and Proxy are opt-in: --include hub|desk|proxy
HB_ING_CAL=""; HB_TRK_CAL=""; DK_RUN_CAL=""; PX_NETS=""; PG_DB_HB="registrar_hub"; DESK_USER="finndaemon-desk"
YES=0; DRY=0
DEFER_LINKS=0; UB_VERSION=""; MODE_OPT=""; IMODE=""; ALIAS_NOTE=""; MAC_A=0; SKIP_PR=1; PG_DB_PR="predictor"; MODE_A_EXPLICIT=0; ROOT_GRP=root; PFX=""; MODES_OLD_PFX=""
INCLUDES=""; IP_WS=0; LH_HOME_OPT=""; LH_HOME=""; IP_RG_WHY=""; TOKEN_INST=""
PROFILE=""; SERVER=0; SYSTEMD=0; MODE=install; SVC_USER="finndaemon"; APPROVE_SUDO=0; ALLOW_DEADSNAKES=0
OC_ARGS=()
BACKUP_DIR=""; BACKUP_CAL="*-*-* 03:15:00"; OFFBOX_CMD=""; SCAN_CAL=""; TOKEN_DAYS=""; REGOC=0
FEEDERS_SET=0; HOME_SET=0; TRHOME_SET=0; VERIFY_END=0; HAVE_SYSTEMD=0; PY_FOUND=1
AN_HOME_OPT=""; AN_HOME=""; PG_VERSION_OPT=""; PG_BOOT=0; PG_USERCLUSTER=0; PG_SOCK_DIR=""; PG_FRESH=0; PG_ADMIN_HOST=""; PREREQ_EXTRA=""; OS=""
OPT_ANALYST_MODEL=""; OPT_COUNSEL_MODEL=""; OPT_ANALYST_BUDGET=""; OPT_TIMEOUT_S=""; REPLACE_LAUNCHERS=0; OPERATOR_DIR=""; OPERATOR_FORCE=0
GENPW=0; DAILY_CRON=""; ADOPT_CRON=0; SKIP_LA=0; SKIP_OP=0; WSL_AUTO=0
VERIFY_ARGS_SKIP=""
INFRA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="$INFRA_DIR/deploy"
INFRA_VERSION="${INFRA_VERSION_OVERRIDE-$(head -n 1 "$INFRA_DIR/share/VERSION" 2>/dev/null | tr -d ' \r\t')}"   # INFRA_VERSION_OVERRIDE: for the tests only   # the release number: the prefix is /opt/FinnDaemon-<version>
OPT_ROOT="${INFRA_OPT_ROOT:-/opt}"; SRV_PREFIX="$OPT_ROOT/FinnDaemon-$INFRA_VERSION"; SRV_LINK="$OPT_ROOT/FinnDaemon"; WS_PREFIX="$HOME/FinnDaemon"
LAUNCHD_DIR="${INFRA_LAUNCHD_DIR:-/Library/LaunchDaemons}"
URL_AN="${ANALYSTS_URL:-https://github.com/FinnancialDaemon/Analysts.git}"
URL_RG="${REGISTRAR_URL:-https://github.com/FinnancialDaemon/Registrar.git}"
URL_DF="${DATAFEEDER_URL:-https://github.com/FinnancialDaemon/DataFeeder.git}"
URL_NF="${NEWSFEEDER_URL:-https://github.com/FinnancialDaemon/NewsFeeder.git}"
URL_EH="${EVENTHUB_URL:-https://github.com/FinnancialDaemon/EventHub.git}"
URL_SC="${SCREENER_URL:-https://github.com/FinnancialDaemon/Screener.git}"   # placeholder by the sibling pattern: the Screener has no remote yet; set SCREENER_URL
URL_DK="${DESK_URL:-https://github.com/FinnancialDaemon/Desk.git}"   # placeholder: the Desk has no remote yet; set DESK_URL
URL_PX="${PROXY_URL:-https://github.com/FinnancialDaemon/Proxy.git}"   # placeholder: the Proxy has no remote yet; set PROXY_URL
URL_PR="${PREDICTOR_URL:-https://github.com/FinnancialDaemon/Predictor.git}"   # placeholder: the Predictor repository may not exist yet; absent = skipped with a message
URL_TR="${TRADING_URL:-https://github.com/bsdero/agentic_trading.git}"

uname_s() { printf '%s' "${INFRA_UNAME_S:-$(uname -s)}"; }   # INFRA_UNAME_S: for the tests only
die()  { echo "error: $*" >&2; exit 1; }
need() { [ $# -ge 2 ] || die "$1 needs a value"; }
GROUPS_TXT=""
# Starter groups: EXAMPLE, NOT A RECOMMENDATION (by size and liquidity; survivorship bias). US-listed stocks and ETFs only: the Cboe adapter answers
# 403 for futures, OTC ADRs and non-US data, so IBDRY, USTECH, NDX and GC are not listed (another provider is needed). ANT (Anthropic) is listed
# before it trades: Cboe answers 403 until the listing, the error is reported and skipped, and the scan level retries on its own interval. The
# volatility index is `_VIX` at Cboe (the `indices` group); symbols with digits such as _VIX3M are refused by the feeder's rule.
suggested_groups() { cat <<'GRP'
energy_power DUK NEE VST
oil_gas CVX XOM SHEL VLO
semis NVDA CRDO MU SNDK INTC MRVL AVGO AMD ARM QCOM LRCX TSM ON AMAT SKHY
tech AAPL MSFT NBIS DELL ORCL HPQ AMZN CRWD GOOGL IBM META CSCO IREN P ANT
consumer WMT PG COST DIS BJRI DLTR PEP ORLY MNSO MELI SONY
health UNH HIMS
pharma JNJ LLY PFE MRNA
autos TSLA
industrials HON RKLB
etfs SPY QQQ SOXX SOXL XSD XLV XLY XLP XLB XLF GLDM SPCX
indices _VIX
GRP
}
parse_groups() {   # stdin: `name: SYM SYM` or `name SYM SYM`, # comments -> `name SYM SYM`, upper-case symbols
  sed 's/#.*//; s/:/ /; s/,/ /g' | awk 'NF >= 2 { printf "%s", tolower($1); for (i = 2; i <= NF; i++) printf " %s", toupper($i); printf "\n" }'
}
# The fingerprint of the command line (without --dry-run, --yes and the approve flags): a step is recorded with it, so it is skipped only when the same command is run
# again. Another option can change what a step makes (a token for --register-opencode, a watch list, a manifest branch): then every step runs again, as it always did.
install_fingerprint() { printf '%s\n' "$@" | grep -vxE -e '--dry-run' -e '--yes' -e '--approve-sudo' -e '--approve-brew' | cksum | tr -d '\n' | tr ' ' '-'; }   # cksum is always there (python3 may not be installed yet)
INSTALL_FP="$(install_fingerprint "$@" 2>/dev/null)" || INSTALL_FP=""   # empty (a tool is missing): no step is ever skipped, the install is unaffected
# macOS, explicit --mode C (not the --profile alias, not upgrade/rollback): the complete Server+Workstation path of deploy/macos_c.sh
# (stack manifest, Homebrew PostgreSQL roles, the finndaemon supervisor). Everything else keeps the paths below.
_mc=0; _ma=""; _other=0
for _a in "$@"; do
  case "$_a" in --mode) _ma=1 ;; C) [ "$_ma" = 1 ] && _mc=1; _ma="" ;; upgrade|rollback|--remove-daily-cron|--verify|uninstall|--remove-systemd) _other=1; _ma="" ;; *) _ma="" ;; esac
done
# `--profile full` is the alias of mode C: with --calendar (which only the macOS mode C path schedules) it goes the same way, with --mode C in its place
if [ "$_mc" = 0 ] && [ "$_other" = 0 ] && [ "$(uname_s)" = Darwin ] && [ -x "$(dirname "$0")/deploy/macos_c.sh" ]; then
  _cal=0; _hm=0; _pf=""; _na=(); _ps=0
  for _a in "$@"; do
    if [ "$_ps" = 1 ]; then _ps=0; if [ "$_a" = full ]; then _pf=1; _na+=(C); else _na+=("$_a"); fi; continue; fi
    case "$_a" in --calendar) _cal=1; _na+=("$_a") ;; --mode) _hm=1; _na+=("$_a") ;; --profile) _ps=1; _na+=(--mode) ;; *) _na+=("$_a") ;; esac
  done
  if [ "$_pf" = 1 ] && [ "$_cal" = 1 ] && [ "$_hm" = 0 ]; then exec "$(dirname "$0")/deploy/macos_c.sh" "${_na[@]}"; fi
fi
if [ "$_mc" = 1 ] && [ "$_other" = 0 ] && [ "$(uname_s)" = Darwin ] && [ -x "$(dirname "$0")/deploy/macos_c.sh" ]; then exec "$(dirname "$0")/deploy/macos_c.sh" "$@"; fi
if [ "$_mc" = 1 ] && [ "$_other" = 0 ] && [ "$(uname_s)" = Linux ] && [ -x "$(dirname "$0")/deploy/linux_c.sh" ]; then exec "$(dirname "$0")/deploy/linux_c.sh" "$@"; fi
while [ $# -gt 0 ]; do
  case "$1" in
    --feeders-dir) need "$@"; FEEDERS_DIR="$2"; FEEDERS_SET=1; shift ;;
    --trading-dir) need "$@"; TRADING_DIR="$2"; shift ;;
    --finndaemon-home|--findaemon-home) need "$@"; FD_HOME="$2"; HOME_SET=1; shift ;;   # legacy alias findaemon-home
    --trading-home) need "$@"; TRADING_HOME_DIR="$2"; TRHOME_SET=1; shift ;;
    --profile) need "$@"; case "$2" in server|workstation|full|wsl) PROFILE="$2" ;; *) die "--profile takes: server, workstation, full or wsl" ;; esac; shift ;;
    --include) need "$@"; case "$2" in screener|hub|desk|proxy|operator|predictor|analysts|registrar|trading) INCLUDES="$INCLUDES $2" ;; *) die "--include takes screener, hub, desk, proxy, operator, predictor, analysts, registrar or trading" ;; esac; shift ;;
    --mode) need "$@"; MODE_OPT="$2"; shift ;;
    upgrade) MODE=upgrade ;;
    rollback) MODE=rollback ;;
    --local-hub-home) need "$@"; LH_HOME_OPT="$2"; shift ;;
    --analysts-home) need "$@"; AN_HOME_OPT="$2"; shift ;;
    --pg-version) need "$@"; PG_VERSION_OPT="$2"; shift ;;
    --postgres-boot) PG_BOOT=1 ;;
    --pg-user-cluster) PG_USERCLUSTER=1 ;;
    --pg-sock-dir) need "$@"; PG_SOCK_DIR="$2"; shift ;;
    --analyst-model) need "$@"; OPT_ANALYST_MODEL="$2"; shift ;;
    --counsel-model) need "$@"; OPT_COUNSEL_MODEL="$2"; shift ;;
    --analyst-budget-usd) need "$@"; OPT_ANALYST_BUDGET="$2"; shift ;;
    --timeout-s) need "$@"; OPT_TIMEOUT_S="$2"; shift ;;
    --replace-launchers) REPLACE_LAUNCHERS=1 ;;
    --operator-dir) need "$@"; OPERATOR_DIR="$2"; shift ;;
    --operator-force) OPERATOR_FORCE=1 ;;
    --daily-cron) need "$@"; DAILY_CRON="$2"; shift ;;
    --remove-daily-cron) MODE=cronremove ;;
    --adopt-daily-cron) ADOPT_CRON=1 ;;
    --server) SERVER=1 ;;
    --systemd) SYSTEMD=1 ;;
    --service-user) need "$@"; SVC_USER="$2"; shift ;;
    --approve-sudo) APPROVE_SUDO=1 ;;
    --generate-passwords) GENPW=1 ;;
    --allow-deadsnakes) ALLOW_DEADSNAKES=1 ;;
    --backup-dir) need "$@"; BACKUP_DIR="$2"; shift ;;
    --backup-calendar) need "$@"; BACKUP_CAL="$2"; shift ;;
    --offbox-cmd) need "$@"; OFFBOX_CMD="$2"; echo "WARNING: --offbox-cmd puts the command in this script's argument list: it shows in the process list (ps) and in your shell history while it runs. Safer: write it into <prefix>/etc/secrets/backup/offbox.cmd yourself (mode 600; the default of FINNDAEMON_OFFBOX_CMD_FILE) and leave this flag out." >&2; shift ;;
    --scan-calendar) need "$@"; SCAN_CAL="$2"; shift ;;
    --token-ttl) need "$@"; TOKEN_TTL="$2"; "$DEPLOY_DIR/tokenttl.sh" validate "$TOKEN_TTL" || exit 2; shift ;;
    --token-check-days) need "$@"; TOKEN_DAYS="$2"; shift ;;
    --screener-run-calendar) need "$@"; SC_RUN_CAL="$2"; SC_CAL_GIVEN="$SC_CAL_GIVEN run"; shift ;;
    --screener-grade-calendar) need "$@"; SC_GRADE_CAL="$2"; SC_CAL_GIVEN="$SC_CAL_GIVEN grade"; shift ;;
    --screener-drop-calendar) need "$@"; SC_DROP_CAL="$2"; SC_CAL_GIVEN="$SC_CAL_GIVEN drop"; shift ;;
    --screener-fetch-calendar) need "$@"; SC_FETCH_CAL="$2"; SC_CAL_GIVEN="$SC_CAL_GIVEN fetch"; shift ;;
    --pg-db-screener) need "$@"; PG_DB_SC="$2"; shift ;;
    --predictor-train-calendar) need "$@"; PR_TRAIN_CAL="$2"; shift ;;
    --predictor-score-calendar) need "$@"; PR_SCORE_CAL="$2"; shift ;;
    --min-disk-gb) need "$@"; MIN_DISK_GB="$2"; HAVE_MD=1; "$DEPLOY_DIR/mindisk.sh" validate "$MIN_DISK_GB" || exit 2; shift ;;
    --calendar) need "$@"; case "$2" in *=*) ;; *) die "--calendar takes NAME=EXPR (got '$2')" ;; esac; WS_CALS="$WS_CALS
$2"; shift ;;
    --hub-ingest-calendar) need "$@"; HB_ING_CAL="$2"; shift ;;
    --hub-track-calendar) need "$@"; HB_TRK_CAL="$2"; shift ;;
    --desk-run-calendar) need "$@"; DK_RUN_CAL="$2"; shift ;;
    --proxy-allow-networks) need "$@"; PX_NETS="$2"; shift ;;
    --pg-db-hub) need "$@"; PG_DB_HB="$2"; shift ;;
    --desk-user) need "$@"; DESK_USER="$2"; shift ;;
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
    --pg-db-registrar) need "$@"; PG_DB_RG="$2"; shift ;;
    --pg-admin-user) need "$@"; PG_ADMIN="$2"; shift ;;
    --timescaledb) TSDB=1 ;;
    --token-name) need "$@"; TOKEN_NAME="$2"; shift ;;
    --contact) need "$@"; CONTACT="$2"; shift ;;
    --start) START=1 ;;
    --operate) OPERATE=1; START=1 ;;
    --no-check) NO_CHECK=1 ;;
    --feeder-instance) need "$@"; FEEDER_INSTANCE="$2"; shift ;;
    --symbols) need "$@"; DF_SYMBOLS="$DF_SYMBOLS $(printf '%s' "$2" | tr ',' ' ' | tr '[:lower:]' '[:upper:]')"; shift ;;
    --history-days) need "$@"; HIST_DAYS="$2"; shift ;;
    --benchmark) need "$@"; BENCH="$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')"; shift ;;
    --registrar-seed-examples) SEED_EX=1 ;;
    --first-run) FIRST_RUN=1 ;;
    --suggested-tickers) GROUPS_TXT="$GROUPS_TXT
$(suggested_groups)" ;;
    --tickers-file) need "$@"; [ -r "$2" ] || die "--tickers-file: cannot read $2"; GROUPS_TXT="$GROUPS_TXT
$(parse_groups < "$2")"; shift ;;
    --registrar-home) need "$@"; RG_HOME_OPT="$2"; shift ;;
    --register-mcp) REGMCP=1 ;;
    --skip) need "$@"
      case "$2" in datafeeder) SKIP_DF=1 ;; newsfeeder) SKIP_NF=1 ;; eventhub) SKIP_EH=1 ;; trading) SKIP_TR=1 ;; analysts) SKIP_AN=1 ;; registrar) SKIP_RG=1 ;; screener) SKIP_SC=1 ;;
        launchers) SKIP_LA=1 ;; operator) SKIP_OP=1 ;;
        *) die "--skip takes datafeeder, newsfeeder, eventhub, screener, analysts, registrar, trading, launchers or operator" ;; esac; shift ;;
    --yes|--non-interactive) YES=1 ;;
    --dry-run) DRY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

# which system is this: macos, linux or wsl2 (WSL is read from /proc/version; INFRA_PROC_VERSION: tests only)
detect_os() {
  case "$(uname_s)" in
    Darwin) OS=macos ;;
    Linux) if grep -qi microsoft "${INFRA_PROC_VERSION:-/proc/version}" 2>/dev/null; then OS=wsl2; else OS=linux; fi ;;
    *) OS="" ;;
  esac
}
detect_os
# install modes (design.md 4.14): --mode A|B|C; --profile server|workstation|full is an alias for one release
case "$MODE_OPT" in ''|A|B|C) ;; *) die "--mode takes A, B or C" ;; esac
if [ -z "$MODE_OPT" ] && [ -z "$PROFILE" ] && [ "$SERVER" = 0 ] && [ "$YES" = 0 ] && [ "$MODE" = install ] && [ -t 0 ] && [ "$OS" != wsl2 ]; then
  printf 'Install mode: A) server  B) workstation  C) full (server and workstation on this machine)   [no default; Enter = the older, mode-less install]: ' >&2
  read -r MODE_OPT || true
  MODE_OPT="$(printf '%s' "$MODE_OPT" | tr '[:lower:]' '[:upper:]')"; case "$MODE_OPT" in A|B|C) ;; *) MODE_OPT="" ;; esac
fi
if [ -n "$MODE_OPT" ]; then
  case "$MODE_OPT" in A) want_p=server ;; B) want_p=workstation ;; C) want_p=full ;; esac
  if [ -n "$PROFILE" ] && [ "$PROFILE" != "$want_p" ]; then die "--mode $MODE_OPT conflicts with --profile $PROFILE (--profile is only an alias: server = A, workstation = B, full = C)"; fi
  PROFILE="$want_p"; IMODE="$MODE_OPT"; [ "$IMODE" != A ] || MODE_A_EXPLICIT=1
elif [ "$PROFILE" = server ] || [ "$PROFILE" = workstation ] || [ "$PROFILE" = full ]; then
  case "$PROFILE" in server) IMODE=A ;; workstation) IMODE=B ;; full) IMODE=C ;; esac
  ALIAS_NOTE="--profile $PROFILE is the alias of --mode $IMODE (kept for one release; use --mode $IMODE)"
fi
[ "$MODE" != upgrade ] && [ "$MODE" != rollback ] || [ -n "$IMODE" ] || { IMODE=A; PROFILE=server; }
[ "$IMODE" = A ] && [ "$OS" = macos ] && MAC_A=1
[ "$MAC_A" = 0 ] || ROOT_GRP=wheel
# WSL with no profile named: the user-level wsl profile (a server only when you ask for --server / --profile server)
if [ -z "$PROFILE" ] && [ "$SERVER" = 0 ] && [ "$OS" = wsl2 ]; then PROFILE=wsl; WSL_AUTO=1; fi
if [ "$PROFILE" = wsl ]; then
  [ "$SERVER" = 0 ] || die "--profile wsl is the user-level install; --server is the server path: choose one"
  [ "$MODE" != install ] || true
  PREREQ_EXTRA="cron"
fi
# install profiles (deploy/installprofile.sh): workstation and full are user-level installs with a PRIVATE EventHub (instance local, 8714)
case "$PROFILE" in
  workstation|full)
    IP_WS=1
    [ "$SERVER" = 0 ] || die "--profile $PROFILE is a user-level install: drop --server"
    [ "$SYSTEMD" = 0 ] || die "--profile $PROFILE installs no systemd units (the Server profile does)"
    [ -z "$INCLUDES" ] || die "--include is only for --profile server"
    [ "$SKIP_EH" = 0 ] || die "--profile $PROFILE needs the private EventHub (instance local, port 8714): do not skip eventhub"
    [ "$SKIP_AN" = 0 ] || die "--profile $PROFILE installs the Analysts: do not skip them"
    SKIP_TR=1
    if [ "$PROFILE" = workstation ]; then SKIP_DF=1; SKIP_NF=1
    else [ "$SKIP_DF" = 0 ] && [ "$SKIP_NF" = 0 ] || die "--profile full installs the whole Server side too: do not skip datafeeder or newsfeeder"; fi
    if [ "$PG_MODE" = install ] && [ "$(uname_s)" = Linux ]; then die "--profile $PROFILE does not install PostgreSQL on Linux (that would be a sudo path): use --postgres existing, or install it yourself"; fi ;;
  *) [ -z "$INCLUDES" ] || [ "$PROFILE" = server ] || die "--include is only for --profile server" ;;
esac
case "$PG_VERSION_OPT" in ''|[0-9]|[0-9][0-9]) ;; *) die "--pg-version takes a major version such as 16" ;; esac
[ -n "$PG_SOCK_DIR" ] || PG_SOCK_DIR="$HOME/.pgsock"
case "$PG_SOCK_DIR" in /*) ;; *) die "--pg-sock-dir takes an absolute folder" ;; esac
if [ "$PG_USERCLUSTER" = 1 ]; then   # a unix socket path (<dir>/.s.PGSQL.<port>) must fit the OS limit (104 bytes on macOS, 108 on Linux): we keep it under 100
  case "${PG_PORT:-5432}" in ''|*[!0-9]*) die "--pg-port takes a number" ;; esac
  sockpath="$PG_SOCK_DIR/.s.PGSQL.${PG_PORT:-5432}"
  [ "$(printf '%s' "$sockpath" | wc -c | tr -d ' ')" -lt 100 ] || die "the socket path $sockpath is $(printf '%s' "$sockpath" | wc -c | tr -d ' ') characters; a unix socket path must be shorter than 100. Your home folder is too long for ~/.pgsock: choose a short folder with --pg-sock-dir DIR (for example --pg-sock-dir /tmp/pg-$(id -un))"
fi
case "$OPT_ANALYST_BUDGET" in ''|*[!0-9.]*) [ -z "$OPT_ANALYST_BUDGET" ] || die "--analyst-budget-usd takes a number" ;; esac
case "$OPT_TIMEOUT_S" in ''|*[!0-9]*) [ -z "$OPT_TIMEOUT_S" ] || die "--timeout-s takes a number of seconds" ;; esac
for v in "$OPT_ANALYST_MODEL" "$OPT_COUNSEL_MODEL"; do [ -z "$v" ] || printf '%s' "$v" | grep -qE '^[A-Za-z0-9._:/@+-]*$' || die "--analyst-model/--counsel-model: a model name (letters, digits and . _ : / @ + -)"; done
if [ -n "$DAILY_CRON" ]; then
  printf '%s' "$DAILY_CRON" | grep -qE '^@(hourly|daily|midnight|weekly|monthly|yearly|annually)$|^([0-9*/,A-Za-z-]+ +){4}[0-9*/,A-Za-z-]+$' \
    || die "--daily-cron takes a crontab time spec: five fields (MIN HOUR DOM MON DOW; digits and * / , - only) or @daily, @weekly...; got '$DAILY_CRON'"
fi
[ "$SKIP_AN" -eq 1 ] || [ -z "$AN_HOME_OPT" ] || [ "$SERVER" = 0 ] || die "--analysts-home is not for the server path (its data is under the data home)"
# D73 (2026-12-20): the Screener job schedules have owner-approved defaults (DECISIONS.md 73) applied
# only when the owner did not pass the flag; the literal "none" installs no timer for that job.
SC_RUN_CAL="${SC_RUN_CAL:-Mon..Fri 17:30 America/New_York}"
SC_GRADE_CAL="${SC_GRADE_CAL:-Mon..Fri 17:45 America/New_York}"
SC_DROP_CAL="${SC_DROP_CAL:-Mon..Fri *-*-* *:0/30 America/New_York}"
SC_FETCH_CAL="${SC_FETCH_CAL:-hourly}"
# the server profile is a bundle the person chose by name; each piece is still shown in the plan and asked about before sudo
if [ "$PROFILE" = server ]; then
  SERVER=1; SYSTEMD=1; VERIFY_END=1; START=1; TSDB=1; REGMCP=0
  [ -z "$PG_MODE" ] && PG_MODE=install
  if [ "$MODE_A_EXPLICIT" = 1 ]; then case "$PG_MODE" in install|no) ;; *) die "--mode A installs PostgreSQL here (--postgres install, the default) or none (--postgres no: SQLite feeders)" ;; esac
  else [ "$PG_MODE" = install ] || die "--profile server installs PostgreSQL here: drop --postgres $PG_MODE"; fi
  [ "$PG_MODE" = install ] || TSDB=0
  if [ "$MAC_A" = 1 ]; then SYSTEMD=0; VERIFY_END=0; START=0; TSDB=0; fi
  # design.md 4.3: the Server profile is the Server's components; the Workstation's (Analysts W4/W5, Registrar W7, trading) stay off it unless named
  case " $INCLUDES " in *" screener "*) SKIP_SC=0 ;; esac
  case " $INCLUDES " in *" hub "*) SKIP_HB=0 ;; esac
  case " $INCLUDES " in *" desk "*) SKIP_DK=0 ;; esac
  case " $INCLUDES " in *" proxy "*) SKIP_PX=0 ;; esac
  case " $INCLUDES " in *" operator "*) SKIP_S11=0 ;; esac
  case " $INCLUDES " in *" predictor "*) SKIP_PR=0 ;; esac
  for p in analysts registrar trading; do
    case " $INCLUDES " in *" $p "*) ;; *) case "$p" in analysts) SKIP_AN=1 ;; registrar) SKIP_RG=1 ;; trading) SKIP_TR=1 ;; esac ;; esac
  done
  [ "$SKIP_RG" = 0 ] || IP_RG_WHY="not part of the Server profile (a Workstation component, W7); --include registrar adds it"
  [ "$SKIP_SC" = 1 ] && [ -n "$SC_CAL_GIVEN" ] && die "--screener-*-calendar needs --include screener"
  [ "$SKIP_AN" = 1 ] && [ -n "$SCAN_CAL" ] && die "--scan-calendar requests the Analysts' daily scan: the Analysts are a Workstation component, not in the Server profile (add --include analysts)"
fi
[ "$PROFILE" = server ] || case " $INCLUDES " in *" hub "*|*" desk "*|*" proxy "*|*" operator "*|*" predictor "*) die "--include hub, desk, proxy, operator and predictor are for --mode A (--profile server) only (Server components)" ;; esac
[ "$SKIP_PR" = 0 ] || [ -z "$PR_TRAIN_CAL$PR_SCORE_CAL" ] || die "$([ -z "$PR_TRAIN_CAL" ] || echo --predictor-train-calendar)$([ -z "$PR_TRAIN_CAL" ] || [ -z "$PR_SCORE_CAL" ] || echo ' and ')$([ -z "$PR_SCORE_CAL" ] || echo --predictor-score-calendar) needs --include predictor (Linux systemd OnCalendar; there is no default calendar)"
[ "$MAC_A" = 0 ] || [ -z "$PR_TRAIN_CAL$PR_SCORE_CAL" ] || die "--predictor-train-calendar and --predictor-score-calendar are Linux systemd OnCalendar flags: on macOS use --mode C with --calendar predictor-train=EXPR (or predictor-score=EXPR)"
if [ -n "$WS_CALS" ]; then
  case "$IMODE" in B|C) ;; *) die "--calendar NAME=EXPR schedules the Workstation jobs: use --mode B or --mode C (the Server jobs have their own --*-calendar flags)" ;; esac
  case " $WS_CALS " in *"personal-label="*|*"personal-track="*)
    [ "$SKIP_RG" = 0 ] || die "--calendar personal-label / personal-track run the personal Registrar: it is skipped (--skip registrar), so there is nothing to schedule"
    [ "$PG_MODE" != no ] || die "--calendar personal-label / personal-track need the personal Registrar, which is PostgreSQL only: do not combine them with --postgres no" ;; esac
  [ "$OS" != macos ] || die "on macOS --calendar belongs to --mode C (launchd agents, deploy/macos_c.sh); --mode $IMODE does not schedule jobs"
  WS_CALS="${WS_CALS#
}"
  while IFS= read -r _c; do
    case "${_c%%=*}" in personal-label|personal-track|submissions-poll) ;; *) die "--calendar: '${_c%%=*}' is not a Workstation job here (personal-label, personal-track, submissions-poll; the Server jobs have the --*-calendar flags)" ;; esac
    [ -n "${_c#*=}" ] || die "--calendar ${_c%%=*}= needs an expression (no default exists)"
    printf '%s' "${_c#*=}" | grep -qE '^[-A-Za-z0-9 :*,./~]*$' || die "calendar expressions: letters, digits, space and : * , . / ~ - only"
  done <<EOCAL
$WS_CALS
EOCAL
fi
[ "$SKIP_HB" = 1 ] && [ -n "$HB_ING_CAL$HB_TRK_CAL" ] && die "--hub-*-calendar needs --include hub"
[ "$SKIP_DK" = 1 ] && [ -n "$DK_RUN_CAL" ] && die "--desk-run-calendar needs --include desk"
[ "$SKIP_PX" = 1 ] && [ -n "$PX_NETS" ] && die "--proxy-allow-networks needs --include proxy"
if [ "$SKIP_HB" = 0 ] && [ "$SKIP_RG" = 0 ]; then die "--include hub and --include registrar cannot be combined: both would own the same registrar_owner, registrar_app ... roles of the one PostgreSQL cluster (the Server installs no Workstation Registrar, design.md 4.3)"; fi
if [ "$SKIP_PX" = 0 ]; then
  [ -n "$PX_NETS" ] || die "--include proxy needs --proxy-allow-networks 'CIDR [CIDR...]' (the private networks that may reach the Proxy; there is no default)"
  printf '%s' "$PX_NETS" | grep -qE '^[0-9A-Fa-f:./ ]+$' || die "--proxy-allow-networks: CIDR ranges separated by spaces (hex digits, . : / only)"
fi
printf '%s' "$DESK_USER" | grep -qE '^[a-z_][a-z0-9_-]{0,31}$' || die "--desk-user: a plain lowercase account name"
[ "$SKIP_DK" = 1 ] || [ "$DESK_USER" != "$SVC_USER" ] || die "--desk-user must differ from the service user (the model credential never sits in the service user's reach)"
[ "$SKIP_HB" = 1 ] || [ "$PG_MODE" != no ] || die "the Registrar-Hub is PostgreSQL only: do not combine --include hub with --postgres no"
[ "$SKIP_SC" = 1 ] || [ "$PG_MODE" != no ] || die "the Screener is PostgreSQL only: do not combine --include screener with --postgres no"
[ "$SKIP_PR" = 1 ] || [ "$PG_MODE" != no ] || die "the Predictor is PostgreSQL only (its database predictor): do not combine --include predictor with --postgres no"
if [ "$PG_MODE" = install ]; then   # on Linux the installed server comes with the service account and the DBA-script roles; the wsl profile is user-level
  [ "$(uname_s)" = Linux ] && [ "$PROFILE" != wsl ] && [ "$IP_WS" = 0 ] && SERVER=1
fi
if [ "$SYSTEMD" = 1 ] && [ "$SERVER" = 0 ]; then die "--systemd belongs to the server path: add --server (or --profile server)"; fi
[ "$SERVER" = 0 ] || [ -n "$IMODE" ] || { IMODE=A; ALIAS_NOTE="--server is the older spelling of --mode A (kept for one release)"; }
if [ "$YES" = 1 ] && [ -z "$IMODE" ] && [ "$MODE" = install ]; then
  echo "DEPRECATED: this --yes run names no install mode, so it runs the older mode-less install; name the mode: --mode A|B|C (A server, B workstation, C full). The mode-less install goes away: removal in v2.2." >&2
fi
# mode C: the personal Registrar gets its OWN database and its own five roles in the one existing cluster (roles are cluster-wide and the Hub's Registrar owns the plain names)
if [ "$IMODE" = C ]; then
  [ "$PG_DB_RG" = registrar ] || [ "$PG_DB_RG" = registrar_personal ] || die "--pg-db-registrar is not used in mode C: the personal database is registrar_personal (roles registrar_personal_owner|app|ro|release|predictor)"
  PG_PERSONAL=1; PG_DB_RG=registrar_personal
fi
case "$IMODE" in
  A|C) PFX="$SRV_PREFIX" ;;
  B) PFX="$WS_PREFIX" ;;
esac
case "$IMODE" in
  B|C)   # the Workstation part: homes inside $HOME/FinnDaemon unless the person named them
    [ -n "$AN_HOME_OPT" ] || AN_HOME_OPT="$WS_PREFIX/var/analysts"
    [ -n "$RG_HOME_OPT" ] || RG_HOME_OPT="$WS_PREFIX/var/registrar"
    [ -n "$LH_HOME_OPT" ] || LH_HOME_OPT="$WS_PREFIX/var/eventhub-local"
    [ "$FEEDERS_SET" = 1 ] || FEEDERS_DIR="$PFX/lib"
    [ "$HOME_SET" = 1 ] || { if [ "$IMODE" = B ]; then FD_HOME="$WS_PREFIX/var/server-none"; else FD_HOME="$SRV_PREFIX/var"; fi; }
    [ "$TRHOME_SET" = 1 ] || TRADING_HOME_DIR="$HOME/.trading" ;;
esac
if [ "$SERVER" = 1 ]; then
  [ "$FEEDERS_SET" = 1 ] || FEEDERS_DIR="$SRV_PREFIX/lib"
  [ "$HOME_SET" = 1 ] || FD_HOME="$SRV_PREFIX/var"
  [ "$TRHOME_SET" = 1 ] || TRADING_HOME_DIR="$FD_HOME/trading"
  [ "$TRADING_DIR" = "$HOME/agentic_trading" ] && TRADING_DIR="$FEEDERS_DIR/agentic_trading"
  REGMCP=0   # no Claude Code on the server: no `claude mcp add`, no --register-mcp-run (OpenCode: --register-opencode)
fi
[ -z "$IMODE" ] || printf '%s' "$INFRA_VERSION" | grep -qE '^[0-9]+\.[0-9]+(\.[0-9]+)?$' || die "share/VERSION must hold one release number such as 2.1 (got '$INFRA_VERSION'): the prefix is /opt/FinnDaemon-<version>"
printf '%s' "$SVC_USER" | grep -qE '^[a-z_][a-z0-9_-]{0,31}$' || die "--service-user: a plain lowercase account name"
case "$HIST_DAYS" in ''|*[!0-9]*) die "--history-days takes a number of days" ;; esac
[ "$HIST_DAYS" -ge 30 ] || die "--history-days: at least 30"
DF_SYMBOLS="$(printf '%s' "$DF_SYMBOLS" | tr -s ' ' | sed 's/^ //; s/ $//')"
for v in $DF_SYMBOLS "$BENCH"; do printf '%s' "$v" | grep -qE '^[A-Z0-9^_][A-Z0-9.^_-]{0,14}$' || die "--symbols/--benchmark: a ticker (letters, digits, . ^ -); got '$v'"; done
[ -z "$FEEDER_INSTANCE" ] || printf '%s' "$FEEDER_INSTANCE" | grep -qE '^[a-z][a-z0-9_-]{0,19}$' || die "--feeder-instance: a lowercase letter, then letters, digits, - or _ (at most 20)"
for v in "$BACKUP_CAL" "$SCAN_CAL" "$SC_RUN_CAL" "$SC_GRADE_CAL" "$SC_DROP_CAL" "$SC_FETCH_CAL" "$HB_ING_CAL" "$HB_TRK_CAL" "$DK_RUN_CAL" "$PR_TRAIN_CAL" "$PR_SCORE_CAL"; do
  [ -z "$v" ] || [ "$v" = none ] || printf '%s' "$v" | grep -qE '^[-A-Za-z0-9 :*,./_~]*$' || die "calendar expressions: letters, digits, space and : * , . / _ ~ - only (or 'none')"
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
  local a=""; ASK_EOF=0; read -r a || ASK_EOF=1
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
# shellcheck source=deploy/stack.sh
. "$DEPLOY_DIR/stack.sh"
# shellcheck source=deploy/installprofile.sh
. "$DEPLOY_DIR/installprofile.sh"
# shellcheck source=deploy/modes.sh
. "$DEPLOY_DIR/modes.sh"

# the two modes that are not an install
if [ "$MODE" = remove ]; then
  server_remove
  exit 0
fi
if [ "$MODE" = cronremove ]; then
  cron_remove
  exit 0
fi
if [ "$MODE" = upgrade ]; then modes_upgrade; exit $?; fi
if [ "$MODE" = rollback ]; then modes_rollback; exit $?; fi
if [ "$MODE" = install ] && [ -n "$IMODE" ]; then modes_check_backup_dir; fi
if [ "$MODE" = verify ] && [ "$IP_WS" = 1 ]; then   # workstation / full: only the profile's own checks (deploy/verify.sh is the Server's)
  ip_homes; VERIFY_FAILED=0
  ip_verify
  [ "$VERIFY_FAILED" -eq 0 ]; exit $?
fi
if [ "$MODE" = verify ]; then
  va=(--home "$FD_HOME" --code-dir "$FEEDERS_DIR" --user "$SVC_USER")
  [ $SKIP_DF -eq 1 ] && va+=(--skip datafeeder); [ $SKIP_NF -eq 1 ] && va+=(--skip newsfeeder)
  [ $SKIP_EH -eq 1 ] && va+=(--skip eventhub); [ $SKIP_AN -eq 1 ] && va+=(--skip analysts); [ $SKIP_RG -eq 1 ] && va+=(--skip registrar); [ $SKIP_SC -eq 1 ] && va+=(--skip screener); [ $SKIP_PR -eq 1 ] && va+=(--skip predictor); [ $SKIP_HB -eq 1 ] && va+=(--skip registrar-hub); [ $SKIP_DK -eq 1 ] && va+=(--skip desk); [ $SKIP_PX -eq 1 ] && va+=(--skip proxy)
  echo "+ $DEPLOY_DIR/verify.sh ${va[*]}"
  [ "$DRY" -eq 1 ] && exit 0
  exec "$DEPLOY_DIR/verify.sh" "${va[@]}"
fi

# ---------------------------------------------------------------------------------------------------------------
# 1. detect the environment
detect() {
  step "1. This machine"
  [ -n "$OS" ] || die "unsupported system $(uname_s); use macOS, Linux or WSL2"
  note "system: $OS ($(uname -m))"
  if [ "$PROFILE" = wsl ]; then
    if [ "$WSL_AUTO" = 1 ]; then note "profile: wsl (chosen automatically because WSL was detected; --server or --profile server asks for the server path instead)"
    else note "profile: wsl"; fi
    note "the wsl profile is a user-level install: no service account, no systemd units, homes under \$HOME"
  fi
  if [ "$SERVER" = 1 ] && [ "$MAC_A" = 0 ]; then
    case "$OS" in linux|wsl2) ;; *) die "the server path is for Ubuntu Linux (or macOS in mode A)" ;; esac
  fi
  if { [ "$SERVER" = 1 ] && [ "$MAC_A" = 0 ]; } || [ "$PROFILE" = wsl ]; then
    case "$OS" in linux|wsl2) ;; *) die "--profile wsl is for Ubuntu on WSL (or plain Ubuntu)" ;; esac
    detect_ubuntu
  fi

  PY=""
  if command -v python3.12 >/dev/null 2>&1; then PY="$(command -v python3.12)"; fi
  if [ -z "$PY" ] && command -v python3 >/dev/null 2>&1 \
     && python3 -c 'import sys; sys.exit(0 if sys.version_info[:2] == (3, 12) else 1)' 2>/dev/null; then
    PY="$(command -v python3)"
  fi
  if [ -z "$PY" ] && { { [ "$SERVER" = 1 ] && [ "$MAC_A" = 0 ]; } || [ "$PROFILE" = wsl ]; }; then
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
  elif { [ "$SERVER" = 1 ] && [ "$MAC_A" = 0 ]; } || [ "$PROFILE" = wsl ]; then note "git: not found; the apt step below installs it"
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
  mindisk_report
}
mindisk_report() {   # --min-disk-gb N: WARN (never FAIL) below N GB on the prefix disk and the PostgreSQL data disk; unset = nothing is judged
  [ "$HAVE_MD" = 1 ] || return 0
  local pgd args=() r
  if [ -n "$PFX" ]; then args+=("prefix=$PFX"); else args+=("home=$FD_HOME"); fi
  case "${PG_HOST:-localhost}" in localhost|127.0.0.1|"") ;; *) pgd="remote" ;; esac
  if [ "${pgd:-}" = remote ]; then note "min-disk postgres: the server is on $PG_HOST: its disk is not checked from here"
  else
    if [ "$PG_USERCLUSTER" = 1 ]; then pgd="$HOME/.pgdata"; elif [ "$OS" = macos ]; then pgd="$(brew --prefix 2>/dev/null || true)/var"; else pgd="/var/lib/postgresql"; fi
    args+=("postgres=$pgd")
  fi
  "$DEPLOY_DIR/mindisk.sh" rows "$MIN_DISK_GB" "${args[@]}" | sed 's/^/   /'
}

# ---------------------------------------------------------------------------------------------------------------
# 2. the wizard
wizard_groups() {   # offered, not imposed: skipping (the first choice, so Enter) adopts nothing
  say "" >&2
  say "Starter ticker groups (EXAMPLE, NOT A RECOMMENDATION: chosen by size and liquidity; survivorship bias). The Cboe adapter covers US-listed stocks and ETFs" >&2
  say "only; a symbol it refuses is reported and skipped. Each group becomes a DataFeeder list on the 'scan' level, with about 9 years of history." >&2
  suggested_groups | sed 's/^/   /' >&2
  menu "What do you want to do with them?" "Skip: adopt nothing" "Accept all" "Pick groups" "Edit: type my own groups"
  case "$REPLY" in
    2) GROUPS_TXT="$(suggested_groups)" ;;
    3) ask "Groups to take (names, space separated):" ""
       local want=" $(lower "$REPLY") " g rest
       GROUPS_TXT="$(suggested_groups | while read -r g rest; do case "$want" in *" $g "*) echo "$g $rest" ;; esac; done)" ;;
    4) ask "Your groups as 'name: SYM SYM; name2: SYM' :" ""
       GROUPS_TXT="$(printf '%s\n' "$REPLY" | tr ';' '\n' | parse_groups)" ;;
    *) GROUPS_TXT="" ;;
  esac
}
tokens_needed() {   # 0 only when a selected component will really run mk_token / `tokens create` (mirrors each mk_token call site)
  local df_nf=1; [ "$SKIP_DF" -eq 0 ] || [ "$SKIP_NF" -eq 0 ] || df_nf=0
  [ "$SKIP_AN" -eq 0 ] && { [ "$df_nf" = 1 ] || [ "$SKIP_EH" -eq 0 ]; } && return 0   # analysts: DataFeeder, NewsFeeder and EventHub tokens
  [ "$SKIP_RG" -eq 0 ] && [ "$SKIP_DF" -eq 0 ] && return 0                           # registrar: DataFeeder token
  [ "$SKIP_TR" -eq 0 ] && [ "$SKIP_DF" -eq 0 ] && return 0
  [ "$SERVER" = 1 ] && [ "$SKIP_SC" -eq 0 ] && [ "$df_nf" = 1 ] && return 0          # screener: DataFeeder / NewsFeeder tokens
  [ "$SERVER" = 1 ] && [ "$SKIP_HB" -eq 0 ] && [ "$SKIP_DF" -eq 0 ] && return 0      # registrar-hub: DataFeeder token
  [ "$SKIP_EH" -eq 0 ] && [ "$PROFILE" != workstation ] && { [ "$df_nf" = 1 ] || [ "$REGMCP" = 1 ] || [ "$REGOC" = 1 ]; } && return 0
  [ "$REGOC" = 1 ] && [ "$df_nf" = 1 ] && return 0
  return 1
}
tokens_ttl_resolve() {   # --token-ttl is required when tokens are created: asked in the wizard (no preset value), refused with --yes / --dry-run
  tokens_needed || return 0
  [ -z "$TOKEN_TTL" ] || return 0
  if [ "$YES" -eq 1 ] || [ "$DRY" -eq 1 ]; then die "--token-ttl D is required (e.g. --token-ttl 30d; 1d to 90d, no default): every token this install creates gets it as --ttl"; fi
  while [ -z "$TOKEN_TTL" ]; do
    ask "Lifetime of the tokens this install creates, in days written Nd (1d to 90d, e.g. 30d; no default):" ""
    if [ -z "$REPLY" ] && [ "${ASK_EOF:-0}" = 1 ]; then die "--token-ttl D is required (e.g. --token-ttl 30d; 1d to 90d, no default) and the input ended before it was given"; fi
    if [ -z "$REPLY" ]; then echo "an answer is required" >&2; continue; fi
    if "$DEPLOY_DIR/tokenttl.sh" validate "$REPLY"; then TOKEN_TTL="$REPLY"; fi
  done
}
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

  # the Registrar has no SQLite backend, and its five roles need passwords typed at psql's hidden prompt
  RG_SKIP_WHY="$IP_RG_WHY"
  if [ $SKIP_RG -eq 0 ]; then
    if [ "$PG_MODE" = no ]; then SKIP_RG=1; RG_SKIP_WHY="needs PostgreSQL (--postgres existing|install); it has no SQLite backend"
    elif [ "$SERVER" = 0 ] && [ "$YES" -eq 1 ] && [ "$DRY" -eq 0 ]; then SKIP_RG=1; RG_SKIP_WHY="its five roles ask for passwords at psql's hidden prompt: run without --yes"; fi
  fi

  if [ "$PG_MODE" = install ]; then
    case "$OS" in
      linux|wsl2) [ "$SERVER" = 1 ] || [ "$PROFILE" = wsl ] || die "internal: installing PostgreSQL on Linux goes through the server path" ;;
      macos) [ "$HAVE_BREW" -eq 1 ] || die "installing PostgreSQL on macOS needs Homebrew (https://brew.sh); install it or choose 'existing'" ;;
    esac
    PG_HOST="localhost"
    if [ "$PG_USERCLUSTER" = 1 ]; then PG_PORT="${PG_PORT:-5432}"   # a cluster you own may listen on another port
    else [ -z "$PG_PORT" ] || [ "$PG_PORT" = 5432 ] || die "--pg-port ${PG_PORT} with --postgres install is only for --pg-user-cluster (an installed server listens on 5432); use --postgres existing for a server elsewhere"; PG_PORT="5432"; fi
    if [ "$SERVER" = 1 ] && [ "$MAC_A" = 0 ]; then PG_USER=""; else PG_USER="${PG_USER:-finndaemon}"; fi   # macOS mode A: the Homebrew server runs as you and needs a role name
    [ "$PROFILE" != wsl ] || PREREQ_EXTRA="cron postgresql-$PGV postgresql-client-$PGV"
  fi

  if [ "$PG_MODE" = existing ]; then
    [ -n "$PG_HOST" ] || { ask "PostgreSQL host:" "localhost"; PG_HOST="$REPLY"; }
    [ -n "$PG_PORT" ] || { ask "PostgreSQL port:" "5432"; PG_PORT="$REPLY"; }
    [ -n "$PG_USER" ] || { ask "PostgreSQL user (it should be allowed to create databases):" "finndaemon"; PG_USER="$REPLY"; }
    PG_PASS="${INFRA_PG_PASSWORD:-}"
    if [ -z "$PG_PASS" ]; then ask_secret "Password for $PG_USER (hidden):"; PG_PASS="$REPLY"; fi
    [ -n "$PG_PASS" ] || die "a password is needed (INFRA_PG_PASSWORD or the prompt)"
    if [ "$YES" -eq 0 ]; then
      ask "Database name for DataFeeder:" "$PG_DB_DF"; PG_DB_DF="$REPLY"
      ask "Database name for NewsFeeder:" "$PG_DB_NF"; PG_DB_NF="$REPLY"
      [ $SKIP_RG -eq 0 ] && [ "$PG_PERSONAL" = 0 ] && { ask "Database name for the Registrar:" "$PG_DB_RG"; PG_DB_RG="$REPLY"; }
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
  if [ $SKIP_RG -eq 0 ] && [ "$SERVER" = 0 ]; then
    if [ -z "$PG_ADMIN" ] && [ "$YES" -eq 0 ]; then ask "PostgreSQL superuser that creates the Registrar's five roles (psql asks for its password if needed):" "$(id -un)"; PG_ADMIN="$REPLY"; fi
    [ -n "$PG_ADMIN" ] || PG_ADMIN="$(id -un)"
  fi
  if [ "$YES" -eq 0 ]; then
    say "" >&2
    say "Locations. Press Enter to accept each default." >&2
    ask "Folder for DataFeeder, NewsFeeder, EventHub, Analysts and Registrar:" "$FEEDERS_DIR"; FEEDERS_DIR="$(expand "$REPLY")"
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
      if [ -z "${GROUPS_TXT// /}" ]; then wizard_groups; fi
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
  tokens_ttl_resolve
  if [ "$SERVER" = 1 ]; then
    [ "$SYSTEMD" = 0 ] || [ "$HAVE_SYSTEMD" = 1 ] || [ "$DRY" = 1 ] || die "systemd is not running on this machine, so --systemd cannot be used"
    if [ -n "$BACKUP_DIR" ]; then if modes_under_home "$BACKUP_DIR"; then [ "$SYSTEMD" = 0 ] || die "the backup unit runs with ProtectHome=yes: choose a --backup-dir outside /home (e.g. /srv/finndaemon-backup or a mounted disk)"; fi; fi
    [ -z "$OFFBOX_CMD" ] || [ -n "$BACKUP_DIR" ] || die "--offbox-cmd needs --backup-dir"
    [ "$SYSTEMD" = 1 ] || [ "$MAC_A" = 1 ] || [ -z "$BACKUP_DIR$SCAN_CAL$TOKEN_DAYS" ] || note "backup/scan/token-check timers need the systemd units: they are not installed without --systemd"
    if [ "$PROFILE" = server ] && [ -z "$BACKUP_DIR" ]; then die "--profile server includes backups: give --backup-dir DIR (there is no default location)"; fi
  fi

  case "$TOKEN_NAME" in [a-z]*) ;; *) die "token name must start with a lowercase letter" ;; esac
  if printf '%s' "$TOKEN_NAME" | grep -qE '[^a-z0-9_-]'; then die "token name: lowercase letters, digits, - and _ only"; fi
  case "$INSTANCE" in paper|live) ;; *) die "--instance must be paper or live" ;; esac
  # ONE instance for every DataFeeder/NewsFeeder/EventHub call, token and daemon. `bin/trading start data` (so bin/finndaemon) serves the
  # trading instance; the systemd units run the programs' own "default". The feeders' CLI default is "default": a separate store.
  [ -z "$RG_HOME_OPT" ] || [ "$SERVER" = 0 ] || die "--registrar-home is not for the server path (its data is under $FD_HOME/registrar)"
  if [ "$SERVER" = 1 ]; then
    RG_HOME="$(expand "$FD_HOME/registrar")"; AN_HOME="$(expand "$FD_HOME/analysts")"
  else   # the real instances live in ~/.registrar and ~/.analysts; the old <finndaemon home>/NAME only when the person passes it
    RG_HOME="$(expand "${RG_HOME_OPT:-$HOME/.registrar}")"; AN_HOME="$(expand "${AN_HOME_OPT:-$HOME/.analysts}")"
  fi
  [ "$IP_WS" = 0 ] || ip_homes
  [ -z "$OPERATOR_DIR" ] || OPERATOR_DIR="$(expand "$OPERATOR_DIR")"
  refuse_mnt
  [ -z "$DAILY_CRON" ] || [ "$SKIP_AN" -eq 1 ] || [ "$SERVER" = 1 ] || cron_path_ok "$AN_HOME/bin/daily_after_close.sh"   # refuse before anything is installed
  FI="${FEEDER_INSTANCE:-$INSTANCE}"; [ -n "$FEEDER_INSTANCE" ] || [ "$SERVER" = 0 ] || FI=default
  FI_FLAG=(); [ "$FI" = default ] || FI_FLAG=(--instance "$FI")
  DF_PORT=8703; [ "$FI" = live ] && DF_PORT=8803
  if [ "$OPERATE" = 1 ]; then
    [ "$SERVER" = 1 ] || [ $SKIP_TR -eq 0 ] || die "--operate starts through agentic_trading's wrapper (bin/finndaemon): do not skip trading, or use --start"
    [ "$SERVER" = 1 ] || [ "$SYSTEMD" = 1 ] || USE_FD=1
  fi
  GROUPS_TXT="$(printf '%s\n' "$GROUPS_TXT" | awk 'NF >= 2')"
  GROUP_UNIVERSE=""
  if [ -n "$GROUPS_TXT" ]; then
    local gl gname gsyms gs
    while read -r gname gsyms; do
      printf '%s' "$gname" | grep -qE '^[a-z][a-z0-9_]{0,30}$' || die "ticker group name: lowercase letters, digits and _ only (got '$gname')"
      for gs in $gsyms; do
        printf '%s' "$gs" | grep -qE '^[A-Z0-9^_][A-Z0-9.^_-]{0,14}$' || die "ticker group $gname: not a ticker: '$gs'"
        case " $DF_SYMBOLS " in *" $gs "*) ;; *) DF_SYMBOLS="$DF_SYMBOLS $gs" ;; esac
        [ "$gname" = etfs ] || [ "$gname" = indices ] || case " $GROUP_UNIVERSE " in *" $gs "*) ;; *) GROUP_UNIVERSE="$GROUP_UNIVERSE $gs" ;; esac
      done
    done <<EOG
$GROUPS_TXT
EOG
    DF_SYMBOLS="$(printf '%s' "$DF_SYMBOLS" | sed 's/^ //')"; GROUP_UNIVERSE="$(printf '%s' "$GROUP_UNIVERSE" | sed 's/^ //')"
  fi
  if [ -n "$DF_SYMBOLS" ] && [ $SKIP_DF -eq 1 ]; then note "--symbols ignored (and any ticker groups): DataFeeder is skipped"; DF_SYMBOLS=""; GROUPS_TXT=""; GROUP_UNIVERSE=""; fi
  if [ $SKIP_RG -eq 1 ] && { [ "$SEED_EX" = 1 ] || [ "$FIRST_RUN" = 1 ]; }; then note "--registrar-seed-examples / --first-run ignored: the Registrar is skipped"; SEED_EX=0; FIRST_RUN=0; fi
  if [ "$PG_MODE" != no ]; then
    local v
    local pgv=("${PG_USER:-finndaemon}" "$PG_DB_DF" "$PG_DB_NF")
    [ -z "$PG_ADMIN" ] || pgv+=("$PG_ADMIN"); [ $SKIP_SC -eq 1 ] || pgv+=("$PG_DB_SC"); [ $SKIP_HB -eq 1 ] || pgv+=("$PG_DB_HB")
    for v in "${pgv[@]}"; do
      printf '%s' "$v" | grep -qE '^[a-z_][a-z0-9_]{0,62}$' || die "PostgreSQL role and database names: lowercase letters, digits and _ only (got '$v')"
    done
    printf '%s' "$PG_PORT" | grep -qE '^[0-9]+$' || die "PostgreSQL port must be a number"
    [ $SKIP_RG -eq 1 ] || printf '%s' "$PG_DB_RG" | grep -qE '^[a-z_][a-z0-9_]{0,62}$' || die "PostgreSQL database names: lowercase letters, digits and _ only (got '$PG_DB_RG')"
  fi
}

summary() {
  step "3. Plan"
  modes_unit_vars
  modes_summary
  [ "$SERVER" = 1 ] && note "SERVER path: ${UB_VERSION:+Ubuntu $UB_VERSION}${UB_VERSION:-macOS (launchd)}; services run as '$SVC_USER'; every sudo/apt step is listed and asked before it runs (--dry-run lists them without running)"
  note "DataFeeder    $([ $SKIP_DF -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/DataFeeder   data: $FD_HOME/datafeeder")"
  note "NewsFeeder    $([ $SKIP_NF -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/NewsFeeder   data: $FD_HOME/newsfeeder")"
  if [ "$PROFILE" = workstation ]; then note "EventHub      public hub (8704) is a Server component: not installed here; the PRIVATE hub (instance local, 8714) is below"
  else note "EventHub      $([ $SKIP_EH -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/EventHub   data: $FD_HOME/eventhub   port 8704 (SQLite only)")"; fi
  [ "$IP_WS" = 1 ] && note "EventHub      PRIVATE hub: $FEEDERS_DIR/EventHub   home: $LH_HOME   instance $LH_INSTANCE   127.0.0.1:$LH_PORT (SQLite only; never the Server's 8704/8804)"
  [ $SKIP_SC -eq 0 ] && note "Screener      $FEEDERS_DIR/Screener   data: $FD_HOME/screener   127.0.0.1:8705 (PostgreSQL only: database $PG_DB_SC + ${PG_DB_SC}_test; timers only for the calendars you give)"
  [ $SKIP_HB -eq 0 ] && note "Registrar-Hub (S13, 127.0.0.1:8707)  $FEEDERS_DIR/Registrar (plane hub)   data: $FD_HOME/registrar-hub   PostgreSQL only: database $PG_DB_HB + ${PG_DB_HB}_test; ingest/track timers only for the calendars you give; no owner number is set"
  [ $SKIP_DK -eq 0 ] && note "Desk (S12, intake 127.0.0.1:8706)  $FEEDERS_DIR/Desk   data: $FD_HOME/desk   run job as OS user $DESK_USER; its database and roles are NOT BUILT (no DBA script or migrate command in the Desk repository); the run timer only for a calendar you give; no model credential is written"
  [ $SKIP_S11 -eq 0 ] && note "Server Operator (S11)  user $SYSOP_USER, sudoers whitelist generated from policy.toml, launcher server-operator; INACTIVE until you write operator.toml with a credential file and a budget (nothing is created or defaulted); sysop-exec is a proposal and is not built"
  [ $SKIP_PX -eq 0 ] && note "Proxy (S6, Remote mode)  $FEEDERS_DIR/Proxy   data: $FD_HOME/proxy   allowed networks: $PX_NETS; enabled only when proxy.toml exists (yours); no certificate is made here"
  note "Analysts      $([ $SKIP_AN -eq 1 ] && echo skipped || echo "$FEEDERS_DIR/Analysts   data: $AN_HOME   waker (needs rules, limits and a launcher from you before it wakes anything)")"
  if [ $SKIP_AN -eq 0 ] && [ "$SERVER" = 0 ]; then
    note "  launchers     $([ $SKIP_LA -eq 1 ] && echo skipped || echo "-> $AN_HOME/bin, config $AN_HOME/config/launchers.env (paths filled; the S7_* politics keys stay empty unless you pass --analyst-model --counsel-model --analyst-budget-usd --timeout-s)")"
    note "  Operator      $([ $SKIP_OP -eq 1 ] && echo skipped || echo "${OPERATOR_DIR:-$FEEDERS_DIR/Operator} (rendered by Analysts' render_operator.sh), claude-mcp.json in $AN_HOME")"
    note "  links         ~/.local/bin/analysts (and registrar when installed)    daily cron: $([ -n "$DAILY_CRON" ] && echo "\"$DAILY_CRON\" (one tagged line)" || echo 'none (--daily-cron "SPEC" installs one; no default time)')"
  fi
  [ "$PG_MODE" = install ] && [ "$PG_BOOT" = 0 ] && note "PostgreSQL is left ON DEMAND (not started at boot or login): bin/finndaemon pg start | stop | status"
  [ "$PG_MODE" = install ] && [ "$PG_BOOT" = 1 ] && note "PostgreSQL at boot (--postgres-boot): needs systemd$([ "$OS" = wsl2 ] && echo '; on WSL without systemd it cannot start at boot')"
  if [ $SKIP_RG -eq 1 ]; then note "Registrar     skipped${RG_SKIP_WHY:+: $RG_SKIP_WHY}"
  elif [ "$PG_PERSONAL" = 1 ]; then note "Registrar     $FEEDERS_DIR/Registrar   data: $RG_HOME   PostgreSQL only: its own database $PG_DB_RG on the existing server (port ${PG_PORT:-5432}), five roles registrar_personal_owner|app|ro|release|predictor, passwords asked hidden; no _test database; registrar --role-prefix registrar_personal_ migrate then doctor (owner DSN from db.env); no daemon, no unit"
  else note "Registrar     $FEEDERS_DIR/Registrar   data: $RG_HOME   PostgreSQL only (database $PG_DB_RG + ${PG_DB_RG}_test, five roles, passwords asked hidden); no daemon, no unit: its jobs are cron/timer commands you schedule (docs/deploy_ubuntu.md)"; fi
  note "agentic_trading  $([ $SKIP_TR -eq 1 ] && echo skipped || echo "$TRADING_DIR   home: $TRADING_HOME_DIR   instance: $INSTANCE")"
  case "$PG_MODE" in
    no) note "storage: SQLite" ;;
    existing) note "storage: PostgreSQL server $PG_HOST:$PG_PORT as $PG_USER (databases $PG_DB_DF, $PG_DB_NF)$([ "$TSDB" = 1 ] && echo ' + TimescaleDB')" ;;
    install) [ "$SERVER" = 1 ] && note "storage: PostgreSQL installed here (PGDG), one least-privilege role per feeder (named like its database: $PG_DB_DF, $PG_DB_NF) on localhost$([ "$TSDB" = 1 ] && echo ' + TimescaleDB'); test databases ${PG_DB_DF}_test, ${PG_DB_NF}_test" || note "storage: PostgreSQL installed here, role $PG_USER on localhost (databases $PG_DB_DF, $PG_DB_NF)$([ "$TSDB" = 1 ] && echo ' + TimescaleDB')" ;;
  esac
  { [ $SKIP_DF -eq 0 ] || [ $SKIP_NF -eq 0 ]; } && note "Bearer token '$TOKEN_NAME' on both feeders (files under <data home>/secrets/, mode 600, never shown)"
  [ $SKIP_EH -eq 0 ] && [ "$PROFILE" != workstation ] && note "EventHub tokens: a publish token per feeder (eventhub-publish.token in the feeder's secrets), read+ack for trading ($FD_HOME/eventhub/secrets/eventhub.token)"
  [ $SKIP_RG -eq 0 ] && [ $SKIP_DF -eq 0 ] && note "Registrar token: datafeeder.token (DataFeeder default read scope, made by DataFeeder's own CLI on instance $FI; the Registrar reads that path by default) and db.env (four DSNs), release.env (the release role's DSN, alone in its file)$([ "$PG_PERSONAL" = 1 ] || echo ' and test.env') in $RG_HOME/secrets/, mode 600, never shown"
  [ $SKIP_AN -eq 0 ] && note "Analysts tokens (own files in $AN_HOME/secrets/): datafeeder.token and newsfeeder.token (service defaults: read), eventhub.token (read only), eventhub-manual.token (publish, source manual; used by idea submit|request), waker.token (read,ack; used only by the waker)"
  [ $SKIP_TR -eq 0 ] && note "trading price token 'trading': $TRADING_HOME_DIR/secrets/datafeeder.token"
  [ $SKIP_DF -eq 0 ] || [ $SKIP_NF -eq 0 ] || [ $SKIP_EH -eq 0 ] && note "instance of DataFeeder, NewsFeeder and EventHub (setup calls, tokens, daemons): $FI$([ "$FI" = default ] && [ "$SERVER" = 0 ] && echo ' (the programs default)')   DataFeeder port $DF_PORT"
  [ -n "$GROUPS_TXT" ] && note "ticker groups (EXAMPLE, NOT A RECOMMENDATION; survivorship bias; US-listed stocks and ETFs only): $(printf '%s\n' "$GROUPS_TXT" | awk '{printf "%s(%d) ", $1, NF-1}') -> DataFeeder lists on the scan level"
  [ -n "$DF_SYMBOLS" ] && note "DataFeeder history: $DF_SYMBOLS$([ $SKIP_RG -eq 0 ] && echo " + benchmark $BENCH") from the $HIST_PROVIDER adapter, $HIST_DAYS days (allow $HIST_DOMAIN; provider enabled with --backfill-days BEFORE the first collect; short histories extended by collect backfill with the daemon stopped around it)"
  [ "$SEED_EX" = 1 ] && note "Registrar EXAMPLE politics will be stored where none exists (universe.txt, predictor.json, rules.json + rules add, the example gate): examples, not recommendations; existing files and rows are never overwritten"
  [ "$FIRST_RUN" = 1 ] && note "Registrar first run: predictor replay null_random and rule_v0, walkforward, report over 2018-01-01..2024-12-31 (2025 holdout stays sealed); a research hint, not evidence"
  note "start daemons: $([ "$START" = 1 ] && echo yes || echo no)$([ "$USE_FD" = 1 ] && echo ' (once, at the end: bin/finndaemon start all; the engine stays off)')   register MCP: $([ "$REGMCP" = 1 ] && echo yes || echo no)   operational check at the end: $([ "$START" = 1 ] && [ "$NO_CHECK" = 0 ] && echo yes || echo no)"
  if [ "$SERVER" = 1 ]; then
    note "systemd units: $([ "$SYSTEMD" = 1 ] && echo "yes (enabled; $([ "$START" = 1 ] && echo started || echo 'not started'))" || echo no)"
    note "backups: $([ -n "$BACKUP_DIR" ] && echo "$BACKUP_DIR at $BACKUP_CAL$([ -n "$OFFBOX_CMD" ] && echo ' + an off-box command (not shown)')" || echo 'none (no --backup-dir)')"
    note "scan timer: $([ -n "$SCAN_CAL" ] && echo "$SCAN_CAL" || echo none)   token check: $([ -n "$TOKEN_DAYS" ] && echo "daily, window $TOKEN_DAYS days" || echo none)"
    note "OpenCode MCP registration: $([ "$REGOC" = 1 ] && echo yes || echo no)   Claude Code: never used on this path"
    [ "$VERIFY_END" = 1 ] && note "verify at the end: yes (services, health, roles, Postgres + Timescale test suites on <db>_test)"
  fi
  case "$PROFILE" in server|workstation|full) ip_plan ;; esac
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

mac_pg_version() {   # the PostgreSQL major used on macOS: --pg-version; else a RUNNING brew server's; else the highest installed; else 16
  local rv
  rv="$(env -u PG_VERSION "$DEPLOY_DIR/pgdemand.sh" --backend brew running 2>/dev/null)" || rv=""
  if [ -n "$PG_VERSION_OPT" ]; then
    [ -z "$rv" ] || [ "$rv" = "$PG_VERSION_OPT" ] || die "PostgreSQL $rv is running here (Homebrew): --pg-version $PG_VERSION_OPT would run a client of another major against it. Stop it (bin/finndaemon pg stop) or drop --pg-version"
    printf '%s' "$PG_VERSION_OPT"
  else env -u PG_VERSION "$DEPLOY_DIR/pgdemand.sh" --backend brew version; fi
}
brew_has_pg() {   # brew_has_pg N: postgresql@N is installed (formula list or its data folder)
  { brew list --formula 2>/dev/null | grep -qx "postgresql@$1"; } || [ -d "$(brew --prefix 2>/dev/null)/var/postgresql@$1" ]
}

pg_prepare() {
  [ "$PG_MODE" = no ] && return 0
  if [ "$SERVER" = 1 ] && [ "$PG_MODE" = install ] && [ "$MAC_A" = 0 ]; then server_postgres; return 0; fi   # roles come after the checkouts (server_roles)
  step "4. PostgreSQL"
  if [ "$PG_MODE" = install ]; then
    PG_PASS=""; [ "$DRY" -eq 1 ] || PG_PASS="$("$PY" -c 'import secrets; print(secrets.token_urlsafe(24))')"   # (no Python needed in a dry run: it may not be installed yet)
    local sql="SELECT format('%s ROLE %I LOGIN CREATEDB PASSWORD %L', CASE WHEN EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$PG_USER') THEN 'ALTER' ELSE 'CREATE' END, '$PG_USER', '$PG_PASS') \\gexec"
    case "$OS" in
      macos)
        local pgv; pgv="$(mac_pg_version)"
        if [ "$PG_BOOT" = 1 ]; then note "Homebrew: postgresql@$pgv, then brew services start (at login, --postgres-boot)"
        else note "Homebrew: postgresql@$pgv; it then runs ON DEMAND (bin/finndaemon pg start), not at login"; fi
        if brew_has_pg "$pgv"; then note "Homebrew: postgresql@$pgv is already installed (nothing to install)"; else run brew install "postgresql@$pgv"; fi
        if [ "$PG_BOOT" = 1 ]; then run brew services start "postgresql@$pgv"
        else run "$DEPLOY_DIR/pgdemand.sh" --backend brew --pg-version "$pgv" start; fi
        if [ "$DRY" -eq 0 ]; then
          PATH="$(brew --prefix "postgresql@$pgv")/bin:$PATH"; export PATH   # the client of the SAME major as the server
          wait_pg
          local sv; sv="$(psql -X -q -At -d postgres -c 'SHOW server_version_num' 2>/dev/null | cut -c1-2)"
          [ -z "$sv" ] || [ "$sv" = "$pgv" ] || die "the server answering on localhost:5432 is PostgreSQL $sv, but the client here is $pgv: not running psql across majors. Use --pg-version $sv, or stop that server (bin/finndaemon pg stop)"
          echo "+ psql -d postgres   (role $PG_USER created or its password reset; SQL on stdin)"
          printf '%s\n' "$sql" | psql -q -d postgres -v ON_ERROR_STOP=1 >/dev/null
        fi ;;
      linux|wsl2) pg_prepare_wsl "$sql" ;;
    esac
  fi
  if [ "$DRY" -eq 0 ]; then
    dsn_file "$WORK/df.dsn" "$PG_DB_DF"
    dsn_file "$WORK/nf.dsn" "$PG_DB_NF"
  fi
  PG_PASS=""
  if [ "$TSDB" = 1 ]; then note "TimescaleDB: the extension is created only if the server provides it (it is not installed here)"; fi
}

# wsl profile: the postgresql packages came with the apt prerequisites. PostgreSQL stays ON DEMAND: the cluster apt started is stopped
# (and, with systemd, disabled at boot) unless --postgres-boot; it is started once here for the role, by deploy/pgdemand.sh.
pg_wsl_stop() { sudo pg_ctlcluster "$PGV" main stop 2>/dev/null || sudo service postgresql stop 2>/dev/null || true; }
pg_wsl_start() { "$DEPLOY_DIR/pgdemand.sh" --pg-version "$PGV" start; }
pg_wsl_role() {   # the role for the feeders (CREATEDB) and, for the Registrar's role script, a superuser role for you; peer auth over the socket
  local me; me="$(id -un)"
  printf '%s\n' "$PG_ROLE_SQL" | sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 >/dev/null
  if [ $SKIP_RG -eq 0 ]; then
    printf '%s\n' "SELECT format('CREATE ROLE %I SUPERUSER LOGIN', '$me') WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '$me') \\gexec" | sudo -u postgres psql -X -q -d postgres -v ON_ERROR_STOP=1 >/dev/null
  fi
}
userclust_port_check() {   # the cluster you own listens on localhost:PG_PORT: refuse when ANOTHER cluster already answers there (its own socket silent)
  command -v pg_isready >/dev/null 2>&1 || return 0
  if pg_isready -q -h "$PG_SOCK_DIR" -p "$PG_PORT" 2>/dev/null; then return 0; fi   # that is ours, already running
  if pg_isready -q -h localhost -p "$PG_PORT" 2>/dev/null; then
    die "localhost:$PG_PORT is already answered by another PostgreSQL cluster (a system one): the cluster you own cannot listen there. Give it another port: --pg-port N (for example 5433; it is passed to the cluster, the DSNs, the role creation and the checks), or drop --pg-user-cluster to use the system cluster"
  fi
}
pg_prepare_wsl() {   # pg_prepare_wsl SQL
  PG_ROLE_SQL="$1"
  if [ "$PG_USERCLUSTER" = 1 ]; then
    note "a cluster you own: ~/.pgdata, socket $PG_SOCK_DIR, port $PG_PORT, no sudo to run it (the apt packages only supply the binaries; a system cluster that apt just started is stopped). You are the superuser of that cluster (initdb -U $(id -un), local trust): it is a private cluster, not the system one"
    plan_reset
    if [ "$PG_FRESH" = 1 ]; then
      plan_fn "stop the system cluster apt just started (it stays unused; sudo)" pg_wsl_stop
      sudoize_plan; plan_run "system cluster stop"
    else
      note "a PostgreSQL system cluster was already installed: it is left as it is (not stopped, not disabled); this cluster needs its own port"
    fi
    userclust_port_check
    local pgd=("$DEPLOY_DIR/pgdemand.sh" --backend user --pg-version "$PGV" --port "$PG_PORT" --sock-dir "$PG_SOCK_DIR")
    run "${pgd[@]}" init
    run "${pgd[@]}" start
    PG_ADMIN_HOST="$PG_SOCK_DIR"
    if [ "$DRY" -eq 0 ]; then echo "+ psql -h $PG_SOCK_DIR -p $PG_PORT -d postgres   (role $PG_USER created or its password reset; SQL on stdin)"; printf '%s\n' "$PG_ROLE_SQL" | psql -X -q -h "$PG_SOCK_DIR" -p "$PG_PORT" -d postgres -v ON_ERROR_STOP=1 >/dev/null; fi
    return 0
  fi
  plan_reset
  if [ "$PG_BOOT" = 1 ]; then
    if [ "$HAVE_SYSTEMD" = 1 ]; then plan_add systemctl enable postgresql
    else note "--postgres-boot needs systemd, which is not running here: PostgreSQL cannot be started at boot (see docs/wsl_ubuntu24.md, systemd)"; fi
  elif [ "$PG_FRESH" = 1 ]; then
    plan_fn "stop the cluster apt just started: PostgreSQL runs ON DEMAND (bin/finndaemon pg start)" pg_wsl_stop
    [ "$HAVE_SYSTEMD" = 1 ] && plan_add systemctl disable postgresql
  else
    note "PostgreSQL $PGV was already installed: whether it runs, and whether it starts at boot, is left as you had it"
  fi
  plan_fn "start PostgreSQL once for the role below (deploy/pgdemand.sh start: sudo pg_ctlcluster $PGV main start, or service)" pg_wsl_start
  plan_fn "sudo -u postgres psql: create the role '$PG_USER' (LOGIN CREATEDB, random password)$([ $SKIP_RG -eq 0 ] && echo " and a SUPERUSER role for you ($(id -un)) so the Registrar's role script can run")" pg_wsl_role
  if [ $SKIP_RG -eq 0 ]; then
    note "the role '$(id -un)' is a PostgreSQL SUPERUSER, created with peer authentication over the local socket (no password). It is PERMANENT: this installer never removes or narrows it. After the install you can narrow it:  sudo -u postgres psql -c 'ALTER ROLE $(id -un) NOSUPERUSER'   or drop it:  sudo -u postgres psql -c 'DROP ROLE $(id -un)'   (re-running the installer would create it again while the Registrar is installed; docs/wsl_ubuntu24.md)"
  fi
  sudoize_plan
  plan_run "PostgreSQL on demand"
  PG_ADMIN_HOST="/var/run/postgresql"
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

clone_optional() {  # clone_optional NAME URL DIR: like clone_if_missing, but an absent repository skips the component with a message instead of stopping
  if [ -d "$3/.git" ] || [ -f "$3/install.sh" ]; then note "$1: already at $3 (kept)"; return 0; fi
  [ -e "$3" ] && die "$3 exists but is not a $1 checkout; move it or choose another folder"
  run mkdir -p "$(dirname "$3")"
  if [ "$DRY" -eq 1 ]; then run git clone "$2" "$3"; note "$1: if that repository does not exist when you run this for real, $1 is skipped with a message and the rest is installed"; return 0; fi
  echo "+ git clone $2 $3"
  git clone "$2" "$3" >/dev/null 2>&1 || { note "$1: repository not found at $2 (the clone failed): $1 is skipped, nothing of it is installed, unit and database role included"; return 1; }
}
must_have() {  # must_have FILE  (not enforced in a dry run, where nothing was cloned)
  if [ "$DRY" -eq 0 ] && [ ! -e "$1" ]; then die "$1 is missing"; fi
}

preclone() {  # server path: every checkout first, because the DBA scripts live in the feeders' repositories
  step "Checkouts (as $(id -un), read-only for the service account)"
  [ $SKIP_DF -eq 0 ] && clone_if_missing DataFeeder "$URL_DF" "$FEEDERS_DIR/DataFeeder"
  [ $SKIP_NF -eq 0 ] && clone_if_missing NewsFeeder "$URL_NF" "$FEEDERS_DIR/NewsFeeder"
  [ $SKIP_EH -eq 0 ] && clone_if_missing EventHub "$URL_EH" "$FEEDERS_DIR/EventHub"
  [ $SKIP_SC -eq 0 ] && clone_if_missing Screener "$URL_SC" "$FEEDERS_DIR/Screener"
  [ $SKIP_HB -eq 0 ] && clone_if_missing Registrar "$URL_RG" "$FEEDERS_DIR/Registrar"
  [ $SKIP_DK -eq 0 ] && clone_if_missing Desk "$URL_DK" "$FEEDERS_DIR/Desk"
  [ $SKIP_PX -eq 0 ] && clone_if_missing Proxy "$URL_PX" "$FEEDERS_DIR/Proxy"
  [ $SKIP_PR -eq 0 ] && { clone_optional Predictor "$URL_PR" "$FEEDERS_DIR/Predictor" || SKIP_PR=1; }
  [ $SKIP_AN -eq 0 ] && clone_if_missing Analysts "$URL_AN" "$FEEDERS_DIR/Analysts"
  [ $SKIP_RG -eq 0 ] && clone_if_missing Registrar "$URL_RG" "$FEEDERS_DIR/Registrar"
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

  local args=(--non-interactive --home "$home" ${FI_FLAG[@]+"${FI_FLAG[@]}"} --token-name "$TOKEN_NAME" --token-file "$home/secrets/$TOKEN_NAME.token")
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
  # no --start with systemd (the units start them), with --operate (bin/finndaemon starts everything once, at the end) or when the
  # history step below starts DataFeeder itself (the provider must be enabled before the first collect)
  if [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && [ "$USE_FD" = 0 ] && ! { [ "$kind" = data ] && [ -n "$DF_SYMBOLS" ]; }; then args+=(--start); fi
  [ "$REGMCP" = 1 ] && args+=(--register-mcp-run)
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" "${args[@]}"
  # the feeder's own read-only MCP token (OpenCode's `datafeeder mcp` / `newsfeeder mcp` read <home>/secrets/mcp.token)
  if [ "$REGOC" = 1 ]; then mk_token "$dir/.venv/bin/$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')" "$home" mcp "$home/secrets/mcp.token" ""; fi
}

# ---------------------------------------------------------------------------------------------------------------
# DataFeeder history: your tickers, ~9 years of daily bars from the `cboe` adapter (the Yahoo adapter serves futures only).
# Order matters: the first collect is the only one that backfills, so the domain and the provider (with --backfill-days) come first;
# a symbol that already had a short history is extended later by `collect backfill`, which needs the single writer lock: the daemon
# is stopped around it and restarted. Every call uses the same --instance (FI_FLAG) as the token and the daemon.
exists_any() { [ -e "$1" ] || { [ "$SERVER" = 1 ] && svc_test -e "$1"; }; }
dfc() { asvc "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" --home "$FD_HOME/datafeeder" ${FI_FLAG[@]+"${FI_FLAG[@]}"} "$@"; }
dfq() {   # the same, quiet and read-only (its output is parsed): never echoed
  if [ "$SERVER" = 1 ]; then sudo -u "$SVC_USER" -H "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" --home "$FD_HOME/datafeeder" ${FI_FLAG[@]+"${FI_FLAG[@]}"} "$@" 2>/dev/null
  else "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" --home "$FD_HOME/datafeeder" ${FI_FLAG[@]+"${FI_FLAG[@]}"} "$@" 2>/dev/null; fi
}
short_history() {   # stdin: `datafeeder symbols`; args: DAYS SYMBOLS...  -> the symbols stored with fewer years than the window
  local days="$1"; shift
  python3 -c '
import sys, datetime
days = int(sys.argv[1]); want = set(sys.argv[2:])
edge = datetime.date.today() - datetime.timedelta(days=days) + datetime.timedelta(days=14)
for line in sys.stdin:
    p = line.split()
    if len(p) >= 6 and p[2] == "bars" and p[0] in want:
        try: first = datetime.date.fromisoformat(p[3])
        except ValueError: continue
        if first > edge: print(p[0])
' "$days" "$@"
}
setup_history() {
  local syms="$DF_SYMBOLS" short running=0 want_start=0
  step "DataFeeder history ($HIST_PROVIDER, $HIST_DAYS days) for: $syms"
  [ $SKIP_RG -eq 0 ] && case " $syms " in *" $BENCH "*) ;; *) syms="$syms $BENCH"; note "the benchmark $BENCH is added (the Predictor needs its history; --benchmark changes it)" ;; esac
  must_have "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder"
  dfc domains allow "$HIST_DOMAIN"
  dfc providers enable "$HIST_PROVIDER" --interval "$HIST_INTERVAL" --backfill-days "$HIST_DAYS"
  if [ -n "$GROUPS_TXT" ]; then   # each group = a list on the scan level (example groups or your own file); the provider window is already set
    local g rest
    note "ticker groups (EXAMPLE, NOT A RECOMMENDATION; the Cboe adapter covers US-listed stocks and ETFs only: a refused symbol is reported and skipped)"
    while read -r g rest; do
      dfc lists create "$g" || note "list $g was not created (it may exist already): continuing"
      dfc lists add "$g" $rest || note "list $g: some symbols were refused: continuing"
      dfc lists set-level "$g" scan || note "list $g: level 'scan' not set (does the level exist? datafeeder levels list): continuing"
    done <<EOG
$GROUPS_TXT
EOG
  fi
  dfc watch add $syms
  dfc collect once || note "collect once reported a problem (is a daemon holding the store? is cdn-api.cboe.com reachable?): read it above; the check at the end shows the depth"
  if [ "$DRY" -eq 1 ]; then
    note "(dry run) then, for each symbol whose history is shorter than $HIST_DAYS days: datafeeder stop (if running); collect backfill --days $HIST_DAYS --provider $HIST_PROVIDER SYMBOL...; datafeeder start"
    return 0
  fi
  short="$(dfq symbols | short_history "$HIST_DAYS" $syms | tr '\n' ' ')"
  dfq status | grep -q '^daemon: running' && running=1
  if [ -n "${short// /}" ]; then
    note "history shorter than the window: $short"
    [ "$running" = 1 ] && { dfc stop || true; running=0; want_start=1; }
    dfc collect backfill --days "$HIST_DAYS" --provider "$HIST_PROVIDER" $short || note "backfill reported a problem (a split mismatch is refused on purpose): read it above"
  else
    note "every symbol already reaches back to the window start"
  fi
  [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && [ "$USE_FD" = 0 ] && want_start=1
  [ "$running" = 1 ] && want_start=0
  [ "$want_start" = 1 ] && { dfc start || note "datafeeder did not start: bin/finndaemon start data"; }
  return 0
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
  local args=(--non-interactive --home "$home" ${FI_FLAG[@]+"${FI_FLAG[@]}"})
  local d
  [ $SKIP_TR -eq 0 ] && args+=(--token-name trading --token-file "$home/secrets/eventhub.token")
  for d in ${EH_WATCH:-}; do args+=(--watch "$d"); done
  [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && [ "$USE_FD" = 0 ] && args+=(--start)
  [ "$REGMCP" = 1 ] && args+=(--register-mcp-run)
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" "${args[@]}"

  if [ $SKIP_DF -eq 0 ]; then mk_token "$eh" "$home" datafeeder-publish "$FD_HOME/datafeeder/secrets/eventhub-publish.token" publish datafeeder; fi
  if [ $SKIP_NF -eq 0 ]; then mk_token "$eh" "$home" newsfeeder-publish "$FD_HOME/newsfeeder/secrets/eventhub-publish.token" publish newsfeeder; fi
  return 0
}

# A step is SKIPPED on a re-run only when all of these hold: it finished in an earlier run (its name and the fingerprint of this command line are a line of install.steps), its program still runs
# (`CLI --help` exits 0), the token files it made are still there, and --start was not asked (a requested start must happen). Whether its daemon is
# running is only reported. To redo a step, remove its line from install.steps (or change an option). Nothing is skipped because a folder merely exists.
SKIP_HINT=0
step_skip() {   # step_skip STATEFILE NAME CLI PORT [FILE...]: 0 (and says so) when the step can be skipped
  local sf="$1" n="$2" cli="$3" port="$4" f up="not running"; shift 4
  [ "$START" != 1 ] && [ -n "$INSTALL_FP" ] || return 1
  grep -qxF -- "$n $INSTALL_FP" "$sf" 2>/dev/null || return 1
  [ -x "$cli" ] && "$cli" --help >/dev/null 2>&1 || return 1
  for f in "$@"; do exists_any "$f" || return 1; done
  if [ -n "$port" ] && python3 -I -c 'import socket,sys
s = socket.socket(); s.settimeout(0.5)
sys.exit(0 if s.connect_ex(("127.0.0.1", int(sys.argv[1]))) == 0 else 1)' "$port" 2>/dev/null; then up="running on $port"; fi
  note "$n: already installed and configured: $([ "$DRY" -eq 1 ] && echo 'would be skipped' || echo skipped) ($up)"
  if [ "$SKIP_HINT" = 0 ]; then SKIP_HINT=1; note "(to redo a step, remove its line from $sf)"; fi
  return 0
}
step_mark() {   # step_mark STATEFILE NAME: this step finished (only reached when every command of it succeeded: a failed step stops the install)
  [ "$DRY" -eq 1 ] && return 0
  [ -n "$INSTALL_FP" ] || return 0
  if [ "$SERVER" = 1 ]; then   # the server's var tree belongs to the service user
    sudo -u "$SVC_USER" -H sh -c 'grep -qxF -- "$2" "$1" 2>/dev/null || { umask 022; printf "%s\n" "$2" >> "$1"; }' _ "$1" "$2 $INSTALL_FP" || die "could not record the step $2 in $1"
  else
    grep -qxF -- "$2 $INSTALL_FP" "$1" 2>/dev/null || { ( umask 077; mkdir -p "$(dirname "$1")" && printf '%s\n' "$2 $INSTALL_FP" >> "$1" ) || die "could not record the step $2 in $1"; }
  fi
}
# phys_file PATH: the physical path (every symlink in it resolved, also /var -> /private/var on macOS, and when the parent folder is not searchable by you:
# realpath does not need to enter it). The services refuse a --file with a symlink in any ancestor or a `..`; var/<c>/secrets is a symlink into etc/secrets/<c>.
phys_file() { local r; r="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$1" 2>/dev/null)" && [ -n "$r" ] && { printf '%s\n' "$r"; return 0; }; r="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" && printf '%s/%s\n' "$r" "$(basename "$1")" || printf '%s\n' "$1"; }
# mk_token CLI HOME NAME FILE SCOPES [SOURCE]: create a token at the OWNING service's CLI; an existing file is never replaced;
# the secret goes to the file only (mode 600 by the CLI), never to the screen
mk_token() {
  local cli="$1" home="$2" name="$3" file="$4" scopes="$5" source="${6:-}"
  if [ -e "$file" ] || { [ "$SERVER" = 1 ] && svc_test -e "$file"; }; then note "token file $file already exists (kept; rotate it with 'tokens rotate', docs/deploy_ubuntu.md)"; return 0; fi
  file="$(phys_file "$file")"
  asvc mkdir -p -m 700 "$(dirname "$file")"
  # an empty SCOPES keeps the service's own default: DataFeeder "read", NewsFeeder "read:untrusted" (the only scope its routes accept)
  local sc=(); [ -n "$scopes" ] && sc=(--scopes "$scopes")
  local tf=(${FI_FLAG[@]+"${FI_FLAG[@]}"}); [ -z "$TOKEN_INST" ] || tf=(--instance "$TOKEN_INST")   # TOKEN_INST: the private hub's instance (local)
  # the token goes into the auth database of the instance the daemon serves: the same --instance as every other call (FI_FLAG)
  if [ -n "$source" ]; then
    asvc "$cli" --home "$home" ${tf[@]+"${tf[@]}"} tokens create "$name" ${sc[@]+"${sc[@]}"} --source "$source" --ttl "$TOKEN_TTL" --file "$file"
  else
    asvc "$cli" --home "$home" ${tf[@]+"${tf[@]}"} tokens create "$name" ${sc[@]+"${sc[@]}"} --ttl "$TOKEN_TTL" --file "$file"
  fi
}

setup_screener() {
  local dir="$FEEDERS_DIR/Screener" home="$FD_HOME/screener"
  step "Screener (S5, 127.0.0.1:8705, PostgreSQL only)"
  clone_if_missing Screener "$URL_SC" "$dir"
  must_have "$dir/install.sh"
  run "$dir/install.sh" --with-tests
  must_have "$dir/setup.sh"
  # creates the home and secrets/ (700) and prints the commands; writes no secret and sets no politics (no profile, setting or schedule)
  asvc "$dir/setup.sh" --home "$home" ${FI_FLAG[@]+"${FI_FLAG[@]}"}
  # its own read tokens at the owning services' CLIs (an existing file is never replaced); the DSN came from the DBA-script step
  if [ $SKIP_DF -eq 0 ]; then mk_token "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" "$FD_HOME/datafeeder" screener "$home/secrets/datafeeder.token" ""; fi
  if [ $SKIP_NF -eq 0 ]; then mk_token "$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder" "$FD_HOME/newsfeeder" screener "$home/secrets/newsfeeder.token" ""; fi
  note "Screener: NOT created here (your steps): the EventHub publish token after its four kinds are registered, the settings, the profile and any timer calendar (see the commands above)"
  return 0
}

setup_hub() {
  # Registrar-Hub (S13): the Registrar checkout run with --plane hub; its own home, database and secrets. Sets no owner number and creates no
  # EventHub token (the kinds come first), no read-API token and no settings: the owner's steps are printed.
  local dir="$FEEDERS_DIR/Registrar" home="$FD_HOME/registrar-hub"
  local sec="$home/secrets" bin="$FEEDERS_DIR/Registrar/.venv/bin/registrar"
  step "Registrar-Hub (S13, 127.0.0.1:8707, PostgreSQL only, plane hub)"
  clone_if_missing Registrar "$URL_RG" "$dir"
  must_have "$dir/pyproject.toml"
  if [ -x "$dir/.venv/bin/python" ]; then note "Registrar-Hub: $dir/.venv already exists (kept)"; else run "$PY" -m venv "$dir/.venv"; fi
  run "$dir/.venv/bin/pip" install --quiet -e "$dir[test]"
  asvc mkdir -p -m 750 "$home"
  asvc mkdir -p -m 700 "$sec"
  if [ "$DRY" -eq 0 ] && ! svc_test -f "$sec/db.env"; then die "$sec/db.env is missing: the Hub's roles were not created (re-run without --yes so the passwords can be typed)"; fi
  must_have "$bin"
  asvc env REGISTRAR_HOME="$home" "$bin" --plane hub migrate
  asvc env REGISTRAR_HOME="$home" "$bin" --plane hub doctor || note "registrar --plane hub doctor reported problems (expected until the owner's numbers are set): read them above"
  if [ $SKIP_DF -eq 0 ]; then mk_token "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" "$FD_HOME/datafeeder" registrar-hub "$sec/datafeeder.token" ""; fi
  note "Registrar-Hub: NOT done here (the owner's steps, nothing is defaulted):"
  note "  - numbers: REGISTRAR_HOME=$home $bin --plane hub settings set max_filing_lag_sessions N   (and calendar_symbol, min_sample_size, confidence_level, bootstrap_seed, bootstrap_resamples, gate_*; owner role only; unset means ingest refuses)"
  local hsec="$sec"; [ -z "$PFX" ] || hsec="$PFX/etc/secrets/registrar-hub"   # the real folder: secrets/ under var is a symlink and --file refuses one in any ancestor
  note "  - EventHub kinds thesis_published and thesis_updated, then the publish token: $FEEDERS_DIR/EventHub/.venv/bin/eventhub --home $FD_HOME/eventhub tokens create registrar-hub-publish --scopes publish --source registrar --ttl N --file $hsec/eventhub-publish.token   (the relay unit is enabled only once that file exists)"
  note "  - read-API tokens: REGISTRAR_HOME=$home $bin --plane hub token create NAME --ttl N --file PATH   (--ttl is required, no default; also token list|revoke|rotate NAME|audit)"
  return 0
}

setup_desk() {
  local dir="$FEEDERS_DIR/Desk" home="$FD_HOME/desk"
  step "Desk (S12, intake 127.0.0.1:8706; run job as $DESK_USER)"
  clone_if_missing Desk "$URL_DK" "$dir"
  must_have "$dir/pyproject.toml"
  if [ -x "$dir/.venv/bin/python" ]; then note "Desk: $dir/.venv already exists (kept)"; else run "$PY" -m venv "$dir/.venv"; fi
  run "$dir/.venv/bin/pip" install --quiet -e "$dir[test]"
  note "Desk database and roles: NOT BUILT (the Desk repository has no DBA script and no migrate command; this installer invents no role or DDL)."
  note "Desk: NOT done here (the owner's steps): the database, roles and the files pg_run.dsn in $PFX/etc/secrets/desk ($DESK_USER, the run job's folder; the DDL owner's pg_owner.dsn is yours and stays outside it) and $PFX/etc/secrets/desk-intake/pg_intake.dsn (service user; DESK_PG_DSN_INTAKE=..., read by the intake unit through EnvironmentFile), all mode 600 (a run with PostgreSQL writes them); the model credential (mode 600 in $DESK_USER's own home, never written by a script); the read tokens of the run job; settings, profile, quotas and budget (desk settings set, desk profile use); submit tokens (desk tokens create NAME --ttl N); the first dry run (the owner's, started at the shell before any scheduled run)"
  return 0
}

setup_predictor() {
  local dir="$FEEDERS_DIR/Predictor"
  step "Predictor (S14, 127.0.0.1:8708, PostgreSQL only; wiring only)"
  must_have "$dir/pyproject.toml"
  note "Predictor: its own install.sh builds the venv from its pinned lock file (a plain venv and pip install only when the checkout has no install.sh)"
  if [ -x "$dir/install.sh" ]; then run "$dir/install.sh" --python "$PY"
  else
    if [ -x "$dir/.venv/bin/python" ]; then note "Predictor: $dir/.venv already exists (kept)"; else run "$PY" -m venv "$dir/.venv"; fi
    run "$dir/.venv/bin/pip" install --quiet -e "$dir"
  fi
  local sec="$FD_HOME/predictor/secrets" rsec   # rsec: the REAL folder (secrets/ under var is a symlink, and the services' --file refuses a symlink in any ancestor)
  rsec="$sec"; [ -z "$PFX" ] || rsec="$PFX/etc/secrets/predictor"
  note "Predictor: wiring only (database predictor and role predictor from its scripts/create_pg_role.sql, secrets/pg.dsn, unit finndaemon-predictor on 8708, launcher $PFX/bin/predictor): no table, job, token or number is made here"
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" --home "$FD_HOME/predictor"   # creates the home (750) and secrets (700), writes no secret, prints its own next commands
  note "Predictor: NOT done here (the owner's steps; every token needs --ttl, no default; run as $SVC_USER, with FINNDAEMON_HOME set by the launcher):"
  note "  - tokens for readers (one per user): sudo -u $SVC_USER $PFX/bin/predictor token create NAME --ttl N --file PATH   (pd_ tokens; also: token list|revoke|rotate|audit)"
  note "  - $rsec/hub.token: REGISTRAR_HOME=$FD_HOME/registrar-hub $FEEDERS_DIR/Registrar/.venv/bin/registrar --plane hub token create predictor --ttl N --file $rsec/hub.token"
  note "  - $rsec/screener.token: the Screener's own CLI (as the Predictor's setup.sh prints it): screener tokens create predictor --scopes read --ttl N --file $rsec/screener.token"
  note "  - settings (min_sample_size, hub.url, hub.token_file, screener.url, screener.token_file, evaluation.*, holdout.*, http.timeout_s): predictor config set|unset|show (approved 2026-12-07; until it exists in the Predictor build, train and score refuse and name the key)"
  note "  - the train and score jobs: pass --predictor-train-calendar and --predictor-score-calendar to get their timers (installed only for a calendar you give; no default)"
  return 0
}

setup_proxy() {
  local dir="$FEEDERS_DIR/Proxy" home="$FD_HOME/proxy"
  step "Proxy (S6, Remote mode)"
  clone_if_missing Proxy "$URL_PX" "$dir"
  must_have "$dir/install.sh"
  run "$dir/install.sh" --with-tests
  must_have "$dir/setup.sh"
  asvc "$dir/setup.sh" --home "$home"
  note "Proxy: NOT done here (yours): $home/proxy.toml (every limit, address and port), the certificate and key (mode 600, owned by the service user); the unit finndaemon-proxy is installed with your networks but enabled only when proxy.toml exists"
  return 0
}

setup_analysts() {
  local dir="$FEEDERS_DIR/Analysts" home="$AN_HOME"
  step "Analysts (home: $home)"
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
  #   eventhub-manual.token                scope publish, source manual (analysts idea submit|request)
  local sec="$home/secrets"
  if [ $SKIP_DF -eq 0 ]; then
    must_have "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder"
    mk_token "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" "$FD_HOME/datafeeder" analysts "$sec/datafeeder.token" ""
  elif [ "$IP_WS" = 1 ]; then note "Analysts: DataFeeder token not made here (a Server component): the Server's owner creates it; it belongs at $sec/datafeeder.token (commands: see the plan)"
  else note "Analysts: no DataFeeder token (DataFeeder skipped)"; fi
  if [ $SKIP_NF -eq 0 ]; then
    must_have "$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder"
    mk_token "$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder" "$FD_HOME/newsfeeder" analysts "$sec/newsfeeder.token" ""
  elif [ "$IP_WS" = 1 ]; then note "Analysts: NewsFeeder token not made here (a Server component): it belongs at $sec/newsfeeder.token (commands: see the plan)"
  else note "Analysts: no NewsFeeder token (NewsFeeder skipped)"; fi
  if [ $SKIP_EH -eq 0 ]; then
    # workstation/full: these three belong to the PRIVATE hub (instance local, 8714), never to the Server's hub (design.md WR3)
    local ehh="$FD_HOME/eventhub"; if [ "$IP_WS" = 1 ]; then ehh="$LH_HOME"; TOKEN_INST="$LH_INSTANCE"; fi
    mk_token "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" "$ehh" analysts "$sec/eventhub.token" read
    mk_token "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" "$ehh" waker "$sec/waker.token" read,ack
    # `analysts idea submit|request` publishes with this one (source manual); without it "any ideas?" cannot be sent
    mk_token "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" "$ehh" eventhub-manual "$sec/eventhub-manual.token" publish manual
    TOKEN_INST=""
  else note "Analysts: no EventHub tokens (EventHub skipped): the waker cannot run without them"; fi
  # the waker starts only when the person has set a launcher AND a rule (their decisions); otherwise it is left stopped and said so
  if [ "$START" = 1 ] && [ "$SYSTEMD" = 0 ] && [ "$USE_FD" = 0 ] && [ $SKIP_EH -eq 0 ]; then
    if [ "$DRY" -eq 1 ]; then note "(dry run) the waker is started only if a launcher and a rule are already set (analysts waker status)"
    elif waker_is_configured "$dir/.venv/bin/analysts" "$home"; then asvc "$dir/.venv/bin/analysts" --home "$home" --instance default waker start --token-file "$sec/waker.token"
    else note "waker: not started: not configured (needs a launcher and a rule from you; commands printed below). Then: bin/finndaemon start waker"; fi
  fi
  note "the waker wakes nothing until YOU set limits, a rule and a launcher: analysts waker status (see docs/deploy_ubuntu.md)"
  return 0
}

setup_registrar() {
  # PostgreSQL only. No daemon, no unit, no port: its jobs are CLI commands you schedule (docs/deploy_ubuntu.md, Registrar).
  # The repository ships no install.sh or setup.sh, so this function does the two things they would: a .venv with the
  # pinned dependencies of pyproject.toml, and the secrets (db.env with four DSNs, release.env with the fifth, the DataFeeder token).
  local dir="$FEEDERS_DIR/Registrar" home="$RG_HOME"
  local sec="$home/secrets" bin="$FEEDERS_DIR/Registrar/.venv/bin/registrar"
  step "Registrar (PostgreSQL only; cron-driven CLI, no daemon)"
  clone_if_missing Registrar "$URL_RG" "$dir"
  must_have "$dir/pyproject.toml"
  if [ -x "$dir/.venv/bin/python" ]; then note "Registrar: $dir/.venv already exists (kept)"; else run "$PY" -m venv "$dir/.venv"; fi
  local ex=""; [ "$SERVER" = 1 ] && ex="[test]"   # pytest only where verify runs the Postgres test suite
  run "$dir/.venv/bin/pip" install --quiet -e "$dir$ex"
  asvc mkdir -p -m 750 "$home"
  asvc mkdir -p -m 700 "$sec"
  if [ "$SERVER" = 0 ]; then pg_registrar_local "$sec"; fi    # on the server the roles and db.env came earlier (server_roles)
  if [ "$DRY" -eq 0 ] && ! { [ -f "$sec/db.env" ] || { [ "$SERVER" = 1 ] && svc_test -f "$sec/db.env"; }; }; then
    die "$sec/db.env is missing: the Registrar's roles were not created (re-run without --yes so the passwords can be typed)"
  fi
  must_have "$bin"
  # migrations as registrar_owner (REGISTRAR_OWNER_DSN from db.env), then the read-only health check
  if [ "$PG_PERSONAL" = 1 ]; then
    asvc env REGISTRAR_HOME="$home" "$bin" --role-prefix registrar_personal_ migrate
    asvc env REGISTRAR_HOME="$home" "$bin" --role-prefix registrar_personal_ doctor || note "registrar doctor reported problems: read them above"
  else
    asvc env REGISTRAR_HOME="$home" "$bin" migrate
    asvc env REGISTRAR_HOME="$home" "$bin" doctor || note "registrar doctor reported problems: read them above"
  fi
  # the DataFeeder token the Predictor's point-in-time reader uses (read scope, made by DataFeeder's own CLI, never printed)
  if [ $SKIP_DF -eq 0 ]; then
    must_have "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder"
    mk_token "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" "$FD_HOME/datafeeder" registrar "$sec/datafeeder.token" ""
  elif [ "$IP_WS" = 1 ]; then note "Registrar: DataFeeder token not made here (a Server component): it belongs at $sec/datafeeder.token (commands: see the plan); predictor jobs cannot read prices until then"
  else note "Registrar: no DataFeeder token (DataFeeder skipped): predictor jobs cannot read prices"; fi
  if [ "$PG_PERSONAL" = 1 ]; then note "Registrar: rules, gate and example politics are not checked or seeded on the personal database (migrated, but its politics are yours to set)"
  elif [ "$SEED_EX" = 1 ]; then registrar_seeds; else registrar_rules_check; fi
  note "nothing is scheduled: copy the cron or timer examples you want from docs/deploy_ubuntu.md (Registrar) and decide the times yourself"
  return 0
}

# The Registrar's EXAMPLE politics (only with --registrar-seed-examples; never overwrites a file or a recorded row).
rg_q() {   # quiet registrar call as the owning user, REGISTRAR_HOME set; the output is only parsed, never echoed
  local home="$RG_HOME" bin="$FEEDERS_DIR/Registrar/.venv/bin/registrar"
  if [ "$SERVER" = 1 ]; then sudo -u "$SVC_USER" -H env REGISTRAR_HOME="$home" "$bin" "$@" 2>&1
  else env REGISTRAR_HOME="$home" "$bin" "$@" 2>&1; fi
}
# Rules from before the origin earnings_filter state a provenance rule for two origins only: `registrar rules add` refuses such a file, and a
# stored version like that refuses every earnings_filter thesis. The values are the user's, so nothing is rewritten: the step is printed.
rg_file_grep() {   # rg_file_grep TEXT FILE  (read as the service user when this one may not)
  grep -q -- "$1" "$2" 2>/dev/null || { [ "$SERVER" = 1 ] && [ "$DRY" -eq 0 ] && sudo -u "$SVC_USER" -H grep -q -- "$1" "$2" 2>/dev/null; }
}
rg_two_key_file() { rg_file_grep '"provenance_required"' "$1" && ! rg_file_grep '"earnings_filter"' "$1"; }
rg_origin_step() {   # rg_origin_step WHERE_TO_EDIT FILE
  local as=""
  [ "$SERVER" = 1 ] && as="sudo -u $SVC_USER -H "
  note "MANUAL STEP (rules): add \"earnings_filter\": [] (or the fields you require) to provenance_required $1, then run: ${as}env REGISTRAR_HOME=$RG_HOME $FEEDERS_DIR/Registrar/.venv/bin/registrar rules add --from $2"
}
rg_check_stored() {   # rg_check_stored RULES_SHOW_OUTPUT
  if printf '%s\n' "$1" | grep -q '"provenance_required"' && ! printf '%s\n' "$1" | grep -q '"earnings_filter"'; then
    rg_origin_step "in a file holding the values \`registrar rules show\` prints (your stored version, not the example)" "FILE"
  fi
}
# The same check on every Registrar setup without the seeds, read-only: the stored version, or rules.json while nothing is stored.
registrar_rules_check() {
  local file="$RG_HOME/config/rules.json" out
  if [ "$DRY" -eq 0 ]; then
    if ! out="$(rg_q rules show)"; then note "rules: could not read the table (registrar rules show failed): the earnings_filter rule was not checked"; return 0; fi
    if ! printf '%s\n' "$out" | grep -q 'no rules yet'; then rg_check_stored "$out"; return 0; fi
  fi
  if rg_two_key_file "$file"; then rg_origin_step "in $file" "$file"; fi
  return 0
}
registrar_seeds() {
  local dir="$FEEDERS_DIR/Registrar" home="$RG_HOME" bin="$FEEDERS_DIR/Registrar/.venv/bin/registrar"
  local cfg="$home/config" dfbin="$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" out rc old=0
  local rules_json='{"slippage_bps":5,"commission_per_order":0,"notional":1000,"track_sessions":[1,5,20,60],"adjustment":"as_traded","min_sample":30,"provenance_required":{"analyst":[],"user":[],"earnings_filter":[]}}'
  step "Registrar example politics (EXAMPLE values from the user's 2026-11-17 run, not recommendations; only where none exists)"
  asvc mkdir -p -m 750 "$cfg"
  if exists_any "$cfg/universe.txt"; then note "universe.txt already exists (kept)"
  elif [ $SKIP_DF -eq 1 ]; then note "universe.txt: DataFeeder is skipped, so there is nothing to list; write $cfg/universe.txt yourself"
  else
    # the tickers DataFeeder holds minus the benchmark; written only when there is at least one
    asvc sh -c 'tmp="$5.tmp.$$"
{ echo "# generated by InfraSetup from the symbols DataFeeder holds, minus the benchmark $4: EXAMPLE selection, edit freely"
  "$1" --home "$2" ${3:+--instance "$3"} symbols | awk -v b="$4" -v w="$7" "$6"
} > "$tmp"
if [ "$(grep -vc "^#" "$tmp")" -gt 0 ]; then mv "$tmp" "$5"; else rm -f "$tmp"; echo "universe.txt not written: DataFeeder holds no symbols yet (collect first, then re-run)"; fi' _ \
      "$dfbin" "$FD_HOME/datafeeder" "$([ "$FI" = default ] || echo "$FI")" "$BENCH" "$cfg/universe.txt" '$3 == "bars" && $1 != b && $1 !~ /:/ && (w == "" || index(" " w " ", " " $1 " ")) { print $1 }' "$GROUP_UNIVERSE"
  fi
  if exists_any "$cfg/predictor.json"; then note "predictor.json already exists (kept)"
  else asvc cp "$dir/examples/predictor_inputs_example.json" "$cfg/predictor.json"; note "predictor.json is a copy of the Registrar's EXAMPLE inputs: change every value to your own"; fi
  exists_any "$cfg/rules.json" || asvc sh -c 'printf "%s\n" "$1" > "$2"' _ "$rules_json" "$cfg/rules.json"
  if rg_two_key_file "$cfg/rules.json"; then old=1; fi
  # rules: only when the table is empty; the gate: only when none is recorded, and before any outcome exists
  if [ "$DRY" -eq 1 ]; then
    if [ $old -eq 1 ]; then rg_origin_step "in $cfg/rules.json" "$cfg/rules.json"
    else asvc env REGISTRAR_HOME="$home" "$bin" rules add --from "$cfg/rules.json" --note "EXAMPLE seed from InfraSetup, not a recommendation"; fi
    asvc env REGISTRAR_HOME="$home" "$bin" gate set --from "$dir/examples/gate_example.json" --reason "EXAMPLE gate from the Registrar's examples/gate_example.json, recorded before any outcome; not a recommendation"
    return 0
  fi
  rc=0; out="$(rg_q rules show)" || rc=$?
  if [ $rc -ne 0 ]; then note "rules: could not read the table (registrar rules show failed): not stored"
  elif printf '%s\n' "$out" | grep -q 'no rules yet'; then
    if [ $old -eq 1 ]; then note "rules: $cfg/rules.json was kept and has no provenance rule for earnings_filter: not stored"; rg_origin_step "in $cfg/rules.json" "$cfg/rules.json"
    else asvc env REGISTRAR_HOME="$home" "$bin" rules add --from "$cfg/rules.json" --note "EXAMPLE seed from InfraSetup, not a recommendation"; fi
  else
    note "rules: a version already exists (kept)"
    rg_check_stored "$out"
  fi
  rc=0; out="$(rg_q gate show)" || rc=$?
  if [ $rc -ne 0 ]; then note "gate: could not read the table (registrar gate show failed): not stored"
  elif printf '%s\n' "$out" | grep -q 'no gate yet'; then
    asvc env REGISTRAR_HOME="$home" "$bin" gate set --from "$dir/examples/gate_example.json" --reason "EXAMPLE gate from the Registrar's examples/gate_example.json, recorded before any outcome; not a recommendation"
  else note "gate: one is already recorded (kept)"; fi
}

# Optional first real run of the Predictor over the example inputs; the 2025 holdout stays sealed (the replay ends 2024-12-31).
registrar_first_run() {
  local dir="$FEEDERS_DIR/Registrar" home="$RG_HOME" cfg="$RG_HOME/config" o="$RG_HOME/out" pr="$FEEDERS_DIR/Registrar/.venv/bin/predictor"
  step "Registrar first run (research over 2018-01-01..2024-12-31; the 2025 holdout stays sealed)"
  if exists_any "$o/report.txt"; then note "$o/report.txt exists: the first run was done (kept; delete it to repeat)"; return 0; fi
  if [ "$DRY" -eq 0 ]; then
    exists_any "$cfg/universe.txt" && exists_any "$cfg/predictor.json" || { note "first run skipped: $cfg/universe.txt and predictor.json are needed (--registrar-seed-examples, or your own files)"; return 0; }
    curl -fsS --max-time 5 "http://127.0.0.1:$DF_PORT/v1/health" >/dev/null 2>&1 || { note "first run skipped: DataFeeder does not answer on port $DF_PORT (bin/finndaemon start data), then re-run with --first-run"; return 0; }
  fi
  asvc mkdir -p -m 750 "$o"
  local env=(env REGISTRAR_HOME="$home" DATAFEEDER_URL="http://127.0.0.1:$DF_PORT/v1") common=(--config "$cfg/predictor.json" --universe "$cfg/universe.txt" --from 2018-01-01 --to 2024-12-31)
  asvc "${env[@]}" "$pr" replay --predictor null_random "${common[@]}" --step 1 --out "$o/null_replay.json" || { note "null_random replay failed: read it above; nothing further was run"; return 0; }
  asvc "${env[@]}" "$pr" replay --predictor rule_v0 "${common[@]}" --step 1 --out "$o/rule_replay.json" || { note "rule_v0 replay failed: read it above; nothing further was run"; return 0; }
  asvc "${env[@]}" "$pr" walkforward --predictor rule_v0 "${common[@]}" --out "$o/walkforward.json" || { note "walkforward failed: read it above"; return 0; }
  asvc "${env[@]}" "$pr" report --config "$cfg/predictor.json" --out "$o/report.txt" || note "report failed: read it above"
  note "outputs in $o. This is a research hint on example inputs, not evidence: the gate decides nothing until you read it"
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
  export FINNDAEMON_HOME="$FD_HOME"
  export TRADING_HOME="$TRADING_HOME_DIR"
  local tr=("$TRADING_DIR/bin/trading")
  if [ "$SERVER" = 1 ]; then   # the data homes belong to the service account: trading's setup runs as it, with the variables passed explicitly
    tr=(env DATAFEEDER_BIN="$DATAFEEDER_BIN" NEWSFEEDER_BIN="$NEWSFEEDER_BIN" EVENTHUB_BIN="$EVENTHUB_BIN" FINNDAEMON_HOME="$FD_HOME" TRADING_HOME="$TRADING_HOME_DIR" "$TRADING_DIR/bin/trading")
  fi
  asvc "${tr[@]}" init --instance "$INSTANCE"

  local tok="$TRADING_HOME_DIR/secrets/datafeeder.token"
  if [ "$SKIP_DF" -eq 1 ]; then
    note "price token skipped (DataFeeder skipped)"
  elif [ -e "$tok" ] || { [ "$SERVER" = 1 ] && svc_test -e "$tok"; }; then
    note "price token: $tok already exists (kept; use 'tokens rotate' to renew)"
  else
    asvc mkdir -p "$TRADING_HOME_DIR/secrets"
    asvc "${tr[@]}" data tokens create trading --ttl "$TOKEN_TTL" --file "$(phys_file "$tok")"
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
  local args=(${OC_ARGS[@]+"${OC_ARGS[@]}"} --code-dir "$([ "$DEFER_LINKS" = 1 ] && echo "$FEEDERS_DIR" || echo "$UNIT_CODE")" --data-home "$([ "$DEFER_LINKS" = 1 ] && echo "$FD_HOME" || echo "$UNIT_HOME")")
  asvc "$gen" "${args[@]}"
  note "the analyst launcher line (the person sets it): analysts waker launcher set -- $FD_HOME/opencode/run-analyst.sh   (only when an analyst model and prompt were given)"
}

ask_eodhd_key() {   # for whichever of DataFeeder and NewsFeeder is installed; not on server installs (the files belong to the service account there)
  step "EODHD API key (optional)"
  local homes=()
  [ $SKIP_DF -eq 1 ] || homes+=("$FD_HOME/datafeeder"); [ $SKIP_NF -eq 1 ] || homes+=("$FD_HOME/newsfeeder")
  if [ "$DRY" -eq 1 ]; then note "would ask for it, hidden (Enter skips), for: ${homes[*]}"; return 0; fi
  if [ "$YES" -eq 1 ]; then note "--yes: not asked; put the key in <home>/secrets/eodhd.token yourself (one line, mode 600) for: ${homes[*]}"; return 0; fi
  # only a person at a terminal is asked: with piped input the next line may be another answer (even a password), never a key
  if [ ! -t 0 ] && [ -z "${INFRA_PIPED_KEY:-}" ]; then note "no terminal: not asked; put the key in <home>/secrets/eodhd.token yourself (one line, mode 600) for: ${homes[*]}"; return 0; fi
  "$DEPLOY_DIR/eodhdkey.sh" "${homes[@]}" || note "the EODHD key was not stored (above); the install goes on"
}
ask_models() {   # Linux and WSL, a person at a terminal: the model menus of deploy/askmodels.sh fill --analyst-model / --counsel-model when they were not given
  local need=() out line
  [ -n "$OPT_ANALYST_MODEL" ] || need+=(--analyst); [ -n "$OPT_COUNSEL_MODEL" ] || need+=(--counsel)
  [ ${#need[@]} -gt 0 ] || return 0
  step "Analyst and Counsel models (optional)"
  if [ "$DRY" -eq 1 ]; then note "would ask which model the Analyst (claude) and the Counsel (agy) use, from numbered menus (Enter skips; nothing is preselected)"; return 0; fi
  if [ "$YES" -eq 1 ]; then note "--yes: not asked; pass --analyst-model / --counsel-model, or set S7_ANALYST_MODEL / S7_COUNSEL_MODEL in launchers.env yourself"; return 0; fi
  if [ ! -t 0 ] && [ -z "${INFRA_PIPED_MODELS:-}" ]; then note "no terminal: not asked; pass --analyst-model / --counsel-model, or set S7_ANALYST_MODEL / S7_COUNSEL_MODEL in launchers.env yourself"; return 0; fi
  out="$("$DEPLOY_DIR/askmodels.sh" "${need[@]}")" || { note "the model questions failed (above); the models stay empty and the install goes on"; return 0; }
  while IFS= read -r line; do
    case "$line" in
      analyst=*) printf '%s' "${line#analyst=}" | grep -qE '^[A-Za-z0-9._:/@+-]+$' && OPT_ANALYST_MODEL="${line#analyst=}" ;;
      counsel=*) printf '%s' "${line#counsel=}" | grep -qE '^[A-Za-z0-9._:/@+-]+$' && OPT_COUNSEL_MODEL="${line#counsel=}" ;;
    esac
  done <<EOF_MODELS
$out
EOF_MODELS
  return 0
}
check_logins() {
  step "Analyst and Counsel logins"
  if [ "$DRY" -eq 1 ]; then note "would check the claude and agy logins (read-only)"; return 0; fi
  "$DEPLOY_DIR/logincheck.sh"
}

verify_end() {
  step "Verify"
  local va=(--home "$FD_HOME" --code-dir "$FEEDERS_DIR" --user "$SVC_USER") x
  [ $SKIP_DF -eq 1 ] && va+=(--skip datafeeder); [ $SKIP_NF -eq 1 ] && va+=(--skip newsfeeder)
  [ $SKIP_EH -eq 1 ] && va+=(--skip eventhub); [ $SKIP_AN -eq 1 ] && va+=(--skip analysts); [ $SKIP_RG -eq 1 ] && va+=(--skip registrar); [ $SKIP_SC -eq 1 ] && va+=(--skip screener); [ $SKIP_PR -eq 1 ] && va+=(--skip predictor); [ $SKIP_HB -eq 1 ] && va+=(--skip registrar-hub); [ $SKIP_DK -eq 1 ] && va+=(--skip desk); [ $SKIP_PX -eq 1 ] && va+=(--skip proxy)
  [ "$DRY" -eq 0 ] && [ "$START" = 1 ] && sleep 5
  run "$LIBDIR/verify.sh" "${va[@]}" || { say "   verify reported failures: read them above; docs/deploy_ubuntu.md, Troubleshooting"; VERIFY_FAILED=1; }
}

start_all() {   # --operate on a workstation: one canonical start, in order events, data, news, waker (the waker only if configured)
  step "Start everything (bin/finndaemon start all: events, data, news, waker; the trading engine stays off)"
  run env FEEDERS_DIR="$FEEDERS_DIR" TRADING_DIR="$TRADING_DIR" FINNDAEMON_HOME="$FD_HOME" REGISTRAR_HOME="$RG_HOME" TRADING_HOME="$TRADING_HOME_DIR" \
    ANALYSTS_HOME="$AN_HOME" "$INFRA_DIR/bin/finndaemon" --mode workstation start all || note "finndaemon reported something not ready yet: the operational check below says what"
}
op_check() {   # the final table: PASS / WARN / FAIL; setup exits 1 only on a FAIL
  step "Operational check (bin/finndaemon check)"
  local mode=workstation pgenv=(); [ "$SERVER" = 1 ] && mode=server
  [ "$PG_USERCLUSTER" = 1 ] && pgenv=(PGHOST="$PG_SOCK_DIR" PGPORT="$PG_PORT")   # the cluster you own: its own socket and port, not TCP 5432
  run env FEEDERS_DIR="$FEEDERS_DIR" TRADING_DIR="$TRADING_DIR" FINNDAEMON_HOME="$FD_HOME" REGISTRAR_HOME="$RG_HOME" FINNDAEMON_CODE_DIR="$FEEDERS_DIR" FINNDAEMON_USER="$SVC_USER" ANALYSTS_HOME="$AN_HOME" ${pgenv[@]+"${pgenv[@]}"} \
    "$INFRA_DIR/bin/finndaemon" --mode "$mode" --instance "$FI" check || OP_FAILED=1
  [ "$OP_FAILED" = 0 ] || say "   operational check: at least one FAIL: read the table above; nothing was rolled back"
}

finish() {
  step "Done"
  say "   Bearer tokens (never printed):"
  [ $SKIP_DF -eq 0 ] && say "     DataFeeder  $TOKEN_NAME   $FD_HOME/datafeeder/secrets/$TOKEN_NAME.token"
  [ $SKIP_NF -eq 0 ] && say "     NewsFeeder  $TOKEN_NAME   $FD_HOME/newsfeeder/secrets/$TOKEN_NAME.token"
  [ $SKIP_EH -eq 0 ] && [ $SKIP_DF -eq 0 ] && say "     EventHub publish (DataFeeder)  $FD_HOME/datafeeder/secrets/eventhub-publish.token"
  [ $SKIP_EH -eq 0 ] && [ $SKIP_NF -eq 0 ] && say "     EventHub publish (NewsFeeder)  $FD_HOME/newsfeeder/secrets/eventhub-publish.token"
  [ $SKIP_EH -eq 0 ] && [ $SKIP_TR -eq 0 ] && say "     EventHub trading (read, ack)   $FD_HOME/eventhub/secrets/eventhub.token"
  [ $SKIP_AN -eq 0 ] && say "     Analysts    $AN_HOME/secrets/{datafeeder,newsfeeder,eventhub,waker}.token   (waker: read,ack; the others read only)"
  [ $SKIP_RG -eq 0 ] && [ $SKIP_DF -eq 0 ] && say "     Registrar   $RG_HOME/secrets/datafeeder.token   (reads prices; the Registrar uses that path by default)"
  [ $SKIP_RG -eq 0 ] && say "     Registrar   $RG_HOME/secrets/db.env (four connection strings), release.env (one)$([ "$PG_PERSONAL" = 1 ] || echo ', test.env (five)'), mode 600"
  [ $SKIP_TR -eq 0 ] && say "     trading     trading   $TRADING_HOME_DIR/secrets/datafeeder.token   (reads prices)"
  say "   Tokens expire (30 days by default, 90 at most): rotation is in docs/deploy_ubuntu.md (Token rotation)."
  if [ "$PROFILE" = workstation ]; then say "   Private hub: 127.0.0.1:8714 (instance local); its token files are in $AN_HOME/secrets. The Server's tokens come from the Server's owner."; else
  say "   Use one as:  curl -H \"Authorization: Bearer \$(cat FILE)\" http://127.0.0.1:8703/v1/health   (8701 for news, 8704 for events)"
  fi
  if [ "$SERVER" = 0 ] && { [ "$AN_HOME" != "$HOME/.analysts" ] || [ "$RG_HOME" != "$HOME/.registrar" ]; }; then
    say ""
    say "   You chose non-default homes for the Analysts or the Registrar; export them where you run their CLIs (bin/finndaemon reads them from the environment):"
    say "     export ANALYSTS_HOME=\"$AN_HOME\"    export REGISTRAR_HOME=\"$RG_HOME\""
  fi
  if [ "$SERVER" = 0 ] && { [ "$FD_HOME" != "$HOME/.findaemon" ] || [ "$TRADING_HOME_DIR" != "$HOME/.trading" ] || [ "$FEEDERS_DIR" != "$HOME/FinnancialDaemon" ]; }; then
    say ""
    say "   You chose non-default folders. Add these to your shell profile so trading finds them:"
    say "     export FINNDAEMON_HOME=\"$FD_HOME\""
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
    say "     - the waker: set its five limits, a rule and a launcher (opencode run ...): $FEEDERS_DIR/Analysts/.venv/bin/analysts --home $AN_HOME waker status"
    say "     - checks:  ./setup.sh --verify    stop everything:  ./setup.sh uninstall    runbook: docs/deploy_ubuntu.md   smoke list: docs/linux_smoke.md"
  elif [ "$PROFILE" = workstation ]; then
    say "     - start the private hub (if not started): $FEEDERS_DIR/EventHub/.venv/bin/eventhub --home $LH_HOME --instance $LH_INSTANCE --port $LH_PORT start"
    say "     - the Server's token files for the Analysts are the Server owner's to make (commands are in the plan); check again: ./setup.sh --profile workstation --verify"
  else
    say "     - start everything:  $INFRA_DIR/bin/finndaemon start all    state and operational check:  $INFRA_DIR/bin/finndaemon status   (or: check)"
    [ "$PG_MODE" != no ] && say "     - PostgreSQL is ON DEMAND: start it before the feeders and the Registrar jobs: $INFRA_DIR/bin/finndaemon pg start   (stop, status)  (jobs never start it)"
    [ $SKIP_RG -eq 0 ] && say "     - the Registrar commands need its home: export REGISTRAR_HOME=\"$RG_HOME\"   (its DataFeeder token and DSNs are read from there by default)"
  say "     - every datafeeder command needs the same instance as the daemon: datafeeder --instance $FI ... (its default instance is a separate store)"
    say "     - the engine and the IBKR paper link are not part of this installer: see $TRADING_DIR/README.md"
  fi
  say "     - re-run ./setup.sh any time: it keeps what exists"
  say ""
  local hrole=full hbin="$INFRA_DIR/bin" hws=""
  if [ "$SERVER" = 1 ]; then hrole=server; [ ! -x /opt/FinnDaemon/bin/finndaemon ] || hbin=/opt/FinnDaemon/bin
  elif [ "$PROFILE" = workstation ]; then hrole=workstation; hws="$hbin"
  else hws="$hbin"; fi
  "$INFRA_DIR/deploy/postinstall_help.sh" --platform linux --role "$hrole" --bin "$hbin" ${hws:+--ws-bin "$hws"} --infra "$INFRA_DIR" ${BACKUP_DIR:+--backup-dir "$BACKUP_DIR"} $([ "$SYSTEMD" = 1 ] && echo --systemd)
}

# ---------------------------------------------------------------------------------------------------------------
VERIFY_FAILED=0
detect
wizard
summary
if [ "$IMODE" = C ]; then modes_c_prefix; fi
modes_user_layout
if [ "$SERVER" = 1 ]; then
  [ "$MAC_A" = 1 ] || server_prereqs
  if [ "$DRY" -eq 0 ] && [ "$PY_FOUND" = 0 ]; then PY="$(command -v python3.12 || true)"; [ -n "$PY" ] || die "Python 3.12 is still missing after the apt step"; fi
  [ "$PG_MODE" = install ] && pg_prepare
  server_account
  preclone
  if [ "$PG_MODE" = install ] && [ "$MAC_A" = 1 ]; then note "macOS mode A: the roles per component (the DBA scripts of the projects, run as the Homebrew superuser) are not made by this installer; make them yourself, see each project's scripts/create_pg_role.sql"
  elif [ "$PG_MODE" = install ]; then server_roles; fi
else
  if [ "$PROFILE" = wsl ]; then
    server_prereqs
    if [ "$DRY" -eq 0 ] && [ "$PY_FOUND" = 0 ]; then PY="$(command -v python3.12 || true)"; [ -n "$PY" ] || die "Python 3.12 is still missing after the apt step"; fi
  fi
  pg_prepare
fi
if [ $SKIP_DF -eq 0 ]; then
  step_skip "$FD_HOME/install.steps" datafeeder "$FEEDERS_DIR/DataFeeder/.venv/bin/datafeeder" 8703 "$FD_HOME/datafeeder/secrets/$TOKEN_NAME.token" || { setup_feeder DataFeeder "$FEEDERS_DIR/DataFeeder" "$FD_HOME/datafeeder" "$WORK/df.dsn" data; step_mark "$FD_HOME/install.steps" datafeeder; }
fi
[ $SKIP_DF -eq 0 ] && [ -n "$DF_SYMBOLS" ] && setup_history
if [ $SKIP_NF -eq 0 ]; then
  step_skip "$FD_HOME/install.steps" newsfeeder "$FEEDERS_DIR/NewsFeeder/.venv/bin/newsfeeder" 8701 "$FD_HOME/newsfeeder/secrets/$TOKEN_NAME.token" || { setup_feeder NewsFeeder "$FEEDERS_DIR/NewsFeeder" "$FD_HOME/newsfeeder" "$WORK/nf.dsn" news; step_mark "$FD_HOME/install.steps" newsfeeder; }
fi
[ "$SERVER" = 0 ] && { [ $SKIP_DF -eq 0 ] || [ $SKIP_NF -eq 0 ]; } && ask_eodhd_key
if [ $SKIP_EH -eq 0 ] && [ "$PROFILE" != workstation ]; then
  eh_files=(); [ $SKIP_TR -ne 0 ] || eh_files+=("$FD_HOME/eventhub/secrets/eventhub.token")
  [ $SKIP_DF -ne 0 ] || eh_files+=("$FD_HOME/datafeeder/secrets/eventhub-publish.token"); [ $SKIP_NF -ne 0 ] || eh_files+=("$FD_HOME/newsfeeder/secrets/eventhub-publish.token")
  step_skip "$FD_HOME/install.steps" eventhub "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" 8704 ${eh_files[@]+"${eh_files[@]}"} || { setup_eventhub; step_mark "$FD_HOME/install.steps" eventhub; }
fi
if [ $SKIP_SC -eq 0 ] && [ "$SERVER" = 1 ]; then
  sc_files=(); [ $SKIP_DF -ne 0 ] || sc_files+=("$FD_HOME/screener/secrets/datafeeder.token"); [ $SKIP_NF -ne 0 ] || sc_files+=("$FD_HOME/screener/secrets/newsfeeder.token")
  step_skip "$FD_HOME/install.steps" screener "$FEEDERS_DIR/Screener/.venv/bin/screener" 8705 ${sc_files[@]+"${sc_files[@]}"} || { setup_screener; step_mark "$FD_HOME/install.steps" screener; }
fi
if [ $SKIP_HB -eq 0 ] && [ "$SERVER" = 1 ]; then
  hb_files=("$FD_HOME/registrar-hub/secrets/db.env"); [ $SKIP_DF -ne 0 ] || hb_files+=("$FD_HOME/registrar-hub/secrets/datafeeder.token")
  step_skip "$FD_HOME/install.steps" hub "$FEEDERS_DIR/Registrar/.venv/bin/registrar" 8707 "${hb_files[@]}" || { setup_hub; step_mark "$FD_HOME/install.steps" hub; }
fi
if [ $SKIP_DK -eq 0 ] && [ "$SERVER" = 1 ]; then
  step_skip "$FD_HOME/install.steps" desk "$FEEDERS_DIR/Desk/.venv/bin/desk" 8706 || { setup_desk; step_mark "$FD_HOME/install.steps" desk; }
fi
if [ $SKIP_PX -eq 0 ] && [ "$SERVER" = 1 ]; then
  step_skip "$FD_HOME/install.steps" proxy "$FEEDERS_DIR/Proxy/.venv/bin/finnproxy" "" || { setup_proxy; modes_proxy_marker; step_mark "$FD_HOME/install.steps" proxy; }
fi
if [ $SKIP_PR -eq 0 ] && [ "$SERVER" = 1 ]; then
  step_skip "$FD_HOME/install.steps" predictor "$FEEDERS_DIR/Predictor/.venv/bin/predictor" 8708 || { setup_predictor; step_mark "$FD_HOME/install.steps" predictor; }
fi
if [ "$IP_WS" = 1 ]; then
  step_skip "$LH_HOME/install.steps" events-local "$FEEDERS_DIR/EventHub/.venv/bin/eventhub" 8714 || { setup_private_hub; step_mark "$LH_HOME/install.steps" events-local; }
fi
[ $SKIP_AN -eq 0 ] && [ "$SERVER" = 0 ] && [ $SKIP_LA -eq 0 ] && ask_models
if [ $SKIP_AN -eq 0 ]; then
  an_files=(); [ $SKIP_DF -ne 0 ] || an_files+=("$AN_HOME/secrets/datafeeder.token"); [ $SKIP_NF -ne 0 ] || an_files+=("$AN_HOME/secrets/newsfeeder.token")
  [ $SKIP_EH -ne 0 ] || an_files+=("$AN_HOME/secrets/eventhub.token" "$AN_HOME/secrets/waker.token" "$AN_HOME/secrets/eventhub-manual.token")
  step_skip "$AN_HOME/install.steps" analysts "$FEEDERS_DIR/Analysts/.venv/bin/analysts" "" ${an_files[@]+"${an_files[@]}"} || { setup_analysts; step_mark "$AN_HOME/install.steps" analysts; }
fi
[ $SKIP_AN -eq 0 ] && [ "$SERVER" = 0 ] && check_logins
if [ $SKIP_RG -eq 0 ]; then
  # the seeds of --registrar-seed-examples are re-checked on every run (they are stored only where none exists): that step is never skipped with the flag
  # (the read-only rules check runs on every run, the step skipped or not)
  if [ "${SEED_EX:-0}" != 1 ] && step_skip "$RG_HOME/install.steps" registrar "$FEEDERS_DIR/Registrar/.venv/bin/registrar" "" "$RG_HOME/secrets/db.env"; then
    [ "${PG_PERSONAL:-0}" = 1 ] || registrar_rules_check
  else setup_registrar; step_mark "$RG_HOME/install.steps" registrar; fi
fi
[ $SKIP_TR -eq 0 ] && setup_trading
[ "$SERVER" = 1 ] && [ "$REGOC" = 1 ] && opencode_register
[ "$SERVER" = 0 ] && stack_install
wsl_report
[ "$SYSTEMD" = 1 ] && server_systemd
[ "$MAC_A" = 1 ] && modes_launchd_plists
modes_user_units
modes_seal
[ "$USE_FD" = 1 ] && start_all
[ $SKIP_RG -eq 0 ] && [ "$FIRST_RUN" = 1 ] && registrar_first_run
[ "$VERIFY_END" = 1 ] && verify_end
[ "$IP_WS" = 1 ] && ip_verify
finish
if [ "$PROFILE" = workstation ]; then note "no finndaemon operational check: it looks for the Server's daemons, which are not installed by this profile (the Verification stage above is the check)"
elif [ "$START" = 1 ] && [ "$NO_CHECK" = 0 ]; then op_check
else note "no operational check (daemons not started here): bin/finndaemon start all, then bin/finndaemon check"; fi
[ "$VERIFY_FAILED" -eq 0 ] && [ "$OP_FAILED" -eq 0 ]
