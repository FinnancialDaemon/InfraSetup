#!/usr/bin/env bash
# Tests for bootstrap.sh, deploy/opencode/gen_opencode_config.sh, AGENTS.md/CLAUDE.md and agents/*.md.
# No network, no installs, no sudo: PATH stubs record every call and the tests assert the record. Run with:
#   bash tests/test_opencode.sh        (try /bin/bash too: macOS ships bash 3.2)
set -u
umask 022
unset FINNDAEMON_HOME FINDAEMON_HOME
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BOOT="$ROOT/bootstrap.sh"
GEN="$ROOT/deploy/opencode/gen_opencode_config.sh"
T="$(mktemp -d "${TMPDIR:-/tmp}/opencodetest.XXXXXX")"
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok()   { pass=$((pass + 1)); echo "ok   - $1"; }
bad()  { fail=$((fail + 1)); echo "FAIL - $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

PY="$(command -v python3)"
SECRET='SENTINEL-KEY-VALUE-9f3a'
mkdir -p "$T/keys"
printf '%s' "$SECRET" > "$T/keys/llm.key"; chmod 600 "$T/keys/llm.key"
printf '%s' "$SECRET" > "$T/keys/open.key"; chmod 644 "$T/keys/open.key"
printf '%s' "$SECRET" > "$T/keys/v2.key"; chmod 600 "$T/keys/v2.key"

# ---------------------------------------------------------------- AGENTS.md / CLAUDE.md / playbook / agents
check "AGENTS.md exists and is not empty" '[ -s "$ROOT/AGENTS.md" ]'
check "AGENTS.md == CLAUDE.md" 'cmp -s "$ROOT/AGENTS.md" "$ROOT/CLAUDE.md"'
check "AGENTS.md points at the playbook" 'grep -q "docs/AGENT_PLAYBOOK.md" "$ROOT/AGENTS.md"'
for w in "sudo" "dry-run" "secret" "politics" "gate"; do
  check "AGENTS.md mentions: $w" 'grep -qi -- "$w" "$ROOT/AGENTS.md"'
done
check "AGENTS.md is short (<= 80 lines)" '[ "$(wc -l < "$ROOT/AGENTS.md")" -le 80 ]'
check "AGENTS.md sends a WSL install to WSL_SETUP.md before the server runbook" \
  'a=$(grep -n "WSL_SETUP.md" "$ROOT/AGENTS.md" | head -1 | cut -d: -f1); b=$(grep -n "AGENT_PLAYBOOK.md" "$ROOT/AGENTS.md" | head -1 | cut -d: -f1); [ -n "$a" ] && [ "$a" -lt "$b" ]'
check "README.md points at WSL_SETUP.md" 'grep -q "WSL_SETUP.md" "$ROOT/README.md"'
check "WSL_SETUP.md has gates, a dry run first and the secret rule" \
  'grep -q "GATE" "$ROOT/WSL_SETUP.md" && [ "$(grep -n -- "--dry-run" "$ROOT/WSL_SETUP.md" | head -1 | cut -d: -f1)" -lt "$(grep -n "^./setup.sh --postgres install" "$ROOT/WSL_SETUP.md" | head -1 | cut -d: -f1)" ] && grep -qi "never print" "$ROOT/WSL_SETUP.md"'
check "every setup.sh option named in WSL_SETUP.md exists in setup.sh" \
  'for f in $(sed -n "/setup.sh/,/\`\`\`/p;/Do not add/p;/pg-user-cluster/p" "$ROOT/WSL_SETUP.md" | grep -oE -- "--[a-z][a-z-]+" | sort -u); do case "$f" in --token-file|--with-tests|--limit) continue ;; esac; grep -q -- "$f" "$ROOT/setup.sh" || { echo "unknown $f"; exit 1; }; done'
check "every file WSL_SETUP.md refers to in this repository exists" \
  'for f in docs/WSL_QUICKSTART.md docs/wsl_ubuntu24.md docs/AGENT_PLAYBOOK.md profiles/README.md profiles/owner/profile.json bin/finndaemon; do grep -q "${f%/*}" "$ROOT/WSL_SETUP.md" && [ -e "$ROOT/$f" ] || exit 1; done'
check "playbook exists" '[ -s "$ROOT/docs/AGENT_PLAYBOOK.md" ]'
for g in "GATE" "Rollback" "Failure triage" "must NOT do" "429" "journalctl"; do
  check "playbook mentions: $g" 'grep -q -- "$g" "$ROOT/docs/AGENT_PLAYBOOK.md"'
done

for a in operator coder reviewer tester researcher; do
  f="$ROOT/agents/$a.md"
  check "agent $a: file exists" '[ -s "$f" ]'
  check "agent $a: attribution header (adapted from bsdero/starry)" 'head -5 "$f" | grep -q "adapted from bsdero/starry"'
  check "agent $a: no-politics rule" 'grep -q "NO POLITICS" "$f" && grep -qi "settings" "$f" && grep -qi "watch list" "$f" && grep -qi "tokens" "$f"'
  check "agent $a: prediction only / manual orders / REGISTERED" 'grep -qi "manually" "$f" && grep -q "REGISTERED" "$f"'
  check "agent $a: no free write path" 'grep -qi "no free write path" "$f"'
  check "agent $a: permission matrix" 'grep -q "Tool permission matrix" "$f"'
  check "agent $a: never prints secrets" 'grep -qi "never read, print" "$f"'
done
check "operator: sysadmin discipline (dry-run, backup, rollback, one change, logs)" \
  'grep -qi "dry-run" "$ROOT/agents/operator.md" && grep -qi "back up" "$ROOT/agents/operator.md" && grep -qi "rollback" "$ROOT/agents/operator.md" && grep -qi "one change at a time" "$ROOT/agents/operator.md" && grep -qi "logs" "$ROOT/agents/operator.md"'
check "no analyst/counsel agent prompt written here" '[ ! -e "$ROOT/agents/analyst.md" ] && [ ! -e "$ROOT/agents/counsel.md" ]'
check "no secret-looking token literal in agents/" '! grep -rEq "(df|nf|eh)_[A-Za-z0-9]+_[A-Za-z0-9]{12,}" "$ROOT/agents"'

# ---------------------------------------------------------------- generator
GENARGS=(--endpoint-url "https://llm.example.invalid/v1" --key-file "$T/keys/llm.key" --model-operator "model-a"
         --model-coder "model-b" --code-dir "$T/opt" --data-home "$T/var" --out-dir "$T/oc")
run_gen() { bash "$GEN" "$@" </dev/null > "$T/out" 2> "$T/err"; echo $? > "$T/rc"; }
rc() { cat "$T/rc"; }

run_gen "${GENARGS[@]}" --dry-run
check "gen dry-run: exit 0" '[ "$(rc)" = 0 ]'
check "gen dry-run: writes nothing" '[ ! -e "$T/oc" ]'
check "gen dry-run: output is valid JSON" '"$PY" -m json.tool "$T/out" >/dev/null'
check "gen dry-run: no key value in output" '! grep -q "$SECRET" "$T/out" "$T/err"'
check "gen dry-run: key FILE path is in the config (not its content)" 'grep -q "{file:$T/keys/llm.key}" "$T/out"'

run_gen "${GENARGS[@]}"
check "gen: exit 0" '[ "$(rc)" = 0 ]'
CFG="$T/oc/opencode.json"
check "gen: config written" '[ -s "$CFG" ]'
check "gen: valid JSON (python -m json.tool)" '"$PY" -m json.tool "$CFG" >/dev/null'
check "gen: no key value in the config, output or stderr" '! grep -rq "$SECRET" "$T/oc" "$T/out" "$T/err"'
check "gen: config mode 600" 'm=$(stat -c %a "$CFG" 2>/dev/null || stat -f %Lp "$CFG"); [ "$m" = 600 ]'
check "gen: baseURL and key file path set" '"$PY" -I - "$CFG" <<E
import json,sys
c=json.load(open(sys.argv[1])); p=c["provider"]["llm"]
assert p["options"]["baseURL"]=="https://llm.example.invalid/v1"
assert p["options"]["apiKey"].startswith("{file:") and p["options"]["apiKey"].endswith("llm.key}")
assert p["npm"]=="@ai-sdk/openai-compatible"
E'
check "gen: three MCP servers (v2.0: no analysts), stdio, absolute venv commands" '"$PY" -I - "$CFG" "$T" <<E
import json,sys
c=json.load(open(sys.argv[1])); t=sys.argv[2]; m=c["mcp"]
assert sorted(m)==["datafeeder","eventhub","newsfeeder"], sorted(m)
for k,v in m.items():
    assert v["type"]=="local" and v["enabled"] is True
    assert v["command"][0].startswith(t+"/opt/") and v["command"][0].endswith("/.venv/bin/"+k), v["command"][0]
    assert "mcp" in v["command"]
E'
check "gen: waker.token appears nowhere" '! grep -q "waker.token" "$CFG"'
check "gen: read-only token files named as each project documents" '"$PY" -I - "$CFG" <<E
import json,sys
m=json.load(open(sys.argv[1]))["mcp"]
j=lambda k:" ".join(m[k]["command"])
assert "/datafeeder/secrets/mcp.token" in j("datafeeder")
assert "/newsfeeder/secrets/mcp.token" in j("newsfeeder")
assert "/eventhub/secrets/mcp.token" in j("eventhub")
E'
check "gen: agents point at agents/*.md and carry models" '"$PY" -I - "$CFG" "$ROOT" <<E
import json,sys
c=json.load(open(sys.argv[1])); r=sys.argv[2]
a=c["agent"]
assert sorted(a)==["coder","operator","researcher","reviewer","tester"], sorted(a)
for k,v in a.items():
    assert v["prompt"]=="{file:%s/agents/%s.md}" % (r,k), v["prompt"]
    assert v["model"].startswith("llm/")
assert a["operator"]["model"]=="llm/model-a" and a["coder"]["model"]=="llm/model-b"
assert a["reviewer"]["model"]=="llm/model-a"       # not given: falls back to the operator slot, visibly
assert a["operator"]["mode"]=="primary" and a["coder"]["mode"]=="subagent"
E'
check "gen: analyst and counsel slots not emitted without their prompt files" '! grep -q "\"analyst\"" "$CFG" && ! grep -q "\"counsel\"" "$CFG"'
check "gen: permissions: no unmatched-ask for subagents, sudo denied, secrets denied" '"$PY" -I - "$CFG" <<E
import json,sys
a=json.load(open(sys.argv[1]))["agent"]
for k in ("coder","reviewer","tester","researcher"):
    b=a[k]["permission"]["bash"]
    assert b["*"]=="deny", k
    assert b["sudo *"]=="deny"
    assert b["*secrets/*"]=="deny"
assert a["operator"]["permission"]["bash"]["*"]=="ask"
assert a["operator"]["permission"]["bash"]["*tokens create*"]=="ask"     # politics: the person approves the exact command
assert a["coder"]["permission"]["bash"]["*tokens create*"]=="deny"
assert a["reviewer"]["permission"]["edit"]=="deny"
E'
check "gen: no allow rule for a write path (insert/update/delete psql, sqlite3 without -readonly)" '! grep -Eq "\"(psql|sqlite3)[^\"]*\": \"allow\"" "$CFG" || grep -Eq "\"sqlite3 -readonly \*\": \"allow\"" "$CFG"'

# v2.0 rules (design.md Annex A): no waker and no analysts rules, no analysts MCP, Server services read-only status allowed
check "gen v2.0: no allow rule mentions waker or analysts (waker/analysts are denied)" '"$PY" -I - "$CFG" <<E
import json,sys
a=json.load(open(sys.argv[1]))["agent"]
for k in ("operator","coder","reviewer","tester","researcher"):
    b=a[k]["permission"]["bash"]
    for pat,eff in b.items():
        if "waker" in pat or "analysts" in pat: assert eff=="deny", (k,pat,eff)
    assert b["*waker*"]=="deny" and b["analysts *"]=="deny"
    assert "analysts_*" not in a[k]["tools"]
c=json.load(open(sys.argv[1])); assert "analysts" not in c["mcp"]
E'
check "gen v2.0: waker/analysts words only appear in deny rules or the reserved Desk slots in the file" '! grep -E "\"[^\"]*(waker|analysts)[^\"]*\": \"allow\"" "$CFG"'
check "gen v2.0: tokens list|audit is no longer an allow rule" '! grep -E "tokens (list|audit)[^\"]*\": \"allow\"" "$CFG"'
check "gen v2.0: status of screener, registrar-hub and desk allowed; desk run denied; desk runs list|show allowed" '"$PY" -I - "$CFG" <<E
import json,sys
b=json.load(open(sys.argv[1]))["agent"]["operator"]["permission"]["bash"]
for p in ("*screener*status*","*registrar-hub*status*","*desk*status*","*desk runs list*","*desk runs show*"): assert b[p]=="allow", p
assert b["*desk run"]=="deny" and b["*desk run --*"]=="deny"
for p in ("*screener config set*","*screener profile set*","*screener profile use*"): assert b[p]=="ask", p
E'
check "gen v2.0: the Desk/Operator LLM credential and operator.toml are denied to every maintenance agent (cat, grep, ...)" '"$PY" -I - "$CFG" <<E
import json,sys
a=json.load(open(sys.argv[1]))["agent"]
for k in ("operator","coder","reviewer","tester","researcher"):
    b=a[k]["permission"]["bash"]
    assert b["*credential*"]=="deny" and b["*operator.toml*"]=="deny", k
    assert a[k]["permission"]["read"]["*credential*"]=="deny" and a[k]["permission"]["read"]["*operator.toml"]=="deny", k
E'
check "gen v2.0: nothing in the config names waker.token or an analysts token file" '! grep -q "analysts/secrets\|waker.token" "$CFG"'

# idempotent
cp "$CFG" "$T/cfg.1"
run_gen "${GENARGS[@]}"
check "gen: second run exit 0" '[ "$(rc)" = 0 ]'
check "gen: second run leaves the file identical" 'cmp -s "$CFG" "$T/cfg.1"'
check "gen: second run says unchanged" 'grep -qi "unchanged" "$T/out" "$T/err"'

# regeneration of an UNEDITED file with other inputs is allowed
run_gen "${GENARGS[@]}" --model-tester "model-c"
check "gen: changed inputs regenerate an unedited config" '[ "$(rc)" = 0 ] && grep -q "llm/model-c" "$CFG"'

# edited file is refused without --force
printf '\n' >> "$CFG"; echo '"hand edit"' > /dev/null
cp "$CFG" "$T/cfg.edited"
run_gen "${GENARGS[@]}" --model-tester "model-d"
check "gen: refuses to overwrite an edited config" '[ "$(rc)" != 0 ] && cmp -s "$CFG" "$T/cfg.edited" && grep -qi -- "--force" "$T/err"'
run_gen "${GENARGS[@]}" --model-tester "model-d" --dry-run
check "gen: dry-run over an edited config also reports the refusal and writes nothing" 'cmp -s "$CFG" "$T/cfg.edited"'
run_gen "${GENARGS[@]}" --model-tester "model-d" --force
check "gen: --force overwrites and keeps a backup of the edited one" '[ "$(rc)" = 0 ] && grep -q "llm/model-d" "$CFG" && ls "$T/oc" | grep -q "opencode.json.bak"'
check "gen: --force output and backup hold no key" '! grep -rq "$SECRET" "$T/oc" "$T/out" "$T/err"'

# input validation
run_gen --endpoint-url "https://x.invalid/v1" --key-file "$T/keys/llm.key" --code-dir "$T/opt" --data-home "$T/var" --out-dir "$T/oc2"
check "gen: refuses without --model-operator (no default model)" '[ "$(rc)" != 0 ] && [ ! -e "$T/oc2" ]'
run_gen --key-file "$T/keys/llm.key" --model-operator m --out-dir "$T/oc2"
check "gen: refuses without --endpoint-url (no default endpoint)" '[ "$(rc)" != 0 ]'
run_gen --endpoint-url "https://x.invalid/v1" --model-operator m --out-dir "$T/oc2"
check "gen: refuses without --key-file (no default key)" '[ "$(rc)" != 0 ]'
run_gen --endpoint-url "https://x.invalid/v1" --key-file "$T/keys/open.key" --model-operator m --out-dir "$T/oc2"
check "gen: refuses a group/world-readable key file, never printing it" '[ "$(rc)" != 0 ] && ! grep -q "$SECRET" "$T/out" "$T/err" && grep -qi "600" "$T/err"'
run_gen --endpoint-url "ftp://x.invalid" --key-file "$T/keys/llm.key" --model-operator m --out-dir "$T/oc2"
check "gen: refuses a non-http(s) URL" '[ "$(rc)" != 0 ]'
run_gen --endpoint-url "https://u:p@x.invalid/v1" --key-file "$T/keys/llm.key" --model-operator m --out-dir "$T/oc2"
check "gen: refuses credentials inside the URL" '[ "$(rc)" != 0 ] && ! grep -q "u:p@" "$T/out" "$T/err"'
run_gen --endpoint-url "https://x.invalid/v1" --key-file "$T/keys/llm.key" --model-operator 'a"b' --out-dir "$T/oc2"
check "gen: refuses a model name with odd characters" '[ "$(rc)" != 0 ]'

# analyst / counsel slots and a second provider
mkdir -p "$T/ap"; echo "analyst prompt" > "$T/ap/analyst.md"; echo "counsel prompt" > "$T/ap/counsel.md"
run_gen "${GENARGS[@]}" --out-dir "$T/oc3" --model-analyst "model-x" --analyst-prompt "$T/ap/analyst.md" \
  --provider2-id other --endpoint2-url "https://other.example.invalid/v1" --key2-file "$T/keys/v2.key" \
  --model-counsel "model-y" --counsel-prompt "$T/ap/counsel.md"
C3="$T/oc3/opencode.json"
check "gen: analyst + counsel slots with a second provider: exit 0, valid JSON" '[ "$(rc)" = 0 ] && "$PY" -m json.tool "$C3" >/dev/null'
check "gen: counsel uses the second provider, analyst the first" '"$PY" -I - "$C3" <<E
import json,sys
c=json.load(open(sys.argv[1])); a=c["agent"]
assert a["analyst"]["model"]=="llm/model-x" and a["counsel"]["model"]=="other/model-y"
assert sorted(c["provider"])==["llm","other"]
assert a["analyst"]["permission"]["bash"]["*"]=="deny"      # headless: nothing may be left to ask
assert a["counsel"]["permission"]["bash"]["*"]=="deny"
assert a["analyst"]["mode"]=="subagent" or a["analyst"]["mode"]=="primary"
E'
check "gen v2.0: analyst/counsel slots carry no allow rule for analysts or waker (the toolkit moved under the Desk, the waker is a Workstation part)" '"$PY" -I - "$C3" <<E
import json,sys
a=json.load(open(sys.argv[1]))["agent"]
for k in ("analyst","counsel"):
    for pat,eff in a[k]["permission"]["bash"].items():
        if "waker" in pat or "analysts" in pat: assert eff=="deny", (k,pat,eff)
E'
check "gen v2.0: no waker launcher is written or advertised (no run-analyst.sh, no waker command in the output)" '[ ! -e "$T/oc3/run-analyst.sh" ] && ! grep -qi "waker launcher\|run-analyst" "$T/out" "$T/err"'
check "gen: second-provider key not printed" '! grep -rq "$SECRET" "$T/oc3" "$T/out" "$T/err"'
run_gen "${GENARGS[@]}" --out-dir "$T/oc4" --model-analyst "model-x"
check "gen: analyst model without prompt file is refused" '[ "$(rc)" != 0 ]'

# ---------------------------------------------------------------- bootstrap.sh
OSR="$T/os-release"; printf 'ID=ubuntu\nVERSION_ID="24.04"\nPRETTY_NAME="Ubuntu 24.04 LTS"\n' > "$OSR"
STUB="$T/stub"; mkdir -p "$STUB"; : > "$T/calls"
printf '#!/bin/sh\nexit 1\n' > "$STUB/dpkg"; chmod +x "$STUB/dpkg"   # read-only query, not recorded: nothing is installed
for c in sudo apt-get apt useradd curl add-apt-repository; do
  printf '#!/bin/sh\necho "%s $*" >> "%s"\nexit 1\n' "$c" "$T/calls" > "$STUB/$c"; chmod +x "$STUB/$c"
done
# PATH is restricted so a real node/npm on the test machine is never found. dpkg -s must say "not installed" (exit 1, above). Everything else is the real tool.
run_boot() { : > "$T/calls"; env PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" BOOTSTRAP_OS_RELEASE="$OSR" bash "$BOOT" "$@" </dev/null > "$T/bout" 2> "$T/berr"; echo $? > "$T/brc"; }
brc() { cat "$T/brc"; }

run_boot --dry-run --with-opencode --opencode-method npm --opencode-version 1.2.3 --create-user
check "boot dry-run: exit 0" '[ "$(brc)" = 0 ]'
check "boot dry-run: runs nothing (no stub was called)" '[ ! -s "$T/calls" ]'
check "boot dry-run: shows the apt step with every prerequisite" \
  'for p in git python3 python3-venv curl build-essential jq sqlite3 rsync; do grep -q "apt-get install.*$p" "$T/bout" || exit 1; done'
check "boot dry-run: shows each sudo line" 'grep -q "sudo apt-get update" "$T/bout" && grep -q "sudo useradd" "$T/bout" && grep -q "sudo npm install -g @opencode/cli@1.2.3" "$T/bout"'
check "boot dry-run: shows the node step for the npm method" 'grep -q "nodejs" "$T/bout"'
check "boot dry-run: user creation mirrors deploy/ubuntu.sh" 'grep -q "useradd --system --user-group --home-dir /opt/FinnDaemon/var --no-create-home --shell /usr/sbin/nologin finndaemon" "$T/bout"'
check "boot dry-run: prints the next steps (setup.sh --profile server and the playbook)" 'grep -q "./setup.sh --profile server" "$T/bout" && grep -q "docs/AGENT_PLAYBOOK.md" "$T/bout"'
check "boot dry-run: creates no file (writes NOTHING secret)" '! grep -qi "token=" "$T/bout"'

run_boot --yes --with-opencode --opencode-method npm --opencode-version 1.2.3
check "boot --yes without --approve-sudo refuses the sudo steps and runs nothing" '[ "$(brc)" != 0 ] && [ ! -s "$T/calls" ] && grep -qi "approve-sudo" "$T/berr"'

run_boot --dry-run --with-opencode --opencode-method npm
check "boot: OpenCode without a version choice is refused (pin or explicit latest)" '[ "$(brc)" != 0 ] && grep -qi "opencode-version" "$T/berr"'
run_boot --dry-run --with-opencode --opencode-method curl --opencode-version 1.2.3
check "boot: curl installer cannot be pinned, so a pinned version is refused" '[ "$(brc)" != 0 ] && grep -qi "latest" "$T/berr"'
run_boot --dry-run --with-opencode --opencode-method curl --opencode-version latest
check "boot: curl method with explicit latest is shown, not run" '[ "$(brc)" = 0 ] && grep -q "https://opencode.ai/v2/install" "$T/bout" && [ ! -s "$T/calls" ]'
run_boot --dry-run --with-opencode --opencode-method npm --opencode-version 'x; rm -rf /'
check "boot: odd version string refused" '[ "$(brc)" != 0 ] && [ ! -s "$T/calls" ]'

printf 'ID=debian\nVERSION_ID="12"\n' > "$T/os-debian"
: > "$T/calls"; env PATH="$STUB:/usr/bin:/bin:/usr/sbin:/sbin" BOOTSTRAP_OS_RELEASE="$T/os-debian" bash "$BOOT" --dry-run </dev/null > "$T/bout" 2> "$T/berr"; r=$?
check "boot: refuses a non-Ubuntu OS" '[ "$r" != 0 ] && grep -qi "ubuntu" "$T/berr"'

run_boot --yes --approve-sudo
check "boot --yes --approve-sudo runs the apt steps through sudo (stubs)" 'grep -q "^sudo apt-get" "$T/calls"'
run_boot --dry-run --service-user 'bad user'
check "boot: odd service user name refused" '[ "$(brc)" != 0 ]'
run_boot --dry-run
check "boot dry-run: idempotent output on a second run" 'cp "$T/bout" "$T/b1"; run_boot --dry-run; cmp -s "$T/bout" "$T/b1"'
check "boot: --help works and shows --dry-run" 'bash "$BOOT" --help | grep -q -- "--dry-run"'
check "boot: bash syntax ok (bash -n)" 'bash -n "$BOOT" && bash -n "$GEN"'
check "boot/gen: no secret literal or default endpoint in scripts" '! grep -Eq "sk-[A-Za-z0-9]{8,}|https://(api|integrate)\." "$BOOT" "$GEN"'

echo
echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
