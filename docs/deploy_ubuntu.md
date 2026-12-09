# Deploying FinnancialDaemon on an Ubuntu server

A runbook for **Ubuntu 22.04 or 24.04 LTS** with systemd system units, a dedicated non-login account, a local PostgreSQL + TimescaleDB,
nightly local backups and an optional off-box copy. An agent doing this for you should follow `docs/AGENT_PLAYBOOK.md` (stages and gates);
this page is the reference for what the installer does and how to operate the result.
Nothing here places orders: the system predicts and analyses, real orders stay manual. A design for splitting the agents from the
services by Unix identity is in `docs/role_separation.md` (not approved, not implemented: everything below runs as ONE service account).

**Verified vs not.** The installer, the units, the backup, restore (SQLite), token-expiry check and verify scripts are tested offline
with stubs on macOS (`tests/test_deploy.sh`). Nothing was run on Linux, with a real `sudo`, apt, systemd or PostgreSQL yet: the first
real run is the test. `docs/linux_smoke.md` is the list of commands that close that gap.

## 1. What you get

| Thing | Where |
|---|---|
| service account (no login shell) | `finndaemon` (`--service-user`) |
| code (clones, one `.venv` each; owned by the installing user, read-only to the services) | `/opt/FinnDaemon/lib/{DataFeeder,NewsFeeder,EventHub,Analysts,Registrar,agentic_trading}` |
| data homes, tokens, DSN files (owner `finndaemon`, homes 750, `secrets/` 700, files 600) | `/opt/FinnDaemon/var/{datafeeder,newsfeeder,eventhub,analysts,registrar,trading}` |
| helper scripts the units call (root-owned) | `/opt/FinnDaemon/share/libexec/` |
| units | `/etc/systemd/system/finndaemon-{eventhub,datafeeder,newsfeeder,waker}.service`, `finndaemon.target`, `finndaemon-backup.{service,timer}`, optional `finndaemon-scan.*`, `finndaemon-tokencheck.*` |
| off-box command (yours; the installer makes the folder, never the file unless you pass `--offbox-cmd`) | `/opt/FinnDaemon/etc/secrets/backup/offbox.cmd` (folder `etc/secrets/backup` 700, `finndaemon:finndaemon`; file 600); it is the default of `FINNDAEMON_OFFBOX_CMD_FILE` |
| PostgreSQL 16 (PGDG), TimescaleDB, one least-privilege role per feeder, five for the Registrar | roles `datafeeder`, `newsfeeder`, `registrar_owner`, `registrar_app`, `registrar_ro`, `predictor_app`, `registrar_release`; databases `datafeeder`, `newsfeeder`, `registrar` plus a `_test` sibling of each |

Ports (all loopback): NewsFeeder 8701, DataFeeder 8703, EventHub 8704, PostgreSQL 5432.
Registrar: no port and no unit (a cron-driven CLI, PostgreSQL only; section 13). agentic_trading is installed by the profile but has no unit and the
engine is not started (no new wiring to it; its home is `/opt/FinnDaemon/var/trading`).

## 2. Before you start

- A normal user with `sudo` (not root). The installer runs as that user and asks before every `sudo`.
- Access to the repositories (private ones: `gh auth login` or an SSH key for that user).
- Decisions only you can make (the installer has no default for them): the **backup directory** (outside `/home`, ideally another disk), whether
  there is an **off-box command**, the **scan time** (or none), the **token warning window** in days (or none), and, for OpenCode, your **model endpoint,
  key file and model names**. Passwords for the two database roles are typed by you at psql's hidden prompt.
- Python 3.12: in the Ubuntu 24.04 archive. On **22.04** it is not: the installer explains the **deadsnakes PPA** (community-run, installs as root), asks, and
  refuses to add it under `--yes` unless you also pass `--allow-deadsnakes`. Alternative: build Python 3.12 yourself, or use 24.04.
- `ufw` (or whatever firewall): the services listen on 127.0.0.1 only, so **nothing needs opening**. If you enable ufw, keep SSH allowed first:
  `sudo ufw allow OpenSSH && sudo ufw enable`. Do not open 8701/8703/8704/5432. PostgreSQL is set to `listen_addresses = 'localhost'` by the installer.
