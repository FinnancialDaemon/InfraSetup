# Agent playbook: deploying the FinnancialDaemon suite on an Ubuntu server

For the **deploying agent**: a Claude Code session on the person's workstation driving the server over SSH, or any other agent. It is
written to be agent-agnostic (plain commands, no tool-specific features). It is not for the OpenCode agents that operate the server afterwards
(their prompts are in `agents/`).

Target (decided by the person): Ubuntu 22.04 or 24.04 LTS, systemd system units under a non-login account, local PostgreSQL with TimescaleDB,
the whole suite (DataFeeder, NewsFeeder, EventHub, Analysts, agentic_trading), nightly local backups plus an optional off-box copy.
**Claude Code is not installed or used on the server.** After this runbook, OpenCode agents with other models operate everything.

Scope of the system: **prediction and analysis only.** Real orders are placed by the person at the broker and only REGISTERED afterwards.
Nothing in this runbook adds a broker or engine path.

## How to use this document

- Stages run in order. Each has: **Do**, **Verify** (a command and what success looks like), **GATE** (what you ask the person, and what you must not decide), **Rollback**.
- At a GATE stop. Show what you are about to run, wait for the person, run only what they approved. A silent person is a no.
- Commands use these names; the values come from the person where marked `<...>`:

| Name | Value (server layout of `deploy/ubuntu.sh`) |
|---|---|
| `CODE` | `/opt/FinnDaemon/lib` (checkouts, each with `.venv`; outside `/home` because the units use `ProtectHome=yes`) |
| `DATA` | `/opt/FinnDaemon/var` (data homes `DATA/datafeeder`, `newsfeeder`, `eventhub`, `analysts`; secrets in `DATA/<project>/secrets`, dir 700, files 600) |
| `SVC` | `finndaemon` (non-login service account; every project command that touches data or tokens runs as it: `sudo -u finndaemon -H ...`) |
| ports | NewsFeeder 8701, DataFeeder 8703, EventHub 8704 (all loopback only) |

- **Verify what the tools say, not what you expect.** Never report a stage done without its Verify output.
- Commands that this document marks *not verified on a real server* were written from each project's docs; read `--help` of the real CLI first and tell the person if it differs.

## What you must NOT do

- Run `sudo` without showing the command and getting a yes. `--yes` is not approval; `--approve-sudo` only after the person read the `--dry-run` output.
- Print, `cat`, `grep`, echo, paste, commit or log a secret: token, API key, DSN, password, anything under `secrets/`, `/opt/FinnDaemon/etc/offbox.cmd`. Refer to paths. If a command would print one (`env`, `cat file`, `set -x`), do not run it.
- Put a secret on a command line (argv shows in `ps` and logs). Use `--file`, `--token-file`, `--pg-dsn-file`, `INFRA_PG_PASSWORD` from the person's prompt only as the scripts document.
- Choose the person's politics: settings, event kinds, watch and ticker lists, news sources and providers, token scopes and lifetimes, waker rules, limits, cost cap, launcher, Lens file, pause/resume, sinks, backup target, off-box command, model endpoint, key file and model names. Ask; run only the exact command they approved.
- Rotate, revoke or re-create a token to "fix" something without asking (a 429 lockout is not a reason).
- Edit a database by hand (`psql`/`sqlite3` writes) except the DBA scripts the projects ship, run by the PostgreSQL superuser with the person's approval.
- Overwrite a token file, a config the person edited, or a unit file the person changed. Scripts refuse; do not bypass with `--force` unless the person says so for that file.
- Install Claude Code on the server, or make any server component depend on `claude`.
- Add or enable anything that places orders. Add no cron job, timer or rule the person did not ask for.
- Push, commit or edit the other repositories while deploying. Read their `CLAUDE.md` and use their own scripts.
- Skip a failed Verify and continue. Use the stage's Rollback or ask.

## Stage 0: access and the plan

