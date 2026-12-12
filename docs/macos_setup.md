# macOS setup runbook: mode C on this Mac (Server and Workstation on one machine)

Status: **prepared and tested offline against stubs only (tests/test_macos.sh). It has never run on a real Mac.** Read every command before you run it. Nothing here runs without you; `--yes` never approves `sudo` or `brew`.
Design: `design.md` 4.10 and 4.14 (v2.1). This runbook is for the owner; the tools it names are in `InfraSetup/deploy/`.

What mode C gives you: the Server part in `/opt/FinnDaemon-<version>` (one `sudo` step creates it and gives it to you; `/opt/FinnDaemon` is a symlink to the active one), the Workstation part in `$HOME/FinnDaemon`, one code checkout under the Server prefix, PostgreSQL = Homebrew `postgresql@N` as it is, and the `finndaemon` supervisor (user-level launchd agents, started on demand, never at login). Everything of ours is inside the two prefixes. Outside them, only: PostgreSQL, the `/opt/FinnDaemon` symlink, `~/Library/LaunchAgents` links of the jobs you schedule, and your `--backup-dir`.

At a terminal (not with `--yes`, piped input or a server install) the installer asks once for the EODHD API key (hidden, Enter skips) and writes `eodhd.token` (mode 600) for DataFeeder and NewsFeeder; an existing file is kept and no provider is enabled. It also reports whether `claude` is logged in; `agy` has no status command, so it only reminds you.

## 0. Before anything

1. Pick a backup folder outside both prefixes (no default). Example: `~/FinnBackups`. It must not lie inside `/opt/FinnDaemon-2.1`, `/opt/FinnDaemon` or `~/FinnDaemon` (symlinks and case are resolved; setup refuses it).
2. Read the preflight, read-only (prints PASS/WARN/FAIL, your existing live installs and the old-home migration plan; changes nothing):
   ```
   cd ~/FinnancialDaemon/InfraSetup
   bin/finndaemon doctor --mode C --backup-dir ~/FinnBackups
   ```
   Prints one row each for: os, python3.12, brew, git, postgresql, pg-reachable, every port (8701 8703 8704 8705 8706 8707 8708 8714 and the live 8801 8803 8804 8805), disk (reported only), sudo (presence only, never run), `/opt`, the prefixes; then `FOUND` lines for `~/.finn ~/.analysts ~/.registrar ~/.eventhub-local ~/.findaemon ~/.trading`, a crontab `daily_after_close` entry, loaded launchd jobs and LaunchAgents with "finn" in their name; then the migration plan (backup, copy, verify, or keep in place with the `*_HOME` variable).
   - **Token lifetime (required, no default).** `--token-ttl D` (whole days written `Nd`, `1d` to `90d`, e.g. `30d`) is passed as `--ttl D` to every `tokens create` the install runs; without it the install is refused, a bad value is refused naming the flag.
   - **Disk minimum (yours, no default).** `--min-disk-gb N` (a positive whole number of GB, on `finndaemon doctor` and on `setup.sh`) adds two rows, `min-disk-prefix` and `min-disk-postgres` (the PostgreSQL data disk): WARN when fewer than N GB are free, PASS otherwise, never FAIL. Without the flag nothing is judged. `0`, a negative or a non-integer N is refused naming the flag.
   - FAIL rows stop a real run. A `WARN port-87xx in use by ...` means a live daemon holds the port: **a new daemon cannot start there until you stop the old one yourself** (the supervisor refuses and names the holder; nothing is stopped for you).
   - Python 3.12 missing: `brew install python@3.12` is your step.

## 1. Look at the plan (dry run; runs nothing)

```
./setup.sh --mode C --dry-run --backup-dir ~/FinnBackups --token-ttl 30d
```
It prints, in order: the plan, the preflight, the **stack manifest**, the sudo step, the layout, PostgreSQL, the checkouts (`git clone --branch ...`), the roles, every component's own `install.sh`/`setup.sh` call, the agents, and your next steps. Nothing is cloned, created or loaded. Check the manifest table: component, repository, branch.

The manifest is `share/stack.manifest` (editable; one line `COMPONENT URL BRANCH`). Default branch: `main` for every component (Proxy is mode A only, never cloned here; Analysts carries the `finn` Operator tools). Another file: `--manifest PATH`.

