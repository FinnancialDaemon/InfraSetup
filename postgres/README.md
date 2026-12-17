# PostgreSQL + TimescaleDB for the feeders

Spec: prompt-db-setup.md (plan-feeders.md, phase 2).

## create_db.sh
Roles (marketdata_owner, newsfeeder, datafeeder, marketdata_read),
databases marketdata and marketdata_test, timescaledb extension,
schemas news and market, privileges, and the six DSN secret files
(mode 600, directories 700). Idempotent: existing passwords are
reused, never overwritten.

    sudo FEED_USER=<user> ./create_db.sh

## Connect
    psql "$(cat ~/.marketdata/secrets/read.dsn)"

## Deviation from the prompt
USAGE on schema public is granted to the feeder and read roles
(no CREATE). Without it they cannot see the TimescaleDB functions
after REVOKE ALL ON SCHEMA public FROM PUBLIC.

## install_ubuntu.sh, configure.sh
Repositories+packages, then conf+hba+restart. Written from the prompt;
syntax-checked only (server was already set up). Run in order:

    sudo ./install_ubuntu.sh && sudo ./configure.sh && sudo ./create_db.sh
