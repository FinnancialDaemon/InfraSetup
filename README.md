# InfraSetup

**Setting up on WSL with a coding agent (Claude Code, `agy` or another)?** Tell it: *"Read WSL_SETUP.md and follow it."*

One guided installer for the whole FinnancialDaemon system:

| Project | What it is | Port |
|---|---|---|
| **DataFeeder** | prices (bars, quotes, index futures), read-only REST + MCP | 8703 |
| **NewsFeeder** | news, read-only REST + MCP | 8701 |
| **EventHub** | local event hub: components publish facts, consumers get them by push (SSE), REST + MCP; SQLite only | 8704 |
| **Analysts** | the Analyst's toolkit (home `~/.analysts`): theses and plans, read-only MCP server, and the **waker** (an EventHub consumer that starts analyst sessions by your rules; wakes nothing until you set limits, a rule and a launcher) | none (the waker is a client) |
| **Registrar** | permanent append-only record of theses and the orders you place by hand, shadow tracking, and the Predictor (a deterministic batch job); **PostgreSQL only**, a CLI run by cron or a timer | none (no daemon) |
| **agentic_trading** | engine, Gatekeeper, notify, Counsel (reviewer), skills | 8700 |

Six projects. The **Registrar** has no daemon and no systemd unit: `setup.sh` clones it, builds its venv, makes its five PostgreSQL roles (hidden password prompts), writes `secrets/db.env` (four DSNs), `secrets/release.env` (the release role alone) and `secrets/test.env`, runs `registrar migrate` then `registrar doctor`, and creates its DataFeeder read token. With SQLite storage (the default) it is skipped with a note, because it has no SQLite backend. Scheduling its jobs is yours: cron and systemd-timer examples are in `docs/deploy_ubuntu.md` (Registrar) and nothing is enabled.
This system predicts and analyses; real orders are placed manually. Nothing here wires the trading engine to anything new.

## Tokens & Credentials — Who Provides What

> **IMPORTANT:** Keep external vendor/provider API keys strictly separate from internal daemon/service tokens. **Internal service tokens MUST be freshly regenerated at install (never copied from old installs or shared across environments)**, stored mode `600`, and rotated before `--token-ttl` expires.

### 1. User / Owner-Provided (External Credentials)

You must obtain and place these mode-`600` secret files yourself before running live collection or Desk evaluation:

| Credential | File / Location | Used By | Notes |
|---|---|---|---|
| **EODHD API key** | `<datafeeder>/secrets/eodhd.token`, `<newsfeeder>/secrets/eodhd.token` | DataFeeder, NewsFeeder | Required for real daily bars (`COST`, `MSFT`, `NVDA`, `SPY`, `_VIX`) and ticker news. |
| **CBOE access** | *(public adapter; no key)* | DataFeeder | May return HTTP `403` on some networks/WSL — disable `cboe` and use EODHD instead. |
| **Optional market providers** | `<datafeeder>/secrets/{tiingo,alphavantage,finnhub}.token` | DataFeeder | Only if you enable those providers (e.g., ratings binding / earnings calendar fallback). |
| **Model Host API key (LLM host / OpenAI-compat / Anthropic)** | `<desk>/secrets/model.analyst.key`, `<desk>/secrets/model.counsel.key` (or configured `credential_var`) | Desk (`analyst`, `counsel`) | Required for `desk run`. Set `host.*.ca_cert` when using an internal CA. |
| **PostgreSQL passwords / DSNs** | `<component>/secrets/pg*.dsn`, `db.env`, `release.env` | Registrar, Registrar-Hub, Screener, Desk | Entered at install (hidden prompts) or generated per DB role; never committed or printed. |

### 2. Installer-Generated / Regenerated at Install (Internal Service Tokens)

Every internal bearer token for daemon-to-daemon or Operator-to-daemon authentication **must be generated fresh by `setup.sh` / each component's `token` CLI during install** (using `--token-ttl D`, 1d–90d). If a component is reinstalled or upgraded, **regenerate and redistribute its consumer token files** — stale tokens cause silent `HTTP 401` failures (e.g., Screener failing to read DataFeeder lists/bars or Desk/Registrar-Hub failing to read feeders).

| Internal Token | Issued By | Consumer File(s) (mode `600`) | Purpose |
|---|---|---|---|
| DataFeeder read token | `datafeeder token` | `<analysts>/secrets/datafeeder.token`, `<screener>/secrets/datafeeder.token`, `<registrar-hub>/secrets/datafeeder.token`, `<desk>` (`feeder_token_file.DataFeeder`) | Read bars, quotes, lists (`universe`, `priority`, `benchmarks`), and ratings. |
| NewsFeeder read token | `newsfeeder token` | `<analysts>/secrets/newsfeeder.token`, `<screener>/secrets/newsfeeder.token`, `<desk>` (`feeder_token_file.NewsFeeder`) | Read ticker news and search results. |
| Screener read token | `screener token` | `<analysts>/secrets/screener.token`, `<desk>` (`feeder_token_file.Screener`) | Read Screener ideas and grades. |
| Desk intake / submit token | `desk token` | `<analysts>/secrets/desk.token` (`<user>.desk`) | Submit user ideas (`finn submit`) and poll submission status. |
| Registrar-Hub read token | `registrar token` | `<analysts>/secrets/registrar.token`, `<desk>` (`feeder_token_file.Registrar-Hub`) | Read theses, gate report, and stats. |
| EventHub publish / read tokens | `eventhub token` | `<screener>/secrets/eventhub-publish.token`, `<registrar-hub>` / `<localhub>` tokens (`op-lh2`, etc.) | Publish events to `8704` (public) or `8714` (local private hub; 7-day TTL cap where enforced). |

