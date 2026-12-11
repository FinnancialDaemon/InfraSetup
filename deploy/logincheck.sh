#!/usr/bin/env bash
# logincheck.sh: say whether the Analyst and Counsel programs are logged in for this user. Read-only; it handles no credential,
# shows nothing the programs print (it holds the account) and always exits 0.
say() { printf '   %s\n' "$*"; }
if ! command -v claude >/dev/null 2>&1; then say "claude: not found (install it, then: claude auth login)"
elif claude auth status </dev/null >/dev/null 2>&1; then say "claude: logged in"
else say "claude: not logged in (or this version cannot tell). Run: claude auth login"; fi
# agy has no status command, and running a prompt to find out could open a browser sign-in
if command -v agy >/dev/null 2>&1; then say "agy: installed; login not checked (it has no status command). If you have not signed in, run: agy login"
else say "agy: not found (install it, then: agy login)"; fi
exit 0