- Remote access to a port (say to browse the health endpoint or an MCP server from your laptop): an SSH tunnel, never an open port:
  `ssh -N -L 8704:127.0.0.1:8704 you@server` then `curl http://127.0.0.1:8704/v1/health` locally.
- `InfraSetup` itself: clone it somewhere the service account can read (for example `/opt/FinnDaemon/lib/InfraSetup`), not in a 750 home directory: the
  OpenCode generator runs as the service account.

## 3. Install

```
git clone <InfraSetup URL> /opt/FinnDaemon/lib/InfraSetup && cd /opt/FinnDaemon/lib/InfraSetup     # as your user; sudo mkdir/chown first if /opt/FinnDaemon/lib is root's
./setup.sh --profile server --backup-dir /srv/finndaemon-backup --token-ttl 30d --dry-run  [--offbox-cmd '...'] [--scan-calendar '*-*-* 21:30:00'] [--token-check-days 10] \
           [--oc endpoint-url https://HOST/v1 --oc key-file /path/key --oc model-operator NAME]
```

Read the whole list with the person: every `sudo` and `apt` line, the PGDG and Timescale repositories (keys pinned with `signed-by`), the roles, the units.
Then the same command without `--dry-run`. Steps, in order, each shown and approved before it runs (`--yes` alone is refused; `--approve-sudo` lets `--yes` run
the list you already read, but the role passwords still need a terminal):

1. **Prerequisites** (`apt-get install ca-certificates curl gnupg git python3 python3.12 python3.12-venv`, plus the PPA on 22.04 if you agreed).
2. **PostgreSQL**: PGDG repository and key, `postgresql-16` (or the version already installed), and with TimescaleDB the packagecloud repository and
   `timescaledb-2-postgresql-<N>`; `listen_addresses = 'localhost'`; `shared_preload_libraries` gets `timescaledb` appended (a restart follows).
3. **Account and folders** (`useradd --system`, modes above, helper scripts to `/opt/FinnDaemon/share/libexec`).
4. **Checkouts** of the six projects (as you, so private clones work; read-only to the service).
5. **Roles**: each project's `scripts/create_pg_role.sql`, run by the PostgreSQL superuser through `sudo -u postgres psql`: LOGIN only, no CREATEDB/CREATEROLE,
   CONNECT+CREATE on its own database; `with_timescaledb=1` for DataFeeder; then the same script for `<db>_test`. psql asks for the password (hidden); the installer asks once
   more to write the DSN files (it verifies the password by connecting). Files: `<home>/secrets/pg.dsn` and `pg-test.dsn`, mode 600, never printed, never overwritten.
   The Registrar's script makes **five** roles (`registrar_owner`, `registrar_app`, `registrar_ro`, `predictor_app`, `registrar_release`) and asks five passwords; the files are `registrar/secrets/db.env` (four DSNs), `release.env` (`REGISTRAR_RELEASE_DSN` alone, never in `db.env`) and `test.env` (five test DSNs) (section 13). An install made before the fifth role is completed on a re-run: only the release password is asked.
6. **Projects**: each `install.sh` (feeders with `--with-postgres --with-tests`), then each `setup.sh` **as the service account**. Nothing is enabled: providers,
   sources and symbols stay empty until you add them. To choose NewsFeeder sources at install time from its shipped list, set `NF_PICK` (`LIST:SECONDS`, for example `sec_press,fed_monetary:900`) and optionally `NF_ALLOW_SRC=1` before running `setup.sh`; the choice and the interval are yours.
7. **Tokens** (section 5), **OpenCode config** if asked (section 9), **units** (section 6), **verify** (section 8).

`./setup.sh` is safe to re-run: it keeps clones, token files and DSN files.

## 4. What the installer will never do

Print or log a token, DSN, password, API key or the off-box command; overwrite a token or DSN file; run `sudo` without showing it first; choose providers, sources,
symbols, limits, a launcher, rules or a Lens for you; delete data (`uninstall` removes unit files only); use or require `claude`.

## 5. Tokens

