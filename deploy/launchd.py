#!/usr/bin/env python3
"""Render a launchd plist from one of our systemd service units (macOS mode A, design.md 4.14). Pure text conversion, writes one file.

  launchd.py render --unit X.service --label LABEL --code-dir DIR --home DIR --user NAME --out FILE [--timer X.timer --calendar EXPR]

A daemon (no --timer) gets KeepAlive. A job gets StartCalendarInterval converted EXACTLY from the owner's systemd calendar; only
`*-*-* HH:MM[:SS]` and `Mon..Fri *-*-* HH:MM[:SS]` (or a single weekday) are converted. Anything else is refused: no time is guessed.
"""
import argparse, plistlib, re, shlex, sys

DAYS = {"mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6, "sun": 0}


def calendar(expr):
    m = re.fullmatch(r"(?:(\w{3})(?:\.\.(\w{3}))? )?\*-\*-\* (\d{1,2}):(\d{2})(?::\d{2})?", expr.strip())
    if not m:
        raise SystemExit("launchd.py: cannot convert the calendar %r exactly; accepted shapes: '*-*-* HH:MM[:SS]' and 'Mon..Fri *-*-* HH:MM[:SS]' (or one weekday). Write the plist's StartCalendarInterval yourself." % expr)
    d1, d2, hh, mm = m.groups()
    if int(hh) > 23 or int(mm) > 59: raise SystemExit("launchd.py: %r is not a valid time of day" % expr)
    sec = re.search(r":(\d{2}):(\d{2})$", expr.strip())
    if sec and sec.group(2) != "00": raise SystemExit("launchd.py: %r has seconds, which launchd cannot honour; use HH:MM(:00)" % expr)
    base = {"Hour": int(hh), "Minute": int(mm)}
    if not d1:
        return base
    a = DAYS.get(d1.lower()); b = DAYS.get((d2 or d1).lower())
    if a is None or b is None:
        raise SystemExit("launchd.py: unknown weekday in %r" % expr)
    days, i = [], a
    while True:
        days.append(i)
        if i == b: break
        i = (i % 6) + 1 if i != 6 else 0
        if len(days) > 7: raise SystemExit("launchd.py: bad weekday range")
    return [dict(base, Weekday=x) for x in days]


def render(a):
    unit, envs = {}, {}
    for line in open(a.unit):
        line = line.strip()
        if "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1); unit.setdefault(k, v)
            if k == "Environment":   # Environment=KEY=VALUE (one assignment, optionally quoted); EnvironmentFile is handled below
                for tok in shlex.split(v):
                    if "=" in tok: ek, ev = tok.split("=", 1); envs[ek] = ev
    ex = unit.get("ExecStart")
    if not ex: raise SystemExit("launchd.py: no ExecStart in %s" % a.unit)
    sub = lambda s: s.replace("@CODE_DIR@", a.code_dir).replace("@FINNDAEMON_HOME@", a.home).replace("@SECRETS_DIR@", a.secrets_dir or "")
    env = {k: sub(v) for k, v in envs.items()}; env["FINNDAEMON_HOME"] = a.home
    d = {"Label": a.label, "UserName": a.user, "ProgramArguments": [sub(x) for x in shlex.split(ex)],
         "EnvironmentVariables": env, "WorkingDirectory": a.home}
    if a.log_dir:   # only for a user that can write there (the service user); others get none rather than a failing path
        d["StandardOutPath"] = d["StandardErrorPath"] = a.log_dir + "/" + a.label + ".log"
    envf = unit.get("EnvironmentFile")   # launchd has no EnvironmentFile: the same KEY=VALUE file is sourced by sh just before exec (never inlined in the plist)
    if envf:
        d["ProgramArguments"] = ["/bin/sh", "-c", 'set -a; . "$1"; shift; exec "$@"', "sh", sub(envf).lstrip("-")] + d["ProgramArguments"]
    if a.timer:
        if not a.calendar: raise SystemExit("launchd.py: a job needs --calendar (the owner's calendar)")
        d["StartCalendarInterval"] = calendar(a.calendar)
    else:
        d["KeepAlive"] = True; d["RunAtLoad"] = True
    with open(a.out, "wb") as f: plistlib.dump(d, f)


p = argparse.ArgumentParser(); p.add_argument("cmd", choices=["render"])
for k in ("unit", "label", "code-dir", "home", "user", "out"): p.add_argument("--" + k, required=True)
p.add_argument("--timer"); p.add_argument("--calendar"); p.add_argument("--secrets-dir"); p.add_argument("--log-dir")
render(p.parse_args())