**Verify after every install or rotation:** run `screener doctor`, `bin/finndaemon check`, and confirm every consumer token returns `HTTP 200` (not `401`).

### 3. Recommended Automated Job Schedule (Screener / Desk / Registrar-Hub)

DataFeeder runs its own internal provider loop (`eodhd` every `3600s`), whereas **Screener, Desk, and Registrar-Hub** require explicit cron entries (WSL/user install) or systemd timers (server install). Use `flock -n` to prevent overlapping runs:

| Job | Schedule (local, Mon–Fri) | Command |
|---|---|---|
| Screener coverage | `15 8-18 * * 1-5` | `screener --home <screener> coverage` |
| Screener EOD run | `30 16 * * 1-5` | `screener --home <screener> run` |
| Screener grading | `0 17 * * 1-5` | `screener --home <screener> grade` |
| Desk queue drain | `*/15 8-20 * * 1-5` | `desk --home <desk> run --max-candidates 5` |
| Registrar-Hub ingest | `5,20,35,50 8-20 * * 1-5` | `REGISTRAR_HOME=<hub> registrar --plane hub ingest --desk <desk>` |

*Note:* on WSL, `cron` only fires while the WSL instance is running (for stopped VMs, trigger via Windows Task Scheduler: `wsl.exe -d Ubuntu -- <cmd>`).

```
./setup.sh                 # the wizard
./setup.sh --dry-run       # show every step, change nothing
./setup.sh --help          # all options (for a scripted, no-questions run: --yes plus the options)
```

## Install modes (v2.1)

`./setup.sh --mode A|B|C --backup-dir DIR --token-ttl 30d` (`--token-ttl D` is required, no default, 1d to 90d: every token the installer creates gets it as `--ttl D`; always `--dry-run` first): **A** server in `/opt/FinnDaemon-<version>` with three OS users and units linked from `share/`; **B** workstation in `$HOME/FinnDaemon`, no sudo; **C** both on one machine (sudo once). `--profile server|workstation|full` is an alias for one release. Every prefix has `bin lib share etc var`, secrets in `etc/secrets/<component>/`. Old homes are never moved: a printed plan gives the backup, copy and verify commands. `./setup.sh upgrade --mode A` and `rollback` move the `/opt/FinnDaemon` symlink. The command is now `finndaemon` (`findaemon` warns and forwards). Tests: `bash tests/test_modes.sh`. Nothing here has run on a real host.

**macOS, mode C (this Mac as Server and Workstation):** `./setup.sh --mode C --dry-run --backup-dir DIR --token-ttl 30d` prints the whole plan, the stack manifest (`share/stack.manifest`, `--manifest PATH`) and the preflight; the owner's runbook is `docs/macos_setup.md` (preflight `bin/finndaemon doctor --mode C`, supervisor `bin/finndaemon --prefix /opt/FinnDaemon start|stop|status|check|logs`, smoke test `deploy/smoke_macos.sh`). Prepared and tested against stubs only (`bash tests/test_macos.sh`).

## Run it: `bin/finndaemon`

One command to start, stop and check everything that is installed:

```
bin/finndaemon status            # state and health of events, data, news, waker (says when it is paused: it then launches nothing), plus the Registrar's `registrar doctor` verdict if installed (exit 1 if something is down or the doctor FAILs)
bin/finndaemon start             # in order: events, data, news, waker      (also: start data news)
bin/finndaemon stop              # reverse order; verifies each one is gone, also daemons started another way
bin/finndaemon restart [SERVICE...]     bin/finndaemon --dry-run start      # print the steps, change nothing
bin/finndaemon pg start|stop|status     # PostgreSQL on demand (below); nothing else ever starts it
bin/finndaemon profile apply DIR   # saved settings (profiles/README.md): dry run unless --yes; never applied by setup
```

On a workstation it runs each project's own CLI (`agentic_trading/bin/trading start|stop`, `analysts waker start|stop`; no sudo); where the `finndaemon-*` systemd units are
installed it uses `sudo systemctl` instead (each command printed first). `all` is events, data, news and the waker: the trading engine is frozen and is started only if you
name `engine`. The Registrar has no daemon: start/stop/restart never touch it (naming it prints a note); `status` shows a `doctor ok|WARN|FAIL` row. The waker is started only when you have already set a launcher and a rule; otherwise it is reported as "not configured", never as a failure. Tests: `bash tests/test_finndaemon.sh`.

## Real run: everything installed, configured and in operation

```
./setup.sh --postgres existing --pg-host localhost --pg-user ME --pg-admin-user ME --operate \
  --suggested-tickers --registrar-seed-examples --first-run          # or --symbols AAPL,MSFT / --tickers-file FILE
bin/finndaemon status      # services with instance and port, then the operational check
bin/finndaemon check       # the check alone: PASS / WARN / FAIL / SKIP, exit 1 only on FAIL
```

