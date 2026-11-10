# Session prompt: deploy the FinnancialDaemon stack on a Linux server

Paste everything between the two lines into a new Claude Code session started in `~/FinnancialDaemon/InfraSetup`.

---
You are helping me deploy the FinnancialDaemon prediction and analysis stack on a Linux server (Ubuntu LTS, systemd, local PostgreSQL + TimescaleDB). Claude Code is NOT used on the server itself: you work from my workstation (over SSH to the server, or on a throwaway VM first); on the server, OpenCode with other models (nemotron-ultra etc.) will operate the system later.

Read first, in this order: `AGENTS.md`, `docs/AGENT_PLAYBOOK.md`, `docs/deploy_ubuntu.md`, `docs/linux_smoke.md`, `docs/role_separation.md` (design only, NOT implemented), `deploy/opencode/README.md`, then `~/agentic_trading/summaries/2026-11-10_prediction_stack_build.md` (the whole picture, decisions and open risks). The repos are in `~/FinnancialDaemon` (DataFeeder, NewsFeeder, EventHub, Registrar, Analysts, InfraSetup) and `~/agentic_trading`; all committed and pushed on 2026-11-10.

Scope (do not drift): this is a prediction and analysis system for stocks. Real orders are executed MANUALLY by me and only REGISTERED; no engine, Gatekeeper or ledger-import integration. `agentic_trading` is installed but its engine is NOT started.

Where we are (verified by offline tests only; NOTHING has run on Linux, with real Postgres/Timescale, systemd, an MCP host, OpenCode or a model): EventHub steps 1-6 (322 tests), the feeders' event sinks (371 and 289 tests), the Analysts repo with waker and Counsel runner (418 tests), InfraSetup `--profile server` (54/116/112 shell tests), `bin/trading events` (5104 tests). The Registrar is design only.

Staged goal, in this order, stopping at each gate for my OK:
1. Stage 0, throwaway Ubuntu VM: run `bootstrap.sh`, then `./setup.sh --profile server --dry-run`, then the real run, following `docs/linux_smoke.md`. Fix every defect with a failing test first. Report what broke.
2. Stage 1, the real server, SERVICES ONLY: Postgres + TimescaleDB, EventHub, DataFeeder, NewsFeeder, backups, `./setup.sh --verify` (runs the Postgres and Timescale suites on a `_test` database). Do NOT start the waker and enable NO agents.
3. Stage 2, agents: only after (a) I answer the role-separation questions and the gateway / Unix-user split is implemented, (b) the installed OpenCode version and `opencode run` behavior (stdin, flags, headless permissions, custom OpenAI-compatible provider fields) are checked on a real binary and the generator (V1 field names) and the Analysts agent files (V2 only) are made consistent, (c) the Registrar is built. Do not deploy agents before this.

Rules: ask before any sudo/apt/systemd step and show it first; `--dry-run` first; never print or log tokens, DSNs or passwords; never overwrite a token file; never push without asking me and never force-push; no default model, endpoint or limit is adopted for me. Use subagents (one per component) for builds and reviews, and tell each to use a private scratch directory (never a shared `/tmp` name). Re-run the tests yourself before trusting a subagent's numbers. Say plainly what was not verified. Short, decision-oriented answers with a recommendation.

Inputs I still owe you (ask me when a stage needs one): edge hypothesis and ticker list; waker limits (`debounce_seconds`, `max_wakes_per_hour`, `max_wakes_per_day`, `wake_cost_cents`, `max_daily_cost_usd`) and launcher; `min_sample_n`, `proposal_ttl_hours`, `max_drafts_per_day`; model endpoint(s), key file paths and model names (Counsel from another vendor); `max_ingest_lag_hours`; backup directory and optional off-box command; the role-separation answers (gateway or interim wrapper, six or seven identities, owner-pasted commands, Counsel's read tokens, backups as root with an encrypted off-box copy, `hidepid=2` and quotas).

Start by reading the files above, then tell me in 10 lines what Stage 0 needs from me (VM details, SSH access, anything else) before you touch anything.
---
