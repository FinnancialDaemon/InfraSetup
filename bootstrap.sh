#!/usr/bin/env bash
# bootstrap.sh: the ONE script to run on a fresh Ubuntu server after cloning InfraSetup.
#
# Purpose   Check the machine, show the prerequisites and install them only with your approval, optionally install Node and
#           OpenCode (method and version are YOUR choice), optionally create the service account, then print exactly what
#           the deploying agent or person does next. It does not deploy anything itself.
# Usage     ./bootstrap.sh [--dry-run] [options]        (./bootstrap.sh --help)
# Privileges Run it as a normal user, not root. Every sudo step is printed first and runs only when you answer yes
#           (or, with --yes, only when you also gave --approve-sudo after reading the list from a --dry-run).
# Secrets   Writes NOTHING secret and creates no token, key, password or connection string. Never prints one.
# Safe      Idempotent: what is already installed or present is skipped. --dry-run shows every step and changes nothing.
#           Bash 3.2 compatible.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: ./bootstrap.sh [options]

Checks
  Ubuntu (22.04 or 24.04 LTS), not root, sudo available, Python 3.12, which prerequisites are missing.
Prerequisites (apt, with sudo, shown first)
  git python3 python3-venv curl build-essential jq sqlite3 rsync ca-certificates
  Python 3.12 is the Ubuntu 24.04 default. On 22.04 it is not installed here: ./setup.sh --profile server asks about it.
OpenCode (optional)
  --with-opencode          install OpenCode (and Node, for the npm method)
  --opencode-method npm|curl
                           npm  = sudo npm install -g @opencode/cli@VERSION (system-wide, so the service user can run it)
                           curl = the curl installer https://opencode.ai/v2/install (cannot be pinned; installs for YOU only)
  --opencode-version V     a version to pin (npm), or the word latest. No default: you choose.
Service account
  --create-user            create the non-login service account (shown, sudo)
  --service-user NAME      its name                                           (default: finndaemon)
  --data-home DIR          its home / data folder                             (default: /opt/FinnDaemon/var)
Mode
  --dry-run                show every step, run nothing
  --yes                    ask nothing; sudo steps then also need --approve-sudo
  --approve-sudo           let --yes run the sudo steps (read them with --dry-run first)
  -h, --help               this text
USAGE
}

die()  { printf 'bootstrap: %s\n' "$*" >&2; exit 1; }
say()  { printf '%s\n' "$*"; }
step() { printf '\n== %s\n' "$*"; }
note() { printf '   %s\n' "$*"; }

DRY=0; YES=0; APPROVE=0; WITH_OC=0; OC_METHOD=""; OC_VERSION=""; CREATE_USER=0
SVC_USER="finndaemon"; DATA_HOME="/opt/FinnDaemon/var"
need() { [ "$#" -ge 2 ] && [ -n "$2" ] || die "$1 needs a value"; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --yes) YES=1 ;;
    --approve-sudo) APPROVE=1 ;;
    --with-opencode) WITH_OC=1 ;;
    --opencode-method) need "$@"; OC_METHOD="$2"; shift ;;
    --opencode-version) need "$@"; OC_VERSION="$2"; shift ;;
    --create-user) CREATE_USER=1 ;;
    --service-user) need "$@"; SVC_USER="$2"; shift ;;
    --data-home) need "$@"; DATA_HOME="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
  shift
done

