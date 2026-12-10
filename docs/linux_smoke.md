# Linux smoke checklist

Everything below could **not** be tested on the macOS development machine (stubs and lint only). Run it on the real server after `./setup.sh --profile server`.
Tick each line; a failure goes into the troubleshooting table of `docs/deploy_ubuntu.md`. No command here prints a secret.

```
# 1. platform
lsb_release -rs                                   # 22.04 or 24.04
python3.12 --version
systemd-analyze --version | head -1               # RestartSteps= needs >= 254; the units work without it

# 2. units lint (the test suite skipped this off Linux)
cd /opt/FinnDaemon/lib/InfraSetup
systemd-analyze verify /etc/systemd/system/finndaemon*.service /etc/systemd/system/finndaemon*.timer /etc/systemd/system/finndaemon.target
systemd-analyze security finndaemon-eventhub finndaemon-datafeeder finndaemon-newsfeeder finndaemon-waker | tail -n 12   # informational scores

# 3. services
systemctl is-active finndaemon-eventhub finndaemon-datafeeder finndaemon-newsfeeder finndaemon-waker   # four times "active"
systemctl list-timers 'finndaemon-*'
ss -ltnp | grep -E ':(8701|8703|8704|5432)\b'      # every line must show 127.0.0.1 or [::1]; nothing on 0.0.0.0
sudo -u finndaemon curl -s -m 5 https://example.com -o /dev/null -w '%{http_code}\n'   # waker/feeders: reachable (expected 200); eventhub is the loopback-only one:
sudo systemd-run --pty -p User=finndaemon -p IPAddressDeny=any -p IPAddressAllow=localhost curl -s -m 5 -o /dev/null -w '%{http_code}\n' https://example.com   # expect failure (000), proves the directive

# 4. sandbox really applied
systemctl show finndaemon-eventhub -p NoNewPrivileges -p ProtectSystem -p ProtectHome -p IPAddressDeny -p User
sudo -u finndaemon test -w /opt/FinnDaemon/lib/EventHub && echo "BAD: code is writable by the service"   # expect no output
sudo -u finndaemon test -r /opt/FinnDaemon/var/eventhub/secrets && echo ok-readable-by-owner
test -r /opt/FinnDaemon/var/eventhub/secrets && echo "BAD: readable by you" ; true                  # you are not finndaemon: expect no output

# 5. PostgreSQL and TimescaleDB
sudo -u postgres psql -Atc "show listen_addresses; show shared_preload_libraries"                  # localhost ; ...timescaledb...
sudo -u postgres psql -Atc "select rolname,rolsuper,rolcreatedb,rolcreaterole,rolconnlimit from pg_roles where rolname in ('datafeeder','newsfeeder')"   # f|f|f
sudo -u postgres psql -d datafeeder -Atc "select extname from pg_extension where extname='timescaledb'"
sudo -u postgres psql -d datafeeder_test -Atc "select extname from pg_extension where extname='timescaledb'"
./setup.sh --verify                               # services, health, roles, and the Postgres + Timescale test suites on <db>_test (counts printed)

# 6. backup and restore
sudo systemctl start finndaemon-backup && journalctl -u finndaemon-backup -n 20 --no-pager
ls -l /srv/finndaemon-backup/*/                    # folders drwx------, files -rw-------
( cd "$(ls -d /srv/finndaemon-backup/2*Z | tail -n1)" && sha256sum -c MANIFEST.sha256 )
# restore drill on a COPY (never on live data): restore.sh --snapshot SNAP --home /tmp/restore-drill --db <relpath> --yes   (make /tmp/restore-drill/<dir> first)
sudo systemctl start finndaemon-tokencheck && journalctl -u finndaemon-tokencheck -n 5 --no-pager   # only if installed

# 6b. Registrar (PostgreSQL only; no unit)
sudo -u postgres psql -Atc "select rolname,rolsuper,rolcreatedb,rolcreaterole,rolreplication,rolbypassrls from pg_roles where rolname in ('registrar_owner','registrar_app','registrar_ro','predictor_app','registrar_release')"   # five rows, all f
sudo -u finndaemon env REGISTRAR_HOME=/opt/FinnDaemon/var/registrar /opt/FinnDaemon/lib/Registrar/.venv/bin/registrar doctor   # no FAIL
sudo stat -c '%a %U %n' /opt/FinnDaemon/var/registrar/secrets/*                                     # 600 finndaemon for db.env, release.env, test.env, datafeeder.token
sudo -u finndaemon /opt/FinnDaemon/lib/Registrar/.venv/bin/pip list 2>/dev/null | grep -i psycopg          # psycopg 3.3.8 (pinned)
ls /srv/finndaemon-backup/$(ls /srv/finndaemon-backup | tail -n1)/postgres/ | grep registrar.dump     # present, and first in the backup output
bin/finndaemon status registrar                                                                       # doctor ok (or WARN)
# restore drill: pg_restore the dump into a scratch database as in docs/deploy_ubuntu.md section 10, then point registrar doctor at it

# 7. the off-box command (if any): run the backup unit and check the remote
# 8. reboot test: sudo reboot; then repeat steps 3 and 5 (units are enabled, PostgreSQL first)
# 9. waker: sudo -u finndaemon /opt/FinnDaemon/lib/Analysts/.venv/bin/analysts --home /opt/FinnDaemon/var/analysts waker status   # lists what is unset; nothing wakes yet
```

Not verified anywhere yet: the Registrar steps against a real PostgreSQL and the real Registrar repository (role script through `\password`, `pip install -e .[test]`, migrate, doctor, the whole-database dump, pg_restore); whether the Predictor needs more than a read token; apt/PGDG/Timescale package names on a real 22.04 and 24.04; the deadsnakes path; `psql`'s `\password` prompt through `sudo -u postgres ... -f -`;
`ProtectHome=yes` with your launcher; whether each reader re-reads a rotated token; the off-box command; the backup unit's SQLite read access to WAL databases under `ProtectSystem=strict`.
