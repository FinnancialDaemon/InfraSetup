#!/usr/bin/env python3
"""Apply a saved settings profile to an installed machine: bin/finndaemon profile apply DIR [--yes] [--replace] [--only LIST]

A profile is a folder with the person's own choices that do not depend on a machine (profile.json, a Lens, a radar profile,
Registrar files). It is never applied by setup, and nothing in it is a default. Only the projects' own CLIs are called.

  default      dry run: reads the machine, prints what would change, changes nothing
  --yes        make the changes
  --replace    also change values that exist and differ (otherwise they are KEPT and reported)
  --only LIST  comma list of: data, news, analysts, registrar

Rules: a value is written only after it was read successfully (a failed or unreadable read changes nothing); list members are
only added, never removed; a replaced file is backed up first. Never: tokens, provider keys, contact address, capital,
collection runs, starting the waker, Registrar rules or gate (their commands are printed for the person).
Environment: FEEDERS_DIR, FINNDAEMON_HOME, ANALYSTS_HOME, REGISTRAR_HOME, INSTANCE (feeders, default paper).
"""
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from pathlib import Path

SECTIONS = ("data", "news", "analysts", "registrar")
env = os.environ
HOME = Path(env["HOME"])
FEEDERS = Path(env.get("FEEDERS_DIR") or HOME / "FinnancialDaemon")
FH = Path(env.get("FINNDAEMON_HOME") or env.get("FINDAEMON_HOME") or HOME / ".findaemon")   # compat: FINDAEMON_HOME read for one release
AN_HOME = Path(env.get("ANALYSTS_HOME") or HOME / ".analysts")
RG_HOME = Path(env.get("REGISTRAR_HOME") or HOME / ".registrar")
INSTANCE = env.get("INSTANCE") or "paper"


class ReadError(Exception):
    pass


class Run:
    def __init__(self, yes, replace):
        self.yes, self.replace = yes, replace
        self.failed = self.changed = self.kept = 0

    def say(self, tag, text):
        print(f"{tag:<6} {text}")

    def fail(self, text):
        self.failed += 1
        self.say("FAIL", text)

    def keep(self, text):
        self.kept += 1
        self.say("KEPT", f"{text} (differs; --replace changes it)")

    def may_change(self, exists, same, text):
        """True when the caller should write: the value is absent, or differs and --replace was given."""
        if not exists:
            return True
        if same:
            return False
        if not self.replace:
            self.keep(text)
        return self.replace


class Cli:
    def __init__(self, run, name, project, home, instance=None):
        self.run, self.name = run, name
        self.path = FEEDERS / project / ".venv" / "bin" / name
        self.base = [str(self.path), "--home", str(home)] + (["--instance", instance] if instance else [])

    def installed(self):
        return os.access(self.path, os.X_OK)

    def _call(self, args):
        return subprocess.run(self.base + list(args), capture_output=True, text=True, timeout=120)

    def read(self, *args):
        p = self._call(args)
        if p.returncode != 0:
            raise ReadError(f"{self.name} {' '.join(args)}: {(p.stderr or p.stdout).strip()[:300]}")
        return p.stdout

    def json(self, *args):
        try:
            return json.loads(self.read(*args))
        except json.JSONDecodeError:
            raise ReadError(f"{self.name} {' '.join(args)}: not JSON") from None

    def do(self, *args):
        args = [str(a) for a in args]
        shown = f"{self.name} {shlex.join(args)}"
        self.run.changed += 1
        if not self.run.yes:
            self.run.say("WOULD", shown)
            return True
        p = self._call(args)
        if p.returncode != 0:
            self.run.changed -= 1
            self.run.fail(f"{shown}: {(p.stderr or p.stdout).strip()[:300]}")
            return False
        self.run.say("DONE", shown)
        return True


# ---- readers of the CLIs' text output (anything unexpected raises: never taken as "nothing there") -----------------------

def domains(cli):
    out = cli.read("domains", "list")
    m = re.search(r"^allowed \(\d+\):(.*)$", out, re.M)
    if not m:
        raise ReadError(f"{cli.name} domains list: unexpected output")
    return set(m[1].split()) - {"-"}


def rows(cli, args, pattern, empty=None, header=None, stop=None):
    """Parse a text table into {first group: groups}."""
    out = cli.read(*args)
    what = f"{cli.name} {' '.join(args)}"
    lines = [line for line in out.splitlines() if line.strip()]
    if empty and lines and lines[0].startswith(empty):
        return {}
    if header:
        if not lines or not lines[0].startswith(header):
            raise ReadError(f"{what}: unexpected output")
        lines = lines[1:]
    elif not lines:
        raise ReadError(f"{what}: no output")
    found = {}
    for line in lines:
        if stop and line.startswith(stop):
            break
        m = re.match(pattern, line)
        if not m:
            raise ReadError(f"{what}: unexpected line: {line[:120]}")
        found[m[1]] = m.groups()
    return found


