# Set up the whole system on WSL (instructions for an agent)

For Claude Code, `agy`, or any other coding agent asked to install this software on **WSL Ubuntu 24.04** with its owner present.
Written 2026-11-25, updated 2026-12-10. **Nothing here has run on a real WSL yet**: expect defects, report them, do not improvise around them.

Background, only if needed: `docs/WSL_QUICKSTART.md`, `docs/wsl_ubuntu24.md`, `profiles/README.md`, and after setup `~/agentic_trading/CONTINUE_HERE.md`.
The server runbook (`docs/AGENT_PLAYBOOK.md`) is for a different target: do not follow it here.

## What you are installing

A prediction and analysis system for stocks. **It places no orders.** Repositories (all private):

| Repository | Where | What |
|---|---|---|
| InfraSetup | `~/FinnancialDaemon/InfraSetup` | this installer, `bin/finndaemon` |
| DataFeeder, NewsFeeder, EventHub | `~/FinnancialDaemon/` | prices (port 8703), news (8701), events (8704) |
| Analysts | `~/FinnancialDaemon/Analysts` (home `~/.analysts`) | the Analyst and Counsel agents, the waker that starts them |
| Registrar | `~/FinnancialDaemon/Registrar` (home `~/.registrar`) | permanent record and grading; PostgreSQL |
| agentic_trading | `~/agentic_trading` | handoff documents, auction monitor; its trading engine is frozen |

## Rules (they override convenience)

1. **Stop at every GATE** and wait for the owner's yes. Never answer a gate yourself.
2. **sudo:** show the exact command and ask first.
3. **Secrets:** never print, read back, log or put on a command line any token, key, password or connection string. Check files only for presence and mode (`stat -c '%a %n' FILE`).
4. **The owner's decisions** (models, budgets, limits, lists, rules, capital, cron time, gate) are never invented or changed. Run a settings command only when the owner approved that exact command. Shipped examples are not defaults: when the wizard offers example tickers or example rules, skip them.
5. **No orders, no live brokerage account.** Do not start the trading engine.
6. Never overwrite a token or an existing settings file. Dry run before every real run.
7. Fix a defect with a failing test first, in the repository it belongs to. No commit or push unless the owner asks.
8. At the end report PASS / FAIL / NOT RUN per step, and say what you did not verify.

## Step 1. Preflight (read only)

```sh
cat /etc/os-release | head -3            # Ubuntu 24.04
pwd                                      # under /home, never under /mnt
timedatectl | grep 'Time zone'           # cron times below are in this zone; the owner's is America/Mexico_City
test -d /run/systemd/system && echo systemd || echo "no systemd (optional)"
command -v git gh claude agy
ss -ltn | grep -E ':(5432|8701|8703|8704)\b' || echo "ports free"
gh auth status
```
- `claude` runs the Analyst and the Operator; `agy` runs Counsel. Installing and logging in to them is the **owner's** step.
- GitHub: the account needs the `FinnancialDaemon` repositories and `bsdero/agentic_trading`. The installer clones over HTTPS, so run `gh auth login` and then `gh auth setup-git` (the owner types the credentials).

## Step 2. This repository

```sh
mkdir -p ~/FinnancialDaemon && cd ~/FinnancialDaemon
test -d InfraSetup || git clone https://github.com/FinnancialDaemon/InfraSetup.git
cd InfraSetup && git status -sb
```

## Step 3. Plan (changes nothing)

```sh
./setup.sh --dry-run --postgres install \
  --analyst-model sonnet --counsel-model gemini-4-neon-high \
  --analyst-budget-usd 1.50 --timeout-s 1500 \
  --daily-cron "30 17 * * 1-5"
```
The model names, budget, timeout and cron time are what the owner used before. List every sudo step to the owner.
**GATE:** are those five values still right, is no other machine running the nightly job or the waker (the cron line installed here starts making records), and may the install go ahead? Without `--daily-cron` nothing is scheduled.

## Step 4. Install (the owner runs it)

