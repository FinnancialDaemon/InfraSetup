# Prompt for Claude Code on WSL: install, check and report

Written 2026-11-25. First get this repository inside Linux, then start `claude` in `~/FinnancialDaemon/InfraSetup` and paste everything between the two lines.

```sh
mkdir -p ~/FinnancialDaemon && cd ~/FinnancialDaemon
gh auth login                       # the repositories are private (or use an SSH key)
git clone https://github.com/FinnancialDaemon/InfraSetup.git
cd InfraSetup && claude
```

---
Install the whole stack on this WSL Ubuntu 24.04 machine and check it. Nothing here has ever run on a real WSL, so expect defects.

Read first: `CLAUDE.md`, `docs/WSL_QUICKSTART.md`, `docs/wsl_ubuntu24.md`, `profiles/README.md`; after setup has cloned them, `~/agentic_trading/CONTINUE_HERE.md`.

Work in stages. Show the result of each, and stop at every GATE for my OK.

1. **Preflight (read only).** Ubuntu version; home not under `/mnt`; systemd; `gh auth status` or SSH to GitHub; `claude` and `agy` on PATH and logged in; free port 5432. Do not install or log in to anything yourself.
2. **Plan.** `./setup.sh --dry-run --postgres install` with the flags of quickstart step 4. List every sudo step. GATE.
3. **Install.** The real run (I type the Registrar passwords). Fix a defect with a failing test first, in the repository it belongs to; do not "fix forward" past a failed check without telling me.
4. **Test suites.** If a repo has no pytest, run its `./install.sh --with-tests` (Registrar has no install.sh: ask me before pip). Then: `.venv/bin/pytest -q` in DataFeeder, NewsFeeder, EventHub, Analysts; Registrar with `set -a; . ~/.registrar/secrets/test.env` (never print it); `bash tests/test_*.sh` here; `bin/trading test` in `~/agentic_trading`; `.venv/bin/python -m pytest -q research/auction_flow` there. Report counts and every failure.
5. **My secrets (I do them, you check presence and mode 600, never content):** `eodhd.token` and `tiingo.token` in `~/.findaemon/datafeeder/secrets/`; `eodhd.token` in `~/.findaemon/newsfeeder/secrets/`; `newsfeeder contact set`.
6. **My settings.** `bin/findaemon pg start`, `bin/findaemon start events data news`, then `bin/findaemon profile apply profiles/owner` (dry run). GATE. Then `--yes`; explain each KEPT or FAIL line. Show me the printed Registrar `rules add` / `gate set` commands (GATE each) and ask me for my capital per broker.
7. **Check.** `bin/findaemon check`. Token files in `~/.analysts/secrets/` (datafeeder, newsfeeder, eventhub, eventhub-manual, waker). One news read and one bar read through the Analysts MCP tools. After the US close restart DataFeeder, then confirm today's bar for SPY, XLK, AAPL and `_VIX`, and run `analysts radar run`, `analysts radar show`. Compare `analysts settings show` and `analysts radar profile show` with `profiles/owner`.
8. **Waker and cron. GATE:** only after I confirm the Mac's cron and waker are stopped (one machine makes records). `analysts waker status`, then `analysts waker start --token-file ~/.analysts/secrets/waker.token`, then the cron line. Note that `bin/findaemon start` (all) also starts the waker once a launcher and a rule exist.
9. **First "any ideas?"** I run `cd ~/FinnancialDaemon/Operator && claude`. Watch `analysts waker audit` and the launcher logs; tell me what it cost and any permission prompt or odd reply.
10. **Auction monitor** (optional): see `~/agentic_trading/research/auction_flow/README.md`. TWS or IB Gateway on Windows must be reachable at 127.0.0.1 from WSL (mirrored networking mode in `.wslconfig`; not verified). Without my IBKR imbalance subscription no live auction fields arrive; `close_report.py` works from trade history. Paper port by default; a live session only when I say so for that run (`--live-read-only`, market data only).

Report at the end: a table of PASS / FAIL / NOT RUN per stage, defects fixed (with tests), what is not verified, and decisions waiting for me.

Rules: ask before sudo and show the command; never print tokens, keys or connection strings; never overwrite a token; my settings change only with the exact command I approved; real trading is frozen, no orders; no live IBKR account except the auction monitor's market-data-only mode when I ask for that run; no other IBKR work than the auction monitor; no commit or push unless I ask; short answers with a recommendation.
---