def members(cli, name):
    lines = [line for line in cli.read("lists", "show", name).splitlines() if line.strip()]
    if not lines or not lines[0].startswith(name):
        raise ReadError(f"{cli.name} lists show {name}: unexpected output")
    return set(re.findall(r"^\s+(\S+)\s+since ", "\n".join(lines[1:]), re.M))


def section(run, label, fn):
    """Run one independent part; an unreadable state stops that part only."""
    try:
        fn()
    except (ReadError, subprocess.TimeoutExpired) as e:
        run.fail(f"{label}: not touched: {e}")
    except (KeyError, TypeError, ValueError, AttributeError, OSError) as e:      # an answer of another shape is not "unset"
        run.fail(f"{label}: stopped: unexpected data or file ({type(e).__name__}: {e})")


def apply_domains(run, cli, wanted):
    have = domains(cli)
    for host in wanted:
        if host not in have:
            cli.do("domains", "allow", host)


def apply_data(run, prof):
    cli = Cli(run, "datafeeder", "DataFeeder", FH / "datafeeder", INSTANCE)
    if not cli.installed():
        return run.say("SKIP", "DataFeeder is not installed")

    def providers():
        have = rows(cli, ("providers", "list"), r"^(\S+)\s+\S+\s+(enabled|disabled)\s+([\d.]+)s\s+(\S+)",
                    header="provider", stop="not adopted yet")
        for p in prof.get("providers", []):
            cur = have.get(p["name"])
            back = "all" if p.get("backfill_days") is None else f"{p['backfill_days']}d"
            same = bool(cur) and cur[1] == "enabled" and float(cur[2]) == p["interval"] and cur[3] == back
            if run.may_change(bool(cur), same, f"datafeeder provider {p['name']}"):
                args = ["providers", "enable", p["name"]]
                if p["interval"]:
                    args += ["--interval", p["interval"]]
                if p.get("backfill_days") is not None:
                    args += ["--backfill-days", p["backfill_days"]]
                cli.do(*args)

    def levels():
        have = rows(cli, ("levels", "list"),
                    r"^(\S+)\s+(\S+)\s+(bars|quotes)\s+(\S+)\s+(no interval|[\d.]+s) cap\s+(\S+)", empty="no levels")
        for lv in prof.get("levels", []):
            cur = have.get(lv["name"])
            same = bool(cur) and (
                cur[1], cur[2], None if cur[3] == "-" else cur[3],
                None if cur[4] == "no interval" else float(cur[4][:-1]), None if cur[5] == "-" else int(cur[5])
            ) == (lv["provider"], lv["kind"], lv["timeframe"], lv["interval"], lv["max_symbols"])
            if run.may_change(bool(cur), same, f"datafeeder level {lv['name']}"):
                args = ["levels", "set" if cur else "add", lv["name"], "--provider", lv["provider"], "--kind", lv["kind"]]
                for flag, key in (("--timeframe", "timeframe"), ("--interval", "interval"), ("--max-symbols", "max_symbols")):
                    if lv[key] is not None:
                        args += [flag, lv[key]]
                cli.do(*args)

    def lists():
        have = rows(cli, ("lists", "list"), r"^(\S+)\s+level=(\S+)\s+\d+ symbols", empty="no lists")
        for lst in prof.get("lists", []):
            name, cur = lst["name"], have.get(lst["name"])
            if not cur:
                extra = ["--description", lst["description"]] if lst.get("description") else []
                if not cli.do("lists", "create", name, *extra):
                    continue
            present = members(cli, name) if cur else set()
            missing = [s for s in lst["symbols"] if s not in present]
            if missing:
                cli.do("lists", "add", name, *missing)
            level = None if not cur or cur[1] == "-" else cur[1]
            # a list that already exists without a level was left so on purpose: that is a value too
            if lst["level"] and run.may_change(cur is not None, level == lst["level"], f"datafeeder list {name} level"):
                cli.do("lists", "set-level", name, lst["level"])

    # dependency order: domains, providers, levels, lists
    section(run, "datafeeder domains", lambda: apply_domains(run, cli, prof.get("domains", [])))
    section(run, "datafeeder providers", providers)
    section(run, "datafeeder levels", levels)
    section(run, "datafeeder lists", lists)