Created only by each service's own CLI, as the service account, into mode-600 files. Default lifetime 30 days, maximum 90. A stale token **silently stops** the waker,
an MCP tool or a feeder's sink, so set `--token-check-days` (section 6).

| File (under `/opt/FinnDaemon/var`) | Service, scope | Used by |
|---|---|---|
| `datafeeder/secrets/agents.token`, `newsfeeder/secrets/agents.token` | each feeder (one secret each) | your agents / curl |
| `datafeeder/secrets/eventhub-publish.token`, `newsfeeder/secrets/eventhub-publish.token` | EventHub `publish`, bound to its source | each feeder's event sink |
| `eventhub/secrets/eventhub.token` | EventHub `read,ack`, name `trading` | trading (only if trading is installed) |
| `analysts/secrets/datafeeder.token`, `newsfeeder.token` | each feeder's default read scope (NewsFeeder: `read:untrusted`, the only one its routes accept), name `analysts` | `analysts mcp` |
| `analysts/secrets/eventhub.token` | EventHub `read` only, name `analysts` | `analysts mcp` |
| `analysts/secrets/waker.token` | EventHub `read,ack`, name `waker` | the waker only; never given to a launcher or an agent |
| `analysts/secrets/eventhub-manual.token` | EventHub `publish`, source `manual`, name `eventhub-manual` | `analysts idea submit\|request` |
| `<feeder>/secrets/mcp.token`, `eventhub/secrets/mcp.token` | `read` | OpenCode's MCP servers (only with `--register-opencode`) |
| `trading/secrets/datafeeder.token` | DataFeeder `read`, name `trading` | trading |
| `registrar/secrets/datafeeder.token` | DataFeeder default read scope, name `registrar` | the Registrar's `track` and the Predictor (read by default from `<REGISTRAR_HOME>/secrets/datafeeder.token`) |

Two EventHub tokens for Analysts on purpose: agents never hold `ack`.

### Token rotation (per token)

`tokens rotate NAME [--grace 1h]` keeps the id, scopes and source, issues a **new secret** and lets the old one live for the grace period (feeders: at most 1 day).
**The new secret is printed to stdout, never to a file by the CLI**, so redirect it into a private file yourself and never let it reach a terminal or a log:

```
H=/opt/FinnDaemon/var
sudo -u finndaemon sh -c 'umask 077; /opt/FinnDaemon/lib/EventHub/.venv/bin/eventhub --home '$H'/eventhub tokens rotate waker --grace 1h \
    > '$H'/analysts/secrets/waker.token.new && mv '$H'/analysts/secrets/waker.token.new '$H'/analysts/secrets/waker.token'
sudo systemctl restart finndaemon-waker          # long-running: re-reads the file only on start (restart to be sure)
```

Pattern for every row of the table: `<service CLI> --home <service home> tokens rotate <NAME> --grace 1h > <FILE>.new && mv <FILE>.new <FILE>`, then restart what reads it:

| Rotated token | Restart |
|---|---|
| `analysts` (EventHub, DataFeeder, NewsFeeder) | nothing: `analysts mcp` starts per session. Check with a new session |
| `waker` | `sudo systemctl restart finndaemon-waker` |
| `datafeeder-publish`, `newsfeeder-publish` | `sudo systemctl restart finndaemon-datafeeder` / `finndaemon-newsfeeder` (the sink reads the file per request; restart if in doubt) |
| `mcp` | nothing (per session) |
| `trading` | trading's own processes |
| `agents` | whatever uses it |

Always rotate **in place** (same name): a renamed waker token is a new hub consumer with a new cursor. Check: `sudo -u finndaemon <cli> --home <home> tokens list` shows the new
expiry (names, ids and dates only), then `./setup.sh --verify`. To drop a token: `tokens revoke NAME`, then remove its file. To create one that does not exist yet:
`tokens create NAME --ttl N --file PATH` (refuses to overwrite). Whether rotate restarts the 30-day clock and whether each reader re-reads its file without a restart were not verified here.

## 6. systemd

`--systemd` (the profile turns it on) installs the units from `deploy/systemd/`, runs `daemon-reload`, **enables** them and **starts them only with `--start`** (the profile starts them).

