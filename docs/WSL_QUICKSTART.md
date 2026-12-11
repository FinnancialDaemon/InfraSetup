# Quickstart: install the whole stack (WSL Ubuntu 24.04, and the same on a Mac)

Written 2026-11-24, updated 2026-11-25. To let a coding agent do it with you, tell it to read `../WSL_SETUP.md`. Read `docs/wsl_ubuntu24.md` for the reasons behind each step. The commands below come from `./setup.sh --help` and `bin/finndaemon --help`.

> **Honest status.** Nothing here has run on a real WSL or on a fresh machine. It is covered by tests with stubs. Run `--dry-run` first, read every line, and keep the
> error text of anything that fails. Your politics (models, budget, timeout, wake limits, Lens, rules, candidate settings, cron time) are never filled in for you.

## Part 1: WSL Ubuntu 24.04

### 1. Prepare (once)
1. In Windows PowerShell: `wsl.exe --install -d Ubuntu-24.04`, then open Ubuntu.
2. Work only under your Linux home (`/home/you/...`). Never under `/mnt/c`: setup refuses it (mode 0777 breaks the 600-mode token checks).
3. Optional but recommended, systemd: `sudo nano /etc/wsl.conf`, add
   ```
   [boot]
   systemd=true
   ```
   then in PowerShell `wsl.exe --shutdown` and reopen Ubuntu. Nothing edits this file for you.
4. GitHub access for the private repositories: `gh auth login` (install `gh` first) or an SSH key. Setup stops with a message if a clone fails.
5. `claude` and `agy` must be on your PATH (for example in `~/.local/bin`). Getting and logging in to them is your own step; the installer does not do it.

### 2. Get InfraSetup
```sh
mkdir -p ~/FinnancialDaemon && cd ~/FinnancialDaemon
git clone https://github.com/FinnancialDaemon/InfraSetup.git
cd InfraSetup
```

### 3. Read the plan, nothing changes
```sh
./setup.sh --dry-run --postgres install --registrar-seed-examples
```
WSL is detected and the `wsl` profile is chosen (it says so). Every sudo step is listed.

### 4. Install
```sh
./setup.sh --postgres install --approve-sudo \
  --analyst-model sonnet --counsel-model gemini-4-neon-high \
  --analyst-budget-usd 1.50 --timeout-s 1500 \
  --daily-cron "30 17 * * 1-5"
```
- The four model, budget and timeout values are the ones the Mac uses. They are yours to change. Without the flags the launchers stay refused until you fill `~/.analysts/config/launchers.env`.
- `--daily-cron` is optional. Without it nothing is scheduled. The time is yours; there is no default.
- It asks for five hidden Registrar role passwords. On WSL it also creates a permanent PostgreSQL superuser role named after you (shown in the plan). Narrow it later with `ALTER ROLE <you> NOSUPERUSER`.
- No sudo for Postgres at all: add `--pg-user-cluster` (your own cluster in `~/.pgdata`, port 5432 must be free or pass `--pg-port N`).

### 5. Line endings
Every repository ships a `.gitattributes` that keeps LF line endings (added 2026-11-25). Nothing to do; `bin/finndaemon check` names a checkout without it.

### 6. Start and check
```sh
cd ~/FinnancialDaemon/InfraSetup
bin/finndaemon pg start        # PostgreSQL ON DEMAND; says when it needs sudo
bin/finndaemon start           # events, data, news (and the waker only if you configured it)
bin/finndaemon status          # one table + the operational check
```

### 7. Your politics (setup printed the commands; it runs none)
- Wake limits, at least one rule, the launcher (a command that points at `~/.analysts/bin/analyst_launcher.sh`; Counsel uses `--profile counsel`), identities, Lens, candidate settings, radar profile.
- Broker capital: `analysts settings capital BROKER AMOUNT CURRENCY`.
- Your Lens: write one, then `analysts waker lens set <file>` (the owner of this repository has one in the saved profile below).
- Until a launcher and a rule exist the waker is "not configured" and is never started.

#### Restoring the owner's saved settings (`profiles/owner`)
```sh
bin/finndaemon profile apply profiles/owner          # dry run: read every line
bin/finndaemon profile apply profiles/owner --yes    # apply
```
Only the owner should apply it: these are one person's choices, not a recommendation. Anyone else makes their own folder. See `profiles/README.md`.

### 8. Keys, data and the one-machine rule
- Provider keys are yours to place (mode 600): `~/.findaemon/datafeeder/secrets/eodhd.token` and `tiingo.token`; `~/.findaemon/newsfeeder/secrets/eodhd.token` for the news counts. SEC sources need `newsfeeder contact set`.
- At a terminal (not with `--yes`, piped input or a server install) the installer asks once for the EODHD API key (hidden, Enter skips) and writes `eodhd.token` (mode 600) for DataFeeder and NewsFeeder; an existing file is kept and no provider is enabled. It also reports whether `claude` is logged in; `agy` has no status command, so it only reminds you.
- Service tokens made by setup last 30 days; renew with each service's `tokens rotate`.
- DataFeeder's daily level runs when the daemon starts and every 24 hours after. Start or restart it after 16:30 New York, or the evening radar sees the previous session.
- Only one machine should make records: stop the old machine's waker and cron before you start them here. `bin/finndaemon start` (all) starts the waker as soon as a launcher and a rule exist, including after a profile apply.
- Auction monitor (optional, `agentic_trading/research/auction_flow/`): needs TWS or IB Gateway reachable at 127.0.0.1 (paper by default; live only with `--live-read-only`, market data only). Live imbalance needs an IBKR subscription; the closing report works without it. With TWS on Windows that likely means `networkingMode=mirrored` in `%UserProfile%\.wslconfig` (not verified).