def apply_news(run, prof):
    cli = Cli(run, "newsfeeder", "NewsFeeder", FH / "newsfeeder", INSTANCE)
    if not cli.installed():
        return run.say("SKIP", "NewsFeeder is not installed")

    def sources():
        have = rows(cli, ("sources", "list"), r"^(\S+)\s+\S+\s+(enabled|disabled)\s+([\d.]+)s",
                    header="source", stop="not adopted yet")
        for s in prof.get("sources", []):
            cur = have.get(s["name"])
            same = bool(cur) and cur[1] == "enabled" and float(cur[2]) == s["interval"]
            if run.may_change(bool(cur), same, f"newsfeeder source {s['name']}"):
                cli.do("sources", "enable", s["name"], "--interval", s["interval"])

    def lists():
        have = rows(cli, ("lists", "list"), r"^(\S+)\s+\d+ symbols", empty="no lists")
        for lst in prof.get("lists", []):
            name = lst["name"]
            if name not in have and not cli.do("lists", "create", name):
                continue
            present = members(cli, name) if name in have else set()
            missing = [s for s in lst["symbols"] if s not in present]
            if missing:
                cli.do("lists", "add", name, *missing)

    def schedule():
        want = prof.get("counts_schedule")
        if not want:
            return
        out = cli.read("counts", "schedule", "show")
        m = re.search(r"^counts schedule: at (\S+) (\S+) on ([^;\s]+)", out, re.M)
        if not m and not out.startswith("no schedule set"):
            raise ReadError("newsfeeder counts schedule show: unexpected output")
        same = bool(m) and (m[1], m[2], m[3]) == (want["at"], want["tz"], want["weekdays"])
        if run.may_change(bool(m), same, "newsfeeder counts schedule"):
            cli.do("counts", "schedule", "set", "--at", want["at"], "--tz", want["tz"], "--weekdays", want["weekdays"])

    section(run, "newsfeeder domains", lambda: apply_domains(run, cli, prof.get("domains", [])))
    section(run, "newsfeeder sources", sources)
    section(run, "newsfeeder lists", lists)
    section(run, "newsfeeder counts schedule", schedule)


def put_file(run, src, dst, label):
    """Copy a file: absent -> copy; same -> nothing; differs -> keep, or back up and replace. True if dst now matches."""
    exists = dst.exists()
    same = exists and dst.read_bytes() == src.read_bytes()
    if not run.may_change(exists, same, f"{label} {dst}"):
        return same
    run.changed += 1
    if not run.yes:
        run.say("WOULD", f"copy {src} -> {dst}")
        return True
    dst.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    if exists:
        backup = dst.with_name(f"{dst.name}.bak-{time.strftime('%Y%m%d%H%M%S')}")
        shutil.copy2(dst, backup)
        run.say("DONE", f"backup {backup}")
    shutil.copyfile(src, dst)
    os.chmod(dst, 0o600)
    run.say("DONE", f"copy {src} -> {dst}")
    return True


