#!/usr/bin/env bash
# File: install_ubuntu.sh
# Description: Add the PGDG and TimescaleDB apt repositories and
# install PostgreSQL 17 + TimescaleDB 2.x (prompt-db-setup.md, step 2).
# Run as root (sudo). Safe to re-run.
set -euo pipefail

PG_VERSION=17
PKGS=(postgresql-17 postgresql-client-17 timescaledb-2-postgresql-17
      timescaledb-tools python3.12-venv sqlite3)

[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

. /etc/os-release
case "${VERSION_ID:-}" in
  24.04) ;;
  22.04) echo "Ubuntu 22.04: ask before continuing" >&2; exit 1 ;;
  *) echo "unsupported OS: ${PRETTY_NAME:-unknown}" >&2; exit 1 ;;
esac

# Pre-flight: stop on any PostgreSQL that is not ours.
if command -v pg_lsclusters >/dev/null 2>&1; then
  other="$(pg_lsclusters --no-header | awk '$1 != 17 || $2 != "main"')"
  if [ -n "$other" ]; then
    echo "unexpected PostgreSQL cluster(s), stopping:" >&2
    echo "$other" >&2
    exit 1
  fi
fi
foreign="$(dpkg -l 'postgresql-[0-9]*' 2>/dev/null \
  | awk '/^ii/ {print $2}' | grep -v "^postgresql-${PG_VERSION}\$" || true)"
if [ -n "$foreign" ]; then
  echo "other PostgreSQL version installed, stopping: $foreign" >&2
  exit 1
fi

check_net() {
  if ! curl -fsSI --max-time 15 https://apt.postgresql.org >/dev/null
  then
    echo "no network. Check http_proxy / https_proxy and the apt" >&2
    echo "proxy config. Not changing any network settings." >&2
    exit 1
  fi
}

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y curl ca-certificates gnupg lsb-release \
  postgresql-common
check_net

# 1. PGDG repository (official script from postgresql-common).
/usr/share/postgresql-common/pgdg/apt.postgresql.org.sh -y

# 2. TimescaleDB repository (packagecloud). The official install page
# wins over this block if they differ; note it in the report.
KEYRING=/usr/share/keyrings/timescaledb.gpg
if [ ! -s "$KEYRING" ]; then
  curl -fsSL https://packagecloud.io/timescale/timescaledb/gpgkey \
    | gpg --dearmor -o "$KEYRING"
fi
CODENAME="$(lsb_release -c -s)"
echo "deb [signed-by=$KEYRING] \
https://packagecloud.io/timescale/timescaledb/ubuntu/ $CODENAME main" \
  > /etc/apt/sources.list.d/timescaledb.list

# 3. Packages.
apt-get update
apt-get install -y "${PKGS[@]}"

dpkg -l postgresql-17 timescaledb-2-postgresql-17 | awk '/^ii/'
echo "install_ubuntu.sh done"