**Do** (read-only): confirm you are on the server and who you are: `hostnamectl; id; lsb_release -ds; df -h /opt /var/lib; free -h; systemctl is-system-running`.
Read this runbook to the end and the project `CLAUDE.md` files you will touch (DataFeeder, NewsFeeder, EventHub, Analysts, Registrar, agentic_trading; the Registrar is design only and is not deployed).

**Verify:** Ubuntu 22.04/24.04, a sudo-capable non-root login, at least the free disk the person expects for prices, news and backups.

**GATE 0, ask the person:**
1. Is this the intended machine, and may you use `sudo` on it step by step (each shown first)?
2. Where do the **backups** go (`<backup dir>`, outside `DATA`, ideally another disk) and is there an **off-box** copy (`<off-box command>`, e.g. an rclone or scp line)? No default.
3. How will the deploy repositories be cloned (public URLs, `gh auth login`, an SSH key)? Private repositories need the person to log in; you do not handle their credentials.

**Rollback:** nothing has changed yet.

## Stage 1: bootstrap

**Do:** `git clone <InfraSetup URL> && cd InfraSetup && ./bootstrap.sh --dry-run [--with-opencode --opencode-method npm --opencode-version <X|latest>] [--create-user]`, read the list with the person, then the same command without `--dry-run`.
It checks Ubuntu and the user, shows the apt prerequisites (git, python3 + venv, curl, build tools, jq, sqlite3, rsync) and runs them only on a yes, optionally installs Node and OpenCode, optionally creates `finndaemon`, writes nothing secret, and prints the next steps.

**Verify:** `python3.12 --version` (24.04; on 22.04 `setup.sh` asks about the deadsnakes PPA), `git --version; jq --version; sqlite3 --version; rsync --version | head -1`, `id finndaemon` (if created), `opencode --version` (if installed).
Re-running `./bootstrap.sh --dry-run` must now say everything is present.

**GATE 1, ask the person:** install OpenCode now? By which method and which **version** (a pinned version, or the word `latest`, never chosen for them)? npm installs system-wide (the service user can run it); the curl installer installs only for the invoking user and cannot be pinned (see `deploy/opencode/README.md`, "OpenCode install"). Create the `finndaemon` account now or leave it to `setup.sh`?

**Rollback:** `sudo apt-get remove <pkg>` for packages the person did not have before (the bootstrap printed which were missing); `sudo npm uninstall -g @opencode/cli`; `sudo userdel finndaemon` only if it has no data yet. Show each command first.

## Stage 2: PostgreSQL and TimescaleDB

**Scope note:** `--profile server` installs only the Server components (DataFeeder, NewsFeeder, EventHub, PostgreSQL, units, backup). Analysts, Registrar and trading are Workstation components: they are installed only with `--include analysts|registrar|trading`, and `--scan-calendar` needs `--include analysts`. For the person's own machine use `--profile workstation` or `--profile full` (README, Install profiles).

`setup.sh --profile server` installs and prepares PostgreSQL and TimescaleDB, creates least-privilege roles with the projects' DBA scripts and writes the DSN files (mode 600, owned by `finndaemon`) under each `secrets/`. It is one script, so Stages 2 to 5 and 7 are one real run after GATE 2; you check each stage with its own Verify afterwards. If the person wants a real pause between stages, ask them to run `./setup.sh --help` with you and use `--skip` / `--postgres` pieces that exist in this version (not verified).

**Do:** `./setup.sh --profile server --backup-dir <backup dir> [--offbox-cmd <cmd>] [--scan-calendar <expr>] [--token-check-days <N>] [--register-opencode] --dry-run`. Read the whole plan with the person (every `sudo` line, the TimescaleDB apt repository, the roles, the units). Then the same without `--dry-run`, answering the prompts together.

**Verify:** `sudo -u postgres pg_lsclusters` (online), `sudo -u postgres psql -Atc "select extname, extversion from pg_extension where extname='timescaledb'"` (on the DataFeeder database), `sudo ls -l DATA/datafeeder/secrets | awk '{print $1, $3, $9}'` shows `-rw-------` and `finndaemon` (permissions only; never print the files).

