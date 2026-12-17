#!/usr/bin/env bash
# File: configure.sh
# Description: Tune and configure postgresql.conf and pg_hba.conf,
# enable and restart the service (prompt-db-setup.md, step 3).
# Run as root (sudo). Safe to re-run.
set -euo pipefail

PG_VERSION=17
CONF_DIR="/etc/postgresql/${PG_VERSION}/main"
CONF="$CONF_DIR/postgresql.conf"
HBA="$CONF_DIR/pg_hba.conf"

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
[ -f "$CONF" ] || { echo "missing $CONF" >&2; exit 1; }

# Keep the originals, once.
[ -f "$CONF.orig" ] || cp -p "$CONF" "$CONF.orig"
[ -f "$HBA.orig" ] || cp -p "$HBA" "$HBA.orig"

# 1. timescaledb-tune (edits postgresql.conf, keeps its own backup).
before="$(mktemp)"
cp "$CONF" "$before"
timescaledb-tune --quiet --yes --conf-path "$CONF"
echo "settings changed by timescaledb-tune:"
diff "$before" "$CONF" | grep '^[<>]' || echo "  (none)"
rm -f "$before"

# 2. Required values: replace an active line or append.
set_conf() { # key value
  local key="$1" val="$2"
  if grep -qE "^[[:space:]]*${key}[[:space:]]*=" "$CONF"; then
    sed -i -E "s|^[[:space:]]*${key}[[:space:]]*=.*|${key} = ${val}|" \
      "$CONF"
  else
    echo "${key} = ${val}" >> "$CONF"
  fi
}
set_conf shared_preload_libraries "'timescaledb'"
set_conf listen_addresses "'localhost'"
set_conf timezone "'UTC'"
set_conf log_timezone "'UTC'"
set_conf password_encryption "'scram-sha-256'"
set_conf timescaledb.license "'timescale'"
set_conf timescaledb.telemetry_level "'off'"

# 3. pg_hba.conf: peer for postgres, scram over loopback, no trust.
cat > "$HBA" <<'HBA_EOF'
# File: pg_hba.conf
# Description: Managed by InfraSetup/postgres/configure.sh.
local   all   postgres                          peer
host    all   all        127.0.0.1/32           scram-sha-256
host    all   all        ::1/128                scram-sha-256
HBA_EOF
chown postgres:postgres "$HBA"
chmod 640 "$HBA"
if grep -qw trust "$HBA"; then echo "trust line found" >&2; exit 1; fi

# 4. Enable at boot, restart, confirm.
systemctl enable postgresql
systemctl restart postgresql
sleep 2
systemctl is-active postgresql
pg_lsclusters
sudo -u postgres psql -Atc "show shared_preload_libraries" \
  -c "show listen_addresses" -c "show timescaledb.license"
echo "configure.sh done"
