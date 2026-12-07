-- Desk (S12): DBA script that creates the PostgreSQL database `desk` and the three roles the Desk connects as. Idempotent.
-- Accepted by the owner 2026-12-06 (DB role script lives in InfraSetup). It makes NO table and NO table grant: the Desk owns its DDL
-- (src/desk/ddl.py: tables, row-level security and the per-role grants). Role names are those of that DDL: desk_intake, desk_run; desk_owner owns the tables.
--
--   psql -X -U postgres -d postgres -v dbname=desk -v owner_role=desk_owner -v intake_role=desk_intake -v run_role=desk_run -v set_password=1 -f deploy/desk_create_pg_roles.sql
--
-- Variables: dbname, owner_role, intake_role, run_role (all required); set_password (optional): ask each role's password at psql's hidden prompt
-- (never a variable, a file or an argument); connlimit (optional, default 10).
\set ON_ERROR_STOP on
\set QUIET on
\if :{?dbname}
\else
  \echo 'error: pass -v dbname=NAME'
  \quit
\endif
\if :{?owner_role}
\else
  \echo 'error: pass -v owner_role=NAME'
  \quit
\endif
\if :{?intake_role}
\else
  \echo 'error: pass -v intake_role=NAME'
  \quit
\endif
\if :{?run_role}
\else
  \echo 'error: pass -v run_role=NAME'
  \quit
\endif
\if :{?connlimit}
\else
  \set connlimit 10
\endif

SELECT format('CREATE ROLE %I', r) FROM (VALUES (:'owner_role'), (:'intake_role'), (:'run_role')) AS v(r)
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) \gexec
SELECT format('ALTER ROLE %I WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS CONNECTION LIMIT %s', r, (:'connlimit')::int)
  FROM (VALUES (:'owner_role'), (:'intake_role'), (:'run_role')) AS v(r) \gexec
SELECT format('CREATE DATABASE %I OWNER %I', :'dbname', :'owner_role')
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'dbname') \gexec
SELECT format('REVOKE ALL ON DATABASE %I FROM PUBLIC', :'dbname') \gexec
SELECT format('GRANT CONNECT ON DATABASE %I TO %I, %I, %I', :'dbname', :'owner_role', :'intake_role', :'run_role') \gexec

\connect :dbname
-- schema rights only: the owner makes the tables (PostgreSQL 15 and later withhold CREATE on public); the other two may use the schema
SELECT format('GRANT USAGE, CREATE ON SCHEMA public TO %I', :'owner_role') \gexec
SELECT format('GRANT USAGE ON SCHEMA public TO %I, %I', :'intake_role', :'run_role') \gexec

\if :{?set_password}
  \password :owner_role
  \password :intake_role
  \password :run_role
\endif
\unset QUIET