## 2. Install (the real run)

PostgreSQL first, if `postgresql@N` is not installed (Homebrew; the installed one is always used, `--pg-version N` picks among installed ones and `--pg-port N` names the port of that one cluster; no second cluster is ever made):
```
brew install postgresql@17          # your step; or let setup run exactly this with --approve-brew
```
Then, with the sudo step approved after reading it in the dry run (two commands: `sudo install -d -o <you> -g <your group> /opt/FinnDaemon-2.1` and `sudo ln -sfn /opt/FinnDaemon-2.1 /opt/FinnDaemon`):
```
./setup.sh --mode C --backup-dir ~/FinnBackups --token-ttl 30d --approve-sudo
```
The Proxy is mode A (Server) only: `--include proxy` is refused here. Add `--calendar NAME=EXPR` only for jobs you want scheduled (section 5). It asks "Proceed?" unless `--yes`.

What it does, and prints, in order:
1. Preflight again; FAIL rows stop it.
2. The manifest table.
3. The sudo step (or "no sudo needed"), then everything below as you.
4. Layout of both prefixes (`bin lib share etc var`, `var/run`, `var/log`, `etc/secrets/<component>/` mode 700, files 600, `var/<c>/secrets` is a link into `etc/secrets/<c>`).
5. PostgreSQL: detect (never installs without `--approve-brew`), start on demand with `pg_ctl` (no `brew services`), then for each component the project's own `scripts/create_pg_role.sql` run as the Homebrew superuser (you): databases and roles `datafeeder newsfeeder screener predictor`, `registrar_hub` (five roles), `desk` (three roles; `desk_create_pg_roles.sql`), each with a `_test` database; and the **personal database** `registrar_personal` of the personal Registrar (Workstation), in the same cluster, with its own five roles `registrar_personal_owner`, `registrar_personal_app`, `registrar_personal_ro`, `registrar_personal_release`, `registrar_personal_predictor` (the Registrar's role script with `-v dbname=registrar_personal -v role_prefix=registrar_personal`; roles are cluster-wide and the Hub already owns the plain names; no `_test` database). **psql asks each password at its hidden prompt, and asks again once to write the DSN file; the password is never printed or put in an argument list.** **With `--generate-passwords` (opt-in) nothing is asked: each role gets a random 32-character password made by `deploy/pwgen.py`, set as a SCRAM verifier through psql's stdin (the server never sees the clear text) and written only to the same mode-600 DSN files; `desk_owner` (yours) gets no password.** DSNs go to `etc/secrets/<component>/` (`pg.dsn`, `pg-test.dsn`; `db.env`, `release.env`, `test.env` for the Hub; `pg_run.dsn` in `desk/`, `pg_intake.dsn` as `DESK_PG_DSN_INTAKE=...` in `desk-intake/`), mode 600, user-owned, an existing file kept. The personal database's DSNs go to `~/FinnDaemon/etc/secrets/registrar/` (read as `~/FinnDaemon/var/registrar/secrets/`): `db.env` with `REGISTRAR_OWNER_DSN`, `REGISTRAR_DSN`, `REGISTRAR_RO_DSN`, `REGISTRAR_PREDICTOR_DSN`, and `release.env` with `REGISTRAR_RELEASE_DSN` only, mode 600, written by `mkdsn.py` and never overwritten. `registrar --role-prefix registrar_personal_ migrate` then `registrar --role-prefix registrar_personal_ doctor` are run on it in the personal Registrar step (the Registrar is role-name aware; the owner DSN comes from `db.env`). On a real two-machine install the personal database stays in the Workstation's own database service, unchanged. `pg_owner.dsn` of the Desk is never written.
   **The install ends with a how-to-run guide** (`deploy/postinstall_help.sh`, text only): start (Server, Workstation, one service, PostgreSQL on demand), status and check, logs, stop and restart, backup and uninstall, with the real paths of this install and only the lines of your mode. The Screener shows WARN "no active profile yet" until you activate a profile: it is up.

