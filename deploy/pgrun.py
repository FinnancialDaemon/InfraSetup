#!/usr/bin/env python3
"""Run a command with a PostgreSQL connection taken from a private DSN file, without the DSN or password ever
appearing in an argument list, in output or in an error.

    pgrun.py [--pg-env] [--dsn-env NAME] [--require-db-suffix SUF] [--print-dbname] DSN_FILE -- COMMAND [ARG...]

  --pg-env               export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE for COMMAND (psql, pg_dump)
  --dsn-env NAME         export the whole DSN as environment variable NAME (the feeders' *_TEST_PG_DSN)
  --require-db-suffix S  refuse unless the database name ends with S (e.g. _test), before anything runs
  --print-dbname         print only the database name (no command); never the DSN

The DSN file must be mode 600 (or stricter) and owned by the caller. Standard library only."""
import os
import stat
import sys
import urllib.parse as up


def load(path):
    st = os.stat(path)
    if st.st_mode & 0o077:
        raise SystemExit("error: %s must be mode 600" % path)
    with open(path) as f:
        dsn = f.read().strip()
    u = up.urlsplit(dsn)
    if u.scheme not in ("postgresql", "postgres") or not u.hostname:
        raise SystemExit("error: %s does not hold a postgresql:// connection string" % path)
    return dsn, u


def main(argv):
    pg_env, dsn_env, suffix, printdb = False, None, None, False
    i = 0
    while i < len(argv) and argv[i].startswith("--") and argv[i] != "--":
        a = argv[i]
        if a == "--pg-env":
            pg_env = True
        elif a == "--print-dbname":
            printdb = True
        elif a in ("--dsn-env", "--require-db-suffix") and i + 1 < len(argv):
            i += 1
            if a == "--dsn-env":
                dsn_env = argv[i]
            else:
                suffix = argv[i]
        else:
            sys.stderr.write(__doc__)
            return 2
        i += 1
    if i >= len(argv):
        sys.stderr.write(__doc__)
        return 2
    path = argv[i]
    rest = argv[i + 1:]
    dsn, u = load(path)
    db = up.unquote(u.path.lstrip("/"))
    if suffix and not db.endswith(suffix):
        raise SystemExit("error: refusing: the database in %s does not end with %s" % (path, suffix))
    if printdb:
        print(db)
        return 0
    if not rest or rest[0] != "--" or len(rest) < 2:
        sys.stderr.write(__doc__)
        return 2
    env = dict(os.environ)
    if pg_env:
        env.update(PGHOST=u.hostname, PGPORT=str(u.port or 5432), PGDATABASE=db,
                   PGUSER=up.unquote(u.username or ""), PGPASSWORD=up.unquote(u.password or ""))
    if dsn_env:
        env[dsn_env] = dsn
    try:
        os.execvpe(rest[1], rest[1:], env)
    except OSError as e:
        sys.stderr.write("error: cannot run %s: %s\n" % (rest[1], e.strerror))
        return 127


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
