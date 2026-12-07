# InfraSetup: instructions for the agent that deploys this software

**Installing on WSL or on the owner's own computer? Follow `WSL_SETUP.md` and not the rest of this file** (its rules and gates apply). The text below is for the Ubuntu server.

You were started in a clone of InfraSetup, the installer of the FinnancialDaemon suite (DataFeeder, NewsFeeder, EventHub, Analysts, Registrar, agentic_trading)
on an Ubuntu LTS server (systemd, PostgreSQL with TimescaleDB). The server runs no Claude Code; afterwards OpenCode agents operate it.
You may be Claude Code on the person's workstation driving the server over SSH, or any other agent.

**Amended 2026-12-04 for blueprint v2.0 (`~/FinnancialDaemon/design.md`, section 4.6, 4.12, 4.13, Annex A; `Blueprints/docs/install-profiles.md` v2.0 block). The installer code is still v1.4: this block is the TARGET, not yet built; where it conflicts with the text below, this block wins, and a conflict with the Blueprint is reported to the owner.** The Server becomes: PostgreSQL, EventHub, DataFeeder, NewsFeeder, **Screener (8705), Registrar-Hub (8707, `registrar --instance hub`, db `registrar_hub`), Desk (8706 intake daemon; the run job under OS user `finndaemon-desk`)**, the Proxy in Remote mode, the Server Operator (S11, OS user `finndaemon-sysop`); five databases; **no Workstation Registrar and no Analysts toolkit on the Server** (the Analyst, Counsel and Toolkit move under the Desk). Never write a model credential from a script (the Desk's credential is the owner's, mode 600 in `finndaemon-desk`'s home, never in a backup or log). `finndaemon` must learn `screener`, `registrar-hub`, `desk` and the Proxy; `backup.sh` must dump `registrar_hub` and `desk` instead of the Workstation Registrar. `agents/operator.md` is the Server Operator prompt (S11). Politics you never set now also include the Desk's budget pools, quotas, profile, `max_filing_lag_sessions` and the go-live gate criteria; you print the command and the owner runs it.

**Amended 2026-12-07 for blueprint v2.1 (`design.md` 4.10, 4.12, 4.14; D42, D43; branch `v2.1-modes`). Built and tested offline only; nothing has run on a real host. Where this block conflicts with the text below, this block wins.**
- **Install modes.** `./setup.sh --mode A|B|C` (A server, B workstation, C full); `--profile server|workstation|full` stays as an alias for one release and says so. `--dry-run` first; `--yes` never approves `sudo` (`--approve-sudo` after reading the list). `--backup-dir DIR` is required in every mode, has no default, and is refused inside a prefix (the path is normalised first). Without `--mode` and without a terminal the older mode-less user-level install still runs (legacy homes); on a terminal the wizard asks for the mode.
- **One prefix, one shape:** `bin/ lib/ share/ etc/ var/`; secrets in `etc/secrets/<component>/` (a component's `var/<c>/secrets` is a link to it, so components keep reading `<home>/secrets`). Mode A: `/opt/FinnDaemon-<version>` (version = `share/VERSION`), symlink `/opt/FinnDaemon`, units and the sudoers file name the symlink; three OS users `finndaemon`, `finndaemon-desk` (only with `--include desk`), `finndaemon-sysop` (only with `--include operator`); `bin lib share` root-owned and sealed at the end; secrets dirs 710, the Desk's 700. Mode B: `$HOME/FinnDaemon`, no sudo. Mode C: both prefixes, sudo once to create the Server prefix and give it to you, no dedicated users. The only things outside a prefix: PostgreSQL, the links registering units/plists, the sudoers link, the symlink, the journal, `--backup-dir`. `setup.sh` prints `usermod -aG finndaemon <you>` and never runs it.
- **Units:** `systemctl link` of units kept in `share/systemd` (Linux mode A); `systemctl --user` units in `share/systemd-user` (B, C; `loginctl enable-linger` is printed, not run); launchd plists from `deploy/launchd.py` in `share/launchd` for macOS mode A (a job's calendar is converted exactly or refused; no time is guessed). `deploy/layout.sh check` verifies folders and modes (called by `verify.sh`).
- **Old homes** (`~/.analysts ~/.registrar ~/.finn ~/.eventhub-local ~/.findaemon`) are never moved: the plan prints backup, copy and verify commands and the `*_HOME` variables. **Upgrade (A, C):** install the new prefix beside the old (`./setup.sh --mode A`; it does not flip the link), then `./setup.sh upgrade --mode A` (stop, copy `etc` and `var`, flip, start); `./setup.sh rollback --mode A` flips back (schema changes are additive and are not undone). Modes B and C Workstation part: `upgrade` backs up without secrets and keeps `etc var secrets`.
- **Names:** `finndaemon` (CLI, units, users, `FINNDAEMON_*`); `findaemon` is a deprecated wrapper that warns; `FINDAEMON_*` is still read for one release. `--include predictor` (S14, 8708, database and role `predictor`) wires its unit, launcher and role script and is skipped with a message when its repository is absent. `deploy/desk_create_pg_roles.sql` makes the Desk's database and roles (no table).
- **Open questions to the owner (not worked around):** the Desk intake (service user) cannot read `etc/secrets/desk` (700, `finndaemon-desk`), so `pg_intake.dsn` is not written and the intake stays off; `finndaemon-desk` and `finndaemon-sysop` cannot traverse `etc/` (750, group `finndaemon`) without membership that would widen them; the Server Operator's own folder `etc/secrets/sysop` is my choice; mode C shares one checkout under the Server prefix; Predictor's role script is assumed at `Predictor/scripts/create_pg_role.sql`.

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

Tests: `bash tests/test_setup.sh`, `bash tests/test_deploy.sh`, `bash tests/test_finndaemon.sh`, `bash tests/test_modes.sh`, `bash tests/test_opencode.sh`, `bash tests/test_profile.sh`, `bash tests/test_install_profiles.sh`, `bash tests/test_screener.sh`, `bash tests/test_services.sh`, `bash tests/test_operator.sh` (offline).

`./setup.sh --mode A|B|C` (alias `--profile server|workstation|full`) chooses an INSTALL mode (which components and where; see above and README). It is not the saved-settings `profiles/` folder. Workstation and full create the private EventHub tokens (instance `local`, 8714) only from the private hub, never the Server's.
