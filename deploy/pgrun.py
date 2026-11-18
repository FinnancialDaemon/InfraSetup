#!/usr/bin/env python3
"""Run a command with a PostgreSQL connection taken from a private DSN file, without the DSN or password ever
appearing in an argument list, in output or in an error.

    pgrun.py [--pg-env] [--dsn-env NAME] [--var NAME | --export-all] [--require-db-suffix SUF] [--print-dbname] DSN_FILE -- COMMAND [ARG...]

  --pg-env               export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE for COMMAND (psql, pg_dump)
  --dsn-env NAME         export the whole DSN as environment variable NAME (the feeders' *_TEST_PG_DSN)
  --require-db-suffix S  refuse unless the database name ends with S (e.g. _test), before anything runs
  --print-dbname         print only the database name (no command); never the DSN
  --var NAME             DSN_FILE is a KEY=VALUE file (the Registrar's db.env): use the DSN of variable NAME
  --export-all           DSN_FILE is a KEY=VALUE file of DSNs: export every variable for COMMAND (the Registrar's
                         REGISTRAR_TEST_*_DSN); with --require-db-suffix EVERY database must end with it

The DSN file must be mode 600 (or stricter) and owned by the caller. Standard library only."""
import os
import stat
import sys
import urllib.parse as up


def load_env(path):
    st = os.stat(path)
    if st.st_mode & 0o077:
        raise SystemExit("error: %s must be mode 600" % path)
    out = {}
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                k, _, v = line.partition("=")
                out[k.strip()] = v.strip()
    return out


def check(path, dsn):
    u = up.urlsplit(dsn)
    if u.scheme not in ("postgresql", "postgres") or not u.hostname:
        raise SystemExit("error: %s does not hold a postgresql:// connection string" % path)
    return dsn, u


def load(path, var=None):
    if var:
        vals = load_env(path)
        if var not in vals:
            raise SystemExit("error: %s has no variable %s" % (path, var))
        return check(path, vals[var])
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
    pg_env, dsn_env, suffix, printdb, var, export_all = False, None, None, False, None, False
    i = 0
    while i < len(argv) and argv[i].startswith("--") and argv[i] != "--":
        a = argv[i]
        if a == "--pg-env":
            pg_env = True
        elif a == "--print-dbname":
            printdb = True
        elif a == "--export-all":
            export_all = True
        elif a in ("--dsn-env", "--require-db-suffix", "--var") and i + 1 < len(argv):
            i += 1
            if a == "--dsn-env":
                dsn_env = argv[i]
            elif a == "--var":
                var = argv[i]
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
    if export_all:
        if not rest or rest[0] != "--" or len(rest) < 2:
            sys.stderr.write(__doc__)
            return 2
        vals = load_env(path)
        if not vals:
            raise SystemExit("error: %s holds no variables" % path)
        for k, v in vals.items():
            _, uu = check(path, v)
            if suffix and not up.unquote(uu.path.lstrip("/")).endswith(suffix):
                raise SystemExit("error: refusing: %s in %s does not point at a database ending with %s" % (k, path, suffix))
        env = dict(os.environ)
        env.update(vals)
        try:
            os.execvpe(rest[1], rest[1:], env)
        except OSError as e:
            sys.stderr.write("error: cannot run %s: %s\n" % (rest[1], e.strerror))
            return 127
    dsn, u = load(path, var)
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
