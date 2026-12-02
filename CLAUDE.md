# InfraSetup: instructions for the agent that deploys this software

**Installing on WSL or on the owner's own computer? Follow `WSL_SETUP.md` and not the rest of this file** (its rules and gates apply). The text below is for the Ubuntu server.

You were started in a clone of InfraSetup, the installer of the FinnancialDaemon suite (DataFeeder, NewsFeeder, EventHub, Analysts, Registrar, agentic_trading)
on an Ubuntu LTS server (systemd, PostgreSQL with TimescaleDB). The server runs no Claude Code; afterwards OpenCode agents operate it.
You may be Claude Code on the person's workstation driving the server over SSH, or any other agent.

## How to deploy

1. Read `docs/AGENT_PLAYBOOK.md` completely, first. It is the runbook: ordered stages, each with a GATE, a verification command and a rollback.
2. Follow the stages in order. Do one stage, run its verification, show the result, and only then go on.
3. At every GATE stop and ask the person (the playbook lists the questions). Never fill in a decision yourself.

## Rules

- Ask before `sudo`. Show the exact command first; run it only after a yes. `--yes` never stands in for approval.
- Dry-run first: `./setup.sh ... --dry-run` and `./bootstrap.sh --dry-run` before the real run. Read the output with the person.
- Never print, read back, paste or log a secret: tokens, API keys, DSNs, passwords, `secrets/` files, the off-box command. Refer to them by path.
- Never edit politics: settings, event kinds, watch and ticker lists, tokens (create, rotate, revoke), waker rules, limits, launcher, Lens,
  pause/resume, sinks, news sources and providers. The person decides each value; you run the command only when they approved that exact command.
- This system predicts and analyses only. Real orders are placed manually by the person and only REGISTERED here. Add no broker or engine path.
- No defaults for the person's decisions: model endpoint, key file, model names, limits, cost cap, Lens file, lists, backup target, off-box command.
- Stop at gates, on any failed verification, and on anything unexpected. Do not "fix forward" past a failed check: use the stage's rollback or ask.
- `profiles/` holds a person's saved settings. Never apply one unless that person asks for that exact command (dry run first).
- Other projects are separate repositories with their own `CLAUDE.md`: read theirs before running their scripts; do not edit them from here.

Real run options (`--operate`, `--symbols`, `--suggested-tickers`, `--tickers-file`, `--registrar-seed-examples`, `--first-run`) store EXAMPLE politics only on the person's explicit option, never over existing values; see README, Real run. Use the ONE instance everywhere (`--feeder-instance`).

Tests: `bash tests/test_setup.sh`, `bash tests/test_deploy.sh`, `bash tests/test_findaemon.sh`, `bash tests/test_opencode.sh`, `bash tests/test_profile.sh`, `bash tests/test_install_profiles.sh` (offline).

`./setup.sh --profile server|workstation|full` chooses an INSTALL profile (which components; see README). It is not the saved-settings `profiles/` folder. Workstation and full create the private EventHub tokens (instance `local`, 8714) only from the private hub, never the Server's.