The installer asks questions, sudo asks for a password, and the Registrar asks for five database passwords at a hidden prompt. An agent's shell usually cannot answer them, and `--yes` is refused for this install.
Give the owner this command to run **in their own Ubuntu terminal**:

```sh
cd ~/FinnancialDaemon/InfraSetup
./setup.sh --postgres install \
  --analyst-model sonnet --counsel-model gemini-4-neon-high \
  --analyst-budget-usd 1.50 --timeout-s 1500 \
  --daily-cron "30 17 * * 1-5"
```
Do not add `--suggested-tickers`, `--registrar-seed-examples`, `--first-run`, `--operate` or `--start`: they adopt examples or start things before the settings are in place.
Without sudo for PostgreSQL, add `--pg-user-cluster` (a cluster the owner owns; port 5432 free, or `--pg-port N`).
If it stops, read the message, fix the cause and run it again: existing homes and tokens are kept.

## Step 5. Test suites (before any daemon runs)

If a repository has no `.venv/bin/pytest`: `./install.sh --with-tests` in DataFeeder, NewsFeeder, EventHub or Analysts; for the Registrar ask the owner, then `.venv/bin/pip install -e '.[test]'`.

```sh
cd ~/FinnancialDaemon
for r in DataFeeder NewsFeeder EventHub Analysts; do (cd $r && echo "== $r" && .venv/bin/pytest -q | tail -3); done
(cd Registrar && set -a && . ~/.registrar/secrets/test.env && set +a && .venv/bin/pytest -q | tail -3)
# Linux/WSL sweep: skip macOS-emulation suites (test_macos.sh, test_uninstall_macos.sh)
# — they run on macOS hosts only (see DECISIONS.md D67)
(cd InfraSetup && for t in tests/test_*.sh; do case "$t" in *macos*) continue ;; esac; echo "== $t"; bash "$t" | tail -1; done)
(cd ~/agentic_trading && bin/trading test | tail -3)
(cd ~/agentic_trading && .venv/bin/python -m pytest -q research/auction_flow | tail -3)
```
Counts on the owner's Mac (2026-11-25): Analysts 1483 passed, 1 skipped; InfraSetup suites all passing; auction monitor 37; trading 5216 passed, with one test that fails only when a news feeder already uses port 8701.

## Step 6. The owner's secrets (they do it; you check presence and mode 600)

| File or command | For |
|---|---|
| `~/.findaemon/datafeeder/secrets/eodhd.token`, `tiingo.token` | price providers |
| `~/.findaemon/newsfeeder/secrets/eodhd.token` | news mention counts |
| `newsfeeder contact set EMAIL` (feeder instance `paper`) | SEC news sources |

At a terminal (without `--yes`) the installer asks once for the EODHD key, typed hidden by the owner, and writes both `eodhd.token` files; it also reports whether `claude` is logged in. A model you did not give with `--analyst-model` / `--counsel-model` is asked with a numbered menu (the `claude` models of `share/desk-models.claude` for the Analyst, what `agy models` prints for the Counsel, a different vendor from the Analyst; nothing is preselected, Enter skips; not asked with `--yes` or `--dry-run`). The Desk's own host questions (API or agent program per role) exist only in the macOS full install.

**The install ends with a how-to-run guide** (`deploy/postinstall_help.sh`, text only): start (Server, Workstation, one service, PostgreSQL on demand), status and check, logs, stop and restart, backup and uninstall, with the real paths of this install and only the lines of your mode. The Screener shows WARN "no active profile yet" until you activate a profile: it is up.

**A re-run skips what is done.** Each finished step (DataFeeder, NewsFeeder, EventHub, Analysts, Registrar, and on a server Screener, Hub, Desk, Predictor, Proxy) is recorded in `install.steps` with a fingerprint of the command line. The same command run again skips a step when its program still runs (`--help`) and its token files are still there; the skip line says whether its daemon is running (the installer never starts one). A different option runs every step again (they keep what exists). `--start` and `--registrar-seed-examples` never skip their step. To redo one step, remove its line from `install.steps`.