- **One instance.** `bin/trading start data` (so `bin/finndaemon`) serves the trading instance, `paper`; the feeders' CLIs default to a separate store, `default`. Setup therefore passes the same `--instance` (`--feeder-instance`, default = `--instance`; on the server path the units run `default`) to every feeder `setup.sh`, token call and history command. `status` prints each daemon's instance and port and warns when a CLI default differs from the instance its daemon serves.
- **History** (`--symbols`, `--suggested-tickers`, `--tickers-file`): stock history comes only from the `cboe` adapter (the Yahoo adapter serves futures only and is never enabled). In this order: `domains allow cdn-api.cboe.com`, `providers enable cboe --interval 86400 --backfill-days 3300` (about 9 years), the lists, `collect once`; then `collect backfill` for each symbol whose history is shorter than the window, with the daemon stopped around it (it needs the single writer lock) and started again. `--history-days N` changes the window. Cboe covers US-listed stocks and ETFs only (no indexes, futures, OTC ADRs, non-US data): a symbol it refuses is reported and skipped, the install goes on.
- **Starter ticker groups** (EXAMPLE, NOT A RECOMMENDATION: by size and liquidity, survivorship bias): `energy_power`, `oil_gas`, `semis`, `tech`, `consumer`, `health`, `pharma`, `autos`, `industrials`, `etfs`, `indices`. The wizard offers them (skip, accept all, pick groups, edit; Enter = skip adopts nothing); unattended: `--suggested-tickers`, or your own `--tickers-file` (`name: SYM SYM` lines). `tech` includes ANT (Anthropic), not listed yet: until it lists Cboe answers 403, the error is reported and skipped, and the daemon's scan level retries on its own interval, so history arrives after the listing (the first fetch uses the provider backfill window). Not available from the Cboe adapter, need another provider: IBDRY (Iberdrola), USTECH (US Tech 100), NDX. The `indices` group holds `_VIX`: Cboe serves the volatility index under that name, and symbols with digits such as `_VIX3M` are refused by the feeder's rule. USTECH, NDX and IBDRY remain unavailable. `etfs` and `indices` stay out of `universe.txt`, like the benchmark. Each group becomes a DataFeeder list assigned to the `scan` level (`lists create`, `lists add`, `lists set-level NAME scan`).
- **Registrar** (`--registrar-seed-examples`, EXAMPLE politics, stored only where none exists, never overwritten): `<registrar home>/config/universe.txt` (the stock groups, or what DataFeeder holds, minus the benchmark; `etfs` is not part of it), `predictor.json` (copy of its example), `rules.json` stored with `registrar rules add --from`, and the example gate with `registrar gate set --from examples/gate_example.json`, before any outcome. `--first-run` (opt-in): `predictor replay` null_random and rule_v0 over 2018-01-01..2024-12-31 (the 2025 holdout stays sealed), `walkforward`, `report`, under `<registrar home>/out`: a research hint, not evidence. `--registrar-home DIR` for a Registrar set up elsewhere (the default is now `~/.registrar`).
- **Operation**: `--operate` starts once at the end with `bin/finndaemon start all` (events, data, news, waker; the waker only if you configured a launcher and a rule; the engine stays off), then runs `bin/finndaemon check`. What needs your decision (waker, news sources, rules, gate) is reported "not configured (needs your decision)", never invented. `--no-check` skips the check.

## Ubuntu server (22.04 / 24.04)

For a server (systemd system units, a dedicated non-login account, local PostgreSQL + TimescaleDB, nightly backups) use the server path:

```
./setup.sh --profile server --backup-dir /srv/finndaemon-backup --token-ttl 30d --dry-run     # read every sudo/apt/systemd step, then run without --dry-run
./setup.sh --verify                                                          # services, health, roles, Postgres + Timescale test suites on <db>_test
./setup.sh uninstall                                                         # stop + disable the units, remove their files; data and backups are never touched
```

`--profile server` = `--server` + PostgreSQL and TimescaleDB installed here (PGDG and Timescale apt repositories, shown and approved) + the Server projects only (DataFeeder, NewsFeeder, EventHub; since the install profiles, the Analysts, Registrar and trading need `--include`, see Install profiles below) + systemd (enabled and started) +
backups + a final verify. Roles come from the feeders' own `scripts/create_pg_role.sql` (least privilege, one per feeder, passwords typed at psql's hidden prompt, DSN files mode 600), the code
goes to `/opt/FinnDaemon/lib`, data to `/opt/FinnDaemon/var` (owner `finndaemon`, secrets 700). Every `sudo` step is listed first and runs only on approval (`--yes` alone is refused; `--approve-sudo`
after you read the dry run). No default is adopted: backup directory, off-box command (`--offbox-cmd`), scan time (`--scan-calendar`), token-expiry window (`--token-check-days`) and the OpenCode
endpoint/key/models (`--register-opencode --oc ...`) are yours. **No Claude Code on the server**: it is never called or required there; OpenCode config comes from `deploy/opencode/`.

- `docs/deploy_ubuntu.md`: the runbook (prerequisites, ufw and SSH tunnel, install, tokens and their rotation, systemd, backups, restore, updates, troubleshooting)
- `docs/linux_smoke.md`: commands to run on the real server for what the tests could not cover
- `docs/AGENT_PLAYBOOK.md`: staged runbook with gates for an agent doing the deployment; `bootstrap.sh`: first-run prerequisites
- `docs/role_separation.md`: design (not approved, not built) for separating agents from services by Unix identity
- `deploy/`: `systemd/` templates, `backup.sh`, `restore.sh`, `verify.sh`, `tokencheck.sh`, helpers, `opencode/` generator

## Install profiles: `--profile server | workstation | full`

An **install profile** says WHICH components one run installs. It is not the `profiles/` folder, which holds a person's **saved settings** (`bin/finndaemon profile apply`, never applied by `setup.sh`). Always `--dry-run` first: it lists exactly what would happen, including what is not built.

| Profile | Where | Installs | Needs |
|---|---|---|---|
| `--profile server` | Ubuntu server, sudo (each step asked) | PostgreSQL (+TimescaleDB), DataFeeder 8703, NewsFeeder 8701, EventHub 8704, service account, systemd units, backups, verify. **No Analysts, Registrar or trading** (Workstation components; `--include analysts\|registrar\|trading` adds them on purpose) | `--backup-dir` |
| `--profile workstation` | the person's own machine, no sudo | Analysts, Registrar (PostgreSQL via `--postgres existing\|install`; install only on macOS), a PRIVATE EventHub (instance `local`, 127.0.0.1:8714, home `~/.eventhub-local`, `--local-hub-home`), launchers, links, Operator workspace. The Server's token commands are printed for its owner, never run | a Server on this machine (Mode L) |
| `--profile full` | one machine, loopback (Mode L, no Proxy, no systemd) | the feeders and public EventHub 8704 plus everything of `workstation` | as above |