**Re-runs skip what is done.** Step 8 records every finished component (EventHub, DataFeeder, NewsFeeder, Screener, Registrar-Hub, Predictor, Desk on the Server side; the private EventHub, Analysts and the personal Registrar on the Workstation side) in `install.steps` of its prefix, with a fingerprint of the command line (without `--dry-run`, `--yes`, `--approve-*`). The same command run again skips a component when its program still runs (`--help`) and the token files it made are still there, and says whether its daemon is running (this installer never starts one). A different option runs every step again (they keep what exists). To redo one step, remove its line from `install.steps`.
6. Checkouts from the manifest into `/opt/FinnDaemon-<version>/lib/<Component>`; an existing checkout is only checked, a clean one on another branch is switched with `git checkout`, a dirty one is refused.
7. Components in this order: EventHub (8704) and its publish tokens for the two feeders; DataFeeder (8703); NewsFeeder (8701); Screener (8705) and its two read tokens; Registrar-Hub (8707: `registrar --plane hub migrate`, `doctor`); Predictor (8708); Desk (8706, venv only); the **private EventHub** (instance `local`, `127.0.0.1:8714`, home `~/FinnDaemon/var/eventhub-local`); Analysts with the Operator tools `finn` and the Analysts' tokens from the private hub (read; waker read,ack; manual publish); the personal Registrar (code and home; its database came with step 5). Links `~/FinnDaemon/bin/{analysts,finn,registrar}`.
8. Agents: the daemon plists (labels `finndaemon.<component>`) generated by `launchd.py` into `share/launchd-user`. Daemon plists are **not** linked into `~/Library/LaunchAgents` and are not loaded: nothing starts at login.
9. Your next steps (below).

Add to your PATH yourself (nothing edits your shell files): `export PATH="/opt/FinnDaemon/bin:$HOME/FinnDaemon/bin:$PATH"`.

## 3. Start, verify, stop

Two clearly named scripts sit over `finndaemon` (which is unchanged): `/opt/FinnDaemon/bin/finndaemon-server` and `~/FinnDaemon/bin/finndaemon-workstation`. Each takes `start|stop|status [SERVICE...]`, `check` and `logs [SERVICE] [-n N]`, and **its first output line is `SERVER` or `WORKSTATION`**. The Server set is PostgreSQL (on demand), EventHub 8704, DataFeeder, NewsFeeder, Screener, Registrar-Hub, Predictor, and Desk. The Workstation set is the private EventHub 8714, the personal database (the PostgreSQL service) and, where they exist as `finndaemon` services, the Waker and the Operator Tools; any that `finndaemon` does not know is reported by name and skipped (here: the Waker and the Operator Tools, which are not supervisor services). A plain `finndaemon-workstation stop` leaves PostgreSQL running (it also serves the Server components on this one-machine install) and says so; `finndaemon-workstation stop postgres` stops it when you name it. Mode A installs only the server script, mode B only the workstation script, mode C both.
```
finndaemon-server start      # or finndaemon-workstation start; the plain command below does both sets
finndaemon start          # order: postgres, events, events-local, data, news, screener, registrar-hub, predictor, desk, proxy
finndaemon status
finndaemon check
finndaemon logs events -n 50
finndaemon stop           # reverse order; each process is verified gone; PostgreSQL is stopped only if finndaemon started it
```
- `start` leaves a PostgreSQL that is already running alone, refuses a daemon whose port is held by another process, waits up to 30 s (`FINNDAEMON_WAIT_S`) for `/v1/health` to say `ready`, and stops at the first failure (the services after it depend on it). On a timeout it prints the last log lines of that service and the exact command to wait longer, for example `FINNDAEMON_WAIT_S=60 /opt/FinnDaemon/bin/finndaemon start events`.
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