**GATE 2, ask the person:** TimescaleDB for the prices (yes/no); database names if not `datafeeder`/`newsfeeder`; the `<backup dir>`; the off-box command; the scan calendar and token-check window (`<expr>`, `<N>`; empty means none). The Postgres password for the role is typed by the person into the hidden prompt or exported by them as `INFRA_PG_PASSWORD`; you never see it.

**Rollback:** a failed run changes nothing past the failed step (each step is idempotent). To undo: `./setup.sh uninstall` (units only; data, users and backups are never touched). A database created by mistake is dropped by the person with the DBA tooling, with the backup checked first. Never drop a database yourself.

## Stage 3: projects installed

**Do:** done by `setup.sh` (clone what is missing under `CODE`, then each project's own `install.sh` and `setup.sh`, pinned lock files, `.venv` per project, MCP extras installed). Do not run `pip` yourself and never into the system Python.

**Verify:**
```
for p in DataFeeder NewsFeeder EventHub Analysts Registrar agentic_trading; do test -d /opt/FinnDaemon/lib/$p && echo "$p ok"; done
sudo -u finndaemon /opt/FinnDaemon/lib/DataFeeder/.venv/bin/datafeeder --help | head -3
sudo -u finndaemon /opt/FinnDaemon/lib/Analysts/.venv/bin/python -c 'import mcp' && echo "analysts mcp extra ok"
```
(a missing `mcp` extra means the project was installed with `--no-mcp`; the OpenCode config needs it for DataFeeder, NewsFeeder, EventHub and Analysts).

The Registrar is PostgreSQL only and has no daemon: `sudo -u finndaemon env REGISTRAR_HOME=/opt/FinnDaemon/var/registrar /opt/FinnDaemon/lib/Registrar/.venv/bin/registrar doctor` must show no FAIL. It asks five role passwords (the person types them; you never see or store them). Do not schedule its jobs: cron/timer examples are in `docs/deploy_ubuntu.md` section 13 and the times are the person's decision.

**GATE 3, ask the person:** nothing new, unless the clone failed (credentials are theirs). Confirm they want `agentic_trading` here, and that `--skip` is not needed for any part.

**Rollback:** remove the checkout the script made (`CODE/<project>`, after showing the path); the data homes are separate and are not touched.

## Stage 4: tokens

Tokens (`df_...`, `nf_...`, `eh_...`) are created only by each service's own CLI, as the service user, written to mode-600 files, never printed, maximum 90 days. They are politics: the person approves each exact command. `setup.sh` already creates the feeders' tokens, EventHub's publish tokens, trading's price token and the consumer `trading` token. What agents need is a **read-only** token per service, and the waker's own:

| File (under `DATA`) | Used by | Scope | Create (as `finndaemon`, not verified on a real server) |
|---|---|---|---|
| `datafeeder/secrets/mcp.token` | OpenCode `datafeeder` MCP | read | `datafeeder --home DATA/datafeeder tokens create mcp --ttl N --file DATA/datafeeder/secrets/mcp.token` |
| `newsfeeder/secrets/mcp.token` | OpenCode `newsfeeder` MCP | read | `newsfeeder --home DATA/newsfeeder tokens create mcp --ttl N --file DATA/newsfeeder/secrets/mcp.token` |
| `eventhub/secrets/mcp.token` | OpenCode `eventhub` MCP | `read` | `eventhub --home DATA/eventhub tokens create mcp --scopes read --ttl N --file DATA/eventhub/secrets/mcp.token` |
| `analysts/secrets/datafeeder.token`, `newsfeeder.token` | `analysts mcp` | read | `datafeeder ... tokens create analysts --ttl N --file DATA/analysts/secrets/datafeeder.token` (same for newsfeeder) |
| `analysts/secrets/eventhub.token` | `analysts mcp` | `read` | `eventhub ... tokens create analysts --scopes read --ttl N --file DATA/analysts/secrets/eventhub.token` |
| `analysts/secrets/waker.token` | the **waker only** (never in an OpenCode config, never in a skill or agent) | `read,ack` | `eventhub ... tokens create waker --scopes read,ack --ttl N --file DATA/analysts/secrets/waker.token` |
| `analysts/secrets/eventhub-manual.token` | `analysts idea submit` and `idea request` | `publish`, source `manual` | `eventhub ... tokens create eventhub-manual --scopes publish --source manual --ttl N --file DATA/analysts/secrets/eventhub-manual.token` |
| a publish token for the smoke test | Stage 9, `manual` source | `publish` | `eventhub ... tokens create smoke --scopes publish --source manual --ttl N --file DATA/eventhub/secrets/eventhub-manual.token` |

`setup.sh` also makes `registrar/secrets/datafeeder.token` (`datafeeder tokens create registrar --ttl N --file DATA/registrar/secrets/datafeeder.token`, default read scope) and writes `registrar/secrets/db.env` (four DSNs), `release.env` (one) and `test.env` (five); passwords typed by the person; never print them.

Prefix each with `sudo -u finndaemon -H /opt/FinnDaemon/lib/<Project>/.venv/bin/` and add `--instance` where the person uses one. The files must be the service user's, mode 600; the CLIs refuse to overwrite an existing file (remove it first, only with the person's yes, to renew).

