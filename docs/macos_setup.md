# macOS setup runbook: mode C on this Mac (Server and Workstation on one machine)

Status: **prepared and tested offline against stubs only (tests/test_macos.sh). It has never run on a real Mac.** Read every command before you run it. Nothing here runs without you; `--yes` never approves `sudo` or `brew`.
Design: `design.md` 4.10 and 4.14 (v2.1). This runbook is for the owner; the tools it names are in `InfraSetup/deploy/`.

What mode C gives you: the Server part in `/opt/FinnDaemon-<version>` (one `sudo` step creates it and gives it to you; `/opt/FinnDaemon` is a symlink to the active one), the Workstation part in `$HOME/FinnDaemon`, one code checkout under the Server prefix, PostgreSQL = Homebrew `postgresql@N` as it is, and the `finndaemon` supervisor (user-level launchd agents, started on demand, never at login). Everything of ours is inside the two prefixes. Outside them, only: PostgreSQL, the `/opt/FinnDaemon` symlink, `~/Library/LaunchAgents` links of the jobs you schedule, and your `--backup-dir`.

## 0. Before anything

1. Pick a backup folder outside both prefixes (no default). Example: `~/FinnBackups`. It must not lie inside `/opt/FinnDaemon-2.1`, `/opt/FinnDaemon` or `~/FinnDaemon` (symlinks and case are resolved; setup refuses it).
2. Read the preflight, read-only (prints PASS/WARN/FAIL, your existing live installs and the old-home migration plan; changes nothing):
   ```
   cd ~/FinnancialDaemon/InfraSetup
   bin/finndaemon doctor --mode C --backup-dir ~/FinnBackups
   ```
   Prints one row each for: os, python3.12, brew, git, postgresql, pg-reachable, every port (8701 8703 8704 8705 8706 8707 8708 8714 and the live 8801 8803 8804 8805), disk (reported, no minimum is defined), sudo (presence only, never run), `/opt`, the prefixes; then `FOUND` lines for `~/.finn ~/.analysts ~/.registrar ~/.eventhub-local ~/.findaemon ~/.trading`, a crontab `daily_after_close` entry, loaded launchd jobs and LaunchAgents with "finn" in their name; then the migration plan (backup, copy, verify, or keep in place with the `*_HOME` variable).
   - FAIL rows stop a real run. A `WARN port-87xx in use by ...` means a live daemon holds the port: **a new daemon cannot start there until you stop the old one yourself** (the supervisor refuses and names the holder; nothing is stopped for you).
   - Python 3.12 missing: `brew install python@3.12` is your step.

## 1. Look at the plan (dry run; runs nothing)

```
./setup.sh --mode C --dry-run --backup-dir ~/FinnBackups
```
It prints, in order: the plan, the preflight, the **stack manifest**, the sudo step, the layout, PostgreSQL, the checkouts (`git clone --branch ...`), the roles, every component's own `install.sh`/`setup.sh` call, the agents, and your next steps. Nothing is cloned, created or loaded. Check the manifest table: component, repository, branch.

The manifest is `share/stack.manifest` (editable; one line `COMPONENT URL BRANCH`). Default branches: DataFeeder, NewsFeeder, EventHub `main`; Screener `v2.1-rules`; Registrar `v2.1-hub-rules`; Desk `v2.1-hosts`; Predictor `build-predictor`; Proxy `v2.1-proxy` (cloned only with `--include proxy`); Analysts (carries the `finn` Operator tools) `v2.1-operator-tools`. Another file: `--manifest PATH`.

## 2. Install (the real run)

