#!/usr/bin/env bash
# askmodels.sh [--analyst] [--counsel]: Linux and WSL installs. Ask which model the Analyst (program claude) and the Counsel (program agy) use, with the
# numbered menus of deploy/modelmenu.sh (the claude catalog, `agy models`), and print the answers for setup.sh to use as --analyst-model / --counsel-model:
#     analyst=MODEL
#     counsel=MODEL
# on STDOUT, one line per role answered. Every question goes to STDERR. Only the roles named on the command line are asked (setup.sh names the ones whose
# flag was not given). The programs stay what the Analysts launchers are today (claude runs the Analyst, agy the Counsel). Nothing is preselected; Enter
# skips a role and its model stays empty (the launcher then refuses to run until the owner sets S7_*_MODEL). The Counsel must be a different vendor from
# the Analyst (Analysts/docs/analyst.md): menu entries of the Analyst's vendor are marked and refused. No model is called; only the lists are read.
set -u
DEPLOY="$(cd "$(dirname "$0")" && pwd)"
WANT_A=0; WANT_C=0
for a in "$@"; do case "$a" in --analyst) WANT_A=1 ;; --counsel) WANT_C=1 ;; *) echo "usage: askmodels.sh [--analyst] [--counsel]" >&2; exit 2 ;; esac; done
say() { printf '   %s\n' "$*" >&2; }
ask() { printf '%s ' "$1" >&2; REPLY=""; IFS= read -r REPLY || true; [ -t 0 ] || printf '\n' >&2; }
skip() { say "$ROLE skipped${1:+: $1}; its model stays empty (the launcher refuses to run until you set it)"; }
. "$DEPLOY/modelmenu.sh"
ROLE=""; ANALYST_VENDOR=""
okname() { printf '%s' "$1" | grep -qE '^[A-Za-z0-9._:/@+-]+$'; }

if [ "$WANT_A" = 1 ]; then
  ROLE=analyst
  if ! command -v claude >/dev/null 2>&1; then skip "the program claude was not found on this machine"
  else
    say "the Analyst runs through the program claude"
    if pick_model claude counsel "" && okname "$MODEL"; then
      [ -n "$VENDOR" ] || { ask "analyst: vendor of the model (your short id, e.g. anthropic):"; VENDOR="$REPLY"; }
      ANALYST_VENDOR="$VENDOR"; say "analyst: model $MODEL"; echo "analyst=$MODEL"
    elif [ -n "$MODEL" ]; then skip "not a model name (letters, digits and . _ : / @ + -)"; fi
  fi
fi
if [ "$WANT_C" = 1 ]; then
  ROLE=counsel
  # the Analyst's vendor: the one just chosen, else claude's (the Analyst program is claude)
  : "${ANALYST_VENDOR:=anthropic}"
  if ! command -v agy >/dev/null 2>&1; then skip "the program agy was not found on this machine"
  else
    say "the Counsel runs through the program agy (a vendor different from the Analyst's: $ANALYST_VENDOR)"
    if pick_model agy analyst "$ANALYST_VENDOR" && okname "$MODEL"; then
      if [ -n "$VENDOR" ] && [ "$VENDOR" = "$ANALYST_VENDOR" ]; then skip "the Analyst and the Counsel must use different vendors (the Analyst is $ANALYST_VENDOR)"
      else say "counsel: model $MODEL"; echo "counsel=$MODEL"; fi
    elif [ -n "$MODEL" ]; then skip "not a model name (letters, digits and . _ : / @ + -)"; fi
  fi
fi
exit 0