**The Desk's four feeder read tokens** (each with the feeder's own CLI, and with the REAL prefix path `/opt/FinnDaemon-<VERSION>/...` (for example `/opt/FinnDaemon-2.1`): the services refuse a `--file` that has a symlink in any ancestor or a `..`, and `/opt/FinnDaemon` is a symlink to the versioned folder; likewise the Desk settings below want that stable real path; on macOS `/tmp` and `/var` are symlinks too, so any other path you use must start with `/private/...`; N is yours, there is no default; the file is the one the Desk setting below names, mode 600):
```
datafeeder --home /opt/FinnDaemon-<VERSION>/var/datafeeder tokens create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/datafeeder.token
newsfeeder --home /opt/FinnDaemon-<VERSION>/var/newsfeeder tokens create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/newsfeeder.token
screener --home /opt/FinnDaemon-<VERSION>/var/screener tokens create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/screener.token
REGISTRAR_HOME=/opt/FinnDaemon-<VERSION>/var/registrar-hub registrar --plane hub token create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/registrar-hub.token
```
Then tell the Desk where each file is (a path, never the token; PATH is the file made above, written with the real `/opt/FinnDaemon-<VERSION>/etc/secrets/desk/...` path; an unset or unreadable file makes the run refuse and name the key):
```
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.DataFeeder PATH
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.NewsFeeder PATH
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.Screener PATH
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.Registrar-Hub PATH
```
Other tokens:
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
- In mode C on macOS, at a terminal, the installer also asks how the Desk's Analyst and Counsel run (Enter skips a role): **A** API, with each key typed hidden into `etc/secrets/desk/<role>.token` (mode 600), or **B** an agent program found on the machine (`claude`, `agy`, `opencode`, `hermes`) with your command line. It stores the answers with `desk settings set`, requires two different vendors, defaults nothing but the empty working directory, and calls no model. `codex` and `muse` are not supported by the Desk. Ask again later with `deploy/deskhosts.sh` (the installer prints the command). WSL and server installs do not ask yet.
- The two Desk model keys (`analyst.token`, `counsel.token`) are in no backup, the uninstaller's included: after a restore or reinstall you type them again.
- Desk: `analyst_host`, `counsel_host`, `host.<role>.endpoint|command|workdir|time_limit_seconds|credential_file|credential_env|model`, `feeder_url.<DataFeeder|NewsFeeder|Screener|Registrar-Hub>`, `feeder_token_file.<DataFeeder|NewsFeeder|Screener|Registrar-Hub>` (see above), `price_in_per_mtok.<vendor>`, `price_out_per_mtok.<vendor>`, budget pools, quotas, caps; the model credential file (mode 600 under `etc/secrets/desk/`), never written by a script.
- Analysts: the launchers' model names, budget, timeout, the waker's limits, rules and launcher; the daily schedule.
- Proxy (if installed): `proxy.toml`, certificate, allowed networks.

## 5. Jobs (only for calendars you give; no defaults)

Names: `screener-run screener-grade screener-drop predictor-train predictor-score hub-ingest hub-track desk-run backup`, and the Workstation's `personal-label` (runs `registrar label` on the personal Registrar), `personal-track` (the v1.4 `registrar track` on the personal database; the Registrar-Hub's shadow tracking is a separate Server job, `hub-track`, not this one) and `submissions-poll` (`finn submissions poll`, with `FINN_AGENT_ROLE=scheduler`; it reads `FINN_HOME` only if that variable is set when you run setup, else `~/.finn`). On Linux and WSL2 the same three names are accepted by `--calendar NAME=EXPR` in modes B and C and become `systemd --user` timers instead of launchd agents (the Server jobs there keep their own `--*-calendar` flags; `--predictor-train-calendar` and `--predictor-score-calendar` exist for Linux mode A and need `--include predictor`). Calendar shapes launchd can honour exactly: `*-*-* HH:MM` or `Mon..Fri *-*-* HH:MM` (or one weekday). Anything else is refused before anything is installed.
```
./setup.sh --mode C --backup-dir ~/FinnBackups --token-ttl 30d --calendar 'screener-run=Mon..Fri *-*-* HH:MM' --calendar 'backup=*-*-* HH:MM'
```
(HH:MM is yours.) Each job becomes `StartCalendarInterval` agent `finndaemon.<job>` linked into `~/Library/LaunchAgents` and loaded with `launchctl bootstrap gui/<uid>`; it runs the project's own command (for example `screener --home .../var/screener run`). A Mac that is asleep at the scheduled time: what launchd does then (it normally runs one missed interval on wake) was not tested here; the jobs are idempotent by design.

## 6. Back up and roll back

