#!/usr/bin/env python3
"""Write PostgreSQL connection-string files (mode 600, never overwritten) from a password read on STDIN.

    printf '%s' "$password" | mkdsn.py --role ROLE [--host localhost] [--port 5432] --out FILE:DBNAME [--out FILE:DBNAME ...]
    printf '%s' "$password" | mkdsn.py --role ROLE ... --env-out FILE:VARNAME:DBNAME [--env-out ...]

--out writes one DSN per file. --env-out appends the line VARNAME=DSN to a KEY=VALUE file (the Registrar's secrets/db.env, one
variable per role): the file is created mode 600, a variable that is already there is kept, never replaced.
The password never appears in an argument list or in output; the name of a file that already exists is reported and kept
(exit 0). Standard library only."""
import os
import sys
import urllib.parse as up


def main(argv):
    role, host, port, outs, envouts = None, "localhost", "5432", [], []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a in ("--role", "--host", "--port", "--out", "--env-out") and i + 1 < len(argv):
            v = argv[i + 1]
            if a == "--role": role = v
            elif a == "--host": host = v
            elif a == "--port": port = v
            elif a == "--env-out": envouts.append(v)
            else: outs.append(v)
            i += 2
        else:
            sys.stderr.write(__doc__)
            return 2
    if not role or not (outs or envouts) or not port.isdigit():
        sys.stderr.write(__doc__)
        return 2
    pw = sys.stdin.read().rstrip("\n")
    if not pw:
        sys.stderr.write("error: no password on stdin\n")
        return 1
    for spec in outs:
        path, _, db = spec.rpartition(":")
        if not path or not db:
            sys.stderr.write("error: --out takes FILE:DBNAME\n")
            return 2
        dsn = "postgresql://%s:%s@%s:%s/%s\n" % (up.quote(role, safe=""), up.quote(pw, safe=""), host, port, up.quote(db, safe=""))
        try:
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            print("kept existing %s" % path)
            continue
        with os.fdopen(fd, "w") as f:
            f.write(dsn)
        print("wrote %s (mode 600, not shown)" % path)
    for spec in envouts:
        rest, _, db = spec.rpartition(":")
        path, _, var = rest.rpartition(":")
        if not path or not var or not db or not var.replace("_", "").isalnum():
            sys.stderr.write("error: --env-out takes FILE:VARNAME:DBNAME\n")
            return 2
        line = "%s=postgresql://%s:%s@%s:%s/%s\n" % (var, up.quote(role, safe=""), up.quote(pw, safe=""), host, port, up.quote(db, safe=""))
        prior = ""
        if os.path.exists(path):
            if os.stat(path).st_mode & 0o077:
                sys.stderr.write("error: %s must be mode 600\n" % path)
                return 1
            with open(path) as f:
                prior = f.read()
            if any(l.split("=", 1)[0].strip() == var for l in prior.splitlines() if "=" in l and not l.lstrip().startswith("#")):
                print("kept existing %s in %s" % (var, path))
                continue
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        with os.fdopen(fd, "a") as f:
            if prior and not prior.endswith("\n"):
                f.write("\n")
            f.write(line)
        print("wrote %s to %s (mode 600, not shown)" % (var, path))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
