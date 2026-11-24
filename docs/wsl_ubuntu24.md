# WSL Ubuntu 24.04: the whole stack on a Windows machine

A user-level install (the `wsl` profile of `setup.sh`): no service account, no systemd units, everything under your Linux home, PostgreSQL **on demand**.

> **Honest status.** None of this has been run on a real WSL. It is covered by tests with stubs (`tests/test_stack.sh`: fake `/proc/version`, fake systemd
> runtime, stub `sudo`, `apt-get`, `service`, `pg_ctlcluster`, `crontab`) and by a repeatable container check (`tests/docker_ubuntu24.sh`, which needs a running
> Docker daemon and was not run either). Expect to find small things on the first real run and read every `--dry-run` line before you approve it.
> Getting the `claude` and `agy` programs is your own step: this installer does not install, update or log in to either.

## 0. Before you start

- Windows 11 (or 10 22H2) with WSL 2 and an **Ubuntu 24.04** distribution (`wsl.exe --install -d Ubuntu-24.04`, from Windows).
- Work in the Linux file system: your home (`/home/you/...`). **Never under `/mnt/c/...`**: Windows drives are mounted with mode `0777`, so the
  600-mode token checks fail, and it is slow. `setup.sh` refuses any checkout or home under `/mnt/` on WSL.
- Clone this repository inside Linux (`git clone ... ~/FinnancialDaemon/InfraSetup`). If Git for Windows converted line endings, scripts fail with `bash\r`:
  this repository pins LF in `.gitattributes`; add the same file to the other repositories (below).

## 1. systemd (recommended, optional)

systemd is what makes `systemctl`, `service` and cron behave like on a server. WSL starts it only if **you** say so. `setup.sh` and `bin/findaemon check` only report it; they never edit `/etc/wsl.conf`.

```
cat /etc/wsl.conf            # look first
```
To turn it on, add these two lines yourself (`sudo nano /etc/wsl.conf`):
```
[boot]
systemd=true
```
then, in Windows (PowerShell or cmd): `wsl.exe --shutdown`, and open Ubuntu again. Check: `ls /run/systemd/system` exists.

Without systemd everything still works: PostgreSQL and cron are started with `service` (and the install says so).

## 2. Cron and the WSL virtual machine

cron does not start by itself after the distribution starts: `sudo service cron start` (no systemd) or `sudo systemctl start cron` (systemd). More important: **WSL's virtual machine
stops when idle**, and cron stops with it, so a cron line runs only while some WSL process or window keeps the VM alive. If you want the daily job to run when no Ubuntu window is open, use the Windows
Task Scheduler instead of (or as well as) cron: a task whose action runs
```
wsl.exe -d Ubuntu -- /home/YOU/.analysts/bin/daily_after_close.sh
```
(it starts the VM). Pick the time yourself; the installer has no default.

## 3. PostgreSQL on demand

Nothing starts PostgreSQL at boot, login, or from a job. You start it when you work:

```
bin/findaemon pg start      # sudo pg_ctlcluster 16 main start (or sudo service postgresql start); says it needs sudo, prints the command
bin/findaemon pg status
bin/findaemon pg stop
```
Backends (detected, or `--backend`): a Debian cluster (`pg_ctlcluster`), `service`, `systemctl start` (never `enable`), or a cluster you own: `bin/findaemon pg init` makes `~/.pgdata`
(socket in `~/.pgsock`, localhost only) and then start/stop need **no sudo**. `setup.sh --pg-user-cluster` selects it. Details: README, *PostgreSQL on demand*.

Two limits of that cluster. (1) **Port**: it listens on `localhost:5432` by default; when a system PostgreSQL already answers there the installer refuses with a message, and `--pg-port 5433` (any free port) moves the cluster; the port is passed to the DSNs, the role creation, `launchers.env` (`PGHOST`/`PGPORT`) and `bin/findaemon check`. Whether the cluster runs is asked on its own socket, never on TCP. (2) **Socket path length**: a unix socket path must stay under 100 characters, so `~/.pgsock/.s.PGSQL.5432` needs a short enough home; a long one is refused with a clear message and `--pg-sock-dir DIR` (e.g. `/tmp/pg-me`) chooses another folder.