**Verify:** `sudo -u finndaemon ... tokens list` per service (ids, scopes, expiry; no secrets) and `sudo stat -c '%a %U %n' DATA/*/secrets/*.token` (expect `600 finndaemon`).

**GATE 4, ask the person:** approve each token command above; the **lifetime** (default 30 days, maximum 90; their choice); which tokens they want at all (a smaller set is fine). If a token file already exists, keep it.

**Rollback:** `tokens revoke <id>` (the person's call) and remove the file; the service stops accepting it at once.

## Stage 5: systemd

**Do:** done by `setup.sh --profile server` (`--systemd`): system units `finndaemon-datafeeder|newsfeeder|eventhub|waker.service`, `finndaemon.target`, backup, scan and token-check timers, hardened (`ProtectSystem=strict`, `ProtectHome=yes`, `NoNewPrivileges`, own account, `UMask=0077`). Nothing is enabled that the person did not choose; the waker starts and does nothing until it has rules, limits and a launcher.

**Verify:**
```
systemctl list-units 'finndaemon*' --no-pager
systemctl is-active finndaemon-datafeeder finndaemon-newsfeeder finndaemon-eventhub finndaemon-waker
systemd-analyze security finndaemon-eventhub | tail -3
for p in 8701 8703 8704; do curl -fsS http://127.0.0.1:$p/v1/health; echo; done
journalctl -u finndaemon-eventhub -n 20 --no-pager
```
Health is `{"status":"ready",...}` (EventHub's `/v1/health` is public; the feeders' may need a read token: use the person's own `mcp.token` only through the CLI, never paste it).

**GATE 5, ask the person:** start the units now (`--start`)? Enable at boot? Which timers (scan calendar, token check, backup calendar)? Any memory or task limits (the unit file has commented examples; their numbers)?

**Rollback:** `sudo systemctl disable --now finndaemon.target` or `./setup.sh uninstall` (units only). Data, secrets, users and backups stay.

## Stage 6: OpenCode configuration

OpenCode talks to **the person's** OpenAI-compatible endpoint (for example nemotron-ultra and other models). The endpoint URL, the key file and every model name are theirs; there are no defaults. Counsel must come from a **different vendor** than the Analyst.

**Do:** the person creates the key file themselves (mode 600; you never see the key): `install -m 600 /dev/null <key file>`, then they paste the key into it. Then, after the GATE:
```
./deploy/opencode/gen_opencode_config.sh --dry-run \
  --endpoint-url <endpoint URL> --key-file <key file> --model-operator <operator model> \
  [--model-coder X --model-reviewer X --model-tester X --model-researcher X] \
  [--model-analyst X --analyst-prompt <Analysts repo file>] [--model-counsel Y --counsel-prompt <Analysts repo file> \
   --provider2-id <id> --endpoint2-url <URL> --key2-file <file>]
```
Read the dry-run, then run it without `--dry-run`. It writes `DATA/opencode/opencode.json` (mode 600; the key file path only, never the key), registers the four read-only MCP servers with absolute venv paths and their token files, defines the agents from `agents/*.md` with the permission matrix, and (with an analyst slot) writes `run-analyst.sh`, the launcher for the waker. (`setup.sh --register-opencode` calls this same generator.) Re-running is idempotent; an edited config is refused without `--force`.
The `analyst` and `counsel` slots stay empty until the Analysts repo ships their prompt files.

**Verify:** `python3 -m json.tool DATA/opencode/opencode.json >/dev/null && echo valid`; `stat -c '%a %U' DATA/opencode/opencode.json` (`600`, owner able to read the token files, normally `finndaemon`); `grep -c waker.token DATA/opencode/opencode.json` prints `0`; then start a session as the service user (`sudo -u finndaemon -H env -C DATA/opencode opencode`, check the flags of your OpenCode version with `opencode --help`) and ask the Operator to list the MCP tools and to call `eventhub_get_health` (read-only). Not verified on a real server: how OpenCode reads the key file, and whether the MCP tool permission globs behave as `deploy/opencode/README.md` describes.

**GATE 6, ask the person:** endpoint URL; key file path (they create the file); model names for **Operator** (also the default for coder, reviewer, tester, researcher unless they give others), **Analyst** and **Counsel** (a different vendor from the Analyst; a second endpoint if it is another provider); whether the Analyst and Counsel slots wait for the Analysts repo's prompt files. Then the **waker** (politics, `analysts` CLI as `finndaemon`, each command approved):
- limits: `debounce_seconds`, `max_wakes_per_hour`, `max_wakes_per_day`, `wake_cost_cents`, and the **cost cap** `max_daily_cost_usd` (`analysts settings set <name> <value>`; unset means NOTHING WAKES);
- rules: which kinds wake an Analyst (`analysts waker rules add --kind K [--subject T] --profile analyst --template <event_digest|user_idea|analysis_request>`);
- the **Lens file** (`analysts waker lens set <file>`; a text file of at most 8000 characters that is the person's; the service user must be able to read it);
- **ticker lists** and watch list (DataFeeder lists, `eventhub watch add ...`, NewsFeeder lists) and news sources/providers: the person's, typed by them or approved command by command;
- the launcher: `sudo -u finndaemon -H /opt/FinnDaemon/lib/Analysts/.venv/bin/analysts --home DATA/analysts waker launcher set -- DATA/opencode/run-analyst.sh`, which runs `opencode run --agent analyst "<prompt>"` (the waker passes the prompt on stdin; the wrapper hands it to `opencode run`). Not verified: a real wake end to end, its cost and its flags.

**Rollback:** `mv DATA/opencode/opencode.json DATA/opencode/opencode.json.bak` (the generator also keeps `.bak.<time>` copies when it replaces an edited file); `analysts waker pause` (the person's kill switch) and `waker launcher clear` stop wakes.

## Stage 7: backups

**Do:** done by `setup.sh` with `--backup-dir` (timer `finndaemon-backup`, script `deploy/backup.sh`: PostgreSQL dumps (the Registrar database first, plus its filings archive), SQLite online backups, secrets excluded or handled as that script documents; then the off-box command if set). Read `docs/deploy_ubuntu.md` for what is and is not in a backup.

**Verify:** run it once by hand and read its output: `sudo systemctl start finndaemon-backup.service; journalctl -u finndaemon-backup -n 30 --no-pager; ls -l <backup dir>`; a restore rehearsal into a scratch database is `deploy/restore.sh` (read its `--help`, run only with the person's yes, never over live data).

**GATE 7, ask the person:** retention (how many days to keep); whether the off-box target is reachable and holds no secrets it should not; whether to rehearse a restore now.

**Rollback:** `sudo systemctl disable --now finndaemon-backup.timer`. Backups already written are never deleted by you.

## Stage 8: verify

**Do:** `./setup.sh --verify` (services, health endpoints, DB roles, the PostgreSQL and Timescale test suites on `<db>_test`, and the Registrar: role, `registrar doctor`, its suite on `registrar_test`) and `sudo -u finndaemon .../agentic_trading/bin/trading doctor` as the project documents. Run each project's own tests only against temporary homes.

**Verify:** exit 0 and a line per check; read it to the person. Anything red is triaged below, not skipped.

**GATE 8:** the person accepts the result or asks for a fix.

**Rollback:** nothing changes in verify.

## Stage 9: first smoke publish through EventHub

Proves the whole chain: publish, store, read back through a read-only token and MCP, and (if set) the waker's decision in its audit.

**Do** (the publish token and the topic are approved by the person):
```
sudo -u finndaemon -H /opt/FinnDaemon/lib/EventHub/.venv/bin/eventhub --home DATA/eventhub send idea --text "deployment smoke test" --source manual
```
(`idea` is a seeded `message` topic in EventHub's docs; check with `eventhub kinds list` first. The hub answers 200 and stores it, or exits 1 if the person made `message` watch-filtered.)

**Verify:**
```
sudo -u finndaemon -H /opt/FinnDaemon/lib/EventHub/.venv/bin/eventhub --home DATA/eventhub status
sudo -u finndaemon -H /opt/FinnDaemon/lib/Analysts/.venv/bin/analysts --home DATA/analysts waker status
sudo -u finndaemon -H /opt/FinnDaemon/lib/Analysts/.venv/bin/analysts --home DATA/analysts waker audit --limit 5
```
and in an Operator session: "call eventhub_list_events for the last 3 events" (it must return the message with `origin: user`, read through the read-only token). With no waker rule, the audit shows `ignored` or nothing, and nothing wakes: that is correct. A wake happens only if the person set a rule, the five limits and the launcher.

**GATE 9, ask the person:** whether to run one real wake now (it costs money; their call and their cap) or stop here. Never create a rule to "test" without their yes.

**Rollback:** the message stays (the hub is append-only); `eventhub prune --older-than 90d` is the person's manual retention. `analysts waker pause` stops wakes.

## Stage 10: token-expiry plan

Tokens last 30 days by default and 90 at most. A stale one silently stops the waker, an MCP tool or a sink.

**Do:** `setup.sh --token-check-days <N>` installs `finndaemon-tokencheck.timer` (daily, `deploy/tokencheck.sh --within-days N`; it exits 1 and the unit shows failed in journald when a token is within N days of expiring). Write down with the person: who renews, how (`tokens rotate` keeps the old one valid for a grace period; `tokens create NAME --ttl N --file PATH` needs the old file removed first), and where the failure shows (`systemctl --failed`, `journalctl -u finndaemon-tokencheck`).

**Verify:** `systemctl list-timers 'finndaemon*' --no-pager`; `sudo systemctl start finndaemon-tokencheck.service; echo $?` (0 = nothing expiring).

**GATE 10, ask the person:** the window `<N>` days; who gets told (the person reads the journal or their own alert on a failed unit; no chat front end exists); the renewal day each month.

**Rollback:** `sudo systemctl disable --now finndaemon-tokencheck.timer`.

After Stage 10 hand over: the person starts the Operator session (Stage 6) and OpenCode agents operate the suite. Your job ends; leave no secret and no open shell with privileges behind.

## Failure triage

Start with the logs, then health, then the table. State your hypothesis before each command. Change one thing at a time.

| Symptom | First look | Likely cause and next step |
|---|---|---|
| Unit `failed` or restart loop | `systemctl status finndaemon-X -l; journalctl -u finndaemon-X -e --no-pager` | Read the last error. `start-limit-hit`: fix the cause, then `sudo systemctl reset-failed finndaemon-X` (with the person's yes) and start. A path under `/home` fails `ProtectHome=yes`: code and data belong under `/opt` and `/var/lib`. |
| Health endpoint does not answer | `ss -ltnp \| grep -E '8701\|8703\|8704'`; `curl -fsS http://127.0.0.1:PORT/v1/health` | Unit down, port taken by another process, or bound elsewhere. The daemons bind loopback only; a remote `curl` will never work. |
| HTTP 401 / "invalid token" | the service's `tokens list` (ids and expiry only) | Token expired or revoked, or the wrong service's token (`df_` vs `nf_` vs `eh_` are not interchangeable). The person decides the renewal; never print the token. |
| HTTP 429 `too_many_failures` / lockout | audit: `eventhub tokens audit` (and the feeder's) | 10 failed attempts per address per minute lock every token route for that address, even a valid token. It clears in about a minute (the counter is in memory; a restart also resets it). Find the client sending a bad token (a stale MCP or waker token) and fix that; do not rotate tokens. |
| HTTP 429 rate limit | the response and `Retry-After` | 120 requests a minute per token (600 for a publish token). Slow the client; batch (`get_many_bars`). |
| Expired token (waker stops, MCP tool errors) | `deploy/tokencheck.sh --within-days 0`; `finndaemon-waker` journal | Report which file and the creation command; the person approves; renew with `tokens rotate` or remove the file and `tokens create NAME --ttl N --file PATH`. Restart the waker afterwards. |
| `FATAL: password authentication failed` / `role does not exist` / `permission denied for table` | the service journal (the message names the role, not the password); `sudo -u postgres psql -Atc '\du'` | The DSN file under `secrets/` and the role are out of step, or the grants are missing. Re-run the project's DBA script as the PostgreSQL superuser (person's approval); never `ALTER ROLE` by hand with a typed password in argv. |
| `extension "timescaledb" is not available` | `sudo -u postgres psql -Atc "select * from pg_available_extensions where name='timescaledb'"` | The TimescaleDB package is not installed or `shared_preload_libraries` lacks it (needs a restart, the person's decision). |
| Waker idle, nothing wakes | `analysts waker status`, `waker audit --limit 20` | Not an error: unset politics mean NOTHING WAKES (the status names which are unset). `skipped` rows give the reason (`paused`, `unset:...`, `max_wakes_per_hour`, `max_daily_cost_usd`, `lens_unreadable`). |
| Launcher fails (`failed`, `abandoned`) | `waker audit`; run `DATA/opencode/run-analyst.sh < /dev/null` as `finndaemon` by hand only with the person's yes | `opencode` not found for the service user (npm global install, PATH), key file unreadable (mode, owner), endpoint unreachable, or a state directory not writable under `ProtectSystem=strict` (state lives in `DATA/opencode/state`). |
| OpenCode lists no MCP tools | start the session as `finndaemon`; `python3 -m json.tool DATA/opencode/opencode.json` | The session was started in another directory (the config is read from its folder), the `mcp` extra is missing in a venv, or a token file is unreadable by the account running OpenCode. |
| Backup unit failed | `journalctl -u finndaemon-backup -e --no-pager` | Disk full, `<backup dir>` not writable by `finndaemon`, or the off-box command failing (its text is in `/opt/FinnDaemon/etc/offbox.cmd`; do not print it, read its exit status). |
| `setup.sh` refuses a step | its message | It is protecting something (an existing token file, an edited config, an unapproved `sudo`). Read it to the person; do not force. |

## After the deployment

Record for the person: versions installed, the models chosen per slot, the limits and cost cap, the backup target and last backup time, the
token expiry dates (ids and dates only), and the open items you could not verify. Do not write secrets into that record.
