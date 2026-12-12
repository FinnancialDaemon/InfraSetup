#!/usr/bin/env python3
"""Generated database passwords for the installer (--generate-passwords). Standard library only.

    pwgen.py gen                      print one random password (32 URL-safe characters) on stdout
    printf '%s' "$pw" | pwgen.py alter ROLE
                                      read the password on STDIN, print `ALTER ROLE "ROLE" PASSWORD '<SCRAM-SHA-256 verifier>';`
                                      on stdout, for psql's stdin. The server only ever sees the verifier (what psql's \\password sends too),
                                      never the clear password, so it cannot reach a statement log.

The password is never an argument and is never printed by `alter`. ROLE must be a plain lowercase name ([a-z_][a-z0-9_]*)."""
import base64
import hashlib
import hmac
import os
import re
import secrets
import sys

ITER = 4096   # PostgreSQL's default scram_iterations


def verifier(password, salt=None, iterations=ITER):
    salt = salt if salt is not None else os.urandom(16)
    salted = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations)
    client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
    stored_key = hashlib.sha256(client_key).digest()
    server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
    b64 = lambda b: base64.b64encode(b).decode("ascii")
    return "SCRAM-SHA-256$%d:%s$%s:%s" % (iterations, b64(salt), b64(stored_key), b64(server_key))


def main(argv):
    if argv == ["gen"]:
        print(secrets.token_urlsafe(24))
        return 0
    if len(argv) == 2 and argv[0] == "alter":
        role = argv[1]
        if not re.fullmatch(r"[a-z_][a-z0-9_]*", role):
            sys.stderr.write("error: role name must match [a-z_][a-z0-9_]*\n")
            return 2
        pw = sys.stdin.read().rstrip("\n")
        if not pw:
            sys.stderr.write("error: no password on stdin\n")
            return 1
        print("ALTER ROLE \"%s\" PASSWORD '%s';" % (role, verifier(pw)))
        return 0
    sys.stderr.write(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
