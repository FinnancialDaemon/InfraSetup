# InfraSetup

One guided installer for the whole FinnancialDaemon system:

| Project | What it is | Port |
|---|---|---|
| **DataFeeder** | prices (bars, quotes, index futures), read-only REST + MCP | 8703 |
| **NewsFeeder** | news, read-only REST + MCP | 8701 |
| **EventHub** | local event hub: components publish facts, consumers get them by push (SSE), REST + MCP; SQLite only | 8704 |
| **Analysts** | the Analyst's toolkit: theses and plans, read-only MCP server, and the **waker** (an EventHub consumer that starts analyst sessions by your rules; wakes nothing until you set limits, a rule and a launcher) | none (the waker is a client) |
| **agentic_trading** | engine, Gatekeeper, notify, Counsel (reviewer), skills | 8700 |

Five projects. The **Registrar** (permanent record of the orders you place by hand) is not built: `setup.sh` has a commented placeholder and clones nothing.
This system predicts and analyses; real orders are placed manually. Nothing here wires the trading engine to anything new.

```
./setup.sh                 # the wizard
./setup.sh --dry-run       # show every step, change nothing
./setup.sh --help          # all options (for a scripted, no-questions run: --yes plus the options)
```

## Ubuntu server (22.04 / 24.04)

For a server (systemd system units, a dedicated non-login account, local PostgreSQL + TimescaleDB, nightly backups) use the server path:

```
./setup.sh --profile server --backup-dir /srv/findaemon-backup --dry-run     # read every sudo/apt/systemd step, then run without --dry-run
./setup.sh --verify                                                          # services, health, roles, Postgres + Timescale test suites on <db>_test
./setup.sh uninstall                                                         # stop + disable the units, remove their files; data and backups are never touched
```

`--profile server` = `--server` + PostgreSQL and TimescaleDB installed here (PGDG and Timescale apt repositories, shown and approved) + all five projects + systemd (enabled and started) +
backups + a final verify. Roles come from the feeders' own `scripts/create_pg_role.sql` (least privilege, one per feeder, passwords typed at psql's hidden prompt, DSN files mode 600), the code
goes to `/opt/findaemon`, data to `/var/lib/findaemon` (owner `findaemon`, secrets 700). Every `sudo` step is listed first and runs only on approval (`--yes` alone is refused; `--approve-sudo`
after you read the dry run). No default is adopted: backup directory, off-box command (`--offbox-cmd`), scan time (`--scan-calendar`), token-expiry window (`--token-check-days`) and the OpenCode
endpoint/key/models (`--register-opencode --oc ...`) are yours. **No Claude Code on the server**: it is never called or required there; OpenCode config comes from `deploy/opencode/`.

- `docs/deploy_ubuntu.md`: the runbook (prerequisites, ufw and SSH tunnel, install, tokens and their rotation, systemd, backups, restore, updates, troubleshooting)
- `docs/linux_smoke.md`: commands to run on the real server for what the tests could not cover
- `docs/AGENT_PLAYBOOK.md`: staged runbook with gates for an agent doing the deployment; `bootstrap.sh`: first-run prerequisites
- `docs/role_separation.md`: design (not approved, not built) for separating agents from services by Unix identity
- `deploy/`: `systemd/` templates, `backup.sh`, `restore.sh`, `verify.sh`, `tokencheck.sh`, helpers, `opencode/` generator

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
     (made by EventHub's own `setup.sh`), and a `publish` token per feeder bound to its source, created with `eventhub tokens create`
     at `<feeder home>/secrets/eventhub-publish.token` (`datafeeder-publish`, `newsfeeder-publish`). Agents hold no EventHub token, except the read-only `mcp` token (`<eventhub home>/secrets/mcp.token`, only when MCP registration is chosen). An existing file is never replaced; skipping a service drops its token.
   - `Analysts` (its own `<analysts home>/secrets/`, each made by the owning service's CLI): `datafeeder.token` and `newsfeeder.token` (`tokens create analysts`, the service's default read scope),
     `eventhub.token` (`tokens create analysts --scopes read`) and `waker.token` (`tokens create waker --scopes read,ack`, the waker only). Two EventHub tokens on purpose: agents never hold `ack`.
   - trading's own price token `trading`, at `~/.trading/secrets/datafeeder.token`.
   Tokens expire (30 days by default, 90 at most): rotation per token is in `docs/deploy_ubuntu.md`.
7. **Configures trading:** `install.sh`, `bin/trading init --instance paper`, then `bin/trading doctor`.
8. Optionally starts the feeder and EventHub daemons and registers the three MCP servers with Claude Code. EventHub installs its MCP extra by default; for registration InfraSetup first creates a read-only token `mcp` (`eventhub tokens create mcp --scopes read`, at `~/.findaemon/eventhub/secrets/mcp.token`, an existing file kept, never printed) and then passes `--register-mcp-run` to EventHub's `setup.sh`. The registration never uses the `trading` token (`read,ack`): agents hold only the read-only one.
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
Skip a part with `--skip datafeeder|newsfeeder|eventhub|trading`; the repository URLs can be overridden with `DATAFEEDER_URL`,
`NEWSFEEDER_URL`, `EVENTHUB_URL` and `TRADING_URL`.

## Not done here

- On macOS and the non-server path TimescaleDB is **not installed**; with `--timescaledb` the feeder only runs `CREATE EXTENSION` if the server already has it. The Ubuntu server path installs it.
- The engine, the IBKR paper link and the Telegram bridge are not part of the installer.
- Private repositories need `gh auth login` (or an SSH key) before the clone step.
- The Homebrew install and the real clones of the GitHub repositories are not exercised by the tests. **Nothing of the Ubuntu server path has run on Linux yet** (sudo, apt, PostgreSQL, TimescaleDB, systemd): it is tested with stubs
  and linted; `docs/linux_smoke.md` lists what to run on the real server.
- The Registrar is not built (placeholder only).

## Tests

```
bash tests/test_setup.sh        # the wizard path; also try /bin/bash (macOS bash 3.2)
bash tests/test_deploy.sh       # server path: unit templates, backup/restore of real SQLite files, token check, verify, dry-run/stubbed setup
bash tests/test_opencode.sh     # the OpenCode generator
```

They use throwaway stub repos, stub `sudo`/`apt`/`systemctl`/`psql`/`pytest` and a temporary HOME: no network, no installs, no root, no real data. `systemd-analyze verify` and `shellcheck` run
only where they are installed.