Back up (outside the prefix, the command is yours to schedule):
```
/opt/FinnDaemon/share/libexec/backup.sh --backup-dir ~/FinnBackups --home /opt/FinnDaemon/var
```
Roll back this install (nothing of the old live install is touched, so the old one keeps running where it is):
1. `finndaemon stop`
2. Jobs: the uninstaller (next step) boots out and removes the job agents it linked; to remove one job by hand: `launchctl bootout gui/$(id -u)/finndaemon.<job>` and `rm ~/Library/LaunchAgents/finndaemon.<job>.plist`.
3. Remove it with the uninstaller (run it from your InfraSetup clone; it is not installed into a prefix because it deletes the prefixes). It does a **dry run by default**: it prints every step as a `+` line and runs nothing.
   ```
   bin/finndaemon-uninstall --backup-dir ~/FinnBackups              # dry run: read every line
   bin/finndaemon-uninstall --backup-dir ~/FinnBackups --execute    # asks "Proceed?" (--yes does not ask)
   ```
   Order: preflight (what exists), then the **backup first** (tar of `etc/` and `var/` of both prefixes with secrets modes kept, the sqlite files and the DSN-wired databases through `backup.sh`, a `pg_dump` of each database the install created, the receipt and the list of what will be removed; any failure aborts before anything is stopped), then it stops only what is ours (`finndaemon stop` for each pid file of ours that is alive and whose process really belongs to this install (its command line or its launchd job names the prefix; a reused pid number is left alone; `postgres.pid` is never read as ours); a listener on 8701/8703/8704/8705-8708/8714 whose pid is not in our pid files is reported `NOT OURS` and left alone; never killed by port or name), then it removes both prefixes, the `finndaemon.*` LaunchAgents links this install made and the `/opt/FinnDaemon` symlink. A pid file counts as ours only when the process command line names the prefix, or its launchd job names the prefix AND reports that same pid. Our `finndaemon.*` LaunchAgents link is also booted out only when the loaded job names this prefix (otherwise NOT OURS, the job stays loaded and only the link goes). A `finndaemon.*` job that is loaded but has no pid of ours is booted out only when its launchd definition names this prefix (or the `/opt/FinnDaemon` link when that link is ours); the dry run shows those candidates. The Workstation prefix stays when `/opt/FinnDaemon` points at another version, or another Server version is installed beside this one, unless you name it with `--workstation-home`. `/opt` is root-owned: the two root steps (`sudo rm -- /opt/FinnDaemon`, `sudo rmdir -- /opt/FinnDaemon-2.1`) are printed and run only with `--approve-sudo`. It refuses a folder that is not what the installer made (`share/VERSION`, `layout.sh check`), anything overlapping `~/.findaemon ~/.finn ~/.analysts ~/.registrar ~/.eventhub-local ~/.trading`, a symlinked prefix, and a `--backup-dir` inside either prefix. An existing `--backup-dir` of yours keeps its mode (only a folder created by the run is set to 700; the snapshot inside is 700), and a snapshot folder that already exists is never overwritten. A second run reports what is already gone; exit 0 only when everything requested is gone and verified.
   PostgreSQL: **nothing is dropped by default.** `setup` records, in `<prefix>/etc/install.receipt` (mode 600), every database and role as `created` only when it was proven absent before the DBA script ran and present after it, and as `pre-existing` when it was already in the cluster (a script that failed or made nothing records nothing for that name; the receipt is written atomically through a private temp file next to it (its clean-up runs on exit, INT and TERM in front of any trap you already have (also an empty EXIT trap), keeps that trap's exit status for EXIT, INT and TERM, and leaves an ignored signal ignored; a name that any line, even a malformed or padded one, calls `pre-existing` is never recorded `created`, and a name with both lines is repaired to `pre-existing` only), a symlinked receipt or `etc/` is refused, and its single `pgport NUMBER` line must match `--port` on a re-run; the lookup is the last step before the psql that may create a name, and the residual window is only psql's start-up). `--drop-databases` drops only the names recorded `created` and only from a receipt it can trust: the receipt must be a regular, readable file (not a symlink; a receipt found through a symlinked `<prefix>/etc` is refused, while a regular `--receipt FILE` elsewhere is judged by itself; an unreadable one is reported as unreadable), carry the `# receipt-format 2:` marker line and hold exactly one `pgport NUMBER` line, and a `PGPORT` in your environment must not name another port; the backup keeps a trusted receipt as `install.receipt` and prints the `--drop-databases --receipt <backup>/install.receipt` hint; any other regular receipt is kept only as `install.receipt.UNTRUSTED`, every line prefixed `# UNTRUSTED copy: ` so even a renamed copy can never validate (a symlinked receipt, one under a symlinked `<prefix>/etc`, or an unreadable one is not copied at all and the note says so; a `--receipt` whose name ends in `.UNTRUSTED` is refused, exit 2), no hint is printed and none of its names or its port is used or shown; otherwise it refuses up front (exit 2), drops and dumps nothing and prints the reason and the by-hand route (a receipt of the first build is never trusted: its `created` lines were written before the script ran). The dump and the drop use the receipt's port, never a guess of 5432. A recorded `created` name that a later `setup` run finds absent is rewritten `pre-existing`, and `pre-existing` is never turned into `created`. The Server prefix named by `/opt/FinnDaemon` outside `/opt/FinnDaemon-<version>` also counts as another live Server (drop skipped). `--prefix` and `--workstation-home` with a `.` or `..` component are refused. (databases first, then roles; a `pre-existing` name is never dropped; nothing is dropped, and the run exits 1, while another Server version or a kept Workstation prefix still uses the cluster; the receipt-created databases are dumped first even when only `--receipt` is left; no receipt, no drop; after the prefix is gone use `--receipt <backup>/uninstall-<stamp>/install.receipt`). A receipt exists only for installs made after this feature: for an older install the databases and roles are removed by hand (`dropdb`, `DROP ROLE`, as your PostgreSQL superuser, only the ones you know the install made). Homebrew and `postgresql@N` themselves are never touched; the script prints the `brew uninstall` commands for you to decide.
4. A new version later: install the new prefix beside the old (`./setup.sh --mode C`, it does not flip the symlink), then `./setup.sh upgrade --mode C` (stop, copy `etc` and `var`, flip, start) and `./setup.sh rollback --mode C` to flip back (schema changes are additive and are not undone). On macOS those two commands print the supervisor commands for stop and start; they were built for Linux first and not exercised on macOS mode C.

Old homes (`~/.finn ~/.analysts ~/.registrar ~/.eventhub-local ~/.findaemon`) are never moved or deleted by this installer; the preflight prints the plan (backup, copy, verify, or keep in place with `ANALYSTS_HOME` and friends). Stop the old daemons before you copy their databases.

## 7. Known not to work yet (read before you trust a green check)

- **Desk: `no_source` until the feeder token files exist and the four `feeder_token_file.*` settings name them.** The installer makes neither (it would put them in the run job's reach without your decision). Make the four tokens and set the four lines of section 4 (real `/opt/FinnDaemon-<VERSION>` paths, never the symlink).
- **The Desk has no host configured**: its `analyst_host` / `counsel_host` are unset, so a run refuses and names the key. Its database role script exists; the Desk's own migration/DDL step is the Desk's, run by you as the owner role (`pg_owner.dsn` is never written here).
- **Personal Registrar database is migrated, not verified live.** `registrar --role-prefix registrar_personal_ migrate` and `doctor` run after the roles and DSNs exist; tested with stubs only, never against a real PostgreSQL.
- **Workstation Scheduler (W11) is not built** (design.md 5.2); until it is, the three Workstation job names of section 5 give you OS timers. **Workstation containers (5.1) are not built**; mode C runs natively, which the blueprint calls a development convenience.
- **Predictor settings are yours and unset**: `predictor config set|unset|show` exists on the Predictor `main` branch, but the installer sets no key, so `train` and `score` refuse and name the first missing key until you set them. The Predictor's `train` and `score` jobs have no schedule (yours, section 5).
- **EventHub kinds and tokens first**: the Hub relay and the Screener cannot publish until the kinds are registered and the publish tokens exist (section 4).
- **TimescaleDB is not installed** on this Mac; DataFeeder uses plain PostgreSQL tables.
- **Nothing here has run on a real Mac**: sudo, `brew`, `launchctl bootstrap gui/<uid>`, Homebrew's `pg_ctl`, the launchd calendar behaviour, and each component's real `install.sh`/`setup.sh` on the v2.1 branches are exercised only by stubs. Run the dry run, then the install, one stage at a time, and report what differs.
- The old live daemons on 8701 / 8703 / 8704 (if running) block the new ones on the same ports; moving the live install onto the new one is your decision (migration plan in section 0).
