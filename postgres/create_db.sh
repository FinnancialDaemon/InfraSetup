#!/usr/bin/env bash
# File: create_db.sh
# Description: Roles, databases, extension, schemas, privileges and
# secret files for the feeders (prompt-db-setup.md, step 4).
# Run as root (sudo). Idempotent; existing passwords are reused.
set -euo pipefail

FEED_USER="${FEED_USER:-${SUDO_USER:-$USER}}"
DB_NAME=marketdata
TEST_DB_NAME=marketdata_test
HOME_DIR="$(getent passwd "$FEED_USER" | cut -d: -f6)"
[ -n "$HOME_DIR" ] || { echo "unknown user $FEED_USER" >&2; exit 1; }

pg() { sudo -u postgres psql -X -qAt -v ON_ERROR_STOP=1 "$@"; }

# role -> secret file holding its password (first DSN of the role)
declare -A PWFILE=(
  [newsfeeder]="$HOME_DIR/.newsfeeder/secrets/pg.dsn"
  [datafeeder]="$HOME_DIR/.datafeeder/secrets/pg.dsn"
  [marketdata_read]="$HOME_DIR/.marketdata/secrets/read.dsn"
  [marketdata_owner]="$HOME_DIR/.marketdata/secrets/owner.dsn"
)

mkdir_secret() {
  install -d -m 700 -o "$FEED_USER" -g "$FEED_USER" \
    "$(dirname "$(dirname "$1")")" "$(dirname "$1")"
}

declare -A PW
for role in "${!PWFILE[@]}"; do
  f="${PWFILE[$role]}"
  if [ -s "$f" ]; then
    PW[$role]="$(sed -E 's#^postgresql://[^:]*:([^@]*)@.*#\1#' "$f")"
  else
    PW[$role]="$(openssl rand -hex 16)"
  fi
  # password goes through stdin, never argv or the terminal
  pg -v role="$role" -v pw="${PW[$role]}" <<'SQL'
SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'role') AS ex
\gset
\if :ex
  ALTER ROLE :"role" LOGIN NOSUPERUSER NOCREATEROLE NOCREATEDB
    PASSWORD :'pw';
\else
  CREATE ROLE :"role" LOGIN NOSUPERUSER NOCREATEROLE NOCREATEDB
    PASSWORD :'pw';
\endif
SQL
done

for db in "$DB_NAME" "$TEST_DB_NAME"; do
  if [ "$(pg -c "SELECT 1 FROM pg_database WHERE datname='$db'")" != 1 ]
  then
    pg -c "CREATE DATABASE $db OWNER marketdata_owner ENCODING 'UTF8'
           TEMPLATE template0 LC_COLLATE 'C.UTF-8' LC_CTYPE 'C.UTF-8'"
  fi
  pg -d "$db" <<SQL
CREATE EXTENSION IF NOT EXISTS timescaledb;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON DATABASE $db FROM PUBLIC;
GRANT CONNECT ON DATABASE $db TO newsfeeder, datafeeder,
    marketdata_read;
-- USAGE only (no CREATE): the TimescaleDB functions live in public
GRANT USAGE ON SCHEMA public TO newsfeeder, datafeeder,
    marketdata_read;
CREATE SCHEMA IF NOT EXISTS news AUTHORIZATION newsfeeder;
CREATE SCHEMA IF NOT EXISTS market AUTHORIZATION datafeeder;
GRANT USAGE ON SCHEMA news, market TO marketdata_read;
ALTER DEFAULT PRIVILEGES FOR ROLE newsfeeder IN SCHEMA news
    GRANT SELECT ON TABLES TO marketdata_read;
ALTER DEFAULT PRIVILEGES FOR ROLE datafeeder IN SCHEMA market
    GRANT SELECT ON TABLES TO marketdata_read;
SQL
done

write_dsn() { # file role db
  mkdir_secret "$1"
  umask 177
  printf 'postgresql://%s:%s@localhost:5432/%s\n' \
    "$2" "${PW[$2]}" "$3" > "$1.tmp"
  mv "$1.tmp" "$1"
  chown "$FEED_USER:$FEED_USER" "$1"
  chmod 600 "$1"
}

H="$HOME_DIR"
write_dsn "$H/.newsfeeder/secrets/pg.dsn" newsfeeder "$DB_NAME"
write_dsn "$H/.newsfeeder/secrets/pg_test.dsn" newsfeeder "$TEST_DB_NAME"
write_dsn "$H/.datafeeder/secrets/pg.dsn" datafeeder "$DB_NAME"
write_dsn "$H/.datafeeder/secrets/pg_test.dsn" datafeeder "$TEST_DB_NAME"
write_dsn "$H/.marketdata/secrets/read.dsn" marketdata_read "$DB_NAME"
write_dsn "$H/.marketdata/secrets/owner.dsn" marketdata_owner "$DB_NAME"
echo "create_db.sh done"