def apply_analysts(run, prof, folder):
    cli = Cli(run, "analysts", "Analysts", AN_HOME)
    if not cli.installed():
        return run.say("SKIP", "Analysts is not installed")

    def settings():
        have = cli.json("settings", "show")
        for key, value in prof.get("settings", {}).items():
            if key not in have:
                run.fail(f"analysts setting {key}: unknown to this version, not set")
                continue
            if run.may_change(have[key] is not None, have[key] == value, f"analysts setting {key}"):
                cli.do("settings", "set", key, json.dumps(value) if isinstance(value, (list, dict)) else value)

    def radar():
        want = json.loads((folder / prof["radar_profile"]).read_text())
        try:
            cur = cli.json("radar", "profile", "show")["profile"]
        except ReadError as e:
            if "no radar profile is adopted" not in str(e):
                raise
            cur = None
        if run.may_change(cur is not None, cur == want, "analysts radar profile (a new version restarts the scoreboard)"):
            cli.do("radar", "profile", "set", "--file", folder / prof["radar_profile"])

    def rules():
        have = [(r["match"], r["profile"], r["template"]) for r in cli.json("waker", "rules", "list")["rules"]]
        for r in prof.get("rules", []):
            if (r["match"], r["profile"], r["template"]) in have:
                continue
            args = ["waker", "rules", "add"]
            for key, value in r["match"].items():
                args += [f"--{key}", value]
            args += ["--profile", r["profile"], "--template", r["template"]]
            if r.get("note"):
                args += ["--note", r["note"]]
            cli.do(*args)

    def identity():
        have = cli.json("waker", "identity", "show")
        for who, want in prof.get("identity", {}).items():
            cur = have[who]
            same = bool(cur) and all(cur.get(k) == v for k, v in want.items())
            if run.may_change(bool(cur), same, f"analysts identity {who}"):
                cli.do("waker", "identity", "set", "--profile", who, "--vendor", want["vendor"], "--model", want["model"])

    def launchers():
        have = cli.json("waker", "status")["launchers"]
        for who, rel in prof.get("launchers", {}).items():
            script = AN_HOME / rel
            if have[who]:
                continue                       # a launcher is already set; its command is not readable here: left as is
            if not os.access(script, os.X_OK):
                run.say("SKIP", f"launcher {who}: {script} is not there yet (setup.sh installs it)")
                continue
            cli.do("waker", "launcher", "set", "--profile", who, "--", script)

    def lens():
        dst = AN_HOME / "lens.md"
        cur = cli.json("waker", "lens", "show")["lens_file"]
        if cur and cur != str(dst) and not run.may_change(True, False, f"analysts Lens path {cur}"):
            return
        if put_file(run, folder / prof["lens"], dst, "Lens") and cur != str(dst):
            cli.do("waker", "lens", "set", dst)
        elif cur is None and dst.exists():
            cli.do("waker", "lens", "set", dst)   # the person's own file at the usual place: point at it, unchanged

    section(run, "analysts settings", settings)
    section(run, "analysts radar profile", radar)
    section(run, "analysts waker rules", rules)
    section(run, "analysts identities", identity)
    section(run, "analysts launchers", launchers)
    section(run, "analysts Lens", lens)


def apply_registrar(run, folder):
    src, dst = folder / "registrar", RG_HOME / "config"
    if not src.is_dir():
        return
    for name in ("universe.txt", "predictor.json"):
        if (src / name).exists():
            put_file(run, src / name, dst / name, "Registrar file")
    for name, command in (("rules.json", "registrar rules add --from"), ("gate.json", "registrar gate set --reason YOUR_REASON --from")):
        if (src / name).exists():
            run.say("MANUAL", f"{command} {shlex.quote(str(src / name))}   (check `registrar {command.split()[1]} show` first)")


def main(argv):
    usage = "usage: finndaemon profile apply DIR [--yes] [--replace] [--only data,news,analysts,registrar]"
    yes = replace = False
    only, folder = list(SECTIONS), None
    if not argv or argv[0] != "apply":
        print(usage, file=sys.stderr)
        return 2
    it = iter(argv[1:])
    for a in it:
        if a == "--yes":
            yes = True
        elif a == "--dry-run":
            yes = False
        elif a == "--replace":
            replace = True
        elif a == "--only":
            only = next(it, "").split(",")
        elif a.startswith("-") or folder is not None:
            print(usage, file=sys.stderr)
            return 2
        else:
            folder = Path(os.path.abspath(a))
    if "--dry-run" in argv:
        yes = False
    if folder is None or not (folder / "profile.json").is_file() or not set(only) <= set(SECTIONS):
        print(usage + "\n(DIR must hold profile.json; no profile is applied unless you name it)", file=sys.stderr)
        return 2
    prof = json.loads((folder / "profile.json").read_text())
    run = Run(yes, replace)
    print(f"profile {folder}: {prof.get('description', '')}")
    print(f"feeder instance {INSTANCE}; homes: {FH}, {AN_HOME}, {RG_HOME}")
    print("applying" if yes else "DRY RUN: nothing is changed (add --yes to apply)")
    if "data" in only and "datafeeder" in prof:
        apply_data(run, prof["datafeeder"])
    if "news" in only and "newsfeeder" in prof:
        apply_news(run, prof["newsfeeder"])
    if "analysts" in only and "analysts" in prof:
        apply_analysts(run, prof["analysts"], folder)
    if "registrar" in only:
        apply_registrar(run, folder)
    print(f"{'changed' if yes else 'would change'}: {run.changed}, kept: {run.kept}, failed: {run.failed}")
    print("Still yours to do by hand (never in a profile):\n"
          f"  provider keys: {FH}/datafeeder/secrets/eodhd.token and tiingo.token (mode 600); news counts need the key too\n"
          "  contact address for SEC sources; broker capital: analysts settings capital BROKER AMOUNT CURRENCY\n"
          f"  start the waker when ready: analysts waker start --token-file {AN_HOME}/secrets/waker.token\n"
          "  restart the feeder daemons if a change does not show")
    return 1 if run.failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