- Services run the project's foreground command (`... run`) as `User=finndaemon`, after `network-online.target` (feeders also after `postgresql.service`), `Restart=on-failure`,
  `RestartSec=5s`, start-limit 5 in 300 s, logs to journald (`journalctl -u finndaemon-eventhub -f`).
- Hardening: `NoNewPrivileges`, `PrivateTmp`, `PrivateDevices`, `ProtectSystem=strict` with `ReadWritePaths=/opt/FinnDaemon/var`, `ProtectHome=yes`, `ProtectKernel*`, `ProtectControlGroups`,
  `RestrictAddressFamilies`, `SystemCallFilter=@system-service`, empty capability set, `UMask=0077`. `MemoryMax` and `TasksMax` are **commented examples**: size them, uncomment.
  Check a unit's exposure with `systemd-analyze security finndaemon-eventhub`.
- **No secrets in units**: only token and DSN file paths exist (in the programs' own homes).
- EventHub (and the scan unit) are loopback-only (`IPAddressDeny=any`, `IPAddressAllow=localhost`). The feeders and the **waker are left open on purpose**: the feeders fetch from the providers you
  enable; the waker's **launcher** (for this server `opencode run ...`) must reach your model endpoint, and the launcher inherits the unit's sandbox.
  Because of `ProtectHome=yes` a launcher must live outside `/home` (OpenCode installed system-wide, e.g. by the npm method of `bootstrap.sh`).
- The waker unit runs `analysts ... waker run --token-file .../waker.token` (foreground, never `waker start`). It **wakes nothing** until you set its five limits, a rule and a launcher
  (`sudo -u finndaemon /opt/FinnDaemon/lib/Analysts/.venv/bin/analysts --home /opt/FinnDaemon/var/analysts waker status` shows what is unset). The launcher line printed by the OpenCode generator is yours to set.
- Timers: `finndaemon-backup.timer` (default `*-*-* 03:15:00`, `--backup-calendar`), **`finndaemon-scan.timer`** only if you pass `--scan-calendar` (no default), **`finndaemon-tokencheck.timer`**
  (daily) only if you pass `--token-check-days N`. A failing check or backup shows as a failed unit: `systemctl --failed`, `journalctl -u finndaemon-backup -u finndaemon-tokencheck`.
- Control: `sudo systemctl start|stop|restart finndaemon.target`, `systemctl list-timers 'finndaemon-*'`.
- **Remove**: `./setup.sh uninstall` (or `--remove-systemd`): `systemctl disable --now` every finndaemon unit, then removes only the unit files and reloads. The user, `/opt/FinnDaemon/var`, backups,
  `/opt/FinnDaemon/etc` and the helper scripts stay.

## 7. Backups

`deploy/backup.sh` (run by `finndaemon-backup.service`, or by hand: `sudo -u finndaemon /opt/FinnDaemon/share/libexec/backup.sh --backup-dir DIR --home /opt/FinnDaemon/var [--dry-run]`).

- Every SQLite database (`events.db`, `market.db`, `news.db`, `analysts.db` and each `*-auth.db`) with SQLite's online **backup API** (never a file copy; safe while the service runs), integrity-checked;
  `pg_dump --format=custom` of each feeder's PostgreSQL database, the password handed over through the environment only.
- **The Registrar first** (if installed): one `pg_dump` of its whole database (schemas `registrar` and `predictor`) as `registrar_owner` (from `registrar/secrets/db.env`, handed over through the environment), written to `postgres/registrar.dump` before anything else; if it fails the backup stops and keeps the `.partial`. Its filings archive (`registrar/filings/*.json`, the bundles that evidence references point to) is copied to `files/registrar-filings/`. The `registrar` schema is the permanent record and cannot be rebuilt; `predictor` could be.
- Into `DIR/<UTC stamp>/` (`sqlite/`, `postgres/`, `files/`, `MANIFEST.sha256`): folders 700, files 600. Built as `<stamp>.partial` and renamed only when complete; a failure keeps the partial one,
  exits non-zero and prints `backup: error` (journald: the unit fails).
- **Never deletes anything.** Retention is yours: the script prints a `find ... -mtime +30 -print` suggestion; review it and delete by hand.
- **Not in a backup**: tokens, DSN files, API keys (`secrets/` is excluded on purpose: tokens can be re-created, and a backup should not hold credentials). After a restore on a new
  machine run `setup.sh` again (roles, DSN files, tokens).
- Off-box: put the command in `/opt/FinnDaemon/etc/secrets/backup/offbox.cmd` yourself (mode 600; the folder is made by the installer, the file never is), or pass `--offbox-cmd 'CMD'`, which writes that same file but **shows the command in the process list** while setup runs (it prints a warning). It is run after a successful local backup with `FINNDAEMON_BACKUP_DIR` (the snapshot) and `FINNDAEMON_BACKUP_ROOT` set.
  Examples (yours to choose, not defaults): `rclone copy "$FINNDAEMON_BACKUP_DIR" remote:finndaemon/"$(basename "$FINNDAEMON_BACKUP_DIR")"` or `scp -r "$FINNDAEMON_BACKUP_DIR" host:/backups/`. Keep its credentials in the tool's
  own config file (mode 600, readable by `finndaemon`), not in the command; the command text is never logged, but its own output is. A failing off-box step exits 3 and leaves the local snapshot intact.
  The unit has network access for this reason.
- Check a snapshot at any time: `cd DIR/<stamp> && sha256sum -c MANIFEST.sha256`.

## 8. Verify

`./setup.sh --verify` (or `deploy/verify.sh`): services active; `GET /v1/health` says `ready` on 8704, 8701, 8703; each feeder's PostgreSQL role connects; and it **runs the Postgres and TimescaleDB test suites
of DataFeeder and NewsFeeder against `<db>_test`** (and the Registrar's, below) (never the production database: the test DSN's database name must end in `_test`, checked before anything runs), with the DSNs read from
`<home>/secrets/pg-test.dsn` and handed over through the environment (`DATAFEEDER_TEST_PG_DSN` / `NEWSFEEDER_TEST_PG_DSN`). It prints pass/fail/skip counts, says when the Timescale tests were skipped
(extension missing in the test database), scrubs any `postgresql://` string from pytest's output, and exits non-zero on any failure. This is the "run the Postgres tests on the Linux server" item.

The Registrar has no service or health endpoint, so verify checks: `REGISTRAR_DSN` connects, `registrar doctor` has no FAIL (warnings are listed), and the Registrar's pytest suite passes on `registrar_test`, with the five `REGISTRAR_TEST_{OWNER,APP,RO,PREDICTOR,RELEASE}_DSN` read from `registrar/secrets/test.env` and exported through `pgrun.py --export-all` (refused unless every database name ends in `_test`; the production DSNs are not in that environment). `--skip registrar` skips it.

## 9. OpenCode (no Claude Code on the server)

`--register-opencode` runs `deploy/opencode/gen_opencode_config.sh` as the service account with **your** `--oc endpoint-url`, `--oc key-file`, `--oc model-operator` (asked when missing; no defaults) and any other
generator option via `--oc NAME VALUE` (`model-coder`, `analyst-prompt`, `model-analyst`, ... see its `--help`). It writes `/opt/FinnDaemon/var/opencode/opencode.json` and, with an analyst slot,
`run-analyst.sh`, the argument for `analysts waker launcher set -- ...` (your decision, together with rules, limits and the Lens). It needs read tokens `mcp.token` for the three services; setup creates them
when the flag is given. Details: `deploy/opencode/README.md`.

## 10. Restore

SQLite (tested for real in `tests/test_deploy.sh`):

```
sudo systemctl stop finndaemon-eventhub                       # the service that owns the database
sudo -u finndaemon /opt/FinnDaemon/share/libexec/restore.sh \
     --snapshot /srv/finndaemon-backup/20261110T031500Z --home /opt/FinnDaemon/var --db eventhub/instances/default/events.db
sudo systemctl start finndaemon-eventhub && curl -s http://127.0.0.1:8704/v1/health
```

`restore.sh` verifies the manifest and SQLite's integrity check, refuses if a process holds the file, asks (or `--yes`), **moves the current file aside** as `.pre-restore-<stamp>` (with its `-wal`/`-shm`) and writes
the copy with the backup API, mode 600. It deletes nothing; remove the `.pre-restore-*` files yourself once satisfied. Database paths are as `find /opt/FinnDaemon/var -name '*.db'` shows (`<project>/instances/<instance>/...`).

PostgreSQL (the dump is a `pg_dump` custom-format file; **not exercised by the tests**, try it on a scratch database first):

```
sudo systemctl stop finndaemon-datafeeder
sudo -u postgres createdb datafeeder_restore -O datafeeder
sudo -u postgres pg_restore --no-owner --role=datafeeder -d datafeeder_restore /srv/finndaemon-backup/<stamp>/postgres/datafeeder.dump
# check it, then swap: rename the databases (ALTER DATABASE ... RENAME TO ...) or restore into the real one after moving it aside; never DROP before the dump is verified
sudo systemctl start finndaemon-datafeeder
```

Registrar (same `pg_restore`, **not exercised by the tests**; it needs the owner role, because the schemas, append-only triggers and grants are in the dump). Restore into a scratch database first, check it with `registrar doctor` pointed at it, then swap; never DROP before the dump is verified:

```
sudo -u postgres createdb registrar_restore -O registrar_owner
sudo -u postgres pg_restore --no-owner --role=registrar_owner -d registrar_restore /srv/finndaemon-backup/<stamp>/postgres/registrar.dump
sudo -u finndaemon cp -n /srv/finndaemon-backup/<stamp>/files/registrar-filings/*.json /opt/FinnDaemon/var/registrar/filings/   # the filings archive; doctor warns when bundles are missing
```

Dry-run your restore on a spare machine at least once.

## 11. Updates

```
cd /opt/FinnDaemon/lib/<Project> && git pull --ff-only && ./install.sh [--with-postgres --with-tests]      # as the user who owns the checkout; pinned lock files
sudo systemctl restart finndaemon-<project>             # or finndaemon.target
./setup.sh --verify
```

`./setup.sh --profile server ...` can be re-run too: it keeps what exists. Read each project's changelog first; take a backup before a schema-changing update (`sudo systemctl start finndaemon-backup`).

## 12. Troubleshooting

| Symptom | Look at |
|---|---|
| a unit is failed/restarting | `systemctl status finndaemon-X`, `journalctl -u finndaemon-X -n 100 --no-pager`; start-limit hit: `systemctl reset-failed finndaemon-X` after fixing |
| `status=226/NAMESPACE` | a `ReadWritePaths` directory does not exist (backup dir?) |
| `status=203/EXEC` | the `.venv` is missing: run the project's `install.sh` |
| `Permission denied` on a secrets file | the file must be owned by `finndaemon`, mode 600; the services cannot read your own files; do not run setup steps as another user |
| health not `ready` | `curl -s http://127.0.0.1:PORT/v1/health`; PostgreSQL feeders: `pg_isready -h localhost`; `journalctl -u postgresql` |
| the waker does nothing | normal until limits, a rule and a launcher are set: `analysts waker status`; `analysts waker audit` |
| waker/MCP/sink stopped after weeks | an expired token: `tokens list`; rotate (section 5); install the token-check timer |
| `verify` reports the Timescale tests skipped | the extension is not in `<db>_test`: re-run the roles step (`with_timescaledb`), `shared_preload_libraries` and a PostgreSQL restart |
| role password forgotten | remove `<home>/secrets/pg.dsn`, re-run `setup.sh`: it asks psql for a new one (Registrar: remove `registrar/secrets/db.env`, `release.env` and `test.env`; the five roles get new passwords) |
| backup failed | `journalctl -u finndaemon-backup`; a `.partial` folder is kept for inspection; nothing was deleted |
| `setup.sh` stops at `--yes does not approve` | read the list, then `--approve-sudo` or run without `--yes` |

## 13. Registrar (PostgreSQL only, no daemon)

`setup.sh` (profile server or `--postgres existing|install`) clones the Registrar, builds `.venv` (`pip install -e .[test]`, dependencies pinned in its `pyproject.toml`), runs its `scripts/create_pg_role.sql` as the PostgreSQL superuser
(five roles, five hidden password prompts, then the same for `registrar_test`), writes `registrar/secrets/db.env`, `release.env` and `test.env` (mode 600, never printed, never overwritten), runs `registrar migrate` as `registrar_owner`, then `registrar doctor`,
and creates the DataFeeder token `registrar`. **No systemd unit, no `bin/finndaemon start`, nothing scheduled and nothing enabled.** `bin/finndaemon status` shows the doctor's verdict.

Its jobs are CLI commands. Which to schedule and when is your decision; the examples below are documentation only (not installed by anything, times are placeholders). The jobs need the token path and the home in their environment:
`REGISTRAR_HOME=/opt/FinnDaemon/var/registrar` (the Registrar's default token path is `<REGISTRAR_HOME>/secrets/datafeeder.token`, which is where setup puts it: no `DATAFEEDER_TOKEN_FILE` needed).
`filing ingest` is deliberately a manual or approved command, not a job.

cron (`sudo -u finndaemon crontab -e`, example only):

```
# REGISTRAR_HOME=/opt/FinnDaemon/var/registrar
# 30 22 * * 1-5  /opt/FinnDaemon/lib/Registrar/.venv/bin/registrar track  && /opt/FinnDaemon/lib/Registrar/.venv/bin/registrar label
```

systemd timer (example, write the two files yourself; adapt the user, paths and calendar):

```
# /etc/systemd/system/registrar-track.service
# [Service]
# Type=oneshot
# User=finndaemon
# Environment=REGISTRAR_HOME=/opt/FinnDaemon/var/registrar
# ExecStart=/opt/FinnDaemon/lib/Registrar/.venv/bin/registrar track
# ExecStart=/opt/FinnDaemon/lib/Registrar/.venv/bin/registrar label
# /etc/systemd/system/registrar-track.timer
# [Timer]
# OnCalendar=Mon..Fri 22:30
# Persistent=true
# [Install]
# WantedBy=timers.target
```

Predictor runs (`predictor replay|walkforward|report`) take your own configuration files and are run by hand. A failed job shows in `registrar doctor` (non-ok `job_runs` of the last 7 days).

## 14. Real run, instances, history and the operational check

See the README section "Real run". Server specifics: the units run the programs' own `default` instance, so setup passes no `--instance` there; the history, ticker-group, Registrar-seed and first-run steps run as the service account (`sudo -u finndaemon`), `--registrar-home` is not accepted, and the final `bin/finndaemon --mode server --instance default check` runs when `--start` or the profile started the units (it reads through `sudo -n -u finndaemon`; without passwordless sudo the Registrar rows say "could not run"). `collect backfill` needs the single writer lock: on the server the daemon is not running during setup (systemd starts it afterwards); to backfill later stop the unit first (`sudo systemctl stop finndaemon-datafeeder`, then `datafeeder --home ... collect backfill ...`, then start it).

## PostgreSQL on demand (2026-11-24 change)

The server profile no longer runs `systemctl enable postgresql`: it restarts PostgreSQL to apply its settings and the roles, then (only when this run installed PostgreSQL; an installation that was already there keeps its boot behaviour, and the installer says so) **disables** it at boot, so after a reboot the units that need it (`After=postgresql.service`) fail until you run `bin/finndaemon pg start` (sudo, printed first).
For a server that must come back by itself pass `--postgres-boot` (the old behaviour: `systemctl enable postgresql`). See README, *PostgreSQL on demand*. Not yet run on a real Ubuntu server.

## 15. v2.1 additions (2026-12-08): Server scripts, feeder tokens for the Desk, flags

Built and tested offline only; nothing here has run on a real server.

**The Server script.** Mode A installs `/opt/FinnDaemon/bin/finndaemon-server` (mode B installs `finndaemon-workstation` in `~/FinnDaemon/bin`, mode C both). `finndaemon-server start|stop|status [SERVICE...]`, `check` and `logs [SERVICE] [-n N]` act on the Server set: PostgreSQL (on demand), EventHub 8704, DataFeeder, NewsFeeder, Screener, Registrar-Hub, Predictor, Desk and the Proxy if installed. **Its first output line is `SERVER`.** It is a thin wrapper over `finndaemon`, which is unchanged. Without a supervisor prefix `logs` prints the `journalctl -u finndaemon-<service>` command instead.

**The Desk's four feeder read tokens** (each with the feeder's own CLI, as the service account, and with the REAL prefix path `/opt/FinnDaemon-<VERSION>/...` (for example `/opt/FinnDaemon-2.1`): the services refuse a `--file` with a symlink in any ancestor or a `..`, and `/opt/FinnDaemon` is a symlink to the versioned folder, so the Desk settings below use the real path too; N is yours, no default; the value goes only to the file). The folder `etc/secrets/desk` is 700 and owned by `finndaemon-desk`, and the Desk refuses a token file that is not mode 600, so each file must end up there owned by `finndaemon-desk` with mode 600:
```
datafeeder --home /opt/FinnDaemon-<VERSION>/var/datafeeder tokens create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/datafeeder.token
newsfeeder --home /opt/FinnDaemon-<VERSION>/var/newsfeeder tokens create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/newsfeeder.token
screener --home /opt/FinnDaemon-<VERSION>/var/screener tokens create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/screener.token
REGISTRAR_HOME=/opt/FinnDaemon-<VERSION>/var/registrar-hub registrar --plane hub token create desk --ttl N --file /opt/FinnDaemon-<VERSION>/etc/secrets/desk/registrar-hub.token
```
Then four settings (a path, never the token; PATH is the file made above; an unset or unreadable file makes the run refuse and name the key):
```
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.DataFeeder PATH
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.NewsFeeder PATH
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.Screener PATH
desk --home /opt/FinnDaemon-<VERSION>/var/desk settings set feeder_token_file.Registrar-Hub PATH
```

**Flags of `setup.sh`** (all without defaults):
- `--token-ttl D`: REQUIRED when a selected component creates tokens. D is whole days written `Nd`, `1d` to `90d` (the services enforce 90 days), no default; anything else is refused naming the flag before anything runs. The installer passes it as `--ttl D` to every `tokens create` it runs (shown in the dry run). The wizard asks for it with no preset value; `--yes` and `--dry-run` without it are refused.
- `--min-disk-gb N` (also `finndaemon doctor --min-disk-gb N` on macOS): WARN, never FAIL, when fewer than N GB are free on the prefix disk or the PostgreSQL data disk. Unset: the free space is only reported. N is a positive whole number, anything else is refused naming the flag.
- `--predictor-train-calendar EXPR` and `--predictor-score-calendar EXPR` (systemd `OnCalendar`; need `--include predictor`, else refused): install `finndaemon-predictor-train` and `-score` service and timer units for the calendars you give, nothing otherwise. The train job exits 4 until the Predictor's owner settings exist.
- `--calendar NAME=EXPR` in modes B and C: the Workstation jobs `personal-label` (`registrar label`), `personal-track` (`registrar track`) and `submissions-poll` (`finn submissions poll`, `FINN_AGENT_ROLE=scheduler`) as `systemd --user` timers; no default schedule.
- `--offbox-cmd CMD` still works and now warns that the command shows in the process list; prefer writing `etc/secrets/backup/offbox.cmd` yourself.
- `--yes` without `--mode A|B|C` prints a `DEPRECATED` line (removal in v2.2) and then runs the older mode-less install as before.

**Personal database (mode C, one machine).** The personal Registrar gets its own database `registrar_personal` and roles `registrar_personal_owner|app|ro|release|predictor` in the same PostgreSQL cluster (no second cluster; `--postgres existing --pg-port N` names the cluster), DSNs in `~/FinnDaemon/var/registrar/secrets/db.env` (four variables) and `release.env` (`REGISTRAR_RELEASE_DSN` only). `registrar migrate` is not run on it yet (the migrations still name the plain role names). On a real two-machine install the personal database stays in the Workstation's own database service, unchanged.
