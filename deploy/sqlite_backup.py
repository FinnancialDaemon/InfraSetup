#!/usr/bin/env python3
"""Online backup of one SQLite database with the sqlite3 backup API (never a file copy), then an integrity check.

    sqlite_backup.py SOURCE DEST          DEST must not exist; it is created with mode 600
    sqlite_backup.py --check FILE         integrity_check only

Standard library only (works with the system python3 on Ubuntu). Prints no data. Exit 0 ok, 1 failure."""
import os
import sqlite3
import sys


def connect_for_read(path):
    """Read-only when SQLite allows it; a WAL database that was closed cleanly has no -shm file and needs a normal open
    (the connection only reads)."""
    try:
        con = sqlite3.connect("file:%s?mode=ro" % path, uri=True, timeout=30)
        con.execute("SELECT count(*) FROM sqlite_master").fetchone()
        return con
    except sqlite3.OperationalError:
        return sqlite3.connect(path, timeout=30)


def check(path):
    con = connect_for_read(path)
    try:
        row = con.execute("PRAGMA integrity_check").fetchone()
    finally:
        con.close()
    return row is not None and row[0] == "ok"


def backup(src, dst):
    if not os.path.isfile(src):
        raise SystemExit("error: no such database: %s" % src)
    if os.path.exists(dst):
        raise SystemExit("error: destination exists, refusing to overwrite: %s" % dst)
    fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    os.close(fd)
    s = connect_for_read(src)
    d = sqlite3.connect(dst)
    try:
        s.backup(d)
        d.commit()
        d.execute("PRAGMA journal_mode=DELETE")   # a single clean file: no -wal/-shm next to the copy
    finally:
        d.close()
        s.close()
    # SQLite can leave an empty -shm (and an empty -wal) beside the copy it just wrote: our own scratch files, never data
    for ext in ("-shm", "-wal"):
        extra = dst + ext
        if os.path.isfile(extra) and (ext == "-shm" or os.path.getsize(extra) == 0):
            os.unlink(extra)
    os.chmod(dst, 0o600)
    if not check(dst):
        raise SystemExit("error: integrity check failed on the copy of %s" % src)


def main(argv):
    try:
        if len(argv) == 2 and argv[0] == "--check":
            return 0 if check(argv[1]) else 1
        if len(argv) == 2:
            backup(argv[0], argv[1])
            return 0
    except sqlite3.Error as e:
        sys.stderr.write("error: sqlite: %s\n" % e)
        return 1
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
