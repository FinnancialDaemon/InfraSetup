# InfraSetup

One guided installer for the whole FinnancialDaemon system:

| Project | What it is | Port |
|---|---|---|
| **DataFeeder** | prices (bars, quotes, index futures), read-only REST + MCP | 8703 |
| **NewsFeeder** | news, read-only REST + MCP | 8701 |
| **agentic_trading** | engine, Gatekeeper, notify, Counsel (reviewer), skills | 8700 |

```
./setup.sh                 # the wizard
./setup.sh --dry-run       # show every step, change nothing
./setup.sh --help          # all options (for a scripted, no-questions run: --yes plus the options)
```

## What it does

1. **Detects the machine:** macOS, Linux or WSL2, Python 3.12, git, `claude`, Homebrew/apt, and any PostgreSQL it can see.
2. **Asks you:**
   - SQLite (the default, nothing to install) or PostgreSQL, with or without TimescaleDB for the prices.
     - If PostgreSQL: *do you already have a server?* Yes means it asks for the address and login. No means it can install one
       (Homebrew on macOS; apt on Debian/Ubuntu/WSL2, shown to you and run with `sudo` only if you say yes).
   - where things go (defaults: `~/FinnancialDaemon`, `~/agentic_trading`, data in `~/.findaemon`, trading home `~/.trading`);
   - the **Bearer token name** and your contact e-mail;
   - optionally, what to collect (providers, news sources, symbols). Left empty, nothing is enabled.
3. **Shows a plan** and waits for your OK.
4. **Prepares PostgreSQL** if asked: installs it, creates the role (with permission to create databases), writes the connection
   strings to private temp files that are deleted when the script ends.
5. **Clones what is missing** (never touches an existing checkout), then runs each project's own `install.sh` and `setup.sh`.
6. **Creates the Bearer tokens** (shown nowhere; written to mode-600 files):
   - `DataFeeder` and `NewsFeeder`: one token each under the **same name** (default `agents`), in `<data home>/secrets/<name>.token`.
     The name is shared; the two secrets are different, because the feeders reject each other's tokens by design (`df_...` vs `nf_...`).
   - trading's own price token `trading`, at `~/.trading/secrets/datafeeder.token`.
7. **Configures trading:** `install.sh`, `bin/trading init --instance paper`, then `bin/trading doctor`.
8. Optionally starts both feeder daemons and registers their MCP servers with Claude Code.

## Safe to re-run

It clones only what is missing, never overwrites a token file, and every script it calls is idempotent. It never prints a token,
a password or a connection string (the Postgres password reaches the database on stdin only, and the feeders read the
connection string from a file). It does not collect anything from the network and does not choose providers, sources or
symbols for you.

## Using a token

```
curl -H "Authorization: Bearer $(cat ~/.findaemon/datafeeder/secrets/agents.token)" http://127.0.0.1:8703/v1/health
```

Manage tokens afterwards with `datafeeder tokens list|revoke|rotate|audit` and `newsfeeder tokens ...`.

## Not done here

- TimescaleDB is **not installed**; with `--timescaledb` the feeder only runs `CREATE EXTENSION` if the server already has it.
- The engine, the IBKR paper link and the Telegram bridge are not part of the installer.
- Private repositories need `gh auth login` (or an SSH key) before the clone step.
- The Homebrew/apt PostgreSQL install and the real clone of the three GitHub repositories are not exercised by the tests.

## Tests

```
bash tests/test_setup.sh        # also try: /bin/bash tests/test_setup.sh   (macOS bash 3.2)
```

They use throwaway stub repos and a temporary HOME: no network, no installs, no real data.
