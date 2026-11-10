#!/usr/bin/env bash
# gen_opencode_config.sh: write the OpenCode config for the FinnancialDaemon server.
#
# Purpose   Provider entry for YOUR OpenAI-compatible endpoint, the four read-only MCP servers (datafeeder, newsfeeder,
#           eventhub, analysts) as local stdio commands, and the agents (operator, coder, reviewer, tester, researcher;
#           analyst and counsel only when you give their prompt files) with the permission matrix of agents/*.md.
# Usage     ./deploy/opencode/gen_opencode_config.sh --endpoint-url URL --key-file FILE --model-operator NAME [options]
#           (run ./gen_opencode_config.sh --help; on a terminal, missing endpoint, key file and operator model are asked)
# Privileges none (it writes under --out-dir, default <data-home>/opencode; the service user must own it).
# Secrets   The key is NEVER read, printed or copied: the config holds only `{file:/path/to/keyfile}`, which OpenCode
#           resolves itself. The file must be mode 600 (checked, content untouched). No MCP token appears either: the MCP
#           commands carry token FILE paths. waker.token is the waker's alone and is never put here.
# Writes    <out-dir>/opencode.json (mode 600), <out-dir>/.opencode.json.sha256 (the hash of what this script wrote, used
#           to tell an edited file from an untouched one) and, with an analyst slot, <out-dir>/run-analyst.sh (mode 700).
# Safe      Idempotent. An existing opencode.json that you edited is refused without --force (then a .bak.<time> copy is
#           kept). --dry-run prints the config and writes nothing. Bash 3.2 compatible.
# Schema    OpenCode "V1" field names (provider/agent/permission/mcp), which the OpenCode V2 docs say V2 still reads
#           (https://opencode.ai/docs/migrate-v1/). See deploy/opencode/README.md for what is and is not verified.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
AGENTS_DIR="$REPO/agents"

usage() {
  cat <<'USAGE'
Usage: gen_opencode_config.sh [options]

Your model endpoint (no defaults; asked on a terminal)
  --endpoint-url URL        OpenAI-compatible base URL, http(s), no credentials inside it (e.g. https://host/v1)
  --key-file FILE           file holding the API key, mode 600 (only the PATH goes into the config)
  --provider-id ID          provider name used in model references         (default: llm)
Model names (yours; the name at the endpoint, without the provider prefix)
  --model-operator NAME     required
  --model-coder|--model-reviewer|--model-tester|--model-researcher NAME
                            optional; when omitted the agent uses the operator's model (shown in the summary)
  --model-analyst NAME  --analyst-prompt FILE
  --model-counsel NAME  --counsel-prompt FILE
                            the Analysts repo's prompt files; without the file the slot is not written. Counsel should
                            come from a different vendor than the Analyst
A second provider (for example the Counsel's vendor)
  --provider2-id ID  --endpoint2-url URL  --key2-file FILE
                            when given, the counsel slot uses this provider
Where things are (server layout of deploy/ubuntu.sh)
  --code-dir DIR            checkouts with their .venv                      (default: /opt/findaemon)
  --data-home DIR           data homes: DIR/datafeeder, newsfeeder, eventhub, analysts   (default: /var/lib/findaemon)
  --instance NAME           instance passed to datafeeder, newsfeeder and analysts (default: the program's own)
  --out-dir DIR             where opencode.json is written                  (default: <data-home>/opencode)
Mode
  --dry-run                 print the config, write nothing
  --force                   overwrite an edited opencode.json (a backup is kept)
  -h, --help                this text
USAGE
}

die() { printf 'gen_opencode_config: %s\n' "$*" >&2; exit 1; }
note() { printf '%s\n' "$*" >&2; }

ENDPOINT=""; KEYFILE=""; PROVIDER="llm"
M_OP=""; M_CODER=""; M_REV=""; M_TEST=""; M_RES=""; M_AN=""; M_CO=""; P_AN=""; P_CO=""
PROVIDER2=""; ENDPOINT2=""; KEYFILE2=""
CODE_DIR="/opt/findaemon"; DATA_HOME="/var/lib/findaemon"; INSTANCE=""; OUT_DIR=""
DRY=0; FORCE=0

need() { [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --endpoint-url) need "$@"; ENDPOINT="$2"; shift ;;
    --key-file) need "$@"; KEYFILE="$2"; shift ;;
    --provider-id) need "$@"; PROVIDER="$2"; shift ;;
    --model-operator) need "$@"; M_OP="$2"; shift ;;
    --model-coder) need "$@"; M_CODER="$2"; shift ;;
    --model-reviewer) need "$@"; M_REV="$2"; shift ;;
    --model-tester) need "$@"; M_TEST="$2"; shift ;;
    --model-researcher) need "$@"; M_RES="$2"; shift ;;
    --model-analyst) need "$@"; M_AN="$2"; shift ;;
    --model-counsel) need "$@"; M_CO="$2"; shift ;;
    --analyst-prompt) need "$@"; P_AN="$2"; shift ;;
    --counsel-prompt) need "$@"; P_CO="$2"; shift ;;
    --provider2-id) need "$@"; PROVIDER2="$2"; shift ;;
    --endpoint2-url) need "$@"; ENDPOINT2="$2"; shift ;;
    --key2-file) need "$@"; KEYFILE2="$2"; shift ;;
    --code-dir) need "$@"; CODE_DIR="$2"; shift ;;
    --data-home) need "$@"; DATA_HOME="$2"; shift ;;
    --instance) need "$@"; INSTANCE="$2"; shift ;;
    --out-dir) need "$@"; OUT_DIR="$2"; shift ;;
    --dry-run) DRY=1 ;;
    --force) FORCE=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