### 9. Use it
The Operator is a Claude Code session: `cd ~/FinnancialDaemon/Operator && claude`, then say "Hi, any ideas?". Daily steps: `TUTORIAL.md` in agentic_trading.

### WSL specifics to remember
- **cron** does not start by itself and stops when the WSL virtual machine idles. Start it: `sudo service cron start` (or `sudo systemctl start cron`). For a job with no Ubuntu window open, use Windows Task Scheduler: `wsl.exe -d Ubuntu -- /home/YOU/.analysts/bin/daily_after_close.sh`.
- **PostgreSQL** never starts at boot or login: `bin/finndaemon pg start|stop|status`.
- **Windows** reaches the services on `localhost` (8701 news, 8703 data, 8704 events).
- **A fresh machine starts empty**: no theses, no radar log. Those stay on the machine where they were made.

## Part 2: macOS (same steps, with these differences)

Yes, a Mac user follows the same order. What changes:
1. **No WSL steps.** There is no `wsl` profile; setup uses the workstation path. Skip systemd, `/mnt` and `.wslconfig`.
2. **PostgreSQL**
   - You already run Postgres: use `--postgres existing` (and `--pg-host/--pg-port/--pg-user`). Nothing is installed or started for you.
   - You want it installed: `--postgres install` uses Homebrew, picks the version already installed or running (else 16), and does not start it at login (`brew services` is not used).
   - Start and stop: `bin/finndaemon pg start|stop|status`. It detects the Homebrew cluster and runs `pg_ctl` for you, with no sudo.
3. **No sudo and no `--approve-sudo`** on the workstation path.
4. **An existing install is never overwritten.** Homes (`~/.analysts`, `~/.registrar`, `~/.findaemon`), tokens, `launchers.env` and launcher scripts that differ are kept (a diff is shown). Run `./setup.sh --dry-run` first and read it.
5. **cron on macOS** does not run while the Mac sleeps and does not catch up. For a reliable daily job see `Analysts/docs/radar_notes.md` (`pmset repeat wake`, or launchd). If you already have a hand-made (untagged) cron line for `daily_after_close.sh`, `--daily-cron` stops with a message instead of adding a second line; `--adopt-daily-cron` replaces your line by the tagged one after printing a diff. `bin/finndaemon check` recognises such a hand-made line.
6. Notifications use `osascript`; on Linux they use `notify-send` when a desktop is present, else only a log line.
7. Everything else is identical: launchers, `launchers.env`, `~/.local/bin` links, the Operator workspace, politics, `bin/finndaemon`.

## Part 3: start, stop and status (every daemon)

One command for everything: `bin/finndaemon`.

| What | Start | Stop | Status |
|---|---|---|---|
| All daemons, in dependency order (events, data, news, waker) | `bin/finndaemon start` | `bin/finndaemon stop` | `bin/finndaemon status` |
| One or several | `bin/finndaemon start events data` | `bin/finndaemon stop news` | `bin/finndaemon status waker` |
| Restart | `bin/finndaemon restart [SERVICE...]` | | |
| Operational check alone (PASS/WARN/FAIL/SKIP table) | | | `bin/finndaemon check` |
| PostgreSQL (on demand) | `bin/finndaemon pg start` | `bin/finndaemon pg stop` | `bin/finndaemon pg status` (also `pg wait`, `pg init`, `pg detect`) |
| Pause or resume the waker (it keeps running) | `analysts waker pause` | `analysts waker resume` | `bin/finndaemon status waker` says `paused` |
| The waker alone | `analysts waker start --token-file ~/.analysts/secrets/waker.token` (or `bin/finndaemon start waker`) | `analysts waker stop` | `analysts waker status` |

SERVICE names: `events`, `data`, `news` (alias `feeds`), `waker`, `all`.

- **Registrar** has no daemon. Its jobs are the cron entry. `finndaemon status registrar` shows the result of `registrar doctor`.
- **Trading engine** is frozen and is not part of `all`. Name `engine` explicitly to start it. `notify` is not part of `all` either.
- **Waker** starts only when a launcher and at least one rule exist. Otherwise it is reported "not configured (needs your decision)", not as a failure.
- **Order of a working session:** `pg start`, then `start`, then `status`. At the end: `stop`, then `pg stop`.
- **Exit codes:** `status` exits 1 when something is down. A configured waker that is stopped counts as down.
- **Server profile** (Ubuntu with the systemd units): the same commands run `sudo systemctl ...` and print each command first.
- **Instances:** the daemons serve instance `paper`. `status` warns when a feeder's own CLI defaults to a different store. Export `DATAFEEDER_INSTANCE=paper`, `NEWSFEEDER_INSTANCE=paper` and `EVENTHUB_INSTANCE=paper`, or pass `--instance paper`.

## Part 4: first checks

```sh
bin/finndaemon check
```
Expect PASS for the three services and Postgres; WARN for politics not yet set; the waker "not configured" until you set a launcher and a rule. A failing news source (for example an SEC feed for a ticker without filings) is a WARN, not an install problem.
