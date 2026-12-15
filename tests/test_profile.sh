#!/usr/bin/env bash
# Offline tests for deploy/profile.py (bin/finndaemon profile): the CLIs of the feeders and Analysts are stubs that print what the
# real ones print and log every call. Nothing real is read or changed. Run: bash tests/test_profile.sh
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
F="$HERE/../bin/finndaemon"
T="$(mktemp -d "${TMPDIR:-/tmp}/proftest.XXXXXX")"; trap 'rm -rf "$T"' EXIT
T="$(cd "$T" && pwd -P)"   # no double slash or symlink: the paths are compared as text
pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "ok   - $1"; }
bad() { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# ---- stubs: one script for all three CLIs; STATE=empty|full|other picks the answers --------------------------------------
cat > "$T/stub.py" <<'EOS'
#!/usr/bin/env python3
import json, os, sys
tool = os.path.basename(sys.argv[0]); a = sys.argv[1:]
if os.environ.get("ARGS"): open(os.environ["ARGS"], "a").write(f"args {tool} {' '.join(a)}\n")
while a and a[0] in ("--home", "--instance"): a = a[2:]
state = os.environ.get("STATE", "empty"); cmd = " ".join(a)
open(os.environ["LOG"], "a").write(f"{tool} {cmd}\n")
if os.environ.get("BREAK") and cmd.startswith(os.environ["BREAK"]): print("error: boom", file=sys.stderr); sys.exit(2)
if os.environ.get("GARBLE") and cmd == os.environ["GARBLE"]: print("something nobody expected"); sys.exit(0)
reads = ("domains list", "providers list", "levels list", "lists list", "sources list", "counts schedule show",
         "settings show", "waker rules list", "waker identity show", "waker lens show", "waker status", "radar profile show")
if not (cmd in reads or cmd.startswith("lists show ")): sys.exit(0)       # a change: logged, succeeds
full = state in ("full", "other", "nolevel"); other = state == "other"; nolevel = state == "nolevel"
if os.environ.get("WRONG") == cmd: print(json.dumps({"something": "else"})); sys.exit(0)
if cmd == "domains list": print("allowed (1): a.example" if full else "allowed (0): -"); print("example list (example, not a recommendation): z.example")
elif cmd == "providers list":
    print("provider     adapter    state      interval  backfill")
    if full: print("prov1        prov1      %s      %s  100d" % (("disabled", "0s") if other else ("enabled ", "600s")))
    print("not adopted yet (example, not a recommendation; adopt with: providers enable NAME):\n  prov2   prov2   data is x")
elif cmd == "levels list":
    if full: print("scan         prov1    bars   1d         %ds cap    -    2 symbols lists=l1 collecting" % (999 if other else 3600))
    else: print("no levels; see the examples with: levels examples")
elif cmd == "lists list":
    if tool == "datafeeder": print("l1               level=%s          2 symbols  first list" % ("hot" if other else "-" if nolevel else "scan") if full else "no lists; create one with: lists create NAME")
    else: print("n1     2 symbols  " if full else "no lists; create one with: lists create NAME")
elif cmd.startswith("lists show "):
    print(cmd.split()[2] + ": level x"); print("  AAA        since 2026-01-01T00:00:00Z")
    if not other: print("  BBB        since 2026-01-01T00:00:00Z")
elif cmd == "sources list":
    print("source           adapter      state     interval")
    if full: print("src1             rss          enabled      %ds" % (60 if other else 900))
    print("not adopted yet (example, not a recommendation):\n  src2      rss    example interval 900s")
elif cmd == "counts schedule show":
    print("counts schedule: at %s America/New_York on mon,tue; last run day 2026-01-01" % ("09:00" if other else "20:30") if full
          else "no schedule set: nothing runs until you set one\n  example, not a recommendation: x")
elif cmd == "settings show":
    d = {"alpha": None, "rules_json": None, "capital": {}}
    d.update({k: None for k in os.environ.get("SETTING_KEYS", "").split()})
    if full: d.update(alpha=99 if other else 5, rules_json=[{"k": 3, "kind": "x"}])
    print(json.dumps(d))
elif cmd == "waker rules list": print(json.dumps({"rules": [{"id": 1, "match": {"topic": "idea"}, "profile": "analyst", "template": "user_idea", "note": "n"}] if full else []}))
elif cmd == "waker identity show": print(json.dumps({"analyst": {"vendor": "v", "model": "other" if other else "m"}, "counsel": {"vendor": "w", "model": "c"}} if full else {"analyst": None, "counsel": None}))
elif cmd == "waker lens show": print(json.dumps({"lens_file": os.environ["LENSPATH"] if full else None}))
elif cmd == "waker status": print(json.dumps({"launchers": {"analyst": full, "counsel": full}}))
elif cmd == "radar profile show":
    if not full: print("error: no radar profile is adopted: nothing is adopted by default.", file=sys.stderr); sys.exit(1)
    print(json.dumps({"version": 1, "profile": {"name": "p", "k": 2 if other else 1}}))
EOS
chmod +x "$T/stub.py"
mkdir -p "$T/feeders/DataFeeder/.venv/bin" "$T/feeders/NewsFeeder/.venv/bin" "$T/feeders/Analysts/.venv/bin"
cp "$T/stub.py" "$T/feeders/DataFeeder/.venv/bin/datafeeder"; cp "$T/stub.py" "$T/feeders/NewsFeeder/.venv/bin/newsfeeder"
cp "$T/stub.py" "$T/feeders/Analysts/.venv/bin/analysts"

P="$T/prof"; mkdir -p "$P/registrar"
cat > "$P/profile.json" <<'EOS'
{"description": "test",
 "datafeeder": {"domains": ["a.example"], "providers": [{"name": "prov1", "interval": 600, "backfill_days": 100}],
   "levels": [{"name": "scan", "provider": "prov1", "kind": "bars", "timeframe": "1d", "interval": 3600, "max_symbols": null}],
   "lists": [{"name": "l1", "level": "scan", "description": "first list", "symbols": ["AAA", "BBB"]}]},
 "newsfeeder": {"domains": ["a.example"], "sources": [{"name": "src1", "interval": 900}], "lists": [{"name": "n1", "symbols": ["AAA", "BBB"]}],
   "counts_schedule": {"at": "20:30", "tz": "America/New_York", "weekdays": "mon,tue"}},
 "analysts": {"settings": {"alpha": 5, "rules_json": [{"kind": "x", "k": 3}]},
   "rules": [{"match": {"topic": "idea"}, "profile": "analyst", "template": "user_idea", "note": "n"}],
   "identity": {"analyst": {"vendor": "v", "model": "m"}, "counsel": {"vendor": "w", "model": "c"}},
   "launchers": {"analyst": "bin/analyst_launcher.sh", "counsel": "bin/counsel_launcher.sh"}, "lens": "lens.md", "radar_profile": "radar.json"}}
EOS
printf 'my lens\n' > "$P/lens.md"; echo '{"name": "p", "k": 1}' > "$P/radar.json"
echo 'AAA BBB' > "$P/registrar/universe.txt"; for f in predictor rules gate; do echo '{}' > "$P/registrar/$f.json"; done

fresh() { rm -rf "$T/hm"; mkdir -p "$T/hm/.analysts/bin"; : > "$T/log"; for x in analyst counsel; do echo '#!/bin/sh' > "$T/hm/.analysts/bin/${x}_launcher.sh"; chmod +x "$T/hm/.analysts/bin/${x}_launcher.sh"; done; }
run() { HOME="$T/hm" FEEDERS_DIR="$T/feeders" LOG="$T/log" LENSPATH="$T/hm/.analysts/lens.md" STATE="${STATE:-empty}" "$F" profile "$@"; }
# every logged call that is not a read
changes() { grep -v -E ' (domains|providers|levels|lists|sources) list$| lists show | counts schedule show$| (settings|radar profile) show$| waker (rules list|identity show|lens show|status)$' "$T/log"; }
called() { grep -q -F -x -- "$1" "$T/log"; }
at() { grep -n -F -x -- "$1" "$T/log" | head -1 | cut -d: -f1; }

fresh
run apply > "$T/o" 2>&1; rc=$?
check "apply without a folder is refused (a profile is never adopted by default)" '[ $rc -eq 2 ] && [ ! -s "$T/log" ]'
run apply "$T/nothing" > "$T/o" 2>&1; rc=$?
check "a folder without profile.json is refused" '[ $rc -eq 2 ] && [ ! -s "$T/log" ]'

fresh; run apply "$P" > "$T/dry" 2>&1; rc=$?
check "dry run is the default: exit 0, reads only, nothing changed" '[ $rc -eq 0 ] && [ -z "$(changes)" ] && [ ! -e "$T/hm/.analysts/lens.md" ] && [ ! -e "$T/hm/.registrar" ]'
check "dry run shows the commands and says how to apply" 'grep -q "providers enable prov1" "$T/dry" && grep -q "settings set alpha 5" "$T/dry" && grep -q -- "--yes" "$T/dry"'

fresh; run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "apply on an empty machine exits 0" '[ $rc -eq 0 ]'
check "datafeeder: domain, provider, level, list, symbols, level assignment" \
  'called "datafeeder domains allow a.example" && called "datafeeder providers enable prov1 --interval 600 --backfill-days 100" && called "datafeeder levels add scan --provider prov1 --kind bars --timeframe 1d --interval 3600" && called "datafeeder lists create l1 --description first list" && called "datafeeder lists add l1 AAA BBB" && called "datafeeder lists set-level l1 scan"'
check "datafeeder: in dependency order" \
  '[ "$(at "datafeeder domains allow a.example")" -lt "$(at "datafeeder providers enable prov1 --interval 600 --backfill-days 100")" ] && [ "$(at "datafeeder providers enable prov1 --interval 600 --backfill-days 100")" -lt "$(at "datafeeder levels add scan --provider prov1 --kind bars --timeframe 1d --interval 3600")" ]'
check "newsfeeder: domain, source, list, schedule" \
  'called "newsfeeder domains allow a.example" && called "newsfeeder sources enable src1 --interval 900" && called "newsfeeder lists create n1" && called "newsfeeder lists add n1 AAA BBB" && called "newsfeeder counts schedule set --at 20:30 --tz America/New_York --weekdays mon,tue"'
check "analysts: settings, rule, identities, radar profile" \
  'called "analysts settings set alpha 5" && grep -q "^analysts settings set rules_json \[" "$T/log" && called "analysts waker rules add --topic idea --profile analyst --template user_idea --note n" && called "analysts waker identity set --profile analyst --vendor v --model m" && called "analysts waker identity set --profile counsel --vendor w --model c" && called "analysts radar profile set --file $P/radar.json"'
check "analysts: launchers point at the installed scripts, Lens copied (mode 600) and set" \
  'called "analysts waker launcher set --profile analyst -- $T/hm/.analysts/bin/analyst_launcher.sh" && called "analysts waker launcher set --profile counsel -- $T/hm/.analysts/bin/counsel_launcher.sh" && cmp -s "$P/lens.md" "$T/hm/.analysts/lens.md" && called "analysts waker lens set $T/hm/.analysts/lens.md" && [ -n "$(find "$T/hm/.analysts/lens.md" -perm 600)" ]'
check "never: capital, tokens, waker start, collection, keys" '! grep -q -E "capital|tokens|waker start|collect|contact" "$T/log"'
check "registrar: config files copied where absent; rules and gate are printed, never run" \
  'cmp -s "$P/registrar/universe.txt" "$T/hm/.registrar/config/universe.txt" && cmp -s "$P/registrar/predictor.json" "$T/hm/.registrar/config/predictor.json" && grep -q "registrar rules add --from" "$T/o" && grep -q "registrar gate set --reason .* --from" "$T/o"'
check "reminds of what stays manual (capital, keys, waker start with its token file)" 'grep -q "settings capital" "$T/o" && grep -q "eodhd.token" "$T/o" && grep -q -- "waker start --token-file" "$T/o"'

fresh; cp "$P/lens.md" "$T/hm/.analysts/lens.md"; STATE=full run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "a machine that already matches: exit 0 and no change at all" '[ $rc -eq 0 ] && [ -z "$(changes)" ]'

fresh; echo "edited here" > "$T/hm/.analysts/lens.md"; mkdir -p "$T/hm/.registrar/config"; echo "MINE" > "$T/hm/.registrar/config/universe.txt"
STATE=other run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "different values are kept and reported" \
  '[ $rc -eq 0 ] && ! grep -q -E "settings set alpha|providers enable|levels (add|set) |set-level|sources enable|counts schedule set|identity set --profile analyst|radar profile set|launcher set|lens set" "$T/log" && grep -q "KEPT.*alpha" "$T/o" && grep -q "KEPT.*prov1" "$T/o" && grep -q "KEPT.*scan" "$T/o" && grep -q "KEPT.*src1" "$T/o"'
check "different files are kept" 'grep -q "edited here" "$T/hm/.analysts/lens.md" && grep -q MINE "$T/hm/.registrar/config/universe.txt"'
check "missing list members are added (additive), nothing is removed" 'called "datafeeder lists add l1 BBB" && called "newsfeeder lists add n1 BBB" && ! grep -q -E " (rm|remove|deny|disable) " "$T/log"'

: > "$T/log"; STATE=other run apply "$P" --yes --replace > "$T/o" 2>&1; rc=$?
check "--replace changes the different values" \
  '[ $rc -eq 0 ] && called "analysts settings set alpha 5" && called "datafeeder providers enable prov1 --interval 600 --backfill-days 100" && called "datafeeder levels set scan --provider prov1 --kind bars --timeframe 1d --interval 3600" && called "datafeeder lists set-level l1 scan" && called "newsfeeder sources enable src1 --interval 900"'
check "--replace keeps a backup of a replaced file" 'cmp -s "$P/lens.md" "$T/hm/.analysts/lens.md" && grep -q "edited here" "$T/hm/.analysts/"lens.md.bak-* && grep -q MINE "$T/hm/.registrar/config/"universe.txt.bak-*'

fresh; BREAK="settings show" run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "a failed read is never taken as 'unset': no setting is written, exit 1, other sections still run" \
  '[ $rc -eq 1 ] && ! grep -q "settings set" "$T/log" && called "datafeeder domains allow a.example" && called "analysts waker identity set --profile analyst --vendor v --model m"'
fresh; GARBLE="levels list" run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "output it cannot understand: that part is not touched, exit 1" '[ $rc -eq 1 ] && ! grep -q "levels add\|levels set" "$T/log" && grep -q "FAIL.*levels" "$T/o"'
fresh; BREAK="providers enable" run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "a failed change: exit 1, reported, the rest goes on" '[ $rc -eq 1 ] && grep -q "FAIL.*providers enable" "$T/o" && called "newsfeeder sources enable src1 --interval 900"'

fresh; run apply "$P" --yes --only news > "$T/o" 2>&1; rc=$?
check "--only limits the sections" '[ $rc -eq 0 ] && grep -q "^newsfeeder " "$T/log" && ! grep -q "^datafeeder \|^analysts " "$T/log" && [ ! -e "$T/hm/.registrar" ]'
run apply "$P" --only bogus > /dev/null 2>&1
check "an unknown section is refused" '[ $? -eq 2 ]'

fresh; rm "$T/hm/.analysts/bin/"*_launcher.sh; mv "$T/feeders/NewsFeeder" "$T/nf.away"; run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "a component that is not installed is SKIP; a missing launcher script is not set" '[ $rc -eq 0 ] && grep -q "SKIP.*NewsFeeder\|SKIP.*newsfeeder" "$T/o" && ! grep -q "launcher set" "$T/log" && grep -q "SKIP.*launcher" "$T/o"'
mv "$T/nf.away" "$T/feeders/NewsFeeder"

# ---- review 2026-11-25 ------------------------------------------------------------------------------------------------------
fresh; STATE=nolevel run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "a list the person detached from its level is not re-attached without --replace" '[ $rc -eq 0 ] && ! grep -q "set-level" "$T/log" && grep -q "KEPT.*l1" "$T/o"'
: > "$T/log"; STATE=nolevel run apply "$P" --yes --replace > "$T/o" 2>&1
check "--replace attaches it" 'called "datafeeder lists set-level l1 scan"'

for shape in "waker identity show" "waker status" "waker rules list" "radar profile show" "waker lens show"; do
  fresh; WRONG="$shape" run apply "$P" --yes > "$T/o" 2>&1; rc=$?
  check "an answer of another shape ($shape) changes nothing there and is a FAIL, not a crash" \
    '[ $rc -eq 1 ] && grep -q "^FAIL" "$T/o" && ! grep -q Traceback "$T/o" && called "datafeeder domains allow a.example" && case "$shape" in *identity*) ! grep -q "identity set" "$T/log" ;; *status*) ! grep -q "launcher set" "$T/log" ;; *rules*) ! grep -q "rules add" "$T/log" ;; *radar*) ! grep -q "radar profile set" "$T/log" ;; *lens*) ! grep -q "lens set" "$T/log" ;; esac'
done
fresh; STATE=full GARBLE="lists show l1" run apply "$P" --yes > "$T/o" 2>&1; rc=$?
check "an unreadable member list is a FAIL, never 'empty'" '[ $rc -eq 1 ] && ! grep -q "lists add l1" "$T/log"'

fresh; : > "$T/args"; ARGS="$T/args" HOME="$T/hm" FEEDERS_DIR="$T/feeders" LOG="$T/log" LENSPATH=x STATE=empty "$F" --instance live profile apply "$P" > "$T/o" 2>&1; rc=$?
check "--instance reaches the profile and the instance is said" '[ $rc -eq 0 ] && grep -q "instance live" "$T/o" && grep -q "^args datafeeder .*--instance live" "$T/args"'

# ---- the shipped profile ------------------------------------------------------------------------------------------------
S="$HERE/../profiles/owner"
check "shipped profile: valid JSON files" 'for f in "$S"/*.json "$S"/registrar/*.json; do python3 -m json.tool "$f" >/dev/null || exit 1; done'
check "shipped profile: no home paths, addresses, keys, connection strings or capital" '! grep -r -q -i -E "/Users/|/home/[a-z]|[a-z0-9._-]+@[a-z0-9-]+\.[a-z]+|api_token=|postgres(ql)?://|\"capital" "$S"'
KEYS="$(python3 -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["analysts"]["settings"]))' "$S/profile.json")"
fresh; SETTING_KEYS="$KEYS" run apply "$S" > "$T/dry" 2>&1; rc=$?
check "shipped profile: a dry run works and changes nothing" '[ $rc -eq 0 ] && [ -z "$(changes)" ]'
check "shipped profile: the Registrar rules state a provenance rule for each of the three origins, and the gate counts the Analyst's ideas only" \
  'python3 -c '\''import json,sys; d=sys.argv[1]; r=json.load(open(d+"/rules.json")); g=json.load(open(d+"/gate.json")); assert r["provenance_required"]=={"analyst":[],"user":[],"earnings_filter":[]}, r; assert g["scope"]=={"origins":["analyst"]}, g'\'' "$S/registrar"'
check "the setup never applies a profile by itself" '! grep -q -E "profile\.py|finndaemon\"? profile apply" "$HERE/../setup.sh" "$HERE/../bootstrap.sh"'

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