**No typing of database passwords:** add `--generate-passwords` and each database role gets a random password, kept only in the mode-600 DSN files (never typed, shown or logged; `desk_owner` gets none).

## Step 7. Settings, then services

```sh
cd ~/FinnancialDaemon/InfraSetup
bin/finndaemon pg start                            # PostgreSQL runs only when started
bin/finndaemon profile apply profiles/owner        # DRY RUN
```
`profiles/owner` is the repository owner's own settings. Apply it only if the person with you is that owner.
**GATE:** show the plan. Then `bin/finndaemon profile apply profiles/owner --yes`, and explain every `KEPT` and `FAIL` line.

It prints two Registrar commands (`registrar rules add --from ...`, `registrar gate set ... --from ...`): **GATE** each (check `registrar rules show` and `registrar gate show` first).
Ask the owner for the capital per broker and, with their yes, run `analysts settings capital BROKER AMOUNT CURRENCY`.

```sh
bin/finndaemon start events data news              # not the waker yet
```

## Step 8. Verify

```sh
bin/finndaemon check                               # services and PostgreSQL PASS; "waker: configured but not running" FAILs until step 9
ls -l ~/.analysts/secrets/                        # datafeeder, newsfeeder, eventhub, eventhub-manual, waker: all mode 600
analysts settings show
analysts radar profile show                       # version with min_span_multiple 50
analysts calls list                               # empty on a new machine
analysts waker status
```
Prices: DataFeeder collects when its daemon starts and every 24 hours after. **After 16:30 New York** run `bin/finndaemon restart data`, wait a few minutes, then confirm a bar for the last session for SPY, XLK, AAPL and `_VIX` (`datafeeder ... bars SYMBOL --limit 2`, instance `paper`), and run `analysts radar run` and `analysts radar show`.
Through the Analysts MCP server, read one news item and one bar: this proves the tokens work.

## Step 9. Waker (starts paid agent sessions)

**GATE:** the owner confirms no other machine is running its waker or cron (one machine makes records), and accepts the cost (about three sessions per idea; the daily cap counts less than a session may spend).

```sh
analysts waker start --token-file ~/.analysts/secrets/waker.token
analysts waker status                             # running true
sudo service cron start                           # or systemctl; WSL stops cron when the VM idles
crontab -l                                        # one daily_after_close.sh line
```
For daily use, one script starts, stops and reports everything, the waker included: `bin/finndaemon start|stop|status` (`start` also starts the waker once a launcher and a rule exist). `analysts waker pause|resume` stops and allows launches without stopping it. The waker does not restart by itself after a reboot.

## Step 10. First "any ideas?"

The **owner** runs `cd ~/FinnancialDaemon/Operator && claude` and asks "any ideas?". Watch `analysts waker audit` and the logs in `~/.analysts/logs/`. Report the cost, every permission prompt and any odd reply.

## Optional: auction monitor

`~/agentic_trading/research/auction_flow/README.md`. It needs TWS or IB Gateway reachable at 127.0.0.1 from WSL; with TWS on Windows that likely needs `networkingMode=mirrored` in `%UserProfile%\.wslconfig` (not verified).
Live auction imbalance needs an IBKR subscription the owner has not bought yet; `close_report.py` works from trade history. Paper session by default; a live session only when the owner says so for that run.

## When something fails

| Symptom | Look at |
|---|---|
| clone fails | `gh auth status`, `gh auth setup-git`; access to both accounts |
| `bash\r` errors | a checkout with Windows line endings: clone again inside Linux |
| token file refused | the file must be mode 600 and not under `/mnt` |
| Counsel never answers | `agy` logged in; `analysts waker audit` |
| "any ideas?" `blocked` | the reason and `person_command` in the answer (`Analysts/docs/analyst.md` section 22) |
| a feeder says another process writes | stop the daemon before `collect once` or `lookup`, then start it again |