ask() {  # ask VAR "question"  (only on a terminal; never for a secret value: a key FILE path is not a secret)
  local var="$1" q="$2" reply=""
  if [ -t 0 ]; then
    printf '%s ' "$q" >&2
    IFS= read -r reply || true
    eval "$var=\$reply"
  fi
}
[ -n "$ENDPOINT" ] || ask ENDPOINT "OpenAI-compatible base URL of your model endpoint:"
[ -n "$KEYFILE" ] || ask KEYFILE "Path of the file holding its API key (mode 600):"
[ -n "$M_OP" ] || ask M_OP "Model name for the Operator (the name at your endpoint):"

[ -n "$ENDPOINT" ] || die "--endpoint-url is required (no default: the endpoint is yours)"
[ -n "$KEYFILE" ] || die "--key-file is required (no default: the key file is yours)"
[ -n "$M_OP" ] || die "--model-operator is required (no default: the model is yours)"

# ---- validation (no value is echoed except the ones that are not secret) -----------------------------------
valid_url() {
  case "$1" in http://*|https://*) ;; *) return 1 ;; esac
  case "${1#*://}" in *@*) return 2 ;; esac
  printf '%s' "$1" | grep -qE '^https?://[A-Za-z0-9._:-]+(/[A-Za-z0-9._~/%-]*)?$' || return 1
}
check_url() {
  local rc=0; valid_url "$2" || rc=$?
  [ "$rc" -eq 0 ] && return 0
  [ "$rc" -eq 2 ] && die "$1: credentials inside the URL are refused (keys go in the key file)"
  die "$1: an http(s) URL without a query string, for example https://host/v1"
}
check_name() { printf '%s' "$2" | grep -qE '^[A-Za-z0-9][A-Za-z0-9._:/@+-]{0,127}$' || die "$1: letters, digits and . _ : / @ + - only"; }
check_id() { printf '%s' "$2" | grep -qE '^[a-z][a-z0-9_-]{0,31}$' || die "$1: a lowercase identifier (a-z 0-9 _ -)"; }
check_path() { case "$2" in /*) ;; *) die "$1 must be an absolute path" ;; esac; printf '%s' "$2" | grep -qE '^/[A-Za-z0-9._/@+-]*$' || die "$1: letters, digits and . _ / @ + - only"; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
check_key() {  # the content is never read
  [ -f "$2" ] || die "$1: file not found: $2"
  [ ! -L "$2" ] || die "$1: a symbolic link is refused"
  case "$(mode_of "$2")" in 600|400) ;; *) die "$1: $2 must be mode 600 (chmod 600 FILE); its content was not read" ;; esac
}

check_url --endpoint-url "$ENDPOINT"; check_key --key-file "$KEYFILE"; check_path --key-file "$KEYFILE"
check_id --provider-id "$PROVIDER"
for pair in "operator:$M_OP" "coder:$M_CODER" "reviewer:$M_REV" "tester:$M_TEST" "researcher:$M_RES" "analyst:$M_AN" "counsel:$M_CO"; do
  [ -z "${pair#*:}" ] || check_name "--model-${pair%%:*}" "${pair#*:}"
done
check_path --code-dir "$CODE_DIR"; check_path --data-home "$DATA_HOME"
[ -n "$OUT_DIR" ] || OUT_DIR="$DATA_HOME/opencode"
check_path --out-dir "$OUT_DIR"
[ -z "$INSTANCE" ] || check_id --instance "$INSTANCE"
if [ -n "$PROVIDER2$ENDPOINT2$KEYFILE2" ]; then
  [ -n "$PROVIDER2" ] && [ -n "$ENDPOINT2" ] && [ -n "$KEYFILE2" ] || die "the second provider needs --provider2-id, --endpoint2-url and --key2-file together"
  check_id --provider2-id "$PROVIDER2"; [ "$PROVIDER2" != "$PROVIDER" ] || die "--provider2-id must differ from --provider-id"
  check_url --endpoint2-url "$ENDPOINT2"; check_key --key2-file "$KEYFILE2"; check_path --key2-file "$KEYFILE2"
fi
if [ -n "$M_AN" ] || [ -n "$P_AN" ]; then
  [ -n "$M_AN" ] && [ -n "$P_AN" ] || die "the analyst slot needs --model-analyst and --analyst-prompt together"
  check_path --analyst-prompt "$P_AN"; [ -f "$P_AN" ] || die "--analyst-prompt: file not found (it lives in the Analysts repo)"
fi
if [ -n "$M_CO" ] || [ -n "$P_CO" ]; then
  [ -n "$M_CO" ] && [ -n "$P_CO" ] || die "the counsel slot needs --model-counsel and --counsel-prompt together"
  check_path --counsel-prompt "$P_CO"; [ -f "$P_CO" ] || die "--counsel-prompt: file not found (it lives in the Analysts repo)"
fi
for a in operator coder reviewer tester researcher; do [ -f "$AGENTS_DIR/$a.md" ] || die "missing $AGENTS_DIR/$a.md"; done
PY="$(command -v python3 || true)"; [ -n "$PY" ] || die "python3 is required (it writes the JSON)"

# ---- build the JSON (python3 stdlib; values travel in the environment, never on a command line) ------------
build() {
  GEN_ENDPOINT="$ENDPOINT" GEN_KEYFILE="$KEYFILE" GEN_PROVIDER="$PROVIDER" \
  GEN_ENDPOINT2="$ENDPOINT2" GEN_KEYFILE2="$KEYFILE2" GEN_PROVIDER2="$PROVIDER2" \
  GEN_M_OP="$M_OP" GEN_M_CODER="$M_CODER" GEN_M_REV="$M_REV" GEN_M_TEST="$M_TEST" GEN_M_RES="$M_RES" \
  GEN_M_AN="$M_AN" GEN_M_CO="$M_CO" GEN_P_AN="$P_AN" GEN_P_CO="$P_CO" \
  GEN_CODE="$CODE_DIR" GEN_DATA="$DATA_HOME" GEN_INSTANCE="$INSTANCE" GEN_AGENTS="$AGENTS_DIR" \
  "$PY" -I -c '
import json, os
E = os.environ.get
code, data, inst = E("GEN_CODE"), E("GEN_DATA"), E("GEN_INSTANCE")
P1, P2 = E("GEN_PROVIDER"), E("GEN_PROVIDER2")

# ---------------------------------------------------------------- providers
providers, used = {}, {P1: []}
def prov(pid, url, keyfile):
    providers[pid] = {"npm": "@ai-sdk/openai-compatible", "name": pid,
                      "options": {"baseURL": url, "apiKey": "{file:%s}" % keyfile}, "models": {}}
prov(P1, E("GEN_ENDPOINT"), E("GEN_KEYFILE"))
if P2:
    prov(P2, E("GEN_ENDPOINT2"), E("GEN_KEYFILE2")); used[P2] = []
def model(pid, name):
    if name not in used[pid]: used[pid].append(name)
    return "%s/%s" % (pid, name)

# ---------------------------------------------------------------- MCP: read-only, stdio, token FILES only
def mcp(name, extra_home_args, tail):
    return {"type": "local", "enabled": True,
            "command": ["%s/%s/.venv/bin/%s" % (code, {"datafeeder": "DataFeeder", "newsfeeder": "NewsFeeder",
                                                       "eventhub": "EventHub", "analysts": "Analysts"}[name], name)]
                       + extra_home_args + tail}
def inst_args():
    return ["--instance", inst] if inst else []
sec = lambda n: "%s/%s/secrets" % (data, n)
mcps = {
  "datafeeder": mcp("datafeeder", ["--home", data + "/datafeeder"] + inst_args(), ["mcp", "--token-file", sec("datafeeder") + "/mcp.token"]),
  "newsfeeder": mcp("newsfeeder", ["--home", data + "/newsfeeder"] + inst_args(), ["mcp", "--token-file", sec("newsfeeder") + "/mcp.token"]),
  "eventhub":   mcp("eventhub",   ["--home", data + "/eventhub"], ["mcp", "--token-file", sec("eventhub") + "/mcp.token"]),
  "analysts":   mcp("analysts",   ["--home", data + "/analysts"] + inst_args(),
                    ["mcp", "--datafeeder-token-file", sec("analysts") + "/datafeeder.token",
                     "--newsfeeder-token-file", sec("analysts") + "/newsfeeder.token",
                     "--eventhub-token-file", sec("analysts") + "/eventhub.token"]),
}
MCP_TOOLS = lambda names: dict((n + "_*", n in names) for n in ("datafeeder", "newsfeeder", "eventhub", "analysts"))

# ---------------------------------------------------------------- permission matrix (last matching rule wins)
READ_ALLOW = ["ls*", "pwd", "cat *", "head *", "tail *", "grep *", "rg *", "find *", "wc *", "stat *", "file *", "diff *",
              "date*", "id", "whoami", "uname *", "df *", "du *", "ps *", "ss *", "git status*", "git log*", "git diff*",
              "git show*", "git branch*", "journalctl*", "systemctl status*", "systemctl is-active*", "systemctl is-enabled*",
              "systemctl list-*", "systemctl show*", "systemd-analyze *", "curl -s http://127.0.0.1:*", "curl -fsS http://127.0.0.1:*",
              "*tokens list*", "*tokens audit*", "*waker status*", "*waker audit*", "*waker rules list*", "*waker launcher show*",
              "*waker lens show*", "*waker scan*", "*datafeeder*status*", "*newsfeeder*status*", "*eventhub*status*"]
# politics = decisions that belong to the person: settings, kinds, watch lists, ticker lists, tokens, waker rules/limits/launcher/lens/pause, sinks
POLITICS = ["*settings set*", "*settings unset*", "*kinds *", "*watch add*", "*watch remove*", "*watch set*", "*lists *",
            "*tokens create*", "*tokens rotate*", "*tokens revoke*", "*waker rules add*", "*waker rules remove*",
            "*waker launcher set*", "*waker launcher clear*", "*waker lens set*", "*waker lens clear*", "*waker pause*",
            "*waker resume*", "*sink set*", "*providers *", "*sources *"]
HARD_DENY = ["sudo *", "su *", "*secrets/*", "*.token*", "*.dsn*", "*.key*", "*offbox.cmd*", "*/etc/findaemon/*", "printenv*", "env",
             "env *", "*/proc/*/environ*", "rm -rf *", "rm -r *", "mkfs*", "dd *", "chmod 777*", "chmod -R *", "chown -R *",
             "*| sh*", "*| bash*", "wget *", "curl *|*", "curl *-X *", "curl *--data*", "curl *-d *", "curl *--upload*",
             "psql *", "pg_dump *", "pg_restore *", "analysts thesis *"]

def bash(base, allow, politics_effect, extra_allow=(), extra_ask=(), hard=HARD_DENY, sudo=None):
    d = {"*": base}
    for p in list(allow) + list(extra_allow): d[p] = "allow"
    for p in extra_ask: d[p] = "ask"
    for p in POLITICS: d[p] = politics_effect
    for p in hard: d[p] = "deny"
    if sudo: d["sudo *"] = sudo
    return d

PROJECT_TESTS = ["python -m pytest*", "python3 -m pytest*", "*/.venv/bin/pytest*", ".venv/bin/pytest*", "bash tests/*", "/bin/bash tests/*",
                 "bash -n *", "python -m json.tool*", "python3 -m json.tool*", "./install.sh --dry-run*", "./setup.sh --dry-run*"]
GIT_WRITE_ASK = ["git add*", "git commit*", "git checkout*", "git switch*", "git stash*"]
perm = {}
perm["operator"] = {"edit": "ask", "webfetch": "ask", "task": {"*": "deny", "coder": "allow", "reviewer": "allow", "tester": "allow", "researcher": "allow"},
    "bash": bash("ask", READ_ALLOW, "ask", extra_allow=["sqlite3 -readonly *", "systemctl daemon-reload"],
                 extra_ask=["systemctl restart findaemon-*", "systemctl start findaemon-*", "systemctl stop findaemon-*", "cp *", "mv *", "install *", "mkdir *", "tee *"],
                 hard=[h for h in HARD_DENY if h not in ("sudo *",)], sudo="ask")}
perm["coder"] = {"edit": "ask", "webfetch": "ask",
    "bash": bash("deny", READ_ALLOW, "deny", extra_allow=PROJECT_TESTS, extra_ask=GIT_WRITE_ASK)}
perm["reviewer"] = {"edit": "deny", "webfetch": "deny",
    "bash": bash("deny", READ_ALLOW, "deny")}
perm["tester"] = {"edit": "ask", "webfetch": "deny",
    "bash": bash("deny", READ_ALLOW, "deny", extra_allow=PROJECT_TESTS, extra_ask=["mkdir *", "git add*"])}
perm["researcher"] = {"edit": "deny", "webfetch": "allow", "websearch": "allow",
    "bash": bash("deny", ["ls*", "pwd", "date*"], "deny")}
# reserved slots: the Analysts repo owns their prompts. Headless (the waker, no one to answer): nothing is left to ask.
HEADLESS = ["analysts report save*", "analysts note*", "analysts counsel *"]
perm["analyst"] = {"edit": "deny", "webfetch": "deny", "bash": dict([("*", "deny")] + [(p, "allow") for p in ["analysts thesis *", "analysts report save*", "analysts note*"]]
                   + [(p, "deny") for p in ["sudo *", "*secrets/*", "*.token*", "*.key*", "*settings*", "*waker*", "*tokens*", "*kinds*", "*watch*", "*lists*", "*sink*"]])}
perm["counsel"] = {"edit": "deny", "webfetch": "deny", "bash": dict([("*", "deny")] + [(p, "allow") for p in ["analysts counsel *"]]
                   + [(p, "deny") for p in ["sudo *", "*secrets/*", "*.token*", "*.key*", "*settings*", "*waker*", "*tokens*", "*kinds*", "*watch*", "*lists*", "*sink*"]])}
for k in ("operator", "coder", "reviewer", "tester", "researcher"):
    perm[k]["read"] = {"*": "allow", "*secrets/*": "deny", "*.token": "deny", "*.key": "deny", "*.dsn": "deny", "*offbox.cmd": "deny", "*.env": "deny"}
for k in ("analyst", "counsel"):
    perm[k]["read"] = {"*": "deny"}

tools = {"operator": ["datafeeder", "newsfeeder", "eventhub", "analysts"], "coder": [], "reviewer": [], "tester": [], "researcher": [],
         "analyst": ["datafeeder", "newsfeeder", "eventhub", "analysts"], "counsel": ["datafeeder", "newsfeeder", "eventhub", "analysts"]}
desc = {"operator": "Front end and sysadmin of the FinnancialDaemon server: plans, dry-runs, backs up, changes one thing at a time, never edits politics",
        "coder": "Maintenance coder: smallest correct change in a checkout the person names, tested before and after",
        "reviewer": "Read-only reviewer of diffs and configs with a severity model",
        "tester": "Reproduces bugs, writes the failing test, runs suites with temporary homes only",
        "researcher": "Reads documentation and sources, reports with citations; no local data, no secrets"}

mine = {"operator": E("GEN_M_OP")}
for k, v in (("coder", "GEN_M_CODER"), ("reviewer", "GEN_M_REV"), ("tester", "GEN_M_TEST"), ("researcher", "GEN_M_RES")):
    mine[k] = E(v) or E("GEN_M_OP")
agents = {}
for k in ("operator", "coder", "reviewer", "tester", "researcher"):
    agents[k] = {"description": desc[k], "mode": "primary" if k == "operator" else "subagent",
                 "model": model(P1, mine[k]), "prompt": "{file:%s/%s.md}" % (E("GEN_AGENTS"), k),
                 "permission": perm[k], "tools": MCP_TOOLS(tools[k])}
if E("GEN_M_AN"):
    agents["analyst"] = {"description": "Analyst (reserved slot: the prompt file comes from the Analysts repo; started by the waker)", "mode": "subagent",
                         "model": model(P1, E("GEN_M_AN")), "prompt": "{file:%s}" % E("GEN_P_AN"), "permission": perm["analyst"], "tools": MCP_TOOLS(tools["analyst"])}
if E("GEN_M_CO"):
    agents["counsel"] = {"description": "Counsel (reserved slot: the prompt file comes from the Analysts repo; a different vendor than the Analyst)", "mode": "subagent",
                         "model": model(P2 or P1, E("GEN_M_CO")), "prompt": "{file:%s}" % E("GEN_P_CO"), "permission": perm["counsel"], "tools": MCP_TOOLS(tools["counsel"])}
for pid, names in used.items():
    for n in names: providers[pid]["models"][n] = {"name": n}

cfg = {"$schema": "https://opencode.ai/config.json",
       "provider": providers,
       "model": agents["operator"]["model"],
       "default_agent": "operator",
       "autoupdate": False,
       "share": "disabled",
       "mcp": mcps,
       "tools": MCP_TOOLS([]),
       "agent": agents}
print(json.dumps(cfg, indent=2, ensure_ascii=True))
'
}

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

NEW="$(build)" || die "could not build the config"
printf '%s' "$NEW" | "$PY" -I -m json.tool >/dev/null 2>&1 || die "internal error: the generated config is not valid JSON"
NEWHASH="$(printf '%s\n' "$NEW" | sha)"
CFG="$OUT_DIR/opencode.json"; SIDE="$OUT_DIR/.opencode.json.sha256"; WRAP="$OUT_DIR/run-analyst.sh"

# ---- decide: write, unchanged, or refuse ------------------------------------------------------------------------
ACTION="create"
if [ -e "$CFG" ]; then
  CURHASH="$(sha < "$CFG")"
  if [ "$CURHASH" = "$NEWHASH" ]; then ACTION="unchanged"
  elif [ -f "$SIDE" ] && [ "$(cat "$SIDE")" = "$CURHASH" ]; then ACTION="regenerate"
  elif [ "$FORCE" -eq 1 ]; then ACTION="force"
  else ACTION="refuse"; fi
fi

summary() {
  note "provider $PROVIDER: $ENDPOINT (key file $KEYFILE, content not read)"
  [ -z "$PROVIDER2" ] || note "provider $PROVIDER2: $ENDPOINT2 (key file $KEYFILE2, content not read)"
  note "operator model: $PROVIDER/$M_OP"
  for pair in "coder:$M_CODER" "reviewer:$M_REV" "tester:$M_TEST" "researcher:$M_RES"; do
    if [ -n "${pair#*:}" ]; then note "${pair%%:*} model: $PROVIDER/${pair#*:}"; else note "${pair%%:*} model: $PROVIDER/$M_OP (not given: the operator's)"; fi
  done
  if [ -n "$M_AN" ]; then note "analyst model: $PROVIDER/$M_AN (prompt $P_AN)"; else note "analyst slot: reserved, not written (needs --model-analyst and --analyst-prompt from the Analysts repo)"; fi
  if [ -n "$M_CO" ]; then note "counsel model: ${PROVIDER2:-$PROVIDER}/$M_CO (prompt $P_CO)"; else note "counsel slot: reserved, not written"; fi
  note "MCP: datafeeder, newsfeeder, eventhub (their mcp.token, read) and analysts (datafeeder/newsfeeder/eventhub .token); waker.token is never used here"
}

if [ "$DRY" -eq 1 ]; then
  printf '%s\n' "$NEW"
  summary
  note "dry run: $ACTION $CFG; nothing was written"
  [ "$ACTION" != "refuse" ] || note "$CFG was edited by hand: a real run needs --force (a backup is kept)"
  exit 0
fi

summary
if [ "$ACTION" = "refuse" ]; then
  die "$CFG exists and was edited since it was generated; refusing to overwrite. Review it, or re-run with --force (a .bak copy is kept)"
fi

( umask 077; mkdir -p "$OUT_DIR" )
chmod 700 "$OUT_DIR" 2>/dev/null || true

write_wrapper() {
  # No secret: a tiny launcher for `analysts waker launcher set`. It reads the prompt from stdin (the waker's contract) and
  # hands it to `opencode run` as the message; OpenCode state lives under <out-dir>/state (writable under the waker unit).
  local tmp="$WRAP.tmp.$$"
  ( umask 077
    {
      printf '#!/usr/bin/env bash\n'
      printf '# Generated by deploy/opencode/gen_opencode_config.sh. The waker runs this without a shell and writes the wake prompt on stdin.\n'
      printf '# No secret here: the model key is read by OpenCode from its key file through opencode.json.\n'
      printf 'set -euo pipefail\n'
      printf 'cd %s\n' "$OUT_DIR"
      printf 'export XDG_CONFIG_HOME=%s/state/config XDG_DATA_HOME=%s/state/data XDG_CACHE_HOME=%s/state/cache\n' "$OUT_DIR" "$OUT_DIR" "$OUT_DIR"
      printf 'export OPENCODE_DISABLE_AUTOUPDATE=1\n'
      printf 'mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME"\n'
      printf 'PROMPT="$(cat)"\n'
      printf 'exec opencode run --agent analyst "$PROMPT"\n'
    } > "$tmp" )
  chmod 700 "$tmp"; mv "$tmp" "$WRAP"
}

case "$ACTION" in
  unchanged) note "unchanged: $CFG already holds exactly this config" ;;
  *)
    if [ "$ACTION" = "force" ] || [ "$ACTION" = "regenerate" ]; then
      BAK="$CFG.bak.$(date -u +%Y%m%dT%H%M%SZ)"; ( umask 077; cp -p "$CFG" "$BAK" ); note "kept the previous file as $BAK"
    fi
    TMP="$CFG.tmp.$$"
    ( umask 077; printf '%s\n' "$NEW" > "$TMP" ); chmod 600 "$TMP"; mv "$TMP" "$CFG"
    ( umask 077; printf '%s\n' "$NEWHASH" > "$SIDE" )
    note "wrote $CFG (mode 600)" ;;
esac
[ -z "$M_AN" ] || { write_wrapper; note "wrote $WRAP (mode 700): the launcher for the waker"; }

cat >&2 <<EOT

Next
  Operator session (as the account that can read the token files, e.g. the service user), from $OUT_DIR:
    sudo -u findaemon -H env -C $OUT_DIR opencode            # check the flags of your opencode version
  Waker launcher (your decision, run as the service user):
    analysts waker launcher set -- $WRAP
  See deploy/opencode/README.md and docs/AGENT_PLAYBOOK.md.
EOT