Stages: 1 prerequisites and checkouts, 2 components, 3 tokens (never printed), 4 Verification (`./setup.sh --profile workstation --verify`; `--dry-run` lists the checks; a token file that is not mode 600 fails). **Not built, said in every plan:** Screener (S5), Proxy (S6, Remote mode), Server Operator (S11) and the onboarding script; the Workstation containers (`finn-workstation`, `finn-pg`, `compose.workstation.yml`: the native install is a development convenience); the Registrar publishing to the private hub. Details: `Blueprints/docs/install-profiles.md`. Test: `bash tests/test_install_profiles.sh`. `--profile wsl` is unchanged (a user-level WSL install of the old whole stack).

## WSL Ubuntu 24.04

`./setup.sh --profile wsl` (chosen automatically, and said, when WSL is detected and you named no profile) is a **user-level** install, not a server: no service account, no systemd units, homes under `$HOME`
(`~/.findaemon`, `~/.analysts`, `~/.registrar`, `~/.trading`), apt prerequisites through the same listed-then-approved sudo plan (`python3.12 python3.12-venv git curl cron`, plus `postgresql-16 postgresql-client-16` with `--postgres install`;
no `libpq-dev`, the Registrar's `psycopg[binary]` is self-contained). WSL is read from `/proc/version`; systemd is probed (`/run/systemd/system`), not assumed absent; without it `service` is the fallback for PostgreSQL and cron.
`/etc/wsl.conf` is **never** edited: the fix (`[boot]` `systemd=true`, then `wsl.exe --shutdown`) is printed. Folders under `/mnt/` are refused. Checks (`deploy/wslcheck.sh`, also rows of `bin/finndaemon check`): systemd, `/mnt` paths, cron running, CRLF in installed scripts,
the cron-vs-stopped-VM caveat with the Windows Task Scheduler alternative (`wsl.exe -d Ubuntu -- <script>`), localhost. Step by step, and what is **not** verified: `docs/wsl_ubuntu24.md`. **Not run on a real WSL.**
`--server` on WSL still means the old server path, only when you ask for it.

Line endings: this repository has a `.gitattributes` (`*.sh text eol=lf`, `*.py text eol=lf`, `*.md text`). DataFeeder, NewsFeeder, EventHub, Analysts, Registrar and agentic_trading carry the same file; `bin/finndaemon check` lists the checkouts without it.

## PostgreSQL on demand

PostgreSQL is **not** started at boot or login, and no job ever starts it. You start it when you work:

```
bin/finndaemon pg start | stop | status | wait | init | detect | version | running      [--pg-version N] [--backend NAME] [--port N] [--sock-dir DIR] [--dry-run]   (--dry-run may also precede `pg`)
```
Backend detection (`deploy/pgdemand.sh`): a cluster you own (`~/.pgdata`, made by `pg init`, socket in `~/.pgsock`, `pg_ctl`, no sudo) first; macOS Homebrew `pg_ctl -D $(brew --prefix)/var/postgresql@N -l <log> start` (no sudo, no `brew services`);
Debian/Ubuntu/WSL `sudo pg_ctlcluster N main start` (works with or without systemd; the meta unit `postgresql` would stay "active (exited)" after a manual stop, so it is not preferred), else `sudo service postgresql start`, else `sudo systemctl start postgresql`. **Never `enable`.**
Where sudo is needed the helper says so and prints the command first. The default version is what the OS archive ships (16 on Ubuntu 24.04); `--pg-version 17` installs from PGDG when asked.
`setup.sh` follows it: Homebrew installs start through the helper (not `brew services`), the Ubuntu server profile restarts PostgreSQL for the roles but no longer enables it at boot (and says that units needing it fail after a reboot until you start it).
`--postgres-boot` keeps the old at-boot behaviour (`systemctl enable postgresql` / `brew services start`). `bin/finndaemon check` has a `postgres` row (WARN with the start command when stopped, never a failure); `daily_after_close.sh` says so and exits non-zero when Postgres is down instead of starting it.
`--pg-user-cluster` (wsl profile): PostgreSQL in `~/.pgdata`, nothing to sudo after the binaries are installed. The cluster listens on `localhost`, so its port must be free: when a system PostgreSQL already answers on 5432 the installer stops with a message and you give the cluster another port with `--pg-port N` (it goes to the cluster, every DSN, the role creation, `launchers.env` as `PGHOST`/`PGPORT`, and `bin/finndaemon check`); the helper asks the cluster's OWN socket, never TCP, whether it runs. The unix socket path `<dir>/.s.PGSQL.<port>` must stay under 100 characters: a long home is refused with `--pg-sock-dir DIR` suggested (default `~/.pgsock`).
Versions: on macOS the helper uses the version that RUNS, else the highest Homebrew `postgresql@N` installed, else 16 (`bin/finndaemon pg detect` and `pg version` say which); `setup.sh` runs no `brew install` when that formula exists, and never runs a `psql` of another major against a running server (`--pg-version` that differs from a running one is refused). Linux keeps the OS archive default (16 on Ubuntu 24.04).

## Install everything (the whole stack)

The order, on a workstation or WSL (each step idempotent; `--dry-run` first):

1. **Postgres start** (only if you use PostgreSQL): `bin/finndaemon pg start`. A fresh `--postgres install` starts it once itself for the roles.
2. **Setup**: `./setup.sh --dry-run ...`, then without `--dry-run`. Homes default to `~/.analysts` (Analysts) and `~/.registrar` (Registrar); `--analysts-home DIR` / `--registrar-home DIR` choose others (the old `<finndaemon home>/analysts` only when you pass it). An existing home's data and tokens are never overwritten.
3. **Feeders** (DataFeeder, NewsFeeder, EventHub): by their own `install.sh`/`setup.sh`, as before.
4. **Analysts and Registrar**: checkouts, venvs, tokens, `registrar migrate`; `$REGISTRAR_HOME/bundles` is created and `REGISTRAR_SRC` recorded.
5. **Launchers**: `$ANALYSTS_SRC/deploy/launchers/*` (except `launchers.env.example`, which is not a launcher: a reference copy goes to `<analysts home>/config/`) are copied to `<analysts home>/bin`; a script that differs is shown as a diff and kept unless you pass `--replace-launchers` (or answer yes); `<analysts home>/config/launchers.env` is rendered from `launchers.env.example` with the detected paths When `launchers.env` already exists it is never overwritten (also in a dry run: "exists, kept"); politics flags passed in that run (`--analyst-model`, `--counsel-model`, `--analyst-budget-usd`, `--timeout-s`) are said to be IGNORED, by flag and key, and the diff of what they would have set is shown. A user cluster adds `PGHOST`/`PGPORT` to a NEW file.
   and binaries (`ANALYSTS_BIN REGISTRAR_BIN ANALYSTS_HOME REGISTRAR_HOME REGISTRAR_SRC BUNDLES_DIR DATAFEEDER_URL S7_MCP_CONFIG S7_CLAUDE_BIN S7_AGY_BIN`, the Registrar nightly environment) and **never overwritten** (the diff against a fresh render is shown). Mode 600.
   The politics keys `S7_ANALYST_MODEL S7_COUNSEL_MODEL S7_TIMEOUT_S` stay **empty** (even a value shipped in the example is not adopted) unless you pass `--analyst-model --counsel-model --timeout-s`; the launchers refuse to run until those are set. `S7_ANALYST_BUDGET_USD` is optional: empty/unset means **unlimited** (no cap on a wake), and a finite value is enforced by the launcher.
   `~/.local/bin/analysts` and `registrar` are linked to the venv executables (a different existing file is never replaced); if `~/.local/bin` is not on the PATH of a login shell the line to add is printed (no shell file is edited; cron gets its PATH from the scripts).
6. **Operator**: `render_operator.sh` renders the workspace (default `<feeders dir>/Operator`, `--operator-dir DIR`; a differing file stops it unless `--operator-force`), `render_claude_mcp.sh` writes `<analysts home>/claude-mcp.json`. In a dry run the renderer is run with `--check` (it writes nothing, prints the diff and exits 1 on a conflict). The canonical Operator settings allow `Read(~/.analysts/lens.md)`, which assumes the default Analysts home: with another `--analysts-home` the installer prints a WARN and you edit that line. After updating Analysts, restart Claude Code sessions: the MCP server loads at session start.
7. **Cron**: `--daily-cron "MIN HOUR DOM MON DOW"` (your time; no default; also `@daily`...) installs ONE line for `<analysts home>/bin/daily_after_close.sh` tagged `# findaemon:daily_after_close` (the script path is single-quoted; a home with a space, `%` or a quote is refused, because cron reads `%` as a newline). Every other line of your table, blank lines included, is kept byte for byte; a new spec replaces the tagged line; a `crontab -l` that fails for any reason other than "no crontab for" stops the install without rewriting anything. `./setup.sh --remove-daily-cron` removes only the tagged line (an untagged one is named and left alone).
   **An untagged line you made by hand** that runs `<analysts home>/bin/daily_after_close.sh` (matched on the script path; comments ignored) is recognised by `bin/finndaemon check` (PASS, "untagged entry (made by hand)"). `--daily-cron` never adds a second line next to it: it stops, names the line and offers the choices: keep it (do nothing), or add `--adopt-daily-cron` to REPLACE the untagged line by the tagged one with the new spec (the diff is shown first; the flag is the consent; `--dry-run` shows the same and writes nothing).
   It says when cron is not running and the command to start it (sudo only on `--approve-sudo` or your yes). Without the flag only the way to do it is printed.
8. **Politics** (printed, never run): the wake limits, a rule, the launcher commands pointing at the installed scripts (analyst and `--profile counsel`), identities, Lens, `candidate_*` settings, radar profile. The waker is started (by `--start`/`--operate` or `bin/finndaemon start waker`) **only once a launcher and a rule exist**.

`--skip launchers` / `--skip operator` skip those steps; `--skip analysts` skips all of them. These steps are for the workstation and WSL paths; on the server path OpenCode is the launcher (`--register-opencode`).
At a terminal (not with `--yes`, piped input or a server install) the installer asks once for the EODHD API key (hidden, Enter skips) and writes `eodhd.token` (mode 600) for DataFeeder and NewsFeeder; an existing file is kept and no provider is enabled. It also reports whether `claude` is logged in; `agy` has no status command, so it only reminds you.

In mode C on macOS, at a terminal, the installer also asks how the Desk's Analyst and Counsel run (Enter skips a role): **A** API, with each key typed hidden into `etc/secrets/desk/<role>.token` (mode 600), or **B** an agent program found on the machine (`claude`, `agy`, `opencode`, `hermes`) with your command line. It stores the answers with `desk settings set`, requires two different vendors, defaults nothing but the empty working directory, and calls no model. `codex` and `muse` are not supported by the Desk. Ask again later with `deploy/deskhosts.sh` (the installer prints the command). WSL and server installs do not ask yet.

`bin/finndaemon check` adds WARN-level rows: postgres (on demand), `claude` and `agy` presence and version, the PATH links, cron (running, entry), token file modes, each launchers.env politics key (`unset (needs your decision)`), `.gitattributes`, and on WSL the WSL rows.

## What it does

1. **Detects the machine:** macOS, Linux or WSL2, Python 3.12, git, `claude` (not on the server path), Homebrew/apt, and any PostgreSQL it can see.
2. **Asks you:**
   - SQLite (the default, nothing to install) or PostgreSQL, with or without TimescaleDB for the prices.
     - If PostgreSQL: *do you already have a server?* Yes means it asks for the address and login. No means it can install one
       (Homebrew on macOS; on Ubuntu the server path above: PGDG apt, roles by the DBA scripts, shown to you and run with `sudo` only if you approve).
   - where things go (checkouts of the four services, Analysts included, in `~/FinnancialDaemon`, then `~/agentic_trading`, data in `~/.findaemon`, trading home `~/.trading`);
   - the **Bearer token name** and your contact e-mail;
   - optionally, what to collect (providers, news sources, symbols). Left empty, nothing is enabled.
     News sources can be typed one by one (`NAME:SECONDS`) or picked from NewsFeeder's shipped examples as `LIST:SECONDS` (names, numbers or `all`;
     see `newsfeeder sources examples`), optionally allowing their hosts. For an unattended run set `NF_PICK="sec_press,fed_monetary:900"` and
     `NF_ALLOW_SRC=1`; they become `--enable-sources` and `--allow-source-domains` on NewsFeeder's own `setup.sh` (needs NewsFeeder `main` from 2026-11-17 or later).