## 4. Install, step by step

```
cd ~/FinnancialDaemon/InfraSetup
./setup.sh --dry-run --postgres install --registrar-seed-examples          # WSL is detected, the wsl profile is chosen and said; read every line
./setup.sh --postgres install --approve-sudo                                # the apt step needs sudo: read the list first, then approve
```
What the `wsl` profile does, in order, each sudo step listed and asked first (`--yes` alone is refused; `--approve-sudo` after you read the dry run):

1. apt: `ca-certificates curl gnupg git python3 python3.12 python3.12-venv cron`, and with `--postgres install` `postgresql-16 postgresql-client-16` (the Ubuntu 24.04 archive's
   own version; `--pg-version 17` adds the PGDG repository, shown and approved). No `libpq-dev`: the Registrar's pinned `psycopg[binary]` carries its own client library.
2. PostgreSQL is stopped again after apt installs it (and, with systemd, disabled at boot) unless you pass `--postgres-boot`; it is started once for the roles by `bin/findaemon pg start`.
   For the Registrar's role script the installer also creates a PostgreSQL **SUPERUSER** role named after **you** (shown in the plan; peer authentication over the local socket, no password). It is **permanent**: the installer never removes or narrows it. Skip it by not installing the Registrar, or use `--pg-user-cluster` (your own cluster, no system role). Afterwards narrow it with `sudo -u postgres psql -c 'ALTER ROLE <you> NOSUPERUSER'` or drop it with `sudo -u postgres psql -c 'DROP ROLE <you>'` (a later run of the installer creates it again while the Registrar is installed).
   When PostgreSQL was already installed (not made by this run) its boot behaviour is left untouched: nothing is stopped or disabled.
3. The feeders, EventHub, Analysts, Registrar and trading, each by its own `install.sh`/`setup.sh`; tokens by each owner's own CLI, mode 600, never printed.
4. The Analysts launchers (`~/.analysts/bin`), `~/.analysts/config/launchers.env`, links in `~/.local/bin`, the Operator workspace, and (only with `--daily-cron "SPEC"`) one cron line. See README, *Install everything*.
5. A WSL report (read-only): systemd, `/mnt` paths, cron, CRLF, localhost, with the exact fix for every WARN.

Homes: Analysts `~/.analysts`, Registrar `~/.registrar`, feeders `~/.findaemon`, trading `~/.trading`, checkouts `~/FinnancialDaemon` and `~/agentic_trading`.

## 5. Line endings: `.gitattributes` in every repository

This repository ships `.gitattributes`:
```
*.sh text eol=lf
*.py text eol=lf
*.md text
```
Copy the same three lines into a `.gitattributes` at the top of **DataFeeder, NewsFeeder, EventHub, Analysts, Registrar and agentic_trading** (this task did not touch those repositories), commit it there, and re-clone or
`git rm --cached -r . && git reset --hard` if a checkout already has CRLF. `bin/findaemon check` names the checkouts that lack `eol=lf`.

## 6. Reaching the services

Everything listens on `127.0.0.1` (8701 news, 8703 data, 8704 events). Windows reaches them on `localhost` by default (`localhostForwarding`, on by default; the `.wslconfig` of Windows can change it). `findaemon check` warns when `localhost` does not resolve.

## 7. Your own decisions (never installed for you)

`setup.sh` prints the exact commands and runs none: the wake limits, a rule, the launchers (pointing at the installed scripts), the identities, the Lens, the `candidate_*` settings, the radar profile, the S7 models, budget and timeout in `launchers.env`
(empty until you decide, or until you pass `--analyst-model` and friends), and the cron time. The waker is started only once a launcher and a rule exist.

## 8. What is not covered

- A real WSL run (everything above), the real apt, the PGDG repository, `service`/`pg_ctlcluster` behaviour on WSL, Windows Task Scheduler, mirrored networking mode.
- Docker: `tests/docker_ubuntu24.sh` exists and is gated on a running daemon; it was not run.
- Getting, updating and logging in to `claude` and `agy`.