PostgreSQL first, if `postgresql@N` is not installed (Homebrew; the installed one is always used, and `--pg-version N` picks among installed ones):
```
brew install postgresql@17          # your step; or let setup run exactly this with --approve-brew
```
Then, with the sudo step approved after reading it in the dry run (two commands: `sudo install -d -o <you> -g <your group> /opt/FinnDaemon-2.1` and `sudo ln -sfn /opt/FinnDaemon-2.1 /opt/FinnDaemon`):
```
./setup.sh --mode C --backup-dir ~/FinnBackups --approve-sudo
```
Add `--include proxy` only if you want the Proxy (default off in Mode L). Add `--calendar NAME=EXPR` only for jobs you want scheduled (section 5). It asks "Proceed?" unless `--yes`.

What it does, and prints, in order:
1. Preflight again; FAIL rows stop it.
2. The manifest table.
3. The sudo step (or "no sudo needed"), then everything below as you.
4. Layout of both prefixes (`bin lib share etc var`, `var/run`, `var/log`, `etc/secrets/<component>/` mode 700, files 600, `var/<c>/secrets` is a link into `etc/secrets/<c>`).
5. PostgreSQL: detect (never installs without `--approve-brew`), start on demand with `pg_ctl` (no `brew services`), then for each component the project's own `scripts/create_pg_role.sql` run as the Homebrew superuser (you): databases and roles `datafeeder newsfeeder screener predictor`, `registrar_hub` (five roles), `desk` (three roles; `desk_create_pg_roles.sql`), each with a `_test` database. **psql asks each password at its hidden prompt, and asks again once to write the DSN file; the password is never printed or put in an argument list.** DSNs go to `etc/secrets/<component>/` (`pg.dsn`, `pg-test.dsn`; `db.env`, `release.env`, `test.env` for the Hub; `pg_run.dsn` in `desk/`, `pg_intake.dsn` as `DESK_PG_DSN_INTAKE=...` in `desk-intake/`), mode 600, user-owned, an existing file kept. `pg_owner.dsn` of the Desk is never written.
6. Checkouts from the manifest into `/opt/FinnDaemon-<version>/lib/<Component>`; an existing checkout is only checked, a clean one on another branch is switched with `git checkout`, a dirty one is refused.
7. Components in this order: EventHub (8704) and its publish tokens for the two feeders; DataFeeder (8703); NewsFeeder (8701); Screener (8705) and its two read tokens; Registrar-Hub (8707: `registrar --plane hub migrate`, `doctor`); Predictor (8708); Desk (8706, venv only); Proxy (only with `--include proxy`); the **private EventHub** (instance `local`, `127.0.0.1:8714`, home `~/FinnDaemon/var/eventhub-local`); Analysts with the Operator tools `finn` and the Analysts' tokens from the private hub (read; waker read,ack; manual publish); the personal Registrar (code and home only). Links `~/FinnDaemon/bin/{analysts,finn,registrar}`.
8. Agents: the daemon plists (labels `finndaemon.<component>`) generated by `launchd.py` into `share/launchd-user`. Daemon plists are **not** linked into `~/Library/LaunchAgents` and are not loaded: nothing starts at login.
9. Your next steps (below).

Add to your PATH yourself (nothing edits your shell files): `export PATH="/opt/FinnDaemon/bin:$HOME/FinnDaemon/bin:$PATH"`.

## 3. Start, verify, stop

```
finndaemon start          # order: postgres, events, events-local, data, news, screener, registrar-hub, predictor, desk, proxy
finndaemon status
finndaemon check
finndaemon logs events -n 50
finndaemon stop           # reverse order; each process is verified gone; PostgreSQL is stopped only if finndaemon started it
```
- `start` leaves a PostgreSQL that is already running alone, refuses a daemon whose port is held by another process, waits up to 30 s (`FINNDAEMON_WAIT_S`) for `/v1/health` to say `ready`, and stops at the first failure (the services after it depend on it).
- A component whose program or home is not installed prints "not installed" (the Proxy by default).
- Health URLs (public): `http://127.0.0.1:8704/v1/health` EventHub, `8714` private EventHub, `8703` DataFeeder, `8701` NewsFeeder, `8705` Screener, `8707` Registrar-Hub, `8708` Predictor, `8706` Desk intake. The Proxy's port is your own configuration.
- `check` = PASS/WARN/FAIL rows: PostgreSQL, each daemon healthy, each listener loopback-only, the layout and modes of both prefixes (`deploy/layout.sh`).
- Pid files: `/opt/FinnDaemon/var/run/<service>.pid`; logs: `/opt/FinnDaemon/var/log/<service>.log`.