printf '%s' "$SVC_USER" | grep -qE '^[a-z_][a-z0-9_-]{0,31}$' || die "--service-user: a plain lowercase account name"
case "$DATA_HOME" in /*) ;; *) die "--data-home must be an absolute path" ;; esac
printf '%s' "$DATA_HOME" | grep -qE '^/[A-Za-z0-9._/-]*$' || die "--data-home: letters, digits and . _ / - only"
if [ "$WITH_OC" -eq 1 ]; then
  case "$OC_METHOD" in npm|curl) ;; *) die "--with-opencode needs --opencode-method npm|curl (your choice, no default)" ;; esac
  [ -n "$OC_VERSION" ] || die "--with-opencode needs --opencode-version VERSION or --opencode-version latest (your choice, no default)"
  printf '%s' "$OC_VERSION" | grep -qE '^(latest|[0-9][0-9A-Za-z.+-]{0,40})$' || die "--opencode-version: the word latest, or a version such as 1.2.3"
  if [ "$OC_METHOD" = curl ] && [ "$OC_VERSION" != latest ]; then
    die "the curl installer cannot be pinned (no documented pin): use --opencode-version latest to accept that, or --opencode-method npm to pin"
  fi
else
  [ -z "$OC_METHOD$OC_VERSION" ] || die "--opencode-method / --opencode-version need --with-opencode"
fi

# ---------------------------------------------------------------------------------------------------------------
# approval: a sudo step is always printed; it runs only on a yes (or --yes --approve-sudo). Dry run: never runs.
SUDO_OK=""   # empty = not asked yet, 1 = approved
STEPS_RUN=0
ask_yes() {  # ask_yes "question" default(y|n): 0 for yes. No terminal and no --yes: no.
  local q="$1" d="$2" r=""
  if [ "$YES" -eq 1 ]; then [ "$d" = y ]; return; fi
  if [ ! -t 0 ]; then return 1; fi
  printf '%s [%s] ' "$q" "$([ "$d" = y ] && echo Y/n || echo y/N)" >&2
  IFS= read -r r || r=""
  case "${r:-$d}" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}
show_cmd() { printf '   $'; local a; for a in "$@"; do printf ' %s' "$a"; done; printf '\n'; }
approve() {  # approve "title": 0 = run the steps just shown
  if [ "$DRY" -eq 1 ]; then note "(dry run: not run)"; return 1; fi
  if [ "$APPROVE" -eq 1 ]; then note "--approve-sudo given: running"; return 0; fi
  if [ "$YES" -eq 1 ]; then die "$1 needs administrator rights and --yes does not approve them. Add --approve-sudo after reading the list above (--dry-run), or run the steps yourself."; fi
  ask_yes "Run the sudo step(s) above?" n
}

# ---------------------------------------------------------------------------------------------------------------
step "Machine"
OSR="${BOOTSTRAP_OS_RELEASE:-/etc/os-release}"
OS_ID=""; OS_VER=""
if [ -r "$OSR" ]; then
  OS_ID="$(sed -n 's/^ID=//p' "$OSR" | head -1 | tr -d '"')"
  OS_VER="$(sed -n 's/^VERSION_ID=//p' "$OSR" | head -1 | tr -d '"')"
fi
[ "$OS_ID" = ubuntu ] || die "this server path is for Ubuntu LTS; found '${OS_ID:-unknown}'. Nothing was changed."
case "$OS_VER" in 22.04|24.04) note "Ubuntu $OS_VER" ;; *) note "Ubuntu $OS_VER: only 22.04 and 24.04 LTS are covered by the docs; continuing is your call" ;; esac
[ "$(id -u)" -ne 0 ] || die "run this as a normal user (not root): the sudo steps are shown and approved one by one"
note "user: $(id -un)"
if command -v sudo >/dev/null 2>&1; then note "sudo: found"; else note "sudo: NOT found (needed for the steps below; install it as root first)"; fi
PYV=""
if command -v python3.12 >/dev/null 2>&1; then PYV="$(python3.12 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || true)"; fi
if [ -n "$PYV" ]; then note "python3.12: found ($PYV)"; else note "python3.12: not found (24.04 gets it from the python3 package; on 22.04 ./setup.sh --profile server asks about the deadsnakes PPA)"; fi
[ "$DRY" -eq 1 ] && note "dry run: nothing will change"

# ---------------------------------------------------------------------------------------------------------------
step "Prerequisites (apt)"
PKGS="git python3 python3-venv curl build-essential jq sqlite3 rsync ca-certificates"
MISSING=""
for p in $PKGS; do
  if dpkg -s "$p" >/dev/null 2>&1; then note "present: $p"; else MISSING="$MISSING $p"; fi
done
MISSING="${MISSING# }"
if [ -z "$MISSING" ]; then
  note "all prerequisites are present"
else
  note "missing: $MISSING"
  show_cmd sudo apt-get update
  show_cmd sudo apt-get install -y $MISSING
  if approve "Installing the prerequisites"; then
    sudo apt-get update
    # shellcheck disable=SC2086
    sudo apt-get install -y $MISSING
    STEPS_RUN=$((STEPS_RUN + 1))
  else
    note "skipped: install them yourself, or re-run and approve"
  fi
fi

# ---------------------------------------------------------------------------------------------------------------
if [ "$WITH_OC" -eq 1 ]; then
  step "OpenCode ($OC_METHOD, version: $OC_VERSION)"
  if command -v opencode >/dev/null 2>&1; then
    note "opencode already on PATH: $(command -v opencode) (nothing to do; change it yourself if you want another version)"
  elif [ "$OC_METHOD" = npm ]; then
    if ! command -v npm >/dev/null 2>&1 || ! command -v node >/dev/null 2>&1; then
      note "Node and npm are missing. Ubuntu's own packages are used; their versions are the distribution's (check them against OpenCode's requirement, which the docs do not state)."
      show_cmd sudo apt-get install -y nodejs npm
      NODE_PLAN=1
    else
      note "node and npm found"; NODE_PLAN=0
    fi
    show_cmd sudo npm install -g "@opencode/cli@$OC_VERSION"
    note "(package name and install command as listed on https://opencode.ai/docs/ ; whether that version exists is checked by npm, not here)"
    if approve "Installing Node/OpenCode"; then
      [ "${NODE_PLAN:-0}" -eq 0 ] || sudo apt-get install -y nodejs npm
      sudo npm install -g "@opencode/cli@$OC_VERSION"
      STEPS_RUN=$((STEPS_RUN + 1))
    else
      note "skipped"
    fi
  else
    note "the curl installer is a script from the network that is piped to a shell: read it first."
    show_cmd curl -fsSL https://opencode.ai/v2/install '|' bash
    note "it installs for the user who runs it (not system-wide), so the service user would not find it; npm is the better fit for the server."
    if [ "$DRY" -eq 1 ]; then note "(dry run: not run)"
    elif ask_yes "Run the curl installer now, as $(id -un)?" n; then
      curl -fsSL https://opencode.ai/v2/install | bash
      STEPS_RUN=$((STEPS_RUN + 1))
    else note "skipped"; fi
  fi
fi

# ---------------------------------------------------------------------------------------------------------------
if [ "$CREATE_USER" -eq 1 ]; then
  step "Service account"
  if id "$SVC_USER" >/dev/null 2>&1; then
    note "$SVC_USER already exists: nothing to do"
  else
    show_cmd sudo useradd --system --user-group --home-dir "$DATA_HOME" --no-create-home --shell /usr/sbin/nologin "$SVC_USER"
    note "same form as deploy/ubuntu.sh uses; the data folders are created later by ./setup.sh --profile server"
    if approve "Creating the account $SVC_USER"; then
      sudo useradd --system --user-group --home-dir "$DATA_HOME" --no-create-home --shell /usr/sbin/nologin "$SVC_USER"
      STEPS_RUN=$((STEPS_RUN + 1))
    else
      note "skipped (setup.sh creates it too, with its own approval)"
    fi
  fi
fi

# ---------------------------------------------------------------------------------------------------------------
step "Next (nothing below was run)"
cat <<EOT
   1. The deploying agent (a Claude Code or any agent on your workstation driving this server over SSH, or you) reads
        docs/AGENT_PLAYBOOK.md        and follows it stage by stage, stopping at every GATE for your decision.
   2. The server deployment itself (every sudo step shown first; add --dry-run to read it before it runs):
        ./setup.sh --profile server --backup-dir DIR [--scan-calendar EXPR] [--token-check-days N] [--offbox-cmd CMD] [--register-opencode]
      DIR, the calendars and the off-box command are YOUR decisions (no defaults). The playbook says what to ask.
   3. Afterwards OpenCode operates everything: deploy/opencode/README.md (config generator, agents, waker launcher).
   A Claude Code session started in this directory reads AGENTS.md / CLAUDE.md, which points at the playbook.
EOT
if [ "$DRY" -eq 1 ]; then say; say "dry run: nothing was changed."; else say; say "done ($STEPS_RUN approved step group(s) run)."; fi