3. **Shows a plan** and waits for your OK.
4. **Prepares PostgreSQL** if asked: on macOS it installs it with Homebrew, creates the role (with permission to create databases) and writes the connection
   strings to private temp files that are deleted when the script ends; on Ubuntu it takes the server path (no CREATEDB role: the DBA scripts make a least-privilege role per feeder).
5. **Clones what is missing** (never touches an existing checkout), then runs each project's own `install.sh` and `setup.sh`.
6. **Creates the Bearer tokens** (shown nowhere; written to mode-600 files):
   - `DataFeeder` and `NewsFeeder`: one token each under the **same name** (default `agents`), in `<data home>/secrets/<name>.token`.
     The name is shared; the two secrets are different, because the feeders reject each other's tokens by design (`df_...` vs `nf_...`).
   - `EventHub` (`eh_...`): a `read,ack` token named `trading` for the trading system at `~/.findaemon/eventhub/secrets/eventhub.token`
     (made by EventHub's own `setup.sh`), and a `publish` token per feeder bound to its source, created with `eventhub tokens create NAME --ttl N`
     at `<feeder home>/secrets/eventhub-publish.token` (`datafeeder-publish`, `newsfeeder-publish`). Agents hold no EventHub token, except the read-only `mcp` token (`<eventhub home>/secrets/mcp.token`, only when MCP registration is chosen). An existing file is never replaced; skipping a service drops its token.
   - `Analysts` (its own `<analysts home>/secrets/`, each made by the owning service's CLI): `datafeeder.token` and `newsfeeder.token` (`tokens create analysts --ttl N`, the service's default read scope),
     `eventhub.token` (`tokens create analysts --scopes read --ttl N`) and `waker.token` (`tokens create waker --scopes read,ack --ttl N`, the waker only). Two EventHub tokens on purpose: agents never hold `ack`.
   - `Registrar` (`<registrar home>/secrets/`): `datafeeder.token` (`datafeeder tokens create registrar --ttl N`, default read scope, made by DataFeeder's own CLI on the same instance the daemon serves; the Registrar reads that path by default, so nothing needs exporting beyond `REGISTRAR_HOME`), `db.env` (four PostgreSQL connection strings `REGISTRAR_OWNER_DSN`, `REGISTRAR_DSN`, `REGISTRAR_RO_DSN`, `REGISTRAR_PREDICTOR_DSN`), `release.env` (`REGISTRAR_RELEASE_DSN` only: the release role that `registrar gate release` uses is never in `db.env`) and `test.env` (five `REGISTRAR_TEST_*_DSN`), all mode 600, written from the passwords you type, never printed. An install from before the fifth role (`db.env` present, `release.env` absent) is completed on a re-run: the role is created without touching the other four, and only ITS password is asked.
   - trading's own price token `trading`, at `~/.trading/secrets/datafeeder.token`.
   Tokens expire (30 days by default, 90 at most): rotation per token is in `docs/deploy_ubuntu.md`.
7. **Configures trading:** `install.sh`, `bin/trading init --instance paper`, then `bin/trading doctor`.
8. Optionally starts the feeder and EventHub daemons and registers the three MCP servers with Claude Code. EventHub installs its MCP extra by default; for registration InfraSetup first creates a read-only token `mcp` (`eventhub tokens create mcp --scopes read --ttl N`, at `~/.findaemon/eventhub/secrets/mcp.token`, an existing file kept, never printed) and then passes `--register-mcp-run` to EventHub's `setup.sh`. The registration never uses the `trading` token (`read,ack`): agents hold only the read-only one.
   EventHub has no PostgreSQL step: it is SQLite only, and its install and setup get no storage flags. It listens on 8704
   (8804 for an instance named `live`); InfraSetup does not pass `--port` or `--instance` to it, as it does not to the feeders.

## Safe to re-run

It clones only what is missing, never overwrites a token file, and every script it calls is idempotent. It never prints a token,
a password or a connection string (the Postgres password reaches the database on stdin only, and the feeders read the
connection string from a file). It does not collect anything from the network and does not choose providers, sources or
symbols for you.

## Using a token

```
curl -H "Authorization: Bearer $(cat ~/.findaemon/datafeeder/secrets/agents.token)" http://127.0.0.1:8703/v1/health
```

Manage tokens afterwards with `datafeeder tokens list|revoke|rotate|audit`, `newsfeeder tokens ...` and `eventhub tokens ...`.
Skip a part with `--skip datafeeder|newsfeeder|eventhub|analysts|registrar|trading`; the repository URLs can be overridden with `DATAFEEDER_URL`,
`NEWSFEEDER_URL`, `EVENTHUB_URL`, `ANALYSTS_URL`, `REGISTRAR_URL` and `TRADING_URL`. Registrar options: `--pg-db-registrar NAME` (default `registrar`; a `<name>_test` database is made too) and, off the server path, `--pg-admin-user NAME` (the PostgreSQL superuser that runs the Registrar's `scripts/create_pg_role.sql`). Its five roles need five typed passwords, so a real `--yes` run skips it with a note; `--dry-run` shows every step.

## Not done here

- On macOS and the non-server path TimescaleDB is **not installed**; with `--timescaledb` the feeder only runs `CREATE EXTENSION` if the server already has it. The Ubuntu server path installs it.
- The engine, the IBKR paper link and the Telegram bridge are not part of the installer.
- Private repositories need `gh auth login` (or an SSH key) before the clone step.
- The Homebrew install and the real clones of the GitHub repositories are not exercised by the tests. **Nothing of the Ubuntu server path has run on Linux yet** (sudo, apt, PostgreSQL, TimescaleDB, systemd): it is tested with stubs
  and linted; `docs/linux_smoke.md` lists what to run on the real server.
- **Not run on a real WSL, a real apt, a real `pg_ctlcluster`/`service`, a real `crontab`, or in Docker** (the daemon is off here): the WSL profile, PostgreSQL on demand, the launcher/link/Operator/cron steps are tested with stubs, temporary homes and fixture trees (`tests/test_stack.sh`). `claude` and `agy` are the person's own install.
- The Registrar steps (roles, `db.env`, migrate, doctor, token, backup of its database, verify) are tested with stubs only; nothing ran against a real PostgreSQL or the real Registrar repository. No Registrar job is scheduled for you.

## Tests

```
bash tests/test_setup.sh        # the wizard path; also try /bin/bash (macOS bash 3.2)
bash tests/test_deploy.sh       # server path: unit templates, backup/restore of real SQLite files, token check, verify, dry-run/stubbed setup
bash tests/test_finndaemon.sh    # bin/finndaemon (stubs), including the Registrar status row
bash tests/test_opencode.sh     # the OpenCode generator
bash tests/test_install_profiles.sh   # install profiles server/workstation/full
bash tests/test_install_profiles.sh   # install profiles: server / workstation / full (dry runs, stubbed runs, verification stage)
bash tests/test_macos.sh        # macOS mode C: manifest, preflight, PostgreSQL step, supervisor with a fake launchctl, jobs, smoke test
bash tests/test_uninstall_macos.sh   # macOS mode C uninstaller (bin/finndaemon-uninstall): dry run, backup first, stop only ours, install receipt
bash tests/test_stack.sh        # PostgreSQL on demand, the WSL profile and checks, launchers/links/Operator/cron steps, the new check rows
bash tests/docker_ubuntu24.sh   # optional: the offline suites in ubuntu:24.04, only if a Docker daemon is already running (it starts nothing)
```

They use throwaway stub repos, stub `sudo`/`apt`/`systemctl`/`psql`/`pytest` and a temporary HOME: no network, no installs, no root, no real data. `systemd-analyze verify` and `shellcheck` run
only where they are installed.

## Operator manual — 5 core tasks (with live universe examples)

Canonical copy: `Blueprints/docs/operator_manual.md` (Mode C server prefix `/opt/FinnDaemon-2.1`, active 57-symbol `universe`).

### Opening the Operator (D76)

```bash
/opt/FinnDaemon-2.1/bin/finndaemon status
cd ~/FinnancialDaemon/Operator && opencode   # or `operator` if on PATH
```

Load `@operator` once at the top of the session, then talk in plain English or Spanish. Reads use the read-only `finn_*` MCP tools automatically; writes (`finn submit`, `finn ticker request`, `finn list add|rm`, `registrar decision record`, `registrar order report`) are executed by the Operator itself (D82) after printing the disclosure and asking your host approval on the exact command (WR12).

### 1. Get existing validated theses ("validades")

- **In the Operator:** Ask *"What validated theses do we have?"*, *"Is there a validated thesis for `NVDA`?"*, *"Show full details and outcome for thesis `<THESIS_ID>`"*, or *"Run fit and size for thesis `<THESIS_ID>` on portfolio `main`."* (Calls `theses_list`, `gate_report`, `thesis_get`, `thesis_outcome`, and `finn fit` / `finn size`; labelled **`paper only`** and `analysis_not_advice` while the gate is closed.)
- **Example (`NVDA`):**
  - **You say:** `@operator Do we have any validated theses right now, or anything approved for NVDA?`
  - **Operator calls:** `theses_list(ticker="NVDA")`, `theses_list()`, `gate_report()`.
  - **Reply (live 2026-12-23):** Gate is `closed` (`0` closed fills vs. `50` required -> **paper only**); `0` validated theses published yet (`theses: []`).

### 2. Evaluate ideas of tickers

- **In the Operator (+ Server batch step):**
  1. Say **"Please submit `COST` to the Desk for swing evaluation."** *(Do not use the words `watchlist` or `favorites` when submitting an idea — D81 reserves those for `finn list add|rm watchlist <SYM>`. If a ticker is outside `universe`, first say `"Request coverage for <SYM>"`.)*
  2. Operator runs `finn submit COST --said 'Please submit COST to the Desk for swing evaluation'` (disclosure only, sends nothing).
  3. Reply **`yes`** and approve the OpenCode prompt -> Operator runs `finn submit COST --said '...' --consent yes` (`HTTP 202`, `queued`).
  4. In your Owner terminal, run the Server Desk evaluation and Hub ingest (or wait for the scheduled EOD batch):
     ```bash
     DESK_PG_DSN_RUN="postgresql://desk_run@127.0.0.1:5432/desk" \
       /opt/FinnDaemon-2.1/lib/Desk/.venv/bin/desk \
       --home /opt/FinnDaemon-2.1/var/desk run --max-candidates 5

     REGISTRAR_HOME=/opt/FinnDaemon-2.1/var/registrar-hub \
     REGISTRAR_FILER_DSN="postgresql://registrar_filer@127.0.0.1:5432/registrar_hub" \
       /opt/FinnDaemon-2.1/lib/Registrar/.venv/bin/registrar \
       --plane hub ingest --desk /opt/FinnDaemon-2.1/var/desk
     ```
  5. Back in the Operator, ask: *"Poll my submissions and tell me how `COST` finished."*

### 3. Get considered tickers whose thesis is NOT fine (`discarded` / `invalid` / `rejected`)

- **In the Operator (your submitted tickers):** Ask *"Poll my submissions and tell me why `AMZN` did not produce a valid thesis."*
  - **Operator runs:** `finn submissions poll` and `submission_get(id="087e904b-6ae4-4358-99e5-791220f40c99")`.
  - **Example reply (`AMZN`, live 2026-12-23):** Submission `087e904b-...` ended **`invalid`** (`failed_rules: ["V1", "V4", "V7"]`), quoting Counsel feedback from `untrusted_text` (look-ahead `2026-12-23` sell-side notes vs. `plan_date` `2026-12-22`; `entry_zone.high` `272.80` below `12/22` close `272.83`). Earlier `COST` (`4128212a-...`) ended **`discarded`**.
- **Owner terminal (all non-published system + user candidates in Registrar-Hub, since IF-B6 hides non-published system drafts from the public REST API):**
  ```bash
  psql "postgresql://registrar_owner@127.0.0.1:5432/registrar_hub" -c "
  SELECT i.symbol, i.origin, i.plan_date,
         ld.body->>'decision' AS last_decision,
         (ld.validator->>'valid')::bool AS validator_ok,
         left(ld.body->'reasons'->>0, 65) AS first_reason
  FROM registrar.idea i
  LEFT JOIN LATERAL (
    SELECT body, validator FROM registrar.draft d
    WHERE d.idea_id = i.idea_id ORDER BY d.n DESC LIMIT 1
  ) ld ON true
  WHERE NOT EXISTS (
    SELECT 1 FROM registrar.thesis_version tv WHERE tv.idea_id = i.idea_id
  )
  ORDER BY i.received_at DESC LIMIT 10;"
  ```

### 4. Get tickers value (price, daily bars & technical levels)

- **In the Operator:** Ask for a quote/close (`datafeeder_quote` / `datafeeder_bars`), a multi-ticker comparison (`datafeeder_bars_batch`), or technical anchors (`get_levels`).
- **Example (`NVDA`):**
  - **You say:** `What is NVDA's value right now, its last 3 daily bars, and its key price levels as of 2026-12-22?`
  - **Operator calls:** `datafeeder_quote(symbol="NVDA")`, `datafeeder_bars(symbol="NVDA", limit=3)`, `get_levels(symbol="NVDA", as_of="2026-12-22")`.
  - **Reply (live 2026-12-23):** EOD close `$134.93` on `2026-12-22` (`2026-12-18` C `141.2200`, `2026-12-21` C `141.4400`, `2026-12-22` O `134.9100` H `136.4500` L `133.8900` C `134.9300` Vol `203,071,043`), plus 15-day ATR, 20/50-day SMAs, swing highs/lows, and 52-week range.

### 5. Get tickers qualification (grades, coverage & analyst ratings)

- **A. Screener idea qualification & grades (Example `SHEL`):**
  - **You say:** `Check the Screener idea and grades for SHEL.` -> calls `screener_ideas(ticker="SHEL")`, `screener_idea(idea_id="i_61c90c6085d8bc7c")`, `screener_idea_grades`.
  - **Reply (live 2026-12-23):** Idea `i_61c90c6085d8bc7c` (`STOCK`, `SWING`, `as_of: 2026-12-22`, ref price `$97.51`), currently `ungraded` until its forward horizon elapses (`screener grade` runs `18:30` Mon–Fri).
- **B. Coverage qualification (Example `COST`):**
  - **You say:** `Check if COST is covered in our universe.` -> calls `datafeeder_list_members(name="universe")` and `ticker_request_status(symbols=["COST"])` (`COST` is covered and watched).
- **C. Sell-side analyst ratings (`StrongBuy`/`Buy`/`Hold`/`Sell`/targets):**
  - Dedicated structured ratings (D79 / A10) are planned in `Blueprints/docs/ticker_ratings_plan_draft_2026-12-22.md` (not built yet).
  - **Workaround today in the Operator (Example `AAPL`):** Say `Check stored news on AAPL for any analyst ratings, upgrades, downgrades, or price targets.` -> calls `newsfeeder_ticker_news(symbol="AAPL", limit=20)` / `newsfeeder_search(q="AAPL rating")` (returns dated items inside `untrusted_text`, e.g., on 2026-12-31 `9` `eodhd_news` items including `2026-12-28T20:49:00Z` *"Apple Stock (AAPL): A Premium Business Worth a Premium Price"*, while `AAPL rating` search returned `0` matches and the ratings store remains unbound).