Smoke test (token-less requests only; read-only):
```
deploy/smoke_macos.sh --prefix /opt/FinnDaemon
```
Per daemon it must print `PASS` for: health ready; a documented read route without a token answers 401 (`/v1/events`, `/v1/symbols`, `/v1/counts`, `/v1/ideas`, `/v1/theses`, `/v1/scores`; the Desk: `POST /v1/submissions`); PUT/PATCH/DELETE (and POST on the read-only Hub and Predictor) never answer 2xx; the listener is bound to `127.0.0.1`/`::1` only. An installed daemon that is down is FAIL; a component not installed is SKIP.

## 4. Your steps and your numbers (this installer sets none of them)

Tokens (always with `--ttl N`, your N, and a file you name; the value goes to the file only):
```
registrar --plane hub token create NAME --ttl N --file PATH        # REGISTRAR_HOME=/opt/FinnDaemon/var/registrar-hub; e.g. the Predictor's hub.token
predictor token create NAME --ttl N --file PATH
finn user add NAME --ttl N                                         # the eight tokens of a user (owner role, Server shell)
```
Settings that stay yours (unset means the component refuses and names the key; never invent a value):
- EventHub: the event kinds (`thesis_published`, `thesis_updated`, the Screener's `eod_closed idea_published idea_graded price_drop`, `submission_result`, `job_failed` on the private hub) and the publish tokens for Screener and Registrar-Hub; watch and ticker lists.
- DataFeeder / NewsFeeder: symbols, providers, allowed domains, sources, contact.
- Screener: profile (hash), run/grade/drop calendars, settings.
- Registrar-Hub: `max_filing_lag_sessions`, `calendar_symbol`, `min_sample_size`, `confidence_level`, `bootstrap_seed`, `bootstrap_resamples`, the gate criteria `gate_*`.
- Predictor: `min_sample_size`, `hub.url`, `hub.token_file`, `screener.url`, `screener.token_file`, `evaluation.train_months|test_months|step_months`, `holdout.start|end`, `http.timeout_s`, rate limit and lockout (`predictor config set|unset|show`).
- Desk: `analyst_host`, `counsel_host`, `host.<role>.endpoint|command|workdir|time_limit_seconds|credential_file|credential_env|model`, `feeder_url.<DataFeeder|NewsFeeder|Screener|Registrar-Hub>`, `price_in_per_mtok.<vendor>`, `price_out_per_mtok.<vendor>`, budget pools, quotas, caps; the model credential file (mode 600 under `etc/secrets/desk/`), never written by a script.
- Analysts: the launchers' model names, budget, timeout, the waker's limits, rules and launcher; the daily schedule.
- Proxy (if installed): `proxy.toml`, certificate, allowed networks.

## 5. Jobs (only for calendars you give; no defaults)

Names: `screener-run screener-grade screener-drop predictor-train predictor-score hub-ingest hub-track desk-run backup`. Calendar shapes launchd can honour exactly: `*-*-* HH:MM` or `Mon..Fri *-*-* HH:MM` (or one weekday). Anything else is refused before anything is installed.
```
./setup.sh --mode C --backup-dir ~/FinnBackups --calendar 'screener-run=Mon..Fri *-*-* HH:MM' --calendar 'backup=*-*-* HH:MM'
```
(HH:MM is yours.) Each job becomes `StartCalendarInterval` agent `finndaemon.<job>` linked into `~/Library/LaunchAgents` and loaded with `launchctl bootstrap gui/<uid>`; it runs the project's own command (for example `screener --home .../var/screener run`). A Mac that is asleep at the scheduled time: what launchd does then (it normally runs one missed interval on wake) was not tested here; the jobs are idempotent by design.

## 6. Back up and roll back

Back up (outside the prefix, the command is yours to schedule):
```
/opt/FinnDaemon/share/libexec/backup.sh --backup-dir ~/FinnBackups --home /opt/FinnDaemon/var
```
Roll back this install (nothing of the old live install is touched, so the old one keeps running where it is):
1. `finndaemon stop`
2. Jobs: `launchctl bootout gui/$(id -u)/finndaemon.<job>` and `rm ~/Library/LaunchAgents/finndaemon.<job>.plist`, for each job you scheduled.
3. Take a backup (above), then remove what you no longer want: `rm -rf ~/FinnDaemon /opt/FinnDaemon-2.1` and `sudo rm /opt/FinnDaemon` (the symlink is the only root-owned item left). Databases: `dropdb` each database listed in section 2 step 5 (and the `_test` ones) and `DROP ROLE` its roles, as your PostgreSQL superuser.
4. A new version later: install the new prefix beside the old (`./setup.sh --mode C`, it does not flip the symlink), then `./setup.sh upgrade --mode C` (stop, copy `etc` and `var`, flip, start) and `./setup.sh rollback --mode C` to flip back (schema changes are additive and are not undone). On macOS those two commands print the supervisor commands for stop and start; they were built for Linux first and not exercised on macOS mode C.

Old homes (`~/.finn ~/.analysts ~/.registrar ~/.eventhub-local ~/.findaemon`) are never moved or deleted by this installer; the preflight prints the plan (backup, copy, verify, or keep in place with `ANALYSTS_HOME` and friends). Stop the old daemons before you copy their databases.

## 7. Known not to work yet (read before you trust a green check)

- **Desk: `no_source` until the feeder token files exist.** The Desk's run job needs read tokens for DataFeeder and NewsFeeder (IF-S30) in `etc/secrets/desk/`; the installer does not make them (it would put them in the run job's reach without your decision). Make them with each feeder's own CLI, `--file /opt/FinnDaemon/etc/secrets/desk/datafeeder.token` (and `newsfeeder.token`), then re-run.
- **The Desk has no host configured**: its `analyst_host` / `counsel_host` are unset, so a run refuses and names the key. Its database role script exists; the Desk's own migration/DDL step is the Desk's, run by you as the owner role (`pg_owner.dsn` is never written here).
- **Personal Registrar has no database.** Its five role names equal the Registrar-Hub's, and one PostgreSQL role is never shared between a Server and a Workstation database; the Hub already owns those names in this cluster. Open question to the owner (a second cluster, or another scheme).
- **Workstation Scheduler (W11) is not built** (design.md 5.2). **Workstation containers (5.1) are not built**; mode C runs natively, which the blueprint calls a development convenience.
- **Predictor settings are yours and unset**: `predictor config set|unset|show` exists on the `build-predictor` branch, but the installer sets no key, so `train` and `score` refuse and name the first missing key until you set them. The Predictor's `train` and `score` jobs have no schedule (yours, section 5).
- **EventHub kinds and tokens first**: the Hub relay and the Screener cannot publish until the kinds are registered and the publish tokens exist (section 4).
- **TimescaleDB is not installed** on this Mac; DataFeeder uses plain PostgreSQL tables.
- **Nothing here has run on a real Mac**: sudo, `brew`, `launchctl bootstrap gui/<uid>`, Homebrew's `pg_ctl`, the launchd calendar behaviour, and each component's real `install.sh`/`setup.sh` on the v2.1 branches are exercised only by stubs. Run the dry run, then the install, one stage at a time, and report what differs.
- The old live daemons on 8701 / 8703 / 8704 (if running) block the new ones on the same ports; moving the live install onto the new one is your decision (migration plan in section 0).
